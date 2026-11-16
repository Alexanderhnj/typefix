"""Tunes ranking weights and auto-fix thresholds on the dev split, then scores every
configuration on every test set. Writes reports/results.md and reports/results.json.

Decisions per flagged word:
  * ranking  - edit cost + frequency (weighted by sentence language) + phonetic match (+ LM score)
  * keep     - the word as written competes as "leave it": a constant kappa, plus the LM score of the
               original word. It lowers confidence for names / foreign words / unknown-but-valid words.
  * suspicious words (valid in Danish Hunspell but probably wrong) are un-flagged when the LM likes the
    original at least as much as the best fix. They are never auto-fixed.
  * auto-fix - only 'unknown' words, not capitalised mid-sentence, confidence >= T, margin >= M,
               and the fix is at most C_max edit cost away (0.6 for a capitalised sentence-start word).
"""
import glob, itertools, json, math, os, statistics, sys
import numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.rank import rank, logfreq
from engine.lexicon import load as load_lexicon
from engine.spell import SPLIT_AUTO_FREQ

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "bench", "out")
REP = os.path.join(ROOT, "reports")
CTX_DEV = ["synth_en", "synth_da"]          # dev sets with sentence context
DEV_SETS = CTX_DEV + ["wiki_en"]
CORRECT_DEV = ["correct_en", "correct_da", "correct_en_dev", "correct_da_dev"]  # ~24k words, tuning only
TYPO_REPORT = ["en_user", "mine", "mixed_typo", "da_common", "synth_en_holdout", "synth_da_holdout", "wiki_en",
               "synth_en", "synth_da"]
CORRECT_REPORT = ["correct_en_holdout", "correct_da_holdout", "correct_mixed", "correct_en", "correct_da"]
# Real misspellings found inside the "correct" Tatoeba text; flagging them is not a false positive.
SOURCE_TYPOS = {("correct_en_holdout", "methof"), ("correct_da_holdout", "eftermidagen"),
                ("correct_da_dev", "tidskrift")}
LABEL = {
    "en_user": "Your English typo types (hafe, eb, missing spaces)",
    "mine": "Your words + classic typos", "mixed_typo": "Mixed DA/EN sentences with a typo",
    "da_common": "Common Danish misspellings", "synth_en_holdout": "Synthetic EN typos in context (held-out)",
    "synth_da_holdout": "Synthetic DA typos in context (held-out)",
    "wiki_en": "Wikipedia common EN misspellings (isolated words)",
    "synth_en": "Synthetic EN typos (test split)", "synth_da": "Synthetic DA typos (test split)",
    "correct_en_holdout": "Correct English text (held-out)", "correct_da_holdout": "Correct Danish text (held-out)",
    "correct_mixed": "Correct mixed DA/EN sentences", "correct_en": "Correct English text (tuning)",
    "correct_da": "Correct Danish text (tuning)",
}
_cache = {}


def load(path):
    if path not in _cache:
        _cache[path] = [json.loads(l) for l in open(path, encoding="utf-8")] if os.path.exists(path) else []
    return _cache[path]


def feats(name):
    return load(os.path.join(OUT, f"features_{name}.jsonl"))


def lm_rows(tag, name):
    key = ("lm", tag, name)
    if key not in _cache:
        _cache[key] = {(r["id"], r["start"]): r for r in load(os.path.join(OUT, f"lm_{tag}_{name}.jsonl"))} if tag else {}
    return _cache[key]


def is_test(r, name):
    return name not in DEV_SETS or r.get("split") == "test"


def lm_for(r, tag, name, ctx):
    """(LM scores of candidates, LM score of the word as written) or (None, None)."""
    if not tag or r["text"] == r["typo"]:
        return None, None
    row = lm_rows(tag, name).get((r["id"], r["start"]))
    if not row:
        return None, None
    d = dict(row["lm_" + ctx])
    orig = d.pop(r["typo"].lower(), None)
    return (d or None), orig


class Config:
    def __init__(self, label, tag=None, ctx="full"):
        self.label, self.tag, self.ctx = label, tag, ctx
        self.w = dict(cost=5, freq=1, phon=2, lm=0)
        self.w_iso = None  # weights for isolated words (no context -> no LM)
        self.kappa, self.th = 0.0, (0.99, 4, 0.6)

    def predict(self, r, name):
        """Returns (flagged, ranked words, confidence, margin, cost of top fix)."""
        lmd, lo = lm_for(r, self.tag, name, self.ctx)
        w = self.w if lmd else (self.w_iso or self.w)
        rk = rank(r["cands"], r["p_en"], r["p_da"], w, lmd if w["lm"] else None)
        flagged = True
        if r["flag"] == "suspicious" and lmd and lo is not None and lo >= max(lmd.values()):
            flagged = False
        if not rk:
            return flagged, [], 0.0, 0.0, 9.0
        top = max(lmd.values()) if lmd else 0.0
        s_keep = self.kappa + (w["lm"] * (lo - top) if (lmd and lo is not None) else 0.0)
        scores = [s for _, s, _ in rk]
        m = max(scores[0], s_keep)
        z = sum(math.exp(s - m) for s in scores) + math.exp(s_keep - m)
        conf = math.exp(scores[0] - m) / z
        margin = scores[0] - max(scores[1] if len(scores) > 1 else -1e9, s_keep)
        cost = next(c["cost"] for c in r["cands"] if c["word"] == rk[0][0])
        return flagged, [x[0].lower() for x in rk], conf, margin, cost

    def auto(self, r, pred):
        flagged, words, conf, margin, cost = pred
        if not flagged or r["flag"] != "unknown" or not words:
            return False
        t = r["typo"]
        if t[:1].isupper() and r["start"] > 0 and r["text"][: r["start"]].rstrip()[-1:] not in ".!?":
            return False  # capitalised mid-sentence word (probably a name): never auto-fix
        if " " in words[0]:  # missing space: auto only when one half is a very common word
            lex = load_lexicon()
            if max(lex.get(p, (0.0, 0.0))[0] for p in words[0].split()) < SPLIT_AUTO_FREQ:
                return False
        T, M, C = self.th
        if t[:1].isupper():
            C = min(C, 0.6)  # capitalised at sentence start: could still be a name, only very cheap fixes
        return conf >= T and margin >= M and cost <= C


# ---------------- tuning ----------------
def _matrix(cfg, items):
    rows = []
    for name, r in items:
        lmd, lo = lm_for(r, cfg.tag, name, cfg.ctx)
        unflag = r["flag"] == "suspicious" and lmd and lo is not None and lo >= max(lmd.values())
        top = max(lmd.values()) if lmd else 0.0
        floor = min(lmd.values()) - 3.0 if lmd else 0.0
        rows.append([(c["cost"], logfreq(c, r["p_en"], r["p_da"]), c["phon"],
                      (lmd.get(c["word"], floor) - top) if lmd else 0.0,
                      (c["word"].lower() == r["gold"].lower()) and not unflag) for c in r["cands"]])
    C = max(1, max(len(x) for x in rows))
    M = np.zeros((len(rows), C, 5)); valid = np.zeros((len(rows), C), bool)
    for i, x in enumerate(rows):
        if x:
            M[i, : len(x)] = x; valid[i, : len(x)] = True
    return M, valid


def tune_weights(cfg, sets):
    mats = []
    for n in sets:
        all_dev = [(n, r) for r in feats(n) if r.get("split") == "dev"]
        mats.append((_matrix(cfg, [x for x in all_dev if x[1]["flag"]]), len(all_dev)))
    grid = itertools.product([1, 1.5, 2, 3, 4, 5, 6, 8], [0.5, 0.75, 1, 1.5, 2], [0, 0.5, 1, 2],
                             [0.1, 0.15, 0.25, 0.35, 0.5, 0.75, 1, 1.5] if cfg.tag else [0])
    best = None
    for c, f, p, l in grid:
        accs = []
        for (M, valid), tot in mats:
            sc = -c * M[..., 0] + f * M[..., 1] + p * M[..., 2] + l * M[..., 3]
            sc[~valid] = -1e9
            pick = sc.argmax(axis=1)
            idx = np.arange(len(M))
            accs.append((M[idx, pick, 4] * valid[idx, pick]).sum() / tot)
        s = statistics.mean(accs)
        if best is None or s > best[0]:
            best = (s, dict(cost=c, freq=f, phon=p, lm=l))
    return best[1], best[0]


def tune_auto(cfg):
    """Max auto-fix coverage on dev typos with >= 99% precision and at most 2 wrong
    auto-fixes in the ~24k correct tuning words."""
    typo = [(n, r) for n in DEV_SETS for r in feats(n) if r.get("split") == "dev" and r["flag"]]
    corr = [(n, r) for n in CORRECT_DEV for r in feats(n) if not r.get("summary") and (n, r["typo"]) not in SOURCE_TYPOS]
    best = None
    for kappa in [-8, -6, -4, -2, 0, 1, 2, 3, 4, 6, 8]:
        cfg.kappa = kappa
        pt = [(r, cfg.predict(r, n)) for n, r in typo]
        pc = [(r, cfg.predict(r, n)) for n, r in corr]
        for th in itertools.product([0.5, 0.6, 0.7, 0.8, 0.9, 0.95, 0.98], [0, 0.5, 1, 2, 3], [0.6, 0.9, 1.2, 1.5, 9]):
            cfg.th = th
            fixed = [(r, p) for r, p in pt if cfg.auto(r, p)]
            good = sum(1 for r, p in fixed if p[1][0] == r["gold"].lower())
            bad = sum(1 for r, p in pc if cfg.auto(r, p))
            if fixed and good / len(fixed) >= 0.99 and bad <= 2:
                cov = good / len(typo)
                if best is None or cov > best[0] + 1e-9:
                    best = (cov, kappa, th)
    if best is None:
        best = (0, 8, (0.98, 3, 0.6))
    cfg.kappa, cfg.th = best[1], best[2]
    return best[0]


# ---------------- evaluation ----------------
def eval_typos(cfg, name):
    rows = [r for r in feats(name) if is_test(r, name)]
    n = len(rows); det = t1 = t3 = an = ag = 0
    for r in rows:
        if not r["flag"]:
            continue
        p = cfg.predict(r, name)
        if not p[0]:
            continue
        det += 1
        g = r["gold"].lower(); words = p[1]
        t1 += bool(words) and words[0] == g
        t3 += g in words[:3]
        if cfg.auto(r, p):
            an += 1; ag += words[0] == g
    return dict(n=n, det=det / n, top1=t1 / n, top3=t3 / n, auto_cov=ag / n,
                auto_prec=ag / an if an else float("nan"), auto_n=an, auto_wrong=an - ag)


def eval_correct(cfg, name):
    rows = feats(name)
    ntok = sum(r["ntok"] for r in rows if r.get("summary"))
    nsent = sum(1 for r in rows if r.get("summary"))
    flagged, auto = [], []
    for r in rows:
        if r.get("summary") or (name, r["typo"]) in SOURCE_TYPOS:
            continue
        p = cfg.predict(r, name)
        if p[0]:
            flagged.append(r)
        if cfg.auto(r, p):
            auto.append(f"{r['typo']}→{p[1][0]}")
    lower = [r for r in flagged if not r["typo"][:1].isupper()]
    return dict(ntok=ntok, flag_rate=len(flagged) / ntok, flagged=len(flagged), flagged_lower=len(lower),
                flag_rate_lower=len(lower) / ntok, sent_rate=len({r["id"] for r in flagged}) / nsent,
                auto_wrong=len(auto), auto_per_10k=len(auto) / ntok * 1e4, auto_examples=auto,
                examples=[r["typo"] for r in flagged])


def eval_apple_typos(name, mode):
    res = {r["id"]: r for r in load(os.path.join(OUT, f"apple_{mode}_{name}.jsonl"))}
    rows = [r for r in load(os.path.join(ROOT, "testsets", name + ".jsonl")) if is_test(r, name)]
    n = len(rows); det = t1 = t3 = ac = 0
    for r in rows:
        sp = res[r["id"]]["spans"][0]
        g = r["gold"].lower(); gs = [x.lower() for x in sp["guesses"]]
        det += sp["flagged"]
        t1 += sp["flagged"] and bool(gs) and gs[0] == g
        t3 += sp["flagged"] and g in gs[:3]
        ac += sp["flagged"] and sp["correction"].lower() == g
    return dict(n=n, det=det / n, top1=t1 / n, top3=t3 / n, autocorrect=ac / n)


def eval_apple_correct(name):
    res = load(os.path.join(OUT, f"apple_auto_{name}.jsonl"))
    text = {r["id"]: r["text"] for r in load(os.path.join(ROOT, "testsets", name + ".jsonl"))}
    req = {}
    from engine.tokenize import tokens
    ntok, fl = 0, []
    for r in res:
        toks = [(s, e, w) for s, e, w, k in tokens(text[r["id"]]) if k == "word"]
        ntok += len(toks)
        for (s, e, w), sp in zip(toks, r["spans"]):
            if sp["flagged"] and (name, w) not in SOURCE_TYPOS:
                fl.append(w)
    lower = [w for w in fl if not w[:1].isupper()]
    return dict(ntok=ntok, flag_rate=len(fl) / ntok, flagged=len(fl), flagged_lower=len(lower),
                flag_rate_lower=len(lower) / ntok, examples=fl)


def latency(cfg):
    cand = sorted(r["t_ms"] for n in TYPO_REPORT if n != "wiki_en" for r in feats(n) if r["flag"])
    out = dict(cand_p50=cand[len(cand) // 2], cand_p95=cand[int(len(cand) * 0.95)])
    if cfg.tag:
        lm = sorted(r["ms_" + cfg.ctx] for n in TYPO_REPORT if n != "wiki_en" for r in lm_rows(cfg.tag, n).values())
        out.update(lm_p50=lm[len(lm) // 2], lm_p95=lm[int(len(lm) * 0.95)], lm_max=lm[-1],
                   total_p50=out["cand_p50"] + lm[len(lm) // 2], total_p95=out["cand_p95"] + lm[int(len(lm) * 0.95)])
    return out


def pct(x):
    return "n/a" if x != x else f"{x * 100:.1f}%"


def main():
    os.makedirs(REP, exist_ok=True)
    stats = {os.path.basename(p)[len("lmstats_"):-5]: json.load(open(p)) for p in glob.glob(os.path.join(OUT, "lmstats_*.json"))}
    tags = sorted(t for t in stats if "llamacpp" not in t and t in os.environ.get("TAGS", t))
    base = Config("engine")
    base.w, dev_base = tune_weights(base, DEV_SETS)
    configs = [base] + [Config(f"engine+{t} ({c})", t, c) for t in tags for c in ("left", "right3", "full")]
    R = dict(configs={}, apple={}, lmstats=stats)
    for cfg in configs:
        if cfg.tag:
            cfg.w, dev = tune_weights(cfg, CTX_DEV)
            cfg.w_iso = base.w
        else:
            dev = dev_base
        cov = tune_auto(cfg)
        print(f"{cfg.label}: w={cfg.w} dev_top1={dev:.3f} kappa={cfg.kappa} auto={cfg.th} dev_auto_cov={cov:.3f}", flush=True)
        R["configs"][cfg.label] = dict(weights=cfg.w, dev_top1=dev, kappa=cfg.kappa, threshold=cfg.th, dev_auto_cov=cov,
                                       typo={n: eval_typos(cfg, n) for n in TYPO_REPORT},
                                       correct={n: eval_correct(cfg, n) for n in CORRECT_REPORT},
                                       latency=latency(cfg))
    for mode in ("auto", "oracle"):
        R["apple"][mode] = {n: eval_apple_typos(n, mode) for n in TYPO_REPORT}
    R["apple"]["fp"] = {n: eval_apple_correct(n) for n in CORRECT_REPORT}
    json.dump(R, open(os.path.join(REP, "results.json"), "w"), indent=1, ensure_ascii=False)
    write_md(R)


def write_md(R):
    L = ["# Phase 0 results (auto-generated by bench/evaluate.py)\n"]
    cfgs = list(R["configs"])
    L.append("## Top-1 accuracy: share of all misspellings where the first suggestion is the right word\n")
    head = "| Test set | n | Apple (auto) | Apple (told the language) | " + " | ".join(cfgs) + " |"
    L += [head, "|" + "---|" * (head.count("|") - 1)]
    for n in TYPO_REPORT:
        a, o = R["apple"]["auto"][n], R["apple"]["oracle"][n]
        L.append(f"| {LABEL[n]} | {a['n']} | {pct(a['top1'])} | {pct(o['top1'])} | " +
                 " | ".join(pct(R["configs"][c]["typo"][n]["top1"]) for c in cfgs) + " |")
    L.append("\n## Detection (flagged at all) / top-3\n")
    head = "| Test set | Apple det / top-3 / autocorrect | " + " | ".join(cfgs) + " |"
    L += [head, "|" + "---|" * (head.count("|") - 1)]
    for n in TYPO_REPORT:
        a = R["apple"]["auto"][n]
        L.append(f"| {LABEL[n]} | {pct(a['det'])} / {pct(a['top3'])} / {pct(a['autocorrect'])} | " +
                 " | ".join(f"{pct(R['configs'][c]['typo'][n]['det'])} / {pct(R['configs'][c]['typo'][n]['top3'])}" for c in cfgs) + " |")
    L.append("\n## False positives: share of correct words that get underlined (count; lowercase words only in brackets)\n")
    head = "| Text | words | Apple | " + " | ".join(cfgs) + " |"
    L += [head, "|" + "---|" * (head.count("|") - 1)]
    for n in CORRECT_REPORT:
        a = R["apple"]["fp"][n]
        f = lambda d: f"{pct(d['flag_rate'])} ({d['flagged']}; {d['flagged_lower']})"
        L.append(f"| {LABEL[n]} | {a['ntok']} | {f(a)} | " + " | ".join(f(R["configs"][c]["correct"][n]) for c in cfgs) + " |")
    L.append("\n## Auto mode: coverage / precision on typo sets, wrong auto-fixes on correct text\n")
    head = "| Config | kappa, (conf, margin, max cost) | " + " | ".join(LABEL[n] for n in TYPO_REPORT[:5]) + " | wrong auto-fixes in correct EN / DA / mixed held-out text |"
    L += [head, "|" + "---|" * (head.count("|") - 1)]
    for c in cfgs:
        C = R["configs"][c]
        L.append(f"| {c} | {C['kappa']}, {tuple(C['threshold'])} | " + " | ".join(
            f"{pct(C['typo'][n]['auto_cov'])} / {pct(C['typo'][n]['auto_prec'])}" for n in TYPO_REPORT[:5]) +
                 " | " + " / ".join(f"{C['correct'][n]['auto_wrong']} of {C['correct'][n]['ntok']}" for n in CORRECT_REPORT[:3]) + " |")
    L.append("\n## Latency per flagged word (ms, Apple M4, Python harness)\n")
    L.append("| Config | candidates p50 / p95 | LM p50 / p95 / max | total p50 / p95 |")
    L.append("|---|---|---|---|")
    for c in cfgs:
        lt = R["configs"][c]["latency"]
        lm = f"{lt['lm_p50']:.1f} / {lt['lm_p95']:.1f} / {lt['lm_max']:.0f}" if "lm_p50" in lt else "-"
        tot = f"{lt['total_p50']:.1f} / {lt['total_p95']:.1f}" if "lm_p50" in lt else f"{lt['cand_p50']:.1f} / {lt['cand_p95']:.1f}"
        L.append(f"| {c} | {lt['cand_p50']:.2f} / {lt['cand_p95']:.2f} | {lm} | {tot} |")
    L.append("\n| Model run | load s | RAM growth MB | GPU peak MB | LM ms left / right3 / full (p50, p95) | Danish bits/char | English bits/char |")
    L.append("|---|---|---|---|---|---|---|")
    for t, s in sorted(R["lmstats"].items()):
        ms = " / ".join(f"{s[f'ms_{c}_p50']:.0f}, {s[f'ms_{c}_p95']:.0f}" for c in ("left", "right3", "full"))
        L.append(f"| {t} | {s['load_s']:.1f} | {s['rss_model_mb']:.0f} | {s['mlx_peak_mb']:.0f} | {ms} | {s['bpc_da']:.3f} | {s['bpc_en']:.3f} |")
    L.append("\n## Tuned settings\n")
    for c in cfgs:
        C = R["configs"][c]
        L.append(f"- {c}: weights {C['weights']}, dev top-1 {C['dev_top1']:.3f}, kappa {C['kappa']}, auto {tuple(C['threshold'])}")
    L.append("\n## Flagged words in correct text\n")
    for n in CORRECT_REPORT[:3]:
        L.append(f"- {LABEL[n]}: Apple {R['apple']['fp'][n]['examples']}")
        L.append(f"  - engine: {R['configs']['engine']['correct'][n]['examples']}")
    for c in cfgs:
        ex = [x for n in CORRECT_REPORT for x in R["configs"][c]["correct"][n]["auto_examples"]]
        L.append(f"- wrong auto-fixes, {c}: {ex}")
    open(os.path.join(REP, "results.md"), "w").write("\n".join(L) + "\n")
    print("\n".join(L))


if __name__ == "__main__":
    main()
