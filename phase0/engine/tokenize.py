"""Word tokenizer: finds checkable words and skips URLs, emails, numbers and code-like tokens."""
import re

_CHUNK = re.compile(r"\S+")
_EDGE = ".,;:!?\"()[]{}«»“”„‘’'…*/\\<>|"
_URL = re.compile(r"(://|^www\.|\.(com|dk|org|net|io|se|no|de|uk|ai|app|dev)(/|$))", re.I)
_CAMEL = re.compile(r"[a-zæøå][A-ZÆØÅ]")
LETTERS = re.compile(r"^[A-Za-zÀ-ÖØ-öø-ÿ'\-.]+$")


def tokens(text):
    """Yields (start, end, word, kind) where kind is 'word' or 'skip'. Offsets are str indices."""
    text = text.replace("’", "'")
    for m in _CHUNK.finditer(text):
        s, e = m.start(), m.end()
        while s < e and text[s] in _EDGE:
            s += 1
        while e > s and text[e - 1] in _EDGE:
            e -= 1
        if s >= e:
            continue
        w = text[s:e]
        kind = "word"
        if "@" in w or _URL.search(w) or any(ch.isdigit() for ch in w) or "_" in w:
            kind = "skip"
        elif _CAMEL.search(w) and not w[1:].islower():
            kind = "skip"  # camelCase / iPhone-style
        elif w.isupper() and len(w) <= 6:
            kind = "skip"  # acronyms
        elif not LETTERS.match(w) or not any(ch.isalpha() for ch in w):
            kind = "skip"
        yield s, e, w, kind
