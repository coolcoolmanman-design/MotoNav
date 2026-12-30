#pragma once
// musicA.251：高辨识度 4 档音乐封面背景（零额外 PSRAM 也能 100% 生效 + 全 4 风格/歌词页/骑行音乐页共用）：
//   0 = 纯净深黑（纯 OLED #000000 极简暗场，零分配秒清零）
//   1 = 氛围流光（饱满 Apple Music 风格双色星云流光，左上主色 + 右下辅色柔和渐变）
//   2 = 封面柔焦（全画幅 1.06× 32×32 双线性柔焦高清专辑底图，保留原图色彩与空间构图）
//   3 = 复古双色（新版双色丝网印刷 / Risograph Duotone：按封面亮度拉伸 + 5 组复古油墨配色 + 4×4 半调点阵 + 胶片微扫线）
// PSRAM 充裕时缓存到 466² musicBgBuf 提速；即使 PSRAM 紧张分配失败，也直接渲染进帧缓冲 fb，永不退回单色！

#define MBG_MODE_MAX 3
#define MBG_GRID_MAX 32
static uint16_t *mbgGrid = nullptr;   // MBG_GRID_MAX*MBG_GRID_MAX (2KB)，PSRAM 开机预分配
static inline void musicBgAlloc() {
  if (!mbgGrid) mbgGrid = (uint16_t *)ps_malloc((size_t)MBG_GRID_MAX * MBG_GRID_MAX * 2);
}

static const uint16_t *mbgSrcPixels = nullptr;
static int mbgSrcW = 0, mbgSrcH = 0, mbgSrcSlot = -1;

static inline bool mbgPickSrc() {
  mbgSrcSlot = -1;
  if (coverValid && coverImg && coverW > 0 && coverH > 0) {
    mbgSrcPixels = coverImg; mbgSrcW = coverW; mbgSrcH = coverH; return true;
  }
  if (cfSlotOk[1] && cfCovers[1]) {
    mbgSrcPixels = cfCovers[1]; mbgSrcW = CFQ_PX; mbgSrcH = CFQ_PX;
    mbgSrcSlot = 1; return true;
  }
  return false;
}

static inline uint16_t mbg565(int r, int g, int b) {
  if (r < 0) r = 0; else if (r > 255) r = 255;
  if (g < 0) g = 0; else if (g > 255) g = 255;
  if (b < 0) b = 0; else if (b > 255) b = 255;
  return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

static inline void mbgSplit565(uint16_t c, int &r, int &g, int &b) {
  r = ((c >> 11) & 31) * 255 / 31;
  g = ((c >> 5) & 63) * 255 / 63;
  b = (c & 31) * 255 / 31;
}

static uint16_t mbgCellMean(int gx, int gy, int gn, uint8_t *outLum = nullptr) {
  float u = ((float)gx + 0.5f) / gn, v = ((float)gy + 0.5f) / gn;
  u = 0.5f + (u - 0.5f) / 1.06f;
  v = 0.5f + (v - 0.5f) / 1.06f;
  int x0 = (int)(u * mbgSrcW), y0 = (int)(v * mbgSrcH);
  const int rad = max(1, mbgSrcW / (gn * 2));
  long rs = 0, gs = 0, bs = 0; int n = 0;
  for (int dy = -rad; dy <= rad; dy += rad) {
    for (int dx = -rad; dx <= rad; dx += rad) {
      int x = x0 + dx, y = y0 + dy;
      if (x < 0) x = 0; else if (x >= mbgSrcW) x = mbgSrcW - 1;
      if (y < 0) y = 0; else if (y >= mbgSrcH) y = mbgSrcH - 1;
      uint16_t c = mbgSrcPixels[(size_t)y * mbgSrcW + x];
      rs += ((c >> 11) & 31) * 255 / 31;
      gs += ((c >> 5) & 63) * 255 / 63;
      bs += (c & 31) * 255 / 31;
      n++;
    }
  }
  if (!n) { if (outLum) *outLum = 32; return 0x1082; }
  int mr = (int)(rs / n), mg = (int)(gs / n), mb = (int)(bs / n);
  if (outLum) *outLum = (uint8_t)((mr * 77 + mg * 150 + mb * 29) >> 8);
  return mbg565(mr * 82 / 100, mg * 82 / 100, mb * 82 / 100);
}

// 将当前档位渲染到任意目标 466×466 RGB565 缓冲（musicBgBuf 或直接画到帧缓冲 fb）
static void musicBgRenderInto(uint16_t *dst) {
  if (!dst) return;
  const uint8_t mode = musicBgMode;
  if (mode == 0) {
    memset(dst, 0, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
    return;
  }

  if (!mbgGrid) musicBgAlloc();
  const bool haveSrc = mbgPickSrc();
  int rawPR = 54, rawPG = 166, rawPB = 244;
  int pR = 54, pG = 166, pB = 244;
  int sR = 236, sG = 92, sB = 148;
  if (haveSrc) {
    mbgSplit565(coverPrimary, rawPR, rawPG, rawPB);
    pR = rawPR; pG = rawPG; pB = rawPB;
    mbgSplit565(coverSecondary, sR, sG, sB);
    int pMx = max(pR, max(pG, pB));
    if (pMx > 0 && pMx < 168) {
      int k = 185 * 256 / pMx;
      pR = min(245, (pR * k) >> 8); pG = min(245, (pG * k) >> 8); pB = min(248, (pB * k) >> 8);
    }
    int sMx = max(sR, max(sG, sB));
    if (sMx > 0 && sMx < 152) {
      int k = 172 * 256 / sMx;
      sR = min(242, (sR * k) >> 8); sG = min(242, (sG * k) >> 8); sB = min(246, (sB * k) >> 8);
    }
    if (abs(pR - sR) + abs(pG - sG) + abs(pB - sB) < 120) {
      int tR = min(240, max(40, 250 - pR));
      int tG = min(230, max(40, (pG + pB) / 2));
      int tB = min(245, max(48, (pR + 255 - pB) / 2));
      sR = tR; sG = tG; sB = tB;
    }
  }
  Serial.printf("[MBG] render mode=%d have=%d src=%dx%d cached=%d pri=(%d,%d,%d) sec=(%d,%d,%d)\n",
                (int)mode, (int)haveSrc, mbgSrcW, mbgSrcH, (int)(dst == musicBgBuf), pR, pG, pB, sR, sG, sB);

  const int R2 = 233 * 233;

  // 模式 2：封面柔焦（有封面时全画幅 32×32 双线性柔焦 + 底部轻暗保护文字）
  if (mode == 2 && haveSrc && mbgGrid) {
    const int gn = 32;
    for (int gy = 0; gy < gn; gy++)
      for (int gx = 0; gx < gn; gx++)
        mbgGrid[gy * gn + gx] = mbgCellMean(gx, gy, gn);

    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX, dy2 = dy * dy;
      float fy = ((float)y + 0.5f) / LCD_HEIGHT * gn - 0.5f;
      int gy0 = (int)floorf(fy), gy1 = gy0 + 1;
      float wy = fy - gy0;
      if (gy0 < 0) { gy0 = 0; wy = 0; }
      if (gy1 >= gn) { gy1 = gn - 1; wy = 0; }
      int botFade = (y > 286) ? (255 - (y - 286) * 84 / 180) : 255;
      uint16_t *row = dst + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX, r2 = dx * dx + dy2;
        if (r2 > R2) { row[x] = 0; continue; }
        float fx = ((float)x + 0.5f) / LCD_WIDTH * gn - 0.5f;
        int gx0 = (int)floorf(fx), gx1 = gx0 + 1;
        float wx = fx - gx0;
        if (gx0 < 0) { gx0 = 0; wx = 0; }
        if (gx1 >= gn) { gx1 = gn - 1; wx = 0; }
        uint16_t a = mbgGrid[gy0 * gn + gx0], b2 = mbgGrid[gy0 * gn + gx1];
        uint16_t d = mbgGrid[gy1 * gn + gx0], e  = mbgGrid[gy1 * gn + gx1];
        int ar = (a >> 11) & 31, br = (b2 >> 11) & 31, dr = (d >> 11) & 31, er = (e >> 11) & 31;
        int ag = (a >> 5) & 63,  bg = (b2 >> 5) & 63,  dg = (d >> 5) & 63,  eg = (e >> 5) & 63;
        int ab = a & 31,         bb = b2 & 31,         db = d & 31,         eb = e & 31;
        int rr = (int)((1 - wy) * ((1 - wx) * ar + wx * br) + wy * ((1 - wx) * dr + wx * er) + 0.5f);
        int rg = (int)((1 - wy) * ((1 - wx) * ag + wx * bg) + wy * ((1 - wx) * dg + wx * eg) + 0.5f);
        int rb = (int)((1 - wy) * ((1 - wx) * ab + wx * bb) + wy * ((1 - wx) * db + wx * eb) + 0.5f);
        int keep = (255 - (int)((long)r2 * 56 / R2)) * botFade / 255;
        if (keep < 76) keep = 76;
        rr = (rr * keep + 127) / 255;
        rg = (rg * keep + 127) / 255;
        rb = (rb * keep + 127) / 255;
        if (rr > 31) rr = 31; if (rg > 63) rg = 63; if (rb > 31) rb = 31;
        row[x] = (uint16_t)((rr << 11) | (rg << 5) | rb);
      }
    }
    return;
  }

  // 模式 3：复古双色（musicA.251 新版双色丝网印刷 Risograph Duotone + 4×4 半调网点 + 胶片扫线）
  if (mode == 3) {
    // 按封面主色色相自动匹配 5 组高饱和复古双色油墨，避免互补色混灰，并与模式 1 氛围流光彻底拉开差距
    int hiR = 248, hiG = 138, hiB = 68, shR = 22, shG = 28, shB = 76;
    if (haveSrc) {
      if (rawPR >= rawPG && rawPR >= rawPB) {
        if (rawPG > rawPB + 40)      { hiR = 248; hiG = 196; hiB = 82;  shR = 24; shG = 34; shB = 42; }
        else if (rawPB > rawPG + 25) { hiR = 246; hiG = 106; hiB = 144; shR = 26; shG = 16; shB = 62; }
        else                         { hiR = 246; hiG = 118; hiB = 64;  shR = 34; shG = 14; shB = 48; }
      } else if (rawPG >= rawPR && rawPG >= rawPB) {
        hiR = 232; hiG = 206; hiB = 88; shR = 14; shG = 46; shB = 48;
      }
    }
    static const int8_t BAYER4[4][4] = {
      {  0,  8,  2, 10 },
      { 12,  4, 14,  6 },
      {  3, 11,  1,  9 },
      { 15,  7, 13,  5 },
    };
    const int gn = 32;
    const bool useCov = haveSrc && mbgGrid;
    if (useCov) {
      int lmin = 255, lmax = 0;
      for (int gy = 0; gy < gn; gy++) {
        for (int gx = 0; gx < gn; gx++) {
          uint8_t lv = 0;
          mbgCellMean(gx, gy, gn, &lv);
          mbgGrid[gy * gn + gx] = lv;
          if (lv < lmin) lmin = lv;
          if (lv > lmax) lmax = lv;
        }
      }
      int span = max(36, lmax - lmin);
      for (int i = 0; i < gn * gn; i++) {
        int v = ((int)mbgGrid[i] - lmin) * 255 / span;
        mbgGrid[i] = (uint16_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
      }
    }
    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX, dy2 = dy * dy;
      int botFade = (y > 296) ? (255 - (y - 296) * 76 / 170) : 255;
      int scan = ((y & 3) == 0) ? -6 : 0;
      const int8_t *brow = BAYER4[(y >> 1) & 3];
      int gy0 = 0, gy1 = 0, wy8 = 0;
      if (useCov) {
        int fy8 = (((y * 2 + 1) * gn) << 7) / LCD_HEIGHT - 128;
        if (fy8 < 0) fy8 = 0;
        gy0 = fy8 >> 8; wy8 = fy8 & 255;
        if (gy0 >= gn - 1) { gy0 = gn - 1; gy1 = gn - 1; wy8 = 0; } else gy1 = gy0 + 1;
      }
      uint16_t *row = dst + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX, r2 = dx * dx + dy2;
        if (r2 > R2) { row[x] = 0; continue; }
        int t;
        if (useCov) {
          int fx8 = (((x * 2 + 1) * gn) << 7) / LCD_WIDTH - 128;
          if (fx8 < 0) fx8 = 0;
          int gx0 = fx8 >> 8, wx8 = fx8 & 255, gx1 = gx0 + 1;
          if (gx0 >= gn - 1) { gx0 = gn - 1; gx1 = gn - 1; wx8 = 0; }
          int a = mbgGrid[gy0 * gn + gx0], b2 = mbgGrid[gy0 * gn + gx1];
          int d = mbgGrid[gy1 * gn + gx0], e  = mbgGrid[gy1 * gn + gx1];
          int top = (a * (256 - wx8) + b2 * wx8) >> 8;
          int bot = (d * (256 - wx8) + e  * wx8) >> 8;
          t = (top * (256 - wy8) + bot * wy8) >> 8;
        } else {
          // 无封面兜底：复古水平日落色带（与模式 1 对角双星云明显区分）
          t = 255 - (y * 255) / LCD_HEIGHT;
        }
        int tS = (t * t * (768 - 2 * t)) >> 16;
        int ht = ((int)brow[(x >> 1) & 3] - 7) * 3;
        int td = tS + ht;
        if (td < 0) td = 0; else if (td > 255) td = 255;
        int tPost = (td / 51) * 51;
        int u = (tPost * 60 + tS * 40) / 100;
        int iu = 255 - u;
        int rr = (shR * iu + hiR * u) >> 8;
        int gg = (shG * iu + hiG * u) >> 8;
        int bb = (shB * iu + hiB * u) >> 8;
        int vig = 246 - (int)((long)r2 * 68 / R2);
        if (vig < 148) vig = 148;
        int sc = (vig * botFade) >> 8;
        row[x] = mbg565(((rr * sc) >> 8) + scan, ((gg * sc) >> 8) + scan, ((bb * sc) >> 8) + scan);
      }
    }
    return;
  }

  // 模式 1（氛围流光）/ 模式 2 无封散景兜底
  for (int y = 0; y < LCD_HEIGHT; y++) {
    int dy = y - CX, dy2 = dy * dy;
    int dy1 = y - 108, dy12 = dy1 * dy1;
    int dy2c = y - 340, dy22 = dy2c * dy2c;
    uint16_t *row = dst + (size_t)y * LCD_WIDTH;
    for (int x = 0; x < LCD_WIDTH; x++) {
      int dx = x - CX, r2 = dx * dx + dy2;
      if (r2 > R2) { row[x] = 0; continue; }
      int r, g, b;
      if (mode == 2) {
        int dA = (x - 148) * (x - 148) + (y - 140) * (y - 140);
        int dB = (x - 324) * (x - 324) + (y - 310) * (y - 310);
        int wA = dA < 32400 ? (32400 - dA) * 165 / 32400 : 0;
        int wB = dB < 32400 ? (32400 - dB) * 145 / 32400 : 0;
        r = 14 + ((pR * wA + sR * wB) >> 8);
        g = 18 + ((pG * wA + sG * wB) >> 8);
        b = 26 + ((pB * wA + sB * wB) >> 8);
      } else {
        // 模式 1（默认推荐）：氛围流光 — 主辅双星云
        int dx1 = x - 168, d1 = dx1 * dx1 + dy12;
        int wP = (d1 < 102400) ? (102400 - d1) * 204 / 102400 : 0;
        int dx2 = x - 316, d2 = dx2 * dx2 + dy22;
        int wS = (d2 < 90000) ? (90000 - d2) * 172 / 90000 : 0;
        int vig = 248 - (int)((long)r2 * 64 / R2);
        if (vig < 142) vig = 142;
        r = 10 + ((((pR * wP + sR * wS) >> 8) * vig) >> 8);
        g = 12 + ((((pG * wP + sG * wS) >> 8) * vig) >> 8);
        b = 20 + ((((pB * wP + sB * wS) >> 8) * vig) >> 8);
      }
      row[x] = mbg565(r, g, b);
    }
  }
}

bool musicBgBlit(uint16_t *fb) {
  if (!fb) return false;
  // 模式 0（纯净深黑）：零内存直清帧缓冲，瞬间生效且永不失败
  if (musicBgMode == 0) {
    memset(fb, 0, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
    musicBgDirty = false;
    musicBgFailed = false;
    return true;
  }
  // 优先走 PSRAM 整屏缓存提速；若 PSRAM 紧张分配失败，自动直画到帧缓冲 fb，100% 保证 4 档全生效！
  if (!musicBgBuf) musicBgBuf = (uint16_t *)ps_malloc((size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  if (musicBgBuf) {
    musicBgFailed = false;
    if (musicBgDirty) {
      musicBgRenderInto(musicBgBuf);
      musicBgDirty = false;
    }
    memcpy(fb, musicBgBuf, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
    return true;
  }
  musicBgFailed = false;
  musicBgRenderInto(fb);
  musicBgDirty = false;
  return true;
}
