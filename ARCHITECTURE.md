# Portcullis Smart Cat Flap

## Architecture and Software Design

Status: Proposed  
Target: Raspberry Pi 5, Raspberry Pi CSI camera, Hailo-8L M.2 accelerator, iOS client  
Deployment unit: One Debian package and one systemd-managed application daemon, with its own private local CA and HTTPS listener

## 1. Purpose

Portcullis observes cats approaching and leaving a cat flap, records every detected passage as a video event, and automatically blocks entry when a cat appears to carry prey. Users can inspect events, receive prey alerts, and control the locking policy from an iOS application.

The first software version uses a simulated actuator that logs `LOCK` and `UNLOCK`. A later implementation will replace it with a GPIO actuator without changing the detector, flap-control service, API, or app.

## 2. Required features

- Enable or disable automatic prey-based locking and view its current status.
- Record and browse videos of cats approaching or leaving, including events without prey, with two seconds of pre-detection video.
- Save every inference frame with a detected cat; show its bounding boxes, predicted classes, and confidence scores in event details.
- Support an upside-down camera through a persisted 180° rotation setting.
- Provide username/password login with server-side sessions and user management; every user is an administrator.
- Automatically lock when prey is detected.
- Manually lock, unlock, or clear an automatic prey block from the app/API.
- Prevent storage exhaustion by enforcing age, quota, and free-space retention rules.
- Run camera capture, inference, recording, and control with bounded latency.
- Send an APNs push notification when prey is detected.
- Notify users when low free space causes data deletion, at most once in any seven-day window.
- Abstract flap control behind an interface; initially print `LOCK` or `UNLOCK`, later use GPIO.
- Install and operate on Raspberry Pi OS Lite 64-bit Trixie using a single `.deb` package built by GitHub Actions.
- Require linting, formatting checks, type checking, and automated tests in CI.

## 3. Design principles

1. **Local and autonomous.** Detection, recording, and flap control run on the Pi and do not require internet access. Only remote app access and APNs delivery require a network.
2. **One daemon, explicit internal boundaries.** The first release uses one process to simplify installation and operation, while components use typed Python interfaces, short locks, events, snapshots, and futures.
3. **The flap-control service owns policy and the actuator.** API handlers and inference code never manipulate GPIO directly.
4. **Fresh frames beat complete frame processing.** When inference is slower than the camera, old inference frames are discarded rather than queued.
5. **External work is outside the control path.** Database maintenance, video finalization, API requests, and APNs calls cannot delay lock decisions.
6. **Fail open.** The relay is de-energized and the flap is unlocked at boot, shutdown, process exit, and power loss.
7. **Storage use is bounded.** Retention is part of normal operation, not an optional maintenance task.
8. **Record all cat events.** An event opens when a cat is detected, independently of prey detection, and includes the preceding two seconds from a continuous video ring buffer.

## 4. System context

```mermaid
flowchart LR
    CAT[Cat] --> CAMERA[CSI camera]
    CAMERA --> PI[Portcullis daemon]
    HAILO[Hailo-8L M.2] <--> PI
    PI --> ACTUATOR[Flap actuator]
    ACTUATOR --> FLAP[Cat flap]
    PI --> DISK[(SQLite and media)]
    PI --> APNS[Apple APNs]
    APNS --> APP[iOS app]
    APP <-->|HTTPS| API[API in daemon: local CA TLS]
    API <--> PI
```

The API shown above is hosted inside the daemon and terminates HTTPS itself. On first start it creates a persistent private CA and a certificate for the configured public hostname; clients install and explicitly trust the CA certificate. Detection and control start independently of public connectivity or TLS availability. No Tailscale or VPN is required.

## 5. Selected software stack

### 5.1 Raspberry Pi

| Area | Selection | Notes |
|---|---|---|
| Operating system | Raspberry Pi OS Lite 64-bit, Debian 13 Trixie | Pin the image and validate the complete camera/LiteRT/HailoRT runtime on this release. |
| Language/environment | Trixie system Python 3.13; uv-managed virtual environments | Commit `pyproject.toml` and `uv.lock`; see section 5.3. |
| Camera | Picamera2/libcamera | Native CSI support, multiple streams, encoder integration. |
| Video encoding | Picamera2 encoder | Continuous encoded output into a circular buffer. |
| MP4 muxing | PyAV output or FFmpeg subprocess | No transcoding during normal finalization. |
| Inference | HailoRT with `pyhailort`; `ai-edge-litert` for CPU fallback | Run the Hailo-compiled HEF on a usable Hailo-8L; otherwise run the portable INT8 model on CPU. |
| Model | YOLOv4-tiny, paired CPU INT8 and Hailo HEF artifacts | 416×312 RGB source images; preprocessing follows the declared model tensor contract. Raw heads decoded on CPU. |
| Array/image operations | NumPy; limited OpenCV | Crop, letterbox, colorspace conversion, annotation. |
| HTTP API | FastAPI, Pydantic, Uvicorn | Serves app HTTP/WebSocket requests inside the daemon; internal communication uses Python interfaces and in-memory channels. |
| Database | SQLite in WAL mode | Metadata, detections, commands, settings, users, sessions, APNs device tokens, outbox. |
| HTTPS | Uvicorn TLS with a generated private local CA | HTTPS/WSS directly from the daemon; clients explicitly trust the installed CA certificate. |
| Login | Username/password, Argon2id, server-side sessions | Cookie authentication; no OAuth, bearer API tokens, or JWT login. |
| ORM/migrations | SQLAlchemy and Alembic | Explicit schema migrations during package upgrades. |
| APNs | `httpx[http2]`, PyJWT/cryptography | Direct HTTP/2 connection with token authentication. |
| GPIO | `gpiozero` with `lgpio` | Added when the physical actuator is implemented. |
| Configuration | TOML | Human-readable system configuration. |
| Service management | systemd | Startup, restart, watchdog, logging, shutdown. |
| Logging | Python structured logging to journald | Include event, track, command, and notification IDs. |

Picamera2 supports a main and a lower-resolution stream from the same CSI camera, and provides circular encoded output. See the [Picamera2 manual](https://datasheets.raspberrypi.com/camera/picamera2-manual.pdf) and [CircularOutput2 implementation](https://github.com/raspberrypi/picamera2/blob/main/picamera2/outputs/circularoutput2.py).

### 5.2 iOS application

The native app lives in `ios/` (the Expo app in `app/` stays until the port is verified on devices).

| Area | Selection |
|---|---|
| UI | SwiftUI with `@Observable` models, iOS 18+ |
| API client | `swift-openapi-generator` from `api/openapi.yaml` (build plugin), carried over the device's pinned-CA session |
| Server state | Small query layer in `PortcullisCore/Query` (stale time, foreground refetch, prefix invalidation, polling, one retry) |
| State machines | Pure Swift reducers (`SetupMachine`, `ConnectMachine`, `JoinMachine`) driven by `@Observable` flows |
| Dependency injection | `swift-dependencies` (device layer, clocks, storage, push, UUIDv7 keys) |
| Images / video | Nuke with a pinned-trust data loader / AVPlayer through the loopback media proxy |
| i18n | `Localizable.xcstrings` (dotted keys, `{{name}}` placeholders, native plurals; in-app language switch) |
| Device access | `PortcullisKit/Sources/PortcullisDevice`: CoreBluetooth, Noise, OPAQUE, Keychain trust store, pinned HTTPS/WebSocket, media proxy |
| Tests | Swift Testing (`PortcullisCoreTests`), XCTest for the device layer, `#Preview` |

Every app-to-Pi channel goes through `DeviceServices` and the device's pinned CA. Keychain service names match the Expo module and expo-secure-store values are migrated on first read, so an upgrade with the same bundle identifier keeps paired devices, sessions and preferences. The Pi sends notifications directly to APNs with the native device token. See `ios/README.md`.

### 5.3 Python environments: development and production

The Python project lives in `server/`; run Python development commands from that directory. Use `uv` for dependency resolution, locking, virtual environments, and developer commands. Commit `pyproject.toml`, `uv.lock`, and `.python-version` (Python 3.13); pin the uv version in CI. Package Python dependencies use platform markers where needed. See [uv project layout and lockfiles](https://docs.astral.sh/uv/concepts/projects/layout/) and [virtual environments](https://docs.astral.sh/uv/pip/environments/).

- **Mac/VM development:** `uv sync --locked --group dev` creates `.venv`; use `uv run --locked` for tools and tests. A recorded-file/fake camera and CPU INT8 detector allow development without Picamera2, GPIO, or Hailo hardware. Import hardware adapters lazily. CI validates wheels and model loading for the supported macOS architecture and Linux VM environment.
- **Pi development:** install Picamera2/libcamera and hardware bindings with apt, then use `uv venv --python /usr/bin/python3 --system-site-packages` and `uv sync --locked --group dev`. Use the OS interpreter so native camera bindings match its ABI; do not install into or modify system Python. OS-owned NumPy/camera dependencies must not be shadowed by incompatible locked wheels; validate the combined environment in CI and hardware tests.
- **Production:** GitHub Actions resolves from the same lockfile and builds an arm64 wheelhouse and application wheel. Ship them inside the `.deb`; installation creates a dedicated `/usr/lib/portcullis/venv` using `/usr/bin/python3 -m venv --system-site-packages` and installs the exact exported runtime dependency set offline, without resolving dependencies or downloading from PyPI. Exclude development tools. Declare apt dependencies for `python3`, `python3-venv`, camera libraries, and any OS-owned Python dependencies omitted from the wheelhouse. The release manifest records both apt and Python versions.
- systemd invokes `/usr/lib/portcullis/venv/bin/python -m portcullis` directly. The service account cannot modify code or its environment. Upgrades rebuild the environment from packaged artifacts while the daemon is stopped; do not copy a developer venv or run `uv sync` at service startup. Environment creation failures abort the upgrade/start instead of running a mixed dependency set.
- Pin and test compatible HailoRT/`pyhailort`, `ai-edge-litert`, and Python ABI builds on Trixie arm64. CPU fallback handles an unavailable accelerator, not a missing LiteRT installation. Runtime/import incompatibility blocks release. See [Raspberry Pi OS documentation](https://www.raspberrypi.com/documentation/computers/os.html).

## 6. Runtime architecture

The daemon contains several long-running components but only one process. FastAPI/Uvicorn serves external HTTPS/WebSocket requests directly using its generated local CA certificate. Internal calls use Python interfaces; there is no internal HTTP, message bus, or general queue protocol. A self-contained, thread-safe `FlapControl` service owns logical control state and one internal flap worker owns the hardware adapter. There is no separate controller thread or asyncio controller task.

```mermaid
flowchart TD
    CAM[Camera source] -->|main encoded stream| RING[Circular video buffer]
    CAM -->|low-resolution frames| LATEST[Latest-frame slot]
    LATEST --> INF[Inference, tracking and temporal voting thread]
    INF -->|observe| FLAP[FlapControl: policy and live state]
    FLAP -->|desired state and wakeup| WORK[Flap worker: deadlines, sensors and movement]
    WORK --> ACT[Private hardware adapter]
    INF -->|encounter events and positive frames| REC[Event recorder]
    RING --> REC
    REC --> DBW[Event writer thread]
    REC --> MEDIA[(Media filesystem)]
    FLAP -->|idempotency-key state| KEYS[Command-key writer thread]
    API[FastAPI] -->|control methods and snapshots| FLAP
    API -->|read workers| DB[(SQLite)]
    API -->|short mutations| DB
    KEYS --> DB
    API -->|media service and leases| MEDIA
    DBW --> DB
    DB --> PUSH[APNs outbox task]
    PUSH -->|outbox updates| DB
    PUSH --> APNS[APNs]
```

### 6.1 Concurrency model

| Component | Execution and ownership |
|---|---|
| API, WebSockets, APNs, supervision | Main `asyncio` loop; exactly one embedded Uvicorn worker. Blocking reads and filesystem work use bounded background workers. |
| Camera and recording | Picamera2/native background execution plus recording/finalization workers. Camera callbacks only publish a valid frame reference or copy and return. |
| Inference and tracking | One dedicated thread owns the detector, tracker, and temporal voting. Processes the newest waiting frame and calls `FlapControl.observe()` directly. |
| Live view | No thread of its own. Each viewer WebSocket task holds one packet-hub subscription, woken by one coalesced `call_soon_threadsafe` per batch of packets, and sends the access units unchanged; no transcoding, no remuxing and no subprocess. |
| Flap control | Thread-safe service owns boot-scoped policy, overrides, command lifecycle, and immutable status snapshots. One internal worker owns the relay. |
| Database writes | Event persistence runs on the single `EventWriteService` thread behind a bounded queue. Post-admission command-key state runs on one bounded writer thread in `CommandKeyRepository`, so the control path never waits for SQLite. All other mutations are short transactions on request or background threads, serialised by SQLite's WAL write lock and `busy_timeout`. Authenticated-session `last_seen_at` updates are throttled to one per minute, and the connection pool is sized to the request worker limit. There is no general-purpose writer executor. |

- Short locks protect shared flap state. Public methods update or inspect that state and set a `threading.Event` to wake the flap worker. No database I/O, movement, logging I/O, or waiting for futures occurs while holding the state lock. Hardware is accessed only by the flap worker.
- The flap worker wakes on changes or the next monotonic deadline and reevaluates the latest in-memory policy. It clears the wakeup before inspecting shared state so concurrent updates remain visible in the state or leave another wakeup pending. There is no command or movement backlog.
- Inference updates live vision policy synchronously with bounded in-memory work; it never waits for movement or persistence. Temporal voting runs before this call. Confirmed prey is retained in flap state until policy clears it. Freshness and continuous usable absence evidence are explicit; a camera gap cannot advance a clear timer. Recording receives encounter boundaries separately; recorder overload reports gaps without losing the live prey decision.
- Control commands and policy never access SQLite. Command polling, idempotency bindings, overrides, prey blocks, emergency-stop state, and revisions are scoped to the current boot ID and disappear on restart.
- Most API reads bypass flap control: event lists and metadata use separate read connections/sessions in bounded workers. SQLite remains in WAL mode. Current relay output, active policy, and command progress come from `FlapControl.snapshot()`. Media reads go through the storage service and its streaming leases.
- Thread-to-loop notifications use `loop.call_soon_threadsafe()` with one coalesced wakeup for latest-state delivery. The loop owns its asyncio objects and per-client replaceable snapshots; threads never mutate asyncio futures or events directly. Bound outstanding request futures and worker submissions as well as stored data.
- APNs delivery is asynchronous and rate/concurrency limited; it has no special scheduler priority. FFmpeg remuxing uses bounded subprocesses outside inference and flap execution. Validate latency under API, streaming, CPU, and recording load: separate threads still share process resources and do not provide hard real-time guarantees.

Initial resource bounds:

| Resource | Capacity | Saturation behavior |
|---|---:|---|
| Waiting inference frame | 1 | Replace with newest; release the replaced buffer. |
| Boot-scoped control commands | 100,000 | Preserve same-boot idempotency and reject new ordinary commands with `503` at the cap. Restart clears the collection. |
| Active actuator movement | 1 | Reevaluate latest desired state; never enqueue a series of movements. |
| Emergency stop | 1 independent latch with epoch | Repeated trips coalesce and immediately request de-energization. |
| Concurrent database transactions | API worker limit (`api.worker_threads`) and the connection pool (`pool_size` + `max_overflow`) | Further callers wait up to the pool timeout, then the request fails with `503`; apply section 6.2 degradation. Event and command-key writers have their own bounded queues. |
| Recorder encounter events | 64, metadata only | Report partial/unavailable recording and reconcile with current encounter state; never block inference. |
| Positive detection frames awaiting storage | 64 frames, at most 32 MB total | Report missing-frame count/interval and mark event partial; never block inference. |
| Live view | 4 viewers (one socket per session), one packet-hub subscription of about 1.5 s of packets per viewer, frames at most `max_lag_seconds` (1.5 s) old when sent and at most 0.5 s of unacknowledged video per viewer | Close new viewers with `1013` (`LIVE_VIEW_BUSY`); a newer socket of the same session replaces the older; drop-and-resync at the next keyframe for a slow viewer or a stale frame; close a viewer that cannot take a frame within 5 s; never block the encoder callback. |
| Live WebSocket updates | 1 per client | Replace stale state with newest complete state; cap connected clients and disconnect slow clients as needed. |

Auxiliary worker submissions and API/streaming concurrency also have explicit configured limits; exceeding request admission returns `503`. No unbounded retry tasks or executor submissions are allowed. Worker threads share one small lifecycle base (`portcullis.worker.Worker`); there is no custom message/reply framework.

### 6.2 Boot-scoped control state

- Control commands are admitted synchronously under the service lock and applied to in-memory policy before returning `202`. SQLite health cannot delay locking, unlocking, or emergency de-energization.
- UUIDv7 idempotency keys are scoped to the authenticated user and current boot. An identical retry during the same boot resolves to the existing result; reuse with a different payload returns `409`. A retry after restart is a new command because the new boot ID defines a new control epoch.
- The latest admitted manual override wins, subject to safety precedence. Commands displaced before completion are `CANCELLED` with reason `superseded`. Clients may supply `expectedRevision` and `expectedBootId`; stale boot IDs or revisions return `409`.
- A daemon restart discards commands, overrides, prey blocks, suppression, emergency-stop state, timers, and idempotency bindings. Startup de-energizes the relay and publishes `UNLOCKED`; no controller reconciliation or recovery reset exists.
- Database degradation can suspend recording and other durable mutations, but does not change the in-memory controller contract.

## 7. Camera, inference, and recording

### 7.1 Camera configuration

Use a single Picamera2 video configuration with two ISP outputs:

- `main`: 864×648 YUV420, encoded as H.264 for event video.
  - The Pi 5 has no hardware H.264 encoder: use Picamera2's libav (x264) software encoder there and the V4L2 hardware encoder on earlier boards. Request a keyframe at least once per second (`iperiod` = frame rate) with repeated SPS/PPS. Run the software encoder with one thread: Picamera2 forces FFmpeg's frame threading, which adds one frame of delay per extra x264 thread.
  - The encoder callback publishes each access unit to a `PacketHub` (bounded, non-blocking fan-out with a one-GOP cache). The recording pre-roll ring and each live viewer are independent subscribers; a slow subscriber drops and resynchronizes at a keyframe and never stalls the encoder or `lores` capture. An encoder failure is recorded and reported in vision health, but never stops inference.
- `lores`: 416×312 `BGR888` (Picamera2's name for R, G, B byte order) for YOLOv4-tiny inference. This is the picture area of a 4:3 frame inside the model's 416×416 input, so preprocessing only pads. Respect plane layout and row stride; discard allocator padding rather than treating it as image pixels.
- Camera rate: nominally 25–30 frames per second.
- Inference rate: configurable, initially 10–15 frames per second.
- Required pre-roll: two seconds before the capture timestamp of the first positive cat frame. Keep a bounded encoded ring continuously, including while idle; size its time capacity for two seconds plus up to one second of keyframe lookback and a bounded one-second detection/recorder handoff allowance (initially four seconds, at most 16 MB).
- Post-event recording: initially 8 seconds after the last tracked cat disappears.

The 416×312 RGB image is the source fed into detector preprocessing. Crop the configured approach region and letterbox/quantize to the tensor shape, dtype, scale, and zero point declared by the model manifest. YOLOv4-tiny commonly requires stride-aligned tensor dimensions; validate the exported graph and do not force the source size onto a model with a different contract. Record the exact transform so boxes map back to the source frame and video.

`camera.tuning_file` (config only, optional) selects a libcamera tuning file by name or absolute path; the NoIR IMX219-160IR in the enclosure needs `imx219_noir.json`, since the stock tuning gives colour casts without an IR-cut filter. Unset keeps libcamera's default for the sensor. A missing file makes the CSI camera unavailable (degraded hardware state), never a silent fallback to the default tuning.

`camera.vflip` is a persisted boolean exposed in settings. Apply both horizontal and vertical camera flips to rotate both streams together; replay sources apply the equivalent transform. All regions and displayed boxes use the upright coordinate system. Changing orientation safely closes the current segment, resets tracking, reconfigures both streams, and clears/reprimes the ring; report the interruption and shortened pre-roll. Save orientation/transform metadata per frame so historical overlays remain correct.

### 7.2 Model contract

The first model is YOLOv4-tiny with two version-matched artifacts: a portable fully INT8 quantized model and a Hailo-compiled HEF. Its classes are the labels of the existing training dataset, in this order:

| Classes | Box | Meaning |
|---|---|---|
| `cat_with_mouse`, `cat_with_worm`, `cat_without_prey` | Whole cat | A cat; it begins and maintains every passage event. |
| `catface_with_mouse`, `catface_with_worm`, `catface_without_prey` | Cat face | Supporting evidence; a face alone does not open an event. |

The `*_with_mouse` and `*_with_worm` classes are prey evidence. The box surrounds the cat or its face, not the prey itself. The application associates prey evidence with the cat it belongs to: a whole-cat box of a prey class is its own evidence, and a face box of a prey class is associated with the nearest active cat track. The model should export raw detection heads. Bounding-box decoding and non-maximum suppression run on the Pi CPU so they remain explicit, testable application logic outside the Hailo graph.

The model artifact is accepted for release only if:

- It is fully integer-quantized using representative installation footage.
- The Hailo Dataflow Compiler produces an HEF whose network and output virtual streams match the documented model contract.
- Its post-conversion validation metrics meet the release threshold.
- Its capture-to-decision latency fits the installation's remaining lock budget in section 13.3; enabling physical automation additionally requires measured actuator confirmation within that budget.

Use HailoRT through its supported `pyhailort` API to enumerate the PCIe device, configure the HEF, and run input/output virtual streams. Use `ai_edge_litert.interpreter.Interpreter` only for the CPU `.tflite` fallback; do not depend on TensorFlow or `tflite-runtime`. Keep the HEF, CPU model, labels, and preprocessing/output tensor contract together in the manifest.

With `backend = "auto"`, probe Hailo-8L availability and attempt device enumeration, HEF configuration, virtual-stream allocation, and a warm-up invocation. Only select the Hailo backend when all succeed. If the device or runtime is absent/unusable, construct a fresh LiteRT interpreter with the portable INT8 model. Never attempt to execute an HEF on CPU. `backend = "cpu"` provides deterministic local testing on a Mac or VM.

On accelerator loss, invalidate stale observations and switch to a newly warmed CPU interpreter; report the backend and fallback reason. CPU operation may have lower FPS. Automatic control requires the same freshness/deadline checks on either backend; if CPU cannot meet them, inhibit new vision-driven movement and report degraded status while preserving stop, existing blocks, manual control, and recording where possible. Reprobe hardware with bounded backoff. Release tests compare both artifacts' decoded predictions and verify HailoRT compatibility on a real Pi/Hailo-8L.

The detector is replaceable through this interface:

```python
class Detector(Protocol):
    def detect(self, frame: NDArray, captured_at: float) -> list[Detection]: ...
```

### 7.3 Tracking and temporal aggregation

The initial tracker can use intersection-over-union, centroid distance, and bounding-box growth. A heavier appearance tracker is unnecessary until recordings demonstrate multiple-cat ambiguity.

A single frame must not cause a lock. Initial configurable policy:

- Declare prey when at least 3 of the most recent 5 usable observations for a track contain associated prey above the confidence threshold. Votes must be captured within `prey_vote_max_age_ms` (initially 500 ms) of the newest observation, whose capture age must not exceed `max_observation_age_ms` (initially 150 ms). Drop older votes; clear unconfirmed voting history after an unusable observation, a capture gap over `max_observation_gap_ms` (initially 250 ms), camera reconfiguration, or backend change. This does not clear an already confirmed prey finding or block.
- Evaluate the encounter's decision deadline from section 13.3 before authorizing a vision-driven lock. Continue detection, recording, and alerting after a missed deadline, but suppress new automatic locking for that encounter until fresh five-second absence evidence ends it. Tracker ID changes must not restart the deadline.
- Create at most one logical prey alert per event per device (section 12).
- Retain every processed inference frame containing at least one whole-cat detection above the configured cat threshold, with all post-NMS detections from that frame, even if temporal prey voting fails. Also select the best prey frame by confidence and image quality.

Thresholds are configuration, not constants in the model adapter.

### 7.4 Event lifecycle

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Observing: cat detected
    Observing --> Recording: event opened and pre-roll flushed
    Recording --> PreyDetected: temporal prey rule passes
    Recording --> Finalizing: cat absent for post-roll interval
    PreyDetected --> Finalizing: cat absent and post-roll complete
    Finalizing --> Idle: media and metadata committed
```

An event opens for any detected cat. Prey is an attribute and possible state transition within the event; it is not the recording trigger. `PreyDetected` in this diagram denotes a prey decision, not physical lock confirmation; monitor-only and manual-unlock modes can leave the flap unlocked. Recording and flap-control state remain independent; resetting a block never erases the prey finding. The diagram describes one event instance; other event instances can open while it finalizes.

Persist an event row at opening, before prey is known. `prey_detected` is `null` until analysis can establish a result, becomes `true` immediately on a confirmed prey decision, and becomes `false` only after a complete event closes without one; partial or unavailable events retain `null` unless a positive decision was made. One logical event may contain several video segments. Rotate segments after 60 seconds or before reaching 64 MB, whichever occurs first; rotation does not reset tracks, prey decisions, or notification identity. Finalization is asynchronous and cannot prevent a new event from opening. If recording is suspended, continue the logical event with `recording_status = partial` or `unavailable` and record gaps when persistence permits.

Event times come from the monotonic capture clock, never from differences between wall-clock readings. Each event fixes one monotonic-to-UTC offset when it opens, and its start, end, detection frames, video segments and gaps are all stored as capture time plus that offset, so a clock step cannot change a duration or reorder anything within the event. A Pi may record before NTP synchronization: if the wall clock has moved by at least one second from the event's offset by the time it closes (judged from the last processed frame), the whole event is moved to the newer clock in one transaction and keeps its original media directory (`media_day`). While open, and permanently if it closes or the process dies before the clock is corrected, an event keeps the times of the clock it opened on. Ordering between events follows the stored wall-clock times and is only as good as the clock each was recorded under.

### 7.5 Media format

Each finalized event directory contains:

```text
/var/lib/portcullis/media/YYYY/MM/DD/<event-id>/
    segment-000001.mp4
    segment-000002.mp4   # only for longer events
    thumbnail.jpg
    best-frame.jpg       # optional; normally present for prey events
    frames/<frame-id>.png # each positive cat inference frame, without overlays
```

Saved detection images are lossless copies of the exact 416×312 RGB source frames used by inference, before crop/letterbox; save capture timestamps, all predicted classes/confidences/boxes, track IDs, model version, and preprocessing transforms. “All frames with cats detected” means every positive frame actually processed by inference, not camera frames skipped by the latest-frame policy. One image per source frame is sufficient when several cats are detected. Event details provide a chronological gallery with toggleable overlays and a video-time reference.

Copy positive frames into a bounded persistence queue (initially 64 frames, total at most 32 MB), written outside inference. On saturation or disk/persistence failure, record a missing-frame count and interval, mark the event partial, and expose the loss; never silently sample positives or block flap control. Saved frames count toward quota and follow the same retention, pinning, and streaming-lease rules as videos. The existing 16 MB finalization allowance also bounds outstanding still-image writes; reserve bytes before admission.

Store encoded packets in the circular buffer, not decoded RGB frames. On event opening, flush from a keyframe at or before first-cat capture time minus two seconds, then continue live packets without duplication. The clip may include up to one extra second for keyframe alignment. Record actual pre-roll and any shortfall after startup, rotation, overflow, or excessive detection latency. Finalization should remux rather than transcode whenever possible. Start segments at decodable keyframes; configure a maximum one-second keyframe interval. If a keyframe is unavailable before the size cap, stop writing and report a gap until a decodable segment can start. Use fragmented MP4 for bounded incremental writes and recoverable completed fragments.

Allow one active segment and one segment awaiting finalization. Suspend recording if finalization cannot keep up. Reserve 128 MB for these two files plus 16 MB of bounded finalization/thumbnail overhead. Count partial and temporary files toward usage. Completed segments of a still-open event are eligible for retention; active/finalizing segments, pinned media, and streaming leases are protected by section 11.

Saved images, video, and their detail metadata remain subject to section 11.2 retention; expose pruning separately from failure to capture/store a frame.

## 8. Control and actuator design

### 8.1 Independent state dimensions

Do not model control as a single boolean. The `FlapControl` service owns:

```text
automation_mode: AUTOMATIC | MONITOR_ONLY
manual_override: NONE | FORCE_LOCK | FORCE_UNLOCK
override_expires_at: UTC timestamp or none
emergency_stop_latched: bool
prey_block: event ID or none
physical_state: UNKNOWN | UNLOCKED | LOCKING | LOCKED | UNLOCKING | FAULT
```

`MONITOR_ONLY` means detection, video, and notifications continue, but vision cannot command a lock. Manual commands remain available.

### 8.2 Command precedence

Highest priority first:

1. Hardware fault or emergency stop (de-energize, which unlocks the flap).
2. Obstruction protection.
3. Manual override.
4. Active automatic prey block when automation is enabled.
5. Normal unlocked state.

Manual operations mean “perform this as soon as mechanically safe,” not “bypass actuator safety.”

### 8.3 Commands

Every API command has:

- A unique command ID/idempotency key.
- Ordinary control keys follow the boot-scoped UUIDv7 retry contract in section 6.2; emergency stop always trips/coalesces its in-memory latch.
- Requesting user/device identity.
- Creation and optional expiration timestamps.
- Requested operation and reason.
- Lifecycle: `PENDING`, `WAITING_FOR_CLEAR`, `ACTUATING`, `CONFIRMED`, `FAILED`, `CANCELLED`, or `EXPIRED`.

Lock/unlock defaults to a 15-minute override; callers may request 1–86,400 seconds or explicitly request an indefinite override. The duration begins at in-memory admission and is distinct from movement start deadline (30 seconds after admission by default; expire if movement has not begun). Use monotonic timers while running. Every override ends on restart.

Every manual override carries its originating boot-scoped command ID. Admission installs a pending override; it becomes established when the actuator reports the requested relay output. A command becoming `CANCELLED`, `EXPIRED`, or `FAILED` removes its override only if it still owns the current override; it cannot remove a newer command's override. Superseded overrides are never restored.

The movement-start deadline applies only until movement begins or the target is reported. Override duration applies throughout. Removing an override reevaluates the remaining policy and normally de-energizes the relay. Reboot discards the override and unlocks regardless of its prior duration or status.

An automatic prey block clears after five continuous seconds of fresh usable observations with no cat in the approach region. Camera failure, unusable frames, or a process restart do not count as absence. Recording post-roll is independent of this timer.

When clearing an automatic prey block, suppress prey decisions for the current encounter until the same five-second clear interval has elapsed, including tracker ID changes. A restart clears both the block and suppression. Clearing an override does not clear an emergency stop.

### 8.4 Flap-control and hardware interfaces

Both API handlers and inference use the self-contained service. Authentication stays in the API; authorized identity accompanies each manual command. Policy mutations use this interface even when they do not immediately move the flap.

```python
class FlapControl(Protocol):
    def snapshot(self) -> ControlSnapshot: ...
    def submit(self, command: ControlCommand) -> AdmissionResult: ...
    def observe(self, observation: VisionObservation) -> None: ...
    def emergency_stop(self, principal: Principal) -> StopReceipt: ...
```

`submit()` returns synchronously once admission has updated in-memory policy; physical completion is reported later through the command's status. Rejections raise typed `AdmissionError` subclasses (`IdempotencyConflict`, `RevisionConflict`, `KeyFromFuture`, `KeyExpired`, `ControlUnavailable`) that the API maps to `409`, `409`, `422`, `410` and `503`. `ControlCommand` carries identity, idempotency key, operation, duration, and optional expected revision and boot ID. `VisionObservation` carries encounter identity, capture time, usability, presence, and temporal prey evidence. Immutable snapshots include the boot-scoped control revision, policy, relay state, and current command progress.

The hardware adapter is private to the flap worker and contains no override or prey policy. Its synchronous interface advances movement without blocking for the full travel time:

```python
class FlapActuator(Protocol):
    def begin(self, target: Position, movement_id: UUID,
              interlock: StopInterlock, expected_epoch: int) -> None: ...
    def poll(self) -> MovementProgress: ...
    def stop(self) -> ActuatorResult: ...
    def read_state(self) -> PhysicalState: ...
```

`begin()` sets the requested relay output and returns promptly; `poll()` reports the output state. Adapter errors and worker exit de-energize in a `finally` path. Because this mechanism is fail-open, `stop()` means a known `UNLOCKED` relay state. This is commanded relay state, not proof that an obstructed or broken flap physically moved.

The API calls `emergency_stop()` immediately after authentication. It trips an independent thread-safe latch/event with a monotonically increasing interlock epoch, then wakes the worker. Serialize the final output-enable check with latch trips using a separate short interlock lock. The adapter rejects an old epoch or a latched stop; public callers never touch GPIO. The worker observes the latch and de-energizes.

Target at most 50 ms from the locally accepted stop signal to de-energization; choose and verify worker polling intervals and adapter call bounds within that budget. The GPIO adapter should provide an independent watchdog/cutoff for a stalled daemon. An explicit reset clears the boot-scoped latch and enters `MONITOR_ONLY`; restart also clears it while remaining physically unlocked.

The logging adapter implements the same synchronous interface: `begin()` checks the interlock and logs `LOCK` or `UNLOCK`; `poll()` reports simulated confirmation. It also implements idempotent `stop()` and `read_state()`. Keeping policy separate from this private adapter supports unit tests without a separate controller runtime.

The GPIO implementation uses GPIO Zero with the `lgpio` backend and a relay interface rated for the lock load. The relay contacts and an external pull-up or pull-down must guarantee de-energized/unlocked behavior while the GPIO is high-impedance during boot or process exit; do not rely on application initialization for electrical safety. Active-low relay boards require the inactive level to be verified on hardware. Raspberry Pi GPIO is 3.3 V logic and must not drive a relay coil or solenoid directly. See Raspberry Pi's [GPIO usage guidance](https://pip-assets.raspberrypi.com/categories/685-whitepapers-app-notes/documents/RP-006553-WP/A-history-of-GPIO-usage-on-Raspberry-Pi-devices-and-current-best-practices).

## 9. API design

Base path: `/api/v1`. JSON timestamps use integer Unix milliseconds (UTC). IDs are UUIDv7 or another time-sortable unique ID.

### 9.1 Status and settings

```text
GET   /status
GET   /settings
PATCH /settings/automation
PATCH /settings/camera          # {"rotate180": true, "idempotencyKey": "..."}
```

Example automation update:

```json
{
  "enabled": false,
  "idempotencyKey": "01951c4c-..."
}
```

Example complete status response:

```json
{
  "controlBootId": "b587ee23-98ce-4d82-a0be-e7dbe94f1c94",
  "controlRevision": 42,
  "automationMode": "monitor_only",
  "manualOverride": null,
  "overrideExpiresAt": null,
  "emergencyStopLatched": false,
  "persistence": "healthy",
  "recordingStatus": "idle",
  "preyBlock": null,
  "physicalState": "unlocked",
  "activeEventId": null,
  "camera": "online",
  "hailo": "online",
  "storage": {
    "freeBytes": 12884901888,
    "mediaBytes": 4294967296,
    "pressure": "normal"
  },
  "version": "0.1.0"
}
```

### 9.2 Manual control

```text
POST   /control/lock
POST   /control/unlock
DELETE /control/override
POST   /control/prey-block/reset
POST   /control/emergency-stop
POST   /control/emergency-stop/reset
GET    /control/commands/{commandId}
```

Multiple devices may access the same flap. Ordinary control mutations require a UUIDv7 idempotency key and accept optional `expectedRevision` with `expectedBootId` matching the live control revision; conflicts return `409`, invalid/future-dated keys return `422`, and expired keys return `410`. Section 6.2 defines boot-scoped retries and supersession. Emergency stop bypasses these ordinary-admission gates.

Lock/unlock accepts `durationSeconds` (default 900; `null` explicitly means indefinite). Ordinary control requests return `202 Accepted` after in-memory admission; command polling reports relay progress for the current boot. Emergency stop returns its boot-scoped command ID and requests de-energization immediately.

### 9.3 Events and media

```text
GET    /events?cursor=&limit=&prey=&direction=&from=&to=
GET    /events/stats?from=&to=&buckets=
GET    /events/{eventId}
GET    /events/{eventId}/thumbnail
GET    /events/{eventId}/frames?cursor=&limit=
GET    /events/{eventId}/frames/{frameId}
GET    /events/{eventId}/video.m3u8
DELETE /events/{eventId}
WS     /camera/live
```

- Pagination is cursor-based. Event listings are ordered newest first; detection
  frames are ordered oldest first (capture order).
- Event details expose recording status and gaps, but not the recorder's segment rows. The event video endpoint returns an authenticated HLS VOD playlist that presents all retained, ready media as one recording. Its opaque, event-scoped part URLs are an internal playback mechanism; each is authenticated and supports byte ranges. The app plays the one playlist URL and marks unavailable intervals from event-level gap metadata.
- Event details include prediction summaries and a paginated detection-frame gallery. Frame metadata exposes class, confidence, track ID, and normalized `[x, y, width, height]` boxes in the stored upright source image, capture time, video offset/segment if retained, model version, and transform. The app draws overlays on the frame; unavailable images/video are explicitly marked.
- Deleting an event removes metadata, saved detection frames, and videos through the storage component.
- Live view is a WebSocket that carries the encoder's H.264 access units unchanged (`api/live-video-v1.md`): a text stream description, then one binary message per access unit, starting at the cached keyframe so the picture appears at once. The app decodes in hardware (`AVSampleBufferDisplayLayer`) and shows each frame without buffering, for about 200–400 ms of latency on the LAN. HLS was replaced because AVPlayer holds back at least three target durations (3–6 s) and does not catch up after a stall. The socket is admitted like `/live` (cookie, origin, revalidation, revocation closes it). The app acknowledges every frame. A frame older than `live_view.max_lag_seconds` when it would be sent, or any frame while the oldest unacknowledged one is more than 0.5 s old, is skipped and the stream resumes at the next keyframe with a discontinuity flag, so a slow link loses frames instead of falling behind. The acknowledgements are needed because socket buffers and Wi-Fi queues absorb seconds of video while sends keep succeeding (measured: 4–6 s behind on a link at half the stream rate without them, about 0.25 s with them). Viewers are capped (close `1013`); a missing camera, failed encoder or disabled live view closes with `4503` `CAMERA_UNAVAILABLE`. Pings every 2 s while no frames flow let the client detect a dead connection within 3 s.

### 9.4 Devices and live updates

```text
PUT    /devices/{installationId}/apns-token
DELETE /devices/{installationId}
WS     /live
```

WebSocket messages carry complete replaceable state rather than fragile incremental patches. The app falls back to periodic `GET /status` and event-list refreshes after disconnection.

### 9.5 Login and user management

```text
GET    /auth/info               # bootstrap availability + current session or null
POST   /auth/login              # username + password; sets session cookie
POST   /auth/logout             # revokes current session
POST   /auth/change-password    # current + new password
POST   /auth/opaque/login/start   # OPAQUE (RFC 9807): a new phone connects with username + password
POST   /auth/opaque/login/finish  # verifies KE3; optional signOutOtherPhones
POST   /invites                 # session; single-use 24 h invite link token (shown once)
GET    /invites                 # session; outstanding invites, no tokens
DELETE /invites/{inviteId}      # session; revoke
POST   /invites/inspect         # anonymous, rate-limited; inviter + expiry, does not consume
POST   /invites/redeem          # anonymous, rate-limited; creates the account and a session
GET    /users
POST   /users                   # admin creates user; never anonymous
DELETE /users/{userId}
GET    /health                  # anonymous liveness probe, used after Wi-Fi provisioning
GET    /setup/status            # setup ticket or owner session; device identity and claim state
POST   /setup/network-confirm   # setup ticket; commits the Wi-Fi candidate after the phone reached the Pi
POST   /setup/claim             # setup ticket; creates the first admin
POST   /setup/complete          # owner session; acknowledges the app handoff
```

`POST /setup/claim` answers `409` for `USERNAME_TAKEN`, `ALREADY_CLAIMED` and `SETUP_BUSY`, and `401` for an invalid or expired ticket.

All users are admins. Section 15 defines first-user claiming, forced password changes, session restrictions, deletion safeguards, and request authentication. A new person joins through a single-use **invite link** (section 15.2). Creating an account with `POST /users` and sharing its generated initial password still works but is superseded by invites. `GET /auth/info` also returns `deviceId` and `opaqueReady`. Error bodies carry the stable `code` (and `retryable`) at the top level, never inside `detail`; invite and connect codes are `INVITE_UNUSABLE`, `INVITE_LIMIT_REACHED`, `WEAK_PASSWORD`, `INVALID_MESSAGE`, `OPAQUE_FAILED`, `OPAQUE_UNAVAILABLE` and `RATE_LIMITED`.

## 10. Database design

SQLite settings:

```sql
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;
```

For a new database, set `PRAGMA auto_vacuum = INCREMENTAL` before creating any tables. Configure bounded checkpoints and space reclamation as specified in section 11.2; existing databases require a checked migration to change from no auto-vacuum.

Principal tables:

### `events`

- `id`
- `started_at`, `ended_at`
- `direction`
- `prey_detected`, `prey_confidence`
- `prey_alert_created` (durable first-alert fan-out marker, independent of outbox retention)
- `decision`
- `track_summary_json`
- `model_version`
- `status`: `OPEN`, `FINALIZED`, `INTERRUPTED`, or `DELETING`
- `recording_status`: `complete`, `partial`, or `unavailable`
- `pinned` (default false)
- `detail_pruned`, aggregate saved/missing/pruned-frame counts, bounded gap summary
- nullable `media_day`: the media directory's day, when a clock correction moved `started_at` afterwards
- `created_at`

### `media`

- `id`, `event_id`
- `kind`: `video`, `thumbnail`, `best_frame`, or `detection_frame`
- `relative_path`
- `segment_index`, `started_at`, `ended_at`
- `status`: `WRITING`, `FINALIZING`, `READY`, or `INTERRUPTED`
- `size_bytes`
- `duration_ms`
- `created_at`
- `deletion_state`

### `detection_frames`

- Frame: `id`, `event_id`, nullable `media_id`, capture UTC/monotonic timestamps, source dimensions, orientation, preprocessing transform, model version, optional segment/video offset, and image availability.
- Frame detections: an ordered JSON array of predicted class, confidence, normalized source-image bounding box, and optional track ID.
- Index frames by `(event_id, captured_at, id)` for cursor pagination; persist the frame and its detection JSON in one transaction. Retention clears media references/marks gaps or deletes frames when deleting the owning event.
- Event metadata also records actual pre-roll, missing-frame count, and recording gaps.

Controller commands and live policy have no database tables. They exist only in `FlapControl` memory for the current boot and are never restored or replayed.

### `settings`

- `key`
- `value_json`
- `updated_at`

### `devices`

- `installation_id`, `user_id`
- `apns_token`
- `apns_environment`
- `bundle_id`
- `enabled`
- `last_registered_at`
- `last_storage_push_reserved_at` (persist dispatch cooldown even when delivery fails)

### `users`

- `id`, unique normalized `username`, nullable `password_hash` (only while initial setup is pending)
- `must_change_password`, `created_at`, `password_changed_at`
- `opaque_record` (nullable BLOB: a version byte and a libopaque record, created whenever the server sees the plaintext password; NULL until then)
- All accounts have the same administrator privileges; no role hierarchy.

### `invites`

- `id`, `token_hash` (SHA-256 of the token; the token is never stored), `created_by`, `created_at`, `expires_at` (24 h), `consumed_at`, `consumed_by`, `note`. At most ten are outstanding. Deleting a user deletes their unused invites.

### `sessions`

- `id_hash`, `user_id`, `created_at`, `last_seen_at`, `idle_expires_at`, `absolute_expires_at`, `revoked_at`
- `password_change_only`, authentication generation
- The cookie carries a random opaque session ID; store only its hash and server-side state, never a self-contained access token.

### `installation_state` (singleton)

- `bootstrap_claimed` (permanent once the first account is created)
- `idempotency_key_time_floor` (nondecreasing UTC lower bound for admitting previously unseen control keys)
- `last_storage_alert_reserved_at`, `storage_alert_generation`
- Persist the bootstrap latch and rolling notification cooldown across restarts and upgrades.

### `notification_outbox`

- `id`, nullable `event_id`, `installation_id`, `deduplication_key`
- `apns_id`
- `notification_type`, `payload_json`, `expires_at`
- Unique constraint on `(deduplication_key, installation_id, notification_type)`; use event ID for prey and storage-alert generation for cleanup warnings.
- `status`, `attempts`
- `next_attempt_at`
- `last_error`
- `created_at`, `sent_at`

## 11. Storage management

Storage protection combines media age/quota and filesystem free-space limits with the database limits in section 11.2. The recovery reserve in section 11.1 is allocated disk space, separate from the active-media write allowance:

```toml
[storage]
retention_days = 30
max_media_bytes = 20_000_000_000
min_free_bytes = 2_000_000_000
cleanup_interval_seconds = 900
segment_max_seconds = 60
segment_max_bytes = 64_000_000
write_reserve_bytes = 144_000_000
recovery_reserve_bytes = 64_000_000
max_database_bytes = 1_000_000_000
max_wal_bytes = 64_000_000
resume_free_bytes = 2_500_000_000
allow_delete_pinned_under_emergency = false
```

The storage janitor runs:

- At daemon startup.
- At the configured interval.
- Before opening a new event when free space is below a warning threshold.
- Immediately after an `ENOSPC` or quota error.

Deletion order:

1. Oldest unpinned ready media (video segments and detection images) or completed events past `retention_days`, including prey events.
2. Oldest unpinned ready non-prey media/events until quota/free-space targets are satisfied.
3. Oldest unpinned ready prey media/events if quota/free-space targets still cannot be met.
4. Pinned events only if an explicit `allow_delete_pinned_under_emergency` setting permits it.

Never delete:

- The segment currently being written (earlier completed segments of that event remain eligible).
- A media file currently being finalized.
- A file with an active streaming lease, unless emergency policy explicitly allows interruption.

Use high/low watermarks to prevent deletion on every event. For example, start cleanup at 90% of the media quota and delete until usage is below 80%.

Deletion procedure:

1. Mark selected media rows as deleting in a transaction; mark the event `DELETING` only when removing the whole finalized event.
2. Remove its media files.
3. Delete or tombstone those rows in a second transaction. Retain an open event row and mark its missing segments as gaps.
4. Reconcile orphan files and missing files during startup maintenance.

Admission requires at least `min_free_bytes + write_reserve_bytes` free space and enough remaining media quota for the write reserve. Cleanup starts at 90% quota and targets 80%. During recording, a storage worker checks projected free space and total media usage before each write batch (at most 1 MB), including outstanding write reservations; reaching the 2 GB free-space reserve or media quota closes admission and stops active writes immediately. A best-effort close may use only the reserved finalization allowance. An `ENOSPC` stops writes without retrying indefinitely. External disk users can still consume the reserve; treat it as headroom, not a filesystem guarantee.

If safe capacity cannot be recovered, suspend current and new recordings, retain inference and locking, expose `storage.pressure = critical`, and expose the health failure; low-space deletion notifications follow section 12. Resume only below 80% quota and above 2.5 GB free space, after persistence recovers. Report lost footage as gaps. Bound the in-memory video ring to 16 MB and the four-second retention window defined in section 7.1; if the byte limit shortens pre-roll, report the actual duration. Control must not fail merely because video storage is full.

When low free space actually causes deletion of any retained video or detection image, record the reason and reclaimed bytes and request a `storage_cleanup` notification under section 12. Routine age expiry, quota-only cleanup, manual deletion, and unsuccessful cleanup do not trigger this notification.

### 11.1 Recovery when the filesystem is full

Before enabling durable recording, create a service-owned, physically allocated 64 MB reserve file beside the database on its filesystem; a sparse file or an in-memory accounting reservation is insufficient. Verify allocation and report `recovery_reserve_ready`. The reserve is excluded from media quota but included in actual filesystem usage, and must exist before evaluating normal free-space admission. If media is on another filesystem, apply free-space checks to both filesystems; reserve restoration requires sufficient space on the database filesystem.

On `ENOSPC`/`SQLITE_FULL`, stop media writes and pause ordinary writer submissions. A serialized storage-recovery operation may unlink this dedicated reserve file without a preceding database transaction; it contains no user data and its absence is safe to detect after a crash. Use the released headroom to roll back/reopen the writer as needed, checkpoint where possible, and commit small deletion-marker batches before deleting eligible media through the normal procedure. Prioritize recovery transactions over queued nonessential work. Do not bypass pinning, leases, or media deletion bookkeeping. Bound each recovery transaction to a 4 MB page-change budget and never attempt a full-database rewrite with this reserve.

Reconcile an absent reserve on startup before migrations or other writes that need headroom. Recreate and verify it only after cleanup and persistence reconciliation have succeeded; ordinary admission and recording resume only after restoration and their respective watermarks are satisfied. If external writers consume the released space or cleanup cannot make progress, leave persistence degraded and recording suspended, expose `storage_recovery_blocked`, and require administrator intervention. Do not repeatedly allocate/release the reserve or claim guaranteed recovery against competing filesystem writers. If an upgrade migration requires more space than available, abort it while movement remains inhibited.

### 11.2 Metadata retention and database maintenance

The 1 GB database budget covers the main database, WAL, and database maintenance temporary files; it is separate from media quota and the recovery reserve. Track allocated filesystem usage as well as live page counts. Start maintenance at 80%, target below 70%, and stop nonessential metadata admission at 90%, leaving the remainder for bounded control, session revocation, and recovery transactions. Reserve estimated page growth before submitting any write; reject ordinary mutations with `503` if they cannot fit. At the hard budget, degrade persistence under section 6.2 rather than growing indefinitely. Free-space checks apply even when the database is below its own budget.

- Delete expired/revoked sessions in bounded batches after they cease authorizing access, and retain completed/expired/cancelled outbox rows for at most seven days unless their identity is still needed for deduplication. Store a bounded, durable `prey_alert_created` marker on the event so deleting old outbox rows cannot recreate alerts for a long-open event; installation/device cooldown fields remain protected. Cap sessions at 32 per user and 4,096 total, users at 128, registered devices at 512, and outbox rows at 10,000. Reject new account/session/device admission at its cap; outbox overflow exposes lost notification counts and never blocks control. An event's alert marker is committed with its initial fan-out attempt, including any reported recipient loss at capacity.
- Removing an eligible detection image also removes its frame/detection rows once no lease protects them. Retained images keep their metadata; pinned/leased media and its metadata are reclaimed only under their existing policy. Bound open-event detail to 100,000 frame rows and 10,000 segment/tombstone rows per event. Reclaim oldest eligible detail together with its media before admitting more; if all detail is protected, suspend further frame/media persistence and expose losses. Cap detailed recording-gap intervals at 128 per event, coalescing older intervals into aggregate counts and a summarized time span marked as such. Tracks use bounded summaries, not an ever-growing observation list. Logical encounter/notification identity survives this detail pruning.
- Delete expired finalized event metadata and unneeded tombstones in bounded batches; cap event rows at 100,000 and refuse new durable events when no eligible rows can be reclaimed. Continue boot-scoped live control and report unavailable recording. Active users and notification cooldowns are never pruned to make space.
- Release read transactions before streaming media, returning results to the event loop, or awaiting network work. Bound read-transaction lifetime to two seconds and interrupt overdue queries. Keep WAL auto-checkpointing enabled and schedule bounded checkpoint attempts through database maintenance. At 48 MB WAL, pause nonessential writes and drain/cancel readers that prevent progress; complete a bounded `TRUNCATE` checkpoint when a reader gap is available. Enforce the 64 MB WAL cap through write reservations, not `journal_size_limit` alone. If checkpointing cannot progress, degrade persistence rather than expanding the WAL.
- Create new databases with incremental auto-vacuum enabled and run bounded incremental-vacuum batches to return free pages to the filesystem. Introducing it to an existing database requires a separately checked migration with sufficient rewrite space. Bound prune transactions by the same page-change budget as recovery. Do not run unrestricted `VACUUM` or large deletes on the normal writer path; report maintenance lag and account for any migration/rebuild temporary files before starting.

SQLite documents the underlying behavior in [auto-vacuum configuration](https://www.sqlite.org/pragma.html#pragma_auto_vacuum) and [WAL checkpointing and growth](https://www.sqlite.org/wal.html).

## 12. APNs notifications

The Pi communicates directly with APNs over a persistent HTTP/2 TLS connection using Apple provider token authentication. These provider JWTs and APNs device tokens are delivery credentials only; application login uses sessions and does not issue access tokens. Apple documents the required connection and request format in [Establishing a connection to APNs](https://developer.apple.com/documentation/usernotifications/establishing-a-connection-to-apns) and [Sending notification requests to APNs](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns).

Required secrets/configuration:

- APNs `.p8` signing key.
- Apple key ID.
- Apple Team ID.
- App bundle ID (`apns-topic`).
- Sandbox or production environment.

Provider JWTs use ES256 and are cached and rotated within Apple's required validity interval. The `.p8` key is readable only by the service account and is never returned by the API or included in logs.

Example notification:

```json
{
  "aps": {
    "alert": {
      "title": "Prey detected",
      "body": "Possible prey detected. Open Portcullis to check flap status."
    },
    "sound": "default",
    "category": "PREY_DETECTED",
    "thread-id": "catflap"
  },
  "eventId": "01951c4c-...",
  "type": "prey_detected"
}
```

Notification behavior:

- Insert the event on first cat detection without a prey notification. On the first confirmed temporal prey decision, atomically update the event, set `prey_alert_created`, and insert one outbox row per currently enabled device, subject to the explicit capacity/loss policy in section 11.2. Upsert the event in that transaction if its earlier write was delayed. Check the marker before fan-out so outbox pruning cannot create a second alert. Do not wait for video finalization or actuator confirmation.
- Create at most one logical prey alert per event per device using the outbox unique constraint. Segment rotation does not create alerts. Retry the same row and stable notification ID; an ambiguous APNs response can still cause duplicate delivery, so do not promise exactly-once delivery.
- Default wording reports detection only, as in the example. The app fetches live state and distinguishes simulated locking, monitor-only, manual unlock, pending movement, and actuator failure; detection never implies a confirmed physical block.
- Expire alerts 120 seconds after prey confirmation, including time spent waiting for persistence or retries. Mark expired rows without sending them.
- Retry network errors, `429`, and APNs `5xx` with capped exponential backoff.
- Disable a device token after APNs reports it as unregistered.
- Treat sandbox/production token mismatch as a configuration error.
- For actual low-space deletion, atomically reserve one installation-wide `storage_cleanup` alert generation and insert one outbox row per enabled device only if at least seven days have elapsed since the previous reservation. Multiple cleanup batches coalesce. Persist the cooldown and use UTC with a trustworthy clock; do not reset it at restart or roll it back after delivery failure. If the clock moves backwards, suppress until the interval can be established. Do not consume the cooldown when there are no recipients. Include deletion time, reason, and reclaimed bytes; deep-link to storage status.
- Enforce at most one cleanup push submission per device per rolling seven days as well: persist each dispatch reservation before sending, use that as the start of the device cooldown, and do not retry ambiguous or failed cleanup submissions. This favors the requested rate cap over guaranteed delivery; prey alerts retain normal retries. Expire an unsent cleanup alert after 24 hours and set APNs expiration accordingly. APNs controls presentation timing, so the server cap concerns submissions, not exact notification display times. Transaction recovery must never create a second generation for the same cleanup. Device/user deletion cancels their pending deliveries.
- Notification delivery failure never affects flap control.

The push contains an event ID but no externally accessible image URL. The app obtains thumbnails/video from the authenticated Pi API when opened.

## 13. Performance design

### 13.1 Critical latency path

```text
camera exposure
  → low-resolution frame delivery
  → crop/letterbox
  → PCIe transfer and Hailo-8L inference
  → decode/NMS
  → temporal decision
  → flap policy update and worker wakeup
  → lock command
```

Instrument each stage with monotonic timestamps. Report median, p95, and maximum observed latency.

### 13.2 Performance rules

- Keep only the newest waiting inference frame.
- Encode video independently of inference.
- Do not annotate or transcode stored video in the real-time path.
- Preallocate model input arrays and reuse buffers where practical.
- Keep Hailo model input fixed-sized and quantized as required by its HEF contract.
- Persist every admitted positive inference frame and all its post-NMS detections through bounded recorder/writer batches outside the inference thread, alongside the event summary. Keep each frame's detection metadata atomic; batching must not sample or discard positives silently. Saturation follows section 7.5 and exposes missing frames.
- Batch database writes that are not safety-critical.
- Generate one thumbnail and one optional best frame per event.
- Restrict Uvicorn to one worker so the camera, Hailo device, and GPIO are opened once.
- Limit concurrent video streams and FFmpeg subprocesses.
- Live view forwards the recording encoder's packets (no second encode); it is limited to `live_view.max_viewers` concurrent viewers and costs nothing without viewers.
- Use an active cooler on the Pi and operate the Hailo-8L M.2 within its documented thermal limits.

Initial service-level targets, subject to measurement with the installed camera/model:

| Metric | Target |
|---|---:|
| Inference sampling | At least 10 FPS |
| p95 capture-to-observation latency | Under 150 ms |
| p95 observation-to-simulated-command latency | Under 25 ms |
| First approach to confirmed physical lock | Within the calibrated installation budget in section 13.3; required before physical automation |
| API status response on LAN | Under 200 ms |
| Dropped recording frames | Zero during normal operation |
| Recording segment | At most 60 seconds or 64 MB |
| Writer-owned disk allowance | 144 MB for active/finalizing segments and overhead |
| Locally accepted emergency stop to outputs disabled | At most 50 ms; verify on hardware |

### 13.3 Installation deadline and physical-automation gate

Calibrate `approach_to_entry_ms` as a conservative lower bound from the first observable cat presence in the configured approach region to the last point where entry can still be safely blocked. Measure from footage at camera capture cadence, including fast approaches and installation-specific geometry. This is not the time until the detector happens to report a cat. Set `lock_travel_budget_ms` from worst observed successful physical lock-confirmation time under accepted operating conditions, and add `lock_safety_margin_ms` (initially 100 ms). Neither the two-second fault timeout nor simulated confirmation is a substitute for this measurement. Both calibrated fields default to zero (unvalidated).

For an encounter, let `t0` be the first positive approach-frame capture timestamp. Conservatively allow `max_observation_gap_ms` for the unobserved interval before that frame. The latest safe lock-confirmation time is `t0 + approach_to_entry_ms - max_observation_gap_ms - lock_safety_margin_ms`; the decision/movement-start deadline is that time minus `lock_travel_budget_ms`. Evaluate these using the capture clock mapped to the service monotonic clock. Reject nonpositive budgets. Recheck freshness, the deadline, and obstruction immediately before starting movement, including after any wait; do not rebase on inference completion, tracker replacement, or a late positive frame.

Only establish this deadline from continuous fresh observation after the region has been confirmed clear. A gap beyond the configured bound or camera/backend reinitialization makes approach start uncertain; require five seconds of fresh absence before timing another encounter. Calibration must also demonstrate that first-cat detection lag fits the allowed pre-`t0` interval, including false-negative frames; sampling cadence alone does not prove that bound.

Physical automatic locking remains inhibited until the installed camera geometry, sampling cadence, model/backend, and actuator pass supervised tests showing first-approach-to-confirmed-lock latency within this budget under representative fast approaches and sustained API/recording/CPU load. Persist the validated configuration fingerprint; changes to geometry/orientation, model, backend, sampling, or actuator require matching validation before physical automation resumes. Validate CPU fallback separately. Logging mode may exercise configured synthetic budgets but must report that physical timing is unvalidated.

If observations become stale, the start deadline passes, or an obstruction consumes the remaining budget, mark `automatic_lock_missed` with a reason and inhibit a new vision-driven lock for the encounter. Retain any confirmed prey finding/block and already confirmed lock; manual commands, notifications, and recording continue under their existing rules. If an automatic movement misses its confirmation deadline, stop/de-energize, report a timing fault, and require renewed timing validation before further physical automation. Obstruction and emergency stop always retain precedence. Recovery of FPS alone does not grant a fresh deadline for the same encounter.

## 14. Reliability and recovery

### 14.1 Startup

1. Load and validate configuration.
2. Initialize the GPIO adapter by de-energizing the relay before reading or publishing controller state. Hardware contacts and an external resistor already guarantee this unlocked state before software runs.
3. Create a new boot ID and empty in-memory controller in `MONITOR_ONLY` with no override, prey block, suppression, emergency stop, command history, or prior revision.
4. Start `FlapControl`, its worker, and the loopback status API. Manual commands are immediately available and independent of SQLite health.
5. Check database space and recovery-reserve state under section 11.1, open SQLite, and apply packaged migrations only with sufficient headroom. Reconcile interrupted media and run bounded storage cleanup in background workers.
6. Load the model and start the camera and bounded circular buffer. Automatic control may be enabled only using fresh observations from this boot; a cat already present has an unknown approach start.
7. Start APNs delivery and notify systemd readiness once status and supervision are available. Readiness means the daemon is responsive; status separately reports camera, detector, persistence, and relay readiness.

The API reports `starting`, `ready`, `degraded`, or `stopped`; there is no controller recovery state. Graceful shutdown de-energizes the relay before closing other services. An abrupt process or Pi failure also releases the hardware to its electrically defined unlocked state.

### 14.2 Failure policy

| Failure | Behavior |
|---|---|
| API request error | Isolate to request; core continues. |
| APNs/internet unavailable | Queue and retry; core continues. |
| Database busy/full/unavailable | SQLite busy timeout, then section 6.2 degradation; reject ordinary mutations, preserve live autonomous control and emergency stop. |
| Storage critical | Delete eligible segments; suspend active and new recordings at reserve/quota limits; keep detection/control. |
| Camera failure | Enter degraded/fault status and restart the daemon through systemd. |
| Hailo-8L absent or HailoRT failure | Load portable INT8 model using LiteRT CPU; expose fallback reason. If inference is stale/too slow, inhibit new vision-driven movement as in section 7.2. |
| Actuator failure | Enter `FAULT`; do not repeatedly energize hardware. |
| Unhandled critical task/thread failure | Terminate process and let systemd restart the coherent unit. |

Supervise critical thread exits and stalled progress explicitly; an uncaught worker-thread exception must not leave an apparently healthy daemon. Use systemd `Restart=on-failure`, startup rate limits, and watchdog heartbeats based on component progress. Hardware outputs must have a defined safe electrical state when the daemon is stopped or the Pi loses power.

## 15. Security and access

### 15.1 HTTPS

Uvicorn terminates HTTPS directly. On first start it creates a private local CA and a server certificate, storing the CA certificate/key and leaf certificate/key in the restricted persistent TLS directory. The leaf covers the host in `api.public_base_url`, the setup hostname `portcullis-<10hex>.local` (while setup is enabled) and the host's current non-loopback IPv4/IPv6 addresses. It is valid for 90 days and is reissued by the daily renewal check when a name or address is missing or fewer than 30 days remain; the CA survives. The application listens on loopback by default; configure a LAN listener deliberately when the app must reach the Pi (the packaged configuration does). While the installation is unowned and `[setup].listen_lan` is set, it binds all IPv4 addresses so the phone can reach the ticket-protected claim endpoints. Allowed hosts and the leaf's names follow runtime changes: new addresses after a Wi-Fi join and Avahi's host name after a collision.

The CA is not installed as a trusted root on the phone. During BLE setup the app receives the CA certificate over the Noise-encrypted channel (`endpoint.get`) and stores it, with its SPKI hash, the Pi's BLE public key and the hostname, in an app-local Keychain trust store. The native module's `URLSession` trusts only that anchor, for that device, and never re-pins silently: a changed CA or BLE key fails with `DEVICE_IDENTITY_CHANGED`. Private CA and leaf keys never leave the Pi. The listener presents the leaf followed by the CA (`portcullis-chain.crt`), so a phone that has not seen the CA can learn and fingerprint it. The app uses `https://<hostname>.local` and `wss://`, resolved from the hostname and addresses reported over the encrypted BLE channel (`endpoint.get`). Phones that did not pair over BLE obtain the same pin from an invite link or by connecting with an account (section 15.2) and browse `_portcullis._tcp` (TXT `id=<device uuid>`) only for that connect screen; `curl --cacert` remains the way to check the listener by hand. A local CA provides encrypted, authenticated LAN access but is not suitable for arbitrary public clients which cannot be provisioned with the root.

Allow only the configured host. Apply bounded request sizes, connection limits, and login rate limits with per-address and per-account backoff and generic login errors. Authenticate every control, settings, event, media-range, device, and WebSocket endpoint. `GET /auth/info` and `POST /auth/login` allow anonymous access. `POST /users` always requires an unrestricted administrator session. The `/setup` ticket endpoints accept a BLE-issued setup ticket instead of a session. Disable or protect API docs. Auth info returns `{ bootstrapAvailable, session }`, with `session = null` for a missing, expired, revoked, or invalid cookie and no user information exposed. A valid cookie returns only the caller's own session, including password-change requirements. If bootstrap state or session validation is unavailable, return `503` rather than assuming anonymous access or open bootstrap.

### 15.2 First account and users

- The first admin is claimed only over BLE, as specified in [the setup plan](specs/setup/portcullis-setup-plan.md). During a bounded admission window after boot, the phone opens an authenticated BLE setup session, which grants it a setup lease and a short-lived, single-use setup ticket. The HTTP API never issues tickets, and no anonymous HTTP request can claim the installation; reachability on the LAN grants nothing.
- `POST /setup/claim` with the ticket and the owner's username and password checks the ticket, its lease, the current boot and `bootstrap_claimed = false`; inserts the user; sets the permanent latch; and consumes every outstanding ticket and lease, all in one writer transaction. Racing claims have exactly one winner; the others receive `409`. The `201` response returns an unrestricted session and sets its cookie. A lost claim response does not reopen setup; the owner logs in with the chosen password.
- **Invite links** add a new user and give their phone the CA pin without BLE. Any signed-in user creates one (`POST /invites`): 32 random bytes, base64url, stored only as SHA-256, valid 24 hours, single use, at most ten outstanding. The app shares `https://portcullis.sventschui.ch/invite#v=1&d=<deviceId>&h=<host>:<port>&a=<lanIP>:<port>&fp=<sha256 of the CA SPKI, base64url>&t=<token>`; everything is in the fragment, which browsers never send. The invitee's app pins the CA by that fingerprint (`hosting/portcullis.sventschui.ch/` serves the universal-link association and an install page), inspects the invite, then redeems it with a chosen username and password. Redemption is one `BEGIN IMMEDIATE` transaction: the token must be unexpired and unused, the user is created (Argon2id hash and OPAQUE record), the token is consumed and an unrestricted session is issued. Inspect and redeem are rate limited per address and answer unknown, expired, revoked and used tokens identically.
- **Connecting a new or replacement phone to an existing account** uses OPAQUE (RFC 9807 through libopaque and liboprf; the app compiles the same C sources). The phone browses Bonjour or takes an address, observes the certificate chain without trusting it, and runs `login/start` and `login/finish`. The exchange is bound to `context = "portcullis/connect/v1" || deviceId || sha256(CA SPKI)`, with `idU` = the normalized username and `idS` = the device ID. The server uses the fingerprint of its real CA and the phone the one it observed, so a man in the middle fails the server MAC on the phone, which then never sends KE3. Unknown users get a KE2 from a stable fake record. The login state (`loginId`) is in memory, single use, 60 s, at most 64. After a verification failure the app offers no instant retry. `signOutOtherPhones` revokes the user's other sessions and disables their push registrations in the same transaction. The server's OPAQUE key (`opaque-server.key`) sits next to the CA key; `portcullisctl rotate-opaque-key` replaces it and clears every record. Records are created lazily on the next password login, so `opaqueReady` is false for existing accounts until then. The password policy (12 characters minimum, common-password and pattern rejection, an entropy estimate) applies on claim, change and redeem.
- Once claimed, self-registration stays closed. Every existing admin can list users, create another account, or delete another user. Account creation generates a cryptographically random initial password (at least 128 bits of entropy), stores only an Argon2id hash, sets `must_change_password`, and returns `{ user, initialPassword }` exactly once over HTTPS with `Cache-Control: no-store` and status `201`, without replacing the creating administrator's session. The creating admin shares it with the invitee.
- Initial-password login yields a restricted password-change session. Always require the initial or current password when changing a password. No control, media, user management, or device registration is allowed until the required change is complete. All users can change their own password; never expose password hashes or generated passwords in user lists.
- Delete users transactionally, revoking all their sessions, closing their WebSockets/streams, disabling their APNs installations, and cancelling pending notifications. Preserve a non-secret audit identity for past commands. Allow self-deletion if another user remains; reject deletion of the last account with `409`, including concurrent deletes. A local explicit factory reset is required to reopen setup; normal upgrades or data retention never do so.

### 15.3 Sessions and request protection

Login verifies username/password against Argon2id and creates a random server-side session. Set a host-only `portcullis_session` cookie with `Secure`, `HttpOnly`, `SameSite=Strict`, and `Path=/`. Use an initial seven-day idle timeout and 30-day absolute lifetime; restricted password-change sessions expire after 15 minutes. Store only a hash of the opaque cookie ID. This ID is a session lookup key; there are no OAuth flows, bearer API tokens, JWT access/refresh tokens, or pairing secrets.

Each protected HTTP request resolves the opaque session and the user's current active status and authorization directly from the database; authorization decisions are not cached. Authorization-affecting changes revoke the affected server-side sessions, so a subsequent request with an old cookie is denied immediately.

Rotate the session ID after login and password changes. Password changes revoke all previous sessions and issue one replacement session for the caller; logout revokes the current session and clears its cookie. The native app's HTTP, image/video range, and WebSocket clients must share the same protected cookie storage and clear it on logout. Never put session IDs in URLs or persist passwords. Verify cookie propagation on iOS as an integration requirement.

Protect state-changing browser requests against CSRF with exact Origin validation and a required custom header, including login and setup claim; deny cross-origin credentialed requests and CORS preflights. Native clients without Origin must still send that header. Validate WebSocket Origin when supplied and authenticate its cookie at upgrade; periodically revalidate sessions and close connections on expiry/revocation. No mutation is allowed through GET or the status WebSocket.

Record the actor and result of control and user-management actions. Keep APNs keys under `/etc/portcullis/secrets/` with service-user-only permissions. Never log passwords, cookies, APNs tokens, or credential headers. Serve media by authorized IDs, never arbitrary filesystem paths. Emergency-stop session caching during database failure is limited by section 14.1.

## 16. Configuration

Primary configuration file:

```text
/etc/portcullis/config.toml
```

Setup section (first-owner setup over BLE; active only while the installation has no owner):

```toml
[setup]
enabled = true
directory = "/var/lib/portcullis/ble"   # BLE static key, 0600
ble = true                              # serve the BlueZ GATT setup service while unowned
ble_adapter = "hci0"
discovery = true                        # publish _portcullis._tcp through Avahi (also after setup)
listen_lan = true                       # bind 0.0.0.0 while unowned so the phone can claim
netd_socket = "/run/portcullis-netd/netd.sock"   # unset: wired-only, no Wi-Fi provisioning
country_default = "CH"
```

The daemon opens one admission window per boot (five minutes), once the BLE service is registered with BlueZ. Deadlines and leases use `CLOCK_BOOTTIME` together with the boot ID, so neither a clock change from `clock.set` nor a daemon restart extends or shortens them, and a window never reopens within a boot. An admitted phone can resume until its lease (15 minutes) ends.

### 16.1 Network helper

Wi-Fi provisioning needs privileges the daemon does not have. A separate root service, `portcullis-netd`, listens on a Unix socket, checks peer credentials, and exposes only typed operations: `scan_wifi`, `try_wifi`, `commit_wifi`, `rollback_wifi`, `set_country`, `set_clock`, `set_hostname`, `connection_status`. `connection_status` reports the activated primary connection (Ethernet, or Wi-Fi with its SSID) so `endpoint.get` can tell the phone the Pi is already online and setup can keep that network instead of joining another. It drives NetworkManager over D-Bus with a checkpoint and a candidate profile that has autoconnect off, and reports `LINK_CONNECTED`, `ADDRESS_READY`, `API_READY`. The password travels only inside the socket payload, never in argv or logs. The daemon journals each operation in `setup_operations` (keyed digest, no secrets) and rolls back uncommitted candidates on lease expiry and at boot. It also sets the constrained host name `portcullis-<10 hex>` through hostnamed, which Avahi then publishes; after a name collision the daemon follows the name Avahi actually uses for `endpoint.get`, allowed hosts and the TLS leaf. A candidate is named `portcullis-candidate-<operation id>` and kept in memory only, so a crash or reboot cannot leave it persisted; NetworkManager's checkpoint additionally rolls it back after 15 minutes. After a join the daemon reissues the TLS leaf for the new addresses before it reports `API_READY`. Without `netd_socket` a wired-only client stands in (no Wi-Fi operations). The adapters live in `setup/bluez.py`, `discovery/avahi.py` and `src/portcullis_netd/`; `onboarding.py` wires them into the lifespan and imports them lazily, so development machines run without BlueZ, Avahi or NetworkManager. `server/tools/ble_setup_client.py` (bleak) drives the whole flow from a laptop.

Example:

```toml
[camera]
main_width = 864
main_height = 648
main_format = "YUV420"
inference_width = 416
inference_height = 312
inference_format = "BGR888"
vflip = false
fps = 30
inference_fps = 12
pre_roll_seconds = 2
ring_buffer_seconds = 4
ring_buffer_max_bytes = 16_000_000
post_roll_seconds = 8

[detector]
backend = "auto"
cpu_model_path = "/usr/lib/portcullis/models/catflap_int8.tflite"
hailo_hef_path = "/usr/lib/portcullis/models/catflap_hailo.hef"
manifest_path = "/usr/lib/portcullis/models/manifest.json"
cat_confidence = 0.50
prey_confidence = 0.70
prey_votes_required = 3
prey_vote_window = 5
prey_vote_max_age_ms = 500
max_observation_age_ms = 150
max_observation_gap_ms = 250

[control]
automation_enabled = true
actuator = "logging"
clear_absence_seconds = 5
default_override_seconds = 900
command_expiry_seconds = 30
actuation_timeout_seconds = 2
stop_deadline_ms = 50
approach_to_entry_ms = 0          # installation calibration required for physical automation
lock_travel_budget_ms = 0        # measured physical confirmation bound; not the fault timeout
lock_safety_margin_ms = 100

[storage]
root = "/var/lib/portcullis/media"
retention_days = 30
max_media_bytes = 20_000_000_000
min_free_bytes = 2_000_000_000
cleanup_interval_seconds = 900
segment_max_seconds = 60
segment_max_bytes = 64_000_000
write_reserve_bytes = 144_000_000
recovery_reserve_bytes = 64_000_000
max_database_bytes = 1_000_000_000
max_wal_bytes = 64_000_000
resume_free_bytes = 2_500_000_000
allow_delete_pinned_under_emergency = false

[api]
listen = "127.0.0.1"
port = 8080
public_base_url = "https://catflap.example.com"

[session]
idle_timeout_seconds = 604800
absolute_timeout_seconds = 2592000
password_change_timeout_seconds = 900

[apns]
enabled = true
environment = "production"
notification_ttl_seconds = 120
key_path = "/etc/portcullis/secrets/apns-key.p8"
key_id = "ABC123DEFG"
team_id = "DEF123GHIJ"
bundle_id = "com.example.portcullis"
```

Secrets may be split into a root-owned environment/credentials file rather than stored in the general configuration.

## 17. Source layout

```text
portcullis/
├── .github/workflows/ci.yml
├── .github/workflows/release.yml
├── server/
│   ├── pyproject.toml
│   ├── uv.lock
│   ├── .python-version
│   ├── src/portcullis/
│   │   ├── main.py
│   │   ├── config.py
│   │   ├── camera/
│   │   │   ├── service.py
│   │   │   └── recorder.py
│   │   ├── detection/
│   │   │   ├── detector.py
│   │   │   ├── hailo.py         # Hailo-8L HEF execution and CPU fallback selection
│   │   │   ├── yolo_v4.py
│   │   │   ├── tracking.py
│   │   │   └── aggregation.py
│   │   ├── control/
│   │   │   ├── service.py       # thread-safe FlapControl and worker
│   │   │   ├── policy.py        # testable precedence and transitions
│   │   │   ├── state.py
│   │   │   ├── commands.py
│   │   │   └── actuator/
│   │   │       ├── base.py
│   │   │       ├── logging.py
│   │   │       └── gpio.py
│   │   ├── events/
│   │   │   ├── service.py
│   │   │   └── models.py
│   │   ├── storage/
│   │   │   ├── database.py
│   │   │   ├── repository.py
│   │   │   └── retention.py
│   │   ├── notifications/
│   │   │   ├── apns.py
│   │   │   └── worker.py
│   │   ├── setup/
│   │   │   ├── coordinator.py   # admission windows, leases, tickets, atomic claim
│   │   │   ├── protocol.py      # BLE session: prelude, handshake, authorized operations
│   │   │   ├── noise.py         # Noise_XX wrapper, the only importer of the Noise package
│   │   │   ├── framing.py       # 9-byte fragment header, reassembly
│   │   │   ├── identity.py      # BLE static key
│   │   │   ├── network.py       # wired-only network client
│   │   │   ├── ble.py           # GATT session handling: info reads, RX reassembly, TX indications
│   │   │   ├── bluez.py         # BlueZ D-Bus objects and registration (imported lazily)
│   │   │   └── api.py           # /setup HTTPS endpoints
│   │   ├── onboarding.py        # lifespan wiring of BLE, netd, Avahi, host names
│   │   ├── network/client.py    # netd socket client, boot reconciliation
│   │   ├── discovery/avahi.py   # _portcullis._tcp publisher
│   │   └── api/
│   │       ├── app.py
│   │       ├── auth.py
│   │       ├── users.py
│   │       ├── status.py
│   │       ├── control.py
│   │       ├── events.py
│   │       ├── devices.py
│   │       └── websocket.py
│   ├── src/portcullis_netd/     # privileged network helper (same wheel, separate root service)
│   ├── tools/ble_setup_client.py
│   ├── migrations/
│   ├── models/
│   ├── packaging/               # debian/, systemd/ units, dbus/ policy, default config.toml
│   └── tests/
│       ├── unit/
│       ├── integration/
│       ├── replay/
│       └── hardware/
├── api/                         # openapi.yaml, ble-setup-v1.md/.schema.json, shared fixtures
└── app/
    └── modules/portcullis-device/   # Swift native module (planned)
```

## 18. Debian packaging and installation

Build one architecture-specific package, for example:

```text
portcullis_0.1.0_arm64.deb
```

User installation:

```bash
sudo apt install ./portcullis_0.1.0_arm64.deb
```

The package contains:

- Application wheel, locked runtime wheelhouse, and offline virtual-environment installation metadata. The sdist-only `opaque` and `pysodium` bindings are built into wheels from their hash-locked sources.
- `libopaque.so.0` (libopaque with liboprf compiled in, built from the commits pinned in `third_party/opaque/PINS`, linked to the system `libsodium23`) in `/usr/lib/portcullis/lib/`, with the LGPL-3.0 notices.
- Both portable INT8 and Hailo-compiled HEF models, labels, and a manifest containing tensor/preprocessing contracts and checksums.
- Alembic migrations.
- `portcullis.service` systemd unit and `portcullis-netd.service` (root network helper), with the D-Bus policy that lets the `portcullis` user use BlueZ and Avahi.
- A NetworkManager drop-in (`/usr/lib/NetworkManager/conf.d/portcullis-wifi-powersave.conf`) that turns off Wi-Fi power saving. The Pi's brcmfmac power saving adds latency spikes of seconds and drops connections, which stalls live view and the status WebSocket. postinst also turns it off on the running link.
- Default application configuration, including the persistent TLS-material directory.
- A pinned, Trixie-compatible HailoRT/`pyhailort` runtime package/build, with licensing and provenance recorded; CPU-only operation must not require it.
- Log rotation/tmpfiles rules if required.
- Hailo PCIe driver/runtime installation and device-access configuration, with redistribution and platform compatibility verified.
- A command-line utility for status, configuration validation, and diagnostics.

Recommended filesystem layout:

```text
/usr/bin/portcullisctl
/usr/lib/portcullis/                 application/runtime
/usr/lib/portcullis/models/          CPU and Hailo HEF models plus manifest
/etc/portcullis/config.toml          administrator configuration
/etc/portcullis/secrets/             APNs key
/var/lib/portcullis/portcullis.db    persistent database
/var/lib/portcullis/media/            event media
/var/lib/portcullis/tls/              generated CA and HTTPS certificate material
/var/lib/portcullis/ble/              BLE static key
/run/portcullis/                      runtime files
```

First-account claiming and, on Wi-Fi installations, network join happen from the phone over BLE (§15.2); no CA installation or SSH is needed. Firewall and router changes remain administrator steps. Package scripts must not claim an account, overwrite existing TLS or BLE key material, or alter router/firewall rules. The package depends on `bluez`, `network-manager` and `avahi-daemon`. The daemon operates locally before setup is complete.

The package's installation scripts:

1. Create a locked-down `portcullis` system user.
2. Add only the required camera, video, USB, and later GPIO access.
3. Create persistent directories with restrictive ownership.
4. Preserve administrator-modified configuration on upgrades.
5. Reload systemd and enable/start the service.
6. Never delete media or the database on uninstall; removal requires an explicit purge.

### 18.1 GitHub Actions CI/CD

GitHub Actions builds the `.deb`; a developer's Pi is not the build host. Pull requests run Python and TypeScript checks, unit/replay/integration tests, and an arm64 package build in a pinned Trixie environment with the Raspberry Pi apt sources and recorded dependency versions. Use a GitHub-hosted arm64 runner where supported, or an amd64 runner with QEMU for the arm64 build. Pin action revisions and build images, use the committed uv and JavaScript lockfiles, and record artifact/model checksums and dependency manifests.

A protected version tag runs the same gates, clean installation and previous-version upgrade tests, then publishes the `.deb`, checksum, and provenance to a GitHub Release. Test offline Python installation, migration/config preservation, systemd startup, cookie authentication through HTTPS, and CPU model loading. Real Pi/Hailo-8L camera and deadline tests remain an explicit release gate, performed on dedicated hardware; container tests cannot prove accelerator compatibility. Compile the paired model with a separately pinned compatible Hailo Dataflow Compiler environment and validate its provenance before packaging.

Deployment is an explicit administrator `apt install ./portcullis_<version>_arm64.deb` of the released artifact. CI does not hold a Pi login credential or automatically update a live flap. The package depends on base OS camera libraries while providing application Python artifacts, preserving the single `.deb` install command.

## 19. Observability and diagnostics

Expose in `GET /api/v1/status` and `portcullisctl status`:

- Camera readiness, configured orientation, and Hailo-8L availability.
- Active inference backend (`cpu` or `hailo`), fallback reason, and inference freshness.
- Model version and inference rate.
- Capture-to-decision latency statistics.
- Dropped inference-frame count.
- Active track/event and current prey confidence.
- Automation mode, overrides, requested and physical lock state.
- Override command ownership/establishment, physical timing validation, remaining encounter lock budget, and missed-deadline reason/count.
- Last actuator error.
- Database/media size and filesystem free space.
- Database/WAL budget pressure, metadata pruning/loss counts, checkpoint/maintenance lag, recovery-reserve readiness, and blocked recovery reason.
- Persistence health, pending summaries, lost audit count, recording gaps, emergency-stop latch, and recovery reason.
- APNs queue length, last delivery error, and last/next eligible low-space deletion warning.
- Saved/missing positive-frame counts and actual video pre-roll.
- Daemon version and uptime.

Use correlation fields in logs:

```text
event_id, track_id, command_id, notification_id, request_id
```

Provide `portcullisctl doctor` to validate camera availability, optional Hailo-8L PCIe enumeration, HailoRT or LiteRT model loading on the selected backend, storage permissions, database integrity, public HTTPS/certificate readiness, APNs configuration, and simulated/physical actuator state. Missing Hailo hardware is an expected CPU-backend condition, not by itself a failed diagnostic.

## 20. Testing strategy

### Mandatory linting and type checking

- Python (from `server/`): `uv run --locked ruff check .`, `uv run --locked ruff format --check .`, and `uv run --locked mypy --strict src/portcullis`. Annotate service/protocol boundaries and model arrays; isolate untyped native bindings behind typed adapters with narrowly scoped stubs/ignores.
- iOS TypeScript: enable `strict` in `tsconfig.json`; require the locked package manager's lint script (ESLint), formatting check (Prettier), and `tsc --noEmit`.
- Configure tools in versioned project files, include development dependencies in lockfiles, and expose the same commands locally and in GitHub Actions. Failed checks block merging and release publication; no blanket type-ignore exclusions for application modules.

### Unit tests

- Temporal prey-voting rules.
- Vote age/gap resets and encounter deadlines, including tracker replacement, delayed observations, and a cat already present at startup.
- Flap policy precedence and every legal state transition.
- Override ownership through confirmation, cancellation, supersession, movement-start expiry, and duration expiry; terminal cleanup cannot remove a newer override or resurrect an older one.
- Reset suppression for the current track.
- Idempotent API commands.
- Storage deletion ordering and watermark behavior.
- APNs response classification and retry scheduling.
- YOLO output decoding/NMS using fixed tensors.

### Replay tests

The camera service accepts a recorded file source. A test corpus contains:

- Approaching cat without prey.
- Approaching cat with rodent or bird.
- Leaving cat.
- Cat lingering in front of the flap.
- Multiple cats.
- Night/IR footage.
- Partial occlusion and dirty lens.
- False objects such as leaves, toys, and collars.

Replay tests assert the event boundaries, lock timing, notification count, and stored media without needing live animals or GPIO.

### Integration tests

- Fake detector → real `FlapControl` → logging actuator.
- API commands → `FlapControl` → state/WebSocket confirmation.
- Cat-only event opening creates no alert; later prey confirmation atomically creates one outbox row per device before media finalization.
- Prey decision → outbox → mock APNs HTTP/2 server, including expired retries, duplicate transactions, segment rotation, and monitor-only/fault wording.
- Disk-pressure simulation → retention cleanup.
- Lingering cat exceeds multiple segment limits; reclaim completed segments while preserving the active segment and reporting gaps.
- Reserve exhaustion during active writes, full finalization queue, and `ENOSPC` suspend recording within the specified bounds.
- Live view load test on a Pi 5: CPU with the encoder idle versus one to four viewers, and with live view, recording and inference together; flap and inference p95 deadlines from section 13.1 must be unchanged.
- Fill a disposable test filesystem so the deletion-marker transaction initially fails; releasing the physically allocated recovery reserve permits bounded cleanup, restart reconciliation, and reserve restoration. Test a missing/sparse reserve, competing external writes, and insufficient migration space; failed recovery remains explicitly degraded.
- Exercise metadata age/row/byte caps with a long-open event, pinned/leased detail, expired sessions, and outbox pruning. Confirm bounded database/WAL usage, reported pruning/loss, retained cooldowns, and no duplicate prey fan-out after outbox pruning.
- Hold/overlap SQLite readers to obstruct checkpoints; read deadlines, admission throttling, and bounded checkpoint/vacuum batches prevent WAL/budget overflow without blocking live control.
- Full database executor admission/unavailable SQLite rejects ordinary mutations while automatic decisions and emergency stops remain responsive; verify bounded memory and reported audit loss.
- Emergency stop during relay energization; output-enable races cannot re-energize after the stop epoch advances.
- Concurrent devices submit conflicting overrides, duplicate idempotency keys, and matching expected revisions; verify admission ordering, superseded outcomes, conflicts, disconnect cleanup, and bounded outstanding futures.
- Retry keys within one boot, with changed payloads and stale boot IDs; after restart the same key creates a new boot-scoped command.
- Direct API reads and video streaming under load preserve flap deadlines; delayed database commits and APNs delivery cannot stall movement or inference.
- Vision updates racing worker wakeups preserve prey findings and freshness; obstruction, override expiry, and stop remain serviced during movement.
- Restart with timed/indefinite overrides, active prey blocks, and a latched stop; every case de-energizes, reports unlocked, and starts with empty controller state.
- Concurrent first-user claiming with setup tickets, rejection of anonymous `POST /users`, closed self-registration, generated initial passwords, restricted first-login sessions, password changes, user lists/deletion, and concurrent last-user deletion protection.
- Cookie session rotation/expiry/revocation, CSRF and Origin checks, login rate limits, protected media ranges/WebSockets, and native iOS cookie propagation. Deleting a user revokes live access and APNs delivery.
- First-start CA/leaf generation, hostname SAN renewal, strict file permissions, trusted-device HTTPS/WSS access, and continued detection when client networking is unavailable.
- 416×312 `BGR888` row-stride handling, preprocessing/box mapping, 864×648 encoded video, 180° rotation, and preservation of historic overlays.
- Two-second pre-roll relative to first-cat capture time, keyframe alignment, ring overflow, startup/reconfiguration shortfalls, and every positive inference frame saved with its detections; overload must expose losses.
- Multi-frame database batches preserve every admitted positive frame and all its detections atomically while inference/control continue; later retention is distinguishable from admission loss.
- LiteRT CPU operation on Mac/VM without hardware imports, successful Hailo HEF execution, Hailo device/runtime loss with CPU fallback, and stale CPU observations inhibiting new automatic movement.
- Low-space deletion warnings across repeated cleanup, restart, retry ambiguity, clock rollback, multiple devices, and seven-day boundaries; routine expiry/quota-only/manual deletion produces no warning.

### Hardware tests

- CSI camera plus simultaneous encode/inference stream.
- Hailo-8L PCIe device loss/recovery behavior.
- Sustained 24-hour thermal and memory test.
- Power loss and reboot recovery.
- GPIO limits, timeout, obstruction, and fail-safe behavior once implemented.
- Before enabling physical automation, calibrate approach-to-entry and lock-confirmation bounds and verify the section 13.3 budget with fast approaches and sustained recording/API/CPU load. Cover delayed first detection, late obstruction clearance, deadline overrun during travel, changed orientation/model/backend, and separately validated CPU fallback; simulated confirmation cannot satisfy this gate.

## 21. Implementation phases

### Phase 1: Observation and infrastructure

- Required camera resolutions, rotation setting, and continuous ring with two-second event pre-roll.
- HailoRT detector with optional Hailo-8L HEF execution, portable INT8 LiteRT fallback, and replay support.
- Event creation, all positive detection frames, prediction/box metadata, and media browsing API.
- SQLite schema, bounded segment recording, and retention janitor.
- HTTPS API with generated local CA, session login, and BLE setup claim and user management before app access.
- Expo event list, video playback, detection-frame gallery/overlays, camera setting, and user/password management screens.
- Logging actuator only.

### Phase 2: Decisions and remote control

- Tracking and temporal prey aggregation.
- Thread-safe flap service, one internal relay worker, preemptive de-energization, and boot-scoped in-memory policy.
- Automatic-lock enable/disable.
- Manual lock/unlock/reset endpoints.
- Live status WebSocket.
- App control/status screen.

### Phase 3: Notifications

- Native APNs token registration in the Expo app.
- APNs provider authentication on the Pi.
- Durable notification outbox, prey retry handling, and weekly-capped low-space deletion warnings.
- Notification deep links into an event.

### Phase 4: Physical actuator

- Implement `GpioFlapActuator` behind the existing interface.
- Add the fail-open GPIO relay adapter, external inactive-level resistor, and optional hardware watchdog.
- Run supervised tests before enabling automatic physical locking.
- Persist installation timing validation and enforce encounter decision/confirmation deadlines before enabling automatic physical locking.

### Phase 5: Packaging and hardening

- GitHub Actions checks and reproducible arm64 Debian package/release pipeline with uv-managed environments.
- systemd watchdog and privilege restrictions.
- Verify first-user setup, session/user management, public HTTPS, and certificate renewal on clean installs.
- Clean-install and upgrade tests.
- Long-duration performance, thermal, and disk-pressure testing.

## 22. Principal risks and mitigations

| Risk | Mitigation |
|---|---|
| Camera mounted too close to decide before entry | Section 13.3 blocks physical automation until the measured approach window accommodates sampling, inference/voting, movement, and margin. Reposition the camera or revise the mechanism/policy if validation fails. |
| Small or obscured prey | Installation-specific training data, temporal aggregation, IR illumination, tighter crop, model comparison. |
| Hailo runtime or compiler compatibility changes | Pin the supported HailoRT/compiler/runtime versions, package dependencies, isolate the detector behind an interface, maintain a CPU/replacement-accelerator path. |
| False automatic locks | Multi-frame voting, monitor-only deployment phase, adjustable thresholds. |
| Same cat immediately re-blocked after reset | Suppress the active track until it leaves. |
| Disk exhaustion | Quota plus free-space watermarks, startup/pre-write cleanup, emergency degradation that preserves control. |
| API or notification load delays locking | Dedicated flap worker, short state locks, bounded background submissions, and load-tested latency; no external I/O in the decision/actuator path. |
| Daemon crash affects every component | systemd restart/watchdog, defined boot state, task supervision, replay and endurance tests. |
| Unsafe GPIO mechanism | Single actuator owner, isolated relay driver, external inactive-level resistor, verified boot behavior, optional watchdog, and safe power-loss behavior. |

## 23. Key architectural decisions

- Use one daemon rather than MQTT and multiple services for the first single-Pi deployment.
- Use Python threads/tasks, thread-safe methods, short locks, events, snapshots, and futures. One self-contained flap service combines policy with an internal hardware worker; there is no separate controller thread or general messaging framework.
- Keep event persistence on one bounded writer thread; API reads use independent worker-owned read connections and bypass flap control. Embed one Uvicorn worker solely for external HTTP/WebSocket access.
- Use one detector model; tracking and temporal voting are conventional application logic.
- Use the Hailo-8L M.2 accelerator as the primary inference accelerator.
- Use a replaceable actuator interface with a logging implementation first.
- Use SQLite and the filesystem rather than an external database or object store.
- Use a durable SQLite outbox and direct APNs delivery.
- Use Expo/React Native for the iOS client without Expo Push Service.
- Ship a GitHub Actions-built reproducible Trixie arm64 `.deb` with systemd integration, locked Python environments, and mandatory lint/type gates.
- Use HTTPS with a persistent server-managed local CA and username/password server-side sessions.
- Preserve two seconds of pre-detection video and all positive inference frames with inspectable predictions.
- Use HailoRT with the Hailo-8L M.2 and a paired quantized LiteRT CPU model for hardware-free development.
