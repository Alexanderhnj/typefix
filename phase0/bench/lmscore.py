"""Scores the top-K candidates of every flagged word with a small LM (full sentence and left-context only).

usage: python bench/lmscore.py <tag> <spec>      spec = mlx:<dir> | llama:<file.gguf>
Output: bench/out/lm_<tag>_<set>.jsonl  rows {id, start, lm_full:{cand:lp}, lm_left:{cand:lp}, ms_full, ms_left}
        bench/out/lmstats_<tag>.json    load time, RAM, Danish/English bits-per-character
"""
import json, math, os, resource, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import psutil
from engine.lm import load_scorer
from engine.rank import rank
from engine.spell import match_case
from bench.extract import TYPO_SETS, CORRECT_SETS

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "bench", "out")
K = 6


def right_words(rest, n):
    """First n words of the right context (keeps punctuation)."""
    parts = rest.split(" ")
    return " ".join(parts[: n + 1]) if rest.startswith(" ") else " ".join(parts[:n])


def texts_for(r, words):
    t, s, e = r["text"], r["start"], r["end"]
    cs = [match_case(r["typo"], w) for w in words]
    return dict(full=[t[:s] + c + t[e:] for c in cs],
                left=[t[:s] + c for c in cs],
                right3=[t[:s] + c + right_words(t[e:], 3) for c in cs])


def bpc(scorer, sents):
    f = getattr(scorer, "score_full", scorer.score)
    lp = sum(f([s])[0] for s in sents)
    return -lp / math.log(2) / sum(len(s) for s in sents)


def main(tag, spec, only=None):
    proc = psutil.Process()
    rss0 = proc.memory_info().rss
    t0 = time.perf_counter()
    sc = load_scorer(spec)
    load_s = time.perf_counter() - t0
    rss_loaded = proc.memory_info().rss
    for _ in range(5):  # warm-up
        sc.score(["This is a warm-up sentence.", "Det er en opvarmning."])
    lat = []
    for name in only or (TYPO_SETS + CORRECT_SETS):
        rows = [json.loads(l) for l in open(os.path.join(OUT, f"features_{name}.jsonl"), encoding="utf-8")]
        out = []
        for r in rows:
            if r.get("summary") or not r["flag"] or not r["cands"]:
                continue
            words = [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])][:K]
            # The word as written is always scored too: if the LM finds it as likely as the best
            # fix (a name, a foreign word, a valid compound), we should not change it.
            if r["typo"].lower() not in words:
                words.append(r["typo"].lower())
            row = dict(id=r["id"], start=r["start"], n=len(words))
            tx = texts_for(r, words)
            for ctx in (("full",) if name == "wiki_en" else ("left", "right3", "full")):
                t1 = time.perf_counter(); lp = sc.score(tx[ctx]); ms = (time.perf_counter() - t1) * 1000
                row["lm_" + ctx], row["ms_" + ctx] = dict(zip(words, lp)), ms
            if name == "wiki_en":
                row["lm_left"] = row["lm_right3"] = row["lm_full"]
                row["ms_left"] = row["ms_right3"] = row["ms_full"]
            else:
                lat.append((row["ms_left"], row["ms_right3"], row["ms_full"]))
            out.append(row)
        with open(os.path.join(OUT, f"lm_{tag}_{name}.jsonl"), "w", encoding="utf-8") as f:
            for o in out:
                f.write(json.dumps(o, ensure_ascii=False) + "\n")
        print(tag, name, len(out), flush=True)
    rows_da = [json.loads(l)["text"] for l in open(os.path.join(ROOT, "testsets", "correct_da_holdout.jsonl"))][:300]
    rows_en = [json.loads(l)["text"] for l in open(os.path.join(ROOT, "testsets", "correct_en_holdout.jsonl"))][:300]
    stats = dict(tag=tag, spec=spec, load_s=load_s, rss_model_mb=(rss_loaded - rss0) / 1e6,
                 rss_peak_mb=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1e6,
                 mlx_peak_mb=sc.peak_memory_mb(), bpc_da=bpc(sc, rows_da), bpc_en=bpc(sc, rows_en))
    for k, ctx in enumerate(("left", "right3", "full")):
        v = sorted(x[k] for x in lat)
        stats.update({f"ms_{ctx}_p50": v[len(v) // 2], f"ms_{ctx}_p95": v[int(len(v) * 0.95)],
                      f"ms_{ctx}_mean": sum(v) / len(v)})
    json.dump(stats, open(os.path.join(OUT, f"lmstats_{tag}.json"), "w"), indent=1)
    print(json.dumps(stats))


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], sys.argv[3:] or None)
