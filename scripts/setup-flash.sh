#!/bin/zsh
# Optional isolated MLX environment. Keep Transformers 5 away from transcription.
set -euo pipefail
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
step flash-runtime
revision=d51f48d9be1702b4ce6c01e91276eb4918281b09
digest=1c5b5ef6955254894fed1614954ddd40b31c5fe4216493a92b71f12b8220d44b
archive=".cache/ace-$revision.tar.gz"
runtime=".runtime/ace-$revision"
if [[ ! -f "$archive" ]]; then
  curl --fail --location --retry 3 "https://codeload.github.com/ACE-Music/ACE-Music-V1-Flash/tar.gz/$revision" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
if [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$digest" ]]; then
  mv "$archive" "$archive.invalid"
  print 'ACE Music source checksum mismatch. Retry setup.'
  exit 1
fi
mkdir -p "$runtime"
tar -xzf "$archive" --strip-components 1 -C "$runtime"
export UV_PROJECT_ENVIRONMENT="$PWD/.runtime/flash-venv"
uv sync --project "$runtime" --frozen --extra mlx --python 3.12
"$UV_PROJECT_ENVIRONMENT/bin/python" -m acemusic.generate --help >/dev/null
step music
hf download ACE-Music/ACE-Music-V1-Flash --revision 24af681c6be59f85cca8213a898de2e0b854ea04 \
  --include 'lm-mlx-4bit/*' --include 'drafter/*' --include 'dit/*' --include 'decoder/*' --include 'LICENSE*' --include 'README.md' \
  --local-dir .models/ACE-Music-V1-Flash --max-workers 2
