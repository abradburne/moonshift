#!/bin/zsh
# Downloads the quantized music model and, in a checkout, builds the Metal music
# engine. The packaged app ships that engine prebuilt.
#
#   rs: Ruach Studio's YuE2-RS-FTW-4.6B, a 38-layer YuE2 grown from the 3B.
#   Its own GGUF is in yue2.cpp's layout, which audio.cpp cannot read, so the
#   checked safetensors are converted to an audio.cpp 8-bit GGUF here.
set -euo pipefail
scripts="${0:A:h}"
source "$scripts/setup-common.sh"
runtime_commit=73c5554950896ce36864b6da2fb3e129c429a8a7
model_revision=d9585ee6abbf6cf322c75d52c3fc849a741ba67a
rs_revision=10499d2518ef77a73deee0a5e161c9993bc62ecf
rs_digest=c996d2905b2e7971e362a615dcdd152cf5cd51e19588f6658bca6068bd2079ae
precision=${1:-both}
case "$precision" in
  q4) weights=('yue2-3b-q4_0.gguf');;
  q8) weights=('yue2-3b-q8_0.gguf');;
  both) weights=('yue2-3b-q8_0.gguf' 'yue2-3b-q4_0.gguf');;
  rs) weights=();;
  *) print 'Usage: setup-metal.sh [q4|q8|both|rs]'; exit 1;;
esac
if [[ -z "${MOONSHIFT_PACKAGED:-}" ]]; then
need cmake 'CMake is missing. Install it with: brew install cmake'
need git "Apple's developer tools are missing. Install them with: xcode-select --install"
step engine
if [[ ! -d .runtime/audio.cpp/.git ]]; then
  git clone https://github.com/0xShug0/audio.cpp.git .runtime/audio.cpp
fi
if [[ "$(git -C .runtime/audio.cpp rev-parse HEAD)" != "$runtime_commit" ]]; then
  git -C .runtime/audio.cpp fetch origin "$runtime_commit" --depth 1
  git -C .runtime/audio.cpp checkout --detach "$runtime_commit"
fi
uv run --quiet --no-project --python 3.12 "$scripts/patch-metal-progress.py"
(cd .runtime/audio.cpp && scripts/build_metal.sh --build-type Release --model-set custom --models yue2 --target audiocpp_cli --target audiocpp_gguf --deployment-target 14.0 --jobs "$(sysctl -n hw.perflevel0.physicalcpu 2>/dev/null || print 4)")
fi

step music
if [[ "$precision" == rs ]]; then
  folder=.models/YuE2-RS-4.6B
  converted="$folder/yue2-rs-4.6b-q8_0.gguf"
  if [[ ! -f "$converted" ]]; then
    hf download goldhub/YuE2-RS-FTW-4.6B --revision "$rs_revision" \
      --include 'model.safetensors' --include 'config.json' --include 'yue2_generation_config.json' \
      --include 'qwen.tiktoken' --include 'LICENSE' --include 'README.md' --local-dir "$folder/source" --max-workers 2
    if [[ "$(shasum -a 256 "$folder/source/model.safetensors" | cut -d' ' -f1)" != "$rs_digest" ]]; then
      rm -f "$folder/source/model.safetensors"
      print 'The YuE2 RS weights did not match their checksum. Retry setup.'
      exit 1
    fi
    if [[ -n "${MOONSHIFT_CONVERTER:-}" ]]; then converter=$MOONSHIFT_CONVERTER; spec="$scripts/yue2-model-spec.json"
    else converter=.runtime/audio.cpp/build/macos-metal-release/bin/audiocpp_gguf; spec=.runtime/audio.cpp/model_specs/yue2.json
    fi
    [[ -x "$converter" && -f "$spec" ]] || { print 'The model converter is missing. Rebuild the music engine with scripts/setup-metal.sh.'; exit 1 }
    "$converter" --input "model_weights=$folder/source/model.safetensors" --root "$folder" --model-spec "$spec" \
      --family yue2 --output "$converted.part" --type q8_0 --no-sidecars --allow-missing-model-spec
    mv "$converted.part" "$converted"
  fi
  mkdir -p "$folder/sidecars"
  if [[ -d "$folder/source" ]]; then
    # The sidecars are the 3B's apart from num_hidden_layers, which audio.cpp reads from here.
    cp "$folder/source/config.json" "$folder/sidecars/yue2-model-config.json"
    cp "$folder/source/yue2_generation_config.json" "$folder/sidecars/yue2-generation-config.json"
    cp "$folder/source/qwen.tiktoken" "$folder/sidecars/yue2-qwen.tiktoken"
    cp "$folder/source/LICENSE" "$folder/source/README.md" "$folder/"
    rm -rf "$folder/source"
  fi
  # The 3B's audio decoder, which the 4.6B shares.
  hf download audio-cpp/Yue2-3B-GGUF --revision "$model_revision" \
    --include 'yue2-vae-f16.gguf' --include 'sidecars/yue2-vae-config.json' --local-dir "$folder" --max-workers 2
  print 'Music engine (YuE2 RS 4.6B) ready.'
  exit 0
fi
mkdir -p .models/YuE2-GGUF
hf download audio-cpp/Yue2-3B-GGUF --revision "$model_revision" \
  --include "${weights[@]}" --include 'yue2-vae-f16.gguf' \
  --include 'sidecars/*' --include 'README.md' --local-dir .models/YuE2-GGUF --max-workers 2
print "Music engine ($precision) ready."
