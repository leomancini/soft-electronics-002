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

- Runs one of eight visualizations (Plasma, Silk, Lava, Ripples, Aurora, Tunnel, Kaleido, Topo) on the TFT, all colored from a single hue picked on the control page. Each one turns a per-pixel index into a color through a 256-entry table built from color stops relative to that hue (`Stop` arrays in `soft.ino`). Each board is a permanent Wi-Fi access point named **Soft Series 2-<ID>** (this series always starts with 2), with a captive portal that sends visitors to the control page at **http://soft.local** (http://192.168.4.1 also works).
- **Flash boards with `tools/flash`, not bare arduino-cli.** It builds once, flashes every connected Feather, and gives each one an ID over USB serial (`id` / `id <n>` commands). The ID is stored in the board's NVS, in `tools/boards.json` (a gitignored registry keyed by MAC, so known boards keep their ID), and in `tools/ids.txt` (committed: every ID ever issued, never reused). New boards get a random 3-digit ID not in either list. Use `tools/flash --id 431` to pick an ID, `--no-upload` to only set IDs, and `--list` / `--registry` to inspect.
- Wi-Fi credentials live in `soft/secrets.h`, which is gitignored; `soft/secrets.example.h` is the template. If `secrets.h` is missing, the network is open.
- `page.h` holds the control page. Its previews reimplement every visualization, `hsv()` and `buildLut()` in JS with the same integer math, so they match the screen pixel for pixel; the color stops are sent from the board in `/api/state`. **If you change a `draw*()` function, `hsv()` or `buildLut()`, change the JS copy to match.** Keep time terms periodic within the 4096 phase wrap (`t>>4` at most inside `isin`).
- Serial `perf` prints how long each visualization takes to draw one frame; stay well under the 33 ms frame budget.
- Settings persist in NVS (Preferences namespace `soft`), saved 2 seconds after the last change.
- Don't switch the Mac's Wi-Fi to the board's network: the user stays on their normal Wi-Fi and tests from their phone.
