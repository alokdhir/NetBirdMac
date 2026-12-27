# NetBirdMac

A lightweight, native macOS menu bar app for [NetBird](https://netbird.io). It's a
replacement for NetBird's own menu bar app (`netbird-ui`), written in Swift and
SwiftUI. It has no webview and no bundled runtime.

|                        | NetBirdMac | NetBird's `netbird-ui` |
| ---------------------- | ---------- | ---------------------- |
| App binary             | ~4 MB per architecture | 28 MB |
| Memory, menu bar only  | ~27 MB     | ~47 MB |
| Memory, main window open | no main window | ~150 MB, including WebKit |
| Memory, Settings open  | ~40 MB     | ~230 MB, including WebKit and its main window |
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
- Installs NetBird itself if it's missing, and updates it when a new version is
  out, from NetBird's official package.
- Debug bundle of NetBird's own logs for NetBird's support, open at login, and
  self-update from this repo's releases (signed and notarized builds only).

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

1. Download `NetBirdMac-<version>.dmg` from
   [Releases](https://github.com/alokdhir/NetBirdMac/releases), open it and
   drag NetBirdMac to Applications. It's signed with a Developer ID and
   notarized by Apple, and it runs on Apple silicon and Intel Macs with macOS 15
   or later.
2. If NetBird isn't on your Mac yet, choose *Install NetBird…* from the menu (see
   below), or install it yourself:
   https://docs.netbird.io/get-started/install/macos
3. If you already use NetBird's own menu bar app, quit it, so you don't get two
   birds. If you turn off its start at login, leave NetBird's background service
   on: that's the daemon.

NetBirdMac checks this repo's releases once a day and asks before it updates.
To check yourself: Settings → About → Check Now.

## Installing and updating NetBird

NetBirdMac needs NetBird's daemon, and can install it and keep it up to date:

- **Install NetBird…** is in the menu when NetBird isn't on your Mac. When the
  install is done, NetBirdMac asks which server you use (NetBird Cloud or
  self-hosted) and opens your browser to sign in.
- **Update NetBird to …** appears in the menu, and in Settings → About, when
  NetBird has a newer release. It's checked daily and with Check Now. The VPN
  disconnects while the update installs.

Both download the latest official package from `pkgs.netbird.io`, check that it's
signed by NetBird GmbH, and open it in Apple's Installer, which asks for your
password; NetBirdMac never sees it. The package also opens NetBird's own menu bar
app, and NetBirdMac quits that unless you already had it open.

Updates are offered only for a NetBird installed from that package; update
Homebrew's with `brew`. If your NetBird is a build of your own, NetBirdMac warns
you before replacing it.

## Build from source

Needs Xcode (or the Swift 6 toolchain) and macOS 15.

    git clone https://github.com/alokdhir/NetBirdMac
    cd NetBirdMac
    ./build.sh        # builds, signs, installs to ~/Applications

`nbstat` is a small CLI against the same daemon API (`swift run nbstat`,
`--selftest`). A copy built from source never checks for a new
NetBirdMac by itself or replaces itself. Settings → About → Check Now tells you
when a release is out.

gRPC comes from [NWgRPC](https://github.com/alokdhir/NWgRPC), a small gRPC
client on Network.framework, written for this app instead of grpc-swift/SwiftNIO.
That's what keeps the binary at about 4 MB.

## Credits and licenses

- **NetBird** (https://github.com/netbirdio/netbird) by NetBird GmbH: the daemon
  this app controls. Its API definition (`Sources/NetBirdCore/Generated/daemon.proto`)
  and the menu bar and app icons are NetBird's, used under the BSD-3-Clause
  license (the icons scaled and cropped to fit). See `Sources/NetBirdCore/Generated/LICENSE-NetBird`
  and `Sources/NetBirdMac/Resources/LICENSE-NetBird-icons`. "NetBird" and its
  logo are NetBird GmbH's. This project isn't affiliated with or endorsed by
  them.
- Everything else: MIT, © 2026 Alok Dhir. See `LICENSE`.
