"""Builds the Danish near-miss corpus, the same way as the English one (build_near_corpus.py).

    python3 phase0/bench/build_near_da.py [path/to/libhunspell]

Writes testsets/near_da.jsonl (generated from correct_da and correct_da_dev, half dev and half test by source
sentence; the holdout sentences are not used) and testsets/near_user_da.jsonl (hand-written). Slips follow the
Danish Mac keyboard, with æ, ø and å next to l, p and the rest.
"""
import json, os, random, sys, zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import build_near_corpus as en  # noqa: E402  (loads Hunspell and the dictionaries)

OUT = en.OUT
ROWS = [("qwertyuiopå", 0.0), ("asdfghjklæø", 0.25), ("zxcvbnm", 0.75)]
POS = {k: (c + off, float(r)) for r, (keys, off) in enumerate(ROWS) for c, k in enumerate(keys)}
en.NEIGHBOURS = {k: [o for o in POS if o != k and ((POS[k][0] - POS[o][0]) ** 2 + (POS[k][1] - POS[o][1]) ** 2) ** 0.5 <= 1.2]
                 for k in POS}
en.VOWELS = "aeiouyæøå"


def words_of(s):
    """(start, end, word) for plain lower-case words, Danish letters included."""
    out, i = [], 0
    for part in s.split(" "):
        core = part.strip(".,;:!?\"()'«»")
        if core and core.isalpha() and core.islower():
            a = i + part.find(core)
            out.append((a, a + len(core), core))
        i += len(part) + 1
    return out


HAND_SENTENCES = [
    "Jeg har et møde med holdet i morgen tidlig.",
    "Kan du sende mig den nyeste version inden frokost?",
    "Vi skal nok vente til tallene kommer i næste uge.",
    "Jeg synes det nye design ser meget bedre ud.",
    "Sig til hvis du har spørgsmål til kontrakten.",
    "Kunden vil gerne vide hvornår ordren kommer.",
    "Tak for det hurtige svar, det sætter jeg pris på.",
    "Vi lancerer hjemmesiden på mandag hvis alt virker.",
    "Kan du lige kigge på siden når du har tid?",
    "Hun sagde at mødet var rykket til klokken tre.",
    "Husk at tage din computer og opladeren med på kontoret.",
    "Hvornår passer det dig bedst på torsdag?",
    "Rapporten er næsten færdig, jeg mangler kun at tjekke tallene.",
    "Jeg glemte at sige at kontoret er lukket i morgen.",
    "Vejret var godt, så vi gik en lang tur.",
    "Der er et lille problem med den sidste betaling.",
    "Jeg tror ikke at det er den rigtige måde at gøre det på.",
    "Børnene sover allerede, så jeg har lidt tid i aften.",
    "Vi har lige fået vores første store kunde.",
    "Kunne vi flytte vores opkald til næste uge?",
]

NEAR_USER = [
    ("Jge kommer lidt senere i dag.", "Jge", "Jeg"),
    ("Det er ikek så slemt.", "ikek", "ikke"),
    ("Kan du komme mde i morgen?", "mde", "med"),
    ("Hvd tænker du om det?", "Hvd", "Hvad"),
    ("Jeg tror dte virker nu.", "dte", "det"),
    ("Det gik rigitgt godt.", "rigitgt", "rigtigt"),
    ("Tak for hjæpen med flytningen.", "hjæpen", "hjælpen"),
    ("Vi ses i morgne.", "morgne", "morgen"),
    ("Jeg har ikke tdi lige nu.", "tdi", "tid"),
    ("Kan vi mødes på fredga?", "fredga", "fredag"),
    ("Det var en god ide at spøre.", "spøre", "spørge"),
    ("Jeg sender filen sneere.", "sneere", "senere"),
    ("Hun er altid så sød ved børnenen.", "børnenen", "børnene"),
    ("Mødet er flyttet til klokekn ti.", "klokekn", "klokken"),
    ("Jeg skal lige tjeke tallene.", "tjeke", "tjekke"),
    ("Har du set min besked?", "set", "set"),
    ("Vi har travlt på arbejdt.", "arbejdt", "arbejdet"),
    ("Det er en rigtig god løsnign.", "løsnign", "løsning"),
    ("Jeg glæder mig til wekenden.", "wekenden", "weekenden"),
    ("Kan du huske hvad hun sagede?", "sagede", "sagde"),
    ("Vi skal bruge flere oplysnigner.", "oplysnigner", "oplysninger"),
    ("Jeg er lidt træt i dga.", "dga", "dag"),
    ("Det er ikke så vigitgt.", "vigitgt", "vigtigt"),
    ("Hvornår kommer du hjeem?", "hjeem", "hjem"),
    ("Tusind tak for gaven.", "gaven", "gaven"),
    ("Kunden var meget tilfreds med resultatte.", "resultatte", "resultatet"),
    ("Jeg ringer til dig efter frokots.", "frokots", "frokost"),
    ("Det kan godt være at vi skal vente.", "godt", "godt"),
    ("Vi har brug for en ny plna.", "plna", "plan"),
    ("Jeg forstår ikke hvad du mener med det.", "mener", "mener"),
    ("Han skrev at det var fædrigt.", "fædrigt", "færdigt"),
    ("Kan du sende mig adressne?", "adressne", "adressen"),
    ("Jeg skal hente bønrene klokken fire.", "bønrene", "børnene"),
    ("Det var en dejlig aftne.", "aftne", "aften"),
    ("Vi snakkes ved sneere.", "sneere", "senere"),
    ("Jeg håber alt er godt mde dig.", "mde", "med"),
    ("Har du hørt fra hende igne?", "igne", "igen"),
    ("Jeg har glemt min kode til computeren.", "kode", "kode"),
    ("Det er altså ikke min skydl.", "skydl", "skyld"),
    ("Tak for i går, det var hyggeigt.", "hyggeigt", "hyggeligt"),
    ("Vi må hellere komme afsted nu.", "afsted", "afsted"),
]


def generated():
    sentences = []
    for name in ("correct_da", "correct_da_dev"):
        for line in open(os.path.join(OUT, name + ".jsonl"), encoding="utf-8"):
            sentences.append(json.loads(line)["text"])
    sentences += HAND_SENTENCES
    rng = random.Random(2027)
    items = []
    for rep in range(2):
        for s in sentences:
            ws = words_of(s)
            if not ws:
                continue
            for _ in range(6):
                k = rng.randrange(len(ws))
                a, b, w = ws[k]
                if len(w) < 2 or not en.valid(w):
                    continue
                nxt = ws[k + 1] if k + 1 < len(ws) and ws[k + 1][0] == b + 1 else None
                r = en.make(w, nxt[2] if nxt else None, rng)
                if not r:
                    continue
                t, gold, op, edits = r
                end = nxt[1] if op == "space" else b
                text = s[:a] + t + s[end:]
                items.append(dict(id=f"near_da_{len(items)}", set="near_da", lang="da", text=text, start=a,
                                  end=a + len(t), typo=t, gold=gold, op=op, edits=edits,
                                  split="dev" if zlib.crc32(s.encode()) % 2 == 0 else "test"))
                break
    return items


def hand():
    items = []
    for s, t, g in NEAR_USER:
        if t == g:
            continue  # a correct word in the list by mistake would only test nothing
        a = s.find(t)
        assert a >= 0 and s.count(t) == 1, (s, t)
        items.append(dict(id=f"near_user_da_{len(items)}", set="near_user_da", lang="da", text=s, start=a,
                          end=a + len(t), typo=t, gold=g, split="test", typo_is_valid_word=en.valid(t)))
    return items


if __name__ == "__main__":
    from collections import Counter
    near = generated()
    en.write("near_da", near)
    print("  edits:", Counter(r["edits"] for r in near), " splits:", Counter(r["split"] for r in near))
    user = hand()
    en.write("near_user_da", user)
    print("  typos that are words:", [r["typo"] for r in user if r["typo_is_valid_word"]])
