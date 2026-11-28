// Plasma for the Adafruit Feather ESP32-S3 TFT, cycling through color palettes.
// Drawn into an off-screen canvas and pushed to the display in one go (no flicker).

#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <SPI.h>

#define W 135
#define H 240
#define FRAME_MS 33        // ~30 fps cap
#define PALETTE_MS 10000   // how long each palette shows
#define FADE_MS 2000       // crossfade into the next palette

Adafruit_ST7789 tft(TFT_CS, TFT_DC, TFT_RST);
GFXcanvas16 canvas(W, H);

struct RGB { uint8_t r, g, b; };
struct Palette { uint8_t n; RGB c[6]; };   // cyclic gradient stops

const Palette palettes[] = {
  {6, {{255,150,150}, {255,230,140}, {160,240,150}, {140,220,255}, {170,160,255}, {255,160,230}}}, // pastel rainbow
  {5, {{255,94,77}, {255,170,90}, {255,225,150}, {210,80,160}, {90,40,140}}},                     // sunset
  {5, {{0,40,90}, {0,120,180}, {80,210,220}, {220,255,250}, {0,90,140}}},                          // ocean
  {4, {{255,150,200}, {255,235,245}, {150,220,255}, {200,160,255}}},                               // cotton candy
  {5, {{40,0,0}, {200,30,0}, {255,160,0}, {255,250,200}, {150,20,0}}},                             // fire
  {4, {{255,0,180}, {120,0,255}, {0,220,255}, {255,120,220}}},                                     // vaporwave
  {4, {{20,80,40}, {120,200,60}, {240,250,150}, {60,160,120}}},                                    // forest
};
const int NPAL = sizeof(palettes) / sizeof(palettes[0]);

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

void drawPlasma(uint32_t f) {
  uint16_t *buf = canvas.getBuffer();
  int t = f * 2;
  for (int y = 0; y < H; y++) {
    int sy = isin(y * 2 - t) + isin((y + t) / 2);
    for (int x = 0; x < W; x++) {
      int v = isin(x * 3 + t) + sy + isin((x + y) * 2 + t / 2);
      buf[y * W + x] = lut[((v >> 2) + t) & 255];
    }
  }
}

uint32_t frame = 0;

void setup() {
  Serial.begin(115200);

  // All board LEDs off: NeoPixel blanked then unpowered, red LED (D13) low
  rgbLedWrite(PIN_NEOPIXEL, 0, 0, 0);
  pinMode(NEOPIXEL_POWER, OUTPUT);
  digitalWrite(NEOPIXEL_POWER, LOW);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);

  // TFT power + backlight
  pinMode(TFT_I2C_POWER, OUTPUT);
  digitalWrite(TFT_I2C_POWER, HIGH);
  pinMode(TFT_BACKLITE, OUTPUT);
  digitalWrite(TFT_BACKLITE, HIGH);
  delay(10);

  tft.init(135, 240);
  tft.setSPISpeed(40000000);
  tft.setRotation(0);   // screen is mounted rotated; 0 = upright, portrait 135x240
  tft.fillScreen(ST77XX_BLACK);

  for (int i = 0; i < 256; i++) sinT[i] = (int8_t)(127 * sinf(i * 2 * PI / 256));
}

void loop() {
  uint32_t t0 = millis();

  uint32_t ms = t0 % (PALETTE_MS * NPAL);
  int cur = ms / PALETTE_MS, into = ms % PALETTE_MS;
  int mix = into > PALETTE_MS - FADE_MS ? (into - (PALETTE_MS - FADE_MS)) * 256 / FADE_MS : 0;
  buildLut(palettes[cur], palettes[(cur + 1) % NPAL], mix);

  drawPlasma(frame++);
  tft.drawRGBBitmap(0, 0, canvas.getBuffer(), W, H);

  uint32_t dt = millis() - t0;
  if (dt < FRAME_MS) delay(FRAME_MS - dt);
}
