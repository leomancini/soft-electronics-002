// Soft: soft, flowing visualizations for the Adafruit Feather ESP32-S3 TFT. Sixteen styles,
// all colored from one hue the user picks. Drawn into an off-screen canvas and pushed to
// the display in one go (no flicker).
//
// Controlled over Bluetooth LE by the Soft iOS app (see beginBle() for the protocol).
// Settings persist across reboots.

#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <SPI.h>
#include <Preferences.h>
#include <esp_mac.h>
#include <Wire.h>
#include <Adafruit_MAX1704X.h>
#include <Adafruit_LC709203F.h>
#include "tusb.h"
#include <BLE.h>

// Each board has an ID; it advertises over Bluetooth as "Soft Series <SERIES>-<ID>".
// The ID lives in NVS, so uploads keep it. tools/flash sets it over USB serial
// ("id <n>"); until then one is derived from the MAC.
#define SERIES 2
int boardId = 0;
String deviceName;

#define W 135
#define H 240
#define FRAME_MS 33   // ~30 fps cap

Adafruit_ST7789 tft(TFT_CS, TFT_DC, TFT_RST);
GFXcanvas16 canvas(W, H);
Preferences prefs;

struct RGB { uint8_t r, g, b; };
// A color stop: position in the 256-entry color table, and a color given relative to the
// user's hue (hue offset, saturation, value). Every visualization colors itself from these.
struct Stop { uint8_t pos; int16_t dh; uint8_t s, v; };
struct Viz { const char *name; const Stop *stops; uint8_t n; };

// The app gets these stops over Bluetooth (the styles characteristic).
const Stop S_PLASMA[]  = {{0,0,150,255}, {51,21,110,255}, {102,43,60,255}, {153,-21,140,255}, {204,-43,170,245}, {255,0,150,255}};
const Stop S_SILK[]    = {{0,0,240,60}, {100,0,200,200}, {140,8,50,255}, {170,0,170,230}, {255,-10,240,60}};
const Stop S_LAVA[]    = {{0,128,180,22}, {96,128,160,45}, {116,0,255,150}, {128,0,240,255}, {180,16,150,255}, {255,28,50,255}};
const Stop S_RIPPLES[] = {{0,0,255,40}, {90,0,240,150}, {170,12,170,240}, {230,24,60,255}, {255,24,20,255}};
const Stop S_AURORA[]  = {{0,150,200,10}, {90,0,255,110}, {170,24,200,230}, {230,48,120,255}, {255,56,40,255}};
const Stop S_TUNNEL[]  = {{0,0,255,20}, {64,0,220,220}, {110,10,60,255}, {150,128,160,200}, {200,128,230,70}, {255,0,255,20}};
const Stop S_KALEIDO[] = {{0,0,230,250}, {60,40,140,255}, {110,85,230,190}, {160,85,255,40}, {210,-30,220,200}, {255,0,230,250}};
const Stop S_BLOOM[]   = {{0,0,255,30}, {80,-12,230,160}, {160,10,130,250}, {220,30,40,255}, {255,0,255,30}};
const Stop S_GROOVY[]  = {{0,0,230,250}, {58,0,230,250}, {64,40,170,255}, {122,40,170,255}, {128,-40,255,150}, {186,-40,255,150}, {192,20,90,255}, {255,20,90,255}};
const Stop S_SWIRL[]   = {{0,0,255,40}, {40,0,240,230}, {80,20,120,255}, {120,0,240,230}, {160,0,255,40}, {200,-30,220,160}, {255,0,255,40}};
const Stop S_WEAVE[]   = {{0,0,255,10}, {40,0,240,90}, {140,0,150,240}, {150,22,230,70}, {255,22,110,225}};
const Stop S_CELLS[]   = {{0,0,250,20}, {120,10,230,110}, {200,24,140,230}, {255,40,30,255}};
const Stop S_FOG[]     = {{0,0,180,40}, {110,10,110,150}, {200,24,50,235}, {255,30,15,255}};
const Stop S_WOBBLE[]  = {{0,0,200,255}, {127,24,140,255}, {128,70,255,70}, {255,100,230,200}};
const Stop S_DOTS[]    = {{0,0,220,18}, {100,-20,230,170}, {180,0,180,250}, {255,24,60,255}};

#define N(a) (sizeof(a) / sizeof(a[0]))
enum { V_PLASMA, V_SILK, V_LAVA, V_RIPPLES, V_AURORA, V_TUNNEL, V_KALEIDO, V_TOPO,
       V_BLOOM, V_GROOVY, V_SWIRL, V_WEAVE, V_CELLS, V_FOG, V_WOBBLE, V_DOTS };
const Viz vizzes[] = {
  {"Plasma",  S_PLASMA,  N(S_PLASMA)},
  {"Silk",    S_SILK,    N(S_SILK)},
  {"Lava",    S_LAVA,    N(S_LAVA)},
  {"Ripples", S_RIPPLES, N(S_RIPPLES)},
  {"Aurora",  S_AURORA,  N(S_AURORA)},
  {"Tunnel",  S_TUNNEL,  N(S_TUNNEL)},
  {"Kaleido", S_KALEIDO, N(S_KALEIDO)},
  {"Topo",    nullptr,   0},           // terraces + contour lines, built in buildLut()
  {"Bloom",   S_BLOOM,   N(S_BLOOM)},
  {"Groovy",  S_GROOVY,  N(S_GROOVY)},
  {"Swirl",   S_SWIRL,   N(S_SWIRL)},
  {"Weave",   S_WEAVE,   N(S_WEAVE)},
  {"Cells",   S_CELLS,   N(S_CELLS)},
  {"Fog",     S_FOG,     N(S_FOG)},
  {"Wobble",  S_WOBBLE,  N(S_WOBBLE)},
  {"Dots",    S_DOTS,    N(S_DOTS)},
};
const int NVIZ = N(vizzes);

// ---- user-controllable settings (persisted)
struct Settings {
  int viz = 0;
  int hue = 190;          // 0..255 around the color wheel
  float speed = 1.0f;     // 0 = paused
  float zoom = 1.0f;      // >1 = bigger shapes
  int brightness = 255;   // backlight 0..255
  bool screenOn = true;   // off = backlight off + panel asleep; Bluetooth stays up (not persisted)
} cfg;

// ---- animation state
#define PHASE_WRAP 4096.0f   // every time term repeats within this (t>>4 at most)
float phase = 0;          // advances 2*speed per 33 ms
uint32_t lastFrame = 0;
uint32_t codeUntil = 0;   // show the pairing code (the board's ID) until this millis()
bool codeWoke = false;    // the screen was off and only came on to show the code
bool dirty = false;
uint32_t dirtyAt = 0;

// ---- battery (the Feather has a MAX17048 or, on older boards, an LC709203F)
#define GAUGE_NONE 0
#define GAUGE_MAX 1
#define GAUGE_LC 2
Adafruit_MAX17048 maxlipo;
Adafruit_LC709203F lc;
int gauge = GAUGE_NONE;
float batPct = -1, batVolt = 0, batRate = 0;   // rate in %/hour (MAX17048 only)
bool plugged = false;
uint32_t lastBat = 0;

void beginGauge() {
  Wire.begin();
  if (maxlipo.begin()) {
    gauge = GAUGE_MAX;
  } else if (lc.begin()) {
    gauge = GAUGE_LC;
    lc.setPackSize(LC709203F_APA_500MAH);
  }
}

// ---- "is USB power present?"
// The Feather has no VBUS sense, and a wall charger is invisible over USB, so this is
// a best guess from three signals, strongest first:
//  1. An active USB host (tud_mounted && !tud_suspended; mounted alone stays true
//     after the cable is pulled, but the bus suspends). Losing the host = unplugged.
//  2. Voltage steps: plugging in lifts the cell voltage (charge current, and the load
//     moves off the battery); unplugging drops it (the load lands on the battery).
//  3. Charge trend over ~3 minutes: rising = plugged in, falling = not. Catches a board
//     that boots on a charger, and missed steps. Can't see a full battery on a charger.
// The gauge's own charge-rate register lags and showed the wrong sign, so it's unused.
#define V_SAMPLES 12          // 4 Hz -> 3 s of voltage history
#define V_STEP 0.030f         // 30 mV jump counts as plug/unplug
#define SOC_SAMPLES 13        // every 15 s -> 3 min of charge history
#define SOC_STEP 0.3f         // % change over that window
float vHist[V_SAMPLES], socHist[SOC_SAMPLES];
int vCount = 0, socCount = 0;
uint32_t lastV = 0, lastSoc = 0;
bool powerGuess = false, hadHost = false;
const char *powerWhy = "boot";

void pushHist(float *h, int n, int &count, float v) {
  for (int i = n - 1; i > 0; i--) h[i] = h[i - 1];   // h[0] is newest
  h[0] = v;
  if (count < n) count++;
}

// Called every 250 ms.
void readBattery(uint32_t now) {
  if (gauge == GAUGE_MAX) batVolt = maxlipo.cellVoltage();
  else if (gauge == GAUGE_LC) batVolt = lc.cellVoltage();
  if (now - lastBat >= 2000 || lastBat == 0) {
    lastBat = now;
    if (gauge == GAUGE_MAX) { batPct = maxlipo.cellPercent(); batRate = maxlipo.chargeRate(); }
    else if (gauge == GAUGE_LC) batPct = lc.cellPercent();
  }
  bool present = gauge != GAUGE_NONE && batVolt > 2.5f && !isnan(batPct) && batPct >= 0;
  if (!present) { plugged = false; return; }

  bool host = tud_mounted() && !tud_suspended();
  if (host) { powerGuess = true; powerWhy = "usb host"; }
  else if (hadHost) { powerGuess = false; powerWhy = "host gone"; vCount = socCount = 0; }
  hadHost = host;

  // 2. voltage steps: newest 0.5 s vs 1.5-3 s ago
  pushHist(vHist, V_SAMPLES, vCount, batVolt);
  if (!host && vCount == V_SAMPLES) {
    float recent = (vHist[0] + vHist[1]) / 2, old = 0;
    for (int i = 6; i < V_SAMPLES; i++) old += vHist[i];
    old /= V_SAMPLES - 6;
    float d = recent - old;
    if (d > V_STEP || d < -V_STEP) {
      powerGuess = d > 0;
      powerWhy = d > 0 ? "voltage up" : "voltage down";
      vCount = 0;   // start fresh so the same step isn't counted twice
      socCount = 0;
    }
  }

  // 3. charge trend over ~3 minutes
  if (now - lastSoc >= 15000 || lastSoc == 0) {
    lastSoc = now;
    pushHist(socHist, SOC_SAMPLES, socCount, batPct);
    if (!host && socCount == SOC_SAMPLES) {
      float ds = socHist[0] - socHist[SOC_SAMPLES - 1];
      if (ds >= SOC_STEP && !powerGuess) { powerGuess = true; powerWhy = "charge rising"; }
      if (ds <= -SOC_STEP && powerGuess) { powerGuess = false; powerWhy = "charge falling"; }
    }
  }

  plugged = powerGuess;
}

static bool inTri(float px, float py, float ax, float ay, float bx, float by, float cx, float cy) {
  float d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by);
  float d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy);
  float d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay);
  bool neg = d1 < 0 || d2 < 0 || d3 < 0, pos = d1 > 0 || d2 > 0 || d3 > 0;
  return !(neg && pos);
}

// Badge centered on screen: battery icon with a bolt, charge % below it
// Charging = plugged in and not yet full.
bool charging() {
  return plugged && batPct < 99;
}

void drawBattery() {
  int pct = constrain((int)roundf(batPct), 0, 100);
  char txt[6];
  snprintf(txt, sizeof txt, "%d%%", pct);
  const int bw = 34, bh = 18, nub = 4, th = 14, pad = 14, gap = 14;
  int tw = strlen(txt) * 12 - 2;
  int contentH = bh + gap + th;
  int side = max(max(bw + nub, tw), contentH) + 2 * pad;   // square badge
  int pw = side, ph = side;
  int x0 = (W - pw) / 2 + 1, y0 = (H - ph) / 2;   // centered on screen (+1 px looks centered on the device)
  canvas.fillRoundRect(x0, y0, pw, ph, 8, ST77XX_BLACK);

  int bx = x0 + (pw - bw - nub) / 2 + 1, by = y0 + (ph - contentH) / 2;
  // Outline: a 2px ring made of two concentric rounded rects (outer r5, inner r3), so the
  // body inside it has corners concentric with the outline.
  canvas.fillRoundRect(bx, by, bw, bh, 5, ST77XX_WHITE);
  canvas.fillRoundRect(bx + 2, by + 2, bw - 4, bh - 4, 3, ST77XX_BLACK);
  canvas.fillRoundRect(bx + bw + 1, by + 5, 3, bh - 10, 1, ST77XX_WHITE);
  int ix = bx + 2, iy = by + 2, iw = bw - 4, ih = bh - 4;   // body, flush with the ring
  int fillEnd = ix + iw * pct / 100;

  // Shimmer: while charging, a soft, angled gray band sweeps left to right through the fill.
  bool shimmer = charging() && fillEnd - ix > 2;
  const float band = 14, slant = 0.7f;   // slant: px of horizontal shift per row
  float c = 0;
  if (shimmer) {
    float t = (millis() % 1400) / 1400.0f;
    float span = fillEnd - ix + 2 * band + slant * ih;
    c = ix - band - slant * ih + t * span;   // travels fully past both ends
  }

  // Bolt: big macOS-style, centered in the body, inverted against the fill so it always
  // shows; it's taller than the body, so its tips are cut off.
  float bcx = ix + iw / 2.0f, bcy = iy + ih / 2.0f, k = ih / 7.0f;

  // Paint the body pixel by pixel. Pixels the ring already covers (its rounded inner
  // corners) are white and skipped, which keeps the fill concentric with the outline.
  for (int y = iy; y < iy + ih; y++)
    for (int x = ix; x < ix + iw; x++) {
      if (canvas.getPixel(x, y) != ST77XX_BLACK) continue;
      bool filled = x < fillEnd;
      uint16_t col = filled ? ST77XX_WHITE : ST77XX_BLACK;
      if (filled && shimmer) {
        float d = fabsf(x + 0.5f - (c + slant * (iy + ih - 1 - y))) / band;   // leans right going up
        if (d < 1) {
          uint8_t v = 255 - (uint8_t)(140 * 0.5f * (1 + cosf(PI * d)));   // cosine falloff, darkest ~#737373
          col = rgb(v, v, v);
        }
      }
      float px = x + 0.5f - bcx, py = y + 0.5f - bcy;
      if (plugged && (inTri(px, py, 1.8f * k, -5.2f * k, -3.0f * k, 1.0f * k, 0.9f * k, 1.0f * k) ||
                      inTri(px, py, -1.8f * k, 5.2f * k, 3.0f * k, -1.0f * k, -0.9f * k, -1.0f * k)))
        col = filled ? ST77XX_BLACK : ST77XX_WHITE;
      canvas.drawPixel(x, y, col);
    }

  canvas.setTextSize(2);
  canvas.setTextColor(ST77XX_WHITE);
  canvas.setCursor(x0 + (pw - tw) / 2, by + bh + gap);
  canvas.print(txt);
}

int8_t sinT[256];
inline int8_t isin(int a) { return sinT[a & 255]; }

uint16_t rgb(uint8_t r, uint8_t g, uint8_t b) {
  return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
}

uint16_t lut[256];

// Integer HSV -> RGB (h wraps at 256). Mirrored exactly in app/Soft/SoftEngine.swift.
RGB hsv(int h, int s, int v) {
  h &= 255;
  int region = h / 43, rem = (h - region * 43) * 6;
  uint8_t p = (v * (255 - s)) >> 8;
  uint8_t q = (v * (255 - ((s * rem) >> 8))) >> 8;
  uint8_t t = (v * (255 - ((s * (255 - rem)) >> 8))) >> 8;
  switch (region) {
    case 0: return {(uint8_t)v, t, p};
    case 1: return {q, (uint8_t)v, p};
    case 2: return {p, (uint8_t)v, t};
    case 3: return {p, q, (uint8_t)v};
    case 4: return {t, p, (uint8_t)v};
    default: return {(uint8_t)v, p, q};
  }
}

// The 256-entry color table for a visualization in the given hue.
void buildLut(int v, int hue) {
  const Viz &z = vizzes[v];
  if (v == V_TOPO) {
    // 8 terraces getting lighter and less saturated, with a bright contour line at each step
    for (int i = 0; i < 256; i++) {
      int band = i >> 5, w = i & 31;
      RGB c = w < 2 ? hsv(hue + 16, 50, 255) : hsv(hue + band * 5, 230 - band * 20, 40 + band * 26);
      lut[i] = rgb(c.r, c.g, c.b);
    }
    return;
  }
  RGB c[8];
  for (int j = 0; j < z.n; j++) c[j] = hsv(hue + z.stops[j].dh, z.stops[j].s, z.stops[j].v);
  int j = 0;
  for (int i = 0; i < 256; i++) {
    while (j < z.n - 2 && i > z.stops[j + 1].pos) j++;
    int span = z.stops[j + 1].pos - z.stops[j].pos, f = i - z.stops[j].pos;
    const RGB &a = c[j], &b = c[j + 1];
    lut[i] = rgb(a.r + (b.r - a.r) * f / span, a.g + (b.g - a.g) * f / span, a.b + (b.b - a.b) * f / span);
  }
}

// ---- visualizations
// Each one writes lut[] colors into the canvas. t = whole phase units (0..4095); kq = 256/zoom,
// so coordinates scaled by kq>>8 grow features as zoom goes up. All integer math (plasma
// aside) so the app's Swift copy (app/Soft/SoftEngine.swift) matches pixel for pixel.
int colTerm[W], rowTerm[H], diagTerm[W + H];

void drawPlasma(uint16_t *buf, int t) {
  float k = 1.0f / cfg.zoom;
  for (int x = 0; x < W; x++) colTerm[x] = isin((int)(x * 3 * k) + t);
  for (int y = 0; y < H; y++) rowTerm[y] = isin((int)(y * 2 * k) - t) + isin((int)(y * k / 2) + t / 2);
  for (int i = 0; i < W + H; i++) diagTerm[i] = isin((int)(i * 2 * k) + t / 2);
  for (int y = 0; y < H; y++) {
    uint16_t *row = buf + y * W;
    for (int x = 0; x < W; x++) {
      int v = colTerm[x] + rowTerm[y] + diagTerm[x + y];
      row[x] = lut[((v >> 2) + t) & 255];
    }
  }
}

// Glossy folds: one sine band, its coordinate warped by slower sines.
void drawSilk(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8, wy = (isin(sy * 2 - t) >> 1);
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8;
      int a = sx * 2 + sy * 3 - t + wy + (isin(sx * 3 + (t >> 1)) >> 1) + isin(((sx + sy) >> 1) + (t >> 2));
      buf[y * W + x] = lut[isin(a) + 128];
    }
  }
}

// Lava lamp: metaballs drifting on slow Lissajous paths.
#define NBALL 5
void drawLava(uint16_t *buf, int t, int kq) {
  int bx[NBALL], by[NBALL], r2[NBALL], dy2[NBALL];
  for (int i = 0; i < NBALL; i++) {
    bx[i] = 67 + ((isin((t >> 2) * (1 + i % 3) + i * 51) * 50) >> 7);
    by[i] = 120 + ((isin((t >> 3) * (1 + i % 2) + i * 97 + 64) * 95) >> 7);
    int r = ((16 + i * 3) * 256) / kq;
    r2[i] = r * r * 64;
  }
  for (int y = 0; y < H; y++) {
    for (int i = 0; i < NBALL; i++) dy2[i] = (y - by[i]) * (y - by[i]);
    for (int x = 0; x < W; x++) {
      int s = 0;
      for (int i = 0; i < NBALL; i++) {
        int dx = x - bx[i];
        s += r2[i] / (dx * dx + dy2[i] + 1);
      }
      buf[y * W + x] = lut[s > 127 ? 255 : s * 2];
    }
  }
}

// Two wandering sources sending out rings that interfere.
void drawRipples(uint16_t *buf, int t, int kq) {
  int ax = 67 + ((isin((t >> 2) + 10) * 45) >> 7), ay = 120 + ((isin((t >> 3) + 64) * 85) >> 7);
  int bx = 67 + ((isin((t >> 2) * 2 + 140) * 50) >> 7), by = 120 + ((isin((t >> 3) * 3 + 200) * 90) >> 7);
  int m = kq * 10;
  for (int y = 0; y < H; y++) {
    int day = (y - ay) * (y - ay), dby = (y - by) * (y - by);
    // floor(sqrt()) of the distance, stepped along the row from the last value (moves <= 1
    // per pixel), which is much cheaper than sqrtf per pixel and gives the same integers
    int d0 = (int)sqrtf((float)(ax * ax + day)), d1 = (int)sqrtf((float)(bx * bx + dby));
    for (int x = 0; x < W; x++) {
      int n0 = (x - ax) * (x - ax) + day, n1 = (x - bx) * (x - bx) + dby;
      while (d0 * d0 > n0) d0--;
      while ((d0 + 1) * (d0 + 1) <= n0) d0++;
      while (d1 * d1 > n1) d1--;
      while ((d1 + 1) * (d1 + 1) <= n1) d1++;
      int v = isin(((d0 * m) >> 8) - t * 2) + isin(((d1 * m) >> 8) - t * 2);
      buf[y * W + x] = lut[(v >> 1) + 128];
    }
  }
}

// Curtains rising from a bright, wavy lower edge and fading upward, with vertical rays.
uint8_t fallTab[H];
int topTerm[W], ampTerm[W];
void drawAurora(uint16_t *buf, int t, int kq) {
  for (int x = 0; x < W; x++) {
    int s = (x * kq) >> 8;
    topTerm[x] = 175 + ((isin(s * 2 + (t >> 1)) * 30) >> 7) + ((isin(s * 5 - t) * 10) >> 7);
    int a = 150 + ((isin(s * 7 + t) * 50) >> 7) + ((isin(s * 3 - (t >> 1) + 40) * 50) >> 7) +
            ((isin(s * 19 + (t >> 2)) * 25) >> 7);
    ampTerm[x] = constrain(a, 0, 255);
  }
  for (int y = 0; y < H; y++)
    for (int x = 0; x < W; x++) {
      int dy = topTerm[x] - y, f;   // height above the curtain's lower edge
      if (dy >= 0) f = fallTab[dy < H ? dy : H - 1];
      else { int g = 255 + dy * 26; f = g > 0 ? (g * g) >> 8 : 0; }
      buf[y * W + x] = lut[(ampTerm[x] * f) >> 8];
    }
}

// Flying down a twisting tube. Distance and angle from the center come from a quarter-
// screen table (the screen is symmetric about its center), measured in half pixels.
uint16_t tunDist[120][68];
uint8_t tunAng[120][68];   // 0..64 = first quadrant of a 256-step circle
void drawTunnel(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    bool down = y >= 120;
    int ay = down ? y - 120 : 119 - y;
    for (int x = 0; x < W; x++) {
      bool right = x >= 67;
      int ax = right ? x - 67 : 67 - x;
      int a = tunAng[ay][ax], d = tunDist[ay][ax];
      int ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255;
      int idx = 0;
      if (d >= 16) idx = ((kq * 48) / (d + 6) + t * 2 + ang + (isin(ang * 3 + t) >> 3)) & 255;
      buf[y * W + x] = lut[idx];
    }
  }
}

// Mirrored eight ways around the center, like a kaleidoscope.
void drawKaleido(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++)
    for (int x = 0; x < W; x++) {
      int fx = abs(x - 67), fy = abs(y - 120);
      if (fx > fy) { int s = fx; fx = fy; fy = s; }
      int u = (fx * kq) >> 8, w = (fy * kq) >> 8;
      int v = isin(u * 3 + t) + isin(w * 2 - t + (isin(u * 2 + (t >> 1)) >> 2)) + isin(((u * w) >> 4) + (t >> 1));
      buf[y * W + x] = lut[((v >> 1) + t) & 255];
    }
}

// A slow plasma read as a height map: terraces and contour lines.
void drawTopo(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8, ry = isin(((sy * 3) >> 1) - (t >> 2));
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8;
      int v = isin(sx * 2 + (t >> 2)) + ry + isin(sx + sy + (t >> 3)) + isin((((sx - sy) * 3) >> 1) + (t >> 2) + 100);
      buf[y * W + x] = lut[(v >> 2) + 128];
    }
  }
}

// Petals: rings flowing out from the center, bent by a slowly turning six-petal wave.
void drawBloom(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    bool down = y >= 120;
    int ay = down ? y - 120 : 119 - y;
    for (int x = 0; x < W; x++) {
      bool right = x >= 67;
      int ax = right ? x - 67 : 67 - x;
      int a = tunAng[ay][ax], d = tunDist[ay][ax];
      int ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255;
      int petal = isin(ang * 6 + (t >> 2));
      int ring = isin(((d * kq) >> 6) - t * 2 + (petal >> 1));
      int v = ((ring + (petal >> 1)) * 170) >> 8;
      buf[y * W + x] = lut[v + 128];
    }
  }
}

// Groovy: 70s stripes, melting and wobbling, in hard color bands.
void drawGroovy(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8, wy = isin(sy * 2 + t) >> 1;
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8;
      int w = sy * 2 + (isin(sx * 2 + wy - t) >> 1) + (isin(sx + sy + (isin(sx * 3 - (t >> 1)) >> 2) + (t >> 1)) >> 1);
      buf[y * W + x] = lut[(w - t * 2) & 255];
    }
  }
}

// Swirl: a three-arm spiral that twists as it turns.
void drawSwirl(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    bool down = y >= 120;
    int ay = down ? y - 120 : 119 - y;
    for (int x = 0; x < W; x++) {
      bool right = x >= 67;
      int ax = right ? x - 67 : 67 - x;
      int a = tunAng[ay][ax], d = tunDist[ay][ax];
      int ang = (right ? (down ? a : 256 - a) : (down ? 128 - a : 128 + a)) & 255;
      int s = (d * kq) >> 8, twist = isin((s >> 1) - t) >> 2;
      buf[y * W + x] = lut[(ang * 3 + s * 2 + twist - t * 3) & 255];
    }
  }
}

// Woven threads, over and under, swaying gently.
const uint8_t threadProf[12] = {60, 140, 195, 230, 250, 255, 255, 250, 230, 195, 140, 60};
void drawWeave(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8;
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8;
      int yy = sy + (isin(sx * 2 + t) >> 4) + (t >> 3), xx = sx + (isin(sy * 2 - t + 64) >> 4);
      int hy = yy & 15, vx = xx & 15;
      bool inH = hy < 12, inV = vx < 12;
      int idx = 8;
      if (inH && inV) {
        bool hTop = (((yy >> 4) + (xx >> 4)) & 1) == 0;
        idx = hTop ? 40 + ((threadProf[hy] * 100) >> 8) : 150 + ((threadProf[vx] * 100) >> 8);
      } else if (inH) idx = 40 + ((threadProf[hy] * 100) >> 8);
      else if (inV) idx = 150 + ((threadProf[vx] * 100) >> 8);
      buf[y * W + x] = lut[idx];
    }
  }
}

// Cells: a glowing web between points jittering on a grid.
#define CELL 40
#define CGX 12
#define CGY 19
int cellX[CGY * CGX], cellY[CGY * CGX];
uint8_t cellOf[600];            // scaled coordinate -> grid cell (+1 for the border)
uint8_t pairSqrt[1500];         // sqrt(n * 16) / 4 for point spacings, n = squared distance / 16
uint16_t pairInv[64];           // 2048 / (2 * spacing + 1), spacing in 4 px steps -> 1/8 px
void drawCells(uint16_t *buf, int t, int kq) {
  for (int j = 0; j < CGY; j++)
    for (int i = 0; i < CGX; i++) {
      int h = (i * 73 + j * 151) & 255;
      cellX[j * CGX + i] = (i - 1) * CELL + CELL / 2 + ((isin((t >> 2) + h) * 14) >> 7);
      cellY[j * CGX + i] = (j - 1) * CELL + CELL / 2 + ((isin((t >> 2) * 2 + h * 3 + 64) * 14) >> 7);
    }
  // The nearest-two search runs once per 2x2 block; each pixel then measures its own
  // distance to those two points.
  static uint8_t pairA[W / 2 + 1], pairB[W / 2 + 1];
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8;
    if ((y & 1) == 0) {
      int cj = cellOf[sy];
      for (int x = 0; x < W; x += 2) {
        int sx = (x * kq) >> 8, ci = cellOf[sx];
        int d1 = 1 << 30, d2 = 1 << 30, n1 = 0, n2 = 0;
        for (int r = 0; r < 3; r++) {   // own row first, then above and below
          int n = (cj + (r == 0 ? 0 : r == 1 ? -1 : 1)) * CGX + ci - 1;
          for (int e = n + 3; n < e; n++) {
            int dx = sx - cellX[n], dy = sy - cellY[n], d = dx * dx + dy * dy;
            if (d < d1) { d2 = d1; n2 = n1; d1 = d; n1 = n; }
            else if (d < d2) { d2 = d; n2 = n; }
          }
        }
        pairA[x >> 1] = n1; pairB[x >> 1] = n2;
      }
    }
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8, a = pairA[x >> 1], b = pairB[x >> 1];
      int ax = sx - cellX[a], ay = sy - cellY[a], bx = sx - cellX[b], by = sy - cellY[b];
      int da = ax * ax + ay * ay, db = bx * bx + by * by;
      int d1 = da < db ? da : db, d2 = da < db ? db : da;
      // distance to the edge between them, (d2 - d1) / (2 * spacing), in 1/8 px
      int px = cellX[a] - cellX[b], py = cellY[a] - cellY[b];
      int edge = ((d2 - d1) * pairInv[pairSqrt[(px * px + py * py) >> 4]]) >> 8;
      int in = 20 + (d1 >> 3), web = 255 - edge * 3;
      if (in > 130) in = 130;
      buf[y * W + x] = lut[web > in ? web : in];
    }
  }
}

// Fog: two layers of smooth noise drifting past each other.
uint8_t noiseT[256], smooth32[32];
int fogCol[17];
// One row of value noise on a 16x16 lattice with cells 1 << sh wide: blended down the
// lattice columns once for the row, then across for each pixel.
void fogRow(int *out, int y, int x0, int kq, int sh) {
  int m = (1 << sh) - 1, cy = (y >> sh) & 15, fy = smooth32[((y & m) << 5) >> sh];
  const uint8_t *r0 = noiseT + cy * 16, *r1 = noiseT + ((cy + 1) & 15) * 16;
  for (int c = 0; c < 16; c++) fogCol[c] = r0[c] + (((r1[c] - r0[c]) * fy) >> 8);
  fogCol[16] = fogCol[0];
  for (int x = 0; x < W; x++) {
    int sx = ((x * kq) >> 8) + x0, cx = (sx >> sh) & 15, fx = smooth32[((sx & m) << 5) >> sh];
    out[x] = fogCol[cx] + (((fogCol[cx + 1] - fogCol[cx]) * fx) >> 8);
  }
}
int fogA[W], fogB[W];
void drawFog(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8;
    fogRow(fogA, sy + (t >> 2), t >> 2, kq, 6);
    fogRow(fogB, sy + (t >> 3) + 100, -(t >> 1), kq, 5);
    for (int x = 0; x < W; x++) buf[y * W + x] = lut[(fogA[x] * 2 + fogB[x]) / 3];
  }
}

// Wobble: an op-art checkerboard, bulging and sliding, each square lit at one corner.
void drawWobble(uint16_t *buf, int t, int kq) {
  for (int y = 0; y < H; y++) {
    int sy = (y * kq) >> 8;
    for (int x = 0; x < W; x++) {
      int sx = (x * kq) >> 8;
      int u = sx + (isin(sy * 2 + t) >> 3) + (isin(sx + sy - (t >> 1)) >> 4) + (t >> 2);
      int v = sy + (isin(sx * 3 - t) >> 3) + (isin(sy - sx + (t >> 1)) >> 4) - (t >> 3);
      int c = ((u >> 5) ^ (v >> 5)) & 1, shade = ((u & 31) + (v & 31)) * 2;
      buf[y * W + x] = lut[c ? 128 + shade : 127 - shade];
    }
  }
}

// Halftone: a hex grid of dots, each sized by a slow plasma under it.
#define DOT 11
void drawDots(uint16_t *buf, int t, int kq) {
  const int S = DOT * 256, half = S / 2, rmax = (half * 15) / 16;
  for (int y = 0; y < H; y++) {
    int Y = y * kq, row = Y / S, ly = Y - row * S - half;
    int shift = (row & 1) ? half : 0;
    for (int x = 0; x < W; x++) {
      int X = x * kq + shift, col = X / S, lx = X - col * S - half;
      int f = 128 + (isin(col * 9 + t) + isin(row * 7 - t) + isin((col + row) * 5 + (t >> 1))) / 3;
      int rr = (f * rmax) >> 8, d = lx * lx + ly * ly;
      int cov = (((rr * rr - d) / (2 * rr + 1)) * 256) / kq + 128;   // soft 1 px edge
      cov = cov < 0 ? 0 : cov > 255 ? 255 : cov;
      int fg = 70 + ((f * 185) >> 8);
      buf[y * W + x] = lut[12 + ((cov * (fg - 12)) >> 8)];
    }
  }
}

void initTables() {
  for (int i = 0; i < 256; i++) sinT[i] = (int8_t)(127 * sinf(i * 2 * PI / 256));
  for (int d = 0; d < H; d++) { int g = 255 - ((d * 3) >> 1); fallTab[d] = g > 0 ? (g * g) >> 8 : 0; }
  for (int ay = 0; ay < 120; ay++)
    for (int ax = 0; ax < 68; ax++) {
      int dx = 2 * ax, dy = 2 * ay + 1;
      tunDist[ay][ax] = (uint16_t)sqrt((double)(dx * dx + dy * dy));
      tunAng[ay][ax] = (uint8_t)(atan2((double)dy, (double)dx) * 128 / PI);
    }
  uint32_t r = 12345;
  for (int i = 0; i < 256; i++) { r = r * 1103515245u + 12345u; noiseT[i] = (r >> 16) & 255; }
  for (int i = 0; i < 32; i++) smooth32[i] = (i * i * (96 - 2 * i) * 256) / 32768;
  for (int i = 0; i < 600; i++) cellOf[i] = i / CELL + 1;
  for (int i = 0; i < 1500; i++) pairSqrt[i] = (uint8_t)(sqrt((double)(i * 16)) / 4);
  for (int i = 0; i < 64; i++) pairInv[i] = 2048 / (8 * i + 1);
}

void drawViz() {
  uint16_t *buf = canvas.getBuffer();
  int t = (int)phase, kq = (int)(256.0f / cfg.zoom);
  switch (cfg.viz) {
    case V_PLASMA:  drawPlasma(buf, t); break;
    case V_SILK:    drawSilk(buf, t, kq); break;
    case V_LAVA:    drawLava(buf, t, kq); break;
    case V_RIPPLES: drawRipples(buf, t, kq); break;
    case V_AURORA:  drawAurora(buf, t, kq); break;
    case V_TUNNEL:  drawTunnel(buf, t, kq); break;
    case V_KALEIDO: drawKaleido(buf, t, kq); break;
    case V_TOPO:    drawTopo(buf, t, kq); break;
    case V_BLOOM:   drawBloom(buf, t, kq); break;
    case V_GROOVY:  drawGroovy(buf, t, kq); break;
    case V_SWIRL:   drawSwirl(buf, t, kq); break;
    case V_WEAVE:   drawWeave(buf, t, kq); break;
    case V_CELLS:   drawCells(buf, t, kq); break;
    case V_FOG:     drawFog(buf, t, kq); break;
    case V_WOBBLE:  drawWobble(buf, t, kq); break;
    default:        drawDots(buf, t, kq); break;
  }
}

// ---- settings persistence (debounced to spare the flash)
void loadSettings() {
  prefs.begin("soft", true);
  cfg.viz = constrain(prefs.getInt("viz", 0), 0, NVIZ - 1);
  cfg.hue = constrain(prefs.getInt("hue", 190), 0, 255);
  cfg.speed = prefs.getFloat("speed", 1.0f);
  cfg.zoom = prefs.getFloat("zoom", 1.0f);
  cfg.brightness = prefs.getInt("bright", 255);
  prefs.end();
}

void saveSettings() {
  prefs.begin("soft", false);
  prefs.putInt("viz", cfg.viz);
  prefs.putInt("hue", cfg.hue);
  prefs.putFloat("speed", cfg.speed);
  prefs.putFloat("zoom", cfg.zoom);
  prefs.putInt("bright", cfg.brightness);
  prefs.end();
}

void loadBoardId() {
  prefs.begin("board", true);
  boardId = prefs.getInt("id", 0);
  prefs.end();
  if (boardId <= 0) boardId = 100 + (int)(ESP.getEfuseMac() % 900);
}

String macString() {
  uint8_t m[6];
  esp_efuse_mac_get_default(m);
  char buf[18];
  snprintf(buf, sizeof buf, "%02x:%02x:%02x:%02x:%02x:%02x", m[0], m[1], m[2], m[3], m[4], m[5]);
  return buf;
}

// USB serial commands used by tools/flash:
//   id        -> "id <series>-<id> mac <mac>"
//   id <n>    -> saves the ID, replies "ok <series>-<n>", restarts
void handleSerial() {
  static String line;
  while (Serial.available()) {
    char c = Serial.read();
    if (c != '\n' && c != '\r') { if (line.length() < 32) line += c; continue; }
    line.trim();
    if (line == "bat") {
      Serial.printf("bat gauge %d pct %.1f volt %.3f usb %d suspended %d plugged %d why %s\n",
                    gauge, batPct, batVolt, (int)tud_mounted(), (int)tud_suspended(), (int)plugged, powerWhy);
    } else if (line == "perf") {   // ms to draw one frame of each visualization
      int keep = cfg.viz;
      for (int v = 0; v < NVIZ; v++) {
        cfg.viz = v;
        uint32_t a = micros();
        for (int i = 0; i < 10; i++) drawViz();
        Serial.printf("%s %.1f ms\n", vizzes[v].name, (micros() - a) / 10000.0f);
      }
      cfg.viz = keep;
    } else if (line == "id") {
      Serial.printf("id %d-%d mac %s\n", SERIES, boardId, macString().c_str());
    } else if (line.startsWith("id ")) {
      int n = line.substring(3).toInt();
      if (n > 0 && n < 100000) {
        prefs.begin("board", false);
        prefs.putInt("id", n);
        prefs.end();
        Serial.printf("ok %d-%d\n", SERIES, n);
        Serial.flush();
        delay(100);
        ESP.restart();
      }
      Serial.println("err bad id");
    }
    line = "";
  }
}

void markDirty() { dirty = true; dirtyAt = millis(); }

// ---- pairing code
// The app pairs with a board by its ID: the board shows it large on screen (at power-on,
// when the D0/BOOT button is pressed, or when the app asks with "code=<seconds>"; the
// app's pairing screen asks every board nearby) and the user types it into the app.
// ms = 0 hides it. A board with its screen off lights up for the code, then goes dark again.
void setScreen(bool on);
void showCode(uint32_t ms) {
  codeUntil = ms ? millis() + ms : 0;
  if (ms && !cfg.screenOn) { codeWoke = true; setScreen(true); }
}

// The code full screen: digits stacked top to bottom on black, in the battery badge's
// pixel font at 6x (30x42 px each).
void drawCode() {
  String id = String(boardId);
  const int sz = 6, dw = 5 * sz, dh = 7 * sz, gap = 24;
  int n = id.length(), th = n * dh + (n - 1) * gap;
  int x0 = (W - dw) / 2 + 1, y0 = (H - th) / 2 + 6;   // a little below center looks centered
  canvas.fillScreen(ST77XX_BLACK);
  canvas.setTextSize(sz);
  canvas.setTextColor(ST77XX_WHITE);
  for (int i = 0; i < n; i++) {
    canvas.setCursor(x0, y0 + i * (dh + gap));
    canvas.print(id[i]);
  }
}

// D0/BOOT button (active low): shows the code for 15 s, or hides it if it's showing.
#define CODE_BUTTON 0
void checkButton(uint32_t now) {
  static bool was = false;
  static uint32_t changed = 0;
  bool down = digitalRead(CODE_BUTTON) == LOW;
  if (down == was || now - changed < 30) return;
  was = down;
  changed = now;
  if (down) showCode(codeUntil > now ? 0 : 15000);
}

// ---- settings from the app
// One setting from the app. Returns false for an unknown key.
bool applySetting(const String &k, const String &v) {
  if (k == "viz") cfg.viz = constrain(v.toInt(), 0, NVIZ - 1);
  else if (k == "hue") cfg.hue = constrain(v.toInt(), 0, 255);
  else if (k == "speed") cfg.speed = constrain(v.toFloat(), 0.0f, 4.0f);
  else if (k == "zoom") cfg.zoom = constrain(v.toFloat(), 0.4f, 3.0f);
  else if (k == "brightness") {
    cfg.brightness = constrain(v.toInt(), 0, 255);
    if (cfg.screenOn) analogWrite(TFT_BACKLITE, cfg.brightness);
  } else if (k == "on") { codeWoke = false; setScreen(v == "1" || v == "true"); }
  else if (k == "code") { showCode(v.toInt() > 0 ? v.toInt() * 1000 : 0); return true; }   // not a setting
  else return false;
  markDirty();
  return true;
}

// "hue=40&speed=1.5" -> applySetting for each pair
void applyQuery(const String &q) {
  int i = 0;
  while (i < (int)q.length()) {
    int amp = q.indexOf('&', i);
    if (amp < 0) amp = q.length();
    int eq = q.indexOf('=', i);
    if (eq > i && eq < amp) applySetting(q.substring(i, eq), q.substring(eq + 1, amp));
    i = amp + 1;
  }
}

// ---- Bluetooth LE
// For the iOS app. One service with three characteristics:
//   state  read/notify  compact JSON: {"id","v" viz,"h" hue,"p" phase,"s" speed,"z" zoom,
//                       "b" brightness,"o" on,"bat" percent or null,"pl" plugged,"ch" charging,
//                       "c" pairing code on screen}
//                       Notified when anything but the phase changes (kept short to fit one
//                       notification), and refreshed on every read so the phase is current.
//   set    write        a query string, e.g. "hue=40&speed=1.5"; "code=3" shows the pairing
//                       code (the ID) on screen for 3 s, "code=0" hides it
//   styles read         binary: count, then per style: name length, name, stop count, and
//                       4 bytes per stop (pos, hue offset mod 256, sat, val)
#define BLE_SVC    "4c0e0001-dc08-4c94-8a4e-8eba7851b457"
#define BLE_STATE  "4c0e0002-dc08-4c94-8a4e-8eba7851b457"
#define BLE_SET    "4c0e0003-dc08-4c94-8a4e-8eba7851b457"
#define BLE_STYLES "4c0e0004-dc08-4c94-8a4e-8eba7851b457"
BLECharacteristic bleState, bleSet, bleStyles;
portMUX_TYPE bleMux = portMUX_INITIALIZER_UNLOCKED;
String blePending;          // writes land here (BLE task) and are applied in loop()
bool bleUp = false;

String bleStateJson(bool withPhase) {
  String s = "{\"id\":\"" + String(SERIES) + "-" + String(boardId) + "\"";
  s += ",\"v\":" + String(cfg.viz) + ",\"h\":" + String(cfg.hue);
  if (withPhase) s += ",\"p\":" + String(phase, 1);
  s += ",\"s\":" + String(cfg.speed, 2) + ",\"z\":" + String(cfg.zoom, 2);
  s += ",\"b\":" + String(cfg.brightness) + ",\"o\":" + String(cfg.screenOn ? 1 : 0);
  s += ",\"bat\":" + (batPct >= 0 ? String(constrain((int)roundf(batPct), 0, 100)) : String("null"));
  s += ",\"pl\":" + String(plugged ? 1 : 0) + ",\"ch\":" + String(charging() ? 1 : 0);
  s += ",\"c\":" + String(codeUntil ? 1 : 0) + "}";   // the pairing code is on screen
  return s;
}

void beginBle() {
  if (!BLE.begin(deviceName)) { Serial.println("BLE failed to start"); return; }
  BLEServer srv = BLE.createServer();
  srv.onDisconnect([](BLEServer, const BLEConnInfo &, uint8_t) { BLE.startAdvertising(); });
  BLEService svc = srv.createService(BLEUUID(BLE_SVC));

  bleState = svc.createCharacteristic(BLEUUID(BLE_STATE), BLEProperty::Read | BLEProperty::Notify, BLEPermission::ReadOpen);
  bleState.onRead([](BLECharacteristic &c, const BLEConnInfo &) { c.setValue(bleStateJson(true)); });
  bleState.setValue(bleStateJson(true));

  bleSet = svc.createCharacteristic(BLEUUID(BLE_SET), BLEProperty::Write | BLEProperty::WriteNR, BLEPermission::WriteOpen);
  bleSet.onWrite([](BLECharacteristic &c, const BLEConnInfo &) {
    size_t n;
    const uint8_t *d = c.getValue(&n);
    String q;
    q.concat((const char *)d, n);
    portENTER_CRITICAL(&bleMux);
    blePending += blePending.length() ? "&" + q : q;
    portEXIT_CRITICAL(&bleMux);
  });

  uint8_t buf[512];
  size_t len = 0;
  buf[len++] = NVIZ;
  for (int i = 0; i < NVIZ; i++) {
    uint8_t nl = strlen(vizzes[i].name);
    buf[len++] = nl;
    memcpy(buf + len, vizzes[i].name, nl);
    len += nl;
    buf[len++] = vizzes[i].n;
    for (int j = 0; j < vizzes[i].n; j++) {
      const Stop &p = vizzes[i].stops[j];
      buf[len++] = p.pos; buf[len++] = (uint8_t)(p.dh & 255); buf[len++] = p.s; buf[len++] = p.v;
    }
  }
  bleStyles = svc.createCharacteristic(BLEUUID(BLE_STYLES), BLEProperty::Read, BLEPermission::ReadOpen);
  bleStyles.setValue(buf, len);

  srv.start();
  BLEAdvertising adv = BLE.getAdvertising();
  // 31 bytes per packet: the service UUID goes in the advertisement, the name in the scan response
  BLEAdvertisementData ad, sr;
  ad.setFlags(BLEAdvFlag::GeneralDisc | BLEAdvFlag::BrEdrNotSupported);
  ad.addServiceUUID(BLEUUID(BLE_SVC));
  sr.setName(deviceName);
  adv.setAdvertisementData(ad);
  adv.setScanResponseData(sr);
  adv.setScanResponse(true);
  BTStatus st = adv.start();
  bleUp = (bool)st;
  if (!bleUp) Serial.printf("BLE advertising failed: %s\n", st.toString());
}

// In loop(): apply queued writes, and notify subscribers when the state changes.
void serviceBle(uint32_t now) {
  if (!bleUp) return;
  String q;
  portENTER_CRITICAL(&bleMux);
  q = blePending;
  blePending = "";
  portEXIT_CRITICAL(&bleMux);
  if (q.length()) applyQuery(q);

  static String last;
  static uint32_t lastCheck = 0;
  if (now - lastCheck < 100 && !q.length()) return;
  lastCheck = now;
  String s = bleStateJson(false);
  if (s != last && bleState.getSubscribedCount() > 0) {
    last = s;
    bleState.setValue(s);
    bleState.notify();
  }
}

void setup() {
  Serial.begin(115200);

  // All board LEDs off: NeoPixel blanked then unpowered, red LED (D13) low
  rgbLedWrite(PIN_NEOPIXEL, 0, 0, 0);
  pinMode(NEOPIXEL_POWER, OUTPUT);
  digitalWrite(NEOPIXEL_POWER, LOW);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);

  loadSettings();
  loadBoardId();
  deviceName = "Soft Series " + String(SERIES) + "-" + String(boardId);

  // TFT power + backlight
  pinMode(TFT_I2C_POWER, OUTPUT);
  digitalWrite(TFT_I2C_POWER, HIGH);
  pinMode(TFT_BACKLITE, OUTPUT);
  analogWrite(TFT_BACKLITE, cfg.brightness);
  delay(10);

  beginGauge();
  readBattery(millis());

  tft.init(135, 240);
  tft.setSPISpeed(40000000);
  tft.setRotation(0);   // screen is mounted rotated; 0 = upright, portrait 135x240
  tft.fillScreen(ST77XX_BLACK);

  initTables();
  lastFrame = millis();
  pinMode(CODE_BUTTON, INPUT_PULLUP);
  showCode(6000);   // a few seconds of the pairing code at power-on

  beginBle();

  Serial.printf("Bluetooth \"%s\" %s\n", deviceName.c_str(), bleUp ? "advertising" : "failed");
}

// Screen off: backlight off and the ST7789 in sleep mode. Rendering stops too, so the
// board only keeps Bluetooth running.
void setScreen(bool on) {
  if (on == cfg.screenOn) return;
  cfg.screenOn = on;
  if (on) {
    tft.enableSleep(false);
    analogWrite(TFT_BACKLITE, cfg.brightness);
  } else {
    analogWrite(TFT_BACKLITE, 0);
    tft.enableSleep(true);
  }
}

void loop() {
  uint32_t t0 = millis();

  handleSerial();
  serviceBle(t0);
  checkButton(t0);

  if (dirty && t0 - dirtyAt > 2000) { saveSettings(); dirty = false; }
  if (!cfg.screenOn) { delay(10); return; }

  static int lutViz = -1, lutHue = -1;
  if (cfg.viz != lutViz || cfg.hue != lutHue) { buildLut(cfg.viz, cfg.hue); lutViz = cfg.viz; lutHue = cfg.hue; }

  // time-based so the web preview can run the same clock
  phase = fmodf(phase + 2 * cfg.speed * (t0 - lastFrame) / 33.0f, PHASE_WRAP);
  lastFrame = t0;
  if (t0 - lastV >= 250) { readBattery(t0); lastV = t0; }
  if (codeUntil && (int32_t)(codeUntil - t0) <= 0) {
    codeUntil = 0;
    if (codeWoke) { codeWoke = false; setScreen(false); return; }
  }
  if (codeUntil) drawCode();
  else {
    drawViz();
    if (plugged) drawBattery();   // USB power present (best guess; see readBattery)
  }
  tft.drawRGBBitmap(0, 0, canvas.getBuffer(), W, H);

  uint32_t dt = millis() - t0;
  if (dt < FRAME_MS) delay(FRAME_MS - dt);
}
