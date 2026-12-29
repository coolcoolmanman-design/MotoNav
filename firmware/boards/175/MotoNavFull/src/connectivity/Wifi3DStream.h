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
volatile bool wifi3dClientConnected = false;
static volatile bool wifi3dExitRequested = false;

// Full-duplex uplink events (Round Screen -> Phone over TCP 9001, e.g. "T,M,P" / "T,M,N" / "T,M,T")
// Fixed-size slots (no String alloc inside the critical section): single producer
// (main loop) copies into the unpublished head slot, then publishes the index;
// single consumer (TCP task) copies out of the tail slot before releasing it.
static char w3dTxEvts[8][32];
static uint8_t w3dTxLens[8];
static volatile int w3dTxHead = 0, w3dTxTail = 0;

// Instant Wi-Fi cover ("CVR\0") & text-bitmap ("IMG\0") staging buffers (zero-latency song switch!)
// Double-buffered: the TCP task never writes the slot the main loop is parsing;
// it overwrites the other slot (latest frame wins) and publishes it by index swap.
static uint8_t *w3dCvrBuf[2] = {nullptr, nullptr};
static uint32_t w3dCvrLen[2] = {0, 0};
static volatile int w3dCvrReady = -1;    // slot published by TCP, awaiting parse
static volatile int w3dCvrParsing = -1;  // slot owned by main loop while parsing
static uint8_t *w3dImgBuf[2] = {nullptr, nullptr};
static uint32_t w3dImgLen[2] = {0, 0};
static volatile int w3dImgReady = -1;
static volatile int w3dImgParsing = -1;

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
static uint16_t *w3dFullFb = nullptr;       // 466x466 staging (lazy): decode here, commit on success only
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
  size_t len = evt.length();
  if (len >= sizeof(w3dTxEvts[0])) len = sizeof(w3dTxEvts[0]) - 1;
  int head = w3dTxHead;
  int next = (head + 1) & 7;
  if (next == w3dTxTail) return;               // full: drop (events are best-effort)
  memcpy(w3dTxEvts[head], evt.c_str(), len);   // unpublished slot: copy outside critical
  w3dTxLens[head] = (uint8_t)len;
  portENTER_CRITICAL(&w3dMux);
  w3dTxHead = next;                            // publish by index only
  portEXIT_CRITICAL(&w3dMux);
}

static void w3dFlushUplink(WiFiClient &client) {
  while (w3dTxTail != w3dTxHead && client.connected()) {
    int tail = w3dTxTail;
    char ev[sizeof(w3dTxEvts[0]) + 1];
    uint8_t len = w3dTxLens[tail];
    if (len >= sizeof(ev)) len = sizeof(ev) - 1;
    memcpy(ev, w3dTxEvts[tail], len);          // slot stays ours until tail advances
    portENTER_CRITICAL(&w3dMux);
    w3dTxTail = (tail + 1) & 7;                // release by index only
    portEXIT_CRITICAL(&w3dMux);
    if (len) {
      ev[len] = '\n';
      client.write((const uint8_t *)ev, len + 1);
    }
  }
}

// Absolute deadline for the whole read: a slow drip cannot keep the sole TCP
// client (and Wi-Fi mode) alive forever. read()<=0 also waits and counts
// against the deadline instead of busy-spinning.
static bool w3dReadExact(WiFiClient &c, uint8_t *dst, uint32_t len, uint32_t timeoutMs) {
  if (!dst && len) return false;               // never read into a null buffer
  uint32_t got = 0;
  uint32_t deadline = millis() + timeoutMs;
  while (got < len && c.connected()) {
    w3dFlushUplink(c);
    int avail = c.available();
    if (avail > 0) {
      size_t n = len - got;
      if (n > 4096) n = 4096;
      int r = c.read(dst + got, n);
      if (r > 0) { got += r; continue; }
    }
    if ((int32_t)(millis() - deadline) >= 0) return false;
    vTaskDelay(1);
  }
  return got == len;
}

// Consume and drop len bytes (oversized/unallocatable payload) so the stream
// stays in sync without disconnecting.
static bool w3dDiscardExact(WiFiClient &c, uint32_t len, uint32_t timeoutMs) {
  static uint8_t scratch[512];
  uint32_t deadline = millis() + timeoutMs;   // one absolute deadline for all chunks
  while (len) {
    int32_t remain = (int32_t)(deadline - millis());
    if (remain <= 0) return false;
    uint32_t n = len > sizeof(scratch) ? sizeof(scratch) : len;
    if (!w3dReadExact(c, scratch, n, (uint32_t)remain)) return false;
    len -= n;
  }
  return true;
}

// Claim a CVR/IMG write slot: never the slot being parsed. Unpublishes the
// slot first so the main loop cannot start parsing it mid-write.
// Returns -1 when the channel buffers are unavailable.
static int w3dClaimWriteSlot(uint8_t *bufs[2], volatile int &ready, volatile int &parsing) {
  int slot;
  portENTER_CRITICAL(&w3dMux);
  slot = (parsing == 0) ? 1 : 0;
  if (ready == slot) ready = -1;
  portEXIT_CRITICAL(&w3dMux);
  return bufs[slot] ? slot : -1;
}

static void w3dPublishSlot(volatile int &ready, int slot) {
  portENTER_CRITICAL(&w3dMux);
  ready = slot;
  portEXIT_CRITICAL(&w3dMux);
}

static void w3dEnqueueCmd(const uint8_t *data, size_t len) {
  if (!rxq || !data || len == 0) return;
  if (len > RXQ_MAX) len = RXQ_MAX;
  // Wi-Fi mode is pure (BLE never started), so this task is the only rxq
  // producer: copy into the unpublished head slot outside the critical
  // section, then publish by index. Full queue drops the oldest, as before.
  int head = rxHead;
  memcpy(rxq[head].data, data, len);
  rxq[head].len = (uint16_t)len;
  portENTER_CRITICAL(&mux);
  int next = (head + 1) % RXQ_SLOTS;
  if (next == rxTail) rxTail = (rxTail + 1) % RXQ_SLOTS;
  rxHead = next;
  portEXIT_CRITICAL(&mux);
}

// CMD whitelist: Wi-Fi has no per-command auth, so only ephemeral
// streaming/display state may pass. Settings, persistence, reboot, unpair
// and mode-switch commands are rejected (exit is handled separately).
// NOTE: the AP password stays the phone-known fixed one; a random password /
// pairing token needs a matching phone-side protocol change.
static bool w3dCmdAllowed(const uint8_t *d, size_t len) {
  while (len && (d[len - 1] == '\r' || d[len - 1] == '\n' || d[len - 1] == 0 || d[len - 1] == ' ')) len--;
  if (len == 0 || len >= 512) return false;
  char m[512];
  memcpy(m, d, len);
  m[len] = 0;
  if (!strcmp(m, "P") || !strcmp(m, "C")) return true;          // heartbeat / clear
  if (m[0] != '#') {
    // Navigation direction frame "<dir>,<dist>[,<angle>]": short dir token only.
    const char *comma = strchr(m, ',');
    return comma && comma > m && comma - m <= 3;
  }
  static const char *const kAllow[] = {
    "#v,", "#e", "#g", "#c", "#u", "#x,", "#y,", "#h", "#o", "#r,", "#z,",
    "#k", "#j", "#p,", "#G,", "#TP,", "#TIME,", "#W,", "#WX,", "#i,",
    "#TL,", "#TLS,", "#TLA,", "#mfc,0", "#3D,", "#P3D,", "#m,", "#n,",
    "#w,", "#Q,", "#M1", "#M0", "#J", "#ML,", "#LY,", "#ATMO,",   // musicA.214 氛围为临时显示状态，可走 Wi-Fi
  };
  if (len > 2 && m[1] == 'O' && (isdigit((unsigned char)m[2]) || m[2] == '-')) return true;  // #O trip stats, not #OFF
  for (size_t i = 0; i < sizeof(kAllow) / sizeof(kAllow[0]); i++) {
    size_t n = strlen(kAllow[i]);
    if (len >= n && !strncmp(m, kAllow[i], n)) return true;
  }
  return false;
}

static WiFiServer w3dServer(W3D_PORT);

static bool w3dIsMagic(const uint8_t *p) {
  return (p[0] == 'M' && p[1] == 'J' && p[2] == '0' && p[3] == '1') ||
         (p[0] == 'C' && p[1] == 'M' && p[2] == 'D' && p[3] == 0) ||
         (p[0] == 'C' && p[1] == 'V' && p[2] == 'R' && p[3] == 0) ||
         (p[0] == 'I' && p[1] == 'M' && p[2] == 'G' && p[3] == 0);
}

// Read an 8-byte frame header, resynchronising byte-by-byte on a known magic
// after garbage / a bad length instead of tearing the connection down.
// Bounded by an absolute deadline and a scan cap so a garbage drip cannot
// hold the sole client forever.
static bool w3dReadHeader(WiFiClient &c, uint8_t hdr[8], uint32_t timeoutMs) {
  uint32_t deadline = millis() + timeoutMs;
  uint32_t scanned = 0;
  int have = 0;
  while (c.connected() && !wifi3dExitRequested) {
    if (c.available() > 0) {
      int r = c.read();
      if (r >= 0) {
        if (have < 4) {
          hdr[have++] = (uint8_t)r;
        } else {
          memmove(hdr, hdr + 1, 3);
          hdr[3] = (uint8_t)r;
        }
        if (have == 4 && w3dIsMagic(hdr)) {
          uint32_t remain = (int32_t)(deadline - millis()) > 0 ? deadline - millis() : 0;
          return remain && w3dReadExact(c, hdr + 4, 4, remain);
        }
        if (++scanned > 128 * 1024) return false;
        continue;
      }
    }
    w3dFlushUplink(c);
    if ((int32_t)(millis() - deadline) >= 0) return false;
    vTaskDelay(1);
  }
  return false;
}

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

    int badStreak = 0;   // consecutive bad-length headers: resync a few, then drop the client
    while (client.connected() && !wifi3dExitRequested) {
      if (!w3dReadHeader(client, hdr, 5000)) break;
      uint32_t plen = w3dRdU32(hdr + 4);

      // Text command channel: "CMD\0" + u32 len + utf8 text
      if (hdr[0] == 'C' && hdr[1] == 'M') {
        if (plen == 0 || plen >= sizeof(cmdBuf)) { if (++badStreak > 32) break; continue; }  // bad length: resync
        if (!w3dReadExact(client, cmdBuf, plen, 2000)) break;
        cmdBuf[plen] = 0;
        wifi3dLastClientMs = millis(); badStreak = 0;
        if (strncmp((const char *)cmdBuf, "#WIFI3D,0", 9) == 0) {
          wifi3dExitRequested = true;
          break;
        }
        if (w3dCmdAllowed(cmdBuf, plen)) w3dEnqueueCmd(cmdBuf, plen);
        else Serial.printf("[WIFI3D] CMD rejected by whitelist: %.24s\n", (const char *)cmdBuf);
        continue;
      }

      // Instant Cover Art channel: "CVR\0" + u32 len + raw CVR payload
      if (hdr[0] == 'C' && hdr[1] == 'V') {
        if (plen == 0 || plen > COVER_MAX) { if (++badStreak > 32) break; continue; }        // bad length: resync
        int slot = w3dClaimWriteSlot(w3dCvrBuf, w3dCvrReady, w3dCvrParsing);
        if (slot < 0) {                                     // channel degraded: drop, stay in sync
          if (!w3dDiscardExact(client, plen, 3000)) break;
          continue;
        }
        if (!w3dReadExact(client, w3dCvrBuf[slot], plen, 3000)) break;
        w3dCvrLen[slot] = plen;
        w3dPublishSlot(w3dCvrReady, slot);
        wifi3dLastClientMs = millis(); badStreak = 0;
        continue;
      }

      // Instant Text Bitmap channel: "IMG\0" + u32 len + [u8 slot, u16le w, u8 h, data...]
      if (hdr[0] == 'I') {
        if (plen < 4 || plen > IMG_MAX + 4) { if (++badStreak > 32) break; continue; }       // bad length: resync
        int slot = w3dClaimWriteSlot(w3dImgBuf, w3dImgReady, w3dImgParsing);
        if (slot < 0) {
          if (!w3dDiscardExact(client, plen, 2000)) break;
          continue;
        }
        if (!w3dReadExact(client, w3dImgBuf[slot], plen, 2000)) break;
        w3dImgLen[slot] = plen;
        w3dPublishSlot(w3dImgReady, slot);
        wifi3dLastClientMs = millis(); badStreak = 0;
        continue;
      }

      // Video frame channel: "MJ01" + u32 len + JPEG
      if (plen == 0 || plen > W3D_MAX_BYTES) { if (++badStreak > 32) break; continue; }      // bad length: resync

      // Pick a free slot strictly different from both decodingSlot and readySlot!
      int slot = -1;
      portENTER_CRITICAL(&w3dMux);
      for (int i = 0; i < 3; i++) {
        if (i != w3dDecodingSlot && i != w3dReadySlot) { slot = i; break; }
      }
      portEXIT_CRITICAL(&w3dMux);

      if (slot < 0 || !w3dSlots[slot].buf) {                // null-slot defense: drop frame, stay in sync
        if (!w3dDiscardExact(client, plen, 3000)) break;
        continue;
      }
      if (!w3dReadExact(client, w3dSlots[slot].buf, plen, 3000)) break;
      w3dSlots[slot].len = plen;
      w3dRxFrames++;
      wifi3dLastClientMs = millis(); badStreak = 0;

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
    if (!w3dSmallFb) return 0;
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
  // 466x466 decode into staging buffer (skip MCUs outside circle); the
  // framebuffer is only overwritten after a fully successful decode.
  if (!w3dTargetFb) return 0;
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

// Commit a successfully decoded 466x466 staging frame: copy the circle rows,
// black out everything outside so no stale edges survive.
static void w3dCommitFull(uint16_t *fb) {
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
    memcpy(dst + x0, w3dFullFb + (size_t)y * LCD_WIDTH + x0, (x1 - x0 + 1) * sizeof(uint16_t));
  }
}

static void w3dFreeAll() {
  for (int i = 0; i < 3; i++) { free(w3dSlots[i].buf); w3dSlots[i].buf = nullptr; w3dSlots[i].len = 0; }
  free(w3dSmallFb); w3dSmallFb = nullptr;
  free(w3dFullFb); w3dFullFb = nullptr;
  for (int i = 0; i < 2; i++) {
    free(w3dCvrBuf[i]); w3dCvrBuf[i] = nullptr;
    free(w3dImgBuf[i]); w3dImgBuf[i] = nullptr;
  }
  w3dReadySlot = w3dDecodingSlot = -1;
  w3dCvrReady = w3dCvrParsing = w3dImgReady = w3dImgParsing = -1;
}

// Returns false when a critical allocation / AP / task step fails; the caller
// then falls back to BLE mode instead of entering a half-broken Wi-Fi mode.
static bool wifi3dStart() {
  if (wifi3dStarted) return true;
  wifi3dBootMs = millis();
  wifi3dLastClientMs = wifi3dBootMs;
  w3dStatAt = wifi3dBootMs;

  for (int i = 0; i < LCD_WIDTH; i++) {
    int v = (i * W3D_SMALL_SIDE) / LCD_WIDTH;
    w3dScaleLut[i] = (uint16_t)(v < W3D_SMALL_SIDE ? v : W3D_SMALL_SIDE - 1);
  }
  // Critical buffers: all three JPEG slots + the 320 staging frame. Any
  // failure aborts Wi-Fi mode (caller falls back to BLE) rather than
  // streaming into null / half-initialised buffers.
  bool criticalOk = true;
  for (int i = 0; i < 3; i++) {
    w3dSlots[i].buf = (uint8_t *)ps_malloc(W3D_MAX_BYTES);
    if (!w3dSlots[i].buf) criticalOk = false;
  }
  w3dSmallFb = (uint16_t *)ps_malloc((size_t)W3D_SMALL_SIDE * W3D_SMALL_SIDE * sizeof(uint16_t));
  if (!w3dSmallFb) criticalOk = false;
  if (!criticalOk) {
    Serial.println("[WIFI3D] critical PSRAM alloc failed -> fallback to BLE");
    w3dFreeAll();
    return false;
  }
  // Non-critical channels: need both double-buffer slots, else disable the
  // channel (payloads are discarded in sync) instead of racing on one buffer.
  for (int i = 0; i < 2; i++) w3dCvrBuf[i] = (uint8_t *)ps_malloc(COVER_MAX);
  if (!w3dCvrBuf[0] || !w3dCvrBuf[1]) {
    Serial.println("[WIFI3D] CVR alloc failed -> cover channel disabled");
    free(w3dCvrBuf[0]); free(w3dCvrBuf[1]);
    w3dCvrBuf[0] = w3dCvrBuf[1] = nullptr;
  }
  for (int i = 0; i < 2; i++) w3dImgBuf[i] = (uint8_t *)ps_malloc(IMG_MAX + 16);
  if (!w3dImgBuf[0] || !w3dImgBuf[1]) {
    Serial.println("[WIFI3D] IMG alloc failed -> text-bitmap channel disabled");
    free(w3dImgBuf[0]); free(w3dImgBuf[1]);
    w3dImgBuf[0] = w3dImgBuf[1] = nullptr;
  }

  WiFi.persistent(false);
  WiFi.mode(WIFI_OFF);
  delay(80);
  WiFi.mode(WIFI_AP);
  delay(80);
  IPAddress apIp(192, 168, 4, 1), apMask(255, 255, 255, 0);
  WiFi.softAPConfig(apIp, apIp, apMask);
  // Single station only: the phone is the sole legitimate client.
  bool apOk = WiFi.softAP(W3D_SSID, W3D_PASS, W3D_CH, 0, 1);
  WiFi.setSleep(false);
  WiFi.setTxPower(WIFI_POWER_15dBm);
  Serial.printf("[WIFI3D] SoftAP ok=%d SSID=%s IP=%s int_free=%u\n",
                (int)apOk, W3D_SSID, WiFi.softAPIP().toString().c_str(),
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL));
  if (!apOk) {
    WiFi.mode(WIFI_OFF);
    w3dFreeAll();
    return false;
  }

  if (xTaskCreatePinnedToCore(w3dTcpTask, "w3dTcp", 6144, nullptr, 2, nullptr, 0) != pdPASS) {
    Serial.println("[WIFI3D] TCP task create failed -> fallback to BLE");
    WiFi.softAPdisconnect(true);
    WiFi.mode(WIFI_OFF);
    w3dFreeAll();
    return false;
  }
  wifi3dStarted = true;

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
  return true;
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

  // Process instant Wi-Fi cover art ("CVR\0") & text bitmaps ("IMG\0") on Core 1.
  // Claim the published slot by index swap; the TCP task writes the other
  // slot meanwhile, so parsing never sees a half-overwritten payload.
  {
    int slot = -1;
    portENTER_CRITICAL(&w3dMux);
    if (w3dCvrReady >= 0) { slot = w3dCvrReady; w3dCvrReady = -1; w3dCvrParsing = slot; }
    portEXIT_CRITICAL(&w3dMux);
    if (slot >= 0) {
      if (w3dCvrBuf[slot]) {
        parseCover(w3dCvrBuf[slot], w3dCvrLen[slot]);
        musicDirty = true;
      }
      portENTER_CRITICAL(&w3dMux);
      w3dCvrParsing = -1;
      portEXIT_CRITICAL(&w3dMux);
    }
  }
  {
    int slot = -1;
    portENTER_CRITICAL(&w3dMux);
    if (w3dImgReady >= 0) { slot = w3dImgReady; w3dImgReady = -1; w3dImgParsing = slot; }
    portEXIT_CRITICAL(&w3dMux);
    if (slot >= 0) {
      uint8_t *buf = w3dImgBuf[slot];
      uint32_t ilen = w3dImgLen[slot];
      if (buf && ilen >= 4) {
        int imgSlot = buf[0];
        int w = buf[1] | (buf[2] << 8);
        int h = buf[3];
        if (imgSlot < IMG_SLOTS && imgs[imgSlot].show) {
          TextImg &im = imgs[imgSlot];
          if (w == 0 || h == 0) {
            im.showW = 0; im.showH = 0; im.recvId = -1;
          } else {
            int dataLen = (int)ilen - 4;
            int total = ((w + 1) / 2) * h;
            if (total <= IMG_MAX && dataLen > 0) {
              if (dataLen > total) dataLen = total;
              memcpy(im.show, buf + 4, dataLen);
              im.showW = w; im.showH = h; im.recvId = -1;
            }
          }
          if (imgSlot == 5 || imgSlot == 6 || (imgSlot >= 12 && imgSlot <= 14)) musicDirty = true;
        }
      }
      portENTER_CRITICAL(&w3dMux);
      w3dImgParsing = -1;
      portEXIT_CRITICAL(&w3dMux);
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
  if (!fb || !data || len == 0 || len > W3D_MAX_BYTES) {
    portENTER_CRITICAL(&w3dMux);
    w3dDecodingSlot = -1;
    portEXIT_CRITICAL(&w3dMux);
    return false;
  }

  uint32_t t0 = micros();
  bool ok = false;
  if (w3dJpeg.openRAM(data, (int)len, w3dDrawCb)) {
    int jw = w3dJpeg.getWidth();
    int jh = w3dJpeg.getHeight();
    // Only the two agreed sizes; anything else is rejected whole instead of
    // leaving stale edges / sampling old data.
    bool small = (jw == W3D_SMALL_SIDE && jh == W3D_SMALL_SIDE);
    bool full = (jw == LCD_WIDTH && jh == LCD_HEIGHT);
    if (small && w3dSmallFb) {
      w3dDecodingSmall = true;
      w3dTargetFb = nullptr;
      w3dJpeg.setPixelType(RGB565_LITTLE_ENDIAN);
      ok = (w3dJpeg.decode(0, 0, 0) == 1);
      if (ok) w3dUpscale320To466(fb);   // commit only on full success
    } else if (full) {
      if (!w3dFullFb)  // lazy staging; failure rejects 466 frames, never half-draws
        w3dFullFb = (uint16_t *)ps_malloc((size_t)LCD_WIDTH * LCD_HEIGHT * sizeof(uint16_t));
      if (w3dFullFb) {
        w3dDecodingSmall = false;
        w3dTargetFb = w3dFullFb;
        w3dJpeg.setPixelType(RGB565_LITTLE_ENDIAN);
        ok = (w3dJpeg.decode(0, 0, 0) == 1);
        if (ok) w3dCommitFull(fb);      // commit only on full success
      }
    }
    w3dJpeg.close();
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
