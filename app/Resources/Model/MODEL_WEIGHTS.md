# Model weights

`model.safetensors` (about 335 MB) and `tokenizer.json` are not in git because they are too large.
They come from Hugging Face: `mlx-community/Qwen3-0.6B-Base-4bit` (Apache 2.0). The app downloads
them itself at runtime (see `Typefix/App/ModelStore.swift`). To restore this local copy:

```bash
huggingface-cli download mlx-community/Qwen3-0.6B-Base-4bit model.safetensors tokenizer.json \
  --local-dir app/Resources/Model/qwen3-0.6b-base-4bit
```
