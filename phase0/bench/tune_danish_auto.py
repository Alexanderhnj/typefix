"""When a Danish fix can be applied on its own: precision and coverage of simple rules."""
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
W, A = 3.0, 1.0
def feats(r):
    sc = []
    for c in r["cands"]:
        lm = c["lm"] if c["lm"] is not None else -60
        sc.append((lm - W * c["cost"] - A * (0 if c["apple"] >= 0 else 1), c))
    sc.sort(key=lambda x: -x[0])
    best, c = sc[0]
    second = sc[1][0] if len(sc) > 1 else best - 99
    return dict(ok=c["w"] == r["gold"], margin=best - second, gain=(c["lm"] or -60) - r["lmOrig"], cost=c["cost"],
                cap=r["typo"][:1].isupper(), n=len(r["typo"]))
for name in ("synth_da", "synth_da_holdout", "da_common"):
    fs = [feats(r) for r in rows if r["set"] == name]
    print(name, len(fs))
    for m in (2, 3, 4, 5, 6):
        for g in (0, 4, 8):
            for cmax in (1.0, 1.5):
                sel = [f for f in fs if f["margin"] >= m and f["gain"] >= g and f["cost"] <= cmax and not f["cap"] and f["n"] >= 4]
                ok = sum(f["ok"] for f in sel)
                if sel: print("  margin>=%d gain>=%d cost<=%.1f: auto %.1f%% precision %.1f%% (%d wrong)" % (m, g, cmax, 100 * len(sel) / len(fs), 100 * ok / len(sel), len(sel) - ok))
