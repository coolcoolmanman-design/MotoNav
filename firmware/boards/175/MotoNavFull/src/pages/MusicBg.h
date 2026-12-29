#pragma once
// musicA.237：全面重构封面背景（4 种分明视觉，100% 覆盖全部 4 套风格 + 沉浸歌词页）：
//   0 = 纯净深黑（OLED 极夜深黑 + 唱片后极克制主色晕染）
//   1 = 氛围流光（默认推荐：保留封面高饱和主辅双色径向星云流光，对齐参考视频质感）
//   2 = 封面柔焦（32×32 双线性柔焦放大封面 + 柔和边缘暗角，保留清晰专辑轮廓感）
//   3 = 复古双色（高对比主辅双色对角线渐变 + 影院径向聚光暗角）
// 仅在换封面或切换档位时重算一次 466² PSRAM 缓存，每帧只做一次 memcpy。

#define MBG_MODE_MAX 3
#define MBG_GRID_MAX 32
static uint16_t *mbgGrid = nullptr;   // MBG_GRID_MAX*MBG_GRID_MAX，PSRAM
static inline void musicBgAlloc() {
  if (!mbgGrid) mbgGrid = (uint16_t *)ps_malloc((size_t)MBG_GRID_MAX * MBG_GRID_MAX * 2);
}

static const uint16_t *mbgSrcPixels = nullptr;
static int mbgSrcW = 0, mbgSrcH = 0, mbgSrcSlot = -1;

static inline bool mbgPickSrc() {
  mbgSrcSlot = -1;
  // 优先用 240² 高清主封面，其次封面流 slot 1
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

static uint16_t mbgCellMean(int gx, int gy, int gn) {
  float u = ((float)gx + 0.5f) / gn, v = ((float)gy + 0.5f) / gn;
  u = 0.5f + (u - 0.5f) / 1.42f;
  v = 0.5f + (v - 0.5f) / 1.42f;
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
  if (!n) return 0x0841;
  int r = (int)(rs / n) * 62 / 100;
  int g = (int)(gs / n) * 62 / 100;
  int b = (int)(bs / n) * 62 / 100;
  return mbg565(r, g, b);
}

void musicBgBuild() {
  musicBgFailed = false;
  if (!musicBgBuf) musicBgBuf = (uint16_t *)ps_malloc((size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  if (!musicBgBuf) { musicBgFailed = true; return; }

  const bool haveSrc = mbgPickSrc();
  const uint8_t mode = musicBgMode;
  int pR = 46, pG = 148, pB = 224;
  int sR = 20, sG = 46, sB = 112;
  if (haveSrc) {
    mbgSplit565(coverPrimary, pR, pG, pB);
    mbgSplit565(coverSecondary, sR, sG, sB);
  }
  Serial.printf("[MBG] build mode=%d have=%d src=%dx%d style=%d pri=(%d,%d,%d)\n",
                (int)mode, (int)haveSrc, mbgSrcW, mbgSrcH, (int)musicStyle, pR, pG, pB);

  const int R2 = 233 * 233;

  // 模式 2：封面柔焦（有真封面时用 32×32 双线性柔焦 + 边缘暗角）
  if (mode == 2 && haveSrc && mbgGrid) {
    const int gn = 32;
    for (int gy = 0; gy < gn; gy++)
      for (int gx = 0; gx < gn; gx++)
        mbgGrid[gy * gn + gx] = mbgCellMean(gx, gy, gn);

    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX;
      int dy2 = dy * dy;
      float fy = ((float)y + 0.5f) / LCD_HEIGHT * gn - 0.5f;
      int gy0 = (int)floorf(fy), gy1 = gy0 + 1;
      float wy = fy - gy0;
      if (gy0 < 0) { gy0 = 0; wy = 0; }
      if (gy1 >= gn) { gy1 = gn - 1; wy = 0; }
      int botFade = (y > 260) ? (255 - (y - 260) * 62 / 206) : 255;
      uint16_t *row = musicBgBuf + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX;
        int r2 = dx * dx + dy2;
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
        int keep = (255 - (int)((long)r2 * 104 / R2)) * botFade / 255;
        if (keep < 24) keep = 24;
        rr = (rr * keep + 127) / 255;
        rg = (rg * keep + 127) / 255;
        rb = (rb * keep + 127) / 255;
        if (rr > 31) rr = 31; if (rg > 63) rg = 63; if (rb > 31) rb = 31;
        row[x] = (uint16_t)((rr << 11) | (rg << 5) | rb);
      }
    }
    return;
  }

  // 模式 0（纯净深黑）/ 模式 1（氛围流光）/ 模式 3（复古双色）——纯整数高速光晕合成
  for (int y = 0; y < LCD_HEIGHT; y++) {
    int dy = y - CX;
    int dy2 = dy * dy;
    int dyP = y - 168;
    int dyP2 = dyP * dyP;
    int dyS = y - 306;
    int dyS2 = dyS * dyS;
    uint16_t *row = musicBgBuf + (size_t)y * LCD_WIDTH;
    for (int x = 0; x < LCD_WIDTH; x++) {
      int dx = x - CX;
      int r2 = dx * dx + dy2;
      if (r2 > R2) { row[x] = 0; continue; }
      int r, g, b;
      if (mode == 0) {
        // 纯净深黑：OLED 极夜底 + 唱片正后方极克制 ~16% 主色微光
        int dP2 = dx * dx + dyP2;
        int w = (dP2 < 40000) ? (40000 - dP2) * 44 / 40000 : 0;
        r = 5 + ((pR * w) >> 8);
        g = 7 + ((pG * w) >> 8);
        b = 11 + ((pB * w) >> 8);
      } else if (mode == 3) {
        // 复古双色：左上主色 ↔ 右下辅色高对比对角双色 + 柔影暗角
        int u = ((dx + dy) * 128) / 466 + 128;
        if (u < 0) u = 0; else if (u > 255) u = 255;
        int iu = 255 - u;
        int rr = (pR * iu + sR * u) >> 8;
        int gg = (pG * iu + sG * u) >> 8;
        int bb = (pB * iu + sB * u) >> 8;
        // 提拉对比 + 边缘暗角
        int vig = 215 - (int)((long)r2 * 138 / R2);
        if (vig < 42) vig = 42;
        r = 8 + ((rr * vig) >> 8);
        g = 8 + ((gg * vig) >> 8);
        b = 14 + ((bb * vig) >> 8);
      } else {
        // 模式 1（默认推荐）：氛围流光 — 丰满饱满的主辅双源径向光晕（对齐参考视频星云蓝氛围）
        int dP2 = dx * dx + dyP2;
        int wP = (dP2 < 78400) ? (78400 - dP2) * 192 / 78400 : 0;
        wP = (wP * wP) >> 8;                   // 顺滑平方衰减，光心柔和不生硬
        int dxS = x - (CX + 46);
        int dS2 = dxS * dxS + dyS2;
        int wS = (dS2 < 68000) ? (68000 - dS2) * 118 / 68000 : 0;
        int vig = 255 - (int)((long)r2 * 115 / R2);
        if (vig < 72) vig = 72;
        r = 6 + ((((pR * wP + sR * wS) >> 8) * vig) >> 8);
        g = 8 + ((((pG * wP + sG * wS) >> 8) * vig) >> 8);
        b = 14 + ((((pB * wP + sB * wS) >> 8) * vig) >> 8);
      }
      row[x] = mbg565(r, g, b);
    }
  }
}

bool musicBgBlit(uint16_t *fb) {
  if (!fb) return false;
  if (musicBgDirty || !musicBgBuf) {
    musicBgBuild();
    musicBgDirty = false;
  }
  if (!musicBgBuf || musicBgFailed) return false;
  memcpy(fb, musicBgBuf, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  return true;
}
