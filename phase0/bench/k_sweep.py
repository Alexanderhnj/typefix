"""How many LM-scored candidates (K) are needed? Re-uses the cached LM scores, keeping only the
top-K candidates of the no-LM ranking (plus the word as written), then re-tunes and re-scores."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import bench.evaluate as E
from engine.rank import rank

_orig_lm_for = E.lm_for
K = 6


def lm_for_k(r, tag, name, ctx):
    d, orig = _orig_lm_for(r, tag, name, ctx)
    if d:
        keep = [w for w, _, _ in rank(r["cands"], r["p_en"], r["p_da"])][:K]
        d = {w: v for w, v in d.items() if w in keep} or None
    return d, orig


E.lm_for = lm_for_k
SETS = ["mine", "mixed_typo", "da_common", "synth_en_holdout", "synth_da_holdout"]
base = E.Config("engine"); base.w, _ = E.tune_weights(base, E.DEV_SETS)
print("K | config | top-1 " + " / ".join(SETS) + " | auto cov EN/DA held-out | wrong auto EN/DA held-out")
for k in (2, 3, 4, 5, 6):
    K = k
    for tag in ("gemma3_1b", "qwen3_06b", "smollm2_360m"):
        for ctx in ("right3", "full"):
            c = E.Config(f"{tag} {ctx}", tag, ctx); c.w, _ = E.tune_weights(c, E.CTX_DEV); c.w_iso = base.w
            E.tune_auto(c)
            t = {n: E.eval_typos(c, n) for n in SETS}
            w = [E.eval_correct(c, n)["auto_wrong"] for n in ("correct_en_holdout", "correct_da_holdout")]
            print(f"{k} | {tag} {ctx} | " + " / ".join(f"{t[n]['top1']*100:.1f}" for n in SETS) +
                  f" | {t['synth_en_holdout']['auto_cov']*100:.1f} / {t['synth_da_holdout']['auto_cov']*100:.1f} | {w[0]} / {w[1]}", flush=True)
