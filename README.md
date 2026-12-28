# echo-vdisplay

Keeps a lid-closed MacBook awake on AC power and attaches a virtual Retina display while the lid is closed so Echo can unlock and stream it.

## How it works

1. Holds a `kIOPMAssertionTypePreventSystemSleep` power assertion so macOS stays awake with the lid closed while on AC power (macOS ignores this on battery, so unplugging still sleeps normally).
2. Watches `IOPMrootDomain` for `AppleClamshellState` and power-source changes, creating a HiDPI `CGVirtualDisplay` (non-builtin, `CGDisplayIsBuiltin == 0`) when the lid is closed on AC power with no other external display attached, and tearing it down when the lid opens.

## Build

Requires Xcode Command Line Tools (`clang`):

```bash
clang -O2 -fobjc-arc -Wall -Wextra echo-vdisplay.m -o echo-vdisplay \
  -framework Foundation -framework CoreGraphics -framework IOKit
```

## Usage

```bash
./echo-vdisplay            # 1920x1080 HiDPI, active only while lid is closed on AC
./echo-vdisplay 1440 900   # custom logical resolution (2x Retina)
./echo-vdisplay --always   # keep the virtual display attached even with lid open
```

Press `Ctrl+C` (or send `SIGTERM`) to detach the virtual display and release the sleep assertion cleanly.

## Notes

- Revert any global sleep override before testing (`sudo pmset -a disablesleep 0`).
- Use `--always` if you want the virtual display created before closing the lid to avoid timing races with `WindowServer`.
- To start automatically at login, copy the binary to `~/bin/echo-vdisplay` and add a `~/Library/LaunchAgents/local.echo-vdisplay.plist` with `RunAtLoad` set to `true`.
