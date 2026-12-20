# JustRemote (轻远控) Architecture (`v3.0`)

JustRemote connects a macOS 14+ menu bar host to an iOS or iPadOS 18+ client. The host uses ScreenCaptureKit and VideoToolbox for video and a small Objective-C bridge for virtual displays. Only the macOS app links Sparkle 2. The Swift host engine and mobile app have no third-party package dependencies. The client adopts Liquid Glass on iOS 26+ and supports the iPhone Duo half-fold layout on iOS 27.1+.

---

## 1. High-Level System Architecture

```mermaid
flowchart LR
    subgraph Mac["macOS Host (JustRemote.app · AppKit NSStatusItem + SwiftUI · Swift 6 · Sparkle 2)"]
        SCK["ScreenCaptureKit / MockCapture\n(Retina CVPixelBuffer · Multi-Display, Single-Window & Virtual Display)"]
        VT["VideoToolbox HEVC / H.264\n(Zero-Copy Hardware · 0.8KB Retina Deltas · Annex-B)"]
        PNG["ImageIO Retina PNG\n(0.33ms Micro-Dirty Patch & 13ms Viewport Crisp · crispQueue)"]
        AUD["AudioToolbox AAC-LC\n(48kHz Stereo ADTS · Optional Auto-Mute Mac)"]
        PRIV["PrivacyCurtain"]
        Files["FileDropReceiver + clipboard file offers"]
        Net["NetworkDiscovery\n(Bonjour _justremote._tcp · LAN · AF_LINK MAC · Tailscale)"]
        WS["WebSocketServer\n(NWListener HTTP/1.1 + RFC 6455 + CryptoKit E2EE + Heartbeat Reaper)"]
        Input["InputInjector\n(CGEvent · CGScrollPhase · typePassword · NSCursor · Pasteboard · IOPM)"]
        UI["MenuBarView\n(justremote://pair QR · Bilingual · Status · Permissions)"]
        SCK --> VT --> WS
        SCK --> PNG --> WS
        SCK --> AUD --> WS
        WS <--> Input
        WS <--> PRIV
        WS <--> Files
        Net --> UI
        Net --> WS
    end

    subgraph Link["Direct Private Apple Transport"]
        LAN["LAN / Bonjour _justremote._tcp\n(600ms Probe · 60fps HEVC/H.264 · Zero HTTPS Needed · WoL)"]
        TS["Tailscale Fallback\n(WireGuard Direct / DERP · Auto-Synced IP)"]
    end

    subgraph iOS["Native iOS / iPadOS App (JustRemoteiOS · SwiftUI + UIKit · 0 Deps)"]
        Disc["BonjourBrowser + HostStore + WakeOnLAN\n(AirDrop-Style Discovery · Camera QR Pair · Auto WoL)"]
        Client["RemoteClient + E2EESession + KeychainStore\n(NWConnection + NWProtocolWebSocket · TCP_NODELAY · AES-256-GCM)"]
        Dec["HardwareVideoDecoder + AudioPlayer\n(Zero-Copy Direct Fast Path → AVSampleBufferDisplayLayer + AVAudioEngine)"]
        Canvas["Edge-to-Edge RemoteCanvasContainer\n(Video Layer + Zero-COW Micro-Patch & Crisp CALayers + 120Hz Cursor + PiP)"]
        Gest["MacGestureEngine + NativeKeyboardRouter\n(1/2/3/4-Finger + Taptic + Hardware Keyboard/Mouse + Observe-Only)"]
        Hinge["UIHingeInteraction (iOS 27.1+ iPhone Duo)\n(Auto Half-Fold → 5-Row ANSI MacBook Deck + Multi-finger Trackpad)"]
        Disc --> Client
        Client --> Dec --> Canvas
        Gest --> Client
        Client <--> Share["SessionView file picker + share sheet"]
        Hinge --> Canvas
    end

    WS <--> LAN <--> Client
    WS <--> TS <--> Client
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
│   ├── Sources/CGVirtualDisplayShim/ # Objective-C bridge to CGVirtualDisplay
│   ├── Sources/JustRemoteCore/ # Host engine (RemoteEngine, HardwareVideoEncoder,
│   │                           # FrameCodec, AudioEncoder, VirtualDisplayManager, PrivacyCurtain,
│   │                           # FileDropReceiver, InputInjector, WebSocketServer, E2EESession,
│   │                           # NetworkDiscovery, AuthStore, ProtocolModels)
│   ├── Sources/JustRemoteApp/  # Native NSStatusItem/NSPopover SwiftUI menu bar app + Sparkle 2 + --headless/--mock CLI
│   └── Tests/JustRemoteCoreTests/
├── ios/
│   ├── Config.xcconfig         # Default JR_BUNDLE_ID_PREFIX + includes optional Local.xcconfig
│   ├── Local.xcconfig.example  # Contributor signing/Bundle ID template (Local.xcconfig gitignored)
│   ├── JustRemoteiOS.xcodeproj # App and unit tests (iOS 27.1+ SDK, deployment target 18.0)
│   ├── JustRemoteiOS/
│   │   ├── App/                # JustRemoteiOSApp (URL scheme justremote://pair)
│   │   ├── Core/               # ProtocolModels, E2EESession, KeychainStore, BonjourBrowser,
│   │   │                       # HostStore, WakeOnLAN, RemoteClient, HardwareVideoDecoder,
│   │   │                       # AudioPlayer, MacGestureEngine, NativeKeyboardRouter, L10n,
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

### 2.1 Zero-Copy `VideoToolbox` → `AVSampleBufferDisplayLayer` + Micro-Dirty & Viewport Retina PNG
- **Mac Encoder (`HardwareVideoEncoder.swift`)**: Feeds `ScreenCaptureKit` `CVPixelBuffer` directly through GPU `VTPixelTransferSession` into Apple Silicon `VTCompressionSession` (`EnableHardwareAcceleratedVideoEncoder = true`, `RealTime = true`, `AllowFrameReordering = false`, 4.0s GOP, adaptive 10–12 Mbps @ 2400px LAN / 2–3 Mbps @ 1440px Tailscale). Prefers **hardware HEVC (`kCMVideoCodecType_HEVC`, `encoding = 5`, inline VPS+SPS+PPS)** (~800 B Retina deltas) with seamless **H.264 (`encoding = 4`, inline SPS+PPS)** fallback. Even `--mock` exercises real `CVPixelBuffer`s through `VTCompressionSession`.
- **Direct iOS Fast Path (`RemoteClient.swift`, `HardwareVideoDecoder.swift`)**: Post-auth `E2EESession.open()` runs on serial `wsQueue` (preserving strict monotonic `seq` order), `BinaryFrameParser` slices payloads with zero copy (`startIndex == 32`), and `HardwareVideoDecoder` writes 4-byte Big-Endian NALU lengths directly into `CMBlockBufferGetDataPointer` in one pass and enqueues onto **`AVSampleBufferDisplayLayer.sampleBufferRenderer`** directly on `decodeQueue` (**59/60 video frames/sec and all 47Hz AAC audio packets never touch Main Thread!**). Automatically flushes and emits a throttled `requestKeyframe` on foreground resume or decode interruption.
- **Zero-Blur Micro-Dirty Lossless PNG (`frameType = 4`) & Viewport Crisp-Up (`frameType = 2`)**:
  - When a settled screen sees a tiny localized change (`<= 15%` area: cursor blink, typing, hover), Mac crops native Retina pixels and sends a `0.33 ms` (~`2.9 KB`) lossless PNG patch (`frameType = 4`), composited on a lightweight zero-COW child `CALayer` without blurring the crisp overlay.
  - When large motion or pinch-zoom settles (~140–160ms), Mac emits a `frameType = 2` Retina lossless PNG viewport tile (`~13.6 ms`, `IMAGEIO_PNG_FILTER_SUB`, dedicated `crispQueue`, Q=0.92 JPEG budget fallback at 450 KB Tailscale / 900 KB LAN).
- **System Audio (`frameType = 5`) & Adaptive Virtual Display (`CGVirtualDisplay`)**:
  - Optional 48kHz stereo `AudioToolbox` AAC-LC ADTS streaming (`AVAudioEngine` + `AVAudioPlayerNode` with generation-guarded `<= 120 ms` jitter cap) and automatic temporary Mac speaker mute (always restored on disable, disconnect, or `stop()`).
  - Automatic 2× Retina HiDPI `CGVirtualDisplay` matching the client's exact aspect ratio (zero letterboxing/black bars), dynamically resized on rotation/fold and cleanly destroyed on disconnect or quit.
- **Triple Fail-Safe Privacy Curtain (`PrivacyCurtain.swift`)**:
  - Covers physical Mac displays with an `SCContentFilter`-excluded pure-black window + `CGEventTap` local input guard passing only remote events (`eventSourceUserData == 0x4A524D54`).
  - Immediately unlocked via `⌃⌥⌘Esc`, 5× rapid `Esc` (within 2s), Mac menu bar 1-click button, last-client disconnect, or `RemoteEngine.stop()`, pushing live `privacyState` notifications to iOS/iPadOS.

### 2.2 Discovery, pairing, encrypted sessions and file transfer (`v1.5`)
- **Bonjour (`_justremote._tcp`) & Direct Camera QR Pairing**: macOS advertises via `NWListener.Service`; iOS/iPadOS `NWBrowser` discovers LAN Macs live. Scanning the Menu Bar QR code launches `JustRemoteiOS` via `justremote://pair?...`. `AuthStore.pairingURL(mode: .auto)` prefers LAN, omits stopped Tailscale IPs, and attaches optional primary `mac=` (`AF_LINK`) for zero-config Wake-on-LAN.
- **Zero-Cert End-to-End Security (`v1.3`, 100% Apple `CryptoKit` + `Security.framework`)**:
  - 192-bit `SecRandomCopyBytes` pairing token (`0600` local file on Mac, iOS Keychain `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` on iPhone/iPad), rotatable with 1 click (`重置`) disconnecting all clients immediately.
  - Legacy plaintext `/ws?token=` and `/api/info?token=` are disabled by default (`403 Forbidden`).
  - **`GET /ws?v=1.3` Mutual-Auth + PFS Handshake** over `NWConnection` + `NWProtocolWebSocket`: ephemeral `Curve25519` ECDH + `HKDF<SHA256>` derives directional `c2sKey` / `s2cKey`, mutually verified via `HMAC-SHA256`, followed by hardware **`AES-256-GCM`** framing (`[1B innerOpcode][8B BE seq][ciphertext][16B tag]`) with strict monotonic replay protection and per-IP auth rate limiting (`10 failures / 60s` → `429` / WS `4029`).
- **Stage 2 Apple Magic Capabilities (`v1.5`)**:
  - **Face ID / Touch ID Direct Password Typing (`typePassword`)**: Per-host `SecAccessControl(.biometryCurrentSet)` Keychain storage on iOS/iPadOS; typed directly via `CGEvent` keystrokes on Mac with zero `NSPasteboard` touch and zero logging (works on Lock Screen & `sudo`).
  - **Bidirectional Encrypted Image Clipboard (`frameType = 6` + `clipboardImageSet`, `<= 6 MiB` PNG)** with concealed/transient filtering, SHA-256 deduplication, and `changeCount` anti-echo guard.
  - **Mobile to Mac (`fileDrop`)**. The client reads a selected file in chunks of up to 512 KiB. `FileDropReceiver` checks the chunk sequence, declared length and optional SHA-256 digest before moving the temporary file to `~/Downloads`. It sanitizes the filename and resolves collisions. The client waits for `fileDropResult`.
  - **Mac to mobile (`fileFetch`)**. The Mac advertises a copied file’s name, size and offer ID to connected clients. Tapping **Get** requests the contents. `RemoteClient` checks chunk order, chunk count, byte count and the optional digest before presenting the share sheet. It discards incomplete downloads on failure, disconnect or inactivity (15 seconds by default).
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
- **120Hz Decoupled Native Cursor, Hardware Keyboard/Mouse & PiP**: `SCStreamConfiguration.showsCursor = false` when `decoupledCursor: true`; iOS renders 8 native vector macOS cursors at 120Hz; supports Bluetooth/Magic Keyboard (`NativeKeyboardRouter` full ANSI + `Home/End/PageUp/Down/F1–F12`), `GCMouse` pointer lock, and background **Picture-in-Picture (`AVPictureInPictureController`)** monitoring (`setPiPMode`).

---

## 3. Native iPhone / iPad & iPhone Duo Ergonomics

1. **Full-Screen Mode (iPhone / iPad / iPhone Duo outer display or unfolded)**:
   - `UnifiedFloatingPill` in `FloatingQuickDock.swift` provides customizable compact and expanded controls. Touching the remote canvas collapses the expanded controls.
   - The capsule snaps to seven positions, three along each side and one at the top center. It remembers the selected position across layout changes.
2. **Physical Half-Fold Hover Mode (`UIHingeInteraction`, `API_AVAILABLE(ios(27.1))` on iPhone Duo)**:
   - Automatically detects horizontal physical half-fold (`hinge.status == .partiallyOpen`) and exits immediately when unfolded — respecting `UIViewReservedRegion` (`.division` / `.occlusion`).
   - The upper half shows the remote Mac without the floating capsule.
   - `HoverMacBookDeck.swift` places a Touch Bar, five-row ANSI keyboard and multi-finger trackpad below the hinge. The `fn` key exposes F1–F12. Hiding the keyboard gives the trackpad more space.
3. **Apple First-Party Continuity & Polish**:
   - Progressive **Liquid Glass** (`.glassEffect(.regular, in: Capsule())` / `GlassEffectContainer` on iOS 26+, `.ultraThinMaterial` fallback on iOS 18–25).
   - Native AppKit `NSStatusItem` + `NSPopover` on macOS (zero nested boxes, `Text(verbatim:)` port formatting, procedural separated two-wing vector `AppIcon` & monochrome `MenuBarIcon`, live `跟随系统 / 中文 / English` switching, and honest `—` telemetry until measured).
