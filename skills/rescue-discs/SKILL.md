---
name: rescue-discs
description: Recover data from physically damaged, scratched, rotted or unreadable optical discs (DVD, Blu-ray, UHD) — triage and clean, raw-image with ddrescue, speed ladder and flatline proof, report gaps instead of splicing, then decrypt/remux with every track preserved. Use when the user says "rough discs", "damaged disc", "disc won't read", "rescue this disc", "recover the data", "it won't mount", or hands over discs that skip/fail.
---

# Rescue discs

For discs that are physically rough or fail to read/mount. This is not the
post-rip encoding skill — that is `organize-rips`, which starts from a clean
image. Recovery comes first; encoding comes after.

**Standing rules, not trade-offs:**

- **No splicing, no padding, no skipping.** Never join partial reads into a
  "complete" episode and never invent frames. If bytes are missing, the output
  is incomplete and that is reported, not hidden.
- **Every audio and subtitle track is preserved.** A file with fewer tracks
  than the source is a failed job.
- **A disc that the OS cannot mount is not necessarily unreadable.** The UDF
  filesystem header can be damaged while most of the data is intact. Image
  raw first; mount/7z later.
- **Drive paths are unstable.** `/dev/srN` moves across replugs. Always map by
  volume label, never by a cached `sr` number.

## 0. Context: what this container can and cannot do

Run this before touching a disc:

```sh
# labels, if media is present
for n in 0 1 2 3; do
  printf 'sr%s: ' "$n"
  blkid -p /dev/sr$n 2>/dev/null | grep -oE 'LABEL="[^"]*"' || echo '(empty)'
done

# model / firmware / size
for n in 0 1 2 3; do
  printf 'sr%s: ' "$n"
  cat /sys/block/sr$n/device/{vendor,model,rev} 2>/dev/null | tr '\n' ' '
  cat /sys/block/sr$n/size 2>/dev/null
done

# what the privileged sidecar sees
curl -s http://agent-hardware-control-bridge:9000/capabilities
curl -s http://agent-hardware-control-bridge:9000/health
curl -s http://agent-hardware-control-bridge:9000/drives
```

Drives move and get unplugged; enumerate them fresh with the commands above and
pick the drive by label/path, never by a remembered index. The drive list in
`/capabilities` and `/health` is live (at the 2026-12-30 audit it was
`/dev/sr0`, `/dev/sr2`, `/dev/sr3`). If a BD-RE WH16NS60 appears, remember USB
3 reset storms under MakeMKV were seen on it; drive numbers can move on replug.

Device access:

- `open("/dev/srN", O_RDONLY)` **works**; `O_RDWR` is **EPERM** (device cgroup).
- After a container restart `/dev/srN` nodes can be missing while
  `/sys/block/srN` still exists. Recreate them by major/minor:
  `mknod /dev/srN b 11 N` (e.g. `sr0` = `11 0`, `sr2` = `11 2`).
- `/dev/sg*` is not present by default; `mknod` + open is EPERM. Do not rely
  on SCSI generic nodes directly — but see §3b for redirecting MakeMKV's
  `/dev/sgN` opens to `/dev/srN`.
- MakeMKV is installed at `/root/.local/bin/makemkvcon` with libraries in
  `/root/.local/lib` (needs `LD_LIBRARY_PATH=/root/.local/lib`).
- `SG_IO` / `CDROM_SEND_PACKET` through `/dev/srN` works for SCSI commands
  (libaacs used it for AACS auth). `dd`/`ddrescue` read through the same node.
- No loop device and no mount: `losetup` and `mount` are EPERM. Read ISOs with
  `7z`, `libudfread`, `aacsdec`, `ffmpeg` — never by mounting.
- `dmesg` UDF errors (`udf_read_tagged`, `No partition found`) mean the
  filesystem header is damaged. They do **not** mean the image is impossible.

Durable tools:

- `/root/Projects/hk-archive/tools/` — `aacsdec`, `aacsudf`, `bdplaylist`,
  `scsiinq`, sources, plus the weekly HK/keydb snapshot at
  `/mnt/handoff/HKArchive/latest/`.
- `/root/.config/aacs/KEYDB.cfg` and
  `/mnt/handoff/HKArchive/latest/keydb/KEYDB.cfg` — libaacs keys.
- `ddrescue`, `7z`, `ffmpeg`, `ffprobe`, `python3` are on PATH.
- Work under `/mnt/rips/_discwork/` (disk-backed, durable across the session).

## 1. Privileged APIs

Three services matter. They are on the Docker network, not localhost.

### 1.1 agent-hardware-control-bridge — tray, speed, USB reset, read-only SCSI

Base URL: `http://agent-hardware-control-bridge:9000`
Source: `/root/Projects/agent-hardware-control-bridge` (repo `ShadyHippo/agent-hardware-control-bridge`).

Auth: **none**. Every endpoint is tokenless on the trusted internal Docker
network; do not send an `OPTICAL_TOKEN`/`X-Optical-Token` header (there is no
auth field in `/health`). `GET /capabilities` is the live manifest (version,
actions, endpoints, limits); `GET /health` returns `{ok, service, version,
capabilities, drives, pinned}`.

**Drive IDs.** Use a device name (`sr0`, `sr1`, `sr2`, `sr3`) — the route
accepts it. A bare number is an index into the sidecar's discovery order, not
guaranteed to equal `srN`. Examples below use `sr1`; substitute the drive you
mean and confirm with `/drives`.

| Method | Path | Body / query | Returns |
|---|---|---|---|
| GET | `/capabilities` | — | `capabilities/v1` manifest: actions, endpoints, limits, version |
| GET | `/health` | — | `{ok, service, version, capabilities, drives, pinned}` |
| GET | `/drives` | — | `[{device, tray, capacity}]` |
| GET | `/audit` | — | last 500 actions |
| GET | `/drive/{d}` | — | tray + capacity |
| GET | `/drive/{d}/disc` | — | media type, ADIP/media ID, region, CSS |
| GET | `/drive/{d}/identity` | — | vendor, model, firmware, serial |
| GET | `/drive/{d}/health` | — | LOG SENSE counters (often unsupported) |
| GET | `/drive/{d}/profiles` | — | GET CONFIGURATION media profiles |
| GET | `/drive/{d}/speed` | — | current speed |
| POST | `/drive/{d}/speed` | `{"kbps":1385}` or `{"preset":"dvd4x"}` | applied speed |
| POST | `/drive/{d}/speed/probe` | `{"kbps":N}` | whether the drive accepts it |
| POST | `/drive/{d}/open` | — | open tray |
| POST | `/drive/{d}/close` | — | close tray |
| POST | `/drive/{d}/cycle` | `?wait=4&speed=dvd4x` | open, wait, close |
| POST | `/drive/{d}/diag` | — | runs each command once, reports EPERM/status |
| POST | `/drive/{d}/usb/reset` | — | USB reset; device re-enumerates |
| POST | `/drive/{d}/recover` | — | tray cycle + USB reset if needed |
| POST | `/drive/{d}/scsi` | `{"cdb":"12 00 00 00 60 00","len":96}` | `{cdb, sense, len, hex}` |

Speed presets: `max`, `dvd2x`, `dvd4x`, `dvd6x`, `dvd8x`, `bd1x`, `bd2x`,
`bd4x`, `bd6x`. **DVD 1x** is `{"kbps":1385}`; **BD 1x** is `{"kbps":4500}` or
`bd1x`. Some Blu-ray drives reject `SET CD SPEED` for DVD media — use
`/diag` or `/speed/probe`, and prefer the DVD drives for DVD recovery.

SCSI endpoint:

- Only **read-only opcodes** are allowed: `0x00,0x12,0x23,0x25,0x28,0x43,0x46,
  0x4A,0x4D,0x51,0x5A,0xA4,0xA8,0xAC,0xAD,0xBD`.
- `0x28` (READ(10)) is allowed, but the response is hex and capped at 65536
  bytes — **not** an imaging path. Use `dd`/`ddrescue` on `/dev/srN`.
- `0xA3` (SEND KEY) is **not** allowed. For AACS authentication use libaacs on
  `/dev/srN` (read-only fd + `CDROM_SEND_PACKET`), or `aacsudf`/`aacsdec`.
- Useful for `INQUIRY` (`0x12`) and `READ DISC STRUCTURE` (`0xAD`), e.g.:

```sh
curl -s -XPOST http://agent-hardware-control-bridge:9000/drive/sr1/scsi \
  -d '{"cdb":"12 00 00 00 60 00","len":96}'
```

Caveats:

- `/drives` can close or hang if a drive is wedged; `/health` still answers.
  Retry once, then use `/dev/srN` directly.
- `usb/reset` re-enumerates; `/dev/srN` can change. Re-run `blkid -p` and map
  by label.
- Tray moves are refused when another process holds the device (`EBUSY`).
  ARM may be holding it. Do not stop an ARM job the user did not ask to stop.
- A tray that returns `ASC 0x53 0x02 MEDIUM REMOVAL PREVENTED` needs
  `PREVENT ALLOW MEDIUM REMOVAL` first; the sidecar's `open`/`cycle` does this.
- If the sidecar is wedged, do **not** try to restart or redeploy it:
  `agent-hardware-control-bridge` is a privileged container managed only by
  the user, and must never be added to DockerDeploy. Report it to the user and
  fall back to `/dev/srN` safely if appropriate. See §1.3.

### 1.2 ARM — job status and logs

Base URL: `http://automatic-ripping-machine:8080`. At the 2026-12-30 audit
this name did not resolve from the CodeContainer network; if it still does not,
treat ARM as unreachable and report that (do not guess its state or edit its DB).

| Method | Path | Returns |
|---|---|---|
| GET | `/history` | job table |
| GET | `/jobdetail?job_id=N` | `(status\|devpath\|disctype\|label\|errors\|start_time\|stop_time\|title)` |
| POST | `/drive/manual/<id>` | starts a manual job (302/000) |
| GET | `/settings` | HTML; drive cards map mount paths to `drive/manual/<id>` |
| GET | `/listlogs` | log list |
| GET | `/logreader?logfile=<name>&mode=full&offset=0` | log text |
| GET | `/logreader?logfile=<name>&mode=download` | download |

**Drive IDs are not `srN`.** Read `/settings` and match each card's
`Mount Path /dev/srN` to its `drive/manual/<id>`. On this box the mapping has
been `id 1→sr0, 2→sr1, 3→sr3, 4→sr2`; verify every time.

The log reader **requires `mode`**: without it ARM returns
`logfile doesnt pass sanity checks` (HTTP 500) for every log. Use `mode=full`
or `mode=armcat` (`mode=download` for the file).

ARM is for discs it can identify and rip. For a rough disc, do **not** rely on
it: its MakeMKV/HK path fails on damaged or unknown discs, and it may mount the
disc and fail at UDF. Image raw first. Do not stop ARM jobs unless asked.

### 1.3 docker-deploy — run an allowlisted deploy script

docker-deploy is **not needed for disc rescue**; it is listed only so you know
what the allowlist is and why the bridge must never be in it. Do not use it as
part of a rescue.

Base URL: `http://docker-deploy:9000`.

- `GET /scripts` — allowlisted script names; `rejected` names exist but failed
  permission checks. At the 2026-12-30 audit it listed `acnh, codecontainer,
  easyedit, fix-scripts, musicscan, ping` — no bridge script, and that absence
  is intentional. Never ask for or add a bridge script. `GET /capabilities`
  carries the same live list and limits.
- `POST /run/<name>` — run one script. **The name is the only input.** No
  arguments, paths or shell.
- `404` lists the allowlist.
- `codecontainer` recreates **this** container and kills the session. Do not
  call it unless the user asked and the work is finished.

**`agent-hardware-control-bridge` is operator-managed:** it is privileged and
managed only by the user; agents must never restart, recreate, stop or redeploy
it, and DockerDeploy must never have a script for it. Use docker-deploy only for
explicitly allowlisted stacks, never to read a disc.

## 2. Triage the disc

1. **Label and format.** `blkid -p /dev/srN`; `/drive/<d>/disc` gives media
   type/region/CSS. A blank label does not mean a blank disc.
2. **Look at it.** Hold it to a light. Scratches, delamination, rot (bronzing),
   label-side damage, rental stickers. Clean radially with a microfiber cloth
   (centre to edge, never circular). Do not use solvents.
3. **Try another drive.** DVD drives often read a marginal DVD better than the
   BD drives; the BD drives are the only choice for Blu-ray. Try the disc in
   each before concluding.
4. **Check the capacity.** `/sys/block/srN/size` × 512; compare with the
   expected DVD/BD size. A disc that reports a tiny capacity may have a damaged
   lead-in; image raw and see.
5. **Do not trust the mount.** UDF errors at block 512 mean the filesystem
   header is damaged. `ddrescue` can still map the data.

## 3. Image — always raw first

Fast sweep first, then slow retries on what failed. The opening pass runs at
high speed with trimming and scraping disabled, so the readable bulk of a disc
is imaged in minutes instead of an hour (or days):

```sh
mkdir -p /mnt/rips/_discwork
LABEL=CHERNOBYL_DISC1          # from blkid
ISO=/mnt/rips/_discwork/$LABEL.iso
MAP=/mnt/rips/_discwork/$LABEL.log

ddrescue -d -b 2048 --no-trim --no-scrape -r0 /dev/sr1 "$ISO" "$MAP"
```

- `-b 2048` — sector size for DVD/Blu-ray.
- `-d` — direct access (bypass cache where possible).
- `--no-trim --no-scrape -r0` — copying + sweeping only: rescue every readable
  block and map the failures; no dedicated trimming, scraping or retry phases
  yet.
  Do **not** add `--no-sweep` here: sweeping is what reads the non-tried blocks
  the copying passes skipped after read errors (without it a rough disc ends
  with gigabytes still non-tried).
- Keep the map/log. It is the evidence of what was recovered.

### Speed ladder

Start fast, then step down. A healthy disc finishes in the opening sweep;
later passes only touch the failed areas. Set speed with `agent-hardware-control-bridge`:

```sh
curl -s -XPOST http://agent-hardware-control-bridge:9000/drive/sr1/speed -d '{"kbps":5540}'   # DVD 4x
curl -s -XPOST http://agent-hardware-control-bridge:9000/drive/sr1/speed -d '{"preset":"bd4x"}' # BD 4x
```

Run passes at:

1. **4× sweep** (or drive max) — opening fast sweep with
   `--no-trim --no-scrape -r0`. Skip to 2× if the disc is visibly
   delaminated/rotted or the drive vibrates.
2. **4× retry** — default trim/sweep/scrape pass over the failed areas only,
   with `-r1` to retry any bad sectors once at this speed.
3. **2× retry** — `-r1` pass over what remains.
4. **1× retry** — `-r1` pass at the lowest noise/error rate; best for the
   worst areas.

Notes:

- In ddrescue 1.30 `-r n` is the number of **retry passes over bad sectors**
  (default `0`), not a per-sector retry count. Bad sectors marked on a
  previous run are only retried when `-r` is nonzero, so each later ladder
  rung needs `-r1`; avoid `-r3+` on rough discs, since each extra pass
  multiplies runtime.
- Between passes, `ddrescue` reads only the missing areas. Use a different
  drive for another pass if one is marginal; use reverse reads if supported
  (`--reverse`) to approach a bad patch from the other side.

**Flatline proof before giving up:** three consecutive passes at three
different speeds with **zero additional bytes recovered**. Record the map
summary (`ddrescuelog -t "$MAP"`) and the pass log. Only then declare the
remaining area unrecoverable.

Never mount or `7z` the disc first; never copy an incomplete file and call it
done. ddrescue's map is how you merge passes — not by stitching separate
outputs.

## 3b. Before declaring gaps: try MakeMKV directly (CSS "fake bad sectors")

**A CSS-protected DVD will make raw reads look like destroyed media.** Until
the host authenticates CSS, the drive returns READ ERROR (`sense 5 / 0x6F 0x03`)
on scrambled sectors, and `ddrescue`/`READ(10)` marks them `bad-sector`. The
map can look impossibly regular — e.g. alternating 2 KB bad/good sectors over
hundreds of MB, identical addresses at 1×/2×/4× and on two different drives.
7z/ffmpeg on that image then shows zero-filled, corrupt video. That is **not**
surface damage, rot or ARccOS.

MakeMKV authenticates CSS and reads the disc cleanly. Try it before grinding
the ddrescue ladder whenever errors look suspicious, and always before writing
off any data as missing.

### Why MakeMKV cannot see the drives here (and the shim that fixes it)

MakeMKV uses libdriveio, which discovers optical drives through the SCSI
generic nodes `/dev/sgN`, not `/dev/srN`, and opens them `O_RDWR|O_NONBLOCK`.
In this container:

- `open("/dev/srN", O_RDWR)` fails with **EPERM** (device cgroup allows only
  read-only); `O_RDONLY` succeeds.
- `/dev/sgN` nodes are absent from `/dev`; `mknod /dev/sgN c 21 N` succeeds but
  `open()` on them fails with **EPERM**, so creating them does not help.
- `strace -f -e trace=openat,ioctl,open makemkvcon -r info dev:/dev/sr2`
  shows it probing `/dev/sg0` and `/dev/sg2` with `O_RDWR|O_NONBLOCK` (then
  again with `O_RDONLY`). The open fails `ENOENT` when the node is missing, or
  `EPERM` after you `mknod` it; either way MakeMKV ends with
  `MSG:5042 The program can't find any usable optical drives` (and
  `Unknown device - '/dev/sr2'` if you passed that source).
- Also MakeMKV needs its private libs: without
  `LD_LIBRARY_PATH=/root/.local/lib` it dies with
  `error while loading shared libraries: libdriveio.so.0`.

The fix is `/root/Projects/CodeContainer/skills/rescue-discs/makemkv_rdonly_shim.c`,
an `LD_PRELOAD` shim that wraps `open`, `open64`, `openat`, `openat64` via
`dlsym(RTLD_NEXT, …)`:

1. It rewrites any path `/dev/sgN` (one-digit N) to `/dev/srN` **only if
   `/dev/srN` exists** — on this box `sg0` pairs with `sr0` and `sg2` with
   `sr2` (`cat /sys/block/srN/device/scsi_generic/*/dev` confirms; MakeMKV's
   own numbering may differ from `srN`, so check; the same N matched here).
2. It forces the open flags to `O_RDONLY` for `/dev/sr*` (strips `O_ACCMODE`).
   SG_IO ioctls work on a read-only `/dev/srN` fd, including the CSS
   authentication commands MakeMKV sends — so MakeMKV can then discover,
   authenticate and read the disc even though it could never open it RW.

You do **not** need dummy `/dev/sgN` nodes for the shim to work; it rewrites
before the real `openat` syscall. Compile and use it:

```sh
gcc -shared -fPIC -o /tmp/makemkv_shim.so \
  /root/Projects/CodeContainer/skills/rescue-discs/makemkv_rdonly_shim.c -ldl

export LD_LIBRARY_PATH=/root/.local/lib
export LD_PRELOAD=/tmp/makemkv_shim.so

# verify enumeration + list every title (valid on MakeMKV v2.0.0)
makemkvcon -r --minlength=0 info dev:/dev/sr2

mkdir -p /mnt/rips/_discwork/$LABEL.makemkv
makemkvcon -r --minlength=0 mkv dev:/dev/sr2 all \
  /mnt/rips/_discwork/$LABEL.makemkv > /mnt/rips/_discwork/$LABEL.makemkv.log 2>&1
```

Note: `makemkvcon -r list` is **not a valid command** on MakeMKV v2.0.0 — it
prints the startup `DRV:` enumeration and then `Invalid command: list`. Use
`info dev:/dev/srN` instead; the `DRV:0,2,999,1,...` lines show both drives and
their labels.

Keep both `LD_LIBRARY_PATH` and `LD_PRELOAD` exported for **every** MakeMKV
call (`info`, `mkv`, and the startup enumeration); without the shim MakeMKV
sees zero usable drives. If `dev:/dev/srN` still gives "Unknown device", check
the shim is actually loaded (`LD_PRELOAD` is set and the `.so` exists), run
`strace -f -e trace=openat makemkvcon -r info dev:/dev/sr2 2>&1 | grep -E 'sg|sr'`,
and confirm `/dev/srN` exists (recreate missing nodes with
`mknod /dev/srN b 11 N`).

- Use **`dev:/dev/srN`** (the physical disc), not `iso:` — a raw ISO imaged
  without CSS auth already contains zeros/gaps and cannot be repaired.
- `--minlength=0` is required for short extras; the default skips titles
  shorter than 120 s.
- MakeMKV preserves every audio/subtitle stream.
- If ddrescue is holding the drive, `kill -INT` it first (it saves its map;
  keep it as backup), then let MakeMKV use the drive.
- Verify every output (video): `f=file.mkv; rc=0; out=$(ffmpeg -nostdin -v error -err_detect explode -i "$f" -map 0:v:0 -f null - 2>&1) || rc=$?; bad=$(printf '%s\n' "$out" | grep -Ev 'Application provided invalid, non monotonically increasing dts' | grep -v '^$' || true)` — non-zero `rc` or non-empty `bad` is a failure. ffmpeg can exit 0 on decoder errors; the filtered stderr check (`bad`) is the failure test. Harmless non-monotonic DTS lines can appear on DVD rips. This checks only the first video stream; sample-decode audio/subtitles too when that matters.
- Check the MakeMKV log for `MSG:2003`/`Scsi error` messages. If MakeMKV
  genuinely reports read errors, then fall back to the ddrescue ladder.
- **Prefer per-title rips; never stage a Play All duplicate.** `makemkvcon mkv ... all` also rips
  compilation "Play All" titles (often 1.5–6+ GB, duplicating every episode;
  common on TV discs). MakeMKV auto-skips exact duplicate titles
  (`MSG:3027 ... is equal to title #... and was skipped`) but **not**
  Play All/compilations. `all` is fine as a quick rescue pass to rip every
  title; prune play-alls only in dedup after frame-hash proof.
  - Run `info dev:/dev/srN` first; map each title id (`TINFO:<id>` index,
    0-based) to its duration `,9,0`, size `,10,0`, and output name `,27,0`.
    Any title whose duration is roughly the sum of two or more shorter titles
    can be a play-all: a full-season play-all, pair-wise play-alls (two
    episodes, ~42 min), or a compilation of extras/deleted-scene reels. A join
    can trim/repeat up to a couple of seconds, so duration need not match
    exactly. Check every long title, not just the longest. When clearly a
    play-all, omit it from the per-title script; when uncertain, rip it anyway
    and leave it for dedup's frame-hash proof — never skip an unidentified long
    title.
  - `mkv` accepts `all` or **one title id at a time**; a comma-separated list
    prints usage on MakeMKV v2.0.0. To rip only episodes + extras, script one
    invocation per chosen id:
    ```sh
    OUT=/mnt/rips/_discwork/$LABEL.makemkv
    LOG=/mnt/rips/_discwork/$LABEL.titles.log
    mkdir -p "$OUT"; : > "$LOG"
    for id in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19; do
      nice -n 10 ionice -c3 makemkvcon -r --minlength=0 mkv \
        dev:/dev/sr2 "$id" "$OUT" >> "$LOG" 2>&1
      rc=$?
      echo "title id $id rc=$rc" >> "$LOG"
      [ "$rc" -ne 0 ] && break
    done
    ```
    Pick the id list from `info`, excluding every identified play-all/compilation
    title. Each invocation re-scans the disc, so allow startup overhead per title.
  - Run MakeMKV for **one disc at a time**. Two instances scanning both drives
    concurrently can race CSS authentication and log a spurious
    `MSG:2003 ... READ OF SCRAMBLED SECTOR WITHOUT AUTHENTICATION` against
    the *other* drive.

**Diagnostic tip:** `sg_io` READ(10) of a known bad LBA returning the same
0x6F/0x03 sense on both drives while a neighboring LBA returns a valid MPEG
pack header (`00 00 01 BA …`) means “ask a CSS-authenticated ripper” before
“dead disc”.

## 4. Recover and decrypt

### DVD

```sh
mkdir -p /mnt/rips/_discwork/$LABEL.dvd
7z x -o"/mnt/rips/_discwork/$LABEL.dvd" "$ISO"
ffmpeg -f dvdvideo -title 1 -i /mnt/rips/_discwork/$LABEL.dvd \
  -map 0 -c copy "/mnt/rips/_discwork/$LABEL.mkv"
```

List titles with `ffprobe`/`ffmpeg` if there are multiple. Preserve every
audio/subtitle stream (`-map 0`, `-c copy`).

### Blu-ray

```sh
mkdir -p /mnt/rips/_discwork/$LABEL.bd
7z x -o"/mnt/rips/_discwork/$LABEL.bd" "$ISO" \
  -x'!BDMV/STREAM*' -x'!AACS*' -x'!AACS_bd*' -x'!AACS2*'

# libaacs must resolve or aacsdec/aacsudf fail to start:
ldd /root/Projects/hk-archive/tools/aacsdec | grep libaacs
/root/Projects/hk-archive/tools/aacsdec "$ISO" \
  /root/.config/aacs/KEYDB.cfg /mnt/rips/_discwork/$LABEL.bd/BDMV/STREAM

# 800 is only an example: identify the main-feature playlist first
# (bdplaylist <bd-dir> <playlist-id> [keydb] lists its streams/chapters).
ffmpeg -playlist 800 -i "bluray:/mnt/rips/_discwork/$LABEL.bd" \
  -map 0 -c copy "/mnt/rips/_discwork/$LABEL.mkv"
```

`aacsdec` verifies every 6144-byte unit and refuses to write plaintext if AACS
init fails. It needs `libaacs.so.0` (the libaacs runtime); if `ldd` above or a
run reports `libaacs.so.0` missing, provide that library before concluding the
keys are wrong. If the disc is not in the keydb, try the archived keydb at
`/mnt/handoff/HKArchive/latest/keydb/KEYDB.cfg`; if it still fails, the disc
needs a key that is not available — report it, do not fake it. UHD/AACS2 is
harder; `aacsdec` may not cover it; say so.

## 5. Verify and report

- `ddrescuelog -t "$MAP"` — read errors and unread bytes.
- `ffprobe` every output: duration, video, all audio, all subtitles.
- Sample-decode the start, middle and end with the same `-nostdin -err_detect explode` check as §3b
  (`ffmpeg -nostdin -v error -err_detect explode -ss … -t 60 … -map 0:v:0 -f null -`, filtering the
  non-monotonic DTS notice) — a zero exit that hides decoder errors is not a pass. Check audio too where
  relevant.
- Compare track counts with the source; fewer tracks = failed.
- Write `GAPS.txt` at the series/film root: exact missing episode/title, byte
  range if known, and what was tried. Never hide a gap.

Report separately:

- **Measured:** map summary, durations, track counts, decode errors.
- **Inspected:** frames/scenes looked at, if any.
- **Not verifiable:** content that cannot be checked without a player/client.

## 6. Hygiene

- Long runs under `tmux`; `nice -n 10 ionice -c3`; 20-minute updates on jobs
  over an hour.
- Do not stop ARM jobs or other agents' work.
- Keep maps/logs under `/mnt/rips/_discwork/`; do not put intermediates on the
  library.
- Before handoff: `chown -R 99:100 <dir>`, then set modes explicitly — `find <dir> -type d -exec chmod 777 {} +` and `find <dir> -type f -exec chmod 666 {} +`; `chmod -R a+rwX` left media files 777 (executable) on the handoff `shfs` mount.
- If a disc is unrecoverable, say so plainly; a reported gap is a success, a
  silent stitch is a failure.

## 7. Fast checklist

1. `blkid -p` + `/drive/<d>/disc` + look at the disc; clean radially.
2. Map the drive by label; ignore old `sr` numbers. If `/dev/srN` node is
   missing: `mknod /dev/srN b 11 N`.
3. **Try MakeMKV on the raw device via the read-only shim first** (§3b) when
   the disc is CSS or errors look regular/alternating/too clean: build
   `makemkv_shim.so`, `LD_LIBRARY_PATH=/root/.local/lib`,
   `LD_PRELOAD`, `makemkvcon -r --minlength=0 mkv dev:/dev/srN all <dir>`
   (after `mkdir -p <dir>`; `all` is a quick rescue pass and may include
   play-all/compilation titles — identify every long title with dedup's frame
   proof or prefer per-title rips from §3b before staging).
   Auth fixes CSS fake bad sectors; verify decode.
4. Only if MakeMKV fails: fast sweep
   `ddrescue -d -b 2048 --no-trim --no-scrape -r0` at 4× (or max).
5. Retry failures at 4× → 2× → 1× with `-r1`; another drive if needed; reverse if supported.
6. Flatline proof: 3 passes / 3 speeds / zero gain.
7. `ddrescuelog -t`; record gaps.
8. Extract/decrypt (DVD: 7z+ffmpeg; BD: aacsdec+ffmpeg).
9. Verify tracks/duration/decode; write `GAPS.txt`.
10. Fix permissions; hand off; remind to reindex Jellyfin.
