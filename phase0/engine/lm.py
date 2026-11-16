"""Small-LM sentence scorers. The LM only ranks dictionary candidates; it never generates text.

score(texts) -> list of total log-probabilities (natural log) of each text, conditioned on a
start-of-document token. All candidate sentences for one flagged word go in one batch.
"""
import os, time
import numpy as np


class MLXScorer:
    def __init__(self, path):
        import mlx.core as mx
        from mlx_lm import load
        self.mx = mx
        self.model, self.tok = load(path)
        t = self.tok
        bos = getattr(t, "bos_token_id", None)
        if bos is None:
            bos = t.eos_token_id  # Qwen: <|endoftext|> separates documents in pre-training
        self.bos = bos
        self.name = os.path.basename(path.rstrip("/"))

    def encode(self, text):
        ids = self.tok.encode(text, add_special_tokens=False)
        return [self.bos] + list(ids)

    def _head(self, h):
        m = self.model
        if hasattr(m, "lm_head"):
            return m.lm_head(h)
        return m.model.embed_tokens.as_linear(h)

    def score(self, texts):
        """Log-prob of each text after the shared prefix (identical for all candidates, so it does
        not change the ranking). The shared prefix runs once; its KV cache is copied to every
        candidate, so each candidate only pays for its own tokens."""
        mx = self.mx
        from mlx_lm.models.cache import KVCache
        seqs = [self.encode(t) for t in texts]
        p = 0
        while all(len(s) > p for s in seqs) and len({s[p] for s in seqs}) == 1:
            p += 1
        p = max(1, min(p, min(len(s) for s in seqs) - 1))
        B = len(seqs)
        n_layers = len(self.model.layers)
        cache = [KVCache() for _ in range(n_layers)]
        hp = self.model.model(mx.array([seqs[0][:p]]), cache=cache)
        first = self._head(hp[:, -1:]).astype(mx.float32)[0, 0]
        first = first - mx.logsumexp(first)
        bcache = []
        for c in cache:
            k, v = c.keys_and_values()
            nc = KVCache()
            nc.state = (mx.repeat(k, B, axis=0), mx.repeat(v, B, axis=0), c.offset)
            bcache.append(nc)
        S = max(len(s) for s in seqs) - p
        arr = np.zeros((B, S), dtype=np.int32)
        mask = np.zeros((B, S), dtype=np.float32)
        for i, s in enumerate(seqs):
            arr[i, : len(s) - p] = s[p:]
            mask[i, : len(s) - p] = 1.0
        x = mx.array(arr)
        tot = first[x[:, 0]]
        if S > 1:
            h = self.model.model(x[:, :-1], cache=bcache)
            logits = self._head(h).astype(mx.float32)
            logp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
            tok_lp = mx.take_along_axis(logp, x[:, 1:, None], axis=-1).squeeze(-1)
            tot = tot + (tok_lp * mx.array(mask[:, 1:])).sum(axis=1)
        mx.eval(tot)
        return [float(v) for v in np.array(tot)]

    def score_full(self, texts):
        """Reference implementation: full-sentence log-prob (used for bits-per-character)."""
        mx = self.mx
        seqs = [self.encode(t) for t in texts]
        L = max(len(s) for s in seqs)
        pad = 0
        arr = np.full((len(seqs), L), pad, dtype=np.int32)
        mask = np.zeros((len(seqs), L - 1), dtype=np.float32)
        for i, s in enumerate(seqs):
            arr[i, : len(s)] = s
            mask[i, : len(s) - 1] = 1.0
        x = mx.array(arr)
        logits = self.model(x[:, :-1]).astype(mx.float32)
        logp = logits - mx.logsumexp(logits, axis=-1, keepdims=True)
        tgt = x[:, 1:]
        tok_lp = mx.take_along_axis(logp, tgt[..., None], axis=-1).squeeze(-1)
        tot = (tok_lp * mx.array(mask)).sum(axis=1)
        mx.eval(tot)
        return [float(v) for v in np.array(tot)]

    def peak_memory_mb(self):
        try:
            return self.mx.get_peak_memory() / 1e6
        except Exception:
            return self.mx.metal.get_peak_memory() / 1e6


class LlamaCppScorer:
    """llama.cpp via llama-cpp-python. Re-uses the shared prefix in the KV cache across candidates."""

    def __init__(self, path, n_ctx=256):
        from llama_cpp import Llama
        self.llm = Llama(model_path=path, n_ctx=n_ctx, n_gpu_layers=-1, logits_all=True, verbose=False,
                         n_batch=256)
        self.name = os.path.basename(path)
        self.bos = self.llm.token_bos()
        if self.bos is None or self.bos < 0:
            self.bos = self.llm.token_eos()

    def encode(self, text):
        return [self.bos] + self.llm.tokenize(text.encode("utf-8"), add_bos=False, special=False)

    def score(self, texts):
        seqs = [self.encode(t) for t in texts]
        # longest common prefix across all candidates is evaluated once
        p = 0
        while all(len(s) > p for s in seqs) and len({s[p] for s in seqs}) == 1:
            p += 1
        p = max(1, p)
        llm = self.llm
        llm.reset()
        llm.eval(seqs[0][:p])
        base_scores = np.array(llm.scores[: p], dtype=np.float32)
        base = 0.0
        for k in range(1, p):
            row = base_scores[k - 1]
            base += row[seqs[0][k]] - _lse(row)
        out = []
        for s in seqs:
            llm.n_tokens = p
            llm.eval(s[p:])
            sc = np.array(llm.scores[p - 1 : len(s) - 1], dtype=np.float32)
            lp = base
            for k in range(p, len(s)):
                row = sc[k - p]
                lp += row[s[k]] - _lse(row)
            out.append(float(lp))
        return out

    def peak_memory_mb(self):
        return float("nan")


def _lse(row):
    m = row.max()
    return m + np.log(np.exp(row - m).sum())


def load_scorer(spec):
    """spec: 'mlx:<path>' or 'llama:<path.gguf>'"""
    kind, path = spec.split(":", 1)
    return MLXScorer(path) if kind == "mlx" else LlamaCppScorer(path)
