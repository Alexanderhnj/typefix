"""Builds the combined English + Danish frequency lexicon used for SymSpell candidates.

English: SymSpell's frequency_dictionary_en_82_765.txt (MIT; derived from SCOWL + Google Books Ngrams).
Danish:  OpenSubtitles 2018 word counts (hermitdave/FrequencyWords, content CC-BY-SA-4.0) filtered by
         the Stavekontrolden Hunspell dictionary, plus wordfreq's Danish list (data CC-BY-SA-4.0).
         Phase-0 only: the Danish frequency source must be replaced or cleared before shipping.
Frequencies are normalised to "per billion tokens" so the two languages are comparable.
"""
import os, math, json
from functools import lru_cache

HERE = os.path.dirname(__file__)
DATA = os.path.join(HERE, "..", "data")
OUT = os.path.join(DATA, "lexicon.tsv")


def build():
    import symspellpy, wordfreq
    from .hun import Hunspell
    da = Hunspell("da_DK")
    en_path = os.path.join(os.path.dirname(symspellpy.__file__), "frequency_dictionary_en_82_765.txt")
    en = {}
    for line in open(en_path, encoding="utf-8"):
        w, c = line.split()
        en[w] = int(c)
    tot_en = sum(en.values())
    da_counts = {}
    for line in open(os.path.join(DATA, "freq", "da_full.txt"), encoding="utf-8"):
        parts = line.split()
        if len(parts) != 2:
            continue
        w, c = parts[0], int(parts[1])
        if c < 3:
            break  # file is sorted by count
        if not w.isalpha() or w != w.lower():
            continue
        if da.spell(w):
            da_counts[w] = da_counts.get(w, 0) + c
    tot_da = sum(da_counts.values())
    # wordfreq Danish words not in the subtitle list (written-language coverage)
    for w in wordfreq.top_n_list("da", 10**6):
        if w.isalpha() and w not in da_counts and da.spell(w):
            da_counts[w] = max(1, int(wordfreq.word_frequency(w, "da") * tot_da))
    rows = {}
    for w, c in en.items():
        rows.setdefault(w, [0.0, 0.0])[0] = c / tot_en * 1e9
    for w, c in da_counts.items():
        rows.setdefault(w, [0.0, 0.0])[1] = c / tot_da * 1e9
    with open(OUT, "w", encoding="utf-8") as f:
        for w, (fe, fd) in rows.items():
            f.write(f"{w}\t{fe:.3f}\t{fd:.3f}\n")
    print("lexicon:", len(rows), "words; en:", len(en), "da:", len(da_counts))


@lru_cache(maxsize=1)
def load():
    """Returns dict word -> (freq_en_per_billion, freq_da_per_billion)."""
    if not os.path.exists(OUT):
        build()
    lex = {}
    for line in open(OUT, encoding="utf-8"):
        w, fe, fd = line.rstrip("\n").split("\t")
        lex[w] = (float(fe), float(fd))
    return lex


if __name__ == "__main__":
    build()
