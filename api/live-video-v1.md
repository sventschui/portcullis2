# Live video stream, version 1

`WS /api/v1/camera/live` streams the camera's encoded H.264 video to the app with about 200–400 ms
of latency. The server forwards the encoder's access units unchanged: it does not transcode or
remux them. The HTTP handshake, authentication and close codes are in `openapi.yaml`
(`connectLiveVideo`).

## Messages

The server sends the stream description, frames and pings. The client sends one acknowledgement
per frame it receives.

1. **Stream description** (text, sent once and first):

   ```json
   {"type": "stream", "v": 1, "codec": "h264", "width": 864, "height": 648, "fps": 25}
   ```

   A client that does not understand `v` must close the socket.

2. **Frame** (binary, one per access unit):

   | Offset | Size | Field                                                              |
   |-------:|-----:|--------------------------------------------------------------------|
   | 0      | 1    | flags: bit 0 keyframe (IDR), bit 1 discontinuity, other bits 0     |
   | 1      | 8    | presentation time in microseconds, unsigned big-endian             |
   | 9      | n    | the access unit as Annex B NAL units (`00 00 00 01` start codes)   |

   The first frame is always a keyframe and has the discontinuity flag set. SPS and PPS NAL units
   precede every IDR, so a client can (re)build its decoder from any keyframe. The stream has no
   B-frames: decode order is presentation order.

   Presentation times increase within a run of frames. The discontinuity flag starts a new run:
   frames were skipped, or the encoder restarted (for example after a camera rotation), and the
   timeline may jump. A client flushes its decoder and continues from this keyframe.

3. **Ping** (text): `{"type": "ping"}`, sent every 2 seconds while no frames flow. If neither a
   frame nor a ping arrives for 3 seconds, the client treats the connection as dead and
   reconnects.

4. **Acknowledgement** (text, client to server, for every frame as soon as it arrives):

   ```json
   {"type": "ack", "pts": 1234567}
   ```

   `pts` is the frame's presentation time exactly as received. Acknowledging a frame also
   acknowledges every frame sent before it. Other client messages are ignored.

## Latency

The server skips frames, and resumes at the next keyframe with the discontinuity flag set, when:

- a frame would be sent more than `live_view.max_lag_seconds` (default 1.5 s) after capture, or
- the oldest unacknowledged frame was sent more than 0.5 s ago. Socket buffers and Wi-Fi queues
  can hold seconds of video while the server's sends keep succeeding, so only the client's
  acknowledgements show that the link is behind.

A slow link therefore loses frames instead of falling behind. A client that does not acknowledge
receives about half a second of video at a time. A new viewer starts with the encoder's cached
group of pictures (at most one second), so the first picture appears at once. Clients should show
each frame as soon as it is decoded, without buffering.

## Close codes

Every close after the handshake carries a reason string. Apple's `URLSessionWebSocketTask` cannot
represent 1013 or 4xxx codes, so clients decide by the reason. A failed handshake (no or invalid
cookie, foreign origin) is an HTTP 403 without a close frame.

| Code | Reason               | Meaning                                                       | Client action        |
|-----:|----------------------|---------------------------------------------------------------|----------------------|
| 1000 |                      | Normal close                                                  | Reconnect if visible |
| 1008 | `UNAUTHORIZED`       | Session revoked or expired                                    | Re-authenticate      |
| 1011 |                      | The client could not take a frame within 5 seconds            | Reconnect            |
| 1013 | `LIVE_VIEW_BUSY`     | All viewer slots are taken                                    | Retry with backoff   |
| 4409 | `SUPERSEDED`         | A newer socket of the same session replaced this one          | Do not reconnect     |
| 4503 | `CAMERA_UNAVAILABLE` | No camera, the encoder failed, or live view is disabled       | Retry with backoff   |
