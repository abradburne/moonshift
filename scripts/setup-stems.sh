#!/bin/zsh
set -e
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
envdir=.runtime/stems-venv
[[ -x "$envdir/bin/python" ]] || uv venv --python 3.12 "$envdir"
uv pip install --python "$envdir/bin/python" torch==2.8.0 torchaudio==2.8.0 demucs==4.0.1 soundfile==0.13.1
TORCH_HOME="$PWD/.cache/torch" "$envdir/bin/python" -c 'from demucs.pretrained import get_model; print(get_model("htdemucs_6s").sources)'
