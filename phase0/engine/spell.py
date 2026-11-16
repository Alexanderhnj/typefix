"""Phase-0 spell engine: dictionary check -> candidate generation -> feature extraction.

Ranking (with or without the LM) lives in engine/rank.py so weights can be tuned offline.
"""
import math, os, pickle, re, time
import jellyfish
from symspellpy import SymSpell, Verbosity

from .hun import Hunspell
from .keyboard import is_neighbour
from .lexicon import load as load_lexicon

HERE = os.path.dirname(__file__)
CACHE = os.path.join(HERE, "..", "data", "symspell.pkl")

VOWELS = set("aeiouyæøåéü")
APOSTROPHE_COST = 0.3      # dont -> don't
SPLIT_COST = 0.45          # wantto -> want to
CONTRACTION_FREQ = 100000.0  # per billion words, floor for don't / I'm / that's
SPLIT_MIN_FREQ = 300.0     # per billion words, both halves of a split
SPLIT_AUTO_FREQ = 600000.0  # auto-fix a split only if one half is a top-150 word ("want to", not "coffee shop")
DICT_EVIDENCE = 0.5        # a word only one language's dictionary knows counts half a stopword
EN_SENTENCE = 0.25         # p(Danish) below this = clearly English sentence
DIACRITIC = [set("aåæä"), set("oøö"), set("eéè"), set("uü")]

# Danish inflection endings that get glued onto English stems ("roadmappen", "dashboardet", "aligne").
# English-native endings (-s, -ed, -ing) are left to the English dictionary.
DA_SUFFIXES = sorted(["en", "et", "er", "ere", "erne", "ene", "e", "ede", "ens", "ets", "t",
                      "ernes", "enes", "eren", "ers"], key=len, reverse=True)
INFL = ("s", "e", "t", "n", "r", "en", "et", "er", "ne", "ns", "es", "ts", "ede", "ende")

EN_STOP = set("""the a an and or but of to in on at for with is are was were be been it this that you i we they he
she my your our their me us them not do does did have has had will would can could should what which who
when where how if so just about from up out all no yes there here than then very really also too because
get got let i'm it's don't can't i'll you're we're that's isn't""".split())
DA_STOP = set("""og i jeg det at en den til er som på de med han af for ikke der var mig sig men et har om vi min
havde ham hun nu over da fra du ud sin dem os op man hans hvor eller hvad skal selv her alle vil blev kunne
ind når være dog noget ville jo deres efter ned skulle denne end dette mit også under have dig anden hende
mine alt meget sit sine vor mod disse hvis din nogle hos blive mange ad bliver hendes været thi jer sådan
lige godt nok bare kan får ja nej tak""".split())


def lang_probs(text, skip=None, only_in=None):
    """Very small sentence-language detector: stopwords + Danish letters, plus (when `only_in` is given)
    words that only one language's dictionary knows, so "Thanks for the quick reply" reads as English
    without any stopword. Returns (p_en, p_da)."""
    en = da = 0.0
    for m in re.finditer(r"[A-Za-zæøåÆØÅ']+", text):
        w = m.group().lower()
        if skip and w == skip.lower():
            continue
        if m.group() == "I":
            # capital "I" is English mid-sentence; at sentence start it can be Danish "I morgen"
            start = not text[: m.start()].strip() or text[: m.start()].rstrip()[-1:] in ".!?"
            en += 1
            da += 0.5 if start else 0.0
            continue
        if w in EN_STOP:
            en += 1
        if w in DA_STOP:
            da += 1
        if any(ch in "æøå" for ch in w):
            da += 0.5
        elif only_in and len(w) >= 3 and w not in EN_STOP and w not in DA_STOP:
            lang = only_in(m.group())
            en += DICT_EVIDENCE if lang == "en" else 0.0
            da += DICT_EVIDENCE if lang == "da" else 0.0
    p_da = (da + 0.1) / (en + da + 0.2)
    return 1.0 - p_da, p_da


def weighted_cost(typed, cand):
    """Weighted OSA distance: cost of the user typing `typed` when they meant `cand`."""
    t, c = typed.lower(), cand.lower()
    n, m = len(c), len(t)
    INF = 1e9
    d = [[INF] * (m + 1) for _ in range(n + 1)]
    d[0][0] = 0.0
    for i in range(n + 1):
        for j in range(m + 1):
            if i == 0 and j == 0:
                continue
            best = INF
            if i > 0:  # user dropped c[i-1]
                dc = 0.6 if (i > 1 and c[i - 1] == c[i - 2]) or (i < n and c[i - 1] == c[i]) else 0.9
                best = min(best, d[i - 1][j] + dc)
            if j > 0:  # user inserted t[j-1]
                x = t[j - 1]
                prev = t[j - 2] if j > 1 else ""
                nxt = t[j] if j < m else ""
                if x == prev or x == nxt:
                    ic = 0.45
                elif (prev and is_neighbour(x, prev)) or (nxt and is_neighbour(x, nxt)):
                    ic = 0.6
                else:
                    ic = 1.0
                best = min(best, d[i][j - 1] + ic)
            if i > 0 and j > 0:
                a, b = c[i - 1], t[j - 1]
                if a == b:
                    sc = 0.0
                elif any(a in g and b in g for g in DIACRITIC):
                    sc = 0.4
                elif is_neighbour(a, b):
                    sc = 0.5
                elif a in VOWELS and b in VOWELS:
                    sc = 0.7
                elif {a, b} in ({"c", "k"}, {"c", "s"}, {"s", "z"}, {"d", "t"}, {"v", "w"}, {"g", "k"}, {"b", "p"}):
                    sc = 0.7
                else:
                    sc = 1.0
                best = min(best, d[i - 1][j - 1] + sc)
                if i > 1 and j > 1 and c[i - 1] == t[j - 2] and c[i - 2] == t[j - 1] and a != b:
                    best = min(best, d[i - 2][j - 2] + 0.55)
            d[i][j] = best
    return d[n][m]


def da_phonetic(w):
    w = w.lower()
    w = re.sub(r"^hv", "v", w)
    w = re.sub(r"^hj", "j", w)
    w = re.sub(r"(ss|t|s)ion", "sjon", w)
    for a, b in (("ph", "f"), ("th", "t"), ("ch", "sj"), ("x", "ks"), ("z", "s"), ("w", "v"), ("q", "k"),
                 ("dt", "t"), ("aa", "å"), ("é", "e")):
        w = w.replace(a, b)
    w = re.sub(r"c(?=[aouålrkt]|$)", "k", w)
    w = re.sub(r"c", "s", w)
    w = re.sub(r"(?<=[lnr])d(?=[^aeiouyæøå]|$)", "", w)
    w = re.sub(r"(.)\1+", r"\1", w)
    return w


def en_phonetic(w):
    try:
        return jellyfish.metaphone(w.lower())
    except Exception:
        return ""


class Engine:
    def __init__(self, verbose=True):
        t0 = time.perf_counter()
        self.h_en = [Hunspell("en_US"), Hunspell("en_GB")]
        self.h_da = Hunspell("da_DK")
        self.lex = load_lexicon()
        self.personal = set()
        self.open_compounds = False  # measured: costs more missed typos than it saves false flags
        if os.path.exists(CACHE):
            with open(CACHE, "rb") as f:
                self.sym, self.ph_en, self.ph_da = pickle.load(f)
        else:
            self.sym = SymSpell(max_dictionary_edit_distance=2, prefix_length=7)
            self.ph_en, self.ph_da = {}, {}
            for w, (fe, fd) in self.lex.items():
                self.sym.create_dictionary_entry(w, int((fe + fd) * 10) + 1)
                if fe > 0 and len(w) >= 3:
                    self.ph_en.setdefault(en_phonetic(w), []).append(w)
                if fd > 0 and len(w) >= 3:
                    self.ph_da.setdefault(da_phonetic(w), []).append(w)
            with open(CACHE, "wb") as f:
                pickle.dump((self.sym, self.ph_en, self.ph_da), f, protocol=pickle.HIGHEST_PROTOCOL)
        if verbose:
            print(f"engine loaded in {time.perf_counter() - t0:.1f}s, lexicon {len(self.lex)} words")

    # ---------- dictionary check ----------
    def valid_en(self, w):
        return any(h.spell(w) for h in self.h_en)

    def valid_da(self, w):
        return self.h_da.spell(w)

    def _valid_simple(self, w, p_da=0.5):
        """Returns why `w` is accepted ('personal', 'en', 'da', 'mixed') or None."""
        if w.lower() in self.personal:
            return "personal"
        if self.valid_en(w):
            return "en"
        if self.valid_da(w):
            return "da"
        if "'" in w:  # Danish genitive / clitic after apostrophe: "USA's", "Mac'en", "Peter's"
            base = w.split("'")[0]
            if base and (base.isupper() or self._valid_simple(base, p_da)):
                return "en"
        if p_da <= 0.55:
            return None
        lw = w.lower()
        if self.mixed_stem(lw):
            return "mixed"
        if self.open_compounds and len(lw) >= 9:  # Danish compounds Hunspell does not know
            for i in range(4, len(lw) - 3):
                a, rest = lw[:i], lw[i:]
                if not (self.valid_da(a) and self.freq(a)[1] >= 100):
                    continue
                for link in ("", "s", "e"):
                    if rest.startswith(link):
                        b = rest[len(link):]
                        if len(b) >= 4 and self.valid_da(b) and self.freq(b)[1] >= 100:
                            return "compound"
        return None

    def mixed_stem(self, lw):
        """English stem + Danish ending ("roadmappen" -> "roadmap", "reviewe" -> "review")."""
        for s in DA_SUFFIXES:
            if len(lw) - len(s) >= 4 and lw.endswith(s):
                stem = lw[: -len(s)]
                for st in (stem, stem[:-1] if len(stem) > 4 and stem[-1] == stem[-2] else None):
                    if st and self.valid_en(st) and (len(st) >= 6 or not self.valid_da(st)) \
                            and (self.freq(st)[0] >= 300 or len(st) >= 6):
                        return st
        return None

    def is_valid(self, w, p_da=0.5):
        """Returns the reason the word is accepted, or None if it is unknown."""
        r = self._valid_simple(w, p_da)
        if r:
            return r
        if w.endswith(".") and self._valid_simple(w[:-1], p_da):
            return "abbrev"
        if "-" in w.strip("-"):
            parts = [p for p in w.split("-") if p]
            return "hyphen" if all(p.isupper() or self._valid_simple(p, p_da) for p in parts) else None
        if "." in w:
            ok = self._valid_simple(w.replace(".", ""), p_da) or all(
                self._valid_simple(p, p_da) for p in w.split(".") if p)
            return "abbrev" if ok else None
        return None

    def classify(self, word, text="", end=None):
        """Full per-word decision. Returns (status, p_en, p_da) with status 'ok' | 'unknown' | 'suspicious'."""
        p_en, p_da = lang_probs(text, skip=word, only_in=self.only_in) if text and text != word else (0.5, 0.5)
        reason = self.is_valid(word, p_da)
        if reason is None and end is not None and text[end:end + 1] == ".":
            reason = self.is_valid(word + ".", p_da)
        if reason is None:
            return "unknown", p_en, p_da
        if reason in ("da", "mixed") and self.suspicious(word, p_en, p_da, reason=reason):
            return "suspicious", p_en, p_da
        if reason == "da" and p_da < EN_SENTENCE and self.english_lookalike(word):
            return "suspicious", p_en, p_da
        return "ok", p_en, p_da

    def only_in(self, w):
        """'en' or 'da' when exactly one language's dictionary knows the word, else None."""
        if w[:1].isupper():  # names say little about the language
            return None
        ve, vd = self.valid_en(w), self.valid_da(w)
        return "en" if ve and not vd else "da" if vd and not ve else None

    def english_lookalike(self, word):
        """A Danish-only word in a clearly English sentence that is one cheap edit from a common
        English word ("eb" -> "be", "dont" -> "don't"). Suggest-only, like the other suspicious words."""
        if word[:1].isupper() or word.lower() in self.personal:
            return False
        return any(c["ve"] and c["cost"] <= 0.6 and c["fe"] >= 1000 for c in self.candidates(word))

    def freq(self, w):
        return self.lex.get(w.lower(), (0.0, 0.0))

    # ---------- candidates ----------
    def _symspell(self, w, max_ed=2, limit=60):
        res = self.sym.lookup(w, Verbosity.ALL, max_edit_distance=max_ed, include_unknown=False,
                              transfer_casing=False)
        res.sort(key=lambda r: (r.distance, -r.count))
        return [r.term for r in res if r.term != w][:limit]

    def _compound_candidates(self, w):
        """Danish compounds: fix one half of a compound and re-validate the whole with Hunspell."""
        out = set()
        if len(w) < 8:
            return out
        for i in range(3, len(w) - 2):
            p, s = w[:i], w[i:]
            p_ok = self.h_da.spell(p) and self.freq(p)[1] > 50
            s_ok = self.h_da.spell(s) and self.freq(s)[1] > 50
            if p_ok and not s_ok and len(s) >= 3:
                for c in self._symspell(s, 1, 5):
                    if self.freq(c)[1] > 0 and self.h_da.spell(p + c):
                        out.add(p + c)
            elif s_ok and not p_ok and len(p) >= 3:
                for c in self._symspell(p, 1, 5):
                    if self.freq(c)[1] > 0 and self.h_da.spell(c + s):
                        out.add(c + s)
            if len(out) > 12:
                break
        return out

    def candidates(self, word):
        """Returns list of dicts with features for each candidate correction of `word`."""
        lw = word.lower()
        cands = {}
        for c in self._symspell(lw):
            cands[c] = "symspell"
        for c in self.ph_en.get(en_phonetic(lw), [])[:200]:
            if c != lw and abs(len(c) - len(lw)) <= 3:
                cands.setdefault(c, "phonetic")
        for c in self.ph_da.get(da_phonetic(lw), [])[:200]:
            if c != lw and abs(len(c) - len(lw)) <= 3:
                cands.setdefault(c, "phonetic")
        for c in self._compound_candidates(lw):
            cands.setdefault(c, "compound")
        ke, kd = en_phonetic(lw), da_phonetic(lw)
        out = self._apostrophe_candidates(lw) + self._split_candidates(lw)
        seen = {d["word"].lower() for d in out}
        for c, src in cands.items():
            if c in seen:
                continue
            ve, vd = self.valid_en(c), self.valid_da(c)
            if not (ve or vd):
                continue
            cost = weighted_cost(lw, c)
            if cost > 2.6:
                continue
            fe, fd = self.freq(c)
            if src == "compound" and fd == 0:
                parts = [self.freq(c[:i])[1] for i in range(3, len(c) - 2)]
                fd = 0.5  # unseen compound: small floor frequency
            out.append(dict(word=c, cost=round(cost, 3), fe=fe, fd=fd, ve=ve, vd=vd, src=src,
                            phon=int(en_phonetic(c) == ke or da_phonetic(c) == kd)))
        out.sort(key=lambda d: (d["cost"], -(d["fe"] + d["fd"])))
        return out[:40]

    def _apostrophe_candidates(self, lw):
        """Missing apostrophe: dont -> don't, im -> I'm, thats -> that's."""
        out = []
        for i in range(1, len(lw)):
            c = lw[:i] + "'" + lw[i:]
            for form in (c, "I" + c[1:] if c.startswith("i'") else None):
                if form and self.valid_en(form):
                    fe = max(self.freq(c)[0], CONTRACTION_FREQ)  # the frequency list has few contractions
                    out.append(dict(word=form, cost=APOSTROPHE_COST, fe=fe, fd=0.0, ve=True, vd=False,
                                    src="apostrophe", phon=1))
                    break
        return out

    def _split_candidates(self, lw):
        """Missing space: wantto -> want to, inthe -> in the, alot -> a lot. Both parts must be common
        English words; one-letter parts only for 'a' and 'I'."""
        out = []
        if len(lw) < 3:
            return out
        for i in range(1, len(lw)):
            a, b = lw[:i], lw[i:]
            if (len(a) == 1 and a not in "ai") or (len(b) == 1 and b not in "ai"):
                continue
            fa, fb = self.freq(a)[0], self.freq(b)[0]
            if fa < SPLIT_MIN_FREQ or fb < SPLIT_MIN_FREQ:
                continue
            a2, b2 = ("I" if a == "i" else a), ("I" if b == "i" else b)
            if self.valid_en(a2) and self.valid_en(b2):
                out.append(dict(word=f"{a2} {b2}", cost=SPLIT_COST, fe=min(fa, fb), fd=0.0, ve=True, vd=False,
                                src="split", phon=0))
        return out

    # ---------- "valid but suspicious" (wrong Danish compounds such as egenlig / desvære / importnat) ----------
    def suspicious(self, word, p_en=0.5, p_da=0.5, reason="da", ratio=300.0, min_common=3000.0, max_own=150.0,
                   max_cost=1.0):
        """A word accepted only as a Danish (compound) form or as English stem + Danish ending, that is rare,
        and one cheap edit away from a far more common word in the sentence's language mix.
        Suggest-only, never auto-fixed."""
        lw = word.lower()
        if len(lw) < 5 or word[:1].isupper() or lw in self.personal:
            return None
        stem = None
        if reason == "mixed":
            stem, max_cost = self.mixed_stem(lw), min(max_cost, 0.6)
        mix = lambda f: f[0] * p_en + f[1] * p_da
        own = mix(self.freq(lw))
        if own > max_own:
            return None
        best = None
        for c in self._symspell(lw, 1, 30):
            if any(lw == c + x for x in INFL) or lw == "u" + c or not (self.valid_da(c) or self.valid_en(c)):
                continue
            if stem and c in {stem + x for x in ("", "s", "es", "ed", "d", "ing", "er", "ers")}:
                continue  # the user meant the English word with a Danish ending
            cf = mix(self.freq(c))
            if cf >= min_common and cf >= ratio * max(own, 1.0):
                cost = weighted_cost(lw, c)
                if cost <= max_cost and (best is None or cf > best[1]):
                    best = (c, cf)
        return best[0] if best else None


def match_case(src, cand):
    if src.isupper() and len(src) > 1:
        return cand.upper()
    if src[:1].isupper():
        return cand[:1].upper() + cand[1:]
    return cand
