# BLE setup protocol v1

Wire contract between the server (`server/src/portcullis/setup/`) and the phone. Reference rationale lives in
`specs/setup/portcullis-setup-plan.md` §5; where they differ, this file and `ARCHITECTURE.md` win.

Machine-readable parts, all checked by tests:

- `ble-setup-v1.schema.json` is generated from the server's Pydantic models (`uv run python tools/export_ble_schema.py` in `server/`). A server test fails on drift.
- `fixtures/ble-setup-v1/frames.json`, `envelopes.json` and `info.json` are shared by server, Swift and TypeScript tests.

## GATT

| Item | UUID | Flags |
| --- | --- | --- |
| Setup service | `6f7a0000-8e9f-4b15-a0a1-2c3d4e5f6071` | Primary service |
| Public protocol info | `6f7a0001-8e9f-4b15-a0a1-2c3d4e5f6071` | Read, offset reads supported |
| RX, phone → Pi | `6f7a0002-8e9f-4b15-a0a1-2c3d4e5f6071` | Write with response |
| TX, Pi → phone | `6f7a0003-8e9f-4b15-a0a1-2c3d4e5f6071` | Indicate |

The advertisement carries the service UUID and the short name `PC-<6 hex>` (first six hex digits of the device ID,
lowercase).

The info characteristic holds compact UTF-8 JSON (schema `info` in `ble-setup-v1.schema.json`, examples in
`fixtures/ble-setup-v1/info.json`). It may exceed one ATT payload, so read it with offsets (long read); the Pi
keeps the value it produced at offset 0 for the rest of that read. Every field is an untrusted hint until the
encrypted `session.open` confirms it:

```json
{"protocol_major":1,"protocol_minor":0,"mode":"setup","device_id":"…","window_id":"…","owned":false,
 "admission_remaining_seconds":287,"max_record_bytes":4096}
```

`window_id` is `null` when this boot has no admission window (owned, or BLE not ready yet). Unknown fields may be
added in later minor versions; ignore them.

BlueZ sends a characteristic's indications to every subscribed central, so the Pi serves **one phone at a time**.
While another phone holds the link, RX writes fail with the ATT error mapped from `org.bluez.Error.InProgress`;
retry after a few seconds. A phone that connects after the first one disconnected completes the handshake and gets
`SETUP_BUSY` from `session.open` while the first phone's lease lasts.

## Framing

Every fragment starts with a 9-byte big-endian header followed by payload bytes:

| Field | Type |
| --- | --- |
| `kind` | u8: `0` prelude, `1` Noise handshake, `2` encrypted transport |
| `message_id` | u16, echoed by the reply |
| `fragment_index` | u16, starting at 0, strictly in order |
| `fragment_count` | u16, at least 1 |
| `total_bytes` | u16, payload size of the whole record |

- A record is at most 4096 bytes; one record is in flight per direction. Records without a reply (the prelude and
  the third handshake message) may be followed immediately by the next record; the Pi processes records in order.
- Fragment size is `min(att_mtu - 3, 244)`, header included.
- A receiver drops the record and the connection on a wrong count, order, duplicate, foreign `message_id`, length
  mismatch, or a record that stays incomplete for 10 s. The Pi checks the timeout periodically (every 5 s), so a stalled
  link is dropped within about 15 s; the phone drops it as soon as it notices.

## Handshake

1. Phone reads the info characteristic to learn the device and window UUIDs.
2. Phone sends a **prelude** record (`kind 0`): exactly the 16 bytes of its per-Pi client UUID. (Setup purpose only;
   the spec's richer prelude for recovery and maintenance is not implemented yet.)
3. `Noise_XX_25519_ChaChaPoly_SHA256`, phone initiator, three `kind 1` records (phone, Pi, phone).
   The prologue is `UTF8("portcullis/setup/v1") ‖ device_uuid16 ‖ window_uuid16 ‖ client_uuid16`, UUIDs as 16 raw
   network-order bytes.
4. All further records are `kind 2`, each holding one Noise transport message wrapping a UTF-8 JSON envelope.

The Pi disconnects without a reply on a malformed prelude, a failed handshake or decryption, an unexpected record
kind, or an unavailable admission window. Nothing is authorized until `session.open` succeeds.

## Envelope

Request: `{"v":1,"request_id":"…","operation_id":"…"?, "operation":"…","payload":{…}}`.
Response: the same `request_id`, `operation_id` and `operation`, plus `ok` and either `payload` or
`error: {"code":"…","retryable":bool}`. Unknown fields are rejected. Identifiers match `[A-Za-z0-9_.:-]{1,64}`.
Five malformed requests on one connection close it with `RATE_LIMITED`.

## Operations

| Operation | Payload | Result |
| --- | --- | --- |
| `session.open` | none | `lease_id`, device ID, hostname, `owned`, `revision`, `admission_remaining_seconds`. Admits or resumes the phone's lease. |
| `setup.status` | none | status fields as above |
| `clock.set` | `unix_ms` | none |
| `wifi.scan` | none | `networks: [{ssid, signal, security}]`, strongest first, one entry per SSID. `signal` is 0–100 (percent); `security` is `open`, `wep`, `wpa2` (WPA/WPA2 personal), `wpa3` (SAE) or `enterprise`. Hidden SSIDs are omitted; `wep` and `enterprise` cannot be configured (`UNSUPPORTED_SECURITY`). Empty on Ethernet-only devices. The list is truncated to the strongest networks that fit one 4096-byte record (a crowded band can hold more than fit). |
| `wifi.configure` | `ssid`, `password?`, `country?`, plus envelope `operation_id` | `{operation_id, state}`. Runs in the background; duplicate IDs with an identical request return the current state, a different request returns `INVALID_REQUEST`. |
| `operation.get` | `operation_id` | `{operation_id, state, error_code?}` |
| `wifi.rollback` | `operation_id` | the operation after rollback |
| `endpoint.get` | none | `hostname`, `port`, `addresses`, `ca_der_b64`, `ca_sha256`, `ble_public_key_b64`, `connection?`. `addresses` are re-read on every call. `connection` is the network the Pi is already on, `{kind: "ethernet" \| "wifi", ssid}` (`ssid` only for Wi-Fi, null when unknown), or `null` while offline. It is left out when the device cannot tell (older firmware, network helper down); the phone then treats non-empty `addresses` as Ethernet. When it is Wi-Fi the phone may skip `wifi.configure` and go straight to the HTTPS handoff. |
| `claim.ticket` | none | `ticket`, `device_id`, `hostname`. The ticket authorizes the HTTPS claim only. |
| `session.cancel` | none | none. Releases the lease, invalidates tickets, rolls back uncommitted candidates. |

Operation states: `PENDING`, `LINK_CONNECTED`, `ADDRESS_READY`, `API_READY`, `COMMITTED`, `FAILED`
(with `error_code`), `ROLLED_BACK`. Every command after `session.open` rechecks the lease; once it is gone the
server rolls back uncommitted candidates and answers `SETUP_LEASE_EXPIRED`. An operation that reached a terminal
state (`COMMITTED`, `FAILED`, `ROLLED_BACK`) never changes again, so a join that finishes after a rollback cannot be
confirmed. An expired or invalid ticket is reported as `SETUP_LEASE_EXPIRED` too; the phone may request a fresh one
with `claim.ticket` while its lease lasts.

## HTTPS handoff

With the ticket from `claim.ticket` the phone reaches `https://<hostname>:<port>/api/v1` (trusting only the CA from
`endpoint.get`, hostname checked) and calls, in this order:

1. `GET /health` to prove reachability over the new network.
2. `POST /setup/network-confirm` (`Authorization: Setup <ticket>`) to commit the Wi-Fi candidate that reached
   `API_READY`. Harmless on Ethernet (`committed: 0`).
3. `POST /setup/claim` with the same ticket. The claim consumes the ticket and the lease, so a candidate that was
   not confirmed before is rolled back afterwards.

## Errors

`CLIENT_NOT_AUTHORIZED`, `SETUP_WINDOW_CLOSED`, `SETUP_BUSY` (retryable), `SETUP_LEASE_EXPIRED`, `ALREADY_CLAIMED`,
`USERNAME_TAKEN`, `INVALID_REQUEST`, `RATE_LIMITED`, `DEVICE_IDENTITY_CHANGED` (phone-side only: a pinned BLE key or
CA changed), plus network failure codes carried in `error_code` / `error.code`:

| Code | Meaning |
| --- | --- |
| `WRONG_PASSWORD` | The network rejected the key (or a secured network was configured without one) |
| `NETWORK_NOT_FOUND` | The SSID was not in range |
| `ASSOCIATION_FAILED`, `ASSOCIATION_TIMEOUT` | Joining failed or took longer than 30 s |
| `ADDRESS_FAILED`, `ADDRESS_TIMEOUT` | Joined, but DHCP/SLAAC failed or took longer than 30 s |
| `UNSUPPORTED_SECURITY` | WEP or enterprise network |
| `WIFI_UNAVAILABLE` | No Wi-Fi radio, radio blocked, or a wired-only device |
| `NETWORK_HELPER_UNAVAILABLE`, `NETWORK_TIMEOUT`, `NETWORK_ERROR` | Internal failures; retryable |

Only `WRONG_PASSWORD` means the password was wrong; do not present other codes as one.
