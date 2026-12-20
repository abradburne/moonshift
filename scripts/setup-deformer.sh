#!/bin/zsh
set -e
scripts="${0:A:h}"
user_hf_home="${HF_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/huggingface}"
source "$scripts/setup-common.sh"
case "${1:-}" in
  deformer-s) file=deformer_s.pt; digest=b29e871046261030f0d8a589d7d5f6db57b5779897cd9c0c4ede0c9f18dd2718 ;;
  deformer-m) file=deformer_m.pt; digest=71e7349625f591af13ecfb2a6dee3411f80609be7066bb278826ef0952d6f7ae ;;
  *) print -u2 'Usage: setup-deformer.sh deformer-s|deformer-m'; exit 2 ;;
esac
home="$PWD/.deformer"
mkdir -p "$home/weights" "$home/tmp"
export TMPDIR="$home/tmp" UV_CACHE_DIR="$home/uv" UV_PYTHON_INSTALL_DIR="$home/python"
work=$(mktemp -d "$TMPDIR/setup.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
code_rev=5adac7a7b51dab825457565a207fcfaae3d838cd
weights_rev=5e8783ca563f997dc697bc10c0241a1e42d63ee7
target="$home/weights/$file"
verify_checkpoint() {
  [[ -s "$1" ]] && [[ "$(shasum -a 256 < "$1" | cut -d ' ' -f 1)" == "$digest" ]]
}
if ! verify_checkpoint "$target"; then
  rm -f "$target.verified"
  if ! curl -fsSL --retry 3 "https://huggingface.co/facebook/DeFormer/resolve/$weights_rev/$file" -o "$work/$file"; then
    # A gated download can use the user's existing Hugging Face login.
    if ! HF_HOME="$user_hf_home" hf download facebook/DeFormer "$file" --revision "$weights_rev" --local-dir "$work"; then
      print -u2 "Download failed. Check access at https://huggingface.co/facebook/DeFormer and sign in with hf auth login, or save $file to $home/weights and retry."
      exit 1
    fi
  fi
  verify_checkpoint "$work/$file" || { print -u2 "Checksum failed for $file."; exit 1; }
  mv "$work/$file" "$target"
fi
touch "$target.verified"
py="$home/venv/bin/python"
package="$home/venv/lib/python3.12/site-packages/deformer"
if [[ ! -x "$py" || ! -f "$home/ready-v1" || ! -f "$package/cli.py" ]]; then
  rm -f "$home/ready-v1" "$home/ready-mlx-v1"
  [[ -x "$py" ]] || uv venv --python 3.12 "$home/venv"
  uv pip install --python "$py" torch==2.10.0 torchaudio==2.10.0 soundfile==0.13.1 numpy==2.3.5
  curl -fsSL --retry 3 "https://codeload.github.com/facebookresearch/DeFormer/tar.gz/$code_rev" -o "$work/source.tgz"
  tar -xzf "$work/source.tgz" -C "$work" --strip-components 1
  cp "$work/LICENSE" "$work/deformer/LICENSE"
  # Split independent batch dimensions, never the attention sequence.
  # Keep upstream weights and the overlap-add calculation intact.
  (cd "$work/deformer" && patch -p1 -s -F 0 <<'MOONSHIFT_DIFF'
--- a/model/deformer.py
+++ b/model/deformer.py
@@ -178,7 +178,18 @@
             # slots with the one shared decoder: K is folded onto the batch axis.
             latent, levels = self._encode(spec)
             slots = self.bottleneck(latent)                             # [B, K, Fr, T, C]
-            stems_spec = self._decode(slots.permute(0, 1, 4, 2, 3).flatten(0, 1), levels, self.n_slots)
+            # Moonshift inference: decode one family at a time, preserving its own readout.
+            decoded = []
+            for index, slot in enumerate(slots.unbind(1)):
+                x = slot.permute(0, 3, 1, 2)
+                for fusion, up, (skip, sizes, sizes_in) in zip(
+                        self.fusions, self.upsamplers, reversed(levels)):
+                    if isinstance(up, PerSlotReadout):
+                        up = up.slots[index]
+                    x = up(fusion(x, skip), sizes, sizes_in)
+                decoded.append(x)
+                print(f"DEFORMER_SLOT {index + 1} {self.n_slots}", flush=True)
+            stems_spec = torch.stack(decoded, dim=1).flatten(0, 1)
         stems = self._istft(stems_spec, B)[..., :L]
         if additivity_mask is None:
             return stems
--- a/model/blocks.py
+++ b/model/blocks.py
@@ -119,6 +119,7 @@
             if self.training and i < self.n_checkpointed:
                 h = checkpoint(block, h, use_reentrant=False)
             else:
                 h = block(h)
+                print(f"DEFORMER_BLOCK {i + 1} {len(self.blocks)}", flush=True)
         # Back to the trunk width, with a per-slot channel affine (FiLM) for the shared decoder.
         return self.contract(h) * self.affine_scale + self.affine_shift
--- a/model/layers.py
+++ b/model/layers.py
@@ -136,7 +136,9 @@
 
     def forward(self, x: torch.Tensor) -> torch.Tensor:
         """x [B, n_streams * n_tokens, C] -> same shape."""
-        return x + self.attn(self.norm(x), self.ids)
+        # Chunk the independent batch axis only. Each call still sees every token.
+        step = 2 if x.shape[1] > 512 else 32
+        return torch.cat([z + self.attn(self.norm(z), self.ids) for z in x.split(step)], dim=0)
 
 
 class ResidualMLP(nn.Module):
@@ -152,4 +154,5 @@
 
     def forward(self, x: torch.Tensor) -> torch.Tensor:
         """x [..., C] -> same shape."""
-        return x + self.mlp(self.norm(x))
+        flat = x.reshape(-1, x.shape[-1])
+        return torch.cat([z + self.mlp(self.norm(z)) for z in flat.split(8192)]).view_as(x)
--- a/inference.py
+++ b/inference.py
@@ -114,11 +114,14 @@
             batch = starts[i:i + self.batch_size]
+            print(f"DEFORMER_WINDOW {i} {len(starts)}", flush=True)
             chunks = torch.stack([wav[:, s:s + seg] for s in batch]).to(self.device)  # [b, C, seg]
             out = self.model(chunks).float().cpu()                               # [b, K, C, seg]
+            if not torch.isfinite(out).all():
+                raise ValueError("Invalid stem audio.")
             for s, stems in zip(batch, out):
                 acc[..., s:s + seg] += stems * weight
                 norm[s:s + seg] += weight
         # Dividing by the realised weight sum makes the result exact for any overlap; drop the padding.
-        return (acc / norm.clamp_min(1e-8))[..., :n]
+        return acc.div_(norm.clamp_min(1e-8))[..., :n]
 
     def separate(self, wav: torch.Tensor, sample_rate: tp.Optional[int] = None,
                  stems: tp.Optional[tp.Sequence[str]] = None) -> tp.Dict[str, torch.Tensor]:
MOONSHIFT_DIFF
  )
  if [[ -d "$package" ]]; then mv "$package" "$work/previous"; fi
  mv "$work/deformer" "$package"
  "$py" -I -m deformer.cli --help >/dev/null
  touch "$home/ready-v1"
fi
# Keep the CPU install usable if an older Mac cannot install the MLX SDK.
site="${package:h}"
if [[ ! -f "$home/ready-mlx-v1" || ! -f "$site/deformer_mlx.dylib" || ! -f "$site/mlx/lib/mlx.metallib" || "$scripts/../studio/deformer_mlx.cpp" -nt "$site/deformer_mlx.dylib" ]]; then
  rm -f "$home/ready-mlx-v1"
  if [[ ! -d "$site/mlx_metal-0.32.5.dist-info" || ! -f "$site/mlx/lib/mlx.metallib" ]]; then
    uv pip install --python "$py" mlx==0.32.5
  fi
  /bin/zsh "$scripts/setup-deformer-mlx.sh"
  if ! grep -q 'moonshift_mlx' "$package/inference.py"; then
    cp -R "$package" "$work/accelerated"
    (cd "$work/accelerated" && patch -p1 -s -F 0 <<'MLX_DIFF'
--- a/inference.py
+++ b/inference.py
@@ -64,5 +64,11 @@
     model = DeFormer(DeFormerConfig(**state["config"]))
     model.load_state_dict({k: v.float() for k, v in state["model"].items()})
+    if device == "mlx":
+        torch.classes.load_library(str(Path(__file__).resolve().parent.parent / "deformer_mlx.dylib"))
+        model.moonshift_mlx = torch.classes.moonshift.DeFormer(
+            dict(model.state_dict()), len(model.encoder), model.cfg.n_demix_layers)
+        print("DEFORMER_BACKEND mlx", flush=True)
+        return model.eval()
     return model.eval().to(device)
 
 
--- a/model/deformer.py
+++ b/model/deformer.py
@@ -174,5 +174,8 @@
         pad = self.cfg.stft_padding()
         spec = self._stft(F.pad(mix, (0, pad)))
+        if hasattr(self, "moonshift_mlx"):
+            packed = self.moonshift_mlx.separate(spec)
+            return self._istft(packed, B)[..., :L]
         with self._body_autocast(spec):
             # Encode the mixture once, split the latent into K slot latents (De-Mix), then decode all
             # slots with the one shared decoder: K is folded onto the batch axis.
MLX_DIFF
    )
    mv "$package" "$work/cpu"
    mv "$work/accelerated" "$package" || { mv "$work/cpu" "$package"; exit 1; }
  fi
  "$py" -I -m deformer.cli --help >/dev/null
  touch "$home/ready-mlx-v1"
fi
print "Installed $file with MLX for non-commercial use (CC BY-NC 4.0)."
