#pragma once
// musicA.168：高德原生 3D 底图（P3D），屏幕直出，与瓦片互不影响。
//
// 两个开关相互独立：
//   瓦片（小地图）= "#m,1/0"
//   P3D（原生 3D）= "#P3D,1/0"    开启后，3D 鸟瞰只画 P3D，绝不回退到瓦片
//
// 帧：iOS 已按固件几何（CX / 地平线 PY / 透视常数 D / 缩放 sc）把高德透视图反推成 233×233 屏幕图，
//     固件只做 2× 最近邻放大。帧格式见 docs/persp-3d-protocol.md 第 7 节。
// 解码：两个槽位交替写入，整帧解完才切换显示；解码失败保留上一帧。

#define P3D_SCREEN_SIDE 233
#define P3D_PACK_MAX    (200 * 1024)
#define P3D_SLOT_BYTES  28672                 // 233 × 117 字节（4bit）= 27261，取 28K
#define P3D_DEC_MAX     (2 * P3D_SLOT_BYTES)

bool p3dEnabled = false;                      // "#P3D,1/0"：原生 3D 底图开关（与瓦片独立）
uint8_t *p3dSlot[2] = {nullptr, nullptr};     // 解码槽位（4bit 索引，行优先）
uint16_t p3dSlotPal[2][16];                   // 每个槽位自己的调色板
int p3dCur = -1;                              // 当前显示的槽位，-1 = 还没有帧
float p3dSc = 0.6f;                           // 当前帧的缩放（px/m）；导航期间冻结 viewScale 到它
int32_t p3dAnchorX = 0, p3dAnchorY = 0;       // 帧渲染时车的位置（米）
float p3dBearing = 0;                         // 帧渲染时的朝向（度）
uint16_t p3dFrame = 0;
uint32_t p3dAt = 0, p3dCnt = 0, p3dRejCnt = 0;

// 原生 3D 底图开着 && 当前是 3D 鸟瞰：瓦片不参与绘制（即使还没收到 P3D 帧，也只铺底色）。
static inline bool p3dModeOn() { return false; }   // P3D removed: always raster/building path
static inline bool p3dHasFrame() { return p3dCur >= 0; }

static inline bool p3dReject(const char *why, uint32_t len) {
  p3dRejCnt++;
  Serial.printf("[P3D] reject: %s (len=%lu)\n", why, (unsigned long)len);
  return false;
}

// 解码一帧。失败返回 false，保留上一帧。
bool parseP3D(const uint8_t *p, uint32_t len) {
  // P3D 已禁用且 bulk type13 不再预分配缓冲：手机若仍推帧，静默计数丢弃，
  // 不解码、不逐帧打日志。恢复 P3D 时先恢复 bulks[13] 按需分配再删此门控。
  if (!p3dModeOn()) { p3dRejCnt++; return false; }
  if (len < 32 || p[0] != 'P' || p[1] != '3' || p[2] != 'D' || p[3] != '1') return p3dReject("magic", len);
  if (len > P3D_PACK_MAX) return p3dReject("pack-big", len);
  const uint8_t flags = p[5];
  if (!(flags & 2)) return p3dReject("not-screen", len);          // 旧 LUT 帧已不支持
  if (!(flags & 1)) return p3dReject("no-palette", len);
  const int w = rdu16(p + 8), h = rdu16(p + 10);
  if (w != P3D_SCREEN_SIDE || h != P3D_SCREEN_SIDE) return p3dReject("size", len);
  const float sc = (float)rdu16(p + 30) / 10000.0f;
  if (sc < 0.2f || sc > 3.0f) return p3dReject("scale", len);
  const int lutN = rdu16(p + 28);
  if (lutN < 2 || lutN > 64) return p3dReject("lutn", len);

  uint32_t pos = 32;
  if (len < pos + 32) return p3dReject("pal-short", len);
  uint16_t pal[16];
  for (int i = 0; i < 16; i++) pal[i] = rdu16(p + pos + 2 * i);
  pos += 32;
  pos += (uint32_t)lutN * 4;                                      // 屏幕直出不用 LUT，跳过
  if (len < pos) return p3dReject("lut-short", len);

  uint8_t *base = bulks[13].buf;
  if (!base || bulks[13].cap < (uint32_t)(P3D_PACK_MAX + P3D_DEC_MAX)) return p3dReject("nomem", len);
  const int slot = (p3dCur == 0) ? 1 : 0;                         // 写入「不在显示」的那一槽
  uint8_t *dst = base + P3D_PACK_MAX + (size_t)slot * P3D_SLOT_BYTES;
  const int stride = (w + 1) / 2;
  const uint32_t total = (uint32_t)w * (uint32_t)h;
  memset(dst, 0, (size_t)stride * h);
  uint32_t rp = pos, i = 0;
  while (rp + 1 < len && i < total) {
    uint32_t run = (uint32_t)p[rp] + 1;
    const uint8_t c = p[rp + 1] & 15;
    rp += 2;
    if (run > total - i) run = total - i;
    for (uint32_t k = 0; k < run; k++, i++) {
      const uint32_t b = i >> 1;
      if (i & 1) dst[b] |= c;
      else dst[b] = (uint8_t)(c << 4);
    }
  }
  if (i != total) return p3dReject("pixels-incomplete", len);     // 整帧丢弃，保留上一帧

  p3dSlot[slot] = dst;
  memcpy(p3dSlotPal[slot], pal, sizeof(pal));
  p3dCur = slot;                                                  // 切换显示
  p3dSc = sc;
  p3dAnchorX = (int32_t)rd32(p + 12);
  p3dAnchorY = (int32_t)rd32(p + 16);
  p3dBearing = (float)(int16_t)rdu16(p + 20) / 10.0f;
  p3dFrame = rdu16(p + 6);
  p3dAt = millis();
  p3dCnt++;
#if FPS_SERIAL_DIAGNOSTICS
  // 逐帧 rx 日志只在诊断开关开时打（量产关 FPS_SERIAL_DIAGNOSTICS 即静默，只留计数）
  Serial.printf("[P3D] rx #%u slot=%d sc=%.2f brg=%.1f anchor=%ld,%ld %luB\n", (unsigned)p3dFrame, slot,
                (double)sc, (double)p3dBearing, (long)p3dAnchorX, (long)p3dAnchorY, (unsigned long)len);
#endif
  if (p3dCnt == 1 && FPS_SERIAL_DIAGNOSTICS) {   // musicA.173: one-shot dump of the first decoded frame（仅诊断）
    Serial.printf("[P3D] DUMP-BEGIN slot=%d frame=%u sc=%.4f brg=%.1f w=%d h=%d\n",
                  slot, (unsigned)p3dFrame, (double)sc, (double)p3dBearing, w, h);
    for (int ci = 0; ci < 16; ci++) Serial.printf("[P3D] PAL %02d %04X\n", ci, pal[ci]);
    const size_t dn = (size_t)stride * (size_t)h;
    char dline[129];
    for (size_t di = 0; di < dn; di++) {
      snprintf(dline + (di & 63) * 2, 3, "%02X", dst[di]);
      if ((di & 63) == 63) { dline[128] = '\n'; Serial.write(dline, 129); }
    }
    if (dn & 63) Serial.write(dline, (dn & 63) * 2 + 1);
    Serial.println("[P3D] DUMP-END");
  }
  return true;
}

// 屏幕直出：圆内每个像素读 233×233 图的 2×2 块；圆外、没有帧、或索引 15（高德未覆盖）用地面底色。
// 没有帧时整屏铺底色，不会回退到瓦片。
// musicA.174: 2x bilinear upscale instead of nearest-neighbour.
// RGB565 channel masks keep red/green/blue from bleeding into each other.
static inline uint16_t p3dHalf(uint16_t a, uint16_t b) {
  const uint32_t lo = ((uint32_t)(a & 0xF81F) + (uint32_t)(b & 0xF81F)) >> 1;
  const uint32_t hi = ((uint32_t)(a & 0x07E0) + (uint32_t)(b & 0x07E0)) >> 1;
  return (uint16_t)((lo & 0xF81F) | (hi & 0x07E0));
}
static inline uint16_t p3dQuarter(uint16_t a, uint16_t b, uint16_t c, uint16_t e) {
  const uint32_t lo = ((uint32_t)(a & 0xF81F) + (b & 0xF81F) + (c & 0xF81F) + (e & 0xF81F)) >> 2;
  const uint32_t hi = ((uint32_t)(a & 0x07E0) + (b & 0x07E0) + (c & 0x07E0) + (e & 0x07E0)) >> 2;
  return (uint16_t)((lo & 0xF81F) | (hi & 0x07E0));
}

void p3dDrawScreen(uint16_t *fb) {
  const uint16_t fogC = T3D_FILL;
  const bool has = p3dHasFrame();
  const uint8_t *img = has ? p3dSlot[p3dCur] : nullptr;
  const uint16_t *pal = has ? p3dSlotPal[p3dCur] : nullptr;
  const int stride = (P3D_SCREEN_SIDE + 1) / 2;
  for (int y = 0; y < LCD_HEIGHT; y++) {
    uint16_t *out = fb + y * LCD_WIDTH;
    const int xa = mapCircleRows.left[y], xb = mapCircleRows.right[y];
    for (int x = 0; x < xa; x++) out[x] = fogC;
    for (int x = xb + 1; x < LCD_WIDTH; x++) out[x] = fogC;
    if (xa > xb) continue;
    if (!img) { for (int x = xa; x <= xb; x++) out[x] = fogC; continue; }
    const int y0 = y >> 1;
    const int y1 = (y0 + 1 < P3D_SCREEN_SIDE) ? y0 + 1 : y0;
    const uint8_t *r0 = img + (size_t)y0 * (size_t)stride;
    const uint8_t *r1 = img + (size_t)y1 * (size_t)stride;
    const bool fy = (y & 1) != 0;
    for (int x = xa; x <= xb; x++) {
      const int x0 = x >> 1;
      const int x1 = (x0 + 1 < P3D_SCREEN_SIDE) ? x0 + 1 : x0;
      const uint8_t b0 = r0[x0 >> 1];
      const uint8_t i0 = (x0 & 1) ? (b0 & 15) : (b0 >> 4);
      const uint16_t c00 = i0 == 15 ? fogC : pal[i0];
      uint16_t c10 = c00, c01 = c00, c11 = c00;
      if (x1 != x0) {
        const uint8_t b1 = r0[x1 >> 1];
        const uint8_t i1 = (x1 & 1) ? (b1 & 15) : (b1 >> 4);
        c10 = i1 == 15 ? fogC : pal[i1];
      }
      if (fy && r1 != r0) {
        const uint8_t b2 = r1[x0 >> 1];
        const uint8_t i2 = (x0 & 1) ? (b2 & 15) : (b2 >> 4);
        c01 = i2 == 15 ? fogC : pal[i2];
        const uint8_t b3 = r1[x1 >> 1];
        const uint8_t i3 = (x1 & 1) ? (b3 & 15) : (b3 >> 4);
        c11 = i3 == 15 ? fogC : pal[i3];
      } else {
        c01 = c00; c11 = c10;
      }
      const bool fx = (x & 1) != 0;
      if (!fx && !fy)      out[x] = c00;
      else if (fx && !fy)  out[x] = p3dHalf(c00, c10);
      else if (!fx && fy)  out[x] = p3dHalf(c00, c01);
      else                 out[x] = p3dQuarter(c00, c10, c01, c11);
    }
  }
}

