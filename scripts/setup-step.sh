#!/bin/zsh
set -e
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
root=.models/step
export HF_HUB_DISABLE_XET=1
case ${1:-all} in
  runtime)
    src=.runtime/step-src
    rev=2e59c9d00d62c86ddb3d3b779203a20663f001f7
    if [[ ! -f "$src/uv.lock" ]]; then
      mkdir -p "$src"
      curl -fsSL --retry 3 "https://codeload.github.com/ACE-Music/ACE-Step-1.5/tar.gz/$rev" -o .cache/step.tar.gz
      tar -xzf .cache/step.tar.gz --strip-components 1 -C "$src"
    fi
    UV_PROJECT_ENVIRONMENT="$PWD/.runtime/step-venv" uv sync --project "$src" --frozen --python 3.12 --no-dev
    ;;
  shared) hf download ACE-Music/Ace-Step1.5 --revision 19671f406d603126926c1b7e2adc169acbcade22 --local-dir "$root" --include 'vae/*' --include 'Qwen3-Embedding-0.6B/*' ;;
  base) hf download ACE-Music/acestep-v15-base --revision e432212fec32b8965a14ffa57ae653438d6abd14 --local-dir "$root/acestep-v15-base" ;;
  xl) hf download ACE-Music/acestep-v15-xl-base --revision 220c1166efbdd9583eafcb12eb160594bbfcb241 --local-dir "$root/acestep-v15-xl-base" --max-workers 3 ;;
  all) for part in runtime shared base xl; do /bin/zsh "$0" "$part"; done ;;
esac
