"""Latency of one flagged word after the machine has been idle (typing is bursty), GPU vs CPU.
usage: python bench/latency_idle.py <tag> <spec> <gpu|cpu>  -> bench/out/latidle_<tag>_<dev>.json"""
import json, os, random, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import mlx.core as mx
from engine.rank import rank
from bench.lmscore import texts_for
from bench.latency_k import SETS, OUT, pcts


def main(tag, spec, dev):
    if dev == "cpu":
        mx.set_default_device(mx.cpu)
    from engine.lm import load_scorer
    rows = [r for n in SETS for r in map(json.loads, open(os.path.join(OUT, f"features_{n}.jsonl"), encoding="utf-8"))
            if r.get("flag") and r.get("cands")]
    random.Random(2).shuffle(rows)
    sc = load_scorer(spec)
    for _ in range(5):
        sc.score(["This is a warm-up sentence.", "Det er en opvarmning."])
    res, it = {}, iter(rows)
    for pause, n in ((0.0, 40), (1.0, 20), (3.0, 15)):
        ms = []
        for _ in range(n):
            r = next(it)
            tx = texts_for(r, [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])][:4] + [r["typo"].lower()])["right3"]
            if pause:
                time.sleep(pause)
            t = time.perf_counter(); sc.score(tx); ms.append((time.perf_counter() - t) * 1000)
        res[f"pause_{pause:g}s"] = pcts(ms)
        print(tag, dev, pause, res[f"pause_{pause:g}s"], flush=True)
    json.dump(res, open(os.path.join(OUT, f"latidle_{tag}_{dev}.json"), "w"), indent=1)


if __name__ == "__main__":
    main(*sys.argv[1:4])
