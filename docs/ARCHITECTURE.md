# JustRemote (轻远控) Architecture (`v3.0`)

JustRemote connects a macOS 14+ menu bar host to an iOS or iPadOS 18+ client. The host uses ScreenCaptureKit and VideoToolbox for video and a small Objective-C bridge for virtual displays. Only the macOS app links Sparkle 2. The Swift host engine and mobile app have no third-party package dependencies. The client adopts Liquid Glass on iOS 26+ and supports the iPhone Duo half-fold layout on iOS 27.1+.

---

## 1. High-Level System Architecture

```mermaid
flowchart LR
    subgraph Mac["macOS Host (JustRemote.app · AppKit NSStatusItem + SwiftUI · Swift 6 · Sparkle 2)"]
        SCK["ScreenCaptureKit / MockCapture\n(Retina CVPixelBuffer · Multi-Display, Single-Window & Virtual Display)"]
        VT["VideoToolbox HEVC 4:4:4 / H.264\n(Hardware preferred · Annex-B)"]
        CRISP["QOI+LZFSE / ImageIO Retina PNG\n(Lossless Patches · Viewport Tiles)"]
        AUD["AudioToolbox AAC-LC + VirtualMicBridge\n(48kHz Stereo S2C · JustRemoteMic.driver C2S)"]
        PRIV["PrivacyCurtain"]
        Files["FileDropReceiver + clipboard file offers"]
        Net["NetworkDiscovery\n(Bonjour _justremote._tcp · LAN · AF_LINK MAC · Tailscale)"]
        Trans["QUICServer + WebSocketServer\n(NWProtocolQUIC 4-Stream TLS 1.3 · WS v1.3 AES-256-GCM · Heartbeat Reaper)"]
        Input["InputInjector\n(CGEvent · CGScrollPhase · typePassword · NSCursor · Pasteboard · IOPM)"]
        UI["MenuBarView\n(justremote://pair QR · Bilingual · Status · Permissions)"]
        SCK --> VT --> Trans
        SCK --> CRISP --> Trans
        AUD <--> Trans
        Trans <--> Input
        Trans <--> PRIV
        Trans <--> Files
        Net --> UI
        Net --> Trans
    end

    subgraph Link["Direct Private Apple Transport"]
        LAN["LAN / Bonjour _justremote._tcp\n(Parallel Probe · 4-Stream QUIC / WS · 60fps HEVC 4:4:4 · WoL)"]
        TS["Tailscale Fallback\n(WireGuard Direct / Peer Relay / DERP · Auto-Synced IP)"]
    end

    subgraph iOS["Native iOS / iPadOS App (JustRemoteiOS · SwiftUI + UIKit · 0 Deps)"]
        Disc["BonjourBrowser + HostStore + WakeOnLAN\n(AirDrop-Style Discovery · Camera QR Pair · Auto WoL)"]
        Client["RemoteClient + QUICTransportClient / WebSocketTransportClient\n(NWProtocolQUIC 4-Stream · NWProtocolWebSocket v1.3 · KeychainStore)"]
        Dec["HardwareVideoDecoder + AudioPlayer + PhoneMicStreamer\n(AVSampleBufferDisplayLayer · AVAudioEngine · 48kHz Mic Uplink)"]
        Canvas["Edge-to-Edge RemoteCanvasContainer\n(Video Layer + QOI+LZFSE/PNG Micro-Patch & Crisp CALayers + Local Cursor + PiP)"]
        Gest["MacGestureEngine + NativeKeyboardRouter\n(1/2/3/4-Finger + Taptic + Hardware Keyboard/Mouse + Observe-Only)"]
        Hinge["UIHingeInteraction (iOS 27.1+ iPhone Duo)\n(Auto Half-Fold → 5-Row ANSI MacBook Deck + Multi-finger Trackpad)"]
        Disc --> Client
        Client <--> Dec --> Canvas
        Gest --> Client
        Client <--> Share["SessionView file picker + share sheet"]
        Hinge --> Canvas
    end

    Trans <--> LAN <--> Client
    Trans <--> TS <--> Client
```

### Repository Layout

```text
JustRemote/
├── docs/
│   ├── ARCHITECTURE.md         # This engineering blueprint (v3.0)
│   ├── PROTOCOL.md             # HTTP + WebSocket message formats (v1.5)
│   └── licenses/Sparkle.txt    # Third-party notices for the macOS app
├── macos/
│   ├── Package.swift           # Swift 6: JustRemoteCore + JustRemoteApp + Tests
│   ├── Driver/JustRemoteMic/   # Zero-dep C11 CoreAudio AudioServerPlugIn (hidden Output Sink + visible Virtual Mic, lock-free SPSC ring)
│   ├── Sources/CGVirtualDisplayShim/ # Objective-C bridge to CGVirtualDisplay
│   ├── Sources/JustRemoteCore/ # Host engine (RemoteEngine, HardwareVideoEncoder,
│   │                           # FrameCodec, AudioEncoder, VirtualMicBridge, VirtualDisplayManager, WindowFocusManager,
│   │                           # MacOSWindowingHelpers, InputFocusProbe, PrivacyCurtainController, AppSwitcher,
│   │                           # FileDropReceiver, InputInjector, WebSocketServer, QUICServer, NetworkDiscovery,
│   │                           # AuthStore, ProtocolModels; plus cross-platform single-source files shared with iOS:
│   │                           # DiagnosticLog, E2EESession, QUICWire, HostNotice)
│   ├── Sources/JustRemoteApp/  # Native NSStatusItem/NSPopover SwiftUI menu bar app + Sparkle 2 + --headless/--mock CLI
│   └── Tests/JustRemoteCoreTests/
├── ios/
│   ├── Config.xcconfig         # Default JR_BUNDLE_ID_PREFIX + includes optional Local.xcconfig
│   ├── Local.xcconfig.example  # Contributor signing/Bundle ID template (Local.xcconfig gitignored)
│   ├── JustRemoteiOS.xcodeproj # App and unit tests (iOS 27.1+ SDK, deployment target 18.0; compiles shared
│   │                           # DiagnosticLog, E2EESession, QUICWire, HostNotice directly from macos/Sources/JustRemoteCore)
│   ├── JustRemoteiOS/
│   │   ├── App/                # JustRemoteiOSApp (URL scheme justremote://pair)
│   │   ├── Core/               # ProtocolModels, KeychainStore, BonjourBrowser, HostStore, WakeOnLAN,
│   │   │                       # RemoteClient, QUICTransportClient, WebSocketTransportClient, HardwareVideoDecoder,
│   │   │                       # AudioPlayer, AudioSessionLifecycle, PhoneMicStreamer, MacGestureEngine,
│   │   │                       # NativeKeyboardRouter (incl. HardwareKeyMapper & ANSIKeyMap), L10n,
│   │   │                       # ConnectMacIntent, VoiceDictationEngine
│   │   ├── UI/                 # DiscoveryView, QRScannerView, SessionView, FloatingQuickDock,
│   │   │                       # RemoteCanvasContainer, HoverMacBookDeck, ControlSheets,
│   │   │                       # NativeKeyboardInputView, GlassSupport
│   │   └── Resources/          # Info.plist, Assets.xcassets (procedural vector AppIcon)
│   └── JustRemoteiOSTests/
├── scripts/
│   ├── bundle-app.sh           # Generates icons and assembles the signed macOS app
│   └── release-dmg.sh          # Creates a disk image with optional notarization
├── LICENSE                     # GNU General Public License v3.0 (GPLv3)
├── Makefile
└── README.md
```

---

## 2. Apple-Exclusive Systems Engineering

### 2.1 VideoToolbox, local rendering and viewport detail
- The Mac captures BGRA in sRGB (`captureResolution = .best`, `queueDepth = 4`, live `SCStreamFrameInfo` content-rect/scale updates) and uses `VTPixelTransferSession` to convert to full-range sRGB YCbCr (`444f` HEVC 4:4:4 when negotiated and hardware-supported, `xf22` HEVC 4:2:2 10-bit fallback, or `420f` HEVC/H.264), scaling if necessary. VideoToolbox prefers hardware encoding with real-time mode, `AllowOpenGOP = false`, `MaxFrameDelayCount = 0`, no frame reordering, and Quality+`DataRateLimits` VBR at high bitrates. Lossless crisp tiles and micro-dirty patches use zero-dependency `QOI+LZFSE` (`encoding = 7`) directly from `CVPixelBuffer` when negotiated (with PNG fallback for older clients).
- [AdaptiveLinkController](../macos/Sources/JustRemoteCore/RemoteEngine.swift) is transport-agnostic in steady state: route hints only seed cold-start bitrate (24 Mbps on LAN and direct Tailscale, 6 Mbps on relayed Tailscale) before the first ACK arrives, capped at 60 Mbps and sampled at 1 Hz. Active burst delivery spans, large crisp-tile ACKs (`>= 64 KB`), and post-encode/pre-decode `recvTimeUs` relative one-way queuing delay (single `> 35 ms` spike or 2 consecutive `> 25 ms` frames) drive live bitrate so even static reading screens and 200ms bursts reach true link capacity without bufferbloat. The in-flight window scales continuously via BDP (`3–8` frames) with `disableAckStretching = true` on TCP. Video quality (`0.72–0.97`), crisp budgets (`500 KB–8.0 MB`), micro-patch caps (`110–600 KB`), and crisp resolution (`3840 px` at `>= 6 Mbps`) scale continuously from live bitrate without transport caps, while 4s hysteresis guards video encoder resizes (`1440 / 1920 / 2880 / 3840 px`) and unzoomed sources >1.35× client OLED pixels are capped cleanly.
- Sustained low delivery with repeated skips can reduce the target. Once video flows smoothly, the controller can recover the previous target even if a smaller resolution uses less bandwidth. Quiet periods do not raise the target. Resolution changes require a sustained change in conditions.
- VideoToolbox adjusts quantization to meet the live bitrate target. A resolution change can recreate the encoder. Bitrate changes reuse the session. The encoder keeps real frame spacing during ordinary ACK pacing and excludes stalled time from its bitrate budget. This changes only the encoder clock. The wire timestamp remains the capture time.
- The host sets VideoToolbox’s maximum keyframe interval to `Int32.max` to avoid periodic bursts. Startup, encoder recreation, failed encodes or sends, and client recovery requests can produce keyframes. VideoToolbox can still choose one independently.
- On iOS, `HardwareVideoDecoder` converts Annex-B access units into length-prefixed samples. The direct path submits samples on the decode queue to `AVSampleBufferDisplayLayer.sampleBufferRenderer`. Submission and presentation are separate events. During display adaptation the canvas can lay out the matching aspect ratio before the transition overlay fades. It ignores temporary mismatched dimensions to preserve the zoomed viewport.
- The Mac keeps one authenticated control session. A new connection takes over after authentication. The host releases held inputs, cancels file transfers for the old session and reuses the running capture or waits for it to start. The previous client stops reconnecting.
- Each session reuses one timer for viewport refreshes on `crispQueue`. iOS layers them over video and can apply small lossless PNG patches without replacing the whole image. [Frame types and scheduling](PROTOCOL.md#34-backpressure--crisp-up-state-machine) describe the conditions for updates.
- **System Audio (`frameType = 5`) & Adaptive Virtual Display (`CGVirtualDisplay`)**:
  - Optional 48kHz stereo `AudioToolbox` AAC-LC ADTS streaming (`AVAudioEngine` + `AVAudioPlayerNode` with generation-guarded `<= 120 ms` jitter cap) and automatic temporary Mac speaker mute (always restored on disable, disconnect, or `stop()`).
  - Automatic 2× Retina HiDPI `CGVirtualDisplay` sized to the client viewport with even logical dimensions bounded to 380–1920. It adapts to rotation, folding, and continuous display scale (`50%–125%`), and is removed when the client disconnects without a replacement or the host stops.
- **Single-Window Focus Mode (`WindowFocusManager.swift`)**:
  - Peer view mode (`完整桌面` ↔ `单窗专注`) that snapshots each focused window's pre-focus `(origin, size)` once via Accessibility (`AXUIElement`), fits it to the phone's viewport proportions (`ignoreShadowsSingleWindow = true`, proportionally expanding narrow portrait virtual displays when an app's minimum width exceeds display width), automatically follows frontmost app switches (`activateApp` / `⌘Tab`), temporarily passes through full-display capture for macOS overlays (`Apps.app` / `Launchpad.app`, Mission Control, App Exposé, Show Desktop, and `⌘Space` Spotlight) while preserving overlay state across rotation/resize, ignoring launcher/overlay bundle IDs, and snapping back cleanly on app launch, toggle, `Escape`, `Return`, or click dismiss, and guarantees frame restoration on exit, target switch, disconnect, `stop()`, or app termination.
- **Triple Fail-Safe Privacy Curtain (`PrivacyCurtainController.swift`)**:
  - Covers physical Mac displays with an `SCContentFilter`-excluded pure-black window + `CGEventTap` local input guard passing only remote events (`eventSourceUserData == 0x4A524D54`).
  - Immediately unlocked via `⌃⌥⌘Esc`, 5× rapid `Esc` (within 2s), Mac menu bar 1-click button, session end, or `RemoteEngine.stop()`, pushing live `privacyState` notifications to iOS/iPadOS.

### 2.2 Discovery, pairing, encrypted sessions and file transfer (`v1.5`)
- **Bonjour (`_justremote._tcp`) & Direct Camera QR Pairing**: macOS advertises via `NWListener.Service`; iOS/iPadOS `NWBrowser` discovers LAN Macs live. Scanning the Menu Bar QR code launches `JustRemoteiOS` via `justremote://pair?...`. `AuthStore.pairingURL(mode: .auto)` prefers LAN, omits stopped Tailscale IPs, and attaches optional primary `mac=` (`AF_LINK`) for zero-config Wake-on-LAN.
- **Zero-Cert End-to-End Security (`v1.3`, 100% Apple `CryptoKit` + `Security.framework`)**:
  - 192-bit `SecRandomCopyBytes` pairing token (`0600` local file on Mac, iOS Keychain `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` on iPhone/iPad), rotatable with 1 click (`重置`) disconnecting the active client immediately.
  - Legacy plaintext `/ws?token=` and `/api/info` are permanently disabled (`403 Forbidden`, `e2ee_required`).
  - **`NWProtocolQUIC` 4-Stream Primary Transport (`QUICServer.swift` / `QUICTransportClient.swift`) + WebSocket Fallback**: Ephemeral EC P-256 TLS 1.3 identity (pure in-memory `SecKeyCreateWithData` + `SecIdentityCreate`, zero keychain files or prompts) pinned by leaf DER SHA-256 and cryptographically bound to `pairingToken` via mutual `HMAC-SHA256` (`quicChallenge` → `quicAuth` → `quicAuthOk`). Multiplexes **4 independent bidirectional streams** (`0x01` Control, `0x02` Video, `0x03` Crisp/File, `0x04` Audio) with zero TCP Head-of-Line blocking, silently falling back to `v1.3` WebSocket within 1.5s whenever UDP is unavailable.
  - **`GET /ws?v=1.3` Mutual-Auth + PFS Handshake** over `NWConnection` + `NWProtocolWebSocket`: ephemeral `Curve25519` ECDH + `HKDF<SHA256>` derives directional `c2sKey` / `s2cKey`, mutually verified via `HMAC-SHA256`, followed by hardware **`AES-256-GCM`** framing (`[1B innerOpcode][8B BE seq][ciphertext][16B tag]`) with strict monotonic replay protection and per-IP auth rate limiting (`10 failures / 60s` → `429` / WS `4029`).
- **Stage 2 Apple Magic Capabilities (`v1.5`)**:
  - **Face ID / Touch ID Direct Password Typing (`typePassword`)**: Per-host `SecAccessControl(.biometryCurrentSet)` Keychain storage on iOS/iPadOS; typed directly via `CGEvent` keystrokes on Mac with zero `NSPasteboard` touch and zero logging (works on Lock Screen & `sudo`).
  - **Encrypted Phone → Mac Text & Image Clipboard (`clipboardSet` / `clipboardImageSet`, `<= 6 MiB` PNG)**: Explicit one-tap paste from iPhone/iPad into Mac. Unsolicited Mac → iPhone background text/image clipboard pushes are disabled so routine Mac copying never overwrites `UIPasteboard.general`; Finder `⌘C` on-demand file offers remain active.
  - **Mobile to Mac (`fileDrop`)**. The client reads a selected file in chunks of up to 512 KiB. `FileDropReceiver` checks the chunk sequence, declared length and optional SHA-256 digest before moving the temporary file to `~/Downloads`. It sanitizes the filename and resolves collisions. The client waits for `fileDropResult`.
  - **Mac to mobile (`fileFetch`)**. The Mac advertises a copied file’s name, size and offer ID to the connected client. Tapping **Get** requests the contents. `RemoteClient` checks chunk order, chunk count, byte count and the optional digest before presenting the share sheet. It discards incomplete downloads on failure, disconnect or inactivity (15 seconds by default).
  - Both directions allow one nonempty file of up to 50 MiB per transfer. Check the two capabilities independently. See the [wire protocol](PROTOCOL.md) for message examples and compatibility rules.
  - **Zero-Config LAN Wake-on-LAN + Auto-Sync Tailscale IP**: `hello` auto-syncs `macAddress` (broadcasting 102B UDP `SO_BROADCAST` Magic Packet automatically on failed LAN probe) and newly installed `tailscaleIP` (zero QR re-scanning needed).
  - **Observe-Only Mode (`isObserveOnly`)**: Disables all remote pointer/keyboard/action injection while keeping local pinch-zoom and stream controls active, paired with a 1-tap bottom Liquid Glass resume pill.

### 2.3 Mac-Identical 1/2/3/4-Finger Trackpad Gestures & Native Input
- **Zero iOS Gesture Hijacking**: `RemoteCanvasContainer` (`UIViewController`) sets `prefersStatusBarHidden = true`, `prefersHomeIndicatorAutoHidden = true`, `preferredScreenEdgesDeferringSystemGestures = .all`, and `editingInteractionConfiguration = .none` (disabling iOS's 3-finger Undo/Copy/Paste HUD).
- **Unified Mac Trackpad Gesture Engine (`MacGestureEngine.swift`)** + Taptic Engine:
  - **1 finger**: velocity-accelerated trackpad cursor (or Direct-Touch mode), tap = left click, rapid double-tap = native `clickCount: 2`, double-tap-hold = drag.
  - **2 fingers**: tap = right click, drag = smooth scroll with authentic Apple `CGScrollPhase` & `CGMomentumScrollPhase` inertia (matching Mac natural scroll direction automatically), pinch = smooth canvas zoom (`1x–4x`).
  - **3 fingers**: 3-finger drag (`三指拖移`), swipe up (`missionControl`), swipe down (`appExpose`), swipe left/right (`spaceLeft`/`spaceRight`).
  - **4 fingers**: pinch/grab inward (`launchpad`), spread outward (`showDesktop`).
- **Local cursor, hardware input and PiP**. When the client requests a decoupled cursor, the Mac hides the captured cursor and iOS draws it locally. The client supports Bluetooth/Magic Keyboard (`NativeKeyboardRouter.swift`, including `HardwareKeyMapper` and `ANSIKeyMap` for full ANSI + distinct left/right modifiers + `Home/End/PageUp/Down/F1–F12`), `GCMouse` pointer lock, and background **Picture-in-Picture (`AVPictureInPictureController`)** monitoring (`setPiPMode`).

---

## 3. Native iPhone / iPad & iPhone Duo Ergonomics

1. **Full-Screen Mode (iPhone / iPad / iPhone Duo outer display or unfolded)**:
   - `UnifiedFloatingPill` in `FloatingQuickDock.swift` provides customizable compact and expanded controls. Touching the remote canvas collapses the expanded controls.
   - The capsule snaps to seven positions, three along each side and one at the top center. It remembers the selected position across layout changes.
2. **Physical Half-Fold Hover Mode (`UIHingeInteraction`, `API_AVAILABLE(ios(27.1))` on iPhone Duo)**:
   - The keyboard deck appears only when the hinge is partially open and UIKit reports an active horizontal `.division` during layout. A vertical or absent division keeps the remote view full screen.
   - The upper half shows the remote Mac without the floating capsule.
   - `HoverMacBookDeck.swift` places a Touch Bar, five-row ANSI keyboard and multi-finger trackpad below the hinge. The `fn` key exposes F1–F12. Hiding the keyboard gives the trackpad more space.
3. **Apple First-Party Continuity & Polish**:
   - The capsule uses `.glassEffect` on iOS 26+ and `.ultraThinMaterial` on earlier supported versions. The transparency slider adjusts the background independently of the controls.
   - Native AppKit `NSStatusItem` + `NSPopover` on macOS (zero nested boxes, `Text(verbatim:)` port formatting, procedural separated two-wing vector `AppIcon` & monochrome `MenuBarIcon`, live `跟随系统 / 中文 / English` switching, and honest `—` telemetry until measured).
