// Soft: plasma for the Adafruit Feather ESP32-S3 TFT, cycling through color palettes.
// Drawn into an off-screen canvas and pushed to the display in one go (no flicker).
//
// The board runs its own Wi-Fi access point. Join it from a phone or Mac and a
// control page opens (captive portal), or browse to http://soft.local
// (http://192.168.4.1 also works). Settings persist across reboots.

#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <SPI.h>
#include <WiFi.h>
#include <WebServer.h>
#include <DNSServer.h>
#include <ESPmDNS.h>
#include <Preferences.h>
#include <esp_mac.h>
#include "page.h"

// Wi-Fi credentials live in secrets.h (gitignored). Without it the AP is open.
#if __has_include("secrets.h")
#include "secrets.h"
#endif

// Each board has an ID; its Wi-Fi network is "Soft Series <SERIES>-<ID>".
// The ID lives in NVS, so uploads keep it. tools/flash sets it over USB serial
// ("id <n>"); until then one is derived from the MAC.
#define SERIES 2
int boardId = 0;
String apName;
#ifndef AP_PASS
#define AP_PASS ""
#endif

#define W 135
#define H 240
#define FRAME_MS 33   // ~30 fps cap
#define FADE_MS 0     // crossfade between palettes (0 = switch instantly)

Adafruit_ST7789 tft(TFT_CS, TFT_DC, TFT_RST);
GFXcanvas16 canvas(W, H);
WebServer server(80);
DNSServer dns;
Preferences prefs;

struct RGB { uint8_t r, g, b; };
struct Palette { const char *name; uint8_t n; RGB c[6]; };   // cyclic gradient stops

const Palette palettes[] = {
  {"Pastel rainbow", 6, {{255,150,150}, {255,230,140}, {160,240,150}, {140,220,255}, {170,160,255}, {255,160,230}}},
  {"Sunset",         5, {{255,94,77}, {255,170,90}, {255,225,150}, {210,80,160}, {90,40,140}}},
  {"Ocean",          5, {{0,40,90}, {0,120,180}, {80,210,220}, {220,255,250}, {0,90,140}}},
  {"Cotton candy",   4, {{255,150,200}, {255,235,245}, {150,220,255}, {200,160,255}}},
  {"Fire",           5, {{40,0,0}, {200,30,0}, {255,160,0}, {255,250,200}, {150,20,0}}},
  {"Vaporwave",      4, {{255,0,180}, {120,0,255}, {0,220,255}, {255,120,220}}},
  {"Forest",         4, {{20,80,40}, {120,200,60}, {240,250,150}, {60,160,120}}},
};
const int NPAL = sizeof(palettes) / sizeof(palettes[0]);

// ---- user-controllable settings (persisted)
struct Settings {
  int palette = 0;
  float speed = 1.0f;     // 0 = paused
  float zoom = 1.0f;      // >1 = bigger blobs
  int brightness = 255;   // backlight 0..255
} cfg;

// ---- animation state
int fromPal = 0, toPal = 0;
uint32_t fadeStart = 0;
float phase = 0;          // advances 2*speed per 33 ms, wrapped to 0..512
uint32_t lastFrame = 0;
bool dirty = false;
uint32_t dirtyAt = 0;

int8_t sinT[256];
inline int8_t isin(int a) { return sinT[a & 255]; }

uint16_t rgb(uint8_t r, uint8_t g, uint8_t b) {
  return ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3);
}

uint16_t lut[256];

RGB sample(const Palette &p, int i) {
  int pos = i * p.n;                 // 0 .. 256*n
  int seg = pos >> 8, frac = pos & 255;
  const RGB &a = p.c[seg % p.n], &b = p.c[(seg + 1) % p.n];
  return {(uint8_t)(a.r + (b.r - a.r) * frac / 256),
          (uint8_t)(a.g + (b.g - a.g) * frac / 256),
          (uint8_t)(a.b + (b.b - a.b) * frac / 256)};
}

// Build the 256-entry color table, blending palette a into b by mix (0..256).
void buildLut(const Palette &a, const Palette &b, int mix) {
  for (int i = 0; i < 256; i++) {
    RGB x = sample(a, i), y = sample(b, i);
    lut[i] = rgb(x.r + (y.r - x.r) * mix / 256,
                 x.g + (y.g - x.g) * mix / 256,
                 x.b + (y.b - x.b) * mix / 256);
  }
}

int colTerm[W], rowTerm[H], diagTerm[W + H];

void drawPlasma() {
  uint16_t *buf = canvas.getBuffer();
  int t = (int)phase;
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

void goToPalette(int p) {
  fromPal = toPal;
  toPal = p;
  fadeStart = millis();
  cfg.palette = p;
}

// ---- settings persistence (debounced to spare the flash)
void loadSettings() {
  prefs.begin("soft", true);
  cfg.palette = constrain(prefs.getInt("pal", 0), 0, NPAL - 1);
  cfg.speed = prefs.getFloat("speed", 1.0f);
  cfg.zoom = prefs.getFloat("zoom", 1.0f);
  cfg.brightness = prefs.getInt("bright", 255);
  prefs.end();
}

void saveSettings() {
  prefs.begin("soft", false);
  prefs.putInt("pal", cfg.palette);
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
    if (line == "id") {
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

// ---- web
void sendState() {
  String s;
  s.reserve(1400);
  uint32_t now = millis();
  s += "{\"id\":\"" + String(SERIES) + "-" + String(boardId) + "\"";
  s += ",\"palette\":" + String(toPal);
  s += ",\"from\":" + String(fromPal);
  s += ",\"sinceFade\":" + String(now - fadeStart);
  s += ",\"phase\":" + String(phase, 3);
  s += ",\"fade\":" + String(FADE_MS);
  s += ",\"speed\":" + String(cfg.speed, 2);
  s += ",\"zoom\":" + String(cfg.zoom, 2);
  s += ",\"brightness\":" + String(cfg.brightness);
  s += ",\"palettes\":[";
  for (int i = 0; i < NPAL; i++) {
    if (i) s += ",";
    s += "{\"name\":\"" + String(palettes[i].name) + "\",\"colors\":[";
    for (int j = 0; j < palettes[i].n; j++) {
      char hex[10];
      snprintf(hex, sizeof hex, "\"#%02x%02x%02x\"", palettes[i].c[j].r, palettes[i].c[j].g, palettes[i].c[j].b);
      if (j) s += ",";
      s += hex;
    }
    s += "]}";
  }
  s += "]}";
  server.sendHeader("Cache-Control", "no-store");
  server.send(200, "application/json", s);
}

void handleSet() {
  if (server.hasArg("palette")) {
    int p = constrain(server.arg("palette").toInt(), 0, NPAL - 1);
    if (p != toPal) goToPalette(p);
  }
  if (server.hasArg("speed")) cfg.speed = constrain(server.arg("speed").toFloat(), 0.0f, 4.0f);
  if (server.hasArg("zoom")) cfg.zoom = constrain(server.arg("zoom").toFloat(), 0.4f, 3.0f);
  if (server.hasArg("brightness")) {
    cfg.brightness = constrain(server.arg("brightness").toInt(), 0, 255);
    analogWrite(TFT_BACKLITE, cfg.brightness);
  }
  markDirty();
  sendState();
}

#define HOSTNAME "soft"
#define HOME_URL "http://" HOSTNAME ".local/"

// Anything not addressed to soft.local or the raw IP is redirected to the nice URL.
bool redirectToHome() {
  String host = server.hostHeader();
  if (host == HOSTNAME ".local" || host == WiFi.softAPIP().toString()) return false;
  server.sendHeader("Location", HOME_URL, true);
  server.send(302, "text/plain", "");
  return true;
}

void handlePage() {
  if (redirectToHome()) return;
  server.sendHeader("Cache-Control", "no-store");
  server.send_P(200, "text/html", PAGE_HTML);
}

// Anything else (captive-portal probes, random URLs) goes to the control page.
void handleNotFound() {
  server.sendHeader("Location", HOME_URL, true);
  server.send(302, "text/plain", "");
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
  apName = "Soft Series " + String(SERIES) + "-" + String(boardId);

  // TFT power + backlight
  pinMode(TFT_I2C_POWER, OUTPUT);
  digitalWrite(TFT_I2C_POWER, HIGH);
  pinMode(TFT_BACKLITE, OUTPUT);
  analogWrite(TFT_BACKLITE, cfg.brightness);
  delay(10);

  tft.init(135, 240);
  tft.setSPISpeed(40000000);
  tft.setRotation(0);   // screen is mounted rotated; 0 = upright, portrait 135x240
  tft.fillScreen(ST77XX_BLACK);

  for (int i = 0; i < 256; i++) sinT[i] = (int8_t)(127 * sinf(i * 2 * PI / 256));
  fromPal = toPal = cfg.palette;
  fadeStart = millis() - FADE_MS;
  lastFrame = millis();

  // Access point + captive portal
  WiFi.mode(WIFI_AP);
  WiFi.softAPConfig(IPAddress(192, 168, 4, 1), IPAddress(192, 168, 4, 1), IPAddress(255, 255, 255, 0));
  WiFi.softAP(apName.c_str(), strlen(AP_PASS) >= 8 ? AP_PASS : nullptr);
  WiFi.setSleep(false);
  dns.start(53, "*", WiFi.softAPIP());
  MDNS.begin(HOSTNAME);
  MDNS.addService("http", "tcp", 80);

  server.on("/", handlePage);
  server.on("/api/state", sendState);
  server.on("/api/set", handleSet);
  server.onNotFound(handleNotFound);
  server.begin();

  Serial.printf("AP \"%s\" up at %s\n", apName.c_str(), WiFi.softAPIP().toString().c_str());
}

void loop() {
  uint32_t t0 = millis();

  dns.processNextRequest();
  server.handleClient();
  handleSerial();

  if (dirty && t0 - dirtyAt > 2000) { saveSettings(); dirty = false; }

  int mix = FADE_MS ? min<uint32_t>(256, (t0 - fadeStart) * 256 / FADE_MS) : 256;
  buildLut(palettes[fromPal], palettes[toPal], mix);

  // time-based so the web preview can run the same clock
  phase = fmodf(phase + 2 * cfg.speed * (t0 - lastFrame) / 33.0f, 512.0f);
  lastFrame = t0;
  drawPlasma();
  tft.drawRGBBitmap(0, 0, canvas.getBuffer(), W, H);

  uint32_t dt = millis() - t0;
  if (dt < FRAME_MS) delay(FRAME_MS - dt);
}
