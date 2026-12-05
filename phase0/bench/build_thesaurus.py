"""Builds the bundled English thesaurus (Resources/thesaurus_en.txt) from WordNet 3.1.

Usage: python3 phase0/bench/build_thesaurus.py /path/to/wordnet/dict

The folder needs WordNet's data.* and index.* files, plus its exception lists (noun.exc, verb.exc, adj.exc;
adje.exc is accepted too). WordNet 3.1 is under the WordNet License (Princeton), which allows shipping it with the
notice in Resources/Dictionaries/WordNet_license.txt.

What goes in, for each word Typefix may offer other words for:
- the other words of each of its meanings (synsets), most common meaning first,
- for adjectives, the words of the closely similar meanings ("big": large, huge, enormous),
- for verbs, the more exact ways to do the same thing in the first two meanings ("walk": stroll, march, hike) and
  the general word ("travel"),
and only words common enough to be worth offering (the frequencies in lexicon_en.tsv). The model picks the ones
that fit the sentence, so a meaning that does not fit falls away there.

Lines:  word<TAB>pos<TAB>meaning|meaning|...   where a meaning is comma-separated words
        =form<TAB>word[,word]<TAB>pos            irregular forms ("ran" is "run"), for the words listed
"""
import math, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
RES = os.path.join(HERE, "..", "..", "app", "Packages", "TypefixEngine", "Sources", "TypefixEngine", "Resources")
LEXICON = os.path.join(RES, "lexicon_en.tsv")
OUT = os.path.join(RES, "thesaurus_en.txt")

POS = {"noun": "n", "verb": "v", "adj": "a", "adv": "r"}
HEAD_MIN = 60.0      # a word must be at least this common to be looked up
SYN_MIN = 100.0      # and a word at least this common to be offered
MAX_SENSES = {"n": 5, "v": 6, "a": 6, "r": 4}
MAX_PER_SENSE = 14
WORD = re.compile(r"^[a-z]+(-[a-z]+)?$")


def load_freq():
    freq = {}
    with open(LEXICON, encoding="utf-8") as f:
        for line in f:
            w, n = line.rstrip("\n").split("\t")
            freq[w] = float(n)
    return freq


def read_data(path):
    """offset -> (pos, [words], [(symbol, offset, pos)])"""
    out = {}
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            if line.startswith("  "):
                continue  # licence header
            head = line.split(" | ", 1)[0].split()
            offset, ss_type, w_cnt = head[0], head[2], int(head[3], 16)
            words, i = [], 4
            for _ in range(w_cnt):
                w = re.sub(r"\(.*\)$", "", head[i]).lower()  # "big(a)": adjective markers
                words.append(w)
                i += 2
            p_cnt = int(head[i]); i += 1
            ptrs = []
            for _ in range(p_cnt):
                sym, off, pos, st = head[i:i + 4]
                ptrs.append((sym, off, "a" if pos == "s" else pos, st))
                i += 4
            out[offset] = (ss_type, words, ptrs)
    return out


def read_index(path):
    """lemma -> [offsets], most common meaning first."""
    out = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("  "):
                continue
            parts = line.split()
            lemma, synset_cnt, p_cnt = parts[0], int(parts[2]), int(parts[3])
            offsets = parts[4 + p_cnt + 2:]
            assert len(offsets) == synset_cnt, line
            out[lemma] = offsets
    return out


def read_sense_tags(path):
    """How often each word was seen in each of its meanings in WordNet's tagged texts: (word, pos, offset) -> count,
    and per word the total and the number of meanings. "silver" is nearly always the metal, so it is a poor other
    word for "bright", however common it is."""
    tags, total, meanings = {}, {}, {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            key, offset, _, count = line.split()
            lemma, rest = key.split("%", 1)
            pos = "nvaraa"[int(rest[0]) - 1] if rest[0] in "12345" else None
            if pos is None:
                continue
            lemma = lemma.lower()
            tags[(lemma, pos, offset)] = int(count)
            total[lemma] = total.get(lemma, 0) + int(count)
            meanings[lemma] = meanings.get(lemma, 0) + 1
    return tags, total, meanings


def main(dict_dir):
    freq = load_freq()
    data = {p: read_data(os.path.join(dict_dir, "data." + name)) for name, p in POS.items()}
    index = {p: read_index(os.path.join(dict_dir, "index." + name)) for name, p in POS.items()}
    tags, total_tags, meanings = read_sense_tags(os.path.join(dict_dir, "index.sense"))

    def in_meaning(w, pos, off, linked=False):
        """How good an other word `w` is in this meaning: how common it is, and how much of its use is this
        meaning. None for a word of a related meaning that WordNet's texts use often, but never in that meaning
        ("cock" or "process" for walk)."""
        seen, all_uses = tags.get((w, pos, off), 0), total_tags.get(w, 0)
        if linked and seen == 0 and all_uses >= 5:
            return None
        share = (seen + 0.5) / (all_uses + 0.5 * meanings.get(w, 1))
        return math.log10(max(freq.get(w, 0), 1)) + 2 * math.log10(share)

    def common(w, floor):
        return WORD.match(w) is not None and freq.get(w, 0) >= floor

    def members(pos, off):
        return data[pos][off][1] if off in data[pos] else []

    exceptions = {}
    for name in ("noun", "verb", "adj", "adje"):
        path = os.path.join(dict_dir, name + ".exc")
        if os.path.exists(path):
            with open(path, encoding="utf-8") as f:
                for line in f:
                    parts = line.split()
                    if len(parts) >= 2:
                        exceptions.setdefault(parts[0], set()).update(l for p in parts[1:] for l in p.split(","))

    def inflected(w, words):
        """"bigger" next to "big", "huts" next to "hut": a form of a word already there, not another word."""
        if exceptions.get(w, set()) & words:
            return True
        for end, back in (("s", ""), ("es", ""), ("ies", "y"), ("er", ""), ("est", ""), ("r", ""), ("st", ""),
                          ("ier", "y"), ("iest", "y"), ("ed", ""), ("d", ""), ("ing", ""), ("ing", "e")):
            if w.endswith(end) and len(w) > len(end) + 2:
                stem = w[: -len(end)] + back
                if stem in words or (len(stem) > 2 and stem[-1] == stem[-2] and stem[:-1] in words):
                    return True
        return False

    lines, listed = [], set()
    for pos in "nvar":
        for lemma, offsets in index[pos].items():
            if not common(lemma, HEAD_MIN):
                continue
            senses = []
            for rank, off in enumerate(offsets[:MAX_SENSES[pos]]):
                ss_type, words, ptrs = data[pos][off]
                # the meaning's own words, the ones most used in this meaning first
                found = sorted((w for w in words if w != lemma), key=lambda w: -in_meaning(w, pos, off))
                # then words of related meanings, the same way: they are many, and only the common ones help
                extra = []
                if pos == "a":
                    # head adjectives point at their similar meanings, satellites at their head; "also see"
                    # links the everyday words ("happy": glad, cheerful, joyful)
                    for sym, o, p, _ in ptrs:
                        if sym in ("&", "^") and p == "a":
                            extra += [(0, in_meaning(w, "a", o, linked=True), w) for w in members("a", o)]
                if pos == "v" and rank < 2:
                    # the more exact ways first ("walk": stroll, march), the general word ("travel") last
                    for sym, o, p, _ in ptrs:
                        if sym in ("~", "@", "$") and p == "v":
                            extra += [("~$@".index(sym), in_meaning(w, "v", o, linked=True), w) for w in members("v", o)]
                found += [w for _, _, w in sorted((x for x in extra if x[1] is not None), key=lambda x: (x[0], -x[1]))]
                seen, words_out = {lemma}, []
                for w in found:
                    if w not in seen and common(w, SYN_MIN) and not inflected(w, seen):
                        seen.add(w)
                        words_out.append(w)
                if words_out:
                    senses.append(words_out[:MAX_PER_SENSE])
            # a word that only repeats an earlier meaning adds nothing
            kept, used = [], set()
            for s in senses:
                s = [w for w in s if w not in used]
                if s:
                    kept.append(s)
                    used.update(s)
            if kept:
                lines.append(f"{lemma}\t{pos}\t" + "|".join(",".join(s) for s in kept))
                listed.add((lemma, pos))
                listed.update((w, pos) for s in kept for w in s)

    forms = []
    for name, pos in (("noun", "n"), ("verb", "v"), ("adj", "a")):
        path = os.path.join(dict_dir, name + ".exc")
        if not os.path.exists(path) and name == "adj":
            path = os.path.join(dict_dir, "adje.exc")
        with open(path, encoding="utf-8") as f:
            for line in f:
                parts = line.split()
                if len(parts) < 2:
                    continue
                form = parts[0]
                lemmas = [l for p in parts[1:] for l in p.split(",") if (l, pos) in listed]
                if lemmas and WORD.match(form) and form not in lemmas:
                    forms.append(f"={form}\t{','.join(lemmas)}\t{pos}")

    header = [
        "# English thesaurus for Typefix, built from WordNet 3.1 by phase0/bench/build_thesaurus.py. Do not edit by hand.",
        "# WordNet 3.1 Copyright 2011 by Princeton University. All rights reserved. Used under the WordNet License,",
        "# see Dictionaries/WordNet_license.txt. THE DATABASE IS PROVIDED \"AS IS\" WITHOUT WARRANTIES OF ANY KIND.",
        "# word<TAB>pos<TAB>meaning|meaning (comma-separated words, most common meaning first); =form<TAB>word<TAB>pos",
    ]
    with open(OUT, "w", encoding="utf-8") as f:
        f.write("\n".join(header + sorted(forms) + sorted(lines)) + "\n")
    print(f"{len(lines)} entries, {len(forms)} irregular forms -> {OUT} ({os.path.getsize(OUT) // 1024} KB)")


if __name__ == "__main__":
    main(sys.argv[1])
