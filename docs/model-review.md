# Model and performance review · 13 December 2026

## Where the time goes

The local library held 39 finished YuE2 4-bit takes, all at 32 steps.
Together they produced 97.7 minutes of music in 168.9 minutes of render time.
Matching each take’s metadata with the engine timings in its worker log gave
the following breakdown. This excludes reference transcription.

| Stage | Wall time | Share |
| --- | ---: | ---: |
| Writing the arrangement | 30.7 min | 18.2% |
| Acoustic rendering | 126.3 min | 74.7% |
| Stereo decoding | 10.2 min | 6.0% |
| Other work | 1.7 min | 1.1% |

The acoustic solver alone used 123.1 minutes. Reducing solver steps is the
first place to look for faster auditions. Moonshift now offers 8-step drafts
and can reuse a favorite’s saved song tokens for the 32-step finish.

On this 36 GB Mac, a synthetic 500-token song took 14.82 seconds to write.
Rendering those same tokens with the same seed took 7.18, 14.26 and 6.14
seconds in 8/32/8-step order. Each WAV contained about 20 seconds of audio.
These are single-machine CLI timings with guidance off. They exclude FLAC
encoding and say nothing about listening quality or full-song throughput.

## What changed upstream

- [YuE2 GGUF](https://huggingface.co/audio-cpp/Yue2-3B-GGUF/tree/d9585ee6abbf6cf322c75d52c3fc849a741ba67a)
  has identical 3B weights, VAE and sidecars at the old and new pins. The
  added RS-FTW 4.6B files are a separate candidate. Keep the patched
  [audio.cpp runtime](https://github.com/0xShug0/audio.cpp/tree/73c5554950896ce36864b6da2fb3e129c429a8a7)
  pinned until progress, resume and memory tests pass on a newer build.
- [SheetSage2](https://huggingface.co/m-a-p/SheetSage2) and
  [MERT](https://huggingface.co/m-a-p/MERT-v2-FullSong) updated compatibility
  code on December 8. The weights are unchanged. The new pair loaded with
  Moonshift’s existing Transformers 4.45.2 environment.
- [ACE Music](https://acemusic.ai) [v0.1.2](https://github.com/ACE-Music/ACE-Music-V1-Flash/tree/v0.1.2)
  accepts an [ABC cover score](https://github.com/ACE-Music/ACE-Music-V1-Flash/blob/main/docs/COVER.md).
  Its standalone staged runner fits the app’s process lifecycle. The model
  download totaled 10.9 GB. The installed weights passed a local chorus
  render. Review [sections 3 and 4](https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE)
  before offering a public integration or a generation service.

## Paper Satellites comparison

Both engines performed the same eight bars at 100 BPM with the same lyrics,
style and seed (1707) on a 36 GB Mac. The first pass exposed a timing issue
with eighth-note ABC units. Moonshift now converts the render input to
sixteenth-note units, preserving durations and leaving the original editable.
Re-transcription confirmed the corrected pacing. YuE2 added a short pickup.

| Engine | Audio | Render | Peak worker group | Melody | Words | Vocal presence | Weighted score |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| YuE2 4-bit Draft | 20.2 s | 14.0 s | 4.19 GiB | 89% | 52% | 96% | 74/100 |
| ACE Music V1 Flash | 19.2 s | 20.8 s | 7.07 GiB | 100% | 84% | 98% | 93/100 |

These are two warm renders of one chorus. Job wall times including overhead
were 14.2 and 21.0 seconds. The isolated benchmark relaxed the startup memory
check under normal pressure and retained live monitoring. Worker memory
excludes other system usage. Full songs and YuE2 at 32 steps need separate tests.

The blind player lowers YuE2 by 4.5 dB to match Flash at −16 LUFS.
The original masters are unchanged. The automatic score uses re-transcription,
on-device English speech recognition and stem levels. It estimates adherence
to this prompt. Listen to judge the performance and mix.

## Workflow improvements

- Audition a chorus across styles and promote a favorite to a full render.
- Keep FLAC after checking sample equality and export WAV on demand. The
  39 existing takes occupied 1,126 MB in WAV and 579 MB in FLAC. Keeping
  only FLAC would save about 66% of that audio storage. Existing masters
  are untouched.
- Reuse completed transcriptions when the audio content, settings and
  model fingerprint match. Each import keeps independent editable results.
- Compare engines blind at matched loudness, save a preference and rank
  takes on demand. See the [guide](guide.md#auditioning-a-song) for controls.

## Memory checks and originals

The 39 successful 4-bit jobs had a median recorded peak of 4.12 GiB,
a 95th percentile of 5.82 GiB and a maximum of 6.18 GiB. The median
upper estimate was 9.1 GiB before reserving another 6 GiB. Three failed
music jobs stopped at startup. No live memory stop appeared in this sample.
The sample excludes jobs refused before saving and cannot establish a safe
maximum for every workload.

The available-memory estimate now counts speculative pages once, as
[Apple’s VM statistics header](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/mach/vm_statistics.h)
documents. The adaptive rule requires normal kernel pressure on Macs with
at least 32 GiB, with separate short-preview thresholds. Unknown pressure,
guidance, large prompts and extended YuE2 jobs retain conservative checks
unless the short-preview override applies. See the [guide](guide.md#rendering-tips).

With the new checks and no benchmark override, 20-second originals
peaked at 4.13 GiB on YuE2 Draft and 7.11 GiB on Flash. A title-generated
YuE2 Draft reached the 180-second cap. Extending the saved arrangement
finished at 194.84 seconds with a 6.22 GiB peak. Three additional
20-second chorus arrangements took 10.7–11.2 seconds each on this Mac.
