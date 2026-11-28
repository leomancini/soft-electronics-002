// Hello World for Adafruit Feather ESP32-S3 TFT
#include <Adafruit_GFX.h>
#include <Adafruit_ST7789.h>
#include <SPI.h>

Adafruit_ST7789 tft = Adafruit_ST7789(TFT_CS, TFT_DC, TFT_RST);

void setup() {
  Serial.begin(115200);

  // All board LEDs off: NeoPixel blanked then unpowered, red LED (D13) low
  rgbLedWrite(PIN_NEOPIXEL, 0, 0, 0);
  pinMode(NEOPIXEL_POWER, OUTPUT);
  digitalWrite(NEOPIXEL_POWER, LOW);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);

  // LEDs off: NeoPixel blanked then unpowered, red LED (D13) low
  rgbLedWrite(PIN_NEOPIXEL, 0, 0, 0);
  pinMode(NEOPIXEL_POWER, OUTPUT);
  digitalWrite(NEOPIXEL_POWER, LOW);
  pinMode(LED_BUILTIN, OUTPUT);
  digitalWrite(LED_BUILTIN, LOW);

  // Turn on the TFT / I2C power and the backlight
  pinMode(TFT_I2C_POWER, OUTPUT);
  digitalWrite(TFT_I2C_POWER, HIGH);
  pinMode(TFT_BACKLITE, OUTPUT);
  digitalWrite(TFT_BACKLITE, HIGH);
  delay(10);

  tft.init(135, 240);   // 1.14" 240x135 display
  tft.setRotation(0);   // screen is mounted rotated; 0 = upright, portrait 135x240
  tft.fillScreen(ST77XX_BLACK);

  tft.setTextColor(ST77XX_GREEN);
  tft.setTextSize(3);
  tft.setCursor(13, 90);
  tft.println("Hello,");
  tft.setCursor(13, 125);
  tft.println("World!");
}

void loop() {
  Serial.println("Hello, World!");
  delay(1000);
}
