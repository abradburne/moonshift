"""Render a single square sleeve on Apple Silicon with the local Tiny-SD checkpoint."""
import fcntl
import os
from pathlib import Path
import sys


def main(prompt, target):
    root = Path(os.environ["MOONSHIFT_HOME"])
    with (root / ".runtime/model-job.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Wait for the current music render to finish.")
        os.environ["TORCH_FORCE_WEIGHTS_ONLY_LOAD"] = "1"
        import torch
        from diffusers import StableDiffusionPipeline, DPMSolverMultistepScheduler

        pipe = StableDiffusionPipeline.from_pretrained(
            str(root / ".models/tiny-sd"), local_files_only=True,
            torch_dtype=torch.float16, safety_checker=None, feature_extractor=None,
        )
        pipe.scheduler = DPMSolverMultistepScheduler.from_config(pipe.scheduler.config)
        pipe.to("mps")
        with torch.inference_mode():
            image = pipe(prompt, height=512, width=512, num_inference_steps=22,
                         guidance_scale=7.0, negative_prompt="watermark, letters, text, typography, low quality, blurry").images[0]
        image.save(target)


if __name__ == "__main__":
    main(*sys.argv[1:])
