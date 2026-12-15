---
name: merge-audio-tracks
description: Merge audio tracks from secondary sources — other rips, other editions, alternate dubs — into a primary library file. Matches editions, measures time alignment (offset, drift, speed, internal edits), muxes idempotently, verifies what can be measured, and reports what cannot. Use when the user says "merge the dub", "add the Chinese audio", "combine these rips", or hands over a second copy of a film for its audio.
---

# Merge audio tracks

The user wants one file per title carrying audio that only exists in a
*secondary* source — another rip, another edition, an alternate dub. The
primary's video is authoritative and must come out untouched. This looks like
a remux and is not: secondary sources come from different encodes with
different start points, playback speeds and internal edits, and a blind
`-map` produces a file that looks finished and is out of sync by a quarter to
half a second. Alignment is an estimation problem; price it as one before
promising a duration.

## Standing foot guns (read before any command)

1. **A language tag is a claim, not a fact.** You cannot hear the track. You
   can confirm it is a distinct-language stream of the right duration; you
   cannot confirm *which* language or variant. Say so in the report.
2. **"Same film" is five assumptions.** Same edition, same master, same start
   point, same frame rate, same internal editing. Verify each; a filename
   proves none of them.
3. **A single offset is a summary, not a result.** Always produce a
   distribution over windows and a fit. A global average can hide drift, a
   speed error and a local edit simultaneously.
4. **Sign errors are the most common alignment bug and they look perfect.**
   Define the offset convention once (§3), and validate it with a synthetic
   shift before trusting any real measurement.
5. **Music and effects stay aligned even when dialogue does not.** Dialogue is
   what must be right, so a music/FX-derived offset is a lower bound, not a
   verdict. Use speech-to-speech correlation as the tie-breaker.
6. **Never append.** A naive re-run of the mux produces a duplicate track and
   a file that looks fine. Every merge is idempotent and declares what it is
   allowed to replace.
7. **The video must be bit-identical afterwards.** Verify at packet level,
   not by eye and not by duration.
8. **You cannot verify lip-sync by watching or listening.** You can measure
   speech-timing agreement. Do not upgrade measurement into perception in the
   report.
9. **A source-internal edit cannot be fixed by a constant offset.** Detect
   it, report the timecodes, and stop. Cutting audio is a separate, explicitly
   requested job.
10. **Speed correction is a re-encode of the audio.** It changes samples; say
    which method and why, and afterwards verify **pitch** (unchanged for a
    time-stretch — a shifted pitch means the wrong method; changed as
    intended for a rate-family resample), duration and channel layout.

## 0. Invariants

- **The primary is read-only, and you never copy it.** Read it in place until
  a verified replacement exists; copy only secondaries that need correction,
  into `$DISCFORGE_WORK`.
- **Preserve every existing stream** — every audio track, every subtitle
  track (including bitmap), chapters, attachments, titles, language tags and
  dispositions (the standing rule in AGENTS.md). Never drop an existing track
  to make room for a new one.
- The replacement is written as `.<name>.tmp.mkv` **beside the destination**
  and `mv`'d over (§6) — same filesystem, so the rename is atomic; the
  half-muxed temp is the only thing that may exist in the library before
  verification, and it is deleted whenever the job ends without a rename.
- Check the mounts before writing anything:
  ```sh
  findmnt -T "$DISCFORGE_WORK" -no SOURCE,TARGET,FSTYPE,OPTIONS | head -1
  findmnt -T "<destination dir>" -no SOURCE,TARGET,FSTYPE,OPTIONS | head -1
  ```
- **Free space is a gate.** The temp replacement is a whole extra copy on the
  destination filesystem: both `$DISCFORGE_WORK` (a pool with room for two
  copies of the biggest title) and the destination (room for the whole
  `.<name>.tmp.mkv`) must clear that reserve before muxing.

## 1. Provenance and scope

- Identify the **primary**: the file already in the library whose video is
  authoritative. State which file that is.
- Inventory the **secondaries**: path, container, duration, start point,
  stream list with language tags, channel layout, sample rate, bit depth,
  codec, and any known provenance (release, edition, region).
- State explicitly: how many dubs are being added, to which titles, and which
  titles have **no source**. Absence is a reported outcome, not a failure to
  hide — never force a wrong or missing source into place.
- Refuse to proceed on a title whose only candidate is ambiguous between two
  editions. The cost of being wrong is a silently mis-synced library file;
  this is a moment to ask.

**Refusal conditions** — in two groups, by when they can be decided.

*Pre-alignment:* different cut; runtime mismatch after rate correction
beyond a stated tolerance (say ±1 s, stated in the report); a source whose
audio is itself derived from the primary (a re-encode of the same track adds
nothing).

*Post-measurement (§4), after the segment model (§3) and the attribution
check have run:* fewer than the §4 speech-pass agreement threshold of
retained windows inside tolerance, or a median residual above it; a failed
control; a source-internal edit (foot gun 9, "Standing foot guns" —
timecodes reported, merging on explicit request).

A low agreement fraction is not by itself a refusal — a dub whose residual
spread is attributable to the source (§4) is "merged with caveats", not
refused.

## 2. Edition matching (before any alignment)

Strongest to weakest evidence:

1. **Scene-change timestamps** — detect shot boundaries on both, cross-
   correlate. Re-encodes preserve them; different cuts do not.
2. **Runtime** after accounting for known frame-rate families (25 vs 23.976
   ≈ 4.27%).
3. **Chapter count and chapter start times** — a strong, cheap fingerprint.
4. **Frame count at a common rate** and total audio duration.
5. **Stream inventory** (subtitle count, track layout) — supporting only.
6. **Filename, folder, release name** — corroboration, never proof.

Record a per-title verdict: *same edition*, *same film different start
trim*, *same film different rate*, *different cut*, *unknown*. Only the
first three are mergeable — the third only with speed correction.

## 3. Alignment model

Define the offset sign once, in these words, and never flip it mid-job:

> `d(t) = t_primary(event) − t_secondary(event)`. To place the secondary on
> the primary timeline, delay it by `d`. Positive `d` means the secondary
> reaches the same event earlier.

Fit a model in increasing complexity, and only escalate when the data
demands it:

- **Constant offset** — one `d`. The default hypothesis.
- **Constant offset + linear drift / speed error** — fit `d(t) = d0 + k·t`
  robustly; report `k` in ppm. A slope consistent across windows and large
  relative to its confidence interval is a real speed error (hundreds of ppm
  = a bad transfer; tens of thousands = a frame-rate family such as PAL).
- **Piecewise / internal edits** — residuals that cluster into segments with
  different constant offsets, or a segment where no single offset fits.
  Report segment boundaries and magnitudes; do not silently average.

## 4. Measurement protocol

- **Two passes, in this order:**
  - **(a) Envelope pass.** Band-limited energy envelopes or log-mel
    features; normalised cross-correlation per window over a generous lag
    range. Windows: 10–20 s, hop 5 s, 40–80 windows spread across the title.
    Cheap and robust; it maps where the two files agree. Music and effects
    stay aligned even when a dub's dialogue does not, so an envelope-derived
    offset is a lower bound, not a verdict.
  - **(b) Speech pass (decisive).** Band-limit to the speech band
    (e.g. 250–3400 Hz), short analysis frames (~20 ms), an adaptive gate
    against the local noise floor (voice-activity detection), then correlate
    the two speech-activity sequences over ~60 s windows — speech needs a
    longer span than the envelope pass before it decorrelates from itself.
    Dubs are recorded to the same picture, so dialogue must land at the same
    instants; this tests lip-sync directly, where music/FX correlation does
    not. Do not attempt mouth-region analysis on animation — face models are
    unreliable on hand-drawn faces and would produce noise, not a verdict.
  Exclude leading logos, black, and credits-only regions from both passes.
- **Confidence per window:** peak height and peak-to-sidelobe ratio. Keep
  the sharp, unambiguous windows; discard the rest rather than down-weighting
  them into an average.
- **Robust aggregate:** median and MAD of the retained windows — not the
  mean of all windows. Report how many windows agreed within tolerance.
- **Decision thresholds — fixed before measuring, stated in every report:**
  agreement tolerance is **±1 frame** (≈42 ms at 23.976 fps, ≈40 ms at
  25 fps). The fraction is counted on the **speech pass** — the pass that
  tests lip-sync — over no fewer than 20 windows spread across the title
  (a short title with fewer than 20 retained windows after exclusions is a
  re-measure with a wider window set, not a verdict); the
  envelope pass chooses the model (constant / drift) and its agreement is
  reported but never gates. Apply a constant-offset correction when **≥80%
  of retained speech-pass windows** land inside the tolerance *and* the
  median |residual| is ≤ 1 frame; otherwise escalate — never apply a
  single-offset correction or refuse before the segment model (§3) and the
  attribution check (*Attribution by floor*, below) have run; refuse only if
  agreement is still below threshold afterwards; a spread attributable to
  the source is `merged with caveats`, not a refusal (§1).
- **Two references agreeing is how you know a defect is real.** When the new
  track measures late against two reference tracks that agree with each
  other, the defect is in the source, not the measurement; when the two
  references disagree, run the control tie-break before trusting either.
- **Controls, mandatory:**
  - a synthetic shift applied to the secondary (e.g. +500 ms) must be
    recovered with the correct sign and magnitude;
  - a pair known to be cut to the same picture (two existing tracks in the
    primary) must measure ≈ 0 — and **report its spread: median, p90,
    worst**. A control that resolves to ≈ one frame proves the reference is
    picture-locked, calibrates the method's resolution, and gives you the
    floor every later residual is judged against;
  - if either control fails, fix the estimator before touching the real
    file;
  - if the primary has no second track to build the ≈0 control from, build
    the control from the source file's own two tracks, or from the synthetic
    shift plus a second independent estimator. If no comparison control
    exists at all, **say the floor is uncalibrated** and report every
    residual as uncalibrated — never present an uncalibrated residual as a
    source property.
- **Attribution by floor.** The floor bounds *estimator* noise only. Spread
  at the floor ⇒ the dub's own timing is fine — a source property, report
  it. Spread above it is ambiguous — your error, or the dub's own per-scene
  timing: decide by whether residuals move when the estimator or the
  reference changes, not by their magnitude; sharp peaks plus two
  independent references that agree ⇒ source property, report it and keep
  the correction.
- **Disagreement is information.** If music/FX says one thing and speech says
  another, the dub's dialogue was re-timed relative to its own music bed.
  Prefer the speech result for lip-sync and report the conflict.

## 5. Applying the correction

- **Delay/advance:** container-level delay wherever possible, so the audio
  is not re-encoded. Never resample for a constant offset — delay is free,
  resampling is not. A **negative** offset is an *advance*, which no container
  delay can express: advance the secondary instead — trim `|d|` from its head
  or offset its timestamps — and say which you did. Never fake an advance by
  delaying the primary's other tracks.
- **Speed:** declare the method. Pitch-preserving time-stretch for a dub
  that was re-timed; plain resampling when the cause is a frame-rate family
  (note that this changes pitch, which is usually the correct restoration
  for a sped-up transfer). Afterwards **measure pitch** against the source —
  unchanged for a time-stretch, shifted by exactly the resample ratio for a
  rate-family correction; a pitch shift where a stretch was intended means
  the wrong method was used — and re-check duration and channel layout.
- **Segments:** do not cut. If a segment needs a different offset, report
  it; fixing it means editing audio and is a separate, explicitly requested
  job.

## 6. The merge itself

- **Map explicitly.** Video and every existing audio/subtitle/attachment
  stream from the primary by index, plus exactly one new audio stream. Never
  `-map 0` plus `-map 1:a` without counting what that produces. New audio is
  **appended after the existing audio tracks**, never spliced between them.
- **Idempotent by construction.** Write a `merge.json` manifest **outside
  the library** (under `$DISCFORGE_WORK`, one per destination path), with
  each entry keyed by the content hashes of primary and source, listing the
  track added, its offset, its method and its provenance. On re-run, detect
  the existing track and refuse, skip, or explicitly replace — never append.
- **Tag the track.** Language per the source's claim; the track title
  carries the provenance (source hash prefix, edition). Preserve the
  primary's default-track flags; the new track is not default unless asked.
- **Count before placing.** The output must be primary's tracks + 1 audio,
  subtitles unchanged, chapters and attachments intact.
- **Atomic means same-filesystem rename.** Do scratch work in
  `$DISCFORGE_WORK`, but write the replacement as `.<name>.tmp.mkv` **in the
  primary's own directory**, verify it there, then `mv` over. A rename across
  mounts is a copy: a crash mid-move leaves a half file in the library. The
  primary stays untouched until the new file passes.
- **Never re-shape the new track to fit.** Do not downmix, upmix, resample or
  re-encode it except as §5's correction requires. If its channel layout or
  sample rate differs from the primary's other tracks, keep the source's and
  report the difference.

## 7. Verify

**Measurable:**

- **Video:** packet-level hash of the video stream in and out — must be
  identical.
- **Existing streams:** per-stream packet hashes for every original audio
  and subtitle stream — must be identical.
- **New stream:** duration matches the primary's corresponding track after
  the applied correction, to within a stated tolerance (state it in the
  report); channel layout, sample rate, codec, language tag as intended;
  pitch re-checked per §5 after any speed correction; decodes cleanly at
  start, middle and end.
- **Sync:** re-run the alignment measurement **on the muxed output**, not on
  the source. Report median residual offset, fraction of speech-pass windows
  agreeing within the §4 thresholds, worst window, drift slope, and any
  segment where no constant offset fits. Attribute the residual against the
  control's floor (§4) and report the split: confirmed source property,
  confirmed alignment error, or unresolved/ambiguous with the test used.
- **Track inventory:** count and order, default/forced flags, chapters and
  attachments present.

**Not measurable here** — state as limits in the report, next to the
numbers, not as a disclaimer after them:

- whether the track is really the claimed language or variant;
- whether the dub's performance, mix balance, level or channel mapping
  sounds right;
- whether a residual error is audible;
- anything requiring a client or a pair of ears.

## 8. Report and handoff

Per title, one row: primary, source(s) used, edition verdict, model chosen
(constant / drift / speed / segments), applied correction, residual
statistics, windows agreeing, unresolved segments with timecodes, status
(`merged`, `merged with caveats`, `refused: edition mismatch`,
`refused: ambiguous edition`, `refused: runtime mismatch`,
`refused: agreement below threshold`, `refused: control failure`,
`refused: source derived from primary`, `refused: source-internal edit`
(segment timecodes reported; merging available on explicit request),
`no source`).

Then a short **"what to check"** list: the exact timecodes of the worst
windows and any unresolved segment, so review is targeted rather than a full
watch. Plus a plain statement of what was not verified.

**Refusal conditions** run in two passes, as §1 groups them: the
pre-alignment group before any work starts; the post-measurement group only
after §3's segment model and attribution check have run. The report above
records the outcome, including `refused:` rows.
