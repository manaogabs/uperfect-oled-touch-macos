# uperfect-oled-touch-macos

Free, lightweight, native macOS multi-touch driver for UPERFECT OLED portable touchscreen monitors (`VID 0x0416 : PID 0xc168`, `TSTP CTouch`), written in Swift + C (`IOKit` + `CoreGraphics` + `AppKit`).

Built as a zero-cost replacement when commercial drivers hit click limits or fail to map multi-touch gestures properly.

## Features
- **1:1 Direct Touch & Drag** mapped to the external display (`CGDisplayBounds`), automatically updating in real time when you rearrange or resize displays (`CGDisplayRegisterReconfigurationCallback`).
- **Interactive Long-Press Ring (`750 ms`)**: holding one finger still displays a smooth circular progress ring and triggers a right-click at 100%.
- **Double & Triple Tap**: native `kCGMouseEventClickState` support for double-tap likes, word selection, and Finder actions.
- **2-Finger Gestures**:
  - Smooth vertical & horizontal pixel scrolling
  - Quick 2-finger tap for right-click (with anti-palm-graze filtering)
  - Pinch in/out (`Cmd -` / `Cmd +`)
- **3-Finger Gestures**:
  - Swipe up: Mission Control
  - Swipe down: App Exposé (`Ctrl + Down`)
  - Swipe left/right: Switch Spaces (`Ctrl + Left/Right`)
- **4-Corner Calibration (`--calibrate`)** saved to `~/.config/oled-touch/calibration.conf`.
- **Auto-Reconnect**: automatically recovers when the monitor sleeps or is unplugged/replugged.

## Important Hardware Note (`0xc168` vs `0xc169`)
Some UPERFECT OLED monitors (`0x0416`) can enumerate in two USB modes:
- **`0x0416:0xc168` (Multitouch Digitizer, 56-byte HID reports):** Full 10-point touch coordinates — **supported by this driver**.
- **`0x0416:0xc169` (Fallback Mouse Mode, 8-byte reports):** Firmware sends zeroed reports (`02 00 00 00 00 00 00 00`) on macOS. If your monitor boots in `0xc169`, it needs to switch to `0xc168` first (e.g., via a Windows USB enumeration while keeping the monitor powered).

## Requirements
- macOS with Xcode Command Line Tools (`clang`, `swiftc`)
- **Accessibility permission** granted to your terminal (or the `oled-touch` binary) in *System Settings → Privacy & Security → Accessibility*
- No third-party driver or UPDD daemon running (`sudo launchctl bootout system/com.touch-base.updd` if UPDD was previously installed)

## Build & Run
```bash
make install
~/.local/bin/oled-touch
```

### Calibrate 4 Corners
Stop any running instance, then run:
```bash
pkill -x oled-touch
~/.local/bin/oled-touch --calibrate
```

### Auto-Start on Login (LaunchAgent)
Replace `__BINARY_PATH__` in `launchd/com.local.oled-touch.plist.template` with `$HOME/.local/bin/oled-touch`, copy to `~/Library/LaunchAgents/com.local.oled-touch.plist`, and load it:
```bash
sed "s|__BINARY_PATH__|$HOME/.local/bin/oled-touch|g" launchd/com.local.oled-touch.plist.template > ~/Library/LaunchAgents/com.local.oled-touch.plist
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.local.oled-touch.plist
```
