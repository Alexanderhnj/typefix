"""Builds the real-word mistake test sets: a typo that is itself a valid English word ("I wan to",
"there car", "as intend"). These are invisible to a dictionary check, so only context can catch them.

  realword_en          tuning: sentences en_s[1500:2500] (the same ones as correct_en), one mistake each
  realword_en_holdout  testing: sentences en_s[4500:6000] (the same ones as correct_en_holdout)
  realword_user        hand-written, the way the maintainer actually types

Rows: {"id","set","lang","text","start","end","typo","gold","kind"}; start/end are code-point offsets.
"""
import json, os, random, re, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from engine.hun import Hunspell
from engine.keyboard import NEIGHBOURS
from bench.build_testsets import load_tatoeba, write

H = [Hunspell("en_US"), Hunspell("en_GB")]
FREQ = {}
for line in open(os.path.join(os.path.dirname(__file__), "..", "..", "app", "Packages", "TypefixEngine", "Sources",
                              "TypefixEngine", "Resources", "lexicon_en.tsv"), encoding="utf-8"):
    w, f = line.rstrip("\n").split("\t")
    FREQ[w] = float(f)


def valid(w):
    return w in ("a", "i", "o") or any(h.spell(w) for h in H)


# Word pairs people mix up, both directions
CONFUSIONS = [
    ("there", "their"), ("there", "they're"), ("their", "they're"), ("your", "you're"), ("its", "it's"),
    ("then", "than"), ("to", "too"), ("were", "where"), ("were", "we're"), ("where", "wear"),
    ("whose", "who's"), ("lose", "loose"), ("affect", "effect"), ("accept", "except"),
    ("weather", "whether"), ("quite", "quiet"), ("advice", "advise"), ("of", "off"), ("hear", "here"),
    ("know", "now"), ("no", "know"), ("passed", "past"), ("by", "buy"), ("piece", "peace"),
    ("led", "lead"), ("brake", "break"), ("site", "sight"), ("principal", "principle"),
    ("which", "witch"), ("whole", "hole"), ("write", "right"), ("week", "weak"), ("a", "an"),
    ("then", "them"), ("from", "form"), ("it", "is"), ("in", "on"), ("and", "an"), ("the", "they"),
]
CONF = {}
for a, b in CONFUSIONS:
    CONF.setdefault(a, []).append(b)
    CONF.setdefault(b, []).append(a)

INFLECT = [("ed", ""), ("d", ""), ("s", ""), ("es", ""), ("ing", ""), ("ing", "e"), ("ly", ""), ("er", "")]


def corruptions(w, rng):
    """All real-word mistakes for `w`, by kind."""
    out = {"missing": set(), "confusion": set(), "form": set(), "swap": set(), "key": set(), "extra": set()}
    for i in range(len(w)):
        out["missing"].add(w[:i] + w[i + 1:])
    for i in range(len(w) - 1):
        out["swap"].add(w[:i] + w[i + 1] + w[i] + w[i + 2:])
    for i, ch in enumerate(w):
        for n in NEIGHBOURS.get(ch, []):
            if n in "æøå":
                continue
            out["key"].add(w[:i] + n + w[i + 1:])
            out["extra"].add(w[:i] + n + w[i:])
            out["extra"].add(w[:i + 1] + n + w[i + 1:])
    out["confusion"] = set(CONF.get(w, []))
    for suf, add in INFLECT:  # intended -> intend, wants -> want, using -> use
        if w.endswith(suf) and len(w) - len(suf) >= 2:
            out["form"].add(w[:-len(suf)] + add)
    for k in out:
        out[k] = {c for c in out[k] if c and c != w and valid(c)}
    return out


WEIGHTS = [("missing", 4), ("confusion", 3), ("form", 2), ("swap", 1), ("key", 1), ("extra", 1)]


def realword(sentences, n, prefix, rng):
    rows = []
    for s in sentences:
        if len(rows) >= n:
            break
        words = [(m.start(), m.end(), m.group()) for m in re.finditer(r"[A-Za-z']+", s)]
        # lower-case words only (a capitalised word mid-sentence is usually a name)
        words = [(a, b, w) for a, b, w in words if w.islower() or (a == 0 and w[1:].islower())]
        rng.shuffle(words)
        for a, b, w in words:
            lw = w.lower()
            options = corruptions(lw, rng)
            kinds = [(k, wt) for k, wt in WEIGHTS if options[k]]
            if not kinds:
                continue
            kind = rng.choices([k for k, _ in kinds], [wt for _, wt in kinds])[0]
            typo = rng.choice(sorted(options[kind]))
            if w[0].isupper():
                typo = typo[0].upper() + typo[1:]
            rows.append(dict(id=f"{prefix}{len(rows)}", set=prefix.rstrip("_"), lang="en",
                             text=s[:a] + typo + s[b:], start=a, end=a + len(typo), typo=typo, gold=w, kind=kind))
            break
    return rows


# How the maintainer types: (sentence with mistakes, [(typo, gold), ...]); every listed mistake becomes one row.
USER = [
    ("okay I wan to test out if it actually works as intend o not",
     [("wan", "want"), ("intend", "intended"), ("o", "or")]),
    ("I think there going to be late for the meeting", [("there", "they're")]),
    ("Your welcome to join us tomorrow", [("Your", "You're")]),
    ("Its a really nice day today", [("Its", "It's")]),
    ("I would of done it if I had the time", [("of", "have")]),
    ("Thanks for you help with the launch", [("you", "your")]),
    ("Can you send me the fil when you have a moment", [("fil", "file")]),
    ("I no what you mean, but it is not that simple", [("no", "know")]),
    ("We need to finish this befor Friday", [("befor", "before")]),
    ("Let me know if you wan me to take a look", [("wan", "want")]),
    ("It was better then I expected", [("then", "than")]),
    ("They left there bags in the car", [("there", "their")]),
    ("I will be their in ten minutes", [("their", "there")]),
    ("Did you get the email form the bank?", [("form", "from")]),
    ("I am not sure weather it works", [("weather", "whether")]),
    ("The update should not effect the users", [("effect", "affect")]),
    ("I have to much to do this week", [("to", "too")]),
    ("This is a grate idea", [("grate", "great")]),
    ("Can you check if the test pass now", [("pass", "passes")]),
    ("We should of tested it first", [("of", "have")]),
    ("I need to by a new charger", [("by", "buy")]),
    ("He dose not know about it yet", [("dose", "does")]),
    ("I want to make sure it work on every app", [("work", "works")]),
    ("Please let me now when it is done", [("now", "know")]),
    ("I did not except that answer", [("except", "expect")]),
    ("Who's car is parked outside?", [("Who's", "Whose")]),
    ("The meeting is on the same tine as yesterday", [("tine", "time")]),
    ("I can here you now", [("here", "hear")]),
    ("We where at the office all day", [("where", "were")]),
    ("Thank you for the advise", [("advise", "advice")]),
    ("I am going to the shop, do you need anything form there?", [("form", "from")]),
    ("It has been a long day and I am tried", [("tried", "tired")]),
    ("She is the one who sad it", [("sad", "said")]),
    ("I will sent it to you later", [("sent", "send")]),
    ("Did you see the massage I sent?", [("massage", "message")]),
]


def user_rows():
    rows = []
    for s, mistakes in USER:
        for typo, gold in mistakes:
            m = re.search(r"(?<![A-Za-z'])" + re.escape(typo) + r"(?![A-Za-z'])", s)
            assert m, (s, typo)
            # only rows whose typo is a valid word belong here
            if not valid(typo.lower()):
                continue
            rows.append(dict(id=f"realword_user_{len(rows)}", set="realword_user", lang="en", text=s,
                             start=m.start(), end=m.end(), typo=typo, gold=gold, kind="user"))
    return rows


def main():
    en_s = load_tatoeba("eng", 6000)
    write("realword_en", realword(en_s[1500:2500], 600, "realword_en_", random.Random(11)))
    write("realword_en_holdout", realword(en_s[4500:6000], 800, "realword_en_holdout_", random.Random(12)))
    write("realword_user", user_rows())


if __name__ == "__main__":
    main()
