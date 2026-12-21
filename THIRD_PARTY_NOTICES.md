# Third-party models and runtimes

Moonshift's own application code is licensed under the [GNU General Public
License, version 3 or later](LICENSE). That license does not relicense
third-party code, model weights, tokenizers, or assets.
Setup downloads these separately; none are included in this Git repository.
Release builds of the app include uv and compiled copies of the audio.cpp runtime and its GGUF converter.
Their original licenses and notices remain alongside the downloaded files.

| Component | Upstream / terms |
| --- | --- |
| YuE2 generation and VAE models | [Model card](https://huggingface.co/m-a-p/YuE2-3B), [model-weight terms](https://github.com/multimodal-art-projection/YuE/blob/main/MODEL_LICENSE): CC BY-NC 4.0 with additional creator permission in current upstream terms |
| audio.cpp Metal runtime | [Repository](https://github.com/0xShug0/audio.cpp), [Apache 2.0 license](https://github.com/0xShug0/audio.cpp/blob/main/LICENSE); includes separately licensed components such as GGML |
| Optional YuE2 RS 4.6B by Ruach Studio | [Model card](https://huggingface.co/goldhub/YuE2-RS-FTW-4.6B), [CC BY-NC-SA 4.0](https://huggingface.co/goldhub/YuE2-RS-FTW-4.6B/blob/main/LICENSE); fine-tuned from YuE2-3B, whose terms also apply. Downloaded and converted to 8-bit on the user's Mac; the weights are not redistributed. |
| Quantized YuE2 conversions | [Conversion card](https://huggingface.co/audio-cpp/Yue2-3B-GGUF); original model-weight terms apply |
| Optional [ACE Music](https://acemusic.ai) V1 Flash | [Community License for the weights](https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE), [Apache 2.0 runtime](https://github.com/ACE-Music/ACE-Music-V1-Flash/tree/v0.1.2). Review sections 3 and 4 before distribution or offering a generation service. |
| Optional Apollo music restoration | [Apollo inference code](https://github.com/JusperLee/Apollo/tree/d72b12cf8b5d9b80acdbe8082f0451389afc6407) adapted to omit the training base class, [Kai Li and Yi Luo, weights and CC BY-SA 4.0 terms](https://huggingface.co/JusperLee/Apollo) |
| Optional Repaint and Lego | [ACE-Step 1.5 runtime](https://github.com/ACE-Music/ACE-Step-1.5/tree/2e59c9d00d62c86ddb3d3b779203a20663f001f7), [shared weights](https://huggingface.co/ACE-Music/Ace-Step1.5), [Base](https://huggingface.co/ACE-Music/acestep-v15-base), [XL Base](https://huggingface.co/ACE-Music/acestep-v15-xl-base) |
| Optional six-part separation | [Demucs and htdemucs_6s](https://github.com/facebookresearch/demucs) |
| Optional twelve-part separation | Meta Platforms, Inc. and affiliates, [DeFormer](https://github.com/facebookresearch/DeFormer/tree/5adac7a7b51dab825457565a207fcfaae3d838cd) and [S and M weights](https://huggingface.co/facebook/DeFormer), [CC BY-NC 4.0](https://creativecommons.org/licenses/by-nc/4.0/). Moonshift adapts inference for lower peak memory and progress reporting. |
| DeFormer Apple GPU acceleration | Adapted from [kryksyh/audacity-meta-deformer-ext](https://github.com/kryksyh/audacity-meta-deformer-ext/tree/e171734ab804e8dc5aea4dfcd895970ccb498778) under [GPLv3](LICENSE). Moonshift wraps the network as a PyTorch custom class and keeps audio processing in the original separator. [MLX](https://github.com/ml-explore/mlx) is © Apple Inc., MIT licensed. DeFormer’s non-commercial terms still apply. |
| Optional Tiny-SD cover artwork | [Segmind model card and CreativeML Open RAIL-M terms](https://huggingface.co/segmind/tiny-sd), [Diffusers](https://github.com/huggingface/diffusers) |
| SheetSage2 | [Model card](https://huggingface.co/m-a-p/SheetSage2), [license](https://huggingface.co/m-a-p/SheetSage2/blob/main/LICENSE), [third-party notices](https://huggingface.co/m-a-p/SheetSage2/blob/main/THIRD_PARTY_NOTICES.md) |
| MERT-v2-FullSong | [Model card](https://huggingface.co/m-a-p/MERT-v2-FullSong), [license](https://huggingface.co/m-a-p/MERT-v2-FullSong/blob/main/LICENSE) |
| Hybrid Demucs (instrumentals) | [Paper and code](https://github.com/facebookresearch/demucs), MIT license; the `HDEMUCS_HIGH_MUSDB_PLUS` weights are downloaded through [torchaudio](https://pytorch.org/audio/stable/generated/torchaudio.pipelines.HDEMUCS_HIGH_MUSDB_PLUS.html) the first time a take is separated |
| Apple Foundation Models, Image Playground and Speech | Parts of macOS, used where the system provides them, on the Mac: rewriting lyrics, making cover images, and hearing a take's words for its lyric video |
| uv | [Repository](https://github.com/astral-sh/uv), MIT or Apache 2.0; included in release builds to create the Python environments |
| FFmpeg | [Project and license](https://ffmpeg.org/legal.html); a static build is installed during setup through [imageio-ffmpeg](https://github.com/imageio/imageio-ffmpeg) (BSD 2-Clause) to read recordings |
| Optional ShazamIO song recognition | [Source and MIT license](https://github.com/shazamio/ShazamIO); unofficial Shazam interface, used only for opt-in online identification |
| Optional LRCLIB lyrics search | [API documentation](https://lrclib.net/docs), [server source](https://github.com/tranxuanthang/lrclib); retrieved lyrics retain their original rights and source provenance |

Python packages installed by the setup scripts retain their respective licenses.
YuE2's current upstream permission for personal creators and monetized outputs
is separate from its restrictions on commercial use of the weights by companies.
Consult the linked full terms and those shipped with your installed versions.
Licensing Moonshift's code under the GPL does not grant commercial rights to
the models it uses.
