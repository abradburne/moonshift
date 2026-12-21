"""One offline ACE-Step edit. Torch handles conditioning, MLX handles diffusion."""
import gc
import importlib
import json
import os
from pathlib import Path
import sys
import time

import mlx.core as mx
import numpy as np
import soundfile as sf
import torch
from accelerate import init_empty_weights
from safetensors import safe_open
from acestep.constants import TASK_INSTRUCTIONS, TRACK_NAMES
from acestep.handler import AceStepHandler
from acestep.models.mlx.dit_model import MLXDiTDecoder


class CompactDecoder(MLXDiTDecoder):
    """Keep the transformer in BF16. Return FP32 velocities to the flow solver."""
    def __call__(self, **kwargs):
        for key in ("hidden_states", "timestep", "timestep_r", "encoder_hidden_states", "context_latents"):
            kwargs[key] = kwargs[key].astype(mx.bfloat16)
        velocity, cache = super().__call__(**kwargs)
        return velocity.astype(mx.float32), cache


class EditHandler(AceStepHandler):
    # The upstream service preflights a turbo model and a language model. Neither
    # participates in direct audio editing. Never download models in a render.
    def _ensure_models_present(self, **kwargs):
        return None

    def _sync_model_code_if_needed(self, *args):
        pass

    def _load_main_model_from_checkpoint(self, *, model_checkpoint_path, **kwargs):
        path = Path(model_checkpoint_path)
        family = "xl_base" if path.name == "acestep-v15-xl-base" else "base"
        module = importlib.import_module(f"acestep.models.{family}.modeling_acestep_v15_{family}")
        self.config = module.AceStepConfig.from_pretrained(path, local_files_only=True)
        self.config._attn_implementation = "sdpa"
        # Never allocate the full FP32 Torch decoder alongside the MLX copy.
        with init_empty_weights():
            model = module.AceStepConditionGenerationModel(self.config)
        del model.decoder
        self.shards = sorted(path.glob("model*.safetensors"))
        conditioning = {}
        for shard in self.shards:
            with safe_open(shard, framework="pt") as f:
                for key in f.keys():
                    if not key.startswith("decoder."):
                        value = f.get_tensor(key)
                        conditioning[key] = value.float() if value.is_floating_point() else value
        model.load_state_dict(conditioning, assign=True)
        self.model = model.eval()
        self._sync_alignment_config()
        self.silence_latent = torch.load(path / "silence_latent.pt", map_location="cpu",
                                         weights_only=True).transpose(1, 2).float()
        return "sdpa"

    def _decode_generate_music_pred_latents(self, *args, **kwargs):
        # One song per process. Free conditioning and DiT before decoding.
        self.mlx_decoder = self.model = self.text_encoder = None
        gc.collect()
        mx.clear_cache()
        return super()._decode_generate_music_pred_latents(*args, **kwargs)

    def _init_mlx_dit(self, compile_model=False):
        # Defer the large decoder until both audio and text have been encoded.
        self.use_mlx_dit = True
        self.mlx_decoder = None
        return True

    def _execute_service_generate_diffusion(self, *args, **kwargs):
        self.text_encoder = None
        gc.collect()
        mx.clear_cache()
        self._load_decoder()
        return super()._execute_service_generate_diffusion(*args, **kwargs)

    def _load_decoder(self):
        decoder = CompactDecoder.from_config(self.config)
        decoder.rotary_emb._cos = decoder.rotary_emb._cos.astype(mx.bfloat16)
        decoder.rotary_emb._sin = decoder.rotary_emb._sin.astype(mx.bfloat16)
        weights = []
        for shard in self.shards:
            with safe_open(shard, framework="pt") as f:
                for key in f.keys():
                    if not key.startswith("decoder.") or "rotary_emb" in key:
                        continue
                    name = key.removeprefix("decoder.")
                    tensor = f.get_tensor(key)
                    if name.startswith("proj_in.1."):
                        name = name.replace("proj_in.1.", "proj_in.")
                        if name.endswith(".weight"):
                            tensor = tensor.transpose(1, 2)
                    elif name.startswith("proj_out.1."):
                        name = name.replace("proj_out.1.", "proj_out.")
                        if name.endswith(".weight"):
                            tensor = tensor.permute(1, 2, 0)
                    array = mx.array(tensor.float().numpy(), dtype=mx.bfloat16)
                    mx.eval(array)
                    weights.append((name, array))
        decoder.load_weights(weights)
        decoder.materialize_static_buffers()
        mx.eval(decoder.parameters())
        self.mlx_decoder = decoder
        self.mlx_dit_compiled = False
        self.use_mlx_dit = True
        return True


def run(request, source, dest):
    started = time.monotonic()
    edit = request["edit"]
    song = request["project"]
    model = {"base": "acestep-v15-base", "xl": "acestep-v15-xl-base"}[edit["model"]]
    root = Path(os.environ["MOONSHIFT_HOME"])
    os.environ["ACESTEP_CHECKPOINTS_DIR"] = str(root / ".models/step")
    mx.set_cache_limit(512 * 1024**2)
    torch.set_num_threads(6)
    torch.manual_seed(song["seed"])
    mx.random.seed(song["seed"] % 2**32)
    handler = EditHandler()
    msg, ok = handler.initialize_service(project_root=str(root), config_path=model, device="cpu", use_mlx_dit=True)
    if not ok or not handler.use_mlx_dit:
        raise RuntimeError(msg)
    start, end = edit["start"], edit["end"]
    layer = edit.get("layer", "")
    task = "lego" if layer else "repaint"
    if layer and layer not in TRACK_NAMES:
        raise ValueError("Unknown instrument.")
    instruction = TASK_INSTRUCTIONS[task].format(TRACK_NAME=layer)
    info = sf.info(source)
    duration = info.frames / info.samplerate
    if not 0 <= start < end <= duration + 0.01:
        raise ValueError("Invalid edit range.")
    print("STEP_RENDER", model, task, flush=True)
    with torch.inference_mode():
        result = handler.generate_music(
            captions=edit["prompt"], lyrics=song["lyrics"], vocal_language=edit.get("language", "en"),
            task_type=task, instruction=instruction, src_audio=str(source),
            audio_duration=duration, repainting_start=start, repainting_end=end,
            seed=song["seed"], use_random_seed=False, batch_size=1,
            inference_steps=50, guidance_scale=7, shift=3.0,
            chunk_mask_mode="explicit", repaint_wav_crossfade_sec=0.0)
    if not result["success"]:
        raise RuntimeError(result["error"])
    audio = result["audios"][0]
    samples = audio["tensor"].float().numpy().T
    # The codec emits complete 25 Hz frames. Match partial final frames.
    if len(samples) < info.frames and info.frames - len(samples) <= 1920:
        samples = np.pad(samples, ((0, info.frames - len(samples)), (0, 0)))
    samples = samples[:info.frames]
    if audio["sample_rate"] != 48000 or not np.isfinite(samples).all() or len(samples) < round(end * 48000):
        raise ValueError("ACE-Step returned incomplete audio.")
    # Match the replacement to the local level before the native boundary fades.
    if not layer:
        lo, hi = round(start * 48000), round(end * 48000)
        original, _ = sf.read(source, start=lo, stop=hi, dtype="float32")
        replacement = samples[lo:hi]
        if original.std() > 0.001 and replacement.std() > 0.001:
            replacement *= np.clip(original.std() / replacement.std(), 0.35, 2.0)
        replacement /= max(1.0, float(np.max(np.abs(replacement))) / 0.99)
    sf.write(dest, samples, 48000, subtype="PCM_24")
    print("STEP_DONE", model, round(time.monotonic() - started, 2), "s, MLX peak",
          round(mx.get_peak_memory() / 2**30, 2), "GiB", flush=True)


if __name__ == "__main__":
    run(json.loads(Path(sys.argv[1]).read_text())["request"], Path(sys.argv[2]), Path(sys.argv[3]))
