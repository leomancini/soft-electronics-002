# soft-electronics-002

Arduino sketches for an Adafruit Feather ESP32-S3 TFT, built and uploaded with `arduino-cli`.

## Hardware

- **Target board:** Adafruit Feather ESP32-S3 TFT
  - FQBN: `esp32:esp32:adafruit_feather_esp32s3_tft` (core `esp32:esp32` 4.0.0)
  - Port: a `/dev/cu.usbmodem*` device. More than one board may be plugged in, so find the one whose USB product name is "Feather ESP32-S3 TFT": `ioreg -l -w0 | grep -B60 usbmodem | grep -E 'Product Name|IOCalloutDevice'`
- **Not the target:** an Adafruit KB2040 may also be plugged in, on its own `usbmodem` port. It runs CircuitPython, and the `/Volumes/CIRCUITPY` drive belongs to it. Don't upload to it or edit its files.

## Display orientation

The built-in 1.14" ST7789 screen (240x135) is mounted **rotated 90°** relative to how it's viewed.
With `tft.setRotation(3)` (the Adafruit example default), text runs sideways, with the end of each line at the top.
Use **`tft.setRotation(0)`** so text reads upright. This makes the screen **portrait, 135 wide x 240 tall**,
so lay everything out for that size.

## LEDs

Keep every board LED off in every sketch. At the start of `setup()`:
`rgbLedWrite(PIN_NEOPIXEL, 0, 0, 0)`, set `NEOPIXEL_POWER` LOW, and set `LED_BUILTIN` (red LED, D13) LOW.
The TFT backlight stays on because the screen needs it. The orange CHG LED is wired in hardware and can't be switched off from code.

## Build & upload

```
arduino-cli compile --upload --fqbn esp32:esp32:adafruit_feather_esp32s3_tft -p <port> <sketch_dir>
```

Serial monitor: `arduino-cli monitor -p <port> -c baudrate=115200`

## Libraries

Adafruit GFX, Adafruit ST7735 and ST7789, Adafruit BusIO, Adafruit MAX1704X, Adafruit LC709203F (battery gauge).
The TFT needs `TFT_I2C_POWER` and `TFT_BACKLITE` driven HIGH before `tft.init(135, 240)`.

## Gotchas

- arduino-cli adds function declarations automatically, near the top of the file. Any struct used in a function signature has to be defined before the first function in the `.ino`, or the build fails with "does not name a type".

## Soft sketch (`soft/`)

- Runs one of sixteen visualizations (Plasma, Silk, Lava, Ripples, Aurora, Tunnel, Kaleido, Topo, Bloom, Groovy, Swirl, Weave, Cells, Fog, Wobble, Dots) on the TFT, all colored from a single hue. Each one turns a per-pixel index into a color through a 256-entry table built from color stops relative to that hue (`Stop` arrays in `soft.ino`).
- **Bluetooth LE only (no Wi-Fi).** Running Wi-Fi and BLE together crashed the board (panic at boot once advertising started), so Wi-Fi, the captive portal and soft.local were removed. Each board advertises as **Soft Series 2-<ID>** (this series always starts with 2) and is controlled by the iOS app. The GATT protocol is documented above `beginBle()` in `soft.ino`: a `state` characteristic (read/notify, compact JSON), `set` (write, query string like `hue=40&viz=2`) and `styles` (read, binary stops).
- **Pairing:** the board shows its ID large on screen for 6 s at power-on and when the app writes `code=<seconds>` (a board with its screen off lights up for it, then goes dark again). While the app's pairing screen is open it briefly connects to every board nearby every 10 s and asks each to show its number (the BOOT button also works, but it is not reachable in the enclosure). The screen asks for that number and connects only to that board from then on (stored as `pairedID` in UserDefaults; the name menu has Disconnect). The ID is also in the advertised name, so this picks your board out of the nearby ones; it isn't security.
- Test Bluetooth from the Mac with bleak in `~/.venvs/ble` (`~/.venvs/ble/bin/python`). Put back any settings a test changes.
- **Flash boards with `tools/flash`, not bare arduino-cli.** It builds once, flashes every connected Feather, and gives each one an ID over USB serial (`id` / `id <n>` commands). The ID is stored in the board's NVS, in `tools/boards.json` (a gitignored registry keyed by MAC, so known boards keep their ID), and in `tools/ids.txt` (committed: every ID ever issued, never reused). New boards get a random 3-digit ID not in either list. Use `tools/flash --id 431` to pick an ID, `--no-upload` to only set IDs, and `--list` / `--registry` to inspect.
- The iOS app lives in `app/` (`app/Soft.xcodeproj`, SwiftUI, iOS 26+, Liquid Glass, all native; no web views). `SoftBLE.swift` owns the Bluetooth connection and the app's copy of the settings; `SoftEngine.swift` is a Swift port of every visualization, `hsv()` and `buildLut()` with the same integer math as the firmware, so the full-screen previews match the board pixel for pixel; `BatteryBadge.swift` ports `drawBattery()`. **If you change a `draw*()` function, `hsv()`, `buildLut()` or `drawBattery()` in `soft.ino`, change the Swift copy to match.** Keep time terms periodic within the 4096 phase wrap (`t>>4` at most inside `isin`).
- Build the app with Xcode 27.2 (`/Applications/Xcode.app`; this Mac is on macOS 26.5, so launch the Xcode GUI with `/Applications/Xcode.app/Contents/MacOS/Xcode` if `open` refuses). Install on the iPhone with `xcodebuild -project app/Soft.xcodeproj -scheme Soft -destination 'id=<iPhone UDID>' -allowProvisioningUpdates DEVELOPMENT_TEAM=<team> build`, then `xcrun devicectl device install app`. Keep the team ID and device UDIDs out of committed files. The app also builds for Mac Catalyst. Sign it with the Apple Development certificate (`CODE_SIGN_IDENTITY="Apple Development" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=<team> PROVISIONING_PROFILE_SPECIFIER=`), not ad hoc: an ad hoc signature changes every build, so macOS asks for Bluetooth permission again each time.
- **App Store:** the iOS build is iPhone-only (`TARGETED_DEVICE_FAMILY = 1`; the Mac Catalyst build overrides it to `2,6`), because the layout is portrait iPhone and a native iPad app must support every orientation. `Soft/PrivacyInfo.xcprivacy` declares UserDefaults (CA92.1) and no data collection; update it if the app starts using another required-reason API or collecting anything. The icon is `Soft/Assets.xcassets/AppIcon.appiconset/AppIcon.png` (1024x1024, no alpha). Bump `CURRENT_PROJECT_VERSION` for every upload.
- Swiping the app's controls sheet up shows **Calibration** (phone-only, saved in UserDefaults): a Night Shift slider that applies the inverse of a 6500 K to 2000 K white-point shift in linear light (`SoftRenderer.cool` in `SoftEngine.swift`, also used for the color slider's track), and a saturation slider. iOS has no public API to read Night Shift, so it's manual.
- The pairing screen has **Try a Demo**: a pretend board with the firmware's styles (`demoStyles` in `SoftBLE.swift`; regenerate it if the stop arrays change), so the app can be tried, and reviewed by App Review, without hardware. Keep it working. The iOS Simulator (no Bluetooth) always runs the pretend board. Launch arguments pick the screen for screenshots: `-demoViz <n> -demoHue <n>`, `-demoOff 1`, `-demoMenu 1`, `-demoExpand 1`, `-demoScreen pair|looking`. `app/screenshots/` holds the current set.
- Serial `perf` prints how long each visualization takes to draw one frame; stay well under the 33 ms frame budget. The styles characteristic must stay under 512 bytes (one BLE attribute); 16 styles use about 440.
- Settings persist in NVS (Preferences namespace `soft`), saved 2 seconds after the last change.
