#pragma once
// musicA.242：高辨识度 4 档音乐封面背景（100% 覆盖 4 套风格 + 歌词浮层 + 骑行音乐页）：
//   0 = 纯净深黑（纯 OLED #000000 极简黑底，零干扰极致对比）
//   1 = 氛围流光（饱满 Apple Music 风格双色星云流光，外溢黑胶外圈依然绚丽可见）
//   2 = 封面柔焦（全画幅 1.06× 32×32 双线性柔焦高清专辑底图，保留清晰色彩构图与轻暗角）
//   3 = 复古双色（高对比主辅双色对角线海报渐变 + 复古胶片细纹理，四档肉眼立辨）
// 仅在换封面或切档位时重算一次 466² PSRAM 缓存，每帧只做一次 memcpy。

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
  // 1.06× 全画幅柔和铺满（避免旧版 1.42× 过度裁切只剩中心暗块）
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
  if (!n) return 0x1082;
  int r = (int)(rs / n) * 82 / 100;
  int g = (int)(gs / n) * 82 / 100;
  int b = (int)(bs / n) * 82 / 100;
  return mbg565(r, g, b);
}

void musicBgBuild() {
  musicBgFailed = false;
  if (!musicBgBuf) musicBgBuf = (uint16_t *)ps_malloc((size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  if (!musicBgBuf) { musicBgFailed = true; return; }

  const bool haveSrc = mbgPickSrc();
  const uint8_t mode = musicBgMode;
  int pR = 54, pG = 166, pB = 244;
  int sR = 236, sG = 92, sB = 148;
  if (haveSrc) {
    mbgSplit565(coverPrimary, pR, pG, pB);
    mbgSplit565(coverSecondary, sR, sG, sB);
    // 确保主色与辅色有充足视觉亮度和饱和度（OLED 外圈立辨）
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
    // 若辅色与主色色差偏小，合成和谐暖/冷撞色，保证氛围流光与复古双色层次鲜明
    if (abs(pR - sR) + abs(pG - sG) + abs(pB - sB) < 120) {
      int tR = min(240, max(40, 250 - pR));
      int tG = min(230, max(40, (pG + pB) / 2));
      int tB = min(245, max(48, (pR + 255 - pB) / 2));
      sR = tR; sG = tG; sB = tB;
    }
  }
  Serial.printf("[MBG] build mode=%d have=%d src=%dx%d pri=(%d,%d,%d) sec=(%d,%d,%d)\n",
                (int)mode, (int)haveSrc, mbgSrcW, mbgSrcH, pR, pG, pB, sR, sG, sB);

  const int R2 = 233 * 233;

  // 模式 0：纯净深黑（真 OLED #000000 极简暗场，与其余 3 档形成鲜明对比）
  if (mode == 0) {
    memset(musicBgBuf, 0, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
    return;
  }

  // 模式 2：封面柔焦（有封面时全画幅 32×32 双线性柔焦 + 底部轻暗保护文字；无封面时柔和散景光斑）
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
      int botFade = (y > 286) ? (255 - (y - 286) * 84 / 180) : 255;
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

  // 模式 1（氛围流光）/ 模式 2 无封散景兜底 / 模式 3（复古双色）——鲜明高辨识度 OLED 光影
  for (int y = 0; y < LCD_HEIGHT; y++) {
    int dy = y - CX;
    int dy2 = dy * dy;
    int dy1 = y - 108;  int dy12 = dy1 * dy1;
    int dy2c = y - 340; int dy22 = dy2c * dy2c;
    uint16_t *row = musicBgBuf + (size_t)y * LCD_WIDTH;
    for (int x = 0; x < LCD_WIDTH; x++) {
      int dx = x - CX;
      int r2 = dx * dx + dy2;
      if (r2 > R2) { row[x] = 0; continue; }
      int r, g, b;
      if (mode == 3) {
        // 复古双色：对角高饱和主/辅双色斜切海报 + 胶片微颗粒 + 柔和边缘暗角
        int u = ((dx + dy) * 200) / 466 + 128;
        if (u < 0) u = 0; else if (u > 255) u = 255;
        // S 曲线拉开双色边界，斜切视觉冲击极强
        int uS = (u * u * (768 - 2 * u)) >> 16;
        int iu = 255 - uS;
        int rr = (pR * iu + sR * uS) >> 8;
        int gg = (pG * iu + sG * uS) >> 8;
        int bb = (pB * iu + sB * uS) >> 8;
        int grain = (((x * 3 + y * 5) & 7) - 3) * 2;
        int vig = 212 - (int)((long)r2 * 72 / R2);
        if (vig < 118) vig = 118;
        r = ((rr * vig) >> 8) + grain;
        g = ((gg * vig) >> 8) + grain;
        b = ((bb * vig) >> 8) + grain;
      } else if (mode == 2) {
        // 封面柔焦无封面时：柔和三光斑散景
        int dA = (x - 148) * (x - 148) + (y - 140) * (y - 140);
        int dB = (x - 324) * (x - 324) + (y - 310) * (y - 310);
        int wA = dA < 32400 ? (32400 - dA) * 165 / 32400 : 0;
        int wB = dB < 32400 ? (32400 - dB) * 145 / 32400 : 0;
        r = 14 + ((pR * wA + sR * wB) >> 8);
        g = 18 + ((pG * wA + sG * wB) >> 8);
        b = 26 + ((pB * wA + sB * wB) >> 8);
      } else {
        // 模式 1（默认推荐）：氛围流光 — 丰满明亮的主辅双星云，外溢黑胶唱片外沿依然绚丽通透
        int dx1 = x - 168;
        int d1 = dx1 * dx1 + dy12;
        int wP = (d1 < 102400) ? (102400 - d1) * 204 / 102400 : 0;
        int dx2 = x - 316;
        int d2 = dx2 * dx2 + dy22;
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
  if (musicBgDirty || !musicBgBuf) {
    musicBgBuild();
    musicBgDirty = false;
  }
  if (!musicBgBuf || musicBgFailed) return false;
  memcpy(fb, musicBgBuf, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  return true;
}
