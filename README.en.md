# JustRemote

[简体中文](README.md) · English

Control your Mac from an iPhone or iPad. Switch between a full desktop and Single-Window Focus mode over Apple-native multi-stream QUIC and HEVC 4:4:4 streaming, use gestures and a keyboard, transfer files in either direction, or forward your phone’s microphone to your Mac. On a half-folded iPhone Duo, the Mac appears above the hinge, with a keyboard and trackpad below.

[Installation and pairing](#installation-and-pairing) · [Controls](#controls) · [Troubleshooting](#troubleshooting) · [Build from source](#build-from-source)

## Installation and pairing

JustRemote requires macOS 14 or later and iOS 18 or iPadOS 18 or later.

Both apps follow the system language by default. Choose English or Simplified Chinese under **Language** in the Mac menu bar panel or in the mobile app’s settings.

| Device | Installation |
| --- | --- |
| Mac | When a build is available, download the `.dmg` from [GitHub Releases](https://github.com/zju-SWJ/JustRemote/releases), open it and drag JustRemote to Applications. |
| iPhone or iPad | We plan to distribute the first beta through [TestFlight](https://testflight.apple.com/). Once you receive a JustRemote invitation, follow the link to install the beta. |

If there’s no Mac download yet or you don’t have a beta invitation, you can wait for testing to open or [build from source](#build-from-source).

### Connect for the first time

1. Connect both devices to the same Wi-Fi network. Open JustRemote on the Mac and click its menu bar icon.
2. When prompted, allow **Screen Recording** to see your Mac’s screen and **Accessibility** to control the pointer and keyboard.
3. Find the pairing QR code in the menu bar panel. If another device is connected, click **Pair Another Device…**.
4. Open JustRemote on your iPhone or iPad and tap **Scan QR Code**. Allow camera and local network access, then scan the code on your Mac. Next time, tap the saved Mac to reconnect.

Only one device can control a Mac at a time. Connecting from another paired device disconnects the first one. To switch back, tap the Mac on the first device.

Privacy mode turns on when you connect. Your Mac’s physical screen goes black. Press `⌃⌥⌘Esc` on the Mac to restore the display and local controls.

**The pairing code and link contain access credentials.** Keep them private. If you share either by mistake, click **Reset** in the Mac menu bar panel and pair your devices again.

## Controls

Use the mobile screen like a trackpad. Slide one finger to move the pointer over a target, then tap to select it.

| Gesture | Action |
| --- | --- |
| Slide or tap with one finger | Move the pointer or left-click |
| Tap, slide or pinch with two fingers | Right-click, scroll or zoom |
| Tap with three fingers | Show or hide the keyboard |
| Drag with three fingers | Move a window or select text |
| Swipe up, down or sideways with three fingers | Open Mission Control, show app windows or switch desktops |

**Full screen.** Drag the Edge Capsule and release it near the top, middle or bottom of either side, or at the top center. Tap the remote view to collapse it. Customize buttons, shortcuts and Single-Window Focus under **Settings → Edge Capsule**.

Expand the Edge Capsule and tap an app to bring it to the front—including apps pinned to the Mac Dock that aren’t running yet. Recently used apps appear first. Scroll to see more. In **Single-Window Focus** mode, the active window fits your mobile viewport and follows app switches automatically, while Launchpad, Mission Control and Spotlight temporarily pass through full screen and snap back cleanly. **Settings → Edge Capsule → Background Transparency** adjusts the backgrounds of both the controls and the app panel.

**Keyboard and shortcuts.** Both the system keyboard and half-folded deck include a contextual `⌘` shortcut bar, distinct left and right modifier keys, and hold-to-trigger shortcuts such as `fn` or Right `⌥ Option` for dictation.

**System audio and virtual microphone.** In addition to streaming Mac audio to your mobile device, you can install the bundled CoreAudio virtual microphone driver (`JustRemoteMic.driver`) on your Mac to use your iPhone or iPad as a Mac audio input.

**Half-folded iPhone Duo.** On iOS 27.1 or later, fold the device like a laptop to show the Mac above the hinge and a Touch Bar, five-row keyboard and trackpad below. Press `fn` for `F1–F12` or hide the keyboard for a larger trackpad. Folding the device like a book keeps the remote view full screen.

## Transfer files

Transfer one nonempty file at a time, up to 50 MiB (52,428,800 bytes). Compress folders before sending them.

| Direction | What to do | Where the file goes |
| --- | --- | --- |
| iPhone or iPad → Mac | Tap **Send File** in the Edge Capsule and select a file. Add the button under **Settings → Edge Capsule** if needed. On a half-folded Duo, tap **File** on the Touch Bar. | The Mac’s Downloads folder (`~/Downloads`). JustRemote renames the incoming file if the name is taken. |
| Mac → iPhone or iPad | Select one local file in Finder, press `⌘C`, then tap **Get** on the mobile device. | Choose **Save to Files** or another app in the share sheet. JustRemote removes its temporary copy when you dismiss the sheet. |

**Check which device is connected before copying.** The Mac sends the filename and size to the connected device. It sends the contents only when a client requests them. If the banner disappears or the file moves, copy it again in Finder.

## Troubleshooting

**Can’t find your Mac?** Check that JustRemote is running in the menu bar and that both devices allow local network access. Some guest networks isolate devices. Try scanning again on a network where devices can reach each other.

**Can see the screen but can’t click?** If you see **Input Locked**, tap the message to resume. On the Mac, check that JustRemote is enabled in **System Settings → Privacy & Security → Accessibility**.

**How do I regain local control?** In addition to `⌃⌥⌘Esc`, you can press `Esc` five times in two seconds on the Mac or click **Unlock** in the menu bar panel.

**Did a transfer time out?** If the Mac didn’t confirm a save, check Downloads before sending the file again. For a download to your mobile device, wait for the network to recover, copy the file again and tap **Get**.

**Connecting away from home?** Install [Tailscale](https://tailscale.com/) on both devices and join the same private network. Connect once more on the same local network so JustRemote can save the Mac’s Tailscale address. If a direct path isn’t available, Tailscale falls back to DERP (or your own Tailscale Peer Relay if configured). Skip this step for local use.

**How do I report a beta issue?** Send feedback through TestFlight. Include both app versions, device models, network type and steps to reproduce the problem. Remove private screen content, QR codes and pairing links before sending.

## Build from source

For the mobile app, use Xcode with the iOS 27.1 SDK or later to compile the hinge APIs. The Mac menu bar app fetches Sparkle 2 through Swift Package Manager.

Run the commands for your platform from the repository root.

```bash
# macOS
make macos
make test
make run     # Assemble and launch dist/JustRemote.app

# iOS / iPadOS Simulator
make ios-build
xcrun simctl list devices available
make ios-test IOS_DEST="platform=iOS Simulator,name=iPhone Air"
```

Replace the simulator name with one from the list. For a physical device, run `cp -n ios/Local.xcconfig.example ios/Local.xcconfig` and set your own `DEVELOPMENT_TEAM` and `JR_BUNDLE_ID_PREFIX` in the local file. Run `make ios-open`, select your device and press `⌘R`.

For a synthetic desktop, run `make run-mock PORT=8765 TOKEN=devtoken`. The mock host skips Bonjour advertising and Mac clipboard monitoring. Enter the host address, port and test token manually. Use the example token only in an isolated test environment.

| Area | Entry points |
| --- | --- |
| Mac capture, encoding, input and connections | [JustRemoteCore](macos/Sources/JustRemoteCore) · [Menu bar app](macos/Sources/JustRemoteApp) |
| Mobile sessions, decoding and controls | [Core](ios/JustRemoteiOS/Core) · [UI](ios/JustRemoteiOS/UI) |
| How the apps communicate | [Architecture](docs/ARCHITECTURE.md) · [Wire protocol](docs/PROTOCOL.md) |
| Mac packaging | `make bundle` assembles the app. `make dmg` creates the [disk image](scripts/release-dmg.sh). |

Git ignores local signing settings, `AppStore/` and `dist/`. Review `git status --short` and `git diff --cached` before committing. Keep signing credentials, private keys, real pairing information and personal screenshots out of the repository.

## License

JustRemote source code is available under the [GNU GPL v3.0](LICENSE). You’re welcome to build and modify it. Follow the license’s source distribution and copyright notice requirements when redistributing it. The copyright holder reserves the right to release under other licenses or distribute official builds through TestFlight and the App Store.

The Mac menu bar app uses Sparkle. Include the [third-party notices](docs/licenses/Sparkle.txt) for Sparkle and its components when distributing Mac installers.

Copyright © 2026 Wujie Sun.
