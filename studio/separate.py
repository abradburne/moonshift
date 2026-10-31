"""Splits a finished take into its instrumental and its vocals with Hybrid Demucs.

The app starts this as `python -m studio.separate <job folder>` in the transcription
environment, whose torchaudio already holds the model; its weights are downloaded
once into the library's cache. It reads the job's request, reports progress as
`STUDIO_EVENT` lines, and leaves `instrumental.wav` and `vocals.wav` with
`output.json`, or `error.json` with a reason a person can read.
"""
import json
from pathlib import Path
import sys
import traceback
import warnings

from .covers import DATA, event, performance_cores, write

# The model hears 44.1 kHz stereo, in overlapping ten-second windows.
WINDOW_SECONDS = 10.0
OVERLAP_SECONDS = 0.1


def separate(request, directory):
    warnings.simplefilter("ignore")
    import numpy as np
    import soundfile
    import torch
    import torchaudio
    from torchaudio.pipelines import HDEMUCS_HIGH_MUSDB_PLUS as bundle

    torch.set_num_threads(performance_cores())
    source = (DATA / request["source"]).resolve()
    if DATA.resolve() not in source.parents or not source.is_file():
        raise ValueError("The take's audio could not be found.")

    cache = Path(torch.hub.get_dir()) / "checkpoints"
    first = not any(cache.glob("hdemucs_high*"))
    event(stage="Downloading the separation model (once)" if first else "Loading the separation model", phase="load", progress=None)
    model = bundle.get_model().eval()
    rate = bundle.sample_rate

    audio, read_rate = soundfile.read(str(source), dtype="float32", always_2d=True)
    waveform = torch.from_numpy(audio.T.copy())
    if waveform.shape[0] == 1:
        waveform = waveform.repeat(2, 1)
    waveform = waveform[:2]
    if read_rate != rate:
        waveform = torchaudio.functional.resample(waveform, read_rate, rate)
    # The model expects a normalised signal; the stems are scaled back afterwards.
    mean, std = waveform.mean(), waveform.std().clamp(min=1e-8)
    signal = ((waveform - mean) / std).unsqueeze(0)

    length = signal.shape[-1]
    window = int(WINDOW_SECONDS * rate)
    overlap = int(OVERLAP_SECONDS * rate)
    fade = torchaudio.transforms.Fade(fade_in_len=0, fade_out_len=overlap, fade_shape="linear")
    stems = torch.zeros(1, len(model.sources), 2, length)
    start, end = 0, window + overlap
    event(stage="Separating the voice from the music", phase="separate", progress=0.0)
    with torch.inference_mode():
        while start < length - overlap:
            chunk = signal[:, :, start:end]
            out = fade(model(chunk))
            stems[:, :, :, start:end] += out
            if start == 0:
                fade.fade_in_len = overlap
                start += window - overlap
            else:
                start += window
            end += window
            if end >= length:
                fade.fade_out_len = 0
            event(progress=min(1.0, start / length))
    stems = stems[0] * std + mean
    # Back to the take's own rate, so the stems line up with it and are kept the same way.
    if read_rate != rate:
        stems = torchaudio.functional.resample(stems, rate, read_rate)

    names = list(model.sources)
    vocals = stems[names.index("vocals")]
    instrumental = sum(stems[index] for index, name in enumerate(names) if name != "vocals")
    event(stage="Saving the instrumental", phase="finish", progress=None)
    written = {}
    for name, stem in (("instrumental", instrumental), ("vocals", vocals)):
        path = directory / f"{name}.wav"
        samples = np.clip(stem.numpy().T, -1.0, 1.0)
        soundfile.write(str(path), samples, read_rate, subtype="PCM_16")
        written[name] = str(path.relative_to(DATA))
    return written


if __name__ == "__main__":
    directory = Path(sys.argv[1]).resolve()
    try:
        request = json.loads((directory / "job.json").read_text())["request"]
        write(directory / "output.json", separate(request, directory))
    except Exception as exc:  # noqa: BLE001 - every failure is reported to the app
        traceback.print_exc()
        write(directory / "error.json", {"error": str(exc) or exc.__class__.__name__})
        sys.exit(1)
