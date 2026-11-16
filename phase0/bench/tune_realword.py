"""Tunes the context check (real words used wrongly) from `engine-cli realword` dumps.

  python bench/tune_realword.py reports/realword/dev.jsonl            # grid search, prints the best settings
  python bench/tune_realword.py reports/realword/holdout.jsonl --eval cw fw cb flag auto margin

Each row is one checkable word: its alternatives with the LM's log-prob gain. A word in a correct_* set,
or any non-target word in a realword_* sentence, is correct text: flagging it is a false alarm.
"""
import json, math, sys, itertools, collections

rows = [json.loads(l) for l in open(sys.argv[1]) if l.strip()]


def drop_other_mistakes(rows):
    """A sentence with several mistakes is one test row per mistake; in each, the other mistakes are not
    correct words, so they count neither way."""
    import os
    texts, mistakes = {}, collections.defaultdict(set)
    for name in {r["set"] for r in rows}:
        path = os.path.join(os.path.dirname(__file__), "..", "testsets", name + ".jsonl")
        if not os.path.exists(path):
            continue
        for l in open(path):
            t = json.loads(l)
            if "start" in t:
                texts[t["id"]] = t["text"]
                mistakes[t["text"]].add(t["start"])
    return [r for r in rows if r["target"] or r["id"] not in texts or r["loc"] not in mistakes[texts[r["id"]]]]


rows = drop_other_mistakes(rows)


def names():
    """Same list as SpellEngine.names: .dic entries written as a name ("Tom/M")."""
    import os
    d = os.path.join(os.path.dirname(__file__), "..", "..", "app", "Packages", "TypefixEngine", "Sources",
                     "TypefixEngine", "Resources", "Dictionaries")
    out = set()
    for f in ("en_US.dic", "en_GB.dic"):
        for line in open(os.path.join(d, f), encoding="utf-8", errors="replace"):
            stem = line.strip().split("/")[0]
            if len(stem) > 1 and stem[0].isupper() and stem[1:].islower() and stem[1:].isalpha():
                out.add(stem.lower())
    return out


NAMES = names()


def english_rows(rows):
    """The app checks English words only (ContextChecker.sentences: isValid == .en)."""
    import os
    sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
    from engine.hun import Hunspell
    en = [Hunspell("en_US"), Hunspell("en_GB")]
    def ok(w):
        if any(h.spell(w) for h in en):
            return True
        base = w.split("'")[0]
        return "'" in w and bool(base) and (base.isupper() or any(h.spell(base) for h in en))
    return [r for r in rows if r["target"] or ok(r["word"])]


rows = english_rows(rows)
# the app skips a capitalised word the dictionaries list as a name (dumps made before that rule still have it)
rows = [r for r in rows if not (r["word"][0].isupper() and r["word"] != "I" and not r["word"].startswith("I'")
                               and r["word"].lower() in NAMES)]


def substitution(a, b):
    """Mirrors ContextChecker.isSubstitution: not one letter more or less, a swap, or an apostrophe change."""
    a, b = a.lower(), b.lower()
    if a.replace("'", "") == b.replace("'", ""):
        return False
    if abs(len(a) - len(b)) == 1:
        long, short = (a, b) if len(a) > len(b) else (b, a)
        return not any(long[:i] + long[i + 1:] == short for i in range(len(long)))
    if len(a) != len(b):
        return True
    d = [i for i in range(len(a)) if a[i] != b[i]]
    return not (len(d) == 2 and d[1] == d[0] + 1 and a[d[0]] == b[d[1]] and a[d[1]] == b[d[0]])


AUTO_SUBSTITUTIONS = False  # ContextTuning.autoSubstitutions


def best_two(r, cw, fw, cb):
    scored = []
    for a in r["alts"]:
        s = a["gain"] - cw * a["cost"] + fw * math.log10((1 + a["f"]) / (1 + r["fw"])) + cb * a["conf"]
        scored.append((s, a["w"], a["conf"]))
    scored.sort(reverse=True)
    if not scored:
        return None
    second = max(scored[1][0] if len(scored) > 1 else 0, 0)
    s, w, conf = scored[0]
    # a margin of -1 keeps a letter-for-letter slip from ever being fixed automatically
    mg = s - second if conf or AUTO_SUBSTITUTIONS or not substitution(r["word"], w) else -1
    return s, mg, w


def table(cw, fw, cb):
    """Per row: best score, margin, best word, is target, gold."""
    out = []
    for r in rows:
        b = best_two(r, cw, fw, cb)
        out.append((b[0], b[1], b[2]) if b else (-1e9, 0, None))
    return out


def evaluate(cw, fw, cb, flag, auto, margin, show=False, tab=None):
    tab = tab or table(cw, fw, cb)
    n = m = det = top1 = aut = autgood = fp = fpa = 0
    fps, fpas, misses = [], [], []
    for r, (score, mg, w) in zip(rows, tab):
        if r["target"]:
            n += 1
            if score < flag:
                if len(misses) < 40:
                    misses.append(f'{r["word"]}->{r["gold"]} (best {w} {score:.1f})')
                continue
            det += 1
            good = w == r["gold"].lower()
            top1 += good
            if score >= auto and mg >= margin:
                aut += 1
                autgood += good
        else:
            m += 1
            if score < flag:
                continue
            fp += 1
            if show:
                fps.append(f'{r["word"]}->{w} ({score:.1f})')
            if score >= auto and mg >= margin:
                fpa += 1
                if show:
                    fpas.append(f'{r["word"]}->{w} ({score:.1f}) [{r["id"]}]')
    res = dict(n=n, words=m, detected=det / n, top1=top1 / n, auto=autgood / n,
               auto_precision=autgood / aut if aut else float("nan"), auto_wrong_target=aut - autgood,
               false_flags=fp, false_flag_rate=fp / m, false_autos=fpa)
    if show:
        user = [(r, t) for r, t in zip(rows, tab) if r["set"] == "realword_user" and r["target"]]
        if user:
            line = []
            for r, (score, mg, w) in user:
                state = "auto" if score >= flag and score >= auto and mg >= margin else "flag" if score >= flag else "miss"
                line.append(f'{r["word"]}->{w}:{state}({score:.1f}/{mg:.1f})')
            print("  user:", ", ".join(line))
        for k, v in res.items():
            print(f"  {k}: {v:.4f}" if isinstance(v, float) else f"  {k}: {v}")
        print("  false flags:", ", ".join(fps[:40]))
        print("  false autos:", ", ".join(fpas[:40]))
        print("  missed:", ", ".join(misses))
    return res


def coverage():
    targets = [r for r in rows if r["target"]]
    have = sum(any(a["w"] == r["gold"].lower() for a in r["alts"]) for r in targets)
    print(f"gold among alternatives: {have}/{len(targets)} ({have / len(targets):.1%})")
    sets = collections.Counter(r["set"] for r in rows)
    print("rows per set:", dict(sets))


if __name__ == "__main__":
    coverage()
    if "--eval" in sys.argv:
        p = [float(x) for x in sys.argv[sys.argv.index("--eval") + 1:]]
        evaluate(*p, show=True)
        sys.exit()
    words = sum(1 for r in rows if not r["target"])
    best = None
    for cw, fw, cb in itertools.product([0.5, 1, 1.5, 2, 2.5, 3, 4], [0, 0.5, 1], [0, 1, 2, 3]):
        tab = table(cw, fw, cb)
        # flag: allow about 1 false flag per 400 correct words; auto: at most 1 false fix per ~2500 words
        for flag in [x / 2 for x in range(0, 40)]:
            r = evaluate(cw, fw, cb, flag, 99, 99, tab=tab)
            if r["false_flag_rate"] <= 1 / 400:
                break
        for auto, margin in itertools.product([x / 2 for x in range(int(flag * 2), 60)], [0, 1, 2, 3, 4, 5]):
            r = evaluate(cw, fw, cb, flag, auto, margin, tab=tab)
            if r["false_autos"] <= words / 2500 and r["auto_wrong_target"] <= 0.02 * r["n"]:
                key = (r["auto"], r["top1"])
                if best is None or key > best[0]:
                    best = (key, (cw, fw, cb, flag, auto, margin), r)
                break
    print("best:", best[1])
    evaluate(*best[1], show=True)
