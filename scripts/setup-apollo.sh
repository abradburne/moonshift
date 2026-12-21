#!/bin/zsh
set -e
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
/bin/zsh "$scripts/setup-stems.sh"
mkdir -p .models/apollo
cd .models/apollo
verify_file() {
  print -r -- "$2  $1" | shasum -a 256 -c - >/dev/null
}
weights=99d9af7f1ff20e63c393035513a655392818d66b4d7fc23d658175c1f15e8d76
source_hash=ba49c194b80fa3ec20c2fc3ffa6fc7eb5f36adcb7ca9fba8c0b52e4961e4f6a3
if ! verify_file apollo.bin "$weights"; then
  curl -fsSL --retry 3 https://huggingface.co/JusperLee/Apollo/resolve/c68bd80fdd9c0d93d2f4a833cb154624f660a561/pytorch_model.bin -o weights.tmp
  verify_file weights.tmp "$weights"
  mv weights.tmp apollo.bin
fi
if ! verify_file apollo.py "$source_hash"; then
  curl -fsSL --retry 3 https://raw.githubusercontent.com/JusperLee/Apollo/d72b12cf8b5d9b80acdbe8082f0451389afc6407/look2hear/models/apollo.py -o model.tmp
  # Omit the training framework's base class for inference.
  sed 's/from .base_model import BaseModel/BaseModel = nn.Module/;s/super().__init__(sample_rate=sr)/super().__init__()/' model.tmp > inference.tmp
  verify_file inference.tmp "$source_hash"
  mv inference.tmp apollo.py
fi
