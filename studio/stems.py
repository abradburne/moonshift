"""Six aligned stems for a non-destructive mix."""
import sys
from pathlib import Path
import numpy as np
import soundfile as sf
import torch
import torchaudio
from demucs.apply import apply_model
from demucs.pretrained import get_model


def separate(source, folder):
    torch.set_num_threads(6)
    model = get_model("htdemucs_6s").eval()
    data, rate = sf.read(source, dtype="float32", always_2d=True)
    audio = torch.from_numpy(data.T.copy())
    if rate != 48000 or audio.size(0) != 2:
        raise ValueError("Choose a stereo 48 kHz take.")
    mix = torchaudio.functional.resample(audio, rate, model.samplerate)
    ref = mix.mean(0)
    mean, std = ref.mean(), ref.std().clamp(min=1e-7)
    with torch.inference_mode():
        stems = apply_model(model, ((mix - mean) / std)[None], shifts=0,
                            overlap=0.25, progress=True)[0] * std + mean / len(model.sources)
    for name, stem in zip(model.sources, stems):
        restored = torchaudio.functional.resample(stem, model.samplerate, rate)[:, :len(data)]
        if not torch.isfinite(restored).all():
            raise ValueError("Invalid stem audio.")
        sf.write(folder / (name + ".flac"), restored.numpy().T, rate, subtype="PCM_24")


if __name__ == "__main__":
    separate(Path(sys.argv[1]), Path(sys.argv[2]))
