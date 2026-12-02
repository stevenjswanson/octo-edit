# OctoEdit — transcript-driven clip editor for Zoom recordings (macOS)

*The design document. Started 2026-10 as the plan for Stages A–C; brought up to date
2026-12-02 with everything built since (Stage D below). Where the original plan and the
code disagree, the code and this revision win. User-facing reference: `README.md`;
rules for marking clips: `docs/clip-annotation-for-ai.md` (also `octoedit guide`).*

## Context

Steve records Zoom calls two ways: Zoom's own cloud recording (which yields a `.vtt` transcript with speaker names) and a separate higher-quality recording of the same call (typically 4K, but any format AVFoundation can read), which starts at a slightly different moment and so is misaligned from the Zoom timeline. The goal is a native Mac app where you cut that **input video** into independent clips *by editing the transcript* rather than scrubbing a timeline: define clip start/end, strike out regions to omit, fine-tune the exact cut point relative to adjacent words, preview the result, name each clip, and export every clip hardware-encoded at the input's own resolution and frame rate, with a title-card still and machine-readable sidecars for downstream tools (branding, upload).

Decisions already made:
- Zoom `.vtt` supplies speaker labels + clean text; **local speech recognition on the source audio supplies word-level timing**; the two are text-aligned.
- ~~AI clip names via the on-device Apple Foundation Models framework, behind a `ClipNamer` protocol.~~ **Dropped (2026-11).** Clip titles are now written by hand or by an outside tool (the `clip-titles` skill, which works from search data) and land in the `{clip "Name"}` marker or the `suggestions:` list. The on-device model is still used, but only to help name *speakers*. (The removal of `ClipNamer`, `octoedit name` and the ✨ button is in the working tree, not yet committed, as of 2026-12-02.)
- Each clip exports as its **own independent file at the input video's resolution and frame rate**, re-encoded with the **hardware encoder** (VideoToolbox via AVFoundation). The input video is any container/codec/resolution AVFoundation can read; nothing in the design is 4K-specific.
- Joins at omitted regions: **hard video cut + ~20 ms audio crossfade**.
- Document format is **Markdown-ish markup** (`transcript.md` + `words.tsv`), not JSON; YAML front matter parsed with **Yams**.
- Speech-to-text: **Apple `SpeechAnalyzer` first**, behind a `Transcriber` protocol so the rest of the app never sees which engine is in use; WhisperKit is the swap-in if the A0 spike disappoints.
- Transcript editor: **native TextKit 2** (mockup reviewed); draggable boundary markers are the risk item, with keyboard/inspector-only movement as the fallback.
- **Non-sandboxed** to start (Developer-ID signing still pending; builds are Apple Development signed), but all file access goes through one `SourceLocator` type so adding security-scoped bookmarks later is a local change. *(As built, no `SourceLocator` type exists: the source path is resolved in Load/Save and by the app's Locate… flow, so sandboxing would first need that gathered into one place.)*
- **Speakers matter (changed 2026-10-30).** Earlier, speakers were treated as decoration, because Zoom credits one room account for everything. Speakers were kept in the format but never drove paragraph merging. Now faces will drive cropping, so who is speaking must be right.
  - Speakers come from **voice diarization** (FluidAudio), named from a **roster** you can give at ingest.
  - **Every paragraph has exactly one speaker.** Even a one-word interjection gets its own paragraph rather than being folded into a neighbour; mis-attribution is worse than clutter.
  - Clip titles still never include names.
  - See Stage C.
- **Framing follows speakers (revised 2026-10-31).** One project-wide setting, `framing`, picks the output shape: **source** (as the file came in, the default) or **9:16**.
  - With 9:16, every clip is cropped to a full-height column of the shot, with the sides cut off. Nothing is cropped tightly or zoomed.
  - The column is centred horizontally on the current speaker's face, so it follows the speaker as turns change.
  - The shape is the same for the whole clip. There are no per-clip settings and no overrides in `transcript.md`; the crop comes only from paragraph speakers plus Vision face tracks.
  - Speaker changes are a quick **dip through black** (`speakerFade`, default 0.2 s; 0 = hard cut), not a pan; the source's own cuts stay hard cuts (revised 2026-11-02).
- **Added in Stage D (2026-11):**
  - **Every clip has a title-card still**, a single frame of its main speaker, picked automatically from the face tracks or chosen by hand (`still=`). Exports write it beside the clip for the branding tool.
  - **Exports are for other tools as much as for people:** one folder per clip, numbered by place in the video, with captions, notes, a `.timeline.json` and the still; an optional **post-export program** (the seminar's `brand-clip`) runs on each clip, and its output becomes the export.
  - **A project can switch videos** (Replace Video): edit on a small copy, export from the 4K original, without losing cut points.
  - **Per-clip flags** in the marker: auto-levels (on by default), left out of exports, chosen still.
  - **Speakers and faces are found at import by default**, since framing and stills depend on them.

Machine: M1 Max / 64 GB, macOS 26.3, Xcode 26.6 — so we can target macOS 26 and use the new `SpeechAnalyzer` API.

---

## Technology choices

| Concern | Choice | Why |
|---|---|---|
| App / UI | Swift 6, SwiftUI views in an AppKit `NSDocument` app, macOS 26 deployment target, Xcode project generated by XcodeGen | `HSplitView`/`VSplitView` layout, `@Observable` model. `NSDocument` rather than `DocumentGroup`, because Load/Save need the package URL, which `FileDocument` never gets (decided in B1) |
| Transcript editor | `NSTextView` (TextKit 2) wrapped in `NSViewRepresentable`, custom attributes per word | SwiftUI `Text` can't do per-word hit-testing/selection over an hour of speech; TextKit 2 gives selection, layout, and attributed rendering (strike-through for omitted, color bands per clip) and stays fast at ~10k words |
| Speech recognition | Apple `Speech` framework — `SpeechAnalyzer` + `SpeechTranscriber` with `attributeOptions: [.audioTimeRange]` (macOS 26). Pluggable protocol so **WhisperKit** (CoreML Whisper, SPM) can be swapped in if Apple's word timings/accuracy prove insufficient | On-device, zero dependencies, fast on Apple silicon, gives `CMTimeRange` per attributed run (≈ per word). WhisperKit is the proven fallback with DTW word timestamps |
| Video playback / scrubbing | `AVPlayer` + `AVPlayerView`, `AVMutableComposition` for the clip preview | Composition = list of time ranges from the source; AVPlayer plays it directly, so the preview is exactly what exports |
| Audio crossfade at joins | `AVMutableAudioMix` with `setVolumeRamp` across a ~20 ms overlap on the composition's two audio tracks (alternate segments between track A and B) | Standard AVFoundation technique; no custom audio code |
| Input video | Any container/codec/resolution/frame rate `AVAsset` can open (4K HEVC is the expected case, not a requirement); first audio track read for transcription and waveform; English speech | One code path for all inputs; media properties are read from the asset whenever needed and never stored in the project |
| Export | `AVAssetExportSession` (in use; `AVAssetWriter` never became necessary). A supercut joins already-exported clips with the passthrough preset, no re-encode. Preset chosen from the source's dimensions when one matches exactly (`HEVC3840x2160`, `HEVC1920x1080`, `1280x720`, … and H.264 equivalents); otherwise (1440p, portrait, odd sizes, 10-bit/HDR) `AVAssetExportPresetHighestQuality`/`HEVCHighestQuality`, which keeps source dimensions; `AVAssetWriter` only if a preset proves lossy or we need explicit bitrate control | Uses VideoToolbox hardware encoder, frame-accurate because we re-encode; **output defaults to the input's codec, resolution and frame rate** (`--codec` / `defaults.codec` override); `ffmpeg` not bundled (it's on this machine but we avoid shipping/signing it) |
| Waveform | `AVAssetReader` → PCM → RMS buckets (e.g. 1 ms and 20 ms resolutions), cached in the document package; drawn with SwiftUI `Canvas` | Needed for the boundary fine-tune view and to snap cuts to silence |
| Thumbnails | `AVAssetImageGenerator` at clip start (+ a few frames for hover-scrub later) | Built-in |
| Alignment (Zoom VTT ↔ ASR words) | Token-level Needleman–Wunsch / Myers diff on normalized text, then robust offset estimation (median Δt per aligned run, piecewise so Zoom pauses/gaps don't break it) | Pure Swift, unit-testable, no ML |
| Document format | `.octoedit` **package** (directory): `transcript.md` (Markdown-ish markup with YAML front matter — the unified transcript + edits), `words.tsv` (recognizer words with timings), the original Zoom `.vtt`; plus a regenerable `cache/` (`waveform.bin`, `thumbs/`) and `exports/` | Human-readable and hand-editable; markers anchor to neighbouring words so accidental deletions don't break edits; diffable in git (`cache/` and `exports/` are gitignored). Details below |
| YAML front matter | **Yams** (SPM package) | Don't hand-roll YAML |
| File access | Plain paths now; all file opening goes through one `SourceLocator` type that can later wrap security-scoped bookmarks | Start non-sandboxed, Developer-ID signed, without making sandboxing later harder |
| Speaker naming | Textual cues first (`CueSpeakerNamer`: self-introductions, being addressed by name), then Apple **Foundation Models** on-device for the voices still unnamed (`FoundationModelsSpeakerNamer`); behind `SpeakerNamer`. Clip naming was dropped (see Context) | Local, free, no key, no data leaves the machine |
| Speaker diarization (Stage C) | **FluidAudio** (Apache-2.0, Swift/CoreML, SPM) offline pipeline (pyannote segmentation, WeSpeaker embeddings, VBx clustering), behind a `Diarizer` protocol | Spike 2026-10-30 on the intern panel: 149× real time and 94% word agreement with hand labels. Models (21 MB) download once, like SpeechAnalyzer's assets |
| Face tracking (Stage C) | Apple **Vision** `VNDetectFaceLandmarksRequest` (plus yaw, since 2026-11-17) at 10 fps via `AVAssetReader` (a per-frame `autoreleasepool` is required), behind a `FaceScanner` protocol | First-party, no dependency. Spike: 3.5× real time on 4K; the panel and podium faces matched their speaker 100% by seat. Audience shots are weak, which is accepted |
| Framing (Stage C) | `AVMutableVideoComposition` with per-segment crop/scale transforms in `Render/Compose` | Same composition for preview and export, so crops can't diverge |
| Auto levels (Stage D) | Core Image auto-enhance (as Photos: tone curve, face-aware skin balance, vibrance, shadow lift), measured on frames spread through the clip, averaged, applied unchanged to every frame | Never flickers or pumps the way per-frame correction does |
| Title-card stills (Stage D) | Coarse pass over `cache/faces.tsv`, then Vision face-capture quality, eye openness and lip gap on a few exact frames; scores cached in `cache/stills.tsv` | The whole talk is never decoded again; see the Stage D section |
| Tests | XCTest for alignment, time math, document round-trip, composition building; a 10-second 4K fixture generated with `ffmpeg` for export tests | — |

---

## Interface sketch

The original mockup had a source pane and a separate clip-preview pane side by side. As built
(revised through 2026-11-23), **one video area** shows either the recording or the selected
clip's preview (both players stay alive, so switching is instant), with the clip's info and
title card beside it. Each of those two side panes can be hidden.

```
┌────────────────────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●   seminar.octoedit                                                                    │
├───────────────────────────────────────┬──────────────────────────┬──────────────────────┬──┤
│ clip 0:12.3 · source 00:23:58.433 ·   │ Clip 2 of 9   ‹ Prev  Next › ⊟│ Title card        ⊟│  │
│ frame 43153 ⧉                 1.5× ▸  │ [Budget update for FY27     ] │ ┌────────────────┐ │  │
│                                       │ Suggestions ▾                 │ │                │ │  │
│      VIDEO: the selected clip as it   │ File: C02-budget-update-…mp4  │ │  9:16 still of │ │  │
│      will export (omissions cut,      │ ☑ Auto levels                 │ │  the main      │ │  │
│      crossfades, 9:16 when chosen),   │ ┌──────────────────────────┐  │ │  speaker       │ │  │
│      or the recording itself after    │ │ Notes (exported as .md)  │  │ │                │ │  │
│      a click outside every clip       │ │                          │  │ └────────────────┘ │  │
│  ▶ ━━━━━━━━━●━━━━━━━━━━  AVPlayerView │ └──────────────────────────┘  │ Automatic · 20:35.5│  │
│                                       │                               │ [Choose…][Automatic]│  │
├───────────────────────────────────────┴──────────────────────────┴──────────────────────┴──┤
│ (● Cut ○ Edit Text) ☑ Follow  Speakers… ☐ Show faces ☑ Auto preview ☐ 9:16 preview          │
│ ☑ Clip info ☑ Title card   Speaker fade ━●━ 0.20 s                         [search…      ] │
├────────────────────────────────────────────────────────────────────────────────────────────┤
│ TRANSCRIPT (TextKit 2)                                                                      │
│ ▌[00:23:46] Steve Swanson ▾  ▐CLIP▌ For FY27 the campus allocation is ~~um, let me find~~   │
│ ▌                            flat in nominal terms…                                         │
│ ▌[00:24:10] Dean Chen ▾      Can you say more about the second one?                          │
│   (▌ = speaker colour stripe; clip bands coloured per clip; others dim)                     │
├────────────────────────────────────────────────────────────────────────────────────────────┤
│ CLIPS (drag the top edge to make cards bigger)                    [Export…] [Re-export Changed]│
│  ┌──────┐ ┌──────┐ ┌──────┐●┌──────┐                                                        │
│  │frame │ │frame │ │frame │ │frame │   ● = export out of date                              │
│  └──────┘ └──────┘ └──────┘ └──────┘                                                        │
│  1 Welcome  2 Budget…  3 Hiring  4 Q&A                                                      │
│  ☑ Export   ☑ Export   ☐ Export  ☑ Export                                                   │
└────────────────────────────────────────────────────────────────────────────────────────────┘
```

- **Hiding the side panes** (Stage D): the ⊟ button in each pane's header, the toolbar's
  *Clip info* / *Title card* boxes, or Playback ▸ Show Clip Info (⌥⌘I) / Show Title Card (⌥⌘T).
  A narrow strip at the window's right edge has a button per hidden pane to bring it back.
  Remembered across launches.
- **Frame readout** (top left of the video): clip time as the player counts it, the source
  frame's time in the `still=` form and its number; ⧉ copies the time. Arrow keys step frames.
- **Title card pane**: the still as large as the pane allows; clicking it or *Choose…* opens
  the picker (the automatic pick, then candidates from the clip's opening, later in the clip,
  and the whole talk, best first); *Automatic* removes a chosen still.
- **Shelf cards**: right-click for Rename…, Export…, Re-export, Show in Finder; the *Export*
  checkbox is the clip's `noexport` flag. A multi-clip selection can be deleted at once.
- **Banners** above the transcript: load issues, the input video missing (*Locate…*), and
  Replace Video's summary of what changed.
- There is no Settings window: project settings live in the front matter and the Export
  sheet; viewing preferences (Auto preview, 9:16 preview, Show faces, pane visibility) are
  per window and remembered.

**Boundary inspector** (popover when a boundary marker ▐▌ is selected, or ⌘B):

```
┌─────────────────────────────────────────────────────────────┐
│ Clip 2 · START boundary          anchored to: ▶ "For"       │
│                                                             │
│   budget.      ◆         For      FY27                      │
│  ▂▃▅▇▆▃▁▁▁▁▁▁▁▁▁│▁▁▁▂▅▇▇▅▃▂▁▁▁▂▄▆▇▅▂                         │
│  ◀━━━━━━━━━━━━━━┃━━━━━━━━━━━━━━━━━━━━━━▶   (±1.0 s window)   │
│                                                             │
│  Offset from word start:  [-120 ms]  ◂ -10  -1f  +1f  +10 ▸  │
│  Snap: [to silence] [to word edge] [to frame]               │
│  ▶ Loop ±0.5 s around cut      Pre-roll gap: 120 ms         │
└─────────────────────────────────────────────────────────────┘
```
Same inspector for END boundaries and for both sides of an omitted region (an omit has an *out* boundary anchored to the word before and an *in* boundary anchored to the word after).

### Interaction model
- **Cut mode** (default): click a word → seek source (playback carries on from the word if it was playing); drag-select words → *New clip* (⌘K), *Omit*, *Extend clip to selection*, *Split clip at caret*, *Merge clips*; set clip start/end at the playhead; `⌫` omits selection, `⇧⌫` restores; `⌥⌫` deletes words from the transcript as text-edit mode would, without stopping playback; arrow keys step frames; boundaries draggable word-by-word; fine adjustment in the inspector (⌘B). Typing letters does not edit text. Emptying a paragraph deletes it.
- **Text-edit mode**: ordinary text editing to fix recognition errors and speaker names; never changes timing. Re-alignment against `words.tsv` runs when leaving the mode or saving (not per keystroke); markers visible but inert; `NSTextView`'s own undo is used inside the mode and collapsed into one model snapshot on exit. (Revisit after use: a single Descript-style mode is a possible simplification.)
- **Pane correspondence rules**
  - Transcript ↔ source video are *always locked*: the highlighted word is the source playhead; clicking a word seeks the source. The source plays everything, including omitted material.
  - Clip preview ↔ *selected clip* only. Selection changes by clicking a thumbnail, a word inside a clip's band, or a clip marker; during source playback selection follows the playhead into clips (*Follow playhead* toggle).
  - Position sync: clicking a word inside the selected clip (and not omitted) seeks the preview to the same moment in clip time; otherwise the preview holds and its readout says "not in clip".
  - Space plays the focused pane. Playing the preview never moves the source playhead; playing the source updates the highlighted word and, when inside the selected clip, the preview position.
- Clicking a shelf card selects the clip: the preview starts at the top of the clip, name/file fields populate, the transcript scrolls to the clip start and highlights its band (others dim), the source seeks to clip start. Double-click also plays it. *Previous* / *Next* in the clip panel step through clips the same way.
- **Auto preview** (⇧⌘P): after an edit, play the spot that changed.
- **Export sheet** (File ▸ Export Clips…): which clips (unchecked = `noexport`), resolution (full or 720p), framing, destination folder, individual clips and/or a supercut with YouTube chapters, the post-export hook (*Configure Export Hook…*); progress per clip, cancel. The shelf adds per-clip *Re-export* and *Re-export Changed* for clips whose export stamp no longer matches (see Stage D).
- **External edits**: when `transcript.md` changes on disk, a sheet shows the two versions' clips side by side, lined up by slug with differences marked, and asks which to keep.

### Editing speakers in the GUI (Stage C)
Everything below is a Core operation, so it has its own undo and round-trips through `transcript.md`.
- **Header menu.** Clicking a paragraph's speaker name opens a menu:
  - the roster names, each with its colour; picking one sets that paragraph's speaker
  - **New Speaker…**, which adds a name to the roster and assigns it
  - **Rename "Kathy"…**, which renames her everywhere: the roster and every header
  
  This replaces today's free-text Set Speaker alert.
- **Assign selection to a speaker** (Cut mode). Select words, right-click and choose *Speaker ▸ Kathy* (no shortcut keys — the user found ⌥1–9 impractical). The paragraph is split at the selection's edges and the selected part gets the speaker; it then joins a neighbouring paragraph with the same speaker, so moving "you." back to the speaker of "Thank" makes one paragraph. This is the one-gesture fix for a mis-attributed interjection or a turn boundary in the wrong place.
- **Speakers panel** (toolbar popover, which replaces the mock's speaker filter). One row per roster name, **in order of first appearance** in the transcript. Names not yet used come last. Rows can't be reordered. Each row has:
  - a colour swatch and an editable name; editing it renames everywhere
  - a face thumbnail from the face tracks, so "Speaker 7" can be recognised and named at a glance
  - speaking time

  A name can be removed only when no paragraph uses it. **Merge into…** is for when diarization split one person into two voices: it renames one to the other.
- **Rule enforcement.** Merging paragraphs with different speakers is refused, with a message offering *Assign to …* instead. Text-edit mode already leaves headers alone.
- **Colours.** Colours follow first-appearance order. Each speaker's colour is shown on the header and as a thin gutter stripe so turns are easy to scan.
- **Framing** (C5). The setting lives in the export sheet and the Speaker menu as *Export Framing: As Recorded / 9:16, Following the Speaker*, and writes `defaults.framing`. A separate *9:16 preview* checkbox (in the toolbar under the video since 2026-11-23) (a viewing preference, not saved in the project) makes the clip preview play the cropped column, so you see exactly what a 9:16 export looks like.

---

## Document format (the “unified transcript with edit timing” file)

### In-memory model (what the app edits)

```
Project
  source:      String                         // path to the input video, as written in front matter
  zoom:        { fileName, offset }?          // single informational offset (Zoom clock → source clock)
  words:       [ Word ]                       // unified transcript, source timeline
  paragraphs:  [ Paragraph ]
  clips:       [ Clip ]
  omissions:   [ Omission ]                   // omitted runs outside every clip, kept so a clip later drawn over them still leaves them out
  speakers:    [ String ]                     // roster (Stage C); the GUI shows it in order of first appearance
  settings:    { prePad, postPad, crossfade, codec?, framing, speakerFade, postExport?, findFaces }
               // codec nil = same as input; framing: source | portrait9x16; speakerFade: 9:16 dip length (default 0.2 s, 0 = cut);
               // postExport: { run, args } (Stage D); findFaces: false = `faces: off`

Word      { id, text, start?, end?, confidence?, paragraph }   // start/end nil = typed, never spoken
Paragraph { id, speaker?, zoomCue?, zoomOnly: Bool }           // exactly one speaker; never merged across speakers
Clip      { id, name?, notes: String, suggestions:[String], segments:[Segment],
            autoLevels: Bool = true, export: Bool = true, still: Seconds? }   // slug derived from name; still nil = picked automatically
Omission  { first, last: WordID, cutOffset?, resumeOffset? }
Segment   { in: Boundary, out: Boundary }     // gap between consecutive segments = omitted region
Boundary  { word, edge: start|end, offset /*seconds, may be negative*/ }
```
Media properties (duration, fps, dimensions, codec) are **not** stored anywhere — they belong to the video file and are read from the asset by Render and the GUI when needed. English only, first audio track only (matches the Zoom `.vtt`).
Terms: a **cue** is one timed caption block in the Zoom `.vtt` (input only, never edited); a **paragraph** is *our* grouping of words (editable speaker, mergeable); **words** carry source-timeline timing. Resolved time of a boundary = word.start/end + offset, clamped and frame-snapped at export. Anchoring to a *word* means re-running ASR or hand-editing text keeps edits meaningful, and “gap before the first word” is literally the `offset`.

Pads: `prePad`/`postPad` apply to a clip's **in/out** boundaries only; omit boundaries default to **0** (word edges are already silence-refined at ingest). Any boundary can override with an explicit `±Nms`. The **slug** is always derived from the name (`Budget update for FY27` → `budget-update-fy27`; unnamed → `clip-NN` by document order) and names the output file and the notes footnote; a second clip with the same name gets `-2` and a warning. `Envelope` (waveform) and thumbnails are **not** part of `Project`; they are regenerable caches (see package layout). `source` is a plain path string — the video is **never copied or moved**; Save writes it relative to the package when the video is in or beside the package's folder, absolute otherwise; if it isn't found on open, the GUI asks you to locate it and rewrites the path.

### On disk: `transcript.md` + `words.tsv`

`transcript.md` holds **text + edit markers**; `words.tsv` holds the recognizer's words (`start end confidence text` per line) with start/end **already silence-refined** at ingest (raw recognizer times are not kept). On load, the text is aligned against `words.tsv` (same NW/diff aligner used for Zoom matching, on normalized tokens — case/punctuation-insensitive) to re-attach timings — so deleting a word by hand just drops it, and nothing renumbers. Paragraph breaks and speakers come only from the markup; `words.tsv` has neither. Grammar:

- YAML front matter (parsed with Yams), all real keys: `octoedit` (format version: `1`, or `2` when any clip has `still=`, so older builds refuse rather than drop it), `source: <path>`, `zoom: {file, offset}` (optional), `defaults: {pre, post, crossfade, codec?, framing?, speakerFade?, faces?}` (codec omitted = same as input; `framing: "9:16"` crops to a speaker-following column, omitted means as the file came in; `speakerFade` written only when not 0.2 s; `faces: off` stops automatic face scans), `speakers: [names…]` (the roster, Stage C), `post-export: { run, args }` (Stage D; a bare `post-export: <program>` takes the default args `{timeline} -o {output}`), and `suggestions:` keyed by **clip slug** (title ideas for the Suggestions menu, written by hand or by outside tools since clip naming was dropped).
- **Roster rules (Stage C).**
  - A header name not on the roster is added on load (so typing a new name in a header just works), and Save writes it.
  - Roster names with no paragraphs are kept: they were given on purpose and can be assigned later. Save writes the roster in order of first appearance, with unused names last.
  - The roster holds **names only**, not voice-cluster IDs. Cluster IDs change whenever diarization reruns. Once the transcript exists, its headers are the truth about who speaks when, and face labels are recomputed from them (see C4).
- `[hh:mm:ss.d] **Speaker:**` starts a paragraph in the source clock; following lines until a blank line are its words. Timestamp is informational, regenerated on save.
- `> (hh:mm:ss.d) **Speaker:**` — Zoom-only paragraph (no source match); may not contain markers.
- `{clip ["Name"] [±Nms] [flags]}` … `{/clip [±Nms]}` — clip start/end anchored to the adjacent word; offset optional (default pads apply). Name optional: a bare `{clip}` is an unnamed clip (slug `clip-NN` by document order until named — handy for roughing in cuts). The output filename is always the slug of the name. **Flags** (Stage D, after the offset, any order): `nolevels` (auto-levels off; on is the default and isn't written; `levels` from older files means on), `noexport` (left out of exports and supercuts; `render --clip` can still export it), `still=hh:mm:ss.mmm` (the title card's frame, a source time to the millisecond, anywhere in the talk).
- `~~ … ~~` — omitted region; optional `{±Nms}` just inside each fence fine-tunes the out/in boundaries. Never wraps across lines (renderer limitation); adjacent omit lines merge.
- **Clip notes** are Markdown footnotes keyed by the clip slug: `{clip "Name"}[^slug]` in the body (reference emitted only when notes exist) and `[^slug]: free text…` collected at the end of the file in clip order; continuation lines indented 4 spaces. Stray footnotes (no matching clip) are kept, warned about, and shown in the app. Renaming a slug rewrites the footnote id.
- Text corrections are simply the text as written; the recognizer's original stays in `words.tsv`.
- Constraints enforced by Load (with line numbers). **Errors** (render refuses; GUI opens read-only with the error shown): unbalanced or nested `{clip}`, omit outside a clip, marker inside a `>` paragraph, unparsable front matter. **Warnings** (render proceeds; GUI shows a badge): duplicate clip name (second slug gets `-2`), omit touching a clip edge (meaningless), stray footnote, typed word with no timing adjacent to a marker, clip with zero kept duration.
- **Canonical serialization**: one fixed rendering for every construct (timestamp format, `±Nms`, defaults omitted, fixed wrap width, markers never split from their word) so `serialize(parse(f)) == f` for canonical files and an in-app edit produces a minimal git diff. Covered by a fixed-point test. A hand-written file is normalized on its first in-app save (one noisy diff, then minimal).
- The file is watched while open; on an external modification the app never reloads silently — it asks (reload from disk / keep the in-app version), showing both versions' clips side by side.
- **Paragraph layout (as built):** the writer puts each paragraph on one line (turn on soft wrap), rather than wrapping at a fixed width; that keeps diffs to the edited paragraph.

### Package layout (as built)

```
meeting.octoedit/
  transcript.md   text + edit markers (the document)
  words.tsv       timed words from ingest; rewritten only by replace-video
  *.vtt           the original Zoom transcript
  cache/          regenerable, gitignored: waveform.bin; faces.tsv (v2: face boxes, mouth
                  openness, yaw; no fingerprints); stills.tsv (v2: frame scores incl. raw lip
                  gap); words.before-replace.tsv after replace-video
  exports/        one folder per clip, C01-SLUG/ (numbered by place in the video, zero-padded
                  to the clip count): C01-SLUG-4k.mp4 (-9x16 when framed), .vtt, .md,
                  .timeline.json, .still.jpg, .octoedit-stamp; previews in preview/;
                  .unbranded/ staging while a post-export program runs
```

### Example `transcript.md`

```markdown
---
octoedit: 1
source: ../faculty-meeting-2026-09-30-4k.mp4
zoom: { file: GMT20260930-180002_Recording.transcript.vtt, offset: 3.420 }
defaults: { pre: 120ms, post: 180ms, crossfade: 20ms }
speakers: [Steve Swanson, Dean Chen]
suggestions:
  budget-update-fy27: ["FY27 campus allocation: flat means a 3% cut", "Why flat funding is a 3% cut"]
---

> (00:00:02.1) **Dean Chen:**
> Are we recording? Okay.

[00:00:01.4] **Steve Swanson:**
Welcome everyone. {clip "Welcome" -200ms} Thanks for making time on a
Wednesday. Today we have three items: the budget, the hiring plan,
and the new building. {/clip}

[00:23:46.3] **Steve Swanson:**
{clip "Budget update for FY27" -120ms}
For FY27 the campus allocation is
~~{+40ms} um, let me find the, uh, {-60ms}~~
flat in nominal terms, which means a real cut of about three
percent. We have three options.

[00:24:10.0] **Dean Chen:**
Can you say more about the second one?

[00:24:13.1] **Steve Swanson:**
Sure.

[00:24:13.6] **Dean Chen:**
Briefly.

[00:24:14.2] **Steve Swanson:**
The second option ~~[crosstalk]~~ defers two faculty searches
…so the committee should decide by November. {/clip +180ms}

[00:26:05.8] **Steve Swanson:**
{clip "Hiring plan"}[^hiring-plan]
Turning to hiring. We have authorization for two searches,
~~and I think, let me check, yes,~~
both in systems. {/clip}

[^hiring-plan]: Hold until searches are approved. Pairs with the budget clip.
```
Reading clip 2: starts 120 ms before "For", plays through "is" + 40 ms, omits "um, let me find the, uh,", resumes 60 ms before "flat", ends 180 ms after "November." The hiring clip carries a note as a footnote.

Two Stage C details are in the example:
- Dean's one-word "Briefly." is its own paragraph rather than being folded into Steve's, because every voice change starts a paragraph.
- With `framing: 9:16`, clip 2's column is centred on Steve, then cuts to Dean for his question. It stays on Steve through "Sure.", because the hold rule ignores Dean's brief "Briefly.", and then remains on Steve to the end.

---

## Architecture

Six components. The outer five talk only to the Core, never to each other. Each is one Swift package target (Ingest and Render have a couple of internal sub-targets so their heavy frameworks stay contained). One Xcode workspace, one `Package.swift`.

```
                 source video + .vtt                 .octoedit package
                        │                               │
                        ▼                               ▼
                   ┌─────────┐                     ┌─────────┐
                   │ Ingest  │                     │  Load   │
                   └────┬────┘                     └────┬────┘
                        │ Project (consumed)             │ Project
                        ▼                               ▼
   ┌──────────┐    ┌──────────────────────────────────────────┐
   │ GUI/CLI  │◀──▶│                  Core                    │
   └──────────┘    └──────────────┬───────────────────┬───────┘
                                  ▼                   ▼
                             ┌─────────┐         ┌─────────┐
                             │  Save   │         │ Render  │◀── source video
                             └────┬────┘         └────┬────┘
                                  ▼                   ▼
                          .octoedit package     full-resolution clips + sidecars
```

### 1. `Core` — defines and manipulates the data
Pure value types + operations. Imports Foundation only: no I/O, no file format, no AVFoundation/Speech/Yams, no `Codable` to any on-disk format.
- Types: `Project`, `Word`, `Paragraph`, `Clip`, `Segment`, `Boundary`, `Cue`, `TimedWord`, `Envelope` (waveform buckets), `ProjectSettings`.
- Operations (all unit-tested): `makeClip(from: wordRange)`, `omit(wordRange, in: clip)`, `restore`, `moveBoundary(to: word)`, `setOffset`, `mergeParagraphs`, `setSpeaker`, `setName/Notes`, `resolve(Boundary) -> TimeInterval`, `segments(of: clip) -> [ClosedRange<TimeInterval>]`, `validate() -> [Issue]` (`clipsDoNotOverlap`, `omitsInsideClips`, every clip closed, …).
- Undo: `Project` is a value; the GUI keeps a snapshot stack.

### 2. `Ingest` — creates a project from media (used once per project)
`ingest(video: URL, zoom: URL?, options) async throws -> IngestResult { project: Project, envelope: Envelope }`, with a progress stream. Options: pads/crossfade defaults and an optional codec override. English and the first audio track only (no options). The result is a `consuming` value handed straight to `Save`; nothing else may hold it (see contract below). `Ingest/Waveform` is also callable on its own by the GUI to rebuild a missing `cache/waveform.bin` — the "used once" rule is about the `Project`, not the library.
Internal sub-targets, each a protocol with ≥1 implementation, each depending only on `Core`:
| Sub-target | Protocol → implementations | In → out |
|---|---|---|
| `Ingest/Transcribe` | `Transcriber` → `AppleSpeechTranscriber`; `WhisperKitTranscriber` if the spike demands | audio URL → `[TimedWord]`. Only code allowed to import `Speech`/WhisperKit |
| `Ingest/Waveform` | `EnvelopeAnalyzer` → `AVAssetReaderEnvelope` | audio URL → `Envelope` (also cached in the package for the GUI inspector) |
| `Ingest/SilenceRefine` | `SilenceSnapper` | `Envelope` + `[TimedWord]` → word edges moved to nearest energy trough |
| `Ingest/ZoomImport` | `CueSource` → `VTTCueParser` | `.vtt` text → `[Cue]` |
| `Ingest/Paragraphs` | builds `[Paragraph]` from cues+alignment, or from sentence/pause breaks when no VTT. Stage C: a voice change **always** starts a paragraph, with no smoothing of short turns | |
| `Ingest/Diarize` (Stage C) | `Diarizer` → `FluidAudioDiarizer` | audio URL → `[VoiceTurn {start, end, voice}]` + per-voice embedding. Only code allowed to import FluidAudio. Like Waveform, it is also callable on a loaded project (`octoedit speakers`) |
| `Ingest/SpeakerNames` (Stage C) | `SpeakerNamer` → `FoundationModelsSpeakerNamer`, `RosterOrderNamer` (fallback) | voice turns + text + roster → a name per voice. It uses textual cues (self-introductions, "Leena, do you want to start?", "what Kathy said") and picks only roster names. Voices it can't match become `Speaker N` |
| `Ingest/FaceTrack` (Stage C) | `FaceScanner` → `VisionFaceScanner` | video URL → `FaceTracks`: shots plus per-sample face boxes and mouth openness. Regenerable cache, `cache/faces.tsv`. Only code allowed to import Vision. Callable on a loaded project |
Depends on shared `Align`.

**As built**, the framework-bound pieces are top-level targets rather than Ingest sub-targets: `Transcribe` (SpeechAnalyzer; WhisperKit was never needed), `Waveform`, `Diarize` (FluidAudio) and `FaceTrack` (Vision: `VisionFaceScanner`, and `VisionStillScorer` for title-card stills). Their protocols (`Transcriber`, `EnvelopeAnalyzer`, `Diarizer`, `SpeakerNamer`, `FaceScanner`, `StillScorer`) live in Core, and `Ingest` itself is pure logic (`Ingest`, `SilenceRefiner`, `ZoomVTT`, `ZoomMerge`, `SpeakerID`, and Stage D's `ReplaceCheck` / `ReplaceExtend`) with the implementations injected by the CLI or app. Speaker namers (`CueSpeakerNamer`, `FoundationModelsSpeakerNamer`) are in the `Naming` target. Ingest also finds speakers and faces by default (Stage D); faces are scanned after Save, as a cache, so the Ingest → Save contract is unchanged.

Name sources, in priority order: hand edits (always win), then Zoom names when Zoom has more than one distinct name, then the speaker-name pass using the roster. Zoom names also join the roster. Zoom-only `>` paragraphs have no audio, so they keep Zoom's name.

### 3. `Load` — reopens a project from a package
`load(package: URL) throws -> LoadResult { project: Project, envelope: Envelope?, issues: [Issue] }` (issues carry line numbers and an error/warning level; errors make the project read-only for render). Parses `transcript.md` (markup grammar + Yams front matter + footnote notes), reads `words.tsv`, aligns text→words to attach timings, resolves markers to word anchors. No transcription, no Zoom, no network, no media. Depends on shared `Align` and `MarkupGrammar`.

*Why Load needs the aligner:* the markup has words + markers but no times; `words.tsv` has times but no markers. Untouched, they correspond 1:1; after any hand edit (deleted filler, `FY 27`→`FY27`, a typed word) they don't. Load diffs the two word sequences (same algorithm as Zoom↔words, far fewer mismatches): matched word → partner's time; substitution → span of the replaced partners; inserted word → no time (grey, not cuttable); deleted word → its time is unreferenced; a marker anchors to the nearest timed word on its side. This is the cost of keeping per-word ids/times out of the text file.

### 4. `Save` — writes a project to a package
`save(_ project: Project, envelope: Envelope?, to package: URL) throws`. Canonical markup writer (fixed-point guaranteed), `words.tsv` writer, copies the `.vtt` on first save, writes `cache/waveform.bin` when an envelope is supplied; owns the package directory layout (`transcript.md`, `words.tsv`, `*.vtt`, `cache/`, `exports/`, `.gitignore`) and source-path resolution. Depends on shared `MarkupGrammar`. Never imports `Load`.

### 5. `Render` — produces media from a project
| Sub-target | Responsibility |
|---|---|
| `Render/Compose` | `CompositionBuilder`: clip → `AVMutableComposition` + `AVMutableAudioMix` (pads, crossfades, frame snapping). Shared by GUI preview, `--preview`, and export so they can't diverge |
| `Render/Export` | `ClipExporter`: composition → HEVC/H.264 file via `AVAssetExportSession` (preset matching the source's dimensions, or 720p for preview); queue, progress, cancel. Sidecars: per clip `name.vtt` (captions for the kept words only, re-timed to clip start, speaker voice tags — for uploading with the video); per run `notes.md` in the export folder listing the exported clips (file, name, duration) with their notes in the footnote syntax |
| `Render/Thumbs` | As built, thumbnails are made by the app (`Thumbnails.swift`) with `AVAssetImageGenerator` and kept in memory, not in `cache/thumbs/` |
| Sidecars (Stage D) | Per clip folder `exports/C01-SLUG/`: `.vtt` captions, `.md` notes, `.timeline.json` (`Timeline`: segments, turns, words and the title card, on the file's own clock), `.still.jpg` (`StillImage`: the exact source frame, framed like the export, with the clip's auto levels), `.octoedit-stamp` (`ExportStamp`) |
| `ExportStamp` (Stage D) | A hash of everything that goes into a clip's files (cuts, words, speakers, name, notes, auto levels, crossfade, speaker fade, source video, framing, codec, the face tracks a 9:16 column follows, the post-export program). A clip whose stamp no longer matches is shown as out of date; resolution is left out, so 4K and 720p files sit side by side |
| `OldExports` (Stage D) | Finds export folders left behind by a rename or renumbering: a folder whose name is no clip's export name now and whose `.timeline.json` covers mostly the same stretch of the recording as a clip. Supercut folders are never matched |
| `PostExportRunner` (Stage D) | Runs `post-export:` on a staged export in `<clip>/.unbranded/`: directly (no shell), in the package folder, placeholders `{timeline}`, `{video}`, `{output}`, `{exports}` filled in and `OCTOEDIT_*` set. Exit 0 with `{output}` written → it becomes `<clip>/<base>.mp4` and the sidecars are copied beside it; anything else fails and nothing appears under the final name. Contract in `octoedit render --help` |
| Supercut | Joins clips already exported with the same options by passthrough (no re-encode), with chapters from the files' real lengths; renders from scratch only when the parts weren't exported in the same run |
| `AutoLevels` (Stage D) | See the technology table; applied in the same video composition as 9:16 framing |
| `Render/Compose` framing (Stage C) | When `framing` is 9:16, adds an `AVMutableVideoComposition` that crops each frame to the column from the shared `Framing` library. The output is the shot's full height by height × 9/16 wide, e.g. 1215×2160 from 4K. A source already 9:16 or narrower passes through uncropped |
Reads the source video directly; the Core never holds media.

### 6. `GUI` (Stage B) and `CLI` (Stage A) — the only mutators of the Core
- **CLI** `octoedit`: thin `swift-argument-parser` layer, no logic of its own; see command table below.
- **GUI** `OctoEdit`: document-based SwiftUI app, one window per project; see App section below. Both are composition roots: they pick implementations, call Ingest/Load/Save/Render, and apply results to the Core via Core operations.

### Shared libraries (below the six components)
| Library | Used by | Why shared |
|---|---|---|
| `Align` | Ingest (Zoom cues ↔ words), Load (transcript text ↔ `words.tsv`) | one `DiffAligner` (NW/Myers + piecewise offset fit) |
| `MarkupGrammar` | Load, Save | marker syntax constants and the canonical formats, so reader and writer can't disagree |
| `Framing` (Stage C; the target is named `SpeakerFraming`) | Render, GUI, CLI | Pure code, no frameworks. It takes a `Project` plus `FaceTracks` and produces face labels (`FaceLabels`), the 9:16 column position over a clip (`ColumnPath`) and, since Stage D, the title-card still (`StillPicker`).
- **Face labels.** Each face track is labelled with the paragraph speaker whose words it goes with, so correcting a header corrects the crop. As built (through 2026-11-17): within each shot, faces are linked into tracks; the first vote is **facing** — with two or more faces on screen and exactly one turned to the camera (|yaw| < 0.4) while the others turn to it, that face wins the frame; otherwise lip motion votes (mouth activity ≥ 0.025). Tracks under 1 s neither vote nor get a name. A track's own votes override seat matching across shots (a questioner framed like the speaker no longer takes the speaker's name). `faces.tsv` v1 (no yaw) still loads but gets no facing votes, so old projects need a rescan.
- **Column position.** The column is always full height and only moves sideways; it never zooms. Its centre is the horizontal centre of the face of the speaker of the word being spoken, clamped so the column stays inside the frame.
  - It moves to a new speaker when they hold the floor (from their first word until someone else's) for at least the hold time, so a quick "Yes." in a lightning round gets its shot but a word talked over someone else doesn't swing the picture. A clip opens on its first such speaker.
  - It sits at the speaker's face's usual place in the shot rather than following every head movement.
  - Every move is a cut, never a pan (the user's call, 2026-10-31): a quick dip through black (`speakerFade`) on a speaker change, a hard cut with the source's own cuts.
- **No face.** If the speaker's face isn't on screen (an audience mic, or an off-camera voice), the column holds its last position within the shot. If there is none, it centres on the frame. |
| `Naming` | Ingest's callers (GUI, CLI) | Speaker naming only (`CueSpeakerNamer`, `FoundationModelsSpeakerNamer`, `OnDeviceModel` availability; the only code allowed to import `FoundationModels`). The original `ClipNamer` / `FoundationModelsNamer` / `HeuristicNamer` were dropped with clip naming |

### Dependency rules (enforced by `Package.swift` target dependencies + the `ArchitectureTests` target, which scans each target's `import` lines)
```
Core          ← Foundation
Align, MarkupGrammar, Naming, SpeakerFraming ← Core
Ingest        ← Core, Align
Transcribe, Waveform, FaceTrack ← Core;  Diarize ← Core, FluidAudio
Load          ← Core, Align, MarkupGrammar, Yams
Save          ← Core, MarkupGrammar
Render        ← Core, SpeakerFraming
CLI, GUI      ← everything above
```
No component imports another component. Swapping the file format = new Load + Save; swapping STT or the namer = new implementation behind an existing protocol.

### Ingest → Save contract
`Ingest` produces a `Project` that goes **directly and only** to `Save`; no editing or rendering ever operates on ingest's in-memory result. All other operations start from `Load` on a package. This makes Load the single entry path into editing (exercised on every run) and keeps Ingest from drifting from the on-disk format. The GUI's *Import…* obeys the same rule: ingest → save → open the new package through the normal document-open path.

### CLI — `octoedit` (SwiftPM executable, Stage A)
Thin command layer (`swift-argument-parser`) over the same targets; contains no logic of its own. Scope rule: **the CLI does exactly what the GUI does, with a text editor standing in for the GUI.** Transcript annotation is done by editing `transcript.md`; the CLI covers only the GUI operations that aren't annotation.

| GUI operation | CLI command | Path | Mutates package |
|---|---|---|---|
| Import… (incl. transcription, speaker alignment, silence-refined word edges) | `init --video x.mp4 [--zoom x.vtt] [--pre 120ms --post 180ms --crossfade 20ms] [--codec hevc\|h264] out.octoedit` | ingest → save → exit | creates it; defaults land in front matter; codec default = same as input |
| Open / Save / Undo | (text editor) | — | — |
| Validation feedback | `render --check` | load → validate | no; line-numbered errors since the editor can't show them live |
| Preview a clip | `render --preview [--clip slug]` | load → compose → fast 720p export to `exports/preview/` | no |
| Export clips | `render [--clip slug] [--codec hevc\|h264] [--dest DIR]` | load → compose → full-resolution export | no (writes clip files + sidecars) |
| ~~✨ Suggest names / Apply~~ | ~~`name [--clip slug] [--apply [--all]]`~~ | — | Dropped with clip naming (see Context) |
| Import… with speakers and faces (Stage C; default since Stage D) | `init … [--speakers "Mia Minnes, Kathy, Ori, Leena, Steve Swanson" \| --no-speakers] [--no-faces]` | ingest → save → face scan → exit | Diarization runs by default and splits and names paragraphs; `--speakers` gives the roster to name voices from (else Zoom's names, then `Speaker N`). Faces are scanned into `cache/faces.tsv` unless `--no-faces`, which also writes `faces: off`. The Import window has the same checkboxes |
| Identify Speakers… (Stage C) | `speakers PKG [--speakers "…"] [--faces]` | load → Diarize + SpeakerNames → Core ops → save | Splits paragraphs at voice changes and resets every speaker name (hand fixes included; it says so first and lists what it changed). It never touches clip or omit markers, because they anchor to words. `--speakers` replaces the roster. Prints the short turns (under about 1 s) worth checking, with timestamps |
| Build face tracks (Stage C) | `faces PKG` | load → FaceTrack → cache | Writes only `cache/faces.tsv`. The GUI does this in the background when the cache is missing, as it does for the waveform |
| Framing setting (Stage C) | `render [--framing source\|9:16]` overrides `defaults.framing` for one run; the setting itself is hand-edited in front matter | load → compose → export | no |
| Split Clip at Caret (Stage D) | `split PKG --clip SLUG --before "phrase"` | load → Core split → save | The second clip starts at the phrase's first word; each part keeps its own omissions; the first keeps name and notes |
| Title card picker (Stage D) | `stills PKG [--clip SLUG] [--set SLUG=TIME\|N\|auto]… [--images DIR]` | load → StillPicker → (save) | Lists each clip's still; `--clip` lists candidates; `--set` chooses one (writes `still=`) or goes back to `auto` |
| File ▸ Replace Video… (Stage D) | `replace-video --video V PKG [--faces] [--json]` | load → transcribe V → ReplaceCheck → save | See Stage D. Rewrites `words.tsv` and `source:`; keeps text, clips, speakers, notes |
| Export hook (Stage D) | `post-export:` in front matter, hand-edited | — | The Export sheet's *Configure Export Hook…* writes the same key |
| (none: documentation) | `guide` | — | Prints the rules for marking clips (`docs/clip-annotation-for-ai.md`'s content), for people and AIs |

Annotation (clips, omits, offsets, names, notes, speakers, text fixes, clip order) is hand-editing `transcript.md`. GUI-only with no CLI form: playback/scrub, boundary loop, waveform view, interactive snap, thumbnails, search, mode switch. Every mutating command is load → operate → save; nothing from ingest is reused in memory.

### App — `OctoEdit` (SwiftUI, Stage B)
Document-based app (`DocumentGroup`): **one window = one `.octoedit` project**, each with its own model, undo stack, AVPlayers, selection, and file watcher. Per-document `DocumentController` is the composition root and the only place that calls Ingest/Load/Save/Render/Naming and applies results to the Core via Core operations. Nothing per-document is global, so the design supports many windows at once.

**Multi-document is on** (since Stage B5): several projects open at once, each window with its own model, players and playback settings (per-window since 1ddbd36). The app-wide `TranscriptionQueue` and `ExportQueue` are still pass-through implementations behind their protocols (one job at a time per caller, no cross-window scheduling); exports within a window run through a `SerialLane` so a clip's post-export program overlaps the next clip's encode. App-wide singletons: the two queues and the one Import window. Views: `VideoPane` (video, `ClipInfoPanel`, `TitleCardPane`), `TranscriptToolbar`, `TranscriptView` (TextKit 2), `ClipShelf`, `BoundaryInspector`, `ExportSheet`, `ImportWindow`, the Speakers panel, the Replace Video sheet and the clip comparison sheet. Views depend on `Core` + the app; never on the other components directly.

---

## Toolchain and project setup — everything from the shell, no Xcode GUI

Available on this machine: Swift 6.3.3 toolchain, Xcode 26.6 (SDKs + `xcodebuild`/`xcrun`), `xcodegen`, `brew`, `ffmpeg` (test fixtures only).

- **Repo layout**: one git repo; `Package.swift` at the root defines all library targets, the `octoedit` executable, and test targets. `App/` holds the GUI sources and `project.yml`. `.gitignore`: `.build/`, `*.xcodeproj`, `DerivedData/`, and inside any `.octoedit` package `cache/` and `exports/`.
- **Stage A = pure SwiftPM**: `swift build`, `swift test`, `swift run octoedit …`. No Xcode project exists yet. Dependencies (Yams, swift-argument-parser, later WhisperKit) are SwiftPM packages pinned in `Package.resolved`.
- **Stage B = XcodeGen + `xcodebuild`**: `App/project.yml` (~40 lines: app target, bundle id, `Info.plist` keys, entitlements, icon, dependency on the local package). `xcodegen generate` → `xcodebuild -scheme OctoEdit -configuration Debug build` → `open` the product. The `.xcodeproj` is generated and gitignored; Xcode is never opened.
- **Verification loop**: unit tests via `swift test` (and `xcodebuild test` for app-target tests); CLI end-to-end on real media; GUI driven via AppleScript/accessibility from here, screenshots for layout checks, Console logs for errors; anything that needs a human hand (drag feel) is a request to you.
- **Language modes**: Swift 6 mode for Core/Align/MarkupGrammar/Load/Save/Naming; Swift 5 mode (on the 6 toolchain) for Ingest/Render/GUI initially (see risk 11).
- **Signing**: unsigned Debug builds locally; Developer-ID release later via `xcodebuild -exportArchive` + `notarytool`, also scripted.
- **The app the user runs** (2026-11-23): `/Applications/OctoEdit.app` is a symlink to the Release build in `.build/xcode` (Debug is ~25× slower at face scanning and still picking); throwaway builds elsewhere must be unregistered from Launch Services. See `CLAUDE.md`.
- **Open toolchain question for A0**: whether `SpeechAnalyzer` on file input needs an `Info.plist` privacy string / TCC authorization. If it does, the CLI embeds a minimal plist via `-sectcreate __TEXT __info_plist` (`unsafeFlags`, local builds only) — settled on day one of the spike.

---

## Milestones — functionality first (Stage A, headless), GUI second (Stage B)

Stage A delivers a usable command-line tool: ingest → un-annotated `transcript.md` → hand-edit markers in any text editor → render full-resolution clips. Every Stage A step lives in Core/Ingest/Load/Save/Render; the GUI in Stage B only adds views and a controller on top of the same targets.

### Stage A — headless pipeline (`octoedit` CLI, a SwiftPM executable target over the same packages)

**A0 — De-risk spikes (throw-away code, 1–2 days)**
0. Repo + `Package.swift` skeleton with empty targets and one passing test, so `swift build`/`swift test` work from the start.
1. `SpeechAnalyzer` on a 5-min excerpt of a real source recording, **from a bare SwiftPM executable**: confirm it runs without an `Info.plist`/TCC prompt (else embed a plist), confirm per-word `audioTimeRange` granularity, measure timing error against the waveform. Decide Apple vs WhisperKit.
2. `AVMutableComposition` with 3 segments + audio crossfade → `AVAssetExportSession` HEVC 4K: confirm frame-accurate cuts, no clicks, speed on M1 Max.

**A1 — Core + Save + Load**: `Core` types and operations with tests; `MarkupGrammar`; `Save` (canonical markup, Yams front matter, footnote notes, `words.tsv`); `Align` (diff + piecewise offset); `Load`; fixed-point and hand-edit tests (parse errors carry line numbers).

**A2 — Ingest**: `octoedit init --video x.mp4 [--zoom x.vtt] [--pre/--post/--crossfade] [--codec hevc|h264] out.octoedit` → runs `Transcribe` (English, first audio track; progress on stderr); `Waveform` + `SilenceSnapper` refine every word's start/end to the nearest energy trough (so hand-marked cuts are clean with default pads); with `--zoom`, also `ZoomImport` + `Align` to get speakers and `>` Zoom-only paragraphs; without it, paragraphs break on sentence/pause boundaries and speakers are empty (add them by hand; no `--speaker` flag in v1). Writes the package with an **un-annotated** `transcript.md` + `words.tsv` (+ copied `.vtt` if given). The Zoom `.vtt` is read only here; the Zoom video is never an input. Ingest's result goes straight to Save and the command exits. (Later, non-core: `retranscribe` / `add-zoom`, which would re-align existing markers to new words via the same aligner.)

**Reload** of an existing project = parse `transcript.md` + read `words.tsv` + align text to words to attach timings. No transcription, no Zoom, no network; sub-second. The source video is opened only to play or render.

**A3 — Render + names**: `octoedit render out.octoedit [--check] [--preview] [--codec hevc|h264] [--clip slug] [--dest DIR]` → loads the package afresh, validates (line-numbered errors; `--check` stops here), `Compose` builds each clip's composition (crossfades, pads, frame snapping), `Export` writes `name.mp4` + `name.vtt` per clip and one `notes.md` into `out.octoedit/exports/` (or `--dest`); `--preview` uses a fast 720p preset into `exports/preview/`. `octoedit name out.octoedit [--clip slug] [--apply [--all]]` fills `suggestions:` via `FoundationModelsNamer` (on-device; `HeuristicNamer` if Apple Intelligence is unavailable); `--apply` names unnamed clips from the top suggestion. Validate against hand-marked clips from a real meeting; check cut points frame-by-frame in QuickTime. **Stage A is complete here.**

### Stage B — GUI (same packages, new `OctoEdit` app target)

**B0 — Spike** (done 2026-10-04): zero-tolerance `AVPlayer` seeks on the 13 GB 4K30 H.264 seminar source, with frames decoded: random jump p50 40 ms / max 75 ms, +1 frame 12 ms, −1 frame 40 ms, ±1 s scrub 34 ms. **No proxy** — the GUI plays the source directly.

**B1 — Document shell**: AppKit `NSDocument` app with SwiftUI views (not `DocumentGroup`: Load/Save need the package URL, which `FileDocument` never gets), one window per project (single-document guard on for v1), three-pane layout, open/create package via Load/Save, source video pane, transcript shown read-only with click-to-seek, reload on external edit, transcription/export queues as pass-through stubs behind their protocols.

**B2 — Clip editing**: Cut mode — selection → clip/omit/extend, markers rendered and draggable in TextKit 2 (fallback: keyboard/inspector-only movement), clip shelf with thumbnails, preview pane playing `Compose` output live, pane-correspondence rules, undo via model snapshots.

**B3 — Boundary inspector**: waveform view, nudge by ms/frame, snap modes, loop around cut, pad defaults.

**B4 — Text edit mode, names, notes, export sheet**: text corrections with re-alignment, speaker editing, AI name button (later dropped), notes field, export sheet with queue/progress/cancel.

**B5 — Polish**: search, Follow-playhead toggle, multi-window, speed badge, app icon (done by 2026-10-04). Deferred by the user: drag-reorder clips, hover-scrub thumbnails, a Settings window. Pending on the user: Developer-ID signing and notarization.

### Stage C — speakers and framing (added 2026-10-30)

**C0 — Spikes** (done 2026-10-30, scratchpad only, no OctoEdit code): FluidAudio diarization and Vision face tracks on the 2026-10-19 intern panel. Results are in the technology table. Known weak spots:
- one- or two-word turns, since diarization's minimum segment is about 1 s
- a short question merged into a panelist's voice
- audience-mic shots: a bearded questioner's lips can't be read and bystanders get misnamed. This is accepted as low priority.

**C1 — Format and Core.** (done 2026-10-31, e4f135c..13044fd)
- `speakers:` roster and `defaults.framing` in MarkupGrammar, Load and Save, with round-trip tests.
- Core operations: `assignSpeaker(words, name)`, which splits paragraphs at the range edges; `renameSpeaker` everywhere (the roster and headers); `addSpeaker`, `removeSpeaker` (only when unused) and `mergeSpeaker`; and a first-appearance ordering of the speakers.
- `mergeParagraphs` now refuses when the speakers differ.

**C2 — Voices.** (done 2026-10-31, 87d2fa1: 95% word agreement on the intern panel, all five names right; names from textual cues plus an on-device-model pass)
- `Ingest/Diarize` (FluidAudio) and `Ingest/SpeakerNames`.
- The Paragraphs rule: always split at a voice change, with no smoothing.
- `init --speakers` and `octoedit speakers`, including the short-turn report.
- Validate on the intern panel against the spike's hand labels, aiming for at least 94% word agreement and correct names for the five main speakers.

**C3 — GUI speakers.** (done 2026-10-31, 981e22b; not yet clicked through by hand) Header menu, Assign selection (right-click ▸ Speaker; ⌥1–9 dropped), Speakers panel (minus face thumbnails), colours and gutter stripe, the merge-refusal message, and *Identify Speakers…* mirroring the CLI.

**C4 — Faces.** (done 2026-10-31; the shared library is the `SpeakerFraming` target, since Core already has a `Framing` type. The app builds faces in the background only when the project has speakers)
- `Ingest/FaceTrack` → `cache/faces.tsv`, plus `octoedit faces` and the GUI background build.
- Face labels in `Framing`, computed from the transcript's paragraphs rather than from diarization output.
- Face thumbnails in the Speakers panel.

**C5 — Framing render.** (done 2026-10-31; output 1216×2160 from 4K, since encoders need even sizes; 720×1280 at 720p; files named `-9x16`; the setting is in the export sheet and the Speaker menu, as there is no Settings window)
- The `Framing` column path: full height, centred on the speaker's face, smoothing, hold, shot boundaries, the no-face fallback.
- The `Render/Compose` video composition and `defaults.framing` (source or 9:16).
- *Framing: Source / 9:16* in the export sheet and Speaker menu; the *9:16 preview* checkbox shows the crop.
- `render --framing`.
- Check by eye on the intern panel: the column follows speakers without jitter, and an interjection doesn't swing it.

Follow-ups (2026-11-01..02): the dip through black at speaker changes and its *Speaker fade* slider; faces matched to speakers by seat across shots; *Show faces* circles in the speaker's colour; quick answers get their shot; per-clip auto levels.

### Stage D — exports for other tools, video replacement, title cards (2026-11-10..23)

Not a planned stage: these came from running the seminar series through OctoEdit. All are on `main`; the commits are listed so the reasoning can be found.

**D1 — Export layout and sidecars** (22fa7eb, b6f50b6). One folder per clip, numbered by place in the video (`C01-SLUG/`, zero-padded to the clip count, so folders list in video order), holding the video, captions, notes and `.timeline.json`. The timeline gives other tools who speaks when and where the cuts are without parsing `transcript.md`; all times are on the exported file's clock, from the frame-snapped ranges the encoder used. Format in `README.md` and `octoedit render --help`.

**D2 — Replace Video** (6f873fb; the longer-video extension is in the working tree). Point a project at another copy of the same recording (edit on a small copy, export from the 4K original).
- **Finding that shaped it:** re-transcribing the same audio, merely re-encoded, moved 40 of 109 word times by more than 0.1 s (up to 1.5 s). So copying `transcript.md` onto a fresh import degrades every cut.
- Instead the new video is transcribed only to measure the clock offset: words are matched between the two transcriptions, the median difference is taken, then pinned to 5 ms with the two waveforms. If the offset is steady, the **old** word times are kept and shifted; only when the clocks drift are the new times used, with clips whose length changed listed to check.
- If the new video is longer (the project began on an excerpt), the extra speech is added, diarized and named as the project names its speakers, replacing the Zoom-only paragraphs at that end.
- `cache/faces.tsv` is removed and rescanned (unless `faces: off`), and the change in which speakers have a face is reported. The old `words.tsv` is kept as `cache/words.before-replace.tsv`.
- App: File ▸ Replace Video… with a before/after clip table, orange marks in the shelf and a banner.

**D3 — Keeping exports current** (c3940f6, 6709d96, 8085eb7; 734e2ce). Each clip export writes an `ExportStamp`; the shelf marks clips whose stamp no longer matches, with *Re-export* per clip and *Re-export Changed* for all. `OldExports` finds folders left by renames and renumbering so they can be removed.

**D4 — Per-clip flags** (85ccb9a, 21a3a6d, f96e6c8). Auto levels is on by default, including for existing clips (`{clip}` means on, `nolevels` off). The shelf's *Export* checkbox is `noexport`.

**D5 — Post-export hook** (734e2ce). Front matter `post-export: { run, args }` runs an outside program once per exported clip (the seminar's `brand-clip`). OctoEdit renders into `<clip>/.unbranded/`; the program writes `{output}`, which becomes the export. Branding of one clip overlaps the encode of the next (`SerialLane`, one at a time); the stamp covers the program, so changing it marks clips out of date.

**D6 — Speakers and faces at import** (734e2ce). `init` diarizes and scans faces by default (`--no-speakers`, `--no-faces`); `defaults.faces: off` stops the app's automatic scan. The app scans whenever `faces.tsv` is missing, not only when there are speakers, since stills need faces too.

**D7 — Title-card stills** (734e2ce, a601650, c30fc3c, 818d7a1, eccd6de, 0653a79). Every clip gets one frame of its **main speaker** (the first to speak in it) for the branding tool to draw the title card on.
- **Two passes**, so a whole talk is never decoded again. Coarse, from `faces.tsv` alone: frames where the main speaker's face is on screen, the mouth closed, head and camera still, no cut near; the best few, spread out, are candidates. Fine, on just those exact frames: Vision rates face capture quality, eye openness and the lip gap. Scores are cached in `cache/stills.tsv`, keyed by time.
- **Automatic pick:** the best candidate in the clip's first 10 s of kept video if it is good enough; else the best in the rest of the clip; else, of the talk's best frames of that speaker (best in each twelfth of the talk), the one nearest the clip, so clips without a good frame don't all get the same picture.
- **Calibration (818d7a1), from real frames, not guesses:** closed lips measure up to about 0.025 of the face box and open lips from about 0.04 (Taitano, Pugh, Guo talks); the first rule had assumed 0.006. `stills.tsv` v2 stores the raw gap, so re-tuning doesn't need the video decoded again.
- **Wrong-face fixes:** a questioner framed like the speaker no longer inherits the speaker's seat (eccd6de's facing vote and 818d7a1's track votes; see Face labels).
- **Choosing by hand:** `still=` on the marker (a source time to the millisecond, so it names one frame, anywhere in the talk), `octoedit stills`, and the app's picker. A file with any `still=` is written as `octoedit: 2`.
- **Export:** `<base>.still.jpg`, the exact frame framed like the export (a full-height 9:16 column on the speaker's face) with the clip's auto levels, at source resolution; listed as `titlecard` in the timeline.
- **App:** the title card started inside the clip panel; since 0653a79 it is its own pane, and both side panes can be hidden.

**D8 — Editing conveniences** (1575e4b, 0b0a958, 5fd8fb7, d66c090, 1ddbd36). ⌥⌫ deletes words in Cut mode; shelf clicks start the preview at the clip's top; emptying a paragraph deletes it; Delete Clips for a multi-clip selection; the frame readout with arrow-key stepping; per-window playback settings (and the hidden source player no longer steals focus, which had flipped 9:16 previews back to 16:9).

**In the working tree, not yet committed (2026-12-02):** clip naming removed (`ClipNamer`, `octoedit name`, the ✨ button and menu items); *Previous* / *Next* in the clip panel; the resizable clip shelf; Replace Video's longer-video extension; the clip-time readout.

---

## Things that will be hard or need a lot of iteration (be warned)

1. **Word-timing precision from ASR.** Every recognizer's word boundaries are fuzzy (±30–100 ms; word *ends* are worse than starts, and trailing consonants/breaths get absorbed). Apple's `SpeechAnalyzer` time ranges may also come per *run* rather than strictly per word in some cases. Mitigation: energy-based snapping of boundaries to the nearest silence, default pre/post pads, and the manual inspector — but expect the A0 spike to drive a real decision, and possibly a WhisperKit swap.

2. **The transcript editor is the bulk of the UI work.** A TextKit 2 view with per-word hit testing, inline boundary glyphs that are draggable, strike-through omitted ranges, per-clip color bands, speaker gutter, two modes (cut vs text edit), and 10k+ words without stutter. Getting selection, drag, and marker rendering to feel right is iterative — budget the most time here.

3. **Boundary fine-tune UX.** Waveform at two zoom levels, loop playback around a cut, nudge by ms *and* by frame, snapping — each is simple, but making it feel precise (and keeping AVPlayer seeks responsive enough for ±1-frame stepping) takes tuning. 4K long-GOP HEVC seeking with zero tolerance can take 100–300 ms per seek; if B0 confirms that, we add a background 1080p proxy for the UI (one-time ~realtime transcode per project).

4. **Zoom VTT ↔ ASR alignment when the texts disagree.** Two different recognizers produce different words (names, numbers, filler, crosstalk, `[inaudible]`). Alignment must tolerate long mismatched runs, Zoom recording pauses (non-constant offset), and overlapping speakers. Plan for an explicit “unaligned” state and a manual “assign speaker to paragraph” fallback rather than trying to get it perfect automatically.

5. **Jump cuts look like jump cuts.** Omitting mid-sentence regions in a talking-head source video produces a visible head-position jump even when the audio is seamless. Hard cut was chosen deliberately; smoothing options (alternating slight punch-in, dissolve via custom `AVVideoComposition`) are real work and out of scope for v1 — flagging so expectations are set.

6. **Audio crossfade in `AVMutableAudioMix`** is straightforward in principle, but reliable click-free joins require the two segments to live on alternating audio tracks with a true overlap (so segment B must start `crossfade` seconds *earlier* than the resolved boundary). Easy to get subtly wrong; covered by the A0 spike and an export unit test.

7. **Long-file transcription.** Hour-plus recordings: `SpeechAnalyzer` needs model assets downloaded on first use (`AssetInventory`, needs network once), must be fed via `AVAssetReader` in chunks, and results stream in — show progress and write the result once to `words.tsv`. Inputs with several audio tracks (OBS, multi-mic) use the first track; English only.

8. **Markup load-time re-alignment edge cases.** Repeated words (`the the`), hand-typed words never spoken (no timing — greyed, ignored for cutting), a marker whose neighbour word has no timing (fall back to nearest timed word and flag), and canonical-serialization drift (wrapping, timestamp/offset formats) that would make git diffs noisy. All testable in `Load`/`Save`, but expect a handful of rounds on real files.

9. **On-device naming quality and availability.** *Outcome:* clip naming was dropped (2026-11); titles now come from the `clip-titles` skill or by hand. The model is still used for speaker names, where it only has to pick from a roster.

10. **Export presets don't cover every source.** `AVAssetExportSession` has fixed-size presets (540p/720p/1080p/2160p); a 1440p, portrait, or 10-bit/HDR source falls back to `HighestQuality`, which keeps dimensions but gives us no bitrate control and may alter color handling. If the A0 spike or real sources show quality loss, `Render/Export` switches to `AVAssetWriter` + VideoToolbox settings — more code, same interface.

11. **Swift 6 strict concurrency vs. AppKit/AVFoundation.** Swift 6 language mode checks data-race safety at compile time; `NSTextView`, `AVPlayer` observers, `AVAssetExportSession` callbacks and `SpeechAnalyzer` streams predate it (non-`Sendable` objects, callbacks on unspecified queues), so a naive port yields many compile errors. **Mitigation:** Core, Align, MarkupGrammar, Load, Save, Naming build in Swift 6 language mode (pure code, full benefit); Ingest, Render and the GUI start in **Swift 5 language mode on the Swift 6 toolchain** (violations are warnings) and migrate target-by-target once stable.

12. **Two undo systems in the editor.** `NSTextView` has native keystroke-level undo; the app uses model snapshots. **Decision:** Text-edit mode is a *session* — entering takes one snapshot, inside it `NSTextView` undo works normally, leaving commits the session as one model change; ⌘Z afterwards reverts the whole session. Loses keystroke-level undo after exit, which is acceptable.

13. **Real test material.** Alignment, speaker labelling and silence refinement can't be validated on synthetic fixtures. A2/A3 need at least one real Zoom `.vtt` + matching recording pair (ideally two: one solo, one multi-speaker with crosstalk) — to be supplied before A2 starts. *Outcome:* the seminar series (Taitano, Pugh, Guo, Allen, the intern panel, the Faculty and Alumni panel, the Porter lecture) has been the test bed since Stage B.

14. **Short turns** (Stage C). Diarization is unreliable under about 1 s, exactly where "every voice change is a paragraph" bites hardest. Mitigations:
    - no smoothing, so nothing is hidden
    - `octoedit speakers` lists short turns to check
    - the GUI's assign-selection is a one-gesture fix
    - framing's minimum hold keeps a wrong short label from affecting the picture much

15. **Naming voices from text** (Stage C). The spike's names came from careful hand reading. Whether the on-device model can map clusters to roster names reliably is untested; validate in C2. The fallback is roster order plus `Speaker N`, named by hand in the Speakers panel with face thumbnails.

16. **9:16 composition** (Stage C).
    - **Resolution:** not a risk. The column keeps full shot height and is never zoomed, so 4K gives 1215×2160.
    - **Two people in frame:** in the wide panel shot, a column about a third of the frame wide centred on one panelist usually cuts a neighbour in half, which may look awkward.
    - **Pan motion:** dropped — speaker changes cut instantly.
    - Tighter crops are deliberately out of scope for now.

17. **Biometric data** (Stage C). Voice embeddings and face tracks of students end up in packages on a shared Drive. Embeddings are needed only while naming, so they are not saved. `cache/faces.tsv` holds boxes and mouth measurements only, no face fingerprints. Since Stage D, `faces.tsv` also stores head yaw and `stills.tsv` stores frame scores (face quality, eye openness, lip gap): still measurements, not fingerprints.

18. **Re-transcription moves word times** (Stage D). Re-encoding the same audio and transcribing again moved 40 of 109 word times by over 0.1 s. Anything that re-transcribes (Replace Video, a future `retranscribe`) must carry old times across by measured offset, not take the new ones.

19. **Face labels in hard shots** (Stage D). Mics held over mouths defeat lip voting; the facing vote fixed the Faculty and Alumni panel (Arun found 100% of the time he speaks, Daniel 94%). Remaining mislabels follow wrong paragraph headers or are audience shots. A project that was never diarized (Pugh: every paragraph is the lecturer) puts the lecturer's name on students' faces.

20. **Still thresholds are empirical.** The lip-gap and "good enough" thresholds were set on three speakers' frames; new speakers or cameras may need re-tuning from `stills.tsv`.

---

## Verification

- `Core`/`Align`/`Load`/`Save` unit tests: Core operations (clip/omit/move/merge, validation); markup parse → serialize fixed point on canonical files; parse of hand-edited variants (deleted word, inserted word, moved marker, unclosed clip → error with line number); `words.tsv` round-trip; VTT parse/write round-trip; alignment on synthetic pairs (insertions, deletions, substituted names, a 7 s offset, a Zoom pause mid-file); boundary resolution incl. negative offsets and clamping.
- `Render` tests on a generated 4K fixture (`ffmpeg -f lavfi testsrc2 + sine`, with a 1 kHz tone burst every second): export 3-segment clip → assert duration, frame count, and that audio at each join has no sample discontinuity > threshold.
- Stage A end-to-end (CLI): `octoedit init` on a real Zoom VTT + source recording → hand-add 3 clips with omits and offsets in a text editor → `octoedit render --check` → `octoedit render` → open results in QuickTime, check sync and cut points frame-by-frame.
- Stage B manual: same project opened in the GUI; make the same edits via the editor and inspector; confirm the saved `transcript.md` is byte-identical to the hand-edited one where the edits coincide.
- Stage C tests:
  - Roster and `framing` round-trip.
  - `assignSpeaker` split cases: mid-paragraph, across two paragraphs, a whole paragraph.
  - Merge refusal.
  - `speakers` rerun keeps every clip and omit marker on the same words.
  - Framing column on synthetic face tracks: full height, centring and clamping at frame edges, hold time, shot boundaries, the no-face fallback.
  - Real check: the intern panel against the spike's labels and contact sheet.
- ~~AI naming~~ (dropped). Speaker naming: `CueSpeakerNamer` unit-tested; the on-device namer checked on the intern panel (C2).
- Stage D: `ReplaceCheck` cases in `IngestTests` (steady offset keeps old times, waveforms pin the offset, drifting clocks take new times; the longer-video cases are in the uncommitted working tree); export stamp and timeline in `RenderTests` (`OldExports` has no unit test yet); face labels (facing vote, short tracks, seat override) and still picking in `FramingTests`; `still=` / `nolevels` / `noexport` round-trips and the `octoedit: 2` rule in `FormatTests`. Real checks: still choices compared by eye on the Taitano, Pugh and Guo talks; face labels on the Faculty and Alumni panel (384 of 401 frames agreeing with the transcript over 300 s).
