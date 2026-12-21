#!/bin/zsh
set -e
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
art=.runtime/art-venv
[[ -x "$art/bin/python" ]] || uv venv --python 3.12 "$art"
uv pip install --python "$art/bin/python" torch==2.8.0 diffusers==0.35.2 transformers==4.53.3 accelerate==1.10.1 pillow==11.3.0 huggingface-hub==0.34.4
"$art/bin/python" - <<'PY'
from huggingface_hub import snapshot_download
from pathlib import Path

folder = Path(".models/tiny-sd")
snapshot_download("segmind/tiny-sd", revision="cad0bd7495fa6c4bcca01b19a723dc91627fe84f",
                  local_dir=folder, allow_patterns=["*.bin", "*.json", "*.txt", "README.md"], max_workers=2)
import hashlib
for name, expected in {
    "text_encoder/pytorch_model.bin": "f99d8915149c782551f7d14aae5ca0b6e76a6e94d30e5dc86a349b228fbf92ad",
    "unet/diffusion_pytorch_model.bin": "c9b63e57cb1479c946c73bf5484bc1a823dbe565158ea0ee40015a18844d9f29",
    "vae/diffusion_pytorch_model.bin": "279228e5296858f5d330db506ff6a51fdcad0d69f87634b5e9133406110af9bf",
}.items():
    with (folder / name).open("rb") as weights:
        if hashlib.file_digest(weights, "sha256").hexdigest() != expected:
            raise SystemExit(f"Tiny-SD checksum mismatch for {name}")
from diffusers import StableDiffusionPipeline
(folder / ".installed").touch()
PY
