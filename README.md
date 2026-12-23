# NetBirdMac

A lightweight, native macOS menu bar app for [NetBird](https://netbird.io). It's a
replacement for NetBird's own menu bar app (`netbird-ui`), written in Swift and
SwiftUI. It has no webview and no bundled runtime.

|                        | NetBirdMac | NetBird's `netbird-ui` |
| ---------------------- | ---------- | ---------------------- |
| App binary             | 3.7 MB per architecture | 28 MB |
| Memory (idle, footprint) | ~27 MB   | ~49 MB, plus a WebKit process when its window opens |
| UI                     | AppKit/SwiftUI menu | Wails + webview |

Good for 8 GB Macs, and for anyone who'd rather their VPN tray not run a browser
engine.

NetBirdMac is an **unofficial** client. It isn't made or supported by NetBird
GmbH. It talks to the same `netbird` daemon the official app uses, over the
daemon's local socket, so the daemon does all the networking and NetBirdMac
only shows and controls it.

## What it does

- Status in the menu bar, using NetBird's own icons. Connect and Disconnect.
  Sign-in through your browser (SSO).
- Profiles: switch between profiles (e.g. work and home) from the menu. Add,
  edit, rename and remove them in Settings.
- Per profile: management URL, connect on startup, use routes from the network,
  use NetBird DNS, block LAN access (for when this Mac is a router or exit node).
- Session expiry: a warning before your session expires, with **Extend now**.
  It opens only your browser, never a window. There's also *Extend Session…* in
  the menu.
- Notifications for the daemon's events (DNS, network, sign-in), filtered and
  worded like NetBird's own app. A DNS warning is replaced by its recovery
  notice instead of piling up.
- Debug bundle for NetBird support, open at login, and self-update from this
  repo's releases (signed and notarized builds only).

## What it doesn't do

NetBirdMac covers what you need day to day. It leaves out these settings on
purpose:

- the SSH and VNC servers and their options
- Rosenpass / post-quantum, lazy connections, network monitor
- interface name, WireGuard port, MTU, pre-shared key
- the exit-node picker (exit nodes follow the server's route settings) and the
  admin dashboard link

To change those, use the `netbird` CLI (`netbird up --help`, `netbird service`),
or set them once in NetBird's own app and quit it. The daemon keeps them, and
NetBirdMac leaves them alone.

## Install

1. Install NetBird itself: https://docs.netbird.io/get-started/install/macos
   (NetBirdMac needs its daemon).
2. Download `NetBirdMac-<version>.dmg` from
   [Releases](https://github.com/alokdhir/NetBirdMac/releases), open it and
   drag NetBirdMac to Applications. It's signed with a Developer ID and
   notarized by Apple, and it runs on Apple silicon and Intel Macs with macOS 15
   or later.
3. Quit NetBird's own menu bar app, so you don't get two birds. You can turn off
   its start at login in System Settings → General → Login Items.

NetBirdMac checks this repo's releases once a day and asks before it updates.
To check yourself: Settings → About → Check Now.

## Build from source

Needs Xcode (or the Swift 6 toolchain) and macOS 15.

    git clone https://github.com/alokdhir/NetBirdMac
    cd NetBirdMac
    ./build.sh        # builds, signs, installs to ~/Applications

`nbstat` is a small CLI against the same daemon API (`swift run nbstat`,
`--selftest`). A copy built from source never checks by itself or
replaces itself. Settings → About → Check Now tells you when a release is out.

gRPC comes from [NWgRPC](https://github.com/alokdhir/NWgRPC), a small gRPC
client on Network.framework, written for this app instead of grpc-swift/SwiftNIO.
That's what keeps the binary at 3.7 MB.

## Credits and licenses

- **NetBird** (https://github.com/netbirdio/netbird) by NetBird GmbH: the daemon
  this app controls. Its API definition (`Sources/NetBirdCore/Generated/daemon.proto`)
  and the menu bar and app icons are NetBird's, used under the BSD-3-Clause
  license (the icons scaled and cropped to fit). See `Sources/NetBirdCore/Generated/LICENSE-NetBird`
  and `Sources/NetBirdMac/Resources/LICENSE-NetBird-icons`. "NetBird" and its
  logo are NetBird GmbH's. This project isn't affiliated with or endorsed by
  them.
- Everything else: MIT, © 2026 Alok Dhir. See `LICENSE`.
