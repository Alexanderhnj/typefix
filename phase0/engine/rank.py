"""Combines edit cost, frequency, phonetic match and (optional) LM score into one confidence."""
import math

DEFAULT_W = dict(cost=3.0, freq=1.0, phon=0.5, lm=0.0)


def logfreq(c, p_en, p_da):
    return math.log10(1.0 + c["fe"] * p_en + c["fd"] * p_da)


def base_score(c, p_en, p_da, w=DEFAULT_W):
    return -w["cost"] * c["cost"] + w["freq"] * logfreq(c, p_en, p_da) + w["phon"] * c["phon"]


def rank(cands, p_en, p_da, w=DEFAULT_W, lm=None):
    """cands: feature dicts; lm: optional {word: logprob}. Returns [(word, score, prob)] best first."""
    if not cands:
        return []
    scores = []
    if lm:
        top = max(lm.values())
        floor = min(lm.values()) - 3.0
    for c in cands:
        s = base_score(c, p_en, p_da, w)
        if lm and w["lm"]:
            s += w["lm"] * (lm.get(c["word"], floor) - top)
        scores.append((c["word"], s))
    scores.sort(key=lambda x: -x[1])
    m = scores[0][1]
    z = sum(math.exp(s - m) for _, s in scores)
    return [(wd, s, math.exp(s - m) / z) for wd, s in scores]
