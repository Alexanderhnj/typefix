"""Quick no-LM summary of detection / top-1 / false positives from cached features."""
import json, collections, sys
sys.path.insert(0, ".")
from engine.rank import rank


def main():
    for name in ["mine", "da_common", "mixed_typo", "synth_en", "synth_da", "wiki_en"]:
        rows = [json.loads(l) for l in open(f"bench/out/features_{name}.jsonl")]
        n = len(rows); det = sum(1 for r in rows if r["flag"]); t1 = t3 = 0
        for r in rows:
            if not r["flag"]:
                continue
            words = [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])]
            g = r["gold"].lower(); t1 += bool(words) and words[0] == g; t3 += g in words[:3]
        print(f"{name:12s} n={n:5d} det={det/n:.1%} top1={t1/n:.1%} top3={t3/n:.1%}  "
              f"missed={[r['typo'] for r in rows if not r['flag']][:12]}")
    for name in ["correct_en", "correct_da", "correct_mixed", "correct_en_dev", "correct_da_dev"]:
        rows = [json.loads(l) for l in open(f"bench/out/features_{name}.jsonl")]
        ntok = sum(r["ntok"] for r in rows if r.get("summary")); fl = [r for r in rows if not r.get("summary")]
        c = collections.Counter(r["flag"] for r in fl)
        print(f"{name:14s} tokens={ntok} flagged={len(fl)} ({len(fl)/ntok:.2%}) {dict(c)} "
              f"{[r['typo'] for r in fl if r['flag'] == 'suspicious' or r['lang'] in ('mixed', 'da')]}")


main()
