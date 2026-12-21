# Moonshift guide

Moonshift makes covers from recordings and original songs from lyrics.
Choose the singer, explore arrangements and render audio on your Mac.
The workflows below describe the local source build.

## Open it

Download **Moonshift** from the [latest release](https://github.com/abradburne/moonshift/releases/latest),
open the disk image and drag it to Applications. It needs Apple Silicon and
macOS 14 or later, and nothing else installed. The first launch downloads the
local models (about 7 GB) with one click. Models and covers are kept in
`~/Library/Application Support/Moonshift`, or a folder you choose at that point.

From a checkout, double-click **[Moonshift.command](../Moonshift.command)** instead;
that build keeps everything in the checkout folder.

## Making a cover

Click **New Cover** above the library or press ⌘N. You can drop a recording, one lyric
file and artwork together. Moonshift keeps the imported words with the recording.

1. **Song.** Drop in WAV, FLAC, MP3, AIFF or M4A audio, up to 15 minutes or
   512 MB. Paste the lyrics, import or drop in a TXT, SRT, LRC, WebVTT or TTML
   file, or use *Find Online*. Markup is removed on import. Timings in a lyric
   file, or in synced lyrics found online, are kept: they tell Moonshift which
   section of the song each line is sung in, so it can label the lyrics to match
   the score. Labels you type yourself are kept, with a note wherever the timings
   place a line in a different section.
2. **Style.** Pick a preset or describe the sound, choose a singer, and decide
   whether to keep only the melody or the original harmony too. Your own
   presets live beside the built-in ones.
3. **Create.** Choose a length and model, then *Create Cover*. Moonshift
   listens to the song once, writes a new arrangement, and renders it. Each
   take keeps the settings it was made with; play, export (WAV or FLAC), reuse
   its style, or delete it.

## Writing an original

Click **New Song** above the library, press ⇧⌘N or select *Original* on a blank project.
No recording is needed. Type a title and choose **Write from Title**. Add an
optional story or mood, choose the language, then generate a chorus, short
song or full song. Edit the draft and use ⌘[ and ⌘] to compare versions
while the sheet is open. **Use & Choose Style** moves to the next step.
When lyrics already exist, the default action appends the draft. Replacing
them requires confirmation. Closing the sheet discards unaccepted drafts.

You can also type or import lyrics directly. Put [Chorus], [Hook] or
[Refrain] on a line above the words you want to audition. YuE2 and ACE Flash
compose without a reference score. YuE2 uses the length as a ceiling.
Flash targets the selected length, up to ten minutes. Ranking an original
skips the melody comparison because there is no reference.

## Shaping the sound

Both modes have the same Style screen. Browse preset families or search
by genre, instrument or mood. **Style Builder** lets you combine era,
groove, instruments, production and arrangement. BPM here is a suggestion.
Use *Blend* to add to a preset or *Replace* to build a new sound. Apply,
then choose *Save as Preset* to keep it for other projects.

**Singer** pairs playful stage names with vocal descriptions. Try **Carly Rae
Whisper** for soft, lightly raspy female pop. The engine receives the editable
vocal direction. Changing a display name leaves existing projects and their
vocal prompts intact.

**Try 3 Styles** opens three editable arrangements. **Suggest for Song**
uses the current title, lyrics and style to propose alternatives. Pick a
singer for each, use one style or audition all three. The three previews
leave the project’s current style intact. Title-based writing and tailored
suggestions require macOS 26 and Apple Intelligence. Manual editing, the
three starting arrangements and the Style Builder work without it.

## Finding a project

Press **⌘K** and type a title, artist, saved style or words from the style
description. Use ↑ and ↓ to select, Return to open or Escape to cancel.
Right-click a project to pin it. The Library menu switches between song
groups and all projects by recency. Groups match shared recordings,
byte-identical imports or the same title and artist, so distinct recordings
with identical tags can appear together. Each project keeps its own edits.
No files are merged. Large libraries start with unrelated groups collapsed.

Edits save automatically, including a custom style entered before the song.
A dot marks pending changes. ⌘S saves immediately. ⌘1, ⌘2, ⌘3 and ⌘4 open
Song, Style, Create and Queue. ⌘Return starts a ready render. Opening another
project leaves the current render running. Quitting stops active jobs.

## Rendering tips

Create keeps model and length visible above your takes. YuE2 also shows
render quality and guidance. Covers include a tempo slider. While a job
is running, you can still see the settings.

- In **Create → Score**, use **Listen Now** to transcribe a cover before
  its first take. Switch between **ABC** to edit notes, chords or tempo and
  **Piano Roll** to see the score. Moonshift remembers your choice.
  Amber notes show the melody, blue notes show other parts, and longer
  blocks mean longer notes. Click a beat to hear the written notes, or jump
  to a named section. Choose 4 or 8 bars per page.
- A take with a saved score has **… → View Piano Roll**. This plays the
  recording alongside its saved notes. The performance can drift from
  the written timing. This also works for scored original songs.
- A length is a ceiling. A shorter song ends sooner; a song longer than the
  limit is cut off, and the take says so.
- Every take uses a new random seed, so the same settings give a new performance.
- If YuE2 rendering stops partway, the song already written is kept. *Resume
  Rendering* finishes it; *in Sections* is steadier on long songs.
- Memory and progress guards stop a job that would exhaust memory or has stalled.
- Singers are new voices shaped by a description. They do not clone a recording.

## Choosing a model

**YuE2** is the default. Keep *Full* for 32 rendering steps, or use *Draft*
for 8 when comparing singers or styles. In a draft take’s menu, choose
*Finish Draft at 32 Steps* to render the saved arrangement and seed again.
The draft stays in your library. This works independently of 4-bit or 8-bit precision.

**[ACE Music](https://acemusic.ai) V1 Flash** is experimental. Select *ACE Flash*
in Create and click *Install*. It uses the same transcription, score edits,
tempo, lyrics and voice description. The separate MLX download adds about
11 GB of weights plus its runtime. On a 36 GB Mac, Moonshift recommends 24 GiB available
for a full Flash render. That includes an estimated 18 GiB for the render
and a 6 GiB reserve for macOS. Review the [community license](https://huggingface.co/ACE-Music/ACE-Music-V1-Flash/blob/main/LICENSE)
before use.

Flash targets the score duration up to the selected length or 10 minutes,
whichever is shorter. Language, style, voice description and lyrics including
section labels share 4,096 characters. The language model unloads before
audio rendering. Flash does not support YuE2 guidance, drafts, extensions
or resuming a partial take. Agents can select it with `quality: "flash"`.

**YuE2 RS 4.6B** is an optional, larger YuE2 from Ruach Studio
([model card](https://huggingface.co/goldhub/YuE2-RS-FTW-4.6B)). It has 38 layers
instead of 28 and takes the same lyrics, style, scores, guidance and drafts.
Select *YuE2 RS · 4.6B* in Create and install it. Setup downloads the author's
9.3 GB weights, checks them, converts them to an 8-bit model on your Mac and
then deletes the download, so it needs about 15 GB free while it runs and keeps
5.6 GB. It renders about a fifth slower than YuE2 8-bit and needs about 1 GB more
memory, plus a larger song cache. Automatic never chooses it. Its weights are
under CC BY-NC-SA 4.0; the card says organisations need a licence from the
author. Moonshift pins the version it was tested with, not the later v2.
Agents can select it with `quality: "rs"`.

## Melodies and repairs

For originals, select **ACE Flash → Explore 3 Melodies** in Create. Each
preview plays the written notes with a simple local synthesizer. Choose
**Render Song** to make a sung version with the audition's score, words
and style. The performance can vary. Deleting the previews leaves finished
takes intact.

## Enhance after generation

In **Create → After render**, turn on **Auto Enhance**. It starts with
**Polish**, **Vocals only** and **60%** strength. This preference applies
across projects. Each generation remembers its settings when queued.
After a successful render, Moonshift keeps every original and queues one
enhanced copy per take. Cancelling that second pass leaves the original
available. Melody auditions, chorus previews and edits skip Auto Enhance.
Use **Edit Take → Versions** to compare the pair.

## Edit a take

In **Create**, choose **Edit Take…** on a finished song. Each saved edit
creates a new take. Use **Versions** to listen back or **Edit from Here**
to try another direction from an earlier take.

- **Fix Section**. Choose a lyric line or drag across the waveform. Choose **Fit Selection** to zoom around the line. The magnifiers change the
  scale, the overview lets you pan, and **Full Song** resets the view.
  Enable **Loop** and press **Play Selection** to keep listening as you
  drag either gold handle to trim or move the highlighted area. Use the arrows beside each time to adjust by 0.05 seconds. Line
  timings are estimates, so check **Play Selection** and adjust the range.
  Change the words or leave them for a fresh delivery. A similar syllable
  count helps. Try a direction like “quieter guitar, softer snare”. On
  supported Macs, **Refine** uses Apple Intelligence to polish the direction.
  Start with **Base** for speed or try **XL Base** for another interpretation.
  Both use ACE-Step Repaint with the surrounding audio. **Create Repaired Take**
  blends the result inside the selection and preserves the audio outside it.
  The voice, words and timing can vary. On scored ACE takes, **Flash · Full
  render** can also generate a whole performance and blend in just the selection.
- **Enhance**. Pick **Smooth** for adaptive EQ, **Restore** for Apollo
  restoration or **Polish** for Apollo followed by gentle EQ. For Restore
  and Polish, **Vocals only** uses Demucs to isolate the voice and adds
  the change back to the original mix. Some instruments can bleed through.
  Choose **Prepare Preview**, then play and switch **Before / After**
  without restarting. Click the waveform to seek. Strength blends the
  original and processed versions. **Save Enhanced Take** saves the After
  blend even when listening to Before. The original stays in Versions.
  Install Apollo from this panel or run `scripts/setup-apollo.sh`.
- **Mix**. Choose **Demucs** for six stems or **DeFormer-S** or **DeFormer-M**
  for twelve. DeFormer separates acoustic and electric guitars, piano, keys,
  strings, winds, pitched percussion, sitar and effects alongside vocals,
  bass and drums. Both DeFormer models are for non-commercial use only.
  Choose **Install** once for each model, then **Separate**. On Apple Silicon
  with Metal, DeFormer defaults to **MLX · GPU**. The **CPU** setting keeps
  full precision. Switching processors recalls that processor's split for
  the current model and take. Earlier splits are under **CPU**.
  Parts can bleed into each other.
  Mute or solo parts, lock levels, preview the mix and export individual
  parts. **Save New Mix** keeps the parts available for later adjustments.
- **Add Layer**. Pick an instrument and describe how it should play.
  ACE-Step Lego generates a separate part. Open **Mix** on the new take
  to balance it against the backing.

Install missing engines from the editor or run `scripts/setup-step.sh`
for both sizes and shared weights and `scripts/setup-stems.sh` for Demucs.
Use `scripts/setup-deformer.sh deformer-s` or `scripts/setup-deformer.sh deformer-m`
for the two optional models. Both use the same isolated runtime. Older
installations can add the accelerator with **Install MLX** in Mix. The
installer uses the Xcode Command Line Tools to compile the C++ network
against MLX 0.32.5 and PyTorch 2.10.0. The CPU option remains usable if
the MLX build fails. Both processors reuse the same weights.

MLX runs the network in FP16. Resampling, Fourier transforms and overlap-add
remain in FP32. DeFormer processes four-second windows with 50% overlap.
Long takes can take hours on CPU.
If [Hugging Face](https://huggingface.co/facebook/DeFormer) requires access,
accept the model terms and run `hf auth login` before retrying **Install**.
The installer also checks for a manually downloaded `deformer_s.pt` or
`deformer_m.pt` in `.deformer/weights/` and verifies the file's SHA-256.
Allow about 26 GB for the ACE-Step weights alone, plus space for the
runtimes, stems and new takes.

With all three splitters installed, run `scripts/benchmark-stems.sh --mlx "clip.wav"`
from the checkout with a stereo 48 kHz file. This requires a visible Metal
GPU. Use `--cpu` for a CPU comparison. Demucs always runs on CPU.
The benchmark runs the models
one at a time, counts startup and FLAC writing, and checks each file's
sample rate, channel count and frame count. It keeps the stems in
`build/StemBench/` and reports elapsed time and peak memory. It measures
speed and alignment only. Assess separation quality by listening to the
individual stems.

## From a hum to MIDI

In a new cover, choose **Hum a Melody…** to record up to 60 seconds.
Recording starts when you press Record. Use SheetSage2 to transcribe
the melody. In the piano roll, audition the score with a choice of 37
General MIDI sounds. Toggle **Ghost notes** to see the accompaniment
and choose **Export MIDI…** for a format 1 file with separate written voices.

New ACE take folders keep the score, session events and a state.npz checkpoint
with plan, model options and music tokens when generated. For a Flash repair the
checkpoint describes the candidate performance, and metadata.json records
the source and selection used for the final mix. Raw temporary PCM is discarded.

## Artwork and synced lyrics

**Cover Art** in Create opens a local 512 × 512 image generator. Edit the
suggested description, generate alternatives and choose **Use Cover**.
The first installation downloads [Tiny-SD](https://huggingface.co/segmind/tiny-sd)
(1.06 GB of weights) and a separate Python environment. Further generations
work offline. The artwork menu also accepts images and offers Image Playground
on supported Macs.

WAV and FLAC exports of songs with lyrics also save a matching UTF-8
**.lrc** file. Keep both files together with the same base name for players
that support synced lyrics. Moonshift uses the saved take's words and score,
then refines timing with local speech recognition when available. It uses
an existing isolated vocal if available. Speech models can require a
first-time download. Where neither score nor recognition can locate the
words, timing is evenly spaced and approximate.

## Auditioning a song

- **Audition Chorus** in Create offers *Current Style* or *Multiple Styles*.
  The latter opens Night Shift. Choose styles or pick a random set. Moonshift uses the first sung chorus,
  hook or refrain that has matching words. For covers without such a marker,
  edit the score to add `% chorus` at a bar boundary and label the lyrics
  `[Chorus]`. Choose **Make Full Song** from the take menu to perform the
  original complete score and words with that style. The full performance
  can sound different because the musical context changes.
- **Compare Engines** queues the same score, lyrics, tempo, style, seed
  and length setting through YuE2 and Flash. Choose a chorus or the whole
  song. Chorus comparisons use YuE2 Draft. Both engines must be installed.
  The same seed does not guarantee the same interpretation across models.
- **Blind A/B** randomizes an engine pair, the latest two takes, or a
  random pair. Use A and B to switch or Space to pause. Moonshift lowers the louder track when it can measure both.
  Switch while playing to keep your place. Listen to both
  and vote to reveal the engines, job times and peak memory. A star marks
  your choice.
- **Rank Takes** runs local checks on demand. It transcribes each take
  and saves a vocal and backing stem for reuse. This costs time and disk
  space. The first run can download Demucs and a macOS speech model.
  The score weights melody at 50%, recognized words in order at 40% and
  vocal presence at 10%. Melody measures pitch class every 100 ms with
  up to one second of timing adjustment around the start or first sung
  note, allowing for pickups up to eight seconds. Vocal presence measures how
  often the active vocal is within 12 dB of the backing or louder.
  These are estimates. Speech recognition can miss singing. Missing
  measurements show a dash and the remaining weights are rescaled. Compare
  like sections with the same measurements. Choose *Recent* to restore
  chronological order.

Moonshift converts supported ABC scores to sixteenth-note units for rendering
so both engines follow the written durations. The editable score stays intact.

### Memory warnings

If available memory falls below the recommendation, choose **Create Anyway**
to start a cover or original. The recommendation is a conservative estimate.
Rendering with less memory may increase swapping and slow other apps.
Moonshift checks memory again when the job reaches the front of the queue.
Critical pressure, very low available memory and hardware limits can still
prevent a start. Live memory limits remain active throughout the render.

To restore stricter checks, enable **Settings → General → Require recommended
memory before rendering**. Agent requests keep strict checks. A queued job
with a temporary shortfall retries for up to 90 seconds. Cancel from Queue
or Create.

With strict checks on, **Allow short auditions with less free memory** lets
single previews up to 30 seconds start with 6 GiB available on Macs with
at least 32 GiB under normal memory pressure.

## Local storage

For new takes and stems Moonshift checks the decoded FLAC against the
original WAV sample by sample. If they match, it keeps the FLAC master
and makes a WAV on export. If they differ, it retains both. Existing
takes are left alone. Agent clients should read the `flac` field when
`wav` is null.

New transcriptions keep a fingerprint of the recording and the installed
transcription code and checkpoint metadata. Reimporting identical bytes
under a different filename can reuse a matching finished score. Each job
keeps an independent preview, so deleting one cover leaves the other intact.
Earlier jobs without fingerprints remain playable.

## Working with an agent

Moonshift has a built-in [Model Context Protocol](https://modelcontextprotocol.io)
server, so an AI agent can do what you can: read a cover's lyrics, style and
ABC score, change them, and render the result. Give it the score and ask it to
reharmonize the chorus, write a solo, or adapt the words to a new style; each
revision renders as a new take.

While Moonshift is open, the server answers at `http://127.0.0.1:8766/mcp`
to agents that send its token. Settings › Agents shows the command for Claude
Code with your token filled in, ready to copy:

```sh
claude mcp add --transport http moonshift http://127.0.0.1:8766/mcp --header "Authorization: Bearer <token>"
```

The token stays the same across launches; *New Token* in Settings replaces it
and disconnects agents added with the old one.

| Tool | What it does |
| --- | --- |
| `status` | Which models are installed, free memory, and what is rendering |
| `list_covers`, `get_cover` | Read covers, including the score and the audio paths of takes |
| `create_cover` | Start a cover from a recording on this Mac |
| `update_cover` | Change lyrics, style, singer, tempo, length, quality, or the score |
| `transcribe`, `create_take` | Listen to the recording; render the cover as it stands |
| `get_job`, `cancel_job`, `delete_take` | Follow, stop, and remove work |

A score an agent writes replaces the transcription until you choose *Use
Original Score* in the Score section of the Create screen, where you can also
read and edit the score yourself. Edits made by an agent appear in the app
as they happen, alongside any you are making. The server only answers on this
Mac, only to agents with the token, and refuses requests from web pages.

## Optional online lookup

Off until you turn it on. *Find Online* sends the song's title and artist to
LRCLIB. Naming an unrecognised recording sends a short audio fingerprint to
Shazam through ShazamIO, an unofficial interface that may change. Matches can
be wrong, so lyrics are shown for review before they replace anything, and
their source is saved with the cover. Recordings and covers are never uploaded,
and with lookup off the app works offline once the models are installed.

## Updates

The downloaded app checks GitHub for a newer release about once a day, sending
only its version. When there is one, it shows what changed and offers *Install
and Relaunch*; it installs only a build signed and notarized for Moonshift, and
never while a cover is being made. *Moonshift › Check for Updates…* checks at
any time, and Settings › General turns the daily check off. A build made from a
checkout does not update itself.

## Build

Requires Apple Silicon, macOS 14 or later, and Xcode 26 or later (for the Icon
Composer icon).

```sh
./scripts/build-moonshift.sh              # build/Moonshift.app, for this checkout
./scripts/build-moonshift.sh --notarize   # the same, notarized
./scripts/build-moonshift.sh --release    # self-contained, notarized, as a .dmg
./scripts/test-swift.sh                   # engine tests
uv run --no-project --with pytest python -m pytest -q tests   # transcription helper test
```

A local build is signed with the Developer ID certificate when it is in your
keychain, so macOS remembers the app's permissions across rebuilds; otherwise
it is signed for this Mac only. The signing identity can be overridden with
`MOONSHIFT_SIGN_IDENTITY`.

Notarizing uses the [`asc`](https://asccli.sh) command line tool and a Developer ID certificate. Set `MOONSHIFT_SIGN_IDENTITY` and `MOONSHIFT_ASC_PROFILE` for your team; the script signs, submits, staples the ticket and runs a Gatekeeper check. An `asc` profile is separate from a `notarytool` keychain profile.

A checkout build is tied to its folder: models and covers stay there. A release
build can run from anywhere: it carries the transcription helper, the setup
scripts, uv and the compiled music engine inside the app, and is written to
`build/release/`.

## Setup without the app

From a checkout, setup also builds the music engine, so it needs uv, CMake and
Apple's command line tools. The app's setup screen checks for them and offers
to install missing ones with Homebrew. (The release app ships that engine
prebuilt and needs none of these.)

```sh
./scripts/setup-moonshift.sh          # 4-bit music model, transcription, lookup helper
./scripts/setup-moonshift.sh q8       # 8-bit music model instead
./scripts/setup-moonshift.sh flash    # optional ACE Music V1 Flash, transcription and lookup
./scripts/setup-moonshift.sh lookup   # only optional song identification
```

Everything is installed inside this folder, and finished downloads are reused.
Generation itself never downloads anything.

## What lives where

| Path | Purpose |
| --- | --- |
| `native/` | The SwiftUI app. `Engine/` is the local engine: `Library` keeps covers and jobs, `JobRunner` and `MusicRender` run the models, `AgentTools` and `LoopbackServer` serve agents, `Lyrics` and `SongLookup` read lyrics and song details. `Model/` holds app state, `Views/` the interface, `Resources/Moonshift.icon` the Icon Composer document |
| `studio/` | The one model that runs in Python: `covers.py` transcribes a recording with SheetSage2. `recognize.py` is the optional Shazam helper |
| `scripts/` | Build and setup |
| `data/` | Your covers, imported songs and takes |
| `.models`, `.runtime`, `.covers-venv`, `.lookup-venv`, `.cache` | Model weights, the music engine, and Python environments |

The agent endpoint listens only on `127.0.0.1:8766`, needs the token kept in
`.runtime/agent-token`, refuses requests from web pages, and closes with the app.

## License

Moonshift — Copyright (C) 2026 Alan Bradburne

This program is free software: you can redistribute it and/or modify it under
the terms of the GNU General Public License as published by the Free Software
Foundation, either version 3 of the License, or (at your option) any later
version. It is distributed in the hope that it will be useful, but WITHOUT ANY
WARRANTY; see [LICENSE](../LICENSE) for the full terms.

The license covers Moonshift's own code. Downloaded models and runtimes keep
their own terms, which are non-commercial for the music and transcription
models; see the [third-party notices](../THIRD_PARTY_NOTICES.md).
