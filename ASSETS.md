Icons: https://lucide.dev

## Figma icons (Portcullis file, page `02 · Components`, section `Portcullis · Support assets`)

## Vendored native code (not design assets)

- `app/modules/portcullis-device/ios/Vendor/opaque`: libopaque and liboprf C sources (LGPL-3.0-or-later), unmodified, at the
  commits in `third_party/opaque/PINS`. See `PROVENANCE.md` there.
- `app/modules/portcullis-device/ios/Vendor/Clibsodium.xcframework`: libsodium 1.0.22 static slices (iOS, iOS Simulator,
  macOS) from jedisct1/swift-sodium (ISC). The icons added for invites and connecting (`link-2`, `server`, `shield-alert`,
  `shield-question`, `ticket-x`, `wifi-off`, `link`) are Lucide icons used through `lucide-react-native`; no new artwork.
- `hosting/portcullis.sventschui.ch/invite.html` and `invite.css`: text and system fonts only, no images.

All UI icons are Lucide icons (https://lucide.dev, ISC licence), built as 24 × 24
Figma components named `Icon / <lucide-name>` with stroke 2, round caps/joins,
vectors set to scale, default stroke bound to `color/icon/primary` (overridden
per use with an `icon/*` token).

- `Icon / house`, `Icon / list-video`, `Icon / settings-2`: tab bar icons
  (renamed from `__Tree tab icon / …`).
- `Icon / arrow-left`: View header back button.
- `Icon / chevron-right`: List item trailing affordance.
- `Icon / info`, `Icon / triangle-alert`, `Icon / circle-x`: Message card tones
  (Info / Warning / Error); `circle-x` also marks Input error messages.
- `Icon / loader-circle`: Button `State=Loading` spinner.
- `Icon / cat`, `Icon / rat`: List item leading icons (cat visit / prey event),
  rescaled from the previous 28 px artwork to the 24 px grid. `cat` is also the
  logo mark in `Wordmark / Size=Small`.
- `Icon / shield-check`, `Icon / circle-alert`: Hero card eyebrow icons
  (Protected / Attention); `circle-x` marks Hero card `State=Error`.
- `Icon / circle-check`, `Icon / circle`: Status line (Success) and Checklist
  item (Done / Upcoming); `loader-circle` marks Pending / Current steps and the
  Activity indicator.
- `Icon / wifi`, `Icon / server`: Row leading icons (Wi‑Fi network, server
  connection); any `Icon / *` can be swapped in via the Row `Leading icon` property.
- `Icon / play`: Event media playback bar.
- `Icon / video-off`: Event media `State=Unavailable`.
- `Icon / search-x`: Status panel `Kind=Empty` (nothing found).
- `Icon / video-off`: also the leading icon of the Live view `Notice` (camera
  unavailable, busy, network error). The app uses lucide `VideoOff` for it.
- `Status/Live badge` (page `02 · Components`, State=Live / Connecting): red "LIVE" pill
  on the live camera view; the app's `LiveBadge`. No new icon assets.
- Home quick actions (`04 · Home`, Status card property `Show quick actions`): icon-only
  buttons next to the primary card action, using the new `Controls/Icon button`
  `Surface=On hero glass` variant. Glyphs are Material Symbols Rounded ligatures
  (Apache 2.0, already used by the redesigned components): `shield_lock` (Flap
  control) and `videocam` (Live view). The app uses lucide `ShieldLock` and `Video`
  (`ProtectionCardIconButton`). No new image assets.
- `Content/Action tile` (page `02 · Components`): unused shortcut tile from the Home
  proposals (`04 · Home · Flap control & live view proposals`); no new assets.

All of the above were added from the Lucide SVG sources (lucide.dev, ISC licence,
2026-10-07) and live next to the other icons in `Portcullis · Support assets`.

## Enclosure mechanical reference

- `enclosure/parts/CM5-IO-BASE-B-dimensions.jpg`: manufacturer dimensioned board
  image, downloaded 2026-09-09 from
  https://www.waveshare.com/img/devkit/CM5-IO-BASE-B/CM5-IO-BASE-B-details-size.jpg.
  Used to corroborate mounting-hole offsets and identify the CSI connector edge.
- `enclosure/build/enclosure-review.png`: generated directly from the current
  FreeCAD geometry for mechanical review; not a manufacturer drawing.

## Training

- `train/darknet/yolov4-tiny-portcullis.cfg`: derived from
  https://github.com/AlexeyAB/darknet/blob/59596d7880f6504768df41d6daa586f5cb2b932f/cfg/yolov4-tiny-custom.cfg,
  downloaded 2026-10-05. Changed to 6 classes (`filters=33`), `letter_box=1`, and
  `max_batches=12000` with `steps=9600,10800`.
- `yolov4-tiny.conv.29` (not committed): pretrained backbone fetched by
  `train/pipeline.py` from the AlexeyAB darknet `darknet_yolo_v4_pre` release,
  SHA-256 pinned in the script.
- `cats.zip` (not committed): the labelled training dataset, kept on Google
  Drive at `MyDrive/nn/cats.zip`. It holds 248 captured frames (`set01/`) and
  1,240 offline augmentations of them (`set01_augmented/`). Its labels use the
  classes in `train/darknet/portcullis.names`, offset by one for an unused
  plain `cat` class 0.

## Vendored third-party code

- `app/modules/portcullis-device/ios/Vendor/Noise/Noise.swift`: Noise Protocol Framework
  implementation from https://github.com/swift-libp2p/swift-noise (MIT, licence in
  `LICENSE.md` next to it), commit `0adfd28786322784860fb3c8f228591c6e8fd92f`, fetched
  2026-10-10. Only change: `import Crypto` → `import CryptoKit`, so the CocoaPods module needs
  no SwiftPM dependency.
- The setup screens use Lucide icons from the existing `lucide-react-native` dependency; no
  new image assets were added.

## App icon (Figma, page `03 · App icon`)

Original artwork drawn for Portcullis (no third-party sources), coloured from the Portcullis
palette and the `Status/Status card` Unlocked gradient (#0A8550 → #087A80, 45°, white sheen).

- `App icon` component set (section `App icon · Master (1024 pt)`):
  `Appearance=Default|Dark|Tinted`, 1024 × 1024 full-bleed masters; iOS applies the mask.
- Exported 2026-10-10 as opaque RGB PNGs (alpha channel stripped) to `app/assets/icon.png`,
  `app/assets/icon-dark.png` and `app/assets/icon-tinted.png`, wired up via `ios.icon` in
  `app/app.json`.
- Earlier explorations (A · Gate, B · Cat flap, C · Night watch, cat flap iterations B1–B4 and
  the hero-housing variant) are on page `Archive · 03 · App icon proposals`.

## Switch Portcullis and session screens (Figma, page `01 · iPhone screens`, sections 17 and 18)

No new image assets. The screens reuse the existing components, whose icons are
Material Symbols Rounded ligatures (Apache-2.0). These glyph names are new to these
screens: `swap_horiz`, `wifi_off`, `wifi_find`, `search_off`, `dns`, `delete`,
`lock_clock`, `sync`, `logout`, `login`, `add_circle`, `check_circle`, `person`,
`schedule`. In the app, use the matching Lucide icons (`arrow-left-right`, `wifi-off`,
`search`, `search-x`, `server`, `trash-2`, `clock-alert`, `refresh-cw`, `log-out`,
`log-in`, `circle-plus`, `circle-check`, `user`, `clock`).

## Native iOS app (`ios/`)

- `ios/Portcullis/Resources/Assets.xcassets/AppIcon.appiconset`: copies of `app/assets/icon.png`,
  `icon-dark.png` and `icon-tinted.png` (1024 × 1024, light/dark/tinted). `AccentColor` is the
  `accent` token (#216F50 light, #5CC896 dark); no new artwork.
- Icons are SF Symbols (Apple, use under the Xcode/SF Symbols licence) instead of the Lucide set,
  so nothing is bundled. Lucide → SF Symbol equivalents used: `house` → `house`, `list` →
  `list.bullet`, `sliders-horizontal` → `slider.horizontal.3`, `cat` → `cat`, `rat` → `hare`,
  `paw-print` → `pawprint`, `lock` / `lock-open` → `lock` / `lock.open`, `shield-check` /
  `shield-alert` / `shield-question` / `shield-x` → `checkmark.shield` /
  `exclamationmark.shield` / `questionmark.shield` / `xmark.shield`, `video` / `video-off` →
  `video` / `video.slash`, `wifi` / `wifi-off` / `wifi-cog` → `wifi` / `wifi.slash` /
  `wifi.exclamationmark`, `router` → `wifi.router`, `server` → `server.rack`, `link-2` → `link`,
  `ticket-x` → `ticket`, `users` → `person.2`, `user-plus` → `person.badge.plus`, `key-round` →
  `key`, `hard-drive` → `internaldrive`, `octagon-x` → `xmark.octagon`, `images` →
  `photo.on.rectangle`, `bluetooth` / `bluetooth-off` → `dot.radiowaves.left.and.right` /
  `antenna.radiowaves.left.and.right.slash`, `unlink` → `personalhotspot.slash`, `timer-off` →
  `timer`, `history` → `clock.arrow.circlepath`, `plug` → `powerplug`, `globe` → `globe`.
  Without a Lucide counterpart: `questionmark.circle` (adding an account ended unconfirmed).
- `ios/PortcullisKit/Sources/COpaque/opaque` and `ios/PortcullisKit/Vendor/Clibsodium.xcframework`:
  the same vendored libopaque/liboprf sources and libsodium slices as the Expo module (refreshed
  by `third_party/opaque/vendor-ios.sh` for both). `Sources/PortcullisDevice/Vendor/Noise`:
  swift-noise (MIT), as in the Expo module.
