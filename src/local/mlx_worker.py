"""Offline, one-request Apple MLX adapter embedded in mars-core."""

import json
import re
import sys
from pathlib import Path


def generate(folder):
    # Only explicitly selected local folders. Never resolve model/repo IDs.
    folder = Path(folder).resolve(strict=True)
    blobs = (
        folder.parent.parent / "blobs" if folder.parent.name == "snapshots" else None
    )
    for index, entry in enumerate(folder.iterdir()):
        if index >= 64 or not entry.is_file():
            raise ValueError
        if entry.is_symlink():
            target = entry.resolve(strict=True)
            if not blobs or not re.fullmatch(r"[a-f0-9]{40}|[a-f0-9]{64}", target.name):
                raise ValueError
            # HF supports both per-repo blobs and shared, sharded hub blobs.
            if target.parent not in {
                blobs,
                folder.parents[2] / "blobs" / target.name[:2],
            }:
                raise ValueError
        if entry.suffix not in {
            ".json",
            ".safetensors",
            ".jinja",
            ".txt",
            ".md",
            ".model",
        }:
            raise ValueError
        if entry.suffix != ".safetensors" and entry.stat().st_size > 32 << 20:
            raise ValueError
    if (folder / "config.json").stat().st_size > 1 << 20:
        raise ValueError
    config = json.loads((folder / "config.json").read_bytes())
    if config.get("model_type") not in {
        "qwen3_5",
        "qwen3",
        "qwen2",
        "llama",
        "mistral",
    }:
        raise ValueError
    if "model_file" in config or "auto_map" in config:
        raise ValueError
    weights = list(folder.glob("*.safetensors"))
    if not weights or sum(p.stat().st_size for p in weights) > 3 << 30:
        raise ValueError
    context = min(
        2048, int(config.get("text_config", config)["max_position_embeddings"])
    )
    prompt = sys.stdin.buffer.read(32769)
    if not prompt.strip() or len(prompt) > 32768:
        raise ValueError
    from mlx_lm import load, stream_generate

    model, tokenizer = load(
        str(folder),
        lazy=True,
        trust_remote_code=False,
        tokenizer_config={"trust_remote_code": False, "local_files_only": True},
    )
    text = prompt.decode("utf-8")
    if tokenizer.chat_template:
        tokens = tokenizer.apply_chat_template(
            [{"role": "user", "content": text}],
            add_generation_prompt=True,
            tokenize=True,
            enable_thinking=False,
        )
    else:
        tokens = tokenizer.encode(text)
    if not tokens or len(tokens) + 256 > context:
        raise ValueError
    for delta in stream_generate(model, tokenizer, prompt=tokens, max_tokens=256):
        sys.stdout.buffer.write(delta.text.encode("utf-8"))
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    # Do not expose prompts or model metadata in diagnostics.
    def diagnostic(kind, _value, _traceback):
        print(
            f"MLX inference unavailable ({kind.__name__}). Check runtime, model and context.",
            file=sys.stderr,
        )

    sys.excepthook = diagnostic
    generate(sys.argv[1])
