"""Builds the test sets added after Phase 0. Stdlib only, fixed seed, so the files are reproducible.

missing_space_en: two neighbouring words of a correct English sentence joined, to measure missing-space recall.
da_misspellings: the hand-written sentences in testsets/handwritten.py.

    python3 phase0/bench/build_extra_sets.py
"""
import json
import os
import random
import re
import sys

ROOT = os.path.join(os.path.dirname(__file__), "..")
sys.path.insert(0, ROOT)
from testsets.handwritten import DA_MISSPELLINGS  # noqa: E402

OUT = os.path.join(ROOT, "testsets")
PAIR = re.compile(r"(?<![\w'’.-])([a-z]{1,9}) ([a-z]{1,9})(?![\w'’-])")


def write(name, rows):
    with open(os.path.join(OUT, name + ".jsonl"), "w") as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    print(name, len(rows))


def missing_space():
    rng = random.Random(20261106)
    out, seen = [], set()
    for source, split, want in [("correct_en_dev", "dev", 200), ("correct_en_holdout", "test", 200)]:
        rows = [json.loads(line) for line in open(os.path.join(OUT, source + ".jsonl"))]
        rng.shuffle(rows)
        count = 0
        for row in rows:
            if count >= want:
                break
            text = row["text"]
            pairs = [
                m for m in PAIR.finditer(text)
                if (len(m.group(1)) > 1 or m.group(1) in "ai") and (len(m.group(2)) > 1 or m.group(2) in "ai")
            ]
            if not pairs:
                continue
            m = rng.choice(pairs)
            a, b = m.group(1), m.group(2)
            if len(a) + len(b) < 4 or a + b in seen:
                continue
            seen.add(a + b)
            out.append({
                "id": f"missing_space_en_{len(out)}", "set": "missing_space_en", "lang": "en",
                "text": text[:m.start()] + a + b + text[m.end():], "start": m.start(), "end": m.start() + len(a + b),
                "typo": a + b, "gold": f"{a} {b}", "split": split, "typo_is_valid_word": False,
            })
            count += 1
    write("missing_space_en", out)


def da_misspellings():
    out = []
    for i, (text, typo, gold) in enumerate(DA_MISSPELLINGS):
        assert text.count(typo) == 1, text
        start = text.index(typo)
        out.append({
            "id": f"da_misspellings_{i}", "set": "da_misspellings", "lang": "da", "text": text, "start": start,
            "end": start + len(typo), "typo": typo, "gold": gold, "split": "test", "typo_is_valid_word": False,
        })
    write("da_misspellings", out)


if __name__ == "__main__":
    missing_space()
    da_misspellings()
