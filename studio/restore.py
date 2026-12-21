"""Apollo full-band music restoration. Keep the transform on CPU and the network on Metal."""
import collections
import hashlib
import importlib.util
import os
from pathlib import Path
import sys

import numpy as np
import soundfile as sf
import torch
from torchaudio.functional import resample


class Metadata(dict):
    """Inert placeholder for unused training config in the pinned checkpoint."""
    def __init__(self, *args, **kwargs):
        pass


class Metal(torch.nn.Module):
    def __init__(self, net):
        super().__init__()
        self.net = net.to("mps")

    def forward(self, x):
        return self.net(x.to("mps")).cpu()


def model():
    folder = Path(os.environ["MOONSHIFT_HOME"]) / ".models/apollo"
    code, weights = folder / "apollo.py", folder / "apollo.bin"
    for path, digest in [(code, "ba49c194b80fa3ec20c2fc3ffa6fc7eb5f36adcb7ca9fba8c0b52e4961e4f6a3"),
                         (weights, "99d9af7f1ff20e63c393035513a655392818d66b4d7fc23d658175c1f15e8d76")]:
        if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
            raise ValueError("Reinstall Apollo to repair the model files.")
    spec = importlib.util.spec_from_file_location("apollo", code)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    net = module.Apollo(44100, 20, 256, 6)
    names = torch.serialization.get_unsafe_globals_in_checkpoint(weights)
    configs = [(Metadata, n) for n in names if n.startswith("omegaconf.") or n in ("typing.Any", "torch.torch_version.TorchVersion")]
    with torch.serialization.safe_globals(configs + [collections.defaultdict, list, dict, int]):
        net.load_state_dict(torch.load(weights, map_location="cpu", weights_only=True)["state_dict"])
    if torch.backends.mps.is_available():
        net.net = Metal(net.net)
    return net.eval()


def vocals(audio):
    from demucs.apply import apply_model
    from demucs.pretrained import get_model
    net = get_model("htdemucs_6s").eval()
    mix = resample(audio, 48000, net.samplerate)
    ref = mix.mean(0)
    mean, std = ref.mean(), ref.std().clamp(min=1e-7)
    stem = apply_model(net, ((mix-mean)/std)[None], shifts=0, overlap=0.25)[0, net.sources.index("vocals")]
    return resample(stem*std + mean/len(net.sources), net.samplerate, 48000)[:, :audio.size(1)]


@torch.inference_mode()
def restore(source, output, voice):
    torch.set_num_threads(6)
    data, rate = sf.read(source, dtype="float32", always_2d=True)
    if rate != 48000 or data.shape[1] != 2:
        raise ValueError("Restore needs a 48 kHz stereo take.")
    audio = torch.from_numpy(data.T.copy())
    if voice:
        print("Separating vocals", flush=True)
        audio = vocals(audio)
        sf.write(output / "voice.wav", audio.T.numpy(), rate, subtype="FLOAT")
    net = model()
    # One second of context on either side. Align every hop to the STFT grid.
    x = resample(audio, rate, 44100, lowpass_filter_width=48)
    y = torch.empty_like(x)
    hop, pad, fade = 8*44100, 44100, 4410
    padded = torch.nn.functional.pad(x, (pad, pad+fade))
    for pos in range(0, x.size(1), hop):
        count = min(hop+fade, x.size(1)-pos)
        block = padded[:, pos:pos+count+2*pad].contiguous()
        wet = net(block[:, None])[:, 0, pad:pad+count]
        if pos:
            n = min(fade, count)
            ramp = torch.arange(n) / fade
            wet[:, :n] = torch.lerp(y[:, pos:pos+n], wet[:, :n], ramp)
        y[:, pos:pos+count] = wet
        print("Restoring", min(100, int(100*(pos+hop)/x.size(1))), flush=True)
    y = resample(y, 44100, rate, lowpass_filter_width=48)[:, :audio.size(1)]
    if not torch.isfinite(y).all() or (audio.std() > 1e-5 and y.std() < 1e-7):
        raise ValueError("Apollo returned invalid audio.")
    y *= (audio.std()/y.std().clamp(min=1e-7)).clamp(0.8, 1.25)
    sf.write(output / "restored.wav", y.T.numpy(), rate, subtype="FLOAT")


if __name__ == "__main__":
    restore(sys.argv[1], Path(sys.argv[2]), sys.argv[3] == "voice")
