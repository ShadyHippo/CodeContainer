---
name: organize-rips
description: Turn raw disc rips (DVD, Blu-ray, 4K UHD) into AV1 Jellyfin entries — diagnose the source, fix cadence/geometry/banding, encode, verify against the source, name and place. Use for "organize rips", "process these discs", "encode my library", "sort this series", "make these smaller".
---

# Organize rips

Raw rips → finished library entries. Working out what was done to a recording is
the job; the user should not have to explain their own discs. Every title —
feature or extra — gets the same standard, though the class ladder still differs.

## Contract

- **AV1 only**, except a recorded remux of an already-efficient source (a
  remux keeps the source codec; say so).
- **Smaller than the source** is the target, but quality outranks it: if no
  transparent encode beats the source, remux; if transparency or motion
  requires a larger AV1, take it and say why. Never ship a worse file to win
  bytes.
- **Visibly lossless or better.** No banding, blocking, ringing, smeared grain.
- **No interlace artifacts.** Combing, residual fields and wrong cadence fail.
  Visible half-rate motion fails; invisible motion loss on static content does
  not.
- **Clean analogue noise/static; keep film grain.**
- **Spend the time.** There is no deadline and no budget worth protecting.
- **Keep every audio and subtitle track.** Never prune languages, commentary,
  bitmap subs.
- When rules conflict: quality, then scope, then size.

## Invariants

- Input is read-only while working. **Never delete sources on your own
  initiative.** Deletion only on an explicit instruction in that batch, after
  verifying every destination (codec, resolution, duration, stream counts, not
  truncated), with a manifest of paths and sizes, deleting only the named tree.
- Encode in `$DISCFORGE_WORK`; only audited files reach `$LIB_TV`/`$LIB_MOVIES`.
- Stage as `.<name>.tmp.mkv` in the destination dir, then `mv`. That temp file is
  the only intermediate allowed on the array.
- One `.job.json` sidecar per output; skip only on a passing audit.
- One gate, one runner. State before side effect; reconcile on start. Park
  superseded attempts, never delete them; bounded attempts per rung/step.
- **DONE = verified on disk and accounted for.** `placed + quarantined +
  deliberately-not-placed (duplicates, menu loops) = planned`. A rejected title
  goes to `adjudication` and stays owned until a verdict is written; a runner
  that exits with rejects on the floor is stopped, not finished.
- Disk is a gate; scratch only under the work dir; reap orphans; delete build
  copies when placed. Before a job, verify mounts and that `$DISCFORGE_WORK`
  holds two copies of the biggest title (worst-case bracket + references) and
  the destination filesystem holds the staged `.<name>.tmp.mkv`; refuse to
  start below that reserve.
- Long jobs: detached with `setsid nohup`, `nice -n 10 ionice -c3`, unbuffered,
  kill by PID, a thread update every 20 min. **The monitor is read-only** — it
  never encodes, accepts, places, deletes or edits state.
- Handoff: `chown -R 99:100 <dir>`; set modes explicitly (`find <dir> -type d -exec chmod 777 {} +`, `find <dir> -type f -exec chmod 666 {} +`). Do not rely on `chmod -R a+rwX` — on the handoff `shfs` mount it left media files 777 (executable).

## Find and identify

```bash
find "$RIPS_IN" -iname '*.mkv' -printf '%s\t%p\n' | sort -k2
discforge probe FILE --json
discforge classify FILE
```

Duration is the strongest signal: ~22/45 min episode, 80–150 min film, <5 min
extra, ~2 h with chapters = play-all. `extras/` can hold the real episodes.

- **Disc title order is not episode order.** Assign by runtime and content, never
  by position; when two assignments are plausible, sample a mid-title frame.
- **Duplicate track sets:** keep the version with the fuller set, record the
  duplicate; verify by duration, not filename.
- **Byte-identical content across discs** is one extra placed once at series
  level. Short parts whose durations sum to a longer title are that title split
  into chapters. When staging raw rips with `dedup-prep-rips`, that skill
  overrides this: parts are the deliverable and a play-all is deleted only after
  frame-hash proof. Otherwise place the play-all and record the parts.
- **A film-named file may be a featurette, and a film folder may hold extras
  only.** Confirm the class by runtime and content before naming or placing.
- **Naming extras:** sample 9 frames — 2/5/8/12/18 s and 25/50/75/93 % — to
  catch the title card (first ~20 s) and the closing copyright slate. If no
  card, slate or other readable text names it, use a truthful generic name
  (`Bonus Feature N`, `Film Excerpts`); never invent one.
- Match by runtime, chapters, frame count, stream inventory. Names, folder names
  and title numbers are hints, corroborated last.

## Diagnose

| symptom | check | meaning |
|---|---|---|
| declared fps ≠ frames/seconds | decode a sample | soft telecine, VFR, or a lying header |
| ~24 frames/s in a 29.97 header, flat PTS | decoded count and PTS deltas | the header lies, not telecine; normalise to the measured cadence |
| combing or film-rate content in a 29.97 source | 5-frame trough test (note below) | two of five positions low ⇒ hard pulldown; flat across positions ⇒ true interlaced |
| 25p/25i | frame count | PAL, often 4% fast; never IVTC |
| odd dimensions/SAR | `probe` | keep pixels and SAR; never upscale |
| HDR/DV | `probe` | keep, or tone-map and say so |
| noise vs grain | frames at 1:1 | decides denoise |
| already efficient | remux vs encode | remux may win |

**Pulldown vs interlaced.** Exact duplicate-frame hashing and `idet`'s
repeated-field ratio both mislead: grain leaves no exact duplicates to count,
and a still shot (an interview) inflates the repeated-field ratio. Use the
5-frame trough test on per-frame motion over moving windows only: in each
5-frame block take the smallest frame-to-frame difference and which of the five
positions it lands on. Pulldown puts that minimum on the same two of the five
positions in ≥0.75 of blocks, with mean (block minimum ÷ block mean) ≤ 0.75;
flat across positions ⇒ true interlaced. Confirm borderline readings at 1:1 on
the busiest motion frames.

## Treat

| diagnosis | treatment |
|---|---|
| progressive, clean | none |
| soft telecine | 23.976 CFR |
| hard telecine | `fieldmatch` + `decimate` |
| true interlaced video | bracket frame rate vs field rate (below) |
| hybrid | `fieldmatch`, `yadif=interlaced`, `decimate`, then the gated tail deinterlace (below) |
| PAL 25i film | weave/frame rate; 25p in 50i clothes, not field rate |
| VFR | dominant rate via the `fps` filter; no dominant rate ⇒ timestamp passthrough (below) |
| anamorphic | keep pixels + SAR |
| noisy analogue | light denoise, then deband |
| banding-prone | 10-bit + deband |
| efficient source | remux if no encode wins |

**Hybrid film + video tail.** `yadif=deint=interlaced` acts only on frames
flagged interlaced, so an unflagged credit roll passes `fieldmatch` and
`decimate` still combed. After `decimate`, append
`yadif=mode=send_frame:parity=auto:deint=all:enable='gte(t,T)'` with T at the
measured start of the interlaced tail (first combed frame or first failing
audit tile), and audit the whole file including the tail tiles.

**Cadence normalisation.** Change rate with an explicit fps filter
(`--vf fps=24000/1001`), never an output-rate/CFR option (`-r … -fps_mode cfr`):
on 23.976 content in 3:2-stamped 29.97 timestamps the output-rate path drops or
repeats frames and slips 1–2 frames by mid-film while VMAF still reads high.
Read the dry-run chain for an output `-r` and replace it with the fps filter. If
no rate dominates (a VFR trailer or compilation), forcing `fps` drops frames and
fails the frame-count gate: pass timestamps through and keep every source frame.

**Interlaced bracket.** Encode both `bwdif=mode=send_frame` (29.97/25) and
`bwdif=mode=send_field` (59.94/50) at matched quality. Take the smaller only if
the motion loss is invisible on the worst motion frames; otherwise take field
rate. Same rule for features and extras: content decides, not the label. This
is two full encodes plus two references: model the scratch before starting; if
the reserve cannot hold it, bracket a representative 2–4 min sample and record
that the full title was not bracketed.

**Retiming is whole-file.** If video timing changes (PAL slow-down/pitch, VFR →
CFR, a cadence fix that changes duration), audio must be tempo-shifted
(`atempo`, pitch-preserved) and subtitle timestamps scaled by the same ratio; a
stream copy cannot do either. Verify video, audio and subtitle timestamps scaled
by one factor and container durations agreeing.

Never IVTC 25 fps, deinterlace telecine, trust field flags, or upscale. Denoise
noise, not grain. Denoise before deband. No sharpening by default. Simplest chain
that fixes the diagnosis.

## Procedure, per title

1. Classify: DVD/BD/UHD, film/video, clean/noisy, animation/live, SDR/HDR.
2. Sample 2–4 min from the middle plus the worst 20 s (darkest, grainiest, most
   motion).
3. Bracket the class ladder: hardware **and** SVT-AV1 at matched quality.
   Interlaced titles also bracket frame rate vs field rate. Extend down until
   one passes with margin or size stops falling.
4. **Validate the measurement before judging.** Run `discforge validate SRC`
   (or the equivalent: a lossless control scored against the source, and the
   source against itself). It forces PTS = frame index, so frame N is compared
   with frame N. If control and self differ by more than 0.1 mean or 0.5 p1,
   the pipeline is broken — fix it before accepting or rejecting anything.
   Report the content's ceiling next to every score.
5. Score: structure, VMAF, worst frames by eye at 1:1, butteraugli last.
6. If a sub-score fails, push quality and re-measure. No response = measurement
   artefact, not bitrate — record the exception, never inflate the file.
7. Compare at equal bitrate; pick the smallest candidate that is transparent on
   the worst frames and does not visibly lose motion.
8. Reuse a setting only on evidence of the same master: runtime, chapters, a
   passing sample.

## Acceptance

- **VMAF mean ≥96** against a validated pipeline. **p1 is a tripwire, not a pass
  line:** 85–92 is a recorded `p1-exception` only with mean ≥96, clean
  structure, clean worst frames at 1:1, *and* measured non-responsiveness to a
  quality step. Analogue-grain DVD may accept p1 ≥89 under the same evidence.
  Below 85, inspect before deciding. No exception without both the frames and
  the responsiveness evidence. When the title's near-lossless control itself
  scores below 96 mean on a validated pipeline, the floor is above the content's
  ceiling: accept at the control's ceiling and record a `ceiling-exception`
  naming the control's score; never inflate the encode to chase 96.
- **DVD:** no banding on a zoomed gradient; no new blocking/ringing; interlace
  resolved. butteraugli 1.7–2.0 is normal — it penalises removing the source's
  noise.
- **Blu-ray:** grain preserved, no new artifacts. Aim butteraugli ≤1.5, but
  1.7–2.1 is normal on grainy catalogue discs; the discriminator is grain kept
  vs smeared, not the number. Remux if no encode wins.
- **UHD:** VMAF ≥96 in the native pipeline, HDR intact, no crushed highlights.
- **Always:** frame count per treatment (0.8× for 29.97→23.976 IVTC, 1× for
  frame-rate deinterlace and 25i, 2× for field rate); duration within one output
  frame unless a subtitle/audio tail explains it, then accept on identical frame
  and packet counts; no track loss; no residual interlace; no *new* freezes.
- **Interlaced:** motion checked at 1:1 on the worst motion frames, not just a
  still.
- **Motion:** no collapse of the busiest quartile against the stillest.
- **Flicker:** p99 ≤ 1 luma level; isolated frames are a recorded note,
  sustained shimmer or crawling bands fail.

## Encoders

- **VAAPI AV1:** ICQ + `--blbrc` + `--10bit`; no preset. Needs the `xe` driver
  and Resizable BAR. One hardware encode at a time.
- **QSV is dead here.** Do not rebuild it.
- **SVT-AV1:** preset 4–6. Content prior at 480p: flat cel animation → SVT
  preset 6 (usually smaller and cleaner in dark flats); photographic grain →
  hardware (SVT smooths grain while VMAF still reads high). Compare at equal
  size and inspect a dark flat area at 3× before choosing.
- **Anchor the ladder:** DVD hardware ICQ 22 → 20, software CRF 20 → 18;
  Blu-ray 22 → 20; UHD 24 → 22. Bracket around the anchor; it is a prior, not a
  verdict.
- Fallback: hardware → hardware one step higher → software at matched quality →
  remux. Record the rung and why.
- True 50/60i needs field-rate output; `send_frame` halves motion. Use
  `--action deinterlace --deint field` (2× frames, 50/59.94p) and audit with the
  same `--deint` (or let the sidecar record it). `--deint field` on any other
  action is an error.

## Run

Dry-run first and read the filter chain. Pass the action explicitly once
diagnosed. Watch the first title end to end, and again after any patch to the
runner or gate.

- **Pipeline the lanes:** audit title N while encoding N+1. Hardware encode and
  audit are separate resources; software encodes compete for the same cores.
  Each supervision tick, use an idle resource or log why not.
- **Watchdog every encode:** no output growth (or ≤1 MiB total) for 5 minutes →
  kill by PID, mark a tooling failure, continue the batch.
- **Never edit a running script or its state.** Stop by PID, edit, relaunch;
  resume state makes that cheap. One writer: a live runner holds state in memory
  and overwrites edits to `state.json`.
- **Requeues go to the front.** A second-rung encode or a re-audit runs ahead of
  queued features, never appended behind hour-long encodes.
- **Detach encodes.** Launch under `setsid nohup … &` and confirm it is alive
  past start; a tmux-wrapped encode can be reaped.
- **Audit caches bind to the artefact:** an audit is valid only when it is
  newer than the job sidecar and the placed file's size matches the audit's
  `size_out`. A retry re-encodes and must re-audit.
- Fix permissions before handoff.

## Verify

Report three tiers separately: **measured** (method and control named),
**inspected** (frames at 1:1), **not verifiable here**. "Verified" means the
first two. A metric that is absent or crashed is a tooling failure; one that is
inapplicable by design is not. A null `vmaf` that falls back to XPSNR is a
tooling failure, not a pass — XPSNR does not substitute for the VMAF gate;
re-audit until a VMAF number is recorded against the placed file (same sidecar
and `size_out`). Frame-paired metrics must normalise both sides to
the same CFR and force PTS = frame index; score a field-rate encode against a
field-rate reference, never across modes.

`discforge audit` asserts frame count for the treatment, measured cadence,
resolution/SAR, audio and subtitle counts, duration, residual interlace and new
freezes. The gate's configuration is part of the record: freeze 2.0 s, 15 s
interlace tiles at 0.95 combed / 0.15 repeated fields, VMAF subsample 4.

Motion and flicker are measured, not assumed. Beside the VMAF pair, record per
title:

- **Motion-binned VMAF:** per-frame VMAF in quartile bins by `integer_motion2`,
  taken from the same log; per bin the mean, p1 and correlation. Never gate on
  an absolute bin value; escalate only when the busiest bin's *mean* falls below
  the stillest's, or the correlation is clearly negative — busy scenes have a
  wider spread, so a p1 comparison alone false-fires on grain.
- **Flat-area flicker:** the encode's frame-to-frame change minus the
  reference's, flat regions only (local variance < 4), paired by frame index
  like every other metric (same CFR, PTS = frame index; field-rate encode
  against field-rate reference). Report p99, the count of frames above one luma
  level, and the flat-area coverage — a low coverage makes the p99 vacuous.
  Needs its own full-rate decode. A p99 far above 1, with a large share of
  frames over the level while VMAF reads fine, is frame slip, not shimmer:
  compare out(t) with src(t±k/fps), fix the cadence normalisation (see Treat),
  re-encode.

Both are recorded, not gated, except as stated in Acceptance.

`discforge` pairs VMAF/XPSNR by frame index and implements the p1 tripwire:
`status=p1_exception` is a numeric pass that still requires worst frames and
non-responsiveness evidence (the JSON carries `requires`). Adjudication and plan
accounting are the runner's responsibility, not the audit's.

Perceptual: VMAF for gross fidelity (necessary, not sufficient); butteraugli as
a tiebreaker with the class rule above; a lossless control must match the source
against itself; extract both sides as `format=rgb24`. Look at the worst frames
zoomed — if the user can see it, it is a failure regardless of the number.

When a detector fails, adjudicate before re-encoding:

| detector | check | verdict |
|---|---|---|
| absurd score (p1 0.0 on identical frames) | control + self-comparison, PTS = frame index | pairing bug, not a defect |
| new freeze | master PSNR and YAVG over the span | static/near-black master ⇒ content; moving at normal luma ⇒ real stall |
| residual interlace / repeated fields | frame count for the treatment; compare output to the lossless reference over the same tiles; look for the 5-frame pulldown cycle | animation holds are identical drawings and read as repeated fields; no cycle ⇒ content, not telecine |
| p1 below the tripwire | responsiveness check | unresponsive ⇒ near-black/static artefact; record, don't inflate |
| worst frame is static, credits, or the last frame | frame position, YAVG over the span, and the same index from both sides at 1:1 | content artefact, or an EOF pairing bug — the frame comparison separates them |
| duration mismatch | frames, last PTS, packets | identical ⇒ metadata, not a defect |
| no metric | disabled or inapplicable? | absent-by-design is not a defect |

Exceptions are records, not verbal notes. A `p1-exception` names the worst
frames inspected and the responsiveness evidence. A `ceiling-exception` names
the near-lossless control's score and the best mean achieved. A `user-exception`
holds the user's quote and timestamp, is append-only, and is final; a later
session that cannot find the approval must ask, never overwrite or fabricate one.
The monitor never writes any of them.

## Place

```
Show (Year)/Season 01/Show (Year) - S01E01 - Title.mkv
Show (Year)/Season 00/...            # specials
Show (Year)/extras/                  # show-wide
Film (Year)/Film (Year).mkv
Film (Year)/extras/
```

`SxxEyy` anywhere in the name. TMDB by runtime first, disc order second,
filename last. Strip `/ : ? * < > | " \`. Extras go in a recognised folder
(`extras`, `featurettes`, `trailers`, `clips`, `interviews`,
`behind the scenes`, `deleted scenes`, `shorts`); the filename is the title.
No loose video in a Season folder. Duplicates and menu loops are reported, not
placed. Sidecars and reports stay outside the library.

## Ask

Ask for **judgement**, never settings. Valid reasons: the choice destroys data;
a title is unidentifiable; two visible failure modes are the only options; the
look genuinely conflicts with "better".

Never ask for a CRF, encoder, filter or rung. Make it a card: 2–3 stills at 1:1
with timecodes, 2–3 options with their cost, your recommendation and default.
One card per trade-off. If non-destructive, proceed on your recommendation and
mark it provisional; if destructive, wait.

## Report

State separately: measured (including the control and the content's ceiling),
inspected, exceptions, quarantine, spot-check timecodes, what could not be
verified. Give sizes in/out per source class and wall time split into necessary
work vs rework. Remind them to reindex Jellyfin.
