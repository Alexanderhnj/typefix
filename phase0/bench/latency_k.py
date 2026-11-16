"""Measures LM latency per flagged word for different numbers of scored candidates (K, plus the
word as written), on real flagged words from the held-out and handwritten sets.
  busy: calls back to back.   idle: 1 s pause before each call (typing is bursty; GPU may clock down).
usage: python bench/latency_k.py <tag> <spec>   -> bench/out/latk_<tag>.json"""
import json, os, random, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.lm import load_scorer
from engine.rank import rank
from bench.lmscore import texts_for

OUT = os.path.join(os.path.dirname(__file__), "out")
SETS = ["mine", "mixed_typo", "da_common", "synth_en_holdout", "synth_da_holdout"]


def pcts(v):
    v = sorted(v); return dict(p50=v[len(v) // 2], p95=v[int(len(v) * 0.95)], max=v[-1], n=len(v))


def main(tag, spec):
    rows = [r for n in SETS for r in map(json.loads, open(os.path.join(OUT, f"features_{n}.jsonl"), encoding="utf-8"))
            if r.get("flag") and r.get("cands")]
    random.Random(1).shuffle(rows)
    sc = load_scorer(spec)
    for _ in range(5):
        sc.score(["This is a warm-up sentence.", "Det er en opvarmning."])
    res = {}
    for ctx in ("left", "right3", "full"):
        for k in (2, 3, 4, 6):
            ms = []
            for r in rows[:300]:
                words = [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])][:k] + [r["typo"].lower()]
                tx = texts_for(r, words)[ctx]
                t = time.perf_counter(); sc.score(tx); ms.append((time.perf_counter() - t) * 1000)
            res[f"{ctx}_k{k}_busy"] = pcts(ms)
            print(tag, ctx, k, "busy", res[f"{ctx}_k{k}_busy"], flush=True)
    for ctx, k in (("right3", 4), ("full", 4)):
        ms = []
        for r in rows[300:330]:
            words = [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])][:k] + [r["typo"].lower()]
            tx = texts_for(r, words)[ctx]
            time.sleep(1.0)
            t = time.perf_counter(); sc.score(tx); ms.append((time.perf_counter() - t) * 1000)
        res[f"{ctx}_k{k}_idle"] = pcts(ms)
        print(tag, ctx, k, "idle", res[f"{ctx}_k{k}_idle"], flush=True)
    json.dump(res, open(os.path.join(OUT, f"latk_{tag}.json"), "w"), indent=1)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
