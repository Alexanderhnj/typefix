"""Builds the near-miss typo corpus: words one or two slips from what was meant, in whole sentences.

    python3 phase0/bench/build_near_corpus.py [path/to/libhunspell]

Writes testsets/near_en.jsonl (generated, half dev and half test) and testsets/near_user_en.jsonl
(hand-written). The generated typos follow how people slip on a keyboard: a missed key, a neighbour key,
two letters swapped, a doubled or dropped double letter, a wrong vowel, a missing space, and two of those
at once. Short everyday words ("hafe", "eb", "whic") are in on purpose: they are the hardest. Typos that
are words themselves ("form" for "from") are left out here; the real-word sets cover those.
"""
import ctypes, json, os, random, sys, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.join(HERE, "..")
OUT = os.path.join(ROOT, "testsets")
RES = os.path.join(ROOT, "..", "app", "Packages", "TypefixEngine", "Sources", "TypefixEngine", "Resources")

LIB_PATHS = [sys.argv[1]] if len(sys.argv) > 1 else [
    "/opt/homebrew/opt/hunspell/lib/libhunspell-1.7.dylib", "/usr/lib/x86_64-linux-gnu/libhunspell-1.7.so.0"]


def load_lib():
    for p in LIB_PATHS:
        if os.path.exists(p):
            lib = ctypes.CDLL(p)
            lib.Hunspell_create.restype = ctypes.c_void_p
            lib.Hunspell_create.argtypes = [ctypes.c_char_p, ctypes.c_char_p]
            lib.Hunspell_spell.restype = ctypes.c_int
            lib.Hunspell_spell.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
            return lib
    sys.exit("no libhunspell; pass its path")


LIB = load_lib()
DICTS = []
for name in ("en_US", "en_GB", "da_DK"):
    d = os.path.join(RES, "Dictionaries", name)
    DICTS.append(LIB.Hunspell_create((d + ".aff").encode(), (d + ".dic").encode()))
EXTRA = {l.strip().lower() for l in open(os.path.join(RES, "words_en.txt"), encoding="utf-8")
         if l.strip() and not l.startswith("#")}


def valid(w):
    if w.lower() in EXTRA:
        return True
    return any(LIB.Hunspell_spell(h, w.encode("utf-8")) for h in DICTS)


ROWS = [("qwertyuiop", 0.0), ("asdfghjkl", 0.25), ("zxcvbnm", 0.75)]
POS = {k: (c + off, float(r)) for r, (keys, off) in enumerate(ROWS) for c, k in enumerate(keys)}
NEIGHBOURS = {k: [o for o in POS if o != k and ((POS[k][0] - POS[o][0]) ** 2 + (POS[k][1] - POS[o][1]) ** 2) ** 0.5 <= 1.2]
              for k in POS}
VOWELS = "aeiouy"


def slip(w, rng, first_ok):
    """One keyboard slip, or None. The first letter is only touched when `first_ok`."""
    lo = 0 if first_ok else 1
    if len(w) - lo < 1:
        return None
    op = rng.choices(["delete", "neighbour", "transpose", "double", "undouble", "insert", "vowel"],
                     [0.24, 0.22, 0.18, 0.08, 0.08, 0.10, 0.10])[0]
    i = rng.randrange(lo, len(w))
    if op == "delete":
        return w[:i] + w[i + 1:], op
    if op == "neighbour":
        nb = NEIGHBOURS.get(w[i])
        return (w[:i] + rng.choice(nb) + w[i + 1:], op) if nb else None
    if op == "transpose":
        if i + 1 >= len(w) or w[i] == w[i + 1]:
            return None
        return w[:i] + w[i + 1] + w[i] + w[i + 2:], op
    if op == "double":
        return w[:i] + w[i] + w[i:], op
    if op == "undouble":
        pairs = [j for j in range(max(lo, 1), len(w)) if w[j] == w[j - 1]]
        if not pairs:
            return None
        j = rng.choice(pairs)
        return w[:j] + w[j + 1:], op
    if op == "insert":
        nb = NEIGHBOURS.get(w[i])
        return (w[:i] + rng.choice(nb) + w[i:], op) if nb else None
    if w[i] not in VOWELS:
        return None
    return w[:i] + rng.choice([v for v in VOWELS if v != w[i]]) + w[i + 1:], op


def make(w, nxt, rng):
    """(typo, gold, op, edits) for word `w` (followed by `nxt`, or None), or None."""
    kind = rng.choices(["one", "two", "space"], [0.62, 0.26, 0.12])[0]
    if kind == "space":
        if not nxt or not nxt.isalpha() or not nxt.islower():
            return None
        t = w + nxt
        return (t, w + " " + nxt, "space", 1) if not valid(t) else None
    first_ok = rng.random() < 0.12
    r = slip(w, rng, first_ok)
    if not r:
        return None
    t, op = r
    if kind == "two":
        r2 = slip(t, rng, False)
        if not r2 or len(r2[0]) < 2:
            return None
        t, op = r2[0], op + "+" + r2[1]
    if t == w or len(t) < 2 or valid(t) or valid(t.capitalize()):
        return None
    return t, w, op, 1 if kind == "one" else 2


def words_of(s):
    """(start, end, word) for plain lower-case words."""
    out, i = [], 0
    for part in s.split(" "):
        core = part.strip(".,;:!?\"()")
        if core and core.isalpha() and core.islower() and core.isascii():
            a = i + part.find(core)
            out.append((a, a + len(core), core))
        i += len(part) + 1
    return out


def generated():
    sentences = []
    for name in ("correct_en", "correct_en_dev"):
        for line in open(os.path.join(OUT, name + ".jsonl"), encoding="utf-8"):
            sentences.append(json.loads(line)["text"])
    sentences += HAND_SENTENCES
    rng = random.Random(2026)
    items = []
    # Each source sentence belongs to one split, so dev and test never share a sentence (or an identical text).
    for rep in range(2):
        for s in sentences:
            ws = words_of(s)
            if not ws:
                continue
            for _ in range(6):
                k = rng.randrange(len(ws))
                a, b, w = ws[k]
                if len(w) < 2 or not valid(w):
                    continue
                nxt = ws[k + 1] if k + 1 < len(ws) and ws[k + 1][0] == b + 1 else None
                r = make(w, nxt[2] if nxt else None, rng)
                if not r:
                    continue
                t, gold, op, edits = r
                end = nxt[1] if op == "space" else b
                text = s[:a] + t + s[end:]
                n = len(items)
                items.append(dict(id=f"near_en_{n}", set="near_en", lang="en", text=text, start=a, end=a + len(t),
                                  typo=t, gold=gold, op=op, edits=edits, split="dev" if zlib.crc32(s.encode()) % 2 == 0 else "test"))
                break
    return items


# Sentences in the way people write at work and in chat, so the corpus is not only textbook English.
HAND_SENTENCES = [
    "I have a meeting with the team tomorrow morning.",
    "It will be fine, which makes sense to me.",
    "Can you send me the latest version of the deck before lunch?",
    "We should probably wait until the numbers come in next week.",
    "I think the new design looks much better than the old one.",
    "Let me know if you have any questions about the contract.",
    "The customer wants to know when the order will arrive.",
    "I just pushed the fix, so the build should be green again.",
    "Thanks for the quick reply, I really appreciate it.",
    "We are going to launch the website on Monday if everything works.",
    "Could you take a look at the pricing page when you have time?",
    "I would rather keep it simple and ship something this week.",
    "She said the meeting was moved to three because of the client.",
    "Please make sure the invoice goes out before the end of the month.",
    "I was thinking we could grab dinner after work on Friday.",
    "The app crashes when you open the settings and change the language.",
    "My flight got delayed, so I will join the call from the airport.",
    "Do you know if they already signed the agreement?",
    "We need to hire someone who knows the market really well.",
    "I am not sure that this is the right way to do it.",
    "There is a small problem with the last payment from the bank.",
    "Honestly I think we should talk to more customers first.",
    "He wrote that the dashboard is much faster than before.",
    "Remember to bring your laptop and the charger to the office.",
    "What time works best for you on Thursday afternoon?",
    "The report is almost done, I only need to check the figures.",
    "If you have a minute, I would love your feedback on this.",
    "They told us the delivery would take about two weeks.",
    "We could also try a different approach and see what happens.",
    "I forgot to mention that the office is closed tomorrow.",
    "Our goal is to double the number of users before summer.",
    "The weather was great, so we went for a long walk.",
    "Please let everyone know that the deadline has changed.",
    "I really enjoyed working with you on this project.",
    "Something went wrong with the export, I will look into it.",
    "Would it be possible to move our call to next week?",
    "The kids are already asleep, so I have some time tonight.",
    "We just signed our first big customer, which is great news.",
    "I believe the problem is in the way we store the data.",
    "Their team has been very helpful during the whole process.",
]

# Hand-written near misses of the kind people report: (sentence, typo, what was meant).
NEAR_USER = [
    ("I hafe a meeting at ten.", "hafe", "have"),
    ("We hvae to leave soon.", "hvae", "have"),
    ("I ahve no idea what happened.", "ahve", "have"),
    ("It will eb fine.", "eb", "be"),
    ("That would eb great, thanks.", "eb", "be"),
    ("The one whic I sent you yesterday.", "whic", "which"),
    ("I don't know wich one is better.", "wich", "which"),
    ("It makes no sence to wait.", "sence", "sense"),
    ("It doesn't make sens to me.", "sens", "sense"),
    ("I will do it tomorow morning.", "tomorow", "tomorrow"),
    ("Can you snd me the file?", "snd", "send"),
    ("I think tht we should go.", "tht", "that"),
    ("I think taht we should go.", "taht", "that"),
    ("We need to tlak about it.", "tlak", "talk"),
    ("Let me konw when you are ready.", "konw", "know"),
    ("I dont knwo what to say.", "knwo", "know"),
    ("Thanks for your hlep with this.", "hlep", "help"),
    ("The meeitng starts at nine.", "meeitng", "meeting"),
    ("I was waitng for your reply.", "waitng", "waiting"),
    ("I relaly like the new version.", "relaly", "really"),
    ("It is realy good.", "realy", "really"),
    ("Do you hve a minute?", "hve", "have"),
    ("We shuold talk later.", "shuold", "should"),
    ("I wuold love to join.", "wuold", "would"),
    ("They cna start on Monday.", "cna", "can"),
    ("I jsut saw your message.", "jsut", "just"),
    ("Wehn are you coming home?", "Wehn", "When"),
    ("Waht do you think about it?", "Waht", "What"),
    ("I can't fidn the document.", "fidn", "find"),
    ("This is teh best option.", "teh", "the"),
    ("We wnet to the office early.", "wnet", "went"),
    ("Did you get my emial?", "emial", "email"),
    ("Please chekc the numbers again.", "chekc", "check"),
    ("I will be thre in five minutes.", "thre", "there"),
    ("I'm on my wya to the office.", "wya", "way"),
    ("The price is to hihg for us.", "hihg", "high"),
    ("Can you call me bakc later?", "bakc", "back"),
    ("I need to buy soem milk.", "soem", "some"),
    ("We have a lto of work today.", "lto", "lot"),
    ("Let's meet aftre lunch.", "aftre", "after"),
    ("I am so tierd today.", "tierd", "tired"),
    ("He sayd it would be ready.", "sayd", "said"),
    ("She allways says that.", "allways", "always"),
    ("We beleive in the product.", "beleive", "believe"),
    ("I am realy sory about that.", "sory", "sorry"),
    ("Thank yuo for the update.", "yuo", "you"),
    ("I will chek it tonight.", "chek", "check"),
    ("The new feture is live.", "feture", "feature"),
    ("Can we schedual a call?", "schedual", "schedule"),
    ("I hope evrything is fine.", "evrything", "everything"),
    ("We shoud start soon.", "shoud", "should"),
    ("This is the frist version.", "frist", "first"),
    ("Let me thnk about it.", "thnk", "think"),
    ("I sent it yesteday.", "yesteday", "yesterday"),
    ("The custmer was happy.", "custmer", "customer"),
    ("We need more informaton.", "informaton", "information"),
    ("It is a goood idea.", "goood", "good"),
    ("I'll be therre soon.", "therre", "there"),
    ("Do you wnat to come?", "wnat", "want"),
    ("I'm not shure about that.", "shure", "sure"),
    ("I wantto go home.", "wantto", "want to"),
    ("Thanks forthe help.", "forthe", "for the"),
    ("We met inthe morning.", "inthe", "in the"),
    ("I will sendit tonight.", "sendit", "send it"),
    ("Let me knowif it works.", "knowif", "know if"),
    ("It wasa great day.", "wasa", "was a"),
    ("Can youcall me?", "youcall", "you call"),
    ("I thinkwe should go.", "thinkwe", "think we"),
    ("It's not a big dela.", "dela", "deal"),
    ("I'll look intot it.", "intot", "into"),
    ("We lauched the app today.", "lauched", "launched"),
    ("The bulid failed again.", "bulid", "build"),
    ("Please reveiw the pull request.", "reveiw", "review"),
    ("I'll updaet the docs.", "updaet", "update"),
    ("The deisgn looks great.", "deisgn", "design"),
    ("Let's discus it on Monday.", "discus", "discuss"),
    ("It's alredy done.", "alredy", "already"),
    ("I'm probaly late.", "probaly", "probably"),
    ("We definitly need it.", "definitly", "definitely"),
    ("The resluts are good.", "resluts", "results"),
]


def hand():
    items = []
    for k, (s, t, g) in enumerate(NEAR_USER):
        a = s.find(t)
        assert a >= 0 and s.count(t) == 1, (s, t)
        items.append(dict(id=f"near_user_en_{k}", set="near_user_en", lang="en", text=s, start=a, end=a + len(t),
                          typo=t, gold=g, split="test", typo_is_valid_word=valid(t)))
    return items


def write(name, rows):
    with open(os.path.join(OUT, name + ".jsonl"), "w", encoding="utf-8") as f:
        for r in rows:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    print(f"{name}: {len(rows)}")


if __name__ == "__main__":
    near = generated()
    write("near_en", near)
    from collections import Counter
    print("  edits:", Counter(r["edits"] for r in near), " ops:", Counter(r["op"].split("+")[0] for r in near).most_common())
    print("  short words (<= 4 letters):", sum(len(r["gold"]) <= 4 for r in near))
    user = hand()
    write("near_user_en", user)
    print("  typos that are words:", [r["typo"] for r in user if r["typo_is_valid_word"]])
