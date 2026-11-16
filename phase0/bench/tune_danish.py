"""Tune the Danish candidate ranking on dumps from `engine-cli dadump`."""
import json, sys, itertools
rows = [json.loads(l) for l in open(sys.argv[1])]
def ev(rows, key):
    n = len(rows); t1 = t3 = cov = 0
    for r in rows:
        cs = [c for c in r["cands"]]
        if any(c["w"] == r["gold"] for c in cs): cov += 1
        ranked = sorted(cs, key=key(r))
        ws = [c["w"] for c in ranked]
        if ws[:1] == [r["gold"]]: t1 += 1
        if r["gold"] in ws[:3]: t3 += 1
    return n, cov / n, t1 / n, t3 / n
def apple(r): return lambda c: (c["apple"] if c["apple"] >= 0 else 99, c["cost"])
def cost(r): return lambda c: (c["cost"], c["apple"] if c["apple"] >= 0 else 99)
def mix(w, a=0.0):
    def f(r):
        return lambda c: -((c["lm"] if c["lm"] is not None else -60) - w * c["cost"] - a * (0 if c["apple"] >= 0 else 1))
    return f
sets = {}
for r in rows: sets.setdefault(r["set"], []).append(r)
for name, rs in sets.items():
    print(name, "n %d coverage %.1f%%" % (len(rs), 100 * ev(rs, apple)[1]))
    for label, k in [("apple order", apple), ("cost", cost)] + [("lm-%.1f*cost" % w, mix(w)) for w in (1, 2, 3, 4, 5)] + \
                    [("lm-%.1f*cost-%.1f*notapple" % (w, a), mix(w, a)) for w in (2, 3, 4) for a in (1, 2)]:
        n, cov, t1, t3 = ev(rs, k)
        print("  %-28s top-1 %.1f%%  top-3 %.1f%%" % (label, 100 * t1, 100 * t3))

print("--- without the model")
def nolm(b, a):
    def f(r):
        return lambda c: c["cost"] + a * (0 if c["apple"] >= 0 else 1) + b * (c["apple"] if c["apple"] >= 0 else 15)
    return f
for name, rs in sets.items():
    print(name)
    for b in (0, 0.03, 0.06, 0.1):
        for a in (0, 0.3, 0.6, 1.0):
            n, cov, t1, t3 = ev(rs, nolm(b, a))
            print("  b %.2f a %.1f top-1 %.1f%% top-3 %.1f%%" % (b, a, 100 * t1, 100 * t3))
