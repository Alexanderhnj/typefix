#!/bin/bash
# Waits for any running LM scoring job, then measures latency vs K for each MLX model.
cd "$(dirname "$0")/.."
while pgrep -f "bench/lmscore.py" >/dev/null; do sleep 5; done
for spec in "qwen3_06b mlx:models/qwen3-0.6b-base-4bit" "smollm2_360m mlx:models/smollm2-360m-4bit" "gemma3_1b mlx:models/gemma3-1b-pt-4bit"; do
  set -- $spec
  python bench/latency_k.py "$1" "$2" 2>&1 | grep -v Warning
done
