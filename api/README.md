# API contract

## Wire decisions

- JSON uses camelCase and UTC timestamps are integer Unix milliseconds. Resource IDs are opaque;
  ordinary command retry keys specifically require UUIDv7. Installation IDs and
  boot IDs use UUIDs without requiring version 7.
- Sessions use the `portcullis_session` cookie. Every mutation, including
  setup claim and login, requires a nonempty `X-Portcullis-Client` header (`ios` in
  the app). Exact Origin validation is also required when Origin is present.
  `GET /auth/info` and login allow anonymous access. `POST /users` always requires
  an administrator session.
- `GET /auth/info` returns `{ bootstrapAvailable, deviceId, opaqueReady, session }`. A missing, invalid,
  expired, or revoked cookie returns `200` with `session: null`; a validated cookie
  returns its own session, including restricted sessions. Unavailable validation
  or bootstrap state returns `503`. Responses use `no-store`.
- The first administrator is claimed only with `POST /setup/claim`, authorized by
  `Authorization: Setup <ticket>`. The device issues the ticket over an
  authenticated BLE setup session; HTTP cannot mint one. The claim takes
  `{ username, password }` and returns `201` with an unrestricted `Session`.
  Racing claims have one winner; the rest return `409`.
- `POST /users` accepts `{ username }` from an administrator and returns `201`
  with `{ user, initialPassword }`, keeping the caller's session. Anonymous or
  invalid sessions return `401`; restricted sessions return `403`.
- `currentPassword` is always required to change a password. A restricted session
  can only inspect itself, change its password, or log out. Generated initial
  passwords are returned once with `no-store`.
- Ordinary control/settings mutations return a `Command` with `202` after
  boot-scoped in-memory admission, including same-boot retries. `Location`
  identifies the command polling URL. Commands use uppercase lifecycle values
  from the architecture. Stop returns `{ commandId, emergencyStopLatched }` with `202`, without requiring
  a request body, retry key, or expected revision. It still requires authentication
  and request protection. Reset precondition failures return `409`; ordinary
  dependency failures return `503`. Restart forgets all commands and policy and
  de-energizes the fail-open relay.
- `expectedBootId` and `expectedRevision` must appear together. Override duration
  defaults to 900 seconds; explicit `null` means indefinite. The DELETE override
  operation has a JSON body containing its ordinary retry key.
- Settings contain `camera.rotate180` and `automation.enabled`. Lists of events
  and frames use `{ items, pageInfo }`; every listed item includes its opaque
  `cursor`, and `pageInfo` provides `startCursor`, `endCursor`, and `hasNextPage`.
  The default limit is 20 and the maximum
  of 100. Events are newest first; frames are oldest first (capture order), with
  ID as a timestamp tie-breaker. Time filters use an inclusive `from` and exclusive `to`. Direction values are `approaching`,
  `leaving`, and `unknown`.
- Event details preserve the client's display-oriented `gaps` strings and add
  structured `recordingGaps`; they never expose recording parts, paths, IDs, or
  lifecycle state. Missing frames and retention-pruned frames have separate
  counts. Frame predictions use normalized source-image boxes; historic
  crop/scale/padding and rotation are explicit. `videoOffsetSeconds` is an
  event-playback-timeline offset, not a recording-part reference.
  `/frames/{frameId}` returns PNG bytes; the paginated `/frames` resource returns
  metadata.
- `GET /events/{eventId}/video.m3u8` returns one authenticated HLS VOD playlist
  representing the best playable retained recording for an event. Its opaque,
  event-scoped media URLs are implementation details rather than public API
  resources; the playlist and every referenced request require the same session
  and authorization. The server emits HLS discontinuities for retained-media
  boundaries/gaps as needed. Missing or no-longer-playable event video returns
  `404`. Playlist and media responses use `Cache-Control: no-store`.
- Completed deletions, APNs registration, and logout return `204`.
  Logout retries with an already inactive cookie also return `204`; an absent
  cookie returns `401`. Device deletion is idempotent. Registering an installation
  after a different user's login reassigns its delivery association and cancels
  old pending deliveries.
- Errors have `detail`, compatible with the FastAPI scaffold. Validation details
  contain only location, message, and type, without echoing secret input values.
  Request bodies above 16 KiB are rejected with `413` before parsing.
- `Status.hailo` reports the Hailo-8L accelerator (`unavailable` means the LiteRT
  CPU fallback runs) and `inference.backend` is `cpu` or `hailo`. The `coral` alias
  is gone; `edgetpu` is no longer a backend value.
- An event that is still `OPEN` reports `recordingStatus: partial` (the recording so
  far); the contract has no in-progress recording value.

The status WebSocket is documented as a GET upgrade on `/live`, with an
`x-websocket` extension referencing the complete `Status` message schema. It is
read-only and sends direct JSON status objects without an envelope. OpenAPI client
generators may ignore that extension; implement the WSS connection separately.

The client schemas remain a hand-written subset of this target contract. Richer
status diagnostics are optional during implementation; clients must treat absent
diagnostics as unknown, never as evidence of safety or physical confirmation.
Do not generate a working client against the scaffold and assume these planned
operations exist. Integration must verify actual behavior before enabling controls.

## Validation

From the repository root:

```sh
uvx --from openapi-spec-validator==0.9.0 openapi-spec-validator openapi.yaml
```

This installs the validator in uv's tool cache without changing server runtime
dependencies or its lockfile. The spec uses OpenAPI 3.1 JSON Schema features such
as null unions, `dependentRequired`, and `unevaluatedProperties`; use tooling that
supports 3.1. Structural validation cannot prove behavioral rules such as durable
admission, retry retention, cookie propagation, or safe actuator confirmation.
Those require the integration tests described in the architecture as the server
is implemented.

## Invites and connecting a new phone

- `POST /invites` (session) returns `{ id, token, expiresAt }` once; the token is 32 random bytes, base64url, and only its
  SHA-256 is stored. Invites expire after 24 hours, work once, and at most ten are outstanding. `GET /invites` lists them
  without tokens, `DELETE /invites/{inviteId}` revokes one.
- `POST /invites/inspect` and `POST /invites/redeem` are anonymous (custom header required, rate limited per address).
  Unknown, expired, revoked and used tokens are indistinguishable (`404`/`410` with `INVITE_UNUSABLE`).
- `POST /auth/opaque/login/start` `{ username, ke1 }` -> `{ loginId, ke2 }` and `POST /auth/opaque/login/finish`
  `{ loginId, ke3, signOutOtherPhones }` -> `204` with the session cookie. Messages are base64url without padding (KE1 96,
  KE2 320, KE3 64 bytes). The key exchange context is `"portcullis/connect/v1" || deviceId || sha256(CA SPKI)`; `idU` is the
  username (NFKC, trimmed, lower-cased) and `idS` the device ID.
- Every error body keeps its stable `code` and `retryable` at the top level.
