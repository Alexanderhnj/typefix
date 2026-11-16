#!/bin/bash
# Scores candidates with each model, one after another (so latency numbers are not disturbed).
cd "$(dirname "$0")/.." && source ../.venv/bin/activate
python bench/lmscore.py qwen3_06b mlx:models/qwen3-0.6b-base-4bit
python bench/lmscore.py smollm2_360m mlx:models/smollm2-360m-4bit
python bench/lmscore.py gemma3_1b mlx:models/gemma3-1b-pt-4bit
python bench/lmscore.py qwen3_06b_llamacpp llama:models/gguf/Qwen3-0.6B-Base.Q4_K_M.gguf mine mixed_typo da_common synth_en_holdout synth_da_holdout
