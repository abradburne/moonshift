#!/bin/zsh
# Installs reference transcription: its own Python environment and models.
set -euo pipefail
scripts="${0:A:h}"
source "$scripts/setup-common.sh"

step transcriber-runtime
uv venv --python 3.11 .covers-venv --allow-existing
uv pip install --python .covers-venv/bin/python torch==2.8.0 torchaudio==2.8.0 transformers==4.45.2 huggingface-hub==0.36.0 safetensors==0.5.3 numpy==1.24.3 scipy==1.13.1 mir_eval==0.8.2 pretty_midi==0.2.10 mido==1.3.3 setuptools==78.1.1 soundfile==0.13.1 imageio-ffmpeg==0.6.0
# FFmpeg arrives inside that last package; give it a stable place for the app.
mkdir -p .runtime/bin
ln -sf "$(.covers-venv/bin/python -c 'import imageio_ffmpeg; print(imageio_ffmpeg.get_ffmpeg_exe())')" .runtime/bin/ffmpeg

step transcriber
hf download m-a-p/SheetSage2 --revision fc5537d158e6045d5f45b3410c831fce638ca4c1 --include '*.py' --include '*.json' --include '*.safetensors' --include 'LICENSE' --include 'THIRD_PARTY_NOTICES.md' --local-dir .models/SheetSage2 --max-workers 4
hf download m-a-p/MERT-v2-FullSong --revision ef3b0e441d17b9f6ecd3b031d8d6d2d8f25fc683 --include '*.py' --include 'config.json' --include '*.safetensors' --include 'LICENSE' --include 'THIRD_PARTY_NOTICES.md' --local-dir .models/MERT-v2-FullSong --max-workers 4
print 'Transcription ready. It runs on the CPU and unloads before rendering.'
