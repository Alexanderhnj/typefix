"""Danish Mac (ISO) keyboard geometry, used for neighbour-key costs and synthetic typos."""
import math

ROWS = [("qwertyuiopå", 0.0), ("asdfghjklæø", 0.25), ("zxcvbnm", 0.75)]
POS = {}
for r, (keys, off) in enumerate(ROWS):
    for c, k in enumerate(keys):
        POS[k] = (c + off, float(r))


def dist(a, b):
    a, b = a.lower(), b.lower()
    if a not in POS or b not in POS:
        return 99.0
    (x1, y1), (x2, y2) = POS[a], POS[b]
    return math.hypot(x1 - x2, y1 - y2)


def is_neighbour(a, b):
    return a.lower() != b.lower() and dist(a, b) <= 1.2


NEIGHBOURS = {k: [o for o in POS if is_neighbour(k, o)] for k in POS}
