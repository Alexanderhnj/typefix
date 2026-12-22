# Phase 0: spell engine proof (no UI)

Command-line harness that measures our engine against Apple's `NSSpellChecker` on English,
Danish and mixed Danish/English text. Results: `reports/results.md` (tables) and
`reports/phase0_report.md` (summary and recommendation).

## Layout

| Path | What |
|---|---|
| `engine/hun.py` | ctypes wrapper over libhunspell (same C library the Swift app would link) |
| `engine/lexicon.py` | builds the combined EN + DA frequency list for SymSpell |
| `engine/tokenize.py` | word tokenizer (skips URLs, emails, numbers, code-like tokens, acronyms) |
| `engine/keyboard.py` | Danish Mac keyboard geometry (neighbour keys) |
| `engine/spell.py` | dictionary check, mixed-language rules, "suspicious valid word" rule, candidates, weighted edit cost, phonetic keys |
| `engine/rank.py` | combines edit cost + frequency + phonetic match + LM score into one confidence |
| `engine/lm.py` | small-LM scorers (MLX with shared-prefix KV cache; llama.cpp) |
| `baseline/apple_spell.swift` | Apple baseline CLI (JSONL in/out) |
| `testsets/handwritten.py` | your words, common Danish misspellings, mixed sentences |
| `bench/build_testsets.py` | builds all test sets into `testsets/*.jsonl` |
| `bench/build_wrongword.py` | builds `testsets/wrongword_en.jsonl` (one wrong word in each sentence, all spelled right) and `wrongword_correct_en.jsonl` (the same sentences without the mistake) |
| `bench/build_extra_sets.py` | builds `testsets/missing_space_en.jsonl` and `testsets/da_misspellings.jsonl` |
| `bench/extract.py` | runs the engine over all sets and caches candidate features |
| `bench/run_apple.py` | runs the Apple baseline |
| `bench/lmscore.py`, `bench/run_lms.sh` | scores candidates with each model |
| `bench/evaluate.py` | tunes weights on the dev split, writes `reports/results.md` |
| `bench/k_sweep.py` | accuracy when fewer candidates are scored by the model |
| `bench/latency_k.py`, `bench/run_latk.sh`, `bench/latency_idle.py` | model latency by number of candidates, and after idle pauses |

## Re-run everything

```bash
cd phase0 && source ../.venv/bin/activate
python bench/build_testsets.py
swiftc -O -o baseline/apple_spell baseline/apple_spell.swift
python bench/extract.py
python bench/run_apple.py
bench/run_lms.sh
python bench/evaluate.py
python bench/k_sweep.py
bench/run_latk.sh
```

Downloaded data (dictionaries, corpora, models) lives in `data/` and `models/` and is not committed.

## Adding your own test sentences

Add rows to `MIXED_TYPO` (sentence, typo, correct word) or `MIXED_CORRECT` in
`testsets/handwritten.py`, then re-run the steps above. Real sentences you actually typed are
the most valuable test data, because none of the engine rules were developed on them.
