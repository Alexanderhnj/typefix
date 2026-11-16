"""Runs Apple's NSSpellChecker (baseline/apple_spell) on every test set.

Modes:
  auto   - "Automatic by Language" (macOS default): language detected per sentence, guesses in that language.
  oracle - Apple is told the correct language of the misspelled word (generous upper bound for Apple).
Output: bench/out/apple_<mode>_<set>.jsonl
"""
import json, os, subprocess, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.hun import Hunspell
from engine.tokenize import tokens
from bench.extract import TYPO_SETS, CORRECT_SETS

ROOT = os.path.join(os.path.dirname(__file__), "..")
BIN = os.path.join(ROOT, "baseline", "apple_spell")
OUT = os.path.join(ROOT, "bench", "out")
EN = [Hunspell("en_US"), Hunspell("en_GB")]


def gold_lang(r):
    g = r["gold"]
    if any(h.spell(g) for h in EN) and r.get("lang") != "da":
        return "en"
    return "da" if r.get("lang") in ("da", "mixed") else "en"


def run(reqs):
    p = subprocess.run([BIN], input="\n".join(json.dumps(q, ensure_ascii=False) for q in reqs) + "\n",
                       capture_output=True, text=True, check=True)
    return [json.loads(l) for l in p.stdout.splitlines() if l.strip()]


def main(only=None):
    for name in only or (TYPO_SETS + CORRECT_SETS):
        rows = [json.loads(l) for l in open(os.path.join(ROOT, "testsets", name + ".jsonl"), encoding="utf-8")]
        modes = ["auto", "oracle"] if name in TYPO_SETS else ["auto"]
        for mode in modes:
            reqs = []
            for r in rows:
                if name in TYPO_SETS:
                    q = dict(id=r["id"], text=r["text"], spans=[[r["start"], r["end"]]], mode=mode,
                             span_langs=[gold_lang(r)])
                    if name == "wiki_en" and mode == "auto":
                        q["mode"] = "en"  # isolated English words: give Apple English directly
                else:
                    sp = [[s, e] for s, e, w, k in tokens(r["text"]) if k == "word"]
                    q = dict(id=r["id"], text=r["text"], spans=sp, mode="auto")
                reqs.append(q)
            res = run(reqs)
            with open(os.path.join(OUT, f"apple_{mode}_{name}.jsonl"), "w", encoding="utf-8") as f:
                for o in res:
                    f.write(json.dumps(o, ensure_ascii=False) + "\n")
            print(name, mode, len(res))


if __name__ == "__main__":
    main(sys.argv[1:] or None)
