#pragma once
// Dual-mode Wi-Fi 3D Stream for MotoNav 1.75 (preserves 100% of BLE / iOS / UI features).
// - Normal boot: BLE mode (original MotoNav, untouched).
// - On "#WIFI3D,1" (via BLE): writes NVS one-shot flag -> ~1s soft reboot -> pure Wi-Fi SoftAP.
// - Pure Wi-Fi mode: 3-slot zero-flicker RX buffer, TCP:9001 ("MJ01" JPEG + "CMD\0" text),
//   supports both 320x320 (~25fps fast LUT upscale) and 466x466 native JPEG.
// - On "#WIFI3D,0" or 15s idle after disconnect: soft reboots cleanly back to BLE mode.

#include <WiFi.h>
#include <JPEGDEC.h>

static const char *W3D_SSID = "MotoNav-Stream";
static const char *W3D_PASS = "12345678";
static const int W3D_CH = 1;
static const uint16_t W3D_PORT = 9001;
static constexpr size_t W3D_MAX_BYTES = 64 * 1024;
static constexpr int W3D_SMALL_SIDE = 320;
static constexpr int W3D_R = LCD_WIDTH / 2;
static constexpr int W3D_R2 = W3D_R * W3D_R;

bool wifi3dMode = false;
static bool wifi3dStarted = false;
static bool wifi3dClientEverConnected = false;
static uint32_t wifi3dBootMs = 0;
static uint32_t wifi3dLastClientMs = 0;
static volatile bool wifi3dClientConnected = false;
static volatile bool wifi3dExitRequested = false;

// Full-duplex uplink events (Round Screen -> Phone over TCP 9001, e.g. "T,M,P" / "T,M,N" / "T,M,T")
static String w3dTxEvts[8];
static volatile int w3dTxHead = 0, w3dTxTail = 0;

// Instant Wi-Fi cover ("CVR\0") & text-bitmap ("IMG\0") staging buffers (zero-latency song switch!)
static uint8_t *w3dCvrBuf = nullptr;
static volatile uint32_t w3dCvrLen = 0;
static volatile bool w3dCvrPending = false;
static uint8_t *w3dImgBuf = nullptr;
static volatile uint32_t w3dImgLen = 0;
static volatile bool w3dImgPending = false;

static void wifi3dSendEvent(const String &evt);

// 3-slot RX ring: write slot NEVER collides with decodingSlot or readySlot -> ZERO flicker!
struct W3dSlot {
  uint8_t *buf = nullptr;
  uint32_t len = 0;
};
static W3dSlot w3dSlots[3];
static volatile int w3dReadySlot = -1;
static volatile int w3dDecodingSlot = -1;
static portMUX_TYPE w3dMux = portMUX_INITIALIZER_UNLOCKED;

static uint16_t *w3dSmallFb = nullptr;      // 320x320 RGB565 LE buffer in PSRAM
static uint16_t w3dScaleLut[LCD_WIDTH];     // 466 -> 0..319 precomputed map
static JPEGDEC w3dJpeg;
static uint16_t *w3dTargetFb = nullptr;
static bool w3dDecodingSmall = false;

static volatile uint32_t w3dRxFrames = 0;
static volatile uint32_t w3dDispFrames = 0;
static volatile uint32_t w3dDecUs = 0;
static volatile uint32_t w3dBytes = 0;
static uint32_t w3dStatAt = 0;

static inline bool wifi3dBootCheck() {
  Preferences pr;
  pr.begin("motonav", false);
  wifi3dMode = pr.getBool("wifi3d", false);
  if (wifi3dMode) {
    // One-shot flag: power cycling the screen always recovers to normal BLE mode.
    pr.putBool("wifi3d", false);
  }
  pr.end();
  return wifi3dMode;
}

static inline void wifi3dRequestSwitch(bool on) {
  Preferences pr;
  pr.begin("motonav", false);
  pr.putBool("wifi3d", on);
  pr.end();
  Serial.printf("[WIFI3D] Switching mode -> %s, restarting...\n", on ? "WIFI3D" : "BLE");
  delay(80);
  ESP.restart();
}

static inline uint32_t w3dRdU32(const uint8_t *p) {
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void wifi3dSendEvent(const String &evt) {
  if (!wifi3dClientConnected || evt.length() == 0) return;
  portENTER_CRITICAL(&w3dMux);
  int next = (w3dTxHead + 1) & 7;
  if (next != w3dTxTail) {
    w3dTxEvts[w3dTxHead] = evt;
    w3dTxHead = next;
  }
  portEXIT_CRITICAL(&w3dMux);
}

static void w3dFlushUplink(WiFiClient &client) {
  while (w3dTxTail != w3dTxHead && client.connected()) {
    String ev;
    portENTER_CRITICAL(&w3dMux);
    if (w3dTxTail != w3dTxHead) {
      ev = w3dTxEvts[w3dTxTail];
      w3dTxEvts[w3dTxTail] = "";
      w3dTxTail = (w3dTxTail + 1) & 7;
    }
    portEXIT_CRITICAL(&w3dMux);
    if (ev.length()) {
      ev += '\n';
      client.write((const uint8_t *)ev.c_str(), ev.length());
    }
  }
}

static bool w3dReadExact(WiFiClient &c, uint8_t *dst, uint32_t len, uint32_t timeoutMs) {
  uint32_t got = 0;
  uint32_t t0 = millis();
  while (got < len && c.connected()) {
    w3dFlushUplink(c);
    int avail = c.available();
    if (avail > 0) {
      size_t n = len - got;
      if (n > 4096) n = 4096;
      int r = c.read(dst + got, n);
      if (r > 0) { got += r; t0 = millis(); }
    } else {
      if (millis() - t0 > timeoutMs) return false;
      vTaskDelay(1);
    }
  }
  return got == len;
}

static void w3dEnqueueCmd(const uint8_t *data, size_t len) {
  if (!rxq || len == 0) return;
  if (len > RXQ_MAX) len = RXQ_MAX;
  portENTER_CRITICAL(&mux);
  int next = (rxHead + 1) % RXQ_SLOTS;
  if (next == rxTail) rxTail = (rxTail + 1) % RXQ_SLOTS;
  rxq[rxHead].len = len;
  memcpy(rxq[rxHead].data, data, len);
  rxHead = next;
  portEXIT_CRITICAL(&mux);
}

static WiFiServer w3dServer(W3D_PORT);

static void w3dTcpTask(void *) {
  w3dServer.begin();
  w3dServer.setNoDelay(true);
  Serial.printf("[WIFI3D] TCP listening on 192.168.4.1:%u\n", W3D_PORT);

  uint8_t hdr[8];
  static uint8_t cmdBuf[512];

  for (;;) {
    WiFiClient client = w3dServer.accept();
    if (!client) { vTaskDelay(10); continue; }
    client.setNoDelay(true);
    wifi3dClientConnected = true;
    wifi3dClientEverConnected = true;
    wifi3dLastClientMs = millis();
    Serial.println("[WIFI3D] Client connected");

    while (client.connected() && !wifi3dExitRequested) {
      if (!w3dReadExact(client, hdr, 8, 5000)) break;
      wifi3dLastClientMs = millis();

      // Text command channel: "CMD\0" + u32 len + utf8 text
      if (hdr[0] == 'C' && hdr[1] == 'M' && hdr[2] == 'D' && hdr[3] == 0) {
        uint32_t clen = w3dRdU32(hdr + 4);
        if (clen == 0 || clen >= sizeof(cmdBuf)) break;
        if (!w3dReadExact(client, cmdBuf, clen, 2000)) break;
        cmdBuf[clen] = 0;
        if (strncmp((const char *)cmdBuf, "#WIFI3D,0", 9) == 0) {
          wifi3dExitRequested = true;
          break;
        }
        w3dEnqueueCmd(cmdBuf, clen);
        continue;
      }

      // Instant Cover Art channel: "CVR\0" + u32 len + raw CVR payload
      if (hdr[0] == 'C' && hdr[1] == 'V' && hdr[2] == 'R' && hdr[3] == 0) {
        uint32_t clen = w3dRdU32(hdr + 4);
        if (clen == 0 || clen > COVER_MAX || !w3dCvrBuf) break;
        if (!w3dReadExact(client, w3dCvrBuf, clen, 3000)) break;
        w3dCvrLen = clen;
        w3dCvrPending = true;
        continue;
      }

      // Instant Text Bitmap channel: "IMG\0" + u32 len + [u8 slot, u16le w, u8 h, data...]
      if (hdr[0] == 'I' && hdr[1] == 'M' && hdr[2] == 'G' && hdr[3] == 0) {
        uint32_t ilen = w3dRdU32(hdr + 4);
        if (ilen < 4 || ilen > IMG_MAX + 4 || !w3dImgBuf) break;
        if (!w3dReadExact(client, w3dImgBuf, ilen, 2000)) break;
        w3dImgLen = ilen;
        w3dImgPending = true;
        continue;
      }

      // Video frame channel: "MJ01" + u32 len + JPEG
      if (hdr[0] != 'M' || hdr[1] != 'J' || hdr[2] != '0' || hdr[3] != '1') {
        Serial.println("[WIFI3D] Bad magic");
        break;
      }
      uint32_t len = w3dRdU32(hdr + 4);
      if (len == 0 || len > W3D_MAX_BYTES) break;

      // Pick a free slot strictly different from both decodingSlot and readySlot!
      int slot = 0;
      portENTER_CRITICAL(&w3dMux);
      for (int i = 0; i < 3; i++) {
        if (i != w3dDecodingSlot && i != w3dReadySlot) { slot = i; break; }
      }
      portEXIT_CRITICAL(&w3dMux);

      if (!w3dReadExact(client, w3dSlots[slot].buf, len, 3000)) break;
      w3dSlots[slot].len = len;
      w3dRxFrames++;

      portENTER_CRITICAL(&w3dMux);
      w3dReadySlot = slot;
      portEXIT_CRITICAL(&w3dMux);
    }

    client.stop();
    wifi3dClientConnected = false;
    wifi3dLastClientMs = millis();
    Serial.println("[WIFI3D] Client disconnected");
  }
}

static int w3dDrawCb(JPEGDRAW *pDraw) {
  const int x0 = pDraw->x, y0 = pDraw->y, w = pDraw->iWidth, h = pDraw->iHeight;
  if (w3dDecodingSmall) {
    const int copyW = (x0 + w > W3D_SMALL_SIDE) ? (W3D_SMALL_SIDE - x0) : w;
    const int copyH = (y0 + h > W3D_SMALL_SIDE) ? (W3D_SMALL_SIDE - y0) : h;
    if (copyW <= 0 || copyH <= 0) return 1;
    const uint16_t *src = pDraw->pPixels;
    uint16_t *dst = w3dSmallFb + (size_t)y0 * W3D_SMALL_SIDE + x0;
    for (int r = 0; r < copyH; r++) {
      memcpy(dst, src, copyW * sizeof(uint16_t));
      dst += W3D_SMALL_SIDE;
      src += w;
    }
    return 1;
  }
  // 466x466 direct decode into framebuffer (skip MCUs outside circle)
  int nx = (W3D_R < x0) ? x0 : ((W3D_R > x0 + w - 1) ? (x0 + w - 1) : W3D_R);
  int ny = (W3D_R < y0) ? y0 : ((W3D_R > y0 + h - 1) ? (y0 + h - 1) : W3D_R);
  int dx = nx - W3D_R, dy = ny - W3D_R;
  if (dx * dx + dy * dy > W3D_R2 + 64) return 1;
  const int copyW = (x0 + w > LCD_WIDTH) ? (LCD_WIDTH - x0) : w;
  const int copyH = (y0 + h > LCD_HEIGHT) ? (LCD_HEIGHT - y0) : h;
  if (copyW <= 0 || copyH <= 0) return 1;
  const uint16_t *src = pDraw->pPixels;
  uint16_t *dst = w3dTargetFb + (size_t)y0 * LCD_WIDTH + x0;
  for (int r = 0; r < copyH; r++) {
    memcpy(dst, src, copyW * sizeof(uint16_t));
    dst += LCD_WIDTH;
    src += w;
  }
  return 1;
}

static void __attribute__((optimize("O3"))) w3dUpscale320To466(uint16_t *fb) {
  for (int y = 0; y < LCD_HEIGHT; y++) {
    uint16_t *dst = fb + (size_t)y * LCD_WIDTH;
    const int hw = rotSpan[y];
    if (hw <= 0) {
      memset(dst, 0, LCD_WIDTH * sizeof(uint16_t));
      continue;
    }
    const int x0 = W3D_R - hw;
    const int x1 = W3D_R + hw;
    if (x0 > 0) memset(dst, 0, x0 * sizeof(uint16_t));
    if (x1 + 1 < LCD_WIDTH) memset(dst + x1 + 1, 0, (LCD_WIDTH - 1 - x1) * sizeof(uint16_t));
    const uint16_t *srcRow = w3dSmallFb + (size_t)w3dScaleLut[y] * W3D_SMALL_SIDE;
    for (int x = x0; x <= x1; x++) {
      dst[x] = srcRow[w3dScaleLut[x]];
    }
  }
}

static void wifi3dStart() {
  if (wifi3dStarted) return;
  wifi3dStarted = true;
  wifi3dBootMs = millis();
  wifi3dLastClientMs = wifi3dBootMs;
  w3dStatAt = wifi3dBootMs;

  for (int i = 0; i < LCD_WIDTH; i++) {
    int v = (i * W3D_SMALL_SIDE) / LCD_WIDTH;
    w3dScaleLut[i] = (uint16_t)(v < W3D_SMALL_SIDE ? v : W3D_SMALL_SIDE - 1);
  }
  for (int i = 0; i < 3; i++) {
    w3dSlots[i].buf = (uint8_t *)ps_malloc(W3D_MAX_BYTES);
  }
  w3dSmallFb = (uint16_t *)ps_malloc((size_t)W3D_SMALL_SIDE * W3D_SMALL_SIDE * sizeof(uint16_t));
  w3dCvrBuf = (uint8_t *)ps_malloc(COVER_MAX);
  w3dImgBuf = (uint8_t *)ps_malloc(IMG_MAX + 16);

  WiFi.persistent(false);
  WiFi.mode(WIFI_OFF);
  delay(80);
  WiFi.mode(WIFI_AP);
  delay(80);
  IPAddress apIp(192, 168, 4, 1), apMask(255, 255, 255, 0);
  WiFi.softAPConfig(apIp, apIp, apMask);
  bool apOk = WiFi.softAP(W3D_SSID, W3D_PASS, W3D_CH, 0, 4);
  WiFi.setSleep(false);
  WiFi.setTxPower(WIFI_POWER_15dBm);
  Serial.printf("[WIFI3D] SoftAP ok=%d SSID=%s IP=%s int_free=%u\n",
                (int)apOk, W3D_SSID, WiFi.softAPIP().toString().c_str(),
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));

  xTaskCreatePinnedToCore(w3dTcpTask, "w3dTcp", 6144, nullptr, 2, nullptr, 0);

  // Show clean connecting screen on AMOLED
  gfx->fillScreen(0x0000);
  gfx->drawCircle(W3D_R, W3D_R, 226, 0x07FF);
  gfx->setTextColor(0xFFFF);
  gfx->setTextSize(2);
  gfx->setCursor(115, 200);
  gfx->println("MotoNav 3D WiFi");
  gfx->setCursor(122, 234);
  gfx->println("MotoNav-Stream");
  flushSync();
}

// Called from loop() when wifi3dMode == true. Returns true if a frame was drawn.
static bool wifi3dLoopTick() {
  uint32_t now = millis();

  if (now - w3dStatAt >= 1000) {
    w3dStatAt = now;
    uint32_t rx = w3dRxFrames;   w3dRxFrames = 0;
    uint32_t df = w3dDispFrames; w3dDispFrames = 0;
    uint32_t du = w3dDecUs;      w3dDecUs = 0;
    uint32_t jb = w3dBytes;      w3dBytes = 0;
    Serial.printf("[WIFI3D] disp=%lu fps | rx=%lu fps | dec=%.1f ms | avg=%.1f KB | sta=%d\n",
                  (unsigned long)df, (unsigned long)rx,
                  df ? (du / 1000.0f / df) : 0.0f,
                  df ? (jb / 1024.0f / df) : 0.0f,
                  WiFi.softAPgetStationNum());
  }

  // Auto-return to BLE mode when navigation ends or times out
  if (wifi3dExitRequested) {
    wifi3dRequestSwitch(false);
    return false;
  }
  if (!wifi3dClientConnected) {
    uint32_t idleLimit = wifi3dClientEverConnected ? 15000UL : 60000UL;
    if (now - wifi3dLastClientMs > idleLimit) {
      Serial.println("[WIFI3D] Idle timeout -> returning to BLE mode");
      wifi3dRequestSwitch(false);
      return false;
    }
  }

  // Forward round-screen touch/music events (e.g. "T,M,P" / "T,M,N" / "T,M,T") back to phone over TCP
  if (wifi3dClientConnected && pendingEvt.length()) {
    wifi3dSendEvent(pendingEvt);
    pendingEvt = "";
  }

  // Process instant Wi-Fi cover art ("CVR\0") & text bitmaps ("IMG\0") on Core 1
  if (w3dCvrPending && w3dCvrBuf) {
    uint32_t clen = w3dCvrLen;
    w3dCvrPending = false;
    parseCover(w3dCvrBuf, clen);
    musicDirty = true;
  }
  if (w3dImgPending && w3dImgBuf) {
    uint32_t ilen = w3dImgLen;
    w3dImgPending = false;
    if (ilen >= 4) {
      int slot = w3dImgBuf[0];
      int w = w3dImgBuf[1] | (w3dImgBuf[2] << 8);
      int h = w3dImgBuf[3];
      if (slot < IMG_SLOTS) {
        TextImg &im = imgs[slot];
        if (w == 0 || h == 0) {
          im.showW = 0; im.showH = 0; im.recvId = -1;
        } else {
          int dataLen = (int)ilen - 4;
          int total = ((w + 1) / 2) * h;
          if (total <= IMG_MAX && dataLen > 0) {
            if (dataLen > total) dataLen = total;
            memcpy(im.show, w3dImgBuf + 4, dataLen);
            im.showW = w; im.showH = h; im.recvId = -1;
          }
        }
        if (slot == 5 || slot == 6 || slot == 12) musicDirty = true;
      }
    }
  }

  // Only draw 3D stream when on navigation page (page == 0) and not sliding/power-menu
  if (page != 0 || sliding || powerMenuOn || callOn) return false;

  int slot = -1;
  portENTER_CRITICAL(&w3dMux);
  if (w3dReadySlot >= 0) {
    slot = w3dReadySlot;
    w3dReadySlot = -1;
    w3dDecodingSlot = slot;
  }
  portEXIT_CRITICAL(&w3dMux);
  if (slot < 0) return false;

  uint8_t *data = w3dSlots[slot].buf;
  uint32_t len = w3dSlots[slot].len;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) {
    portENTER_CRITICAL(&w3dMux);
    w3dDecodingSlot = -1;
    portEXIT_CRITICAL(&w3dMux);
    return false;
  }

  uint32_t t0 = micros();
  bool ok = false;
  if (w3dJpeg.openRAM(data, (int)len, w3dDrawCb)) {
    int jw = w3dJpeg.getWidth();
    w3dDecodingSmall = (jw <= W3D_SMALL_SIDE && w3dSmallFb != nullptr);
    w3dTargetFb = fb;
    w3dJpeg.setPixelType(RGB565_LITTLE_ENDIAN);
    ok = (w3dJpeg.decode(0, 0, 0) == 1);
    w3dJpeg.close();
    if (ok && w3dDecodingSmall) {
      w3dUpscale320To466(fb);
    }
  }
  uint32_t decUs = micros() - t0;

  portENTER_CRITICAL(&w3dMux);
  w3dDecodingSlot = -1;
  portEXIT_CRITICAL(&w3dMux);

  if (ok) {
    w3dDecUs += decUs;
    w3dDispFrames++;
    w3dBytes += len;
    frameIsMap = true;
    needFlush = true;
    inNav = true;
    lastRxMs = now;
    return true;
  }
  return false;
}
