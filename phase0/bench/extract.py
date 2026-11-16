"""Runs the engine (dictionary check + candidates) over every test set and caches features.

Output: bench/out/features_<set>.jsonl
  typo sets:    one row per item  {id,set,lang,split,text,start,end,typo,gold,flag,cands,t_ms,p_en,p_da}
  correct sets: one row per flagged token (+ a summary row per sentence with token counts)
"""
import json, os, sys, time
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.spell import Engine, lang_probs
from engine.tokenize import tokens

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "bench", "out")
TYPO_SETS = ["en_user", "mine", "da_common", "mixed_typo", "synth_en", "synth_da", "wiki_en", "synth_en_holdout",
             "synth_da_holdout"]
CORRECT_SETS = ["correct_en", "correct_da", "correct_mixed", "correct_en_dev", "correct_da_dev",
                "correct_en_holdout", "correct_da_holdout"]


def check(e, word, text, end):
    """Returns (flag_kind, cands, ms, p_en, p_da). flag_kind: None | 'unknown' | 'suspicious'."""
    t0 = time.perf_counter()
    status, p_en, p_da = e.classify(word, text, end)
    kind = None if status == "ok" else status
    cands = e.candidates(word) if kind else []
    return kind, cands, (time.perf_counter() - t0) * 1000, p_en, p_da


def main(sets=None):
    os.makedirs(OUT, exist_ok=True)
    e = Engine()
    if os.environ.get("OPEN_COMPOUNDS"):
        e.open_compounds = True
    for name in sets or (TYPO_SETS + CORRECT_SETS):
        rows = [json.loads(l) for l in open(os.path.join(ROOT, "testsets", name + ".jsonl"), encoding="utf-8")]
        out = []
        t0 = time.perf_counter()
        for r in rows:
            if name in TYPO_SETS:
                kind, cands, ms, pe, pd = check(e, r["typo"], r["text"], r["end"])
                out.append(dict(r, flag=kind, cands=cands, t_ms=ms, p_en=pe, p_da=pd))
            else:
                ntok = 0
                for s, en, w, k in tokens(r["text"]):
                    if k != "word":
                        continue
                    ntok += 1
                    kind, cands, ms, pe, pd = check(e, w, r["text"], en)
                    if kind:
                        out.append(dict(id=r["id"], set=name, lang=r["lang"], text=r["text"], start=s, end=en,
                                        typo=w, gold=w, flag=kind, cands=cands, t_ms=ms, p_en=pe, p_da=pd))
                out.append(dict(id=r["id"], set=name, summary=True, ntok=ntok))
        with open(os.path.join(OUT, f"features_{name}.jsonl"), "w", encoding="utf-8") as f:
            for o in out:
                f.write(json.dumps(o, ensure_ascii=False) + "\n")
        print(f"{name}: {len(rows)} rows in {time.perf_counter() - t0:.1f}s")


if __name__ == "__main__":
    main(sys.argv[1:] or None)
