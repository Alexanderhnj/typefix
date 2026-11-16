"""Builds all Phase-0 test sets as JSONL in testsets/.

Typo items:   {"id","set","lang","text","start","end","typo","gold","split"}
Correct text: {"id","set","lang","text"}  (every word token must stay unflagged)
"""
import json, os, random, re, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.hun import Hunspell
from engine.keyboard import NEIGHBOURS
from engine.tokenize import tokens
from testsets.handwritten import MINE, DA_COMMON, MIXED_TYPO, MIXED_CORRECT, EN_USER

ROOT = os.path.join(os.path.dirname(__file__), "..")
OUT = os.path.join(ROOT, "testsets")
rng = random.Random(42)
H = {n: Hunspell(n) for n in ("en_US", "en_GB", "da_DK")}


def valid_any(w):
    return any(h.spell(w) for h in H.values())


def bmp(s):
    return all(ord(ch) < 0x10000 for ch in s)


def load_tatoeba(code, n_needed):
    rows = []
    for line in open(os.path.join(ROOT, "data", "corpus", f"{code}_sentences.tsv"), encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) != 3:
            continue
        s = parts[2].strip()
        n = len(s.split())
        if 6 <= n <= 20 and bmp(s) and '"' not in s:
            rows.append(s)
    rng.shuffle(rows)
    seen, out = set(), []
    for s in rows:
        if s.lower() not in seen:
            seen.add(s.lower())
            out.append(s)
        if len(out) >= n_needed:
            break
    return out


def make_typo(w):
    """Returns (typo, op) or None. Never touches the first letter."""
    for _ in range(30):
        op = rng.choices(["sub_neighbour", "delete", "transpose", "insert_double", "insert_neighbour"],
                         [0.25, 0.25, 0.2, 0.15, 0.15])[0]
        i = rng.randrange(1, len(w))
        if op == "sub_neighbour":
            nb = NEIGHBOURS.get(w[i])
            if not nb:
                continue
            t = w[:i] + rng.choice(nb) + w[i + 1:]
        elif op == "delete":
            t = w[:i] + w[i + 1:]
        elif op == "transpose":
            if i + 1 >= len(w) or w[i] == w[i + 1]:
                continue
            t = w[:i] + w[i + 1] + w[i] + w[i + 2:]
        elif op == "insert_double":
            t = w[:i] + w[i] + w[i:]
        else:
            nb = NEIGHBOURS.get(w[i])
            if not nb:
                continue
            t = w[:i] + rng.choice(nb) + w[i:]
        if t != w and not valid_any(t):
            return t, op
    return None


def synth(sentences, lang, n, prefix, hun):
    items = []
    for s in sentences:
        cands = [(a, b, w) for a, b, w, k in tokens(s) if k == "word" and w.isalpha() and w.islower()
                 and len(w) >= 4 and hun.spell(w)]
        if not cands:
            continue
        a, b, w = rng.choice(cands)
        r = make_typo(w)
        if not r:
            continue
        t, op = r
        text = s[:a] + t + s[b:]
        items.append(dict(id=f"{prefix}{len(items)}", set=prefix.rstrip("_"), lang=lang, text=text,
                          start=a, end=a + len(t), typo=t, gold=w, op=op,
                          split="dev" if len(items) % 5 < 2 else "test"))
        if len(items) >= n:
            break
    return items


def from_hand(rows, setname, lang_fn):
    items, dropped = [], []
    for k, (s, t, g) in enumerate(rows):
        if t is None:
            continue
        a = s.find(t)
        assert a >= 0 and s.count(t) == 1, (s, t)
        items.append(dict(id=f"{setname}_{k}", set=setname, lang=lang_fn(s), text=s, start=a,
                          end=a + len(t), typo=t, gold=g, split="test",
                          typo_is_valid_word=valid_any(t)))
    return items


def write(name, rows):
    with open(os.path.join(OUT, name + ".jsonl"), "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"{name}: {len(rows)}")


def main():
    en_s = load_tatoeba("eng", 6000)
    da_s = load_tatoeba("dan", 6000)
    write("synth_en", synth(en_s[:1200], "en", 400, "synth_en_", H["en_US"]))
    write("synth_da", synth(da_s[:1200], "da", 400, "synth_da_", H["da_DK"]))
    write("correct_en", [dict(id=f"correct_en_{i}", set="correct_en", lang="en", text=s)
                         for i, s in enumerate(en_s[1500:2500])])
    write("correct_da", [dict(id=f"correct_da_{i}", set="correct_da", lang="da", text=s)
                         for i, s in enumerate(da_s[1500:2500])])
    write("correct_en_dev", [dict(id=f"correct_en_dev_{i}", set="correct_en_dev", lang="en", text=s)
                             for i, s in enumerate(en_s[2500:3000])])
    write("correct_da_dev", [dict(id=f"correct_da_dev_{i}", set="correct_da_dev", lang="da", text=s)
                             for i, s in enumerate(da_s[2500:3000])])
    # Held-out sets: built from sentences never looked at while developing the engine rules.
    global rng
    rng = random.Random(7)
    write("synth_en_holdout", synth(en_s[3000:4500], "en", 500, "synth_en_holdout_", H["en_US"]))
    write("synth_da_holdout", synth(da_s[3000:4500], "da", 500, "synth_da_holdout_", H["da_DK"]))
    write("correct_en_holdout", [dict(id=f"correct_en_holdout_{i}", set="correct_en_holdout", lang="en", text=s)
                                 for i, s in enumerate(en_s[4500:6000])])
    write("correct_da_holdout", [dict(id=f"correct_da_holdout_{i}", set="correct_da_holdout", lang="da", text=s)
                                 for i, s in enumerate(da_s[4500:6000])])
    write("correct_mixed", [dict(id=f"correct_mixed_{i}", set="correct_mixed", lang="mixed", text=s)
                            for i, s in enumerate(MIXED_CORRECT)])
    da_markers = re.compile(r"\b(jeg|det|er|vi|du|har|ikke|og|på|til|med|kan|for|af)\b|[æøå]", re.I)
    write("mine", from_hand(MINE, "mine", lambda s: "mixed" if da_markers.search(s) else "en"))
    write("da_common", from_hand(DA_COMMON, "da_common", lambda s: "da"))
    write("mixed_typo", from_hand(MIXED_TYPO, "mixed_typo", lambda s: "mixed"))
    write("en_user", from_hand(EN_USER, "en_user", lambda s: "en"))
    # Wikipedia list of common English misspellings (isolated words, no context)
    wiki = []
    for line in open(os.path.join(ROOT, "data", "corpus", "wiki_misspellings.txt"), encoding="utf-8"):
        line = line.strip()
        if "->" not in line:
            continue
        t, g = line.split("->", 1)
        t, g = t.strip(), g.strip()
        if "," in g or " " in g or not t.isalpha() or not g.isalpha() or t[0].isupper() or g[0].isupper():
            continue
        if valid_any(t) or not (H["en_US"].spell(g) or H["en_GB"].spell(g)):
            continue
        wiki.append(dict(id=f"wiki_en_{len(wiki)}", set="wiki_en", lang="en", text=t, start=0, end=len(t),
                         typo=t, gold=g, split="dev" if len(wiki) % 5 < 2 else "test"))
    write("wiki_en", wiki)
    for name, rows in (("mine", MINE), ("da_common", DA_COMMON)):
        acc = [t for s, t, g in rows if t and valid_any(t)]
        print(f"  {name}: typos accepted by Hunspell as valid words: {acc}")


if __name__ == "__main__":
    main()
