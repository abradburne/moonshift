#!/bin/zsh
# Build the per-take worker's custom op against the exact installed wheel ABIs.
set -euo pipefail
scripts="${0:A:h}"
site="${MOONSHIFT_HOME:-${scripts:h}}/.deformer/venv/lib/python3.12/site-packages"
target="$site/deformer_mlx.dylib"
temp=$(mktemp -d "$site/.mlx-build.XXXXXXXX")
trap 'rm -rf "$temp"' EXIT
xcrun clang++ -std=c++20 -O2 -arch arm64 -dynamiclib \
    -isystem "$site/torch/include" -isystem "$site/torch/include/torch/csrc/api/include" \
    -isystem "$site/mlx/include" -L"$site/torch/lib" -L"$site/mlx/lib" \
    -Wl,-rpath,@loader_path/torch/lib -Wl,-rpath,@loader_path/mlx/lib \
    -Wl,-install_name,@rpath/deformer_mlx.dylib \
    "$scripts/../studio/deformer_mlx.cpp" -ltorch_cpu -lc10 -lmlx -o "$temp/deformer_mlx.dylib"
mv "$temp/deformer_mlx.dylib" "$target"
