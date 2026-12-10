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
curl -s http://optical-control:9000/health
curl -s http://optical-control:9000/drives
```

Known hardware on this box (verify, do not assume):

| Device | Model | Notes |
|---|---|---|
| `/dev/sr0`, `/dev/sr1` | HL-DT-ST BD-RE WH16NS60 | Blu-ray; USB 3 on `sr1` had reset storms under MakeMKV |
| `/dev/sr2` | hp CDDVDW SN-208DB | DVD; accepts `SET CD SPEED` |
| `/dev/sr3` | MATSHITA DVD-RAM UJ890 | DVD; accepts `SET CD SPEED` |

Device access:

- `open("/dev/srN", O_RDONLY)` **works**; `O_RDWR` is **EPERM** (device cgroup).
- `/dev/sg*` does not exist; `mknod` + open is EPERM. Do not rely on SCSI
  generic nodes.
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

### 1.1 optical-control — tray, speed, USB reset, read-only SCSI

Base URL: `http://optical-control:9000`
Source: `/root/Projects/optical-control` (repo `ShadyHippo/optical-control`).

Auth: if `OPTICAL_TOKEN` is set, send `X-Optical-Token: <token>`; `/health`
reports `"auth": true|false`. With auth off, no header.

**Drive IDs.** Use a device name (`sr0`, `sr1`, `sr2`, `sr3`) — the route
accepts it. A bare number is an index into the sidecar's discovery order, not
guaranteed to equal `srN`. Examples below use `sr1`; substitute the drive you
mean and confirm with `/drives`.

| Method | Path | Body / query | Returns |
|---|---|---|---|
| GET | `/health` | — | `{ok, drives, pinned, auth}` |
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
curl -s -XPOST http://optical-control:9000/drive/sr1/scsi \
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
- If the sidecar is wedged, `GET http://docker-deploy:9000/scripts` and
  `POST /run/optical-control` (if allowed). See §1.3.

### 1.2 ARM — job status and logs

Base URL: `http://automatic-ripping-machine:8080`.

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

### 1.3 docker-deploy — restart a sidecar

Base URL: `http://docker-deploy:9000`.

- `GET /scripts` — allowlisted script names; `rejected` names exist but failed
  permission checks.
- `POST /run/<name>` — run one script. **The name is the only input.** No
  arguments, paths or shell.
- `404` lists the allowlist.
- `codecontainer` recreates **this** container and kills the session. Do not
  call it unless the user asked and the work is finished.

Use it to restart `optical-control` if the sidecar is wedged, never to read a
disc.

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

```sh
LABEL=CHERNOBYL_DISC1          # from blkid
ISO=/mnt/rips/_discwork/$LABEL.iso
MAP=/mnt/rips/_discwork/$LABEL.log

ddrescue -d -b 2048 -r3 /dev/sr1 "$ISO" "$MAP"
```

- `-b 2048` — sector size for DVD/Blu-ray.
- `-d` — direct access (bypass cache where possible).
- `-r3` — retry bad areas three times before giving up.
- Keep the map/log. It is the evidence of what was recovered.

### Speed ladder

Start slow, then widen. Set speed with `optical-control`:

```sh
curl -s -XPOST http://optical-control:9000/drive/sr1/speed -d '{"kbps":1385}'   # DVD 1x
curl -s -XPOST http://optical-control:9000/drive/sr1/speed -d '{"preset":"bd1x"}' # BD 1x
```

Run passes at:

1. **1×** — lowest noise/error rate; best for the worst areas.
2. **2×**
3. **4×**
4. **max**

Between passes, `ddrescue` reads only the missing areas. Use a different drive
for another pass if one is marginal; use reverse reads if supported
(`--reverse`) to approach a bad patch from the other side.

**Flatline proof before giving up:** three consecutive passes at three
different speeds with **zero additional bytes recovered**. Record the map
summary (`ddrescuelog -t "$MAP"`) and the pass log. Only then declare the
remaining area unrecoverable.

Never mount or `7z` the disc first; never copy an incomplete file and call it
done. ddrescue's map is how you merge passes — not by stitching separate
outputs.

## 4. Recover and decrypt

### DVD

```sh
mkdir -p /mnt/rips/_discwork/$LABEL.dvd
7z x -o/mnt/rips/_discwork/$LABEL.dvd "$ISO"
ffmpeg -f dvdvideo -title 1 -i /mnt/rips/_discwork/$LABEL.dvd \
  -map 0 -c copy "/mnt/rips/_discwork/$LABEL.mkv"
```

List titles with `ffprobe`/`ffmpeg` if there are multiple. Preserve every
audio/subtitle stream (`-map 0`, `-c copy`).

### Blu-ray

```sh
mkdir -p /mnt/rips/_discwork/$LABEL.bd
7z x -o/mnt/rips/_discwork/$LABEL.bd "$ISO" \
  -x'!BDMV/STREAM*' -x'!AACS*' -x'!AACS_bd*' -x'!AACS2*'

/root/Projects/hk-archive/tools/aacsdec "$ISO" \
  /root/.config/aacs/KEYDB.cfg /mnt/rips/_discwork/$LABEL.bd/BDMV/STREAM

ffmpeg -playlist 800 -i "bluray:/mnt/rips/_discwork/$LABEL.bd" \
  -map 0 -c copy "/mnt/rips/_discwork/$LABEL.mkv"
```

`aacsdec` verifies every 6144-byte unit and refuses to write plaintext if AACS
init fails. If the disc is not in the keydb, try the archived keydb at
`/mnt/handoff/HKArchive/latest/keydb/KEYDB.cfg`; if it still fails, the disc
needs a key that is not available — report it, do not fake it. UHD/AACS2 is
harder; `aacsdec` may not cover it; say so.

## 5. Verify and report

- `ddrescuelog -t "$MAP"` — read errors and unread bytes.
- `ffprobe` every output: duration, video, all audio, all subtitles.
- Sample-decode the start, middle and end (`ffmpeg -v error -ss … -t 60 … -f null -`).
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
- Before handoff: `chown -R 99:100 <dir>` and `chmod -R a+rwX <dir>`.
- If a disc is unrecoverable, say so plainly; a reported gap is a success, a
  silent stitch is a failure.

## 7. Fast checklist

1. `blkid -p` + `/drive/<d>/disc` + look at the disc; clean radially.
2. Map the drive by label; ignore old `sr` numbers.
3. `ddrescue -d -b 2048 -r3` at 1×.
4. Passes at 2×, 4×, max; another drive if needed; reverse if supported.
5. Flatline proof: 3 passes / 3 speeds / zero gain.
6. `ddrescuelog -t`; record gaps.
7. Extract/decrypt (DVD: 7z+ffmpeg; BD: aacsdec+ffmpeg).
8. Verify tracks/duration/decode; write `GAPS.txt`.
9. Fix permissions; hand off; remind to reindex Jellyfin.
