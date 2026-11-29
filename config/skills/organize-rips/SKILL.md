---
name: organize-rips
description: Turn raw disc rips (DVD, Blu-ray, 4K UHD) into a Jellyfin library that is smaller and visually lossless — diagnose whatever the source did to its video, fix interlace/frame-rate/geometry/banding problems, transcode to AV1, verify every output against its source, then name and place it. Use when the user says "organize rips", "process these discs", "encode my library", "sort this series", "make these smaller", or points at rip folders and says "figure it out".
---

# Organize rips

The user hands over raw disc rips — anything from pixelated 1980s TV to 4K UHD —
and expects finished, correctly named library entries. Rips are raw: the layout,
the frame rate, the field structure and the container can all be wrong or bizarre.
Working out what was done to a recording is your job, not theirs.

## The quality contract

This is the user's standing definition of "good". Do not re-litigate it per
batch, and do not ask what quality means.

- **The output is AV1.** Not x265, not x264, not "AV1 if the GPU is free".
  If a source cannot be AV1 (rare: exotic pix_fmt), stop and say so rather
  than silently substituting another codec.
- **Output must be smaller than the source.** That is the point of the exercise.
- **Visually lossless or better.** If the source is bad, the output may be
  *better* (denoised, deinterlaced) — but never worse.
- **No banding, blocking, ringing, or smeared grain.** Banding is the one the
  user hates most.
- **No interlace artifacts, ever.** Combing, residual fields, half-rate motion,
  judder from a wrong cadence — all failures.
- **Clean up analogue noise and static** (TV/VHS-era sources) where it is noise
  and not texture. Keep film grain that carries detail.
- **Spend the time.** There is no deadline and no CPU/GPU budget worth
  protecting. Quality is the constraint; size is minimized subject to it.
- **Preserve every audio and subtitle track** — see the standing rule in
  AGENTS.md. Never prune languages, commentary, or bitmap subtitles.
- **Name for Jellyfin and place it where the user's library reads.** See §7.

If two instructions ever conflict, quality wins, then scope (do only what was
asked), then size.

## 0. Batch invariants (read before you start)

These are standing rules, not advice — every one has already cost a real batch
hours when skipped. They are design constraints for the batch, to be built in
when the runner is written, not checked afterwards.

- **Every title earns its own evidence.** A class ladder is a starting guess
  for a bracket, never a licence to skip one. No title enters the queue as
  "planned" without its own bracket result, or a recorded reuse justified by
  shared-master evidence: same disc or encode generation, matching runtime and
  chapter structure, plus a short confirmation sample that passes. "Same codec
  and resolution" is not evidence.
- **No retry without a cause.** Classify every rejection as structural,
  quality, tooling or infrastructure before retrying. Only quality failures
  walk the CRF ladder (§5).
- **State is written before the side effect it describes, owned by one
  writer, and reconciled against the filesystem on every start and
  supervision tick.** Workers report; they do not persist. A file with no
  record and a record with no file are both errors.
- **Park superseded work; never delete it.** A retry ladder must never be able
  to destroy a better previous attempt. Rename with its parameters and resume
  from the best attempt already made.
- **One gate, one module, one version.** Acceptance logic lives in exactly one
  place, imported by every runner. Every worker stamps the version of the gate *and of its own
  runner code*. Any patch — gate or runner — invalidates every worker still
  holding the old code, until each reports the new version.
- **DONE means verified on disk.** Not "no process running", not "queue
  empty" — every output present, sized, audited, placed, and counted against
  the plan.
- **The monitor is external and cannot switch itself off** except on a
  verified completion condition. It reports completion age, disk free, and a
  PROBLEM state when work is being consumed without completions **or free
  space is below the §5 reserve**. Progress is
  reported as plan-minus-done and percent of source over elapsed time — never
  an ETA derived from byte offsets or instantaneous rate, which swing wildly.
  Every quantity carries its unit in its name — completion age in minutes,
  disk free in GiB — and the status command's exit status is read from the
  command itself (run it unpiped, or under `set -o pipefail`), never from a
  `| tail` or `| tee` member. Every detector has a known-good and a known-bad
  test input: a stall detector shown a real stall, a crash-loop detector shown
  one stale and one fresh traceback; a detector never tested against a
  known-bad input is not a detector, and the stall test counts only encoder
  processes (`-c:v …`), never the audit's own decodes — and a stall is
  reported only when **neither** a real encoder nor an audit is running; a
  running audit is progress, not a stall. It counts only evidence
  newer than the current attempt: a traceback from a previous run is not a
  current failure, and a log older than the attempt is not a signal. **While
  any job over an hour runs, post a thread update every 20 minutes**, with
  the fields listed in §5; never go quiet while debugging.
- **Scratch and build space are budgeted before the first encode and
  reclaimed continuously.** Free space is a gate, not a statistic (§5).

## Scope

- Work on the series/films the user names. If they give a path, use it. If not,
  find it under the rip mount (`$RIPS_IN`) and say which path you picked.
- Never wander into other series "while you're there".
- Large batch and no explicit instruction to just go? Say what you found, how
  many titles, and start. The user wants progress, not a planning meeting.
- Ask (§9) only when a decision would destroy data or when two plausible
  interpretations exist and both are expensive.

## 0.1 Invariants

- **Input is read-only.** Never write, move, rename or delete under it.
- **Never delete sources**, even after a successful encode.
- Encode into `$DISCFORGE_WORK` (fast pool). Only finished, audited files move
  to the handoff/library (`$LIB_TV`, `$LIB_MOVIES`). No intermediates, `.part`
  files, sidecars or reports on the array — it is parity-protected and small.
- **Atomic output.** Encode into `$DISCFORGE_WORK`, audit there, then stage
  the finished file as `.<name>.tmp.mkv` **in the destination directory** and
  `mv` it into place — a `mv` is only atomic within one filesystem, and a
  cross-mount move is a copy that a crash can leave half-written in the
  library. The staged temp file is the **only** intermediate permitted on the
  array: it is counted in §5's free-space gate and reaped by the supervisor
  sweep if orphaned. No sidecars, reports or `.part` files on the array.
- **Resumable**: every output has a `.job.json` sidecar with the source
  fingerprint, filters, encoder and quality. Skip titles whose sidecar shows a
  passing audit.
- Long runs under `tmux`, under `nice -n 10 ionice -c3`. Other agents share the
  box.
- Check the mounts before writing anything:

```bash
echo "${RIPS_IN:?set RIPS_IN}" "${LIB_TV:?}" "${LIB_MOVIES:?}" "${DISCFORGE_WORK:?}"
findmnt -T "$LIB_TV" -no SOURCE,TARGET,FSTYPE,OPTIONS | head -1
```

## 1. Find out what you were given

Nobody guarantees a layout. Rips arrive as per-disc folders, merged seasons,
single files, or a tree of ARM output with its own idea of structure.

```bash
find "$RIPS_IN" -iname '*.mkv' -printf '%s\t%p\n' | sort -k2 | head -50
```

Then probe everything into one table — duration, codec, resolution, declared
fps, field order, tracks:

```bash
for f in ...; do discforge probe "$f" --json; done | jq -s '.' > /tmp/dump.json
```

Interpretation that saves time:

- **Duration is the strongest signal.** ~22 or ~45 min = episode; 80–150 min =
  film; <5 min = extra; ≈2 h with chapters ≈ sum of a disc's episodes = a
  "play all" duplicate.
- A disc's `extras/` (or any oddly named subfolder) is **not** evidence of what
  is inside. Rip tools routinely stash the real episodes there.
- Duplicated content across a disc is common: play-alls, alternate cuts,
  duplicated title sets.
- **Disc title order is not episode order.** Box sets store episodes out of
  sequence (two of six discs on one measured set stored them reversed), and a
  disc's root title may be either episode. Assign episodes by runtime and
  content, never by position; when two assignments are plausible, sample a
  frame mid-title and look — one frame usually settles it.
- **When the same title exists twice with different track sets** (ARM
  routinely rips it both ways), keep the version with the fuller track set and
  record the duplicate. Verify by duration, not by filename.
- **Content repeated byte-identical across discs** (same byte size, but md5
  differs because the mux differs) is one extra placed once at series level,
  not once per disc. A set of short parts whose durations sum exactly to a
  longer title is that longer title split into chapters — place the play-all,
  record the parts as duplicates.
- Looping menu and intro clips (seconds long, no dialogue) are reported and
  deliberately not placed in the library.
- If a season looks like it is missing episodes, they are probably inside a
  play-all — check chapter counts before assuming loss.

**Identity and provenance**

Match titles by structure before name: runtime within tolerance, chapter
count and chapter start times, frame count at a shared rate, stream
inventory, and scene-change timing where available. Filenames, folder names,
disc labels **and title numbers/position** are hints, corroborated last. For
box-set extras, published reviews of the release list the supplement names
with durations — match by duration plus a content frame. Record the evidence
used for every match in the plan — it is the same evidence a later merge or
alternate-cut decision needs (see the merge-audio-tracks skill).

## 2. Diagnose the source

Work through this list per title. Every item is a thing that goes wrong on real
discs; most cost a minute to check and prevent a ruined encode.

**Frame rate and cadence**

- Compare *declared* `avg_frame_rate` with the rate the decoder actually
  produces (`frames / seconds` over a sample). They disagree more often than
  not on DVD-era sources.
- 23.976 frames declared as 29.97 = soft telecine. Normalise the output rate or
  the metadata lies forever.
- 29.97 with ~20% duplicate frames = hard telecine or a 24→30 conversion.
- 25 fps film = PAL speedup (runs ~4% fast) or 25p stored as 25i.
- Variable frame rate (VFR) shows as wildly different frame durations in
  `ffprobe -show_frames`; normalise to CFR at the dominant rate.
- 50i/60i = true interlaced video (sport, news, concerts, some TV).

**Field structure and duplicated frames**

- `discforge classify` → progressive / telecined / interlaced-video / mixed.
- Cross-check with an exact duplicate-frame ratio (`framemd5` over a sample):
  ~20% duplicates means pulldown remains; 0% with high combing means true
  interlacing.
- Hybrid titles exist: film with inserted video, animation with live-action.
  Treat per title, not per series.

**Geometry**

- Anamorphic DVD: keep the pixels and the SAR, never stretch or upscale.
- Letterboxed 4:3 content, pillarboxed 16:9 content: leave the bars, do not
  crop unless asked.
- Odd dimensions or non-standard SAR: fix with `setsar`, not by rescaling.
- Never upscale. The output resolution is the source resolution (minus a crop
  only if the user asked).

**Colour**

- Limited vs full range mismatch causes crushed blacks; check with
  `signalstats` and keep the source's range.
- HDR/HLG/Dolby Vision: keep HDR if the library's clients support it; otherwise
  tone-map with `zscale`/`tonemap`/`libplacebo`. Never silently feed HDR into
  an 8-bit SDR encode.
- 10-bit output is the default for anything with gradients; banding lives in
  8-bit rounding.

**Audio and subtitles**

- Note codecs, channel layouts, languages, commentary tracks, forced flags.
- Keep everything (AGENTS.md). Bitmap subtitles (PGS, VobSub) are preserved by
  copying into MKV.

**Content character** (drives denoise and quality targets)

- Analogue TV noise, static, VHS-era chroma bleed → denoise is wanted.
- Film grain, animation line art, 4:3 sitcoms → protect detail; light touch.
- Already-blocky sources (heavily compressed DVD) → deband/deblock, and do not
  chase "transparency" to a source whose own artifacts you are removing.

## 3. Decide the treatment

Match the diagnosis to an action. These are the only correct pairings; anything
else is guesswork.

| diagnosis | treatment |
|---|---|
| progressive, clean | no video filter; encode as-is |
| soft telecine: 23.98 frames carried under a 29.97 header | normalise the output to 23.976 CFR (the encoder does this when the decoded rate disagrees with the header) |
| hard telecine (duplicates present) | `fieldmatch` + `decimate` (IVTC) |
| true interlaced video | `bwdif=deint=all` (flags lie; process every frame) |
| hybrid film/video | `fieldmatch`, then `yadif=deint=interlaced`, then `decimate` |
| PAL 25i film | deinterlace/weave; **never IVTC** — it deletes real frames |
| VFR | normalise to CFR at the dominant rate before encoding |
| anamorphic | keep pixels + SAR; no scaling |
| noisy analogue TV | light denoise (`hqdn3d` or `nlmeans`) before encode, then deband |
| banding-prone gradients | 10-bit output + `deband` |
| already efficient source | compare remux vs encode at the quality bar; remux if the encode cannot win |

Rules that outrank the table:

- **Never IVTC 25 fps**, never deinterlace telecined film, never trust field
  flags, never upscale.
- **Denoise is content-specific.** Remove analogue noise/static; do not turn
  film grain into plastic.
- **Denoise before deband, sharpen never by default.** Sharpening on a soft DVD
  source creates halos, which are artifacts.
- Prefer the *simplest* chain that fixes the diagnosis.

## 4. Work out the best settings for *this* disc

There is no recipe to follow. Every disc gets diagnosed (§2), then its settings
are **derived by measurement**. The tables below are where to start bracketing,
not answers. You are the expert here: decide, record why, and move on. Do not
ask the user to choose a CRF.

That includes quirks: a series is not uniform. Different seasons, studios,
masters and even discs in the same box set are authored differently. If a disc
looks unlike the last one, diagnose it again instead of reusing the setting.

### 4.1 The procedure, for every title

1. **Classify** the source: DVD / Blu-ray / UHD; film or video; clean or noisy;
   animation or live action; SDR or HDR.
2. **Sample every title.** 2–4 minutes from the middle (skip logos, recaps,
   credits), plus the 20 seconds that look worst for this source — darkest,
   grainiest, most gradient-heavy, most motion. One sample is a bracket for
   one title, not for a series.
3. **Bracket** three or four candidates from the class ladder below, hardware
   first. The ladder is a floor and a starting point, never a verdict: if no
   candidate clears the bar, extend it downward in equal steps (and across
   both encoders, §4.6) until one passes with margin, the file stops getting
   smaller, or the encode exceeds the source — a hard title costs a deeper
   bracket, not a quarantine.
4. **Score** each: structural audit, VMAF, worst frames by eye at 1:1 and
   zoomed, butteraugli last as a tiebreaker (order per B.1).
5. **Responsiveness check before acting on a sub-score failure.** Push quality
   a meaningful step and re-measure. If the failing statistic does not move,
   it is a measurement artefact of the content (near-black frames, static
   holds, flat gradients), not a bitrate deficit — accept with a recorded
   exception naming the worst frames inspected at 1:1, or fix the
   measurement. Never inflate the file to chase a number that does not
   respond. Any other anomalous verdict — an absurd score, a freeze flag, a
   missing metric — is worked through the detector adjudication table (§6)
   before another encode starts.
6. **Compare candidates at equal bitrate** before judging efficiency — a
   hardware "quality 22" can outscore software purely by spending 50% more
   bits; normalise by size, then re-rank. **Apply the acceptance rule** for
   that class (§4.2–4.4), not a universal number, and **pick the smallest
   passing candidate with margin**. Record
   encoder, quality, filters and the reason in the sidecar and the batch
   report.
7. **Reuse only with evidence.** A setting may be reused for another title
   only with positive evidence of the same master and the same character:
   same disc/encode generation, matching runtime and chapter structure, and a
   short confirmation sample that passes. "Same codec and resolution" is not
   evidence. If in doubt, spend the sample time. **Re-bracket** when the disc
   changes character.

```bash
# candidates for one class; swap the ladder per §4.2–4.4
for q in 24 22 20; do
  discforge encode "$sample" "$WORK/build/hw-$q.mkv" --action none \
    --encoder av1_vaapi --quality $q --10bit --sidecar "$WORK/reports/hw-$q.job.json"
done
for c in 22 20 18; do
  discforge encode "$sample" "$WORK/build/sw-$c.mkv" --action none \
    --encoder svtav1 --preset 4 --quality $c --sidecar "$WORK/reports/sw-$c.job.json"
done
discforge audit "$sample" "$WORK/build/hw-22.mkv" --job … --json …
butteraugli ref-frames/ out-frames/
```

### 4.2 DVD (480i/480p, MPEG-2)

Expect: soft picture, analogue noise and static, MPEG-2 blocking, banding in
gradients, telecine and lying frame-rate headers, anamorphic 16:9, 4:3
pillarboxing, and extras that are themselves interlaced.

**Ladder (hardware first):**

| candidate | settings |
|---|---|
| A | `av1_vaapi --blbrc --10bit` ICQ 22 |
| B | A + `deband` (gradients/animation), + `--denoise light` if the source is noisy TV |
| C | A at ICQ 20 (when A shows artifacts) |
| D | `svtav1` preset 6 CRF 20, then 18 (when hardware cannot clear the bar) |

**Acceptance:** VMAF ≥ 96 and p1 ≥ 92; no banding visible on a zoomed gradient
frame; no new blocking or ringing; interlace fully resolved. `discforge-banding`
is available for a second opinion, but its default tolerance is not calibrated:
a visually transparent lossy encode still scores well above it, so do not use
its exit code as a gate. Judge banding by eye on the zoomed frame; Butteraugli around
1.7–2.0 is **normal for grainy DVD and is not a failure** — the metric is
penalising removal of the source's own noise, which is wanted here. Do not
chase 1.5 on DVD; chase the artifacts instead.

Typical outcome: 2–3.5× smaller. Denoise light for analogue noise, never heavy
denoise on film grain; deband animation and any smooth gradient.

### 4.3 Blu-ray (1080p, H.264/VC-1/MPEG-2)

Expect: already-efficient compression, intentional film grain, 1080i on some TV
releases, DTS-HD MA/TrueHD audio, PGS subtitles. These are much closer to
transparent sources than DVD, so the win is smaller and the bar is stricter.

**Ladder:** hardware `--blbrc --10bit` ICQ 22 → 20; software `svtav1` preset 4–6
CRF 22 → 20. For 1080i, deinterlace properly (`bwdif=deint=all`) before encoding.

**Acceptance:** VMAF ≥ 96, butteraugli ≤ 1.5 typical, grain structure preserved,
no new artifacts. If the source is already efficient and no encode beats a
**remux** at that bar, remux — a copy is the best possible encode.

Typical outcome: 1.5–3× smaller. Do not denoise film; deband only where
gradients band.

### 4.4 UHD 4K (2160p, HEVC, HDR/DV)

Expect: HDR10/HLG/Dolby Vision, 10-bit minimum, and a hardware encoder that is
genuinely strong at this resolution.

**Ladder:** hardware `--blbrc --10bit` ICQ 22–24 keeping HDR metadata; software
`svtav1` preset 4 CRF 20–22 only if needed. Tone-map only when the target
clients cannot play HDR — and say so, because it changes the look.

**Acceptance:** VMAF ≥ 96 in the native pipeline, no banding or crushed
highlights, HDR metadata intact, verified on an HDR-capable client if possible.

Typical outcome: 1.5–2.5× smaller.

### 4.5 Modifiers that override the ladder

- **Analogue noise / static** (VHS-era, bad broadcast masters): denoise light,
  then deband. Never let denoise smear faces or destroy fine texture.
- **Animation / line art**: protect edges. No sharpening, deband gradients,
  quality one step higher than the ladder.
- **Very grainy film**: keep grain; if size matters, denoise *gently* and accept
  a lighter grain rather than plastic skin.
- **Hybrid content**: per-title treatment (§3), never per-series.
- **Already efficient**: remux if no encode wins at the bar.

### 4.6 Encoder constraints (do not rediscover these)

- **Intel VAAPI AV1 is the hardware path** (`vainfo` must list `AV1Profile0` with
  `EncSlice`). Its knobs are `ICQ`, `--blbrc` (~25% at equal quality) and
  `--10bit`; there is **no preset**. B-series prerequisites, verified: kernel
  6.12+, the `xe` driver, and **Resizable BAR** (the VRAM aperture BAR should be
  tens of GiB, not 256 MiB). If ReBAR is off, the media driver can crash the
  encoder.
- **QSV is a dead end here** — tested twice (Intel's 24.04/`i915` runtime, and
  `vpl-gpu-rt` 1.2.17 built from source): both fail with `MFX session: -9` on
  this 26.04/`xe` stack. Same media engine as VAAPI anyway. Do not rebuild for
  it.
- **SVT-AV1 is the software fallback** and the quality-per-bit leader at low
  rates: preset 4–6 at 480p, 4 at 1080p+.
- Published comparisons and measurements agree: hardware AV1 is competitive at
  high bitrates and slips below roughly 2 Mbps; at 480p the Arc has a
  perceptual floor. At 1080p and 4K it is usually excellent.

**Fallback ladder:** hardware at the ladder's quality → hardware one step higher
→ software at matched quality → remux. Record which rung you used and why.

## 5. Run the batch

```bash
discforge encode "$src" "$WORK/build/$name.mkv" \
  --action ivtc|deinterlace|ivtc_hybrid|none \
  --encoder av1_vaapi|svtav1 --quality N --preset P \
  --vf "…" --sidecar "$WORK/reports/$name.job.json"
```

- Dry-run first and read the command. The filters are the whole job.
- `--action auto` classifies and refuses on ambiguity; pass the action
  explicitly once you have diagnosed the title.
- One hardware encode at a time; the VAAPI engine is shared.
- Watch the first title of a batch end to end before launching hundreds — and
  watch one title end to end again after any patch to a runner, the gate, or
  shared logic — a runner-local edit is the patch most likely to break the
  cycle it just changed.

Orchestration rules — design them into the runner; bolting them on later is
how they get skipped:

- **Persist before you act.** Write the attempt record atomically
  (write-temp + rename), then encode. Stamp each attempt with an id; discard
  late reports from superseded attempts.
- **Reconcile plan, state and disk on start.** Any disagreement is an
  incident to resolve explicitly.
- **Park, don't delete.** Superseded outputs become `<name>.<param>.mkv` and
  are resumed from, lowest quality already attempted first.
- **Failure taxonomy before retry.** Structural failures (cadence, geometry,
  duration, stream loss, container) switch treatment along a declared
  escalation path **one step at a time** (e.g. telecine removal →
  hybrid → full deinterlace), then quarantine; they never consume the quality
  ladder.
  Quality failures walk the ladder — and there is no bottom rung: if every
  candidate in §4.2–4.4 fails and the responsiveness check (§4.1 step 5)
  shows the score is real, extend the ladder downward before a title is ever
  quarantined on quality; "bounded attempts" applies only after the ladder
  has been extended. Tooling failures retry only after the
  tool is fixed. Infrastructure failures (disk, permissions, worker death)
  never count as title failures.
- **Bounded attempts.** For quality failures the bound is one attempt per
  distinct ladder rung; for structural failures, one per escalation step. On
  exhaustion of the extended ladder, quarantine with the audit JSON and say
  so in the report.
- **Worker epochs.** Every worker reports the version of the gate *and of its
  own runner code*; the orchestrator rejects results from any version it no
  longer accepts, and a patch to either is not done until all workers report
  the new version.
- **Disk is a gate.** Model the working set before starting: peak concurrent
  jobs × per-job scratch (a full-length VMAF reference can be tens of GiB)
  plus build outputs awaiting placement, plus the staged
  `.<name>.tmp.mkv` awaiting `mv` — which lives on the **destination**
  filesystem, so the reserve is checked per filesystem: both `$DISCFORGE_WORK`
  and each destination must clear it before a job starts. Scratch and
  reference files are created **only** under `$DISCFORGE_WORK` (`TMPDIR` pointed there), never in
  a bare `/tmp` the sweep does not own — an artefact outside the swept tree
  has no owner, no lifetime and no budget. Refuse to start a job below a
  reserve sized to the next job's scratch. Reap orphaned scratch by pattern
  and age on every supervision tick, not only at shutdown; delete build
  copies the moment they are placed. The reaper's patterns exclude parked
  attempts: a `<name>.<param>.mkv` belongs to its title until that title is
  placed or explicitly abandoned.
- **Count the actual constrained resource** — hardware encode engines,
  memory, scratch IOPS, disk — and run at most that many workers of that
  kind. Software encodes parallelise; hardware ones usually do not. Note
  co-tenancy: other agents share this box, and a slow batch is not
  necessarily a broken one.
- **Lane utilization and parallelism.** Count the constrained resource per
  lane before deciding what can run in parallel.
  - **With hardware acceleration** the encode is GPU-bound and the audit
    CPU-bound: two independent lanes. **Audit title N while encoding N+1,
    always** — on Blu-ray-class sources the batch is always audit-bound (an
    audit runs ~1.2× the video's duration), and pipelining is the single
    largest wall-time win available at no cost in gate strength.
  - **With software encoders** (DVD-class ladders, or hardware unavailable)
    the encoder and the audit compete for the same cores: two work streams,
    one resource. Size them to the box (e.g. one encode plus one audit whose
    VMAF thread count fits alongside it) or interleave; do not assume
    pipelining is free, and measure before adding workers.
  - **Utilization check on every supervision tick.** If a resource is idle
    while work remains in any queue — an idle GPU with CPU-only work pending,
    idle cores during an audit's single-threaded phases, a wedged encoder
    with software work that can proceed — either move work onto the idle
    resource or log one line saying why not. "Not really" is a valid answer
    when the restart cost (an in-flight audit redone) exceeds the saving;
    state the trade in one line.
  - **An outage on one resource must not idle work on the other.** A wedged
    or absent GPU does not stop SD extras or software ladder rungs; a
    saturated CPU does not stop a hardware encode. The status report says
    which resources are live.
  - **A second audit consumer** is worth it only when remaining audit-hours
    exceed the restart cost by a clear margin — and only when the encoding
    lane isn't already consuming the cores. The safe middle path: hand-run
    individual audits outside the runner, using the same gate and paths, so
    the runner's audit cache consumes them idempotently.
  - **Multi-consumer queues need atomic pops and per-consumer busy markers**;
    a single consumer needs neither. A producer that must stop waits for
    queue-empty **and** every consumer idle, then re-checks once for late
    arrivals before signalling.
- **Watchdogs exist before the first encode, not after the first incident.**
  Each encode gets an output watchdog: if the output file stalls (no growth,
  ≤1 MiB total) for 5 consecutive minutes, kill the encode child **by PID**,
  mark a tooling failure, and continue the batch. A wedged encode sits
  silent for hours otherwise — one measured case burned 101 minutes on a
  0-byte output.
- **Never edit a running script** — bash reads scripts lazily, and an
  in-place edit can corrupt the executing loop. Stop the runner by PID,
  edit, relaunch; the resume state makes that cheap.
- **Audit caches bind to the artefact, not the filename.** A cached audit is
  valid only while the job sidecar is not newer than the audit JSON; a retry
  at a new quality re-encodes and must re-audit. Never let a verdict computed
  on one encode be consumed by a different one. The same discipline catches
  truncated outputs before placement: a placed file's size must match its
  audit's `size_out`.
- **Guard every `unlink` with an existence check** — a work file something
  else already placed must not crash the worker, and a supervisor sweep must
  never remove a live artefact.
- **Report every 20 minutes on any job over an hour** — state
  (`RUNNING`/`DONE`), done vs total per queue, what is running now **per
  resource (encode/audit)**, **age of last completion in minutes**, what
  needs a decision, disk free per filesystem, and contention from other
  agents, with a **`PROBLEM` line when work is being consumed without
  completions** (runner alive but neither an encoder nor an audit running;
  zero placements in 90+ minutes; the crash-loop signature) or free space is
  below the §5 reserve. Never go quiet while debugging — a two-line "still
  going" is what is wanted.
  The mechanism is a **recurring scheduled task created before the first
  encode starts** — interval 20 minutes, bound to the thread, fresh session,
  with a **self-contained prompt**: log and state paths, counts
  (placed/failed/adjudicated/parked) against the plan's true total,
  runner-alive by pidfile, live-work counts per resource, disk free per
  filesystem, minutes since last placement, and the PROBLEM rules above. The
  task **deletes itself only when completion is verified on disk** (a
  batch-done log line and placed = plan total); if the batch stops for any
  reason it keeps reporting PROBLEM — it is the thing that tells the user to
  come back. Never use turn-side sleeps as the reporting mechanism — they die
  with the turn and hide stalls.
- **Run runners and monitors unbuffered** (`python3 -u`, or write straight
  to the log) — buffered output hides a live process for hours.
- **Kill by PID, never by pattern** — `pkill -f`/`pgrep -f` match **your own
  command line** (if the pattern string appears in the command doing the
  matching, you are on the list). Use pidfiles and explicit child PIDs
  (`pgrep -P`), and walk the tree two levels — killing a runner's main PID
  does not kill its background subshells, and a survivor keeps processing the
  queue in parallel with its replacement.
- **Fix permissions before handoff, every time**: `chown -R 99:100 <dir>`
  and `chmod -R a+rwX <dir>` — use the numbers, not `nobody:users` (inside
  this image `nobody` is 65534; Unraid's is 99). Capital `X`: directories
  get `777`, files stay `666`, no `.mkv` marked executable. Read-only is
  fine for playback; only writes need the fix.

## 6. Verify — the part that makes this trustworthy

**Verification has three tiers, and they are reported separately:**

1. **Measured** — structural assertions and metrics, with the exact method
   and its known failure modes.
2. **Inspected** — frames looked at by eye at 1:1, with which frames and what
   was seen.
3. **Not verifiable here** — anything requiring perception, taste, or a
   client/device you do not have.

The word "verified" may only be used for tiers 1 and 2, and must name the
method. A metric that is **absent or crashed** is a tooling failure. A metric
that is **inapplicable by design** (e.g. a frame-paired score on a
legitimately re-timed frame count) is not a defect. In both cases: re-run it
with a valid configuration, or record a named exception stating why it cannot
apply — never let a missing metric pass as a silent accept.

**Any frame-paired metric normalises both sides to the same CFR/timebase and
re-pairs by frame index before scoring.** A score computed on container
timestamps is not a measurement — a millisecond of PTS jitter is enough to
compare neighbours. If a score happens to look plausible on unnormalised
input, that is luck, not evidence.

`discforge audit "$src" "$out" --job … --json …` asserts:

- frame count against the expectation for the treatment chosen (0.8× for 3:2
  IVTC, 1.0× otherwise), ±0.2%;
- measured cadence, not the declared one;
- resolution and SAR unchanged;
- audio and subtitle track counts not reduced;
- duration within 0.75 s;
- no residual interlace (per ~15 s tile; fail at ≥0.95 combed, repeated fields
  ≥0.15);
- no *new* freezes (freezes present in the master are not failures).

Perceptual checks:

- **VMAF** for gross fidelity — necessary but nowhere near sufficient. It rates
  visibly smoothed encodes 95–97.
- **butteraugli** for perceptual similarity (`~/.local/bin/butteraugli`). Its
  generic scale is 1.0 good / 1.5 acceptable / 2.0 bad, but the **class rule in
  §4.2–4.4 governs**, not the generic scale: DVD is expected to land near 1.7–2.0
  because the source's own noise is being removed, while Blu-ray should be ≤1.5
  and UHD checked against its native pipeline. Chasing 1.5 on a DVD is a waste
  of time and a route to undersized, smeared encodes.
- **Control**: a lossless encode (`-c:v libx264 -qp 0`) must score 0.00. If it
  does not, the comparison is wrong.
- Extract frames as `format=rgb24` on both sides; 10-bit PNGs inflate the score.
- Interpret with care: butteraugli measures *difference from source*, including
  the removal of the source's own compression noise. A 2.0 can mean "cleaner",
  not "worse". Confirm banding/blocking by eye before rejecting.
- **Record the decision** for every class you bracket: encoder, quality, filters,
  why the class rule passed, and what the alternative would have cost. That is
  what the batch report shows the user, and it is what makes a later disc quick
  to judge.
- Look at frames from the worst-scoring moments, zoomed. If the user can see it,
  it is a failure regardless of the number.

**Detector adjudication** — the recurring ways a gate lies, general to any
library. When a sub-score or detector fails, work this table before spending
an encode:

| detector says | check before believing it | verdict rule |
|---|---|---|
| score looks absurd (e.g. p1 of 0.0 on identical frames) | normalise both sides to CFR/timebase; re-pair | nonsense score ⇒ pairing bug, not an encode defect |
| "new freeze" | frame-to-frame PSNR of the *master* across the same span, together with its luma (YAVG) | master static ⇒ content, not artefact; master moving at normal luma ⇒ real stall; span near black ⇒ PSNR is measuring noise in a near-zero signal — judge by eye on a contrast-boosted frame, record the luma, and never re-encode on this alone |
| "residual interlace" / repeated fields | re-measure with the treatment's expected frame count | failing on a legitimately re-timed title ⇒ structural; change treatment, don't climb |
| "no quality metric" | was the metric disabled or inapplicable by design? | absent-by-design is not a defect; re-run with the right config |
| "p1 below bar" | responsiveness check (§4.1 step 5) | unresponsive ⇒ measurement artefact of near-black/static content; record exception with worst frames at 1:1 — never inflate the file |
| "stall / no progress" | is a real encoder (`-c:v …`) running, is an audit running, and is the age in the right unit? (rule of record: §0) | busy-but-not-completing is a crash loop, not a stall |
| "duration mismatch" | frame count, last video PTS, per-stream packet counts; a subtitle tail can extend duration | frames and packets identical ⇒ container metadata, not a defect — accept with a note, never re-encode |
| identical detector failures at identical timecodes across sibling episodes | episodes of a series share the same intro/title-card structure (measured: "Part N" cards + HBO logos trip the freeze and telecine detectors at ~4 min in every episode of a set) | adjudicate once against the source; sibling episodes with the same signature at the same spans inherit the verdict |

**Disposition each reason class independently.** One audit can fail for
several reasons at once; each class gets its own evidence-based verdict, and
the file is rejected only if a class is rejected:
detector reasons (freeze/telecine/interlace) → adjudicate against the
source spans; VMAF p1-only shortfalls → the responsiveness check and, if
covered, the recorded policy exception (§6.5); VMAF mean shortfalls → the
ladder; anything unclassifiable → park for review. Never let one class's
rule reject a file whose other reasons were exonerated — and never let a
policy exception paper over a detector failure that hasn't been adjudicated.

### 6.5 Failure and recovery policy

For each rejection record: cause class, evidence, attempts used, and current
disposition (retry / escalated treatment / quarantined /
accepted-with-exception). Acceptance below a class bar is allowed only as a
named exception with the surrogate evidence and the frames inspected.
When the same exception applies batch-wide (measured: every episode of a
grain-heavy set fails p1 at the chosen quality while the responsiveness
check shows the visible difference is nil), record it **once as a written
policy** — the measured responsiveness, the frames inspected and the
decision — and mark each accepted title with that policy rather than
re-litigating per title. The policy stays overrideable: one word from the
user re-opens it. Quarantine is a reported outcome, never a silent drop. A
repair pass uses the same evidence standard as first acceptance.

## 7. Name and place it for Jellyfin

```
Show (Year)/
├── Season 01/
│   ├── Show (Year) - S01E01 - Episode Title.mkv
│   ├── extras/
│   └── featurettes/
├── Season 00/Show (Year) - S00E01 - Special Title.mkv
└── extras/                                  ← show-wide extras
Film (Year)/Film (Year).mkv
Film (Year)/extras/
```

- Jellyfin reads `SxxEyy` anywhere in the filename; keep the `"Show - S01E01 -
  Title"` shape. Multi-episode files: `S01E01-E02`.
- Use TMDB for show/season/episode naming and runtimes; match by runtime first,
  disc order second, filename last. Rip filenames are not evidence.
- Episode titles: strip `/ : ? * < > | " \` (Jellyfin reserves them).
- **Extras** go in recognised folders — `extras`, `featurettes`, `trailers`,
  `clips`, `interviews`, `behind the scenes`, `deleted scenes`, `scenes`,
  `shorts`, `samples`, `other` — at series, season or movie level. The filename
  becomes the displayed title, so name it for a human. Never leave loose video
  files in a Season folder; Jellyfin parses them as episodes.
- `-featurette` / `-trailer` / `-behindthescenes` suffixes are for an extra that
  belongs to one specific episode; otherwise use a folder.
- **Name box-set extras from the release's published supplement list**
  (Blu-ray/DVD reviews list every extra with its duration). Match by duration
  plus one content frame; a name that can't be pinned down gets a descriptive
  placeholder and a flag in the report, never a guess presented as fact.
- **Content repeated across discs is placed once** at series level
  (byte-size identity, verified by a frame spot-check — md5 differs because
  the mux differs). Redundant duplicates of placed content (individual
  previews that also exist as a play-all; chapter parts that sum to a
  play-all) are reported and deliberately not placed, like menu loops.
- Specials/bonus discs → `Season 00`. Films on TV discs stay films.
- Sidecars, reports and `_review/` material live outside the library.

## 8. Finish

- One report, in the honest-report shape — stated separately, not blended:
  what was measured and how; what was inspected by eye; what was accepted as
  an exception and why; what is quarantined and why; what the user should
  spot-check (exact timecodes, not "check it sometime"); and what this run
  could not verify. Include sizes in/out per source class, and wall time split
  into necessary work versus self-inflicted rework — the user will ask, and
  an honest split is more useful than a total.
- Remind them to reindex Jellyfin (they do it manually).
- Leave nothing running, no `.part` files, nothing stray in the library.

## 9. Ask the user only when

- The only options destroy data (delete sources, overwrite a library entry).
- A title is genuinely unidentifiable and the naming decision is costly to undo.
- The source is so damaged that any encode is a judgement call between two
  visible failure modes.
- They asked for something that contradicts the quality contract.

Otherwise: decide, record the decision in the sidecar and report, and keep going.

## Appendices are evidence

**The appendices are evidence, not rules.** Anything in them that reads like
a rule must be promoted into the main body (§0, §5, §6) before it is relied
on. An agent must never have to read an appendix to avoid a foot gun.

## Appendix: measured baselines from this NAS

Evidence from real processing, useful as a starting hypothesis — **not** rules.
Formats vary per disc, season and studio; verify with §2 before trusting any of
this.

- ARM output has been seen putting the real episodes inside `extras/`, with a
  play-all at the disc root, and with per-season naming that varies wildly.
- DVD-era TV: 720×480 anamorphic MPEG-2, AC3 stereo plus a second language, six
  DVD bitmap subtitle tracks, ~5 chapters, ~660–730 MB per 22-minute episode.
- Soft-telecined DVDs declared 29.97 while decoding at 23.98; other seasons of
  the same show decoded at 29.97. Measuring per disc was the only way to know.
- Intel VAAPI at 480p: butteraugli plateaued near 1.66 even at ICQ 14 (file
  larger than source). `--blbrc` bought ~25% at equal VMAF; `--10bit` improved
  gradients. SVT preset 6 CRF 20 reached ~3.5× smaller but smoothed grain
  (butteraugli 3.1). AV1 film-grain synthesis scored worse (3.6) in testing.
- Speed on this box at 480p: hardware ≈ 1 min per episode, SVT preset 6 ≈ 3.5
  min, preset 4 ≈ 12 min; hardware uses roughly a tenth of the energy.
- Audit cost: several full decodes per title, ~3–5 min per 22-minute episode.
- VMAF rated every candidate above 95; butteraugli separated them by a visibly
  meaningful margin. Both are required.

## Appendix B: running a whole series (batch operations)

Evidence from a 12-season, 279-episode, 35-disc job. These are the things that
held up, and the traps that cost hours.

### B.1 How to judge quality, in order

1. **Structure first.** Frame count, measured fps, geometry/SAR, audio and
   subtitle track counts, duration. A title that fails here is broken no matter
   what the perceptual score says.
2. **Mean fidelity second.** Mean VMAF (or XPSNR when VMAF is unavailable) is
   the gate that tracks visible quality.
3. **Worst frames third, by eye, at 1:1.** This is the only step that settles a
   disagreement between metrics, and it is required before any title is
   accepted below the class bar.
4. **butteraugli last, as a tiebreaker.** It is noisy and misalignment-sensitive;
   it ranks candidates, it does not gate them.

**Percentile scores are unreliable on low-luma content — measured evidence.**
Fades to black, night scenes and lamp-lit interiors scored badly on p1 and
butteraugli on frames that are visually identical, because those metrics
amplify small differences in dark areas; on this NAS p1 did not respond to
bitrate increases while the mean moved. The rule for acting on that lives in
§4.1 step 5 and the §6 adjudication table — this entry is only the
measurement behind it. A second measured case (Appendix C) found p1 *mildly*
responsive (+1.5 per +20% size, never crossing the bar) with the visible
difference still nil at 1:1 — the same rule covers both: inspect, then
decide on visibility, not on the number.

**Equal bitrate — measured evidence for the rule in §4.1 step 6.** On this
job a hardware encoder at a nominal "quality 22" outscored software while
spending ~50% more bits; normalising by size inverted the ranking. The rule
lives in §4.1 step 6.

### B.2 The scripts worth building — one runner, parameterised, importing the single gate module

- **probe-all** — one JSON per source, cached. Never re-probe mid-batch.
- **plan builder** — folder/title → season/episode mapping, plus the structural
  assertions: every disc's chosen episodes must sum to its play-all runtime, and
  every season's count must match the metadata source. Emit `plan.json` and the
  Jellyfin filenames from the same file.
- **per-title bracket** — one sample per title × 3 quality steps, audited and
  tabulated by season for reference. A season table predicts, it never decides;
  §4.1 step 2 governs.
- **runner** — encode → audit → accept → remux → place, with a resume triple
  (source fingerprint + sidecar + passing audit), a retry ladder, a duration
  gate before placing, and unbuffered output. One runner for the whole job —
  two runners means two copies of the gate (§0).
- **status** — progress as *plan minus done*, plus a rate from the median gap
  between recent completions (an outage cannot skew it).
- **repair / accept passes** — re-run only audits whose metric is missing or
  whose evidence is weak, using the same evidence standard as first acceptance
  (§6.5).

### B.3 Gotchas, and the fix for each

| gotcha | fix |
|---|---|
| declared fps is not the decoded fps | rule in §2 (measure frames/seconds; header is a hint) |
| some titles in a series sit at a different native rate | rule in §2/§4.1 (decide rate per title, not per season) |
| bonus features are interlaced/telecined while episodes are not | rule in §2/§3 (classify every extra; mixed content needs the hybrid chain) |
| a sample-derived quality setting is optimistic or pessimistic by ±0.5 VMAF | budget a retry ladder per title (~25–40 min/title); the class is a prior, not a decision (§4.1) |
| `pkill -f <pattern>` matches your own shell command line and kills the session | rule in §5 (kill by PID) |
| `python3 script.py \| tee log` looks dead for hours | rule in §5 (unbuffered output) |
| `python3 status.py \| tail` reports tail's exit code, not the script's | run monitors unpiped, or `set -o pipefail`; the rule lives in §0 |
| ffmpeg refuses `<name>.part` (cannot infer the format) | the staged intermediate is `.<name>.tmp.mkv` in the destination directory (§0.1) |
| unlinking a work file that something else already placed crashes the worker | rule in §5 (guard every `unlink` with an existence check) |
| one dead worker is invisible; the others keep reporting success | rule in §0 (progress = plan minus done, reconciled centrally) |
| a truncated work file can pass an audit-only acceptance path | place only after the §6 audit passes — frame count against the treatment, duration within 0.75 s |
| the perceptual scorer crashes and the harness silently falls back to a blunter metric | re-run any audit whose chosen metric is absent — rule and adjudication in §6 |
| a genuinely static shot reads as a "freeze" in the output but not the source, because denoise removed the dither | adjudicate against the master — see the §6 table (near-black spans need the luma check too) |
| container duration drifts with identical frames | → §6 table (frame count, last PTS, per-stream packets before condemning it) |
| repairing can invalidate good work | → §6.5 (same evidence standard as first acceptance) |
| two runner generations overlap after a restart; the survivor keeps processing the queue and a truncated partial lands in the library | kill the whole process tree (children and grandchildren) by PID and verify nothing is alive before relaunching (§5) |
| a stale audit JSON passes a newly re-encoded file, or fails it on old evidence | audit caches bind to the artefact: sidecar-newer-than-audit invalidates (§5) |
| a wedged encode writes 0 bytes for 101 minutes unnoticed | the per-encode output watchdog exists before the first encode (§5) |
| the runner script is edited while it executes; bash's lazy read corrupts the loop | never edit a running script — stop by PID, edit, relaunch; resume state makes it cheap (§5) |
| the scheduled-task monitor is created after the first incident | it exists before the first encode (§5); adding it after is how a wedge eats 100 unnoticed minutes |

### B.4 Status updates

**Mechanism only — the cadence rule and its report fields live in §0 and §5.**
The mechanism that held up on this NAS is a recurring scheduled task bound to
the thread; delete it once completion is verified on disk so it cannot fire
afterwards. Ad-hoc sleeps die with the session. The task is created **before
the first encode**, not after the first incident, and its prompt is
self-contained (fresh session): paths, counts against the plan's true total,
runner-alive check, live-work counts per resource, PROBLEM rules, and the
delete-on-verified-completion condition (§5).

### B.5 Permissions on a shared NAS

**Evidence for the §5 rule.** Files written by a root container landed as
`root:root` with `644` on the share: Jellyfin could play them, but the user's
file manager could not edit or move them — surfacing as "permissions are
wrong" with nothing broken. On Unraid the GUI equivalent is **Tools → New
Permissions**, which is per-share and sweeps the whole share. The fix and its
numbers live in §5.

## Appendix C: grain-heavy 1080p box set (Band of Brothers, 2008 Blu-ray)

Evidence from a 6-disc, 10-episode, 21-title job (Nov 2026). Heavy
deliberate film grain — war footage, night scenes — the hard case for
hardware AV1. Starting hypotheses only; verify per disc.

- **ARM layout:** each episode-disc had the episode A at the root and both
  episodes again under `extras/` with different track sets; two of six discs
  stored the episodes in reverse order; identical extras (previews, menu
  stings) repeated byte-size-identical on all five episode discs; the bonus
  disc's 12 diary parts summed to exactly the 56-min diaries play-all.
- **Episodes:** 1080p VC-1 progressive 23.976 (verified: zero duplicate
  frames), ~29 Mbps, 6 audio + 7 PGS tracks; the bonus disc's SD extras were
  true 480i/29.97 MPEG-2 needing `bwdif`.
- **Grain vs encoder, measured on 2–3 min samples:** hardware AV1 (VAAPI
  ICQ 22, 10-bit, blbrc) passed every bar at ~44% of source; SVT preset 4/6
  at CRF 20–22 failed the p1 bar on combat content (grain smear, visible
  plastic skin, butteraugli worst-case 4.0) and was ~10× slower. Software's
  win was real only at 480p.
- **Sample vs full-length p1:** samples predicted p1 ≈ 91.3; full-episode
  audits measured 87.4–88.3 across four war episodes (the brightest episode
  passed at 91.1). The worst 1% of a full episode digs deeper than any
  2–3 minute sample — §4.1 step 2's "samples never decide" is load-bearing.
- **p1 responsiveness:** ICQ 22→20 (+20% size) moved p1 only +1.55 and never
  crossed the bar; ICQ 18 projected ~90.5 at +43% size. Worst frames
  inspected at 3× zoom + histogram boost showed mild near-black grain
  attenuation, invisible at 1:1 — accepted under a recorded policy rather
  than inflating files (§6.5).
- **Speed on this box:** hardware ≈ 3.3–4× realtime at 1080p; audits ran
  ~1.2× the video's duration (≈90 min per 73-min episode) — the batch was
  always audit-bound, and the pipelined audit lane was the biggest wall-time
  win (§5).
- **Infrastructure:** a VAAPI driver wedge (two encode contexts in
  unkillable D-state; `vainfo` itself hangs; unfixable from inside the
  container — `/sys` is read-only) needed a host reboot. Per-encode
  watchdogs and resume state turn such outages into pauses, not losses.
- **Outcome:** 165.8 → 79 GiB (48%), all 21 titles placed, zero
  quarantines; exceptions as recorded policies in §6.5.
