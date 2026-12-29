#pragma once
// musicA.237：全面重构音乐控制界面（4 套旗舰风格 + Hi-Fi 唱针 A + 240² 高清封面
// + 30+fps 局部刷屏旋盘 + 全风格一键 3 行滚动歌词 + 4 种全覆盖封面背景）。
// 样式 ID：
//   0 = 经典黑胶（Hi-Fi 唱针，默认，无「词·切换」小胶囊，底部整片区域轻点即切歌词）
//   1 = 悬浮唱片（无黑胶框悬浮圆盘 + 单行高亮歌词 + 底部毛玻璃胶囊播控）
//   2 = 封面流 Cover Flow（3D 透视卡堆 + 128² JPEG 队列 + 240² 中央主卡）
//   3 = 沉浸歌词（顶部迷你旋盘 + 3 行层级滚动歌词 + 底部三键）

static const uint16_t MS_WHITE  = 0xFFFF;
static const uint16_t MS_SILVER = 0xCE79;
static const uint16_t MS_SUB    = 0x9CF3;
static const uint16_t MS_DIM    = 0x6B6F;
static const uint16_t MS_CYAN   = 0x36BF;

static inline uint16_t musicDim565(uint16_t c, uint32_t k) {
  uint32_t r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
  return (uint16_t)(((r * k >> 5) << 11) | ((g * k >> 5) << 5) | (b * k >> 5));
}
static inline int musicAbs(int v) { return v < 0 ? -v : v; }

static inline uint16_t msRgb(int r, int g, int b) {
  if (r < 0) r = 0; else if (r > 255) r = 255;
  if (g < 0) g = 0; else if (g > 255) g = 255;
  if (b < 0) b = 0; else if (b > 255) b = 255;
  return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

static inline double musicElapsedNow(double *outDur) {
  *outDur = 0;
  if (hidMusicMode && appleMedia.available) {
    double duration = AppleMediaData::duration(appleMedia.values[3].text.c_str());
    if (duration > 0 && appleMedia.playback.known) {
      *outDur = duration;
      double el = appleMedia.playback.elapsed + appleMedia.playback.rate * (millis() - appleMedia.playbackAt) / 1000.0;
      if (el < 0) el = 0; else if (el > duration) el = duration;
      return el;
    }
  } else if (musicDurMs > 0) {
    *outDur = musicDurMs / 1000.0;
    double elapsed = musicElapsedMs / 1000.0;
    if (musicPlaying && musicProgAt) elapsed += (millis() - musicProgAt) / 1000.0;
    if (elapsed < 0) elapsed = 0; else if (elapsed > *outDur) elapsed = *outDur;
    return elapsed;
  }
  return 0;
}

// 通用矩形快照/恢复（局部刷屏专用）
static void msRectSave(uint16_t *dst, int X, int Y, int W, int H) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!dst || !fb) return;
  for (int y = 0; y < H; y++) {
    int sy = Y + y;
    if ((unsigned)sy >= (unsigned)LCD_HEIGHT) break;
    memcpy(dst + (size_t)y * W, fb + (size_t)sy * LCD_WIDTH + X, (size_t)W * 2);
  }
}
static void msRectLoad(const uint16_t *src, int X, int Y, int W, int H) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!src || !fb) return;
  for (int y = 0; y < H; y++) {
    int sy = Y + y;
    if ((unsigned)sy >= (unsigned)LCD_HEIGHT) break;
    memcpy(fb + (size_t)sy * LCD_WIDTH + X, src + (size_t)y * W, (size_t)W * 2);
  }
}

// ================= 真 Alpha 抗锯齿中文位图渲染（零黑边，支持任意亮/彩色流光底）=================
static void drawMusicTextAlphaC(int slot, int y0, uint16_t col, int maxW, int opacity) {
  if (slot < 0 || slot >= IMG_SLOTS) return;
  TextImg &im = imgs[slot];
  if (!im.show || im.showW == 0 || im.showH == 0) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  musicEnsureChords();
  const int bpr = (im.showW + 1) / 2;
  float s = 1.0f;
  if (maxW > 0 && im.showW > maxW) s = (float)maxW / (float)im.showW;
  // 圆屏安全宽度约束
  for (int it = 0; it < 3; it++) {
    float h = im.showH * s;
    float dy = fmaxf(fabsf(y0 - CX), fabsf(y0 + h - CX));
    float half = dy < (TEXT_R + 8) ? sqrtf((float)(TEXT_R + 8) * (TEXT_R + 8) - dy * dy) : 0;
    if (im.showW * s * 0.5f <= half) break;
    s = (2.0f * half) / (float)im.showW;
  }
  if (s < 0.48f) s = 0.48f;
  const int dw = max(1, (int)(im.showW * s));
  const int dh = max(1, (int)(im.showH * s));
  const int x0 = CX - dw / 2;
  if (s >= 0.995f) {
    for (int y = 0; y < im.showH; y++) {
      int py = y0 + y;
      if ((unsigned)py >= (unsigned)LCD_HEIGHT) continue;
      int ch = chordHalf[py];
      if (!ch) continue;
      uint16_t *row = fb + (size_t)py * LCD_WIDTH;
      for (int x = 0; x < im.showW; x++) {
        uint8_t nib = imgNib(im, bpr, x, y);
        if (!nib) continue;
        int px = x0 + x;
        if (px < CX - ch || px >= CX + ch) continue;
        int a = ((int)nib * 17 * opacity) / 255;
        row[px] = a >= 250 ? col : blend565(row[px], col, a);
      }
    }
    return;
  }
  const float inv = 1.0f / s;
  for (int dy = 0; dy < dh; dy++) {
    int py = y0 + dy;
    if ((unsigned)py >= (unsigned)LCD_HEIGHT) continue;
    int ch = chordHalf[py];
    if (!ch) continue;
    int sy0 = (int)(dy * inv), sy1 = max(sy0 + 1, min((int)im.showH, (int)((dy + 1) * inv)));
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int dx = 0; dx < dw; dx++) {
      int px = x0 + dx;
      if (px < CX - ch || px >= CX + ch) continue;
      int sx0 = (int)(dx * inv), sx1 = max(sx0 + 1, min((int)im.showW, (int)((dx + 1) * inv)));
      int sum = 0, cnt = 0;
      for (int y = sy0; y < sy1; y++)
        for (int x = sx0; x < sx1; x++) { sum += imgNib(im, bpr, x, y); cnt++; }
      int nib = cnt ? (sum + cnt / 2) / cnt : 0;
      if (!nib) continue;
      int a = (nib * 17 * opacity) / 255;
      row[px] = a >= 250 ? col : blend565(row[px], col, a);
    }
  }
}

static void drawMusicTextAlphaLeft(int slot, int x0, int y0, int maxW, uint16_t col, int opacity) {
  if (slot < 0 || slot >= IMG_SLOTS) return;
  TextImg &im = imgs[slot];
  if (!im.show || im.showW == 0 || im.showH == 0) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  musicEnsureChords();
  const int bpr = (im.showW + 1) / 2;
  float s = 1.0f;
  if (maxW > 0 && im.showW > maxW) s = (float)maxW / (float)im.showW;
  if (s < 0.52f) s = 0.52f;
  const int dw = min(maxW > 0 ? maxW : im.showW, max(1, (int)(im.showW * s)));
  const int dh = max(1, (int)(im.showH * s));
  const float inv = 1.0f / s;
  for (int dy = 0; dy < dh; dy++) {
    int py = y0 + dy;
    if ((unsigned)py >= (unsigned)LCD_HEIGHT) continue;
    int ch = chordHalf[py];
    if (!ch) continue;
    int sy0 = (int)(dy * inv), sy1 = max(sy0 + 1, min((int)im.showH, (int)((dy + 1) * inv)));
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int dx = 0; dx < dw; dx++) {
      int px = x0 + dx;
      if (px < CX - ch || px >= CX + ch - 4) continue;
      int nib;
      if (s >= 0.995f) nib = imgNib(im, bpr, dx, dy);
      else {
        int sx0 = (int)(dx * inv), sx1 = max(sx0 + 1, min((int)im.showW, (int)((dx + 1) * inv)));
        int sum = 0, cnt = 0;
        for (int y = sy0; y < sy1; y++)
          for (int x = sx0; x < sx1; x++) { sum += imgNib(im, bpr, x, y); cnt++; }
        nib = cnt ? (sum + cnt / 2) / cnt : 0;
      }
      if (!nib) continue;
      int a = (nib * 17 * opacity) / 255;
      row[px] = a >= 250 ? col : blend565(row[px], col, a);
    }
  }
}

// 通用高清旋转圆封（240² 原生 coverImg / 兼容旧 v1 coverHi；定点最近邻 30+fps；支持黑胶轴心）
// musicA.242：收紧采样比例 + 严格钳位 ui/vi + 局刷跳过外描边，彻底消除旋转边缘闪烁
static void drawSpinningCoverDisc(int cx, int cy, int R, float angleRad, uint16_t rimCol, bool spindle, bool drawRim = true) {
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const bool hasCov = coverValid && coverImg && coverW > 0 && coverH > 0;
  const uint16_t *src = (coverHiReady && coverHi && coverW < 180) ? coverHi : coverImg;
  const int sw = (coverHiReady && coverHi && coverW < 180) ? COVER_HI : coverW;
  const int sh = (coverHiReady && coverHi && coverW < 180) ? COVER_HI : coverH;
  const int R2 = R * R, Rrim2 = drawRim ? ((R + 1) * (R + 1)) : R2;
  const int ca = (int)lroundf(cosf(angleRad) * 65536.0f);
  const int sa = (int)lroundf(sinf(angleRad) * 65536.0f);
  const int scale = hasCov ? ((((sw > 2 ? sw - 2 : sw) << 16)) / (2 * R)) : 0;
  const int cx0 = sw << 15, cy0 = sh << 15;
  const int pad = drawRim ? 1 : 0;
  const int y0 = cy - R - pad, y1 = cy + R + pad;
  for (int y = y0; y <= y1; y++) {
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    int h = chordHalf[y];
    if (!h) continue;
    int dy = y - cy;
    int span2 = Rrim2 - dy * dy;
    if (span2 < 0) continue;
    int span = (int)sqrtf((float)span2);
    int xL = max(max(0, CX - h), cx - span);
    int xR = min(min(LCD_WIDTH, CX + h), cx + span + 1);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const int dyS = dy * scale;
    for (int x = xL; x < xR; x++) {
      int dx = x - cx;
      int d2 = dx * dx + dy * dy;
      if (d2 > Rrim2) continue;
      if (d2 > R2) {
        row[x] = blend565(row[x], rimCol, 165);
        continue;
      }
      if (hasCov) {
        const int dxS = dx * scale;
        int u = ((dxS >> 8) * (ca >> 8) + (dyS >> 8) * (sa >> 8)) + cx0;
        int v = (-(dxS >> 8) * (sa >> 8) + (dyS >> 8) * (ca >> 8)) + cy0;
        int ui = u >> 16, vi = v >> 16;
        if (ui < 0) ui = 0; else if (ui >= sw) ui = sw - 1;
        if (vi < 0) vi = 0; else if (vi >= sh) vi = sh - 1;
        row[x] = src[(size_t)vi * sw + ui];
      } else {
        // 无封面时的深海质感唱片中心标
        int grad = 24 + (R - dy) * 18 / (2 * R + 1);
        row[x] = msRgb(grad, grad + 6, grad + 18);
      }
    }
  }
  if (!hasCov && R >= 32) {
    // 简约音符图标
    const int sc = R >= 60 ? 1 : 0;
    const int nw = sc ? 22 : 12, nh = sc ? 26 : 16;
    gfx->fillCircle(cx - nw / 2, cy + nh / 3, sc ? 6 : 4, MS_SILVER);
    gfx->fillCircle(cx + nw / 2, cy + nh / 4, sc ? 6 : 4, MS_SILVER);
    gfx->fillRect(cx - nw / 2 + (sc ? 3 : 2), cy - nh / 2, sc ? 3 : 2, nh * 5 / 6, MS_SILVER);
    gfx->fillRect(cx + nw / 2 + (sc ? 3 : 2), cy - nh / 2 - 3, sc ? 3 : 2, nh * 5 / 6, MS_SILVER);
    gfx->fillRect(cx - nw / 2 + (sc ? 3 : 2), cy - nh / 2 - 3, nw + (sc ? 3 : 2), sc ? 5 : 3, MS_SILVER);
  }
  if (spindle) {
    gfx->fillCircle(cx, cy, R >= 60 ? 6 : 4, msRgb(14, 16, 22));
    gfx->drawCircle(cx, cy, R >= 60 ? 7 : 5, msRgb(120, 128, 140));
    gfx->fillCircle(cx, cy, R >= 60 ? 2 : 1, msRgb(218, 224, 232));
  }
}

// 超细外缘进度弧（12 点起顺时针，r=225..228）
static void drawMusicOuterProgressArc(float prog, uint16_t col) {
  if (prog < 0) prog = 0; else if (prog > 1) prog = 1;
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const int litDeg = (int)(prog * 360.0f);
  for (int i = 0; i < 360; i++) {
    float ar = (-90.0f + (float)i) * (float)PI / 180.0f;
    float cs = cosf(ar), sn = sinf(ar);
    const bool lit = (prog > 0.002f && i <= litDeg);
    for (int rr = 225; rr <= 227; rr++) {
      int x = CX + (int)lroundf((float)rr * cs);
      int y = CX + (int)lroundf((float)rr * sn);
      if ((unsigned)x >= (unsigned)LCD_WIDTH || (unsigned)y >= (unsigned)LCD_HEIGHT) continue;
      int h = chordHalf[y];
      if (!h || x < CX - h || x >= CX + h) continue;
      uint16_t &px = fb[(size_t)y * LCD_WIDTH + x];
      if (lit) px = (rr == 226) ? col : blend565(px, col, 170);
      else px = blend565(px, 0x39E7, 68);
    }
  }
  if (prog > 0.008f) {
    float ar = (-90.0f + prog * 360.0f) * (float)PI / 180.0f;
    aaDisc(CX + 226.0f * cosf(ar), CX + 226.0f * sinf(ar), 2.8f, MS_WHITE);
  }
}

// 统一居中歌名 + 歌手（抗锯齿 Alpha 混色）
static void drawMusicMetaAlphaCentered(int titleY, int artistY, int maxW) {
  bool linked = mediaLinked();
  if (hidMusicMode && linked && !appleMedia.available) {
    printCentered("PHONE MEDIA KEYS", CX, titleY + 6, 2, MS_WHITE);
    printCentered("OPEN MUSIC APP", CX, artistY + 4, 2, MS_SUB);
  } else if (linked) {
    if (imgs[5].showW > 0) drawMusicTextAlphaC(5, titleY, MS_WHITE, maxW, 255);
    else printCentered("READY TO PLAY", CX, titleY + 6, 2, MS_SILVER);
    if (imgs[6].showW > 0) drawMusicTextAlphaC(6, artistY, 0xC65A, maxW - 18, 224);
  } else {
    printCentered("PHONE OFFLINE", CX, titleY + 12, 3, MS_SUB);
  }
}

static void drawMusicTimeCentered(int y, uint16_t col) {
  double dur = 0, el = musicElapsedNow(&dur);
  char buf[24];
  if (dur > 0) {
    int es = (int)el, ds = (int)dur;
    snprintf(buf, sizeof(buf), "%d:%02d / %d:%02d", es / 60, es % 60, ds / 60, ds % 60);
  } else {
    snprintf(buf, sizeof(buf), musicPlaying ? "PLAYING" : "PAUSED");
  }
  printCentered(buf, CX, y, 2, col);
}

// ================= 黑胶唱片底盘（各向异性高光 + 精细微沟槽 + 柔和投影）=================
static void drawVinylPlatter(int cx, int cy, int vinylR, int coverR) {
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const int shadowR = vinylR + 9;
  const int shadowR2 = shadowR * shadowR;
  const int vr2 = vinylR * vinylR;
  const int cr2 = (coverR - 1) * (coverR - 1);
  for (int y = cy - shadowR; y <= cy + shadowR + 4; y++) {
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    int ch = chordHalf[y];
    if (!ch) continue;
    int dy = y - cy;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = cx - shadowR; x <= cx + shadowR; x++) {
      if (x < CX - ch || x >= CX + ch) continue;
      int dx = x - cx;
      int d2 = dx * dx + dy * dy;
      if (d2 <= cr2) continue;                         // 内圆留给旋盘
      if (d2 > vr2) {
        // 唱片外柔和阴影（微偏下）
        int sdy = dy - 3;
        int sd2 = dx * dx + sdy * sdy;
        if (sd2 <= shadowR2) {
          int a = (shadowR2 - sd2) * 128 / (shadowR2 - vr2 + 1);
          if (a > 128) a = 128;
          if (a > 0) row[x] = blend565(row[x], 0x0000, a);
        }
        continue;
      }
      float rr = sqrtf((float)d2);
      // 经典黑胶双瓣对角光泽（135° / 315° 蝴蝶结高光）
      float diag = (float)(dx + dy) / (rr * 1.4142f);
      float sheen = 1.0f - fabsf(diag);
      sheen = sheen * sheen * sheen;
      int v = 13 + (int)(sheen * 36.0f);
      int ri = (int)rr;
      if ((ri % 3) == 0) v -= 5;                       // 精细密沟槽
      if ((ri % 11) == 0) v += 5;                      // 分轨亮环
      if (rr > vinylR - 2.2f) v += 24;                 // 外缘高光倒角
      else if (rr < coverR + 3.0f) v += 14;            // 内圈过渡台阶
      row[x] = msRgb(v, v + 1, v + 4);
    }
  }
}

// ================= Hi-Fi 唱针 A（用户确认：CNC 双环云台 + 配重块 + 银色 S 臂 + 炭黑唱头）=================
// 严格落在 x∈[312..390), y∈[44..238) 矩形内，与中心 240² 旋盘框 [154..314) 零重叠！
#define M0_VINYL_CY 174
#define M0_VINYL_R  114
#define M0_COVER_R  77
#define M0_DISC_X   154
#define M0_DISC_Y   96
#define M0_DISC_W   160
#define M0_DISC_H   158
#define M0_ARM_X    312
#define M0_ARM_Y    44
#define M0_ARM_W    78
#define M0_ARM_H    194
#define M0_TIME_X   128
#define M0_TIME_Y   382
#define M0_TIME_W   210
#define M0_TIME_H   26

static uint16_t *m0ArmBg  = nullptr;
static uint16_t *m0TimeBg = nullptr;
static bool m0ArmDirty = false;

static inline void msArmPut(int x, int y, uint16_t c, int a) {
  if ((unsigned)x >= (unsigned)LCD_WIDTH || (unsigned)y >= (unsigned)LCD_HEIGHT) return;
  int h = chordHalf[y];
  if (!h || x < CX - h || x >= CX + h) return;
  uint16_t &px = gfx->getFramebuffer()[(size_t)y * LCD_WIDTH + x];
  px = (a >= 255) ? c : blend565(px, c, a);
}

static void msArmDot(float fx, float fy, float r, uint16_t c, int a) {
  int x0 = (int)floorf(fx - r - 1), x1 = (int)ceilf(fx + r + 1);
  int y0 = (int)floorf(fy - r - 1), y1 = (int)ceilf(fy + r + 1);
  for (int y = y0; y <= y1; y++) {
    for (int x = x0; x <= x1; x++) {
      float d = sqrtf((x - fx) * (x - fx) + (y - fy) * (y - fy));
      if (d > r + 0.8f) continue;
      int aa = d <= r - 0.3f ? a : (int)(a * (r + 0.8f - d) / 1.1f);
      if (aa > 0) msArmPut(x, y, c, aa);
    }
  }
}

static void drawHiFiTonearmA(float t) {
  if (t < 0) t = 0; else if (t > 1) t = 1;
  musicEnsureChords();
  const float px = 345.0f, py = 82.0f;
  // 旋转角：t=0 停在黑胶外侧(-0.24 rad)，t=1 优雅落入外圈黑胶沟槽(+0.16 rad，针尖 r≈98px 不压封面)
  const float rot = -0.24f + 0.40f * t;
  const float cs = cosf(rot), sn = sinf(rot);
  // 局部系：u 沿主轴向下，v 垂直向右；转回屏幕系
  auto toScreen = [&](float u, float v, float &sx, float &sy) {
    sx = px - u * sn + v * cs;
    sy = py + u * cs + v * sn;
  };
  // S 形唱臂中心曲线（u ∈ [0, 126]）
  auto sCurveV = [&](float u) -> float {
    float s = u / 126.0f;
    if (s < 0.56f) return 10.5f * sinf(s / 0.56f * (float)PI);
    float q = (s - 0.56f) / 0.44f;
    return -13.0f * q * q;
  };

  // 1. 尾部配重块（u ∈ [-24, -10]）
  for (float u = -23.0f; u <= -11.0f; u += 1.2f) {
    float sx, sy;
    toScreen(u, 0, sx, sy);
    msArmDot(sx + 2.5f, sy + 3.0f, 7.5f, 0x0000, 90);
    msArmDot(sx, sy, 6.8f, msRgb(56, 62, 72), 255);
    float hx, hy;
    toScreen(u, -2.5f, hx, hy);
    msArmDot(hx, hy, 2.2f, msRgb(176, 186, 198), 220);
  }
  // 配重银色环
  {
    float sx, sy;
    toScreen(-17.0f, 0, sx, sy);
    msArmDot(sx, sy, 7.2f, msRgb(186, 196, 210), 210);
    msArmDot(sx, sy, 5.2f, msRgb(64, 70, 82), 255);
  }

  // 2. S 形拉丝银色管体（先投影，再银管主体，再高光脊线）
  for (int i = 0; i <= 72; i++) {
    float u = (float)i * (126.0f / 72.0f);
    float v = sCurveV(u);
    float sx, sy;
    toScreen(u, v, sx, sy);
    msArmDot(sx + 3.0f, sy + 4.0f, 3.3f, 0x0000, 85);
  }
  for (int i = 0; i <= 76; i++) {
    float u = (float)i * (126.0f / 76.0f);
    float v = sCurveV(u);
    float sx, sy;
    toScreen(u, v, sx, sy);
    msArmDot(sx, sy, 2.6f, msRgb(182, 192, 206), 255);
  }
  for (int i = 0; i <= 76; i++) {
    float u = (float)i * (126.0f / 76.0f);
    float v = sCurveV(u) - 1.0f;
    float sx, sy;
    toScreen(u, v, sx, sy);
    msArmDot(sx, sy, 1.0f, MS_WHITE, 220);
  }

  // 3. 炭黑斜切唱头 + 银色锁环 + 拨杆
  float hx0, hy0, hx1, hy1;
  toScreen(118.0f, sCurveV(118.0f), hx0, hy0);
  toScreen(126.0f, sCurveV(126.0f), hx1, hy1);
  float dtx = hx1 - hx0, dty = hy1 - hy0;
  float dl = sqrtf(dtx * dtx + dty * dty);
  if (dl < 0.01f) dl = 1.0f;
  // 唱头略微再向内切角（拟真循迹角）
  float angH = atan2f(dty, dtx) + 0.24f;
  float ch = cosf(angH), sh = sinf(angH);
  float nhx = -sh, nhy = ch;
  // 锁紧银环
  msArmDot(hx1, hy1, 3.8f, msRgb(215, 224, 234), 255);
  // 唱头投影 + 炭黑壳体
  for (float a = 0.0f; a <= 18.0f; a += 0.9f) {
    for (float b = -4.5f; b <= 4.5f; b += 0.9f) {
      float fx = hx1 + a * ch + b * nhx;
      float fy = hy1 + a * sh + b * nhy;
      msArmPut((int)lroundf(fx + 2.5f), (int)lroundf(fy + 3.5f), 0x0000, 75);
    }
  }
  for (float a = 0.0f; a <= 18.0f; a += 0.8f) {
    for (float b = -4.5f; b <= 4.5f; b += 0.8f) {
      float fx = hx1 + a * ch + b * nhx;
      float fy = hy1 + a * sh + b * nhy;
      uint16_t hc = (b < -2.2f) ? msRgb(86, 94, 108) : (a > 14.0f ? msRgb(38, 42, 52) : msRgb(24, 28, 36));
      msArmPut((int)lroundf(fx), (int)lroundf(fy), hc, 255);
    }
  }
  // 唱头侧银色拨指（finger lift）
  for (float k = 0.0f; k <= 8.0f; k += 0.8f) {
    float fx = hx1 + (7.0f + k * 0.45f) * ch + (-4.5f - k * 0.85f) * nhx;
    float fy = hy1 + (7.0f + k * 0.45f) * sh + (-4.5f - k * 0.85f) * nhy;
    msArmDot(fx, fy, 1.0f, msRgb(210, 220, 232), 240);
  }
  // 针尖青白微光指示点
  msArmDot(hx1 + 16.5f * ch, hy1 + 16.5f * sh, 1.7f, t > 0.7f ? MS_CYAN : msRgb(140, 148, 160), 255);

  // 4. CNC 双环云台底座（在枢轴顶层压住）
  msArmDot(px + 2.0f, py + 3.0f, 19.0f, 0x0000, 110);
  msArmDot(px, py, 17.5f, msRgb(152, 164, 178), 255);
  msArmDot(px - 1.5f, py - 1.5f, 15.5f, msRgb(208, 218, 230), 190);
  msArmDot(px, py, 13.0f, msRgb(26, 30, 38), 255);
  msArmDot(px, py, 9.2f, msRgb(166, 178, 192), 255);
  msArmDot(px - 1.0f, py - 1.0f, 7.2f, msRgb(226, 234, 244), 200);
  msArmDot(px, py, 3.2f, msRgb(48, 54, 66), 255);
}

// ================= 样式 0：经典黑胶（Hi-Fi 唱针 · 默认 · 无「词·切换」小胶囊）=================
static void drawMusicStyle0Vinyl() {
  cfReleaseResident();
  drawMusicAmbient();
  double dur = 0, el = musicElapsedNow(&dur);
  drawMusicOuterProgressArc(dur > 0 ? (float)(el / dur) : 0.0f, coverAccent);

  // 1. 黑胶唱片盘
  drawVinylPlatter(CX, M0_VINYL_CY, M0_VINYL_R, M0_COVER_R);

  // 2. 捕获纯静态背景块（唱臂区 + 时间区），供 30+fps 局部刷屏与 1Hz 时间更新零整页重画
  if (!m0ArmBg)  m0ArmBg  = (uint16_t *)ps_malloc((size_t)M0_ARM_W * M0_ARM_H * 2);
  if (!m0TimeBg) m0TimeBg = (uint16_t *)ps_malloc((size_t)M0_TIME_W * M0_TIME_H * 2);
  if (m0ArmBg)  msRectSave(m0ArmBg,  M0_ARM_X,  M0_ARM_Y,  M0_ARM_W,  M0_ARM_H);
  if (m0TimeBg) msRectSave(m0TimeBg, M0_TIME_X, M0_TIME_Y, M0_TIME_W, M0_TIME_H);

  // 3. 高清 240² 旋盘封面 + Hi-Fi 唱针 A
  drawSpinningCoverDisc(CX, M0_VINYL_CY, M0_COVER_R, coverAngle, 0xCE79, true);
  drawHiFiTonearmA(tonearmT);
  m0ArmDirty = false;

  // 4. 左右对称磨砂圆键（|< / >|）
  const int bx[2] = { 62, 404 };
  const int by = 248;
  for (int k = 0; k < 2; k++) {
    int bi = (k == 0) ? 0 : 2;
    bool en = hidMusicMode ? (hidMediaReady() || appleMedia.controlReady(bi)) : (mediaLinked() && musicHave);
    drawMusicGlassButton(bx[k], by, 27, en, en && musicPressed == bi);
    drawMusicControlIcons(bx[k], by, bi, false, musicPlaying, en ? MS_WHITE : 0x7BEF);
  }

  // 5. 底部歌名 / 歌手 / 时间（整片 y>=288 皆为歌词切换大热区，取消「词·切换」小胶囊）
  drawMusicMetaAlphaCentered(300, 344, 304);
  drawMusicTimeCentered(387, MS_SILVER);
  // 极简底部三点装饰（提示可点按展开歌词，但不破坏画面纯净）
  aaDisc(CX - 10, 418, 2.0f, musicLyrics ? coverAccent : 0x52AA);
  aaDisc(CX,      418, 2.0f, musicLyrics ? MS_WHITE    : 0x6B6F);
  aaDisc(CX + 10, 418, 2.0f, musicLyrics ? coverAccent : 0x52AA);

  musicTimeDirty = false;
  needFlush = true;
  musicChromeReady = false;
}

static void drawMusicStyle0PartialSpin() {
  drawSpinningCoverDisc(CX, M0_VINYL_CY, M0_COVER_R, coverAngle, 0xCE79, true, false);
  flushRect(M0_DISC_X, M0_DISC_Y, M0_DISC_W, M0_DISC_H);
}

static void drawMusicStyle0PartialTonearm() {
  if (!m0ArmBg) { drawMusicStyle0Vinyl(); return; }
  msRectLoad(m0ArmBg, M0_ARM_X, M0_ARM_Y, M0_ARM_W, M0_ARM_H);
  drawHiFiTonearmA(tonearmT);
  m0ArmDirty = false;
  flushRect(M0_ARM_X, M0_ARM_Y, M0_ARM_W, M0_ARM_H);
}

static void drawMusicStyle0PartialTime() {
  if (!m0TimeBg) { musicDirty = true; return; }
  msRectLoad(m0TimeBg, M0_TIME_X, M0_TIME_Y, M0_TIME_W, M0_TIME_H);
  drawMusicTimeCentered(387, MS_SILVER);
  musicTimeDirty = false;
  flushRect(M0_TIME_X, M0_TIME_Y, M0_TIME_W, M0_TIME_H);
}

// ================= 样式 1：悬浮唱片（无黑胶框 + 单行歌词 + 底部毛玻璃胶囊）=================
#define M1_DISC_CY  146
#define M1_DISC_R   90
#define M1_DISC_X   142
#define M1_DISC_Y   54
#define M1_DISC_W   184
#define M1_DISC_H   184
#define M1_CAP_Y    388
#define M1_CAP_W    228
#define M1_CAP_H    54
#define M1_TIME_X   128
#define M1_TIME_Y   322
#define M1_TIME_W   210
#define M1_TIME_H   24

static uint16_t *m1TimeBg = nullptr;

static void drawMusicFloatingCapsule(int cy, int w, int h) {
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const int x0 = CX - w / 2, x1 = x0 + w;
  const int y0 = cy - h / 2, y1 = y0 + h;
  const int rad = h / 2;
  for (int y = y0; y < y1; y++) {
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    int ch = chordHalf[y];
    if (!ch) continue;
    int dy = y - cy;
    int xa = max(x0, CX - ch), xb = min(x1, CX + ch);
    for (int x = xa; x < xb; x++) {
      int dx = 0;
      if (x < x0 + rad) dx = (x0 + rad) - x;
      else if (x > x1 - rad) dx = x - (x1 - rad);
      int d2 = dx * dx + dy * dy;
      if (d2 > rad * rad) continue;
      uint16_t &px = fb[(size_t)y * LCD_WIDTH + x];
      bool rim = (d2 >= (rad - 1) * (rad - 1)) || y == y0 || y == y1 - 1;
      if (rim) px = blend565(px, MS_WHITE, y < cy ? 115 : 55);
      else px = blend565(px, msRgb(20, 26, 38), 145);
    }
  }
  const int xs[3] = { CX - 72, CX, CX + 72 };
  for (int i = 0; i < 3; i++) {
    bool en = hidMusicMode ? (hidMediaReady() || appleMedia.controlReady(i)) : (mediaLinked() && musicHave);
    if (i == 1) {
      uint16_t fill = !en ? 0x6B6F : (musicPressed == 1 ? 0xCE79 : MS_WHITE);
      aaDisc((float)xs[i], (float)cy, 22.0f, fill);
      drawMusicControlIcons(xs[i], cy, 1, false, musicPlaying, 0x0841);
    } else {
      if (en && musicPressed == i) aaDisc((float)xs[i], (float)cy, 20.0f, blend565(0x0841, MS_WHITE, 85));
      drawMusicControlIcons(xs[i], cy, i, false, musicPlaying, en ? MS_WHITE : 0x6B6F);
    }
  }
}

static void drawMusicStyle1Floating() {
  cfReleaseResident();
  drawMusicAmbient();
  double dur = 0, el = musicElapsedNow(&dur);
  drawMusicOuterProgressArc(dur > 0 ? (float)(el / dur) : 0.0f, coverAccent);

  // 悬浮唱片柔和底部投影
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (fb) {
    const int sr = M1_DISC_R + 12, sr2 = sr * sr, r2 = M1_DISC_R * M1_DISC_R;
    for (int y = M1_DISC_CY - sr; y <= M1_DISC_CY + sr + 6; y++) {
      if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
      int ch = chordHalf[y];
      if (!ch) continue;
      int dy = y - (M1_DISC_CY + 5);
      for (int x = CX - sr; x <= CX + sr; x++) {
        if (x < CX - ch || x >= CX + ch) continue;
        int dx = x - CX;
        int d2 = dx * dx + dy * dy;
        if (d2 > sr2 || d2 < r2 - 200) continue;
        int a = (sr2 - d2) * 110 / (sr2 - r2 + 200);
        if (a > 110) a = 110;
        if (a > 0) fb[(size_t)y * LCD_WIDTH + x] = blend565(fb[(size_t)y * LCD_WIDTH + x], 0x0000, a);
      }
    }
  }

  // 高清 240² 无黑胶框悬浮旋转封面
  drawSpinningCoverDisc(CX, M1_DISC_CY, M1_DISC_R, coverAngle, MS_WHITE, false);

  // 歌名 / 歌手 / 单行高亮歌词预览（无歌词时显示时间，保存局部快照）
  drawMusicMetaAlphaCentered(248, 288, 316);
  if (!m1TimeBg) m1TimeBg = (uint16_t *)ps_malloc((size_t)M1_TIME_W * M1_TIME_H * 2);
  if (m1TimeBg) msRectSave(m1TimeBg, M1_TIME_X, M1_TIME_Y, M1_TIME_W, M1_TIME_H);
  if (mediaLinked() && musicLyricsReady()) {
    drawMusicTextAlphaC(12, 322, coverAccent, 290, 240);
  } else {
    drawMusicTimeCentered(326, MS_SUB);
  }

  // 底部磨砂胶囊三键
  drawMusicFloatingCapsule(M1_CAP_Y, M1_CAP_W, M1_CAP_H);
  musicTimeDirty = false;
  needFlush = true;
  musicChromeReady = false;
}

static void drawMusicStyle1PartialSpin() {
  drawSpinningCoverDisc(CX, M1_DISC_CY, M1_DISC_R, coverAngle, MS_WHITE, false, false);
  flushRect(M1_DISC_X, M1_DISC_Y, M1_DISC_W, M1_DISC_H);
}

static void drawMusicStyle1PartialTime() {
  if (mediaLinked() && musicLyricsReady()) { musicTimeDirty = false; return; }
  if (!m1TimeBg) { musicDirty = true; return; }
  msRectLoad(m1TimeBg, M1_TIME_X, M1_TIME_Y, M1_TIME_W, M1_TIME_H);
  drawMusicTimeCentered(326, MS_SUB);
  musicTimeDirty = false;
  flushRect(M1_TIME_X, M1_TIME_Y, M1_TIME_W, M1_TIME_H);
}

// ================= 样式 3（常驻沉浸歌词）& 全风格一键 3 行滚动歌词浮层 =================
#define M3_MINI_CX 108
#define M3_MINI_CY 68
#define M3_MINI_VR 22
#define M3_MINI_CR 15

static void drawMusicDarkScrim(int alpha) {
  musicEnsureChords();
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  for (int y = 0; y < LCD_HEIGHT; y++) {
    int ch = chordHalf[y];
    if (!ch) continue;
    int xa = max(0, CX - ch), xb = min(LCD_WIDTH, CX + ch);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = xa; x < xb; x++) row[x] = blend565(row[x], 0x0000, alpha);
  }
}

static void drawMusic3LineLyricsBlock(int yLine0, int yLine1, int yLine2) {
  const bool linked = mediaLinked();
  if (linked && musicLyricsReady()) {
    drawMusicTextAlphaC(12, yLine0, MS_WHITE, 376, 255);
    if (imgs[13].showW > 0) drawMusicTextAlphaC(13, yLine1, 0xBDD8, 344, 205);
    if (imgs[14].showW > 0) drawMusicTextAlphaC(14, yLine2, 0x7BEF, 308, 148);
  } else if (!linked) {
    printCentered("PHONE OFFLINE", CX, yLine1 - 6, 2, MS_SUB);
  } else if (!musicLyrics) {
    printCentered("LYRICS OFF", CX, yLine0 + 18, 2, MS_SILVER);
    printCentered("ENABLE IN APP", CX, yLine1 + 2, 2, MS_DIM);
  } else {
    printCentered("MATCHING LYRICS...", CX, yLine0 + 22, 2, MS_SILVER);
    printCentered("TAP SCREEN TO PLAY/PAUSE", CX, yLine1 + 8, 1, MS_DIM);
  }
}

// 样式 0/1/2 一键切入的 3 行滚动歌词浮层（1:1 对齐参考视频结构）
static void drawMusicLyricOverlay() {
  drawMusicAmbient();
  drawMusicDarkScrim(126);
  double dur = 0, el = musicElapsedNow(&dur);
  drawMusicOuterProgressArc(dur > 0 ? (float)(el / dur) : 0.0f, coverAccent);

  // 顶部紧凑歌名 + 歌手
  drawMusicMetaAlphaCentered(48, 88, 274);
  gfx->drawFastHLine(128, 126, 210, 0x2965);

  // 中央 3 行层级滚动歌词
  drawMusic3LineLyricsBlock(154, 222, 270);

  // 底部播放态 + 青边高亮「PLAYER」返回大胶囊（整个 y>=326 轻点即回播放器）
  {
    const uint16_t stCol = musicPlaying ? 0x262B : 0xFD02;
    char stBuf[24];
    if (dur > 0) {
      int es = (int)el;
      snprintf(stBuf, sizeof(stBuf), "%s  %d:%02d", musicPlaying ? "PLAYING" : "PAUSED", es / 60, es % 60);
    } else {
      snprintf(stBuf, sizeof(stBuf), "%s", musicPlaying ? "PLAYING" : "PAUSED");
    }
    int sw = (int)strlen(stBuf) * 12;
    aaDisc((float)(CX - sw / 2 - 12), 342.0f, 4.0f, stCol);
    printCentered(stBuf, CX + 4, 335, 2, MS_SILVER);
  }
  {
    const int pw = 176, ph = 46, px0 = CX - pw / 2, py0 = 366, rad = 23;
    uint16_t *fb = gfx->getFramebuffer();
    if (fb) {
      for (int y = py0; y < py0 + ph; y++) {
        int dy = y - (py0 + rad);
        for (int x = px0; x < px0 + pw; x++) {
          int dx = 0;
          if (x < px0 + rad) dx = (px0 + rad) - x;
          else if (x > px0 + pw - rad) dx = x - (px0 + pw - rad);
          int d2 = dx * dx + dy * dy;
          if (d2 > rad * rad) continue;
          uint16_t &p = fb[(size_t)y * LCD_WIDTH + x];
          if (d2 >= (rad - 2) * (rad - 2)) p = blend565(p, MS_CYAN, 225);
          else p = blend565(p, msRgb(10, 28, 42), 185);
        }
      }
    }
    // 简约音符 + 返回标签
    const int nx = CX - 50, ny = py0 + 24;
    gfx->fillCircle(nx - 5, ny + 4, 3, MS_CYAN);
    gfx->fillCircle(nx + 4, ny + 2, 3, MS_CYAN);
    gfx->fillRect(nx - 3, ny - 8, 2, 12, MS_CYAN);
    gfx->fillRect(nx + 6, ny - 10, 2, 12, MS_CYAN);
    gfx->fillRect(nx - 3, ny - 10, 11, 3, MS_CYAN);
    printCentered("PLAYER", CX + 14, py0 + 16, 2, MS_WHITE);
  }

  musicTimeDirty = false;
  needFlush = true;
  musicChromeReady = false;
}

// 样式 3：常驻沉浸歌词页（顶部迷你旋盘 + 3 行歌词 + 底部三键）
static void drawMusicStyle3Lyrics() {
  cfReleaseResident();
  drawMusicAmbient();
  drawMusicDarkScrim(118);
  double dur = 0, el = musicElapsedNow(&dur);
  drawMusicOuterProgressArc(dur > 0 ? (float)(el / dur) : 0.0f, coverAccent);

  // 顶部迷你黑胶 + 歌名/歌手
  drawVinylPlatter(M3_MINI_CX, M3_MINI_CY, M3_MINI_VR, M3_MINI_CR);
  drawSpinningCoverDisc(M3_MINI_CX, M3_MINI_CY, M3_MINI_CR, coverAngle, 0xCE79, true);
  if (mediaLinked() && !(hidMusicMode && !appleMedia.available)) {
    if (imgs[5].showW > 0) drawMusicTextAlphaLeft(5, 142, 46, 224, MS_WHITE, 255);
    else printCentered("READY TO PLAY", CX + 30, 52, 2, MS_SILVER);
    if (imgs[6].showW > 0) drawMusicTextAlphaLeft(6, 142, 78, 212, 0xC65A, 220);
  } else if (!mediaLinked()) {
    printCentered("PHONE OFFLINE", CX + 28, 60, 2, MS_SUB);
  }
  gfx->drawFastHLine(108, 108, 250, 0x2965);

  // 中央 3 行歌词
  drawMusic3LineLyricsBlock(136, 206, 254);

  // 时间 + 底部三磨砂键
  drawMusicTimeCentered(318, MS_SUB);
  const int by = 380;
  const int xs[3] = { CX - 84, CX, CX + 84 };
  for (int i = 0; i < 3; i++) {
    int r = (i == 1) ? 30 : 25;
    bool en = hidMusicMode ? (hidMediaReady() || appleMedia.controlReady(i)) : (mediaLinked() && musicHave);
    if (i == 1) {
      aaDisc((float)xs[i], (float)by, (float)r, !en ? 0x6B6F : (musicPressed == 1 ? 0xCE79 : MS_WHITE));
      drawMusicControlIcons(xs[i], by, 1, false, musicPlaying, 0x0841);
    } else {
      drawMusicGlassButton(xs[i], by, r, en, en && musicPressed == i);
      drawMusicControlIcons(xs[i], by, i, false, musicPlaying, en ? MS_WHITE : 0x7BEF);
    }
  }

  musicTimeDirty = false;
  needFlush = true;
  musicChromeReady = false;
}

static void drawMusicStyle3PartialSpin() {
  drawSpinningCoverDisc(M3_MINI_CX, M3_MINI_CY, M3_MINI_CR, coverAngle, 0xCE79, true, false);
  flushRect(M3_MINI_CX - M3_MINI_CR - 2, M3_MINI_CY - M3_MINI_CR - 2, 36, 36);
}

// ================= 样式 2：封面流 Cover Flow（128² JPEG 队列 + 240² 中央主卡）=================
#define CF_CY 170
struct CFGeom { int xL, xR; int32_t tl16, tr16, bl16, br16; float dim; };

static const float CF_KEYS[7][9] = {
  {-2.0f,  30, 126,  95,  20,  10, -20, -10, 0.40f},
  {-1.0f,  36, 140, 131,  14,   5, -14,  -5, 0.52f},
  { 0.0f, 164, 164, 233,   0,   0,   0,   0, 1.00f},
  { 1.0f,  54, 144, 339,   6,  14,  -6, -14, 0.68f},
  { 2.0f,  54, 130, 373,  13,  22, -13, -22, 0.57f},
  { 3.0f,  54, 116, 407,  20,  30, -20, -30, 0.46f},
  { 4.0f,  48, 102, 441,  27,  38, -27, -38, 0.35f},
};

static void cfGeom(float pos, CFGeom &g) {
  if (pos < -2.0f) pos = -2.0f;
  if (pos >  4.0f) pos =  4.0f;
  int k = 0;
  while (k < 5 && CF_KEYS[k + 1][0] < pos) k++;
  float t = (pos - CF_KEYS[k][0]) / (CF_KEYS[k + 1][0] - CF_KEYS[k][0]);
  float w   = CF_KEYS[k][1] + (CF_KEYS[k+1][1] - CF_KEYS[k][1]) * t;
  float h   = CF_KEYS[k][2] + (CF_KEYS[k+1][2] - CF_KEYS[k][2]) * t;
  float cx  = CF_KEYS[k][3] + (CF_KEYS[k+1][3] - CF_KEYS[k][3]) * t;
  float tl  = CF_KEYS[k][4] + (CF_KEYS[k+1][4] - CF_KEYS[k][4]) * t;
  float tr  = CF_KEYS[k][5] + (CF_KEYS[k+1][5] - CF_KEYS[k][5]) * t;
  float bl  = CF_KEYS[k][6] + (CF_KEYS[k+1][6] - CF_KEYS[k][6]) * t;
  float br  = CF_KEYS[k][7] + (CF_KEYS[k+1][7] - CF_KEYS[k][7]) * t;
  g.dim = CF_KEYS[k][8] + (CF_KEYS[k+1][8] - CF_KEYS[k][8]) * t;
  g.xL = (int)(cx - w / 2); g.xR = (int)(cx + w / 2);
  g.tl16 = (int32_t)((CF_CY - h / 2 + tl) * 65536.0f);
  g.tr16 = (int32_t)((CF_CY - h / 2 + tr) * 65536.0f);
  g.bl16 = (int32_t)((CF_CY + h / 2 + bl) * 65536.0f);
  g.br16 = (int32_t)((CF_CY + h / 2 + br) * 65536.0f);
}

static uint16_t *cfPlaceholderBuf[CFQ_SLOTS] = {nullptr, nullptr, nullptr};
static const uint16_t *cfPlaceholder(int slot) {
  if (!cfPlaceholderBuf[slot]) {
    cfPlaceholderBuf[slot] = (uint16_t *)ps_malloc(CFQ_RAW);
    if (!cfPlaceholderBuf[slot]) return nullptr;
    const uint16_t pal[CFQ_SLOTS] = {0x2A4A, 0xA145, 0x4B2D};
    for (int y = 0; y < CFQ_PX; y++) for (int x = 0; x < CFQ_PX; x++) {
      int k = 18 + (((x + y) >> 4) & 3) * 5;
      cfPlaceholderBuf[slot][(size_t)y * CFQ_PX + x] = musicDim565(pal[slot], (uint32_t)k);
    }
  }
  return cfPlaceholderBuf[slot];
}

static uint16_t *cfFallback[CFQ_SLOTS] = {nullptr, nullptr, nullptr};
static uint32_t cfFallbackGen = 0;
static void cfBuildFallback() {
  if (!coverValid || !coverImg || coverW <= 0 || coverH <= 0) return;
  for (int s = 0; s < CFQ_SLOTS; s++) {
    if (!cfFallback[s]) cfFallback[s] = (uint16_t *)ps_malloc(CFQ_RAW);
    if (!cfFallback[s]) return;
  }
  for (int s = 0; s < CFQ_SLOTS; s++) {
    const float u0 = (s == 0) ? 0.02f : (s == 2) ? 0.46f : 0.0f;
    const float uw = (s == 1) ? 1.0f : 0.52f;
    for (int y = 0; y < CFQ_PX; y++) for (int x = 0; x < CFQ_PX; x++) {
      int sx = (int)((u0 + ((float)x + 0.5f) / CFQ_PX * uw) * coverW);
      int sy = (int)(((float)y + 0.5f) / CFQ_PX * coverH);
      if (sx >= coverW) sx = coverW - 1;
      if (sy >= coverH) sy = coverH - 1;
      uint16_t c = coverImg[(size_t)sy * coverW + sx];
      int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
      if (s == 0) { r = r * 10 / 32; g = min(63, g * 24 / 32 + 8); b = min(31, b * 20 / 32 + 4); }
      else if (s == 2) { r = min(31, r * 26 / 32 + 5); g = g * 16 / 32; b = min(31, b * 22 / 32 + 6); }
      cfFallback[s][(size_t)y * CFQ_PX + x] = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
  cfFallbackGen = coverGen;
}

void cfReleaseResident() {
  bool freed = false;
  if (cfBandBg) { free(cfBandBg); cfBandBg = nullptr; freed = true; }
  for (int s = 0; s < CFQ_SLOTS; s++) {
    if (cfFallback[s]) { free(cfFallback[s]); cfFallback[s] = nullptr; freed = true; }
    if (cfPlaceholderBuf[s]) { free(cfPlaceholderBuf[s]); cfPlaceholderBuf[s] = nullptr; freed = true; }
  }
  cfFallbackGen = 0;
  if (freed) Serial.printf("[CFQ] release resident psram=%u\n",
                           (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
}

static const uint16_t *cfSrcFor(int slot, bool isHeroCenter, int &sw, int &sh) {
  // 中央主卡且静止对齐当前曲目时，优先使用原生 240×240 高清主封面！
  if (isHeroCenter && slot == 1 && cfShift == 0 && coverValid && coverImg && coverW >= 160) {
    sw = coverW; sh = coverH; return coverImg;
  }
  if (cfSlotOk[slot] && cfCovers[slot]) { sw = CFQ_PX; sh = CFQ_PX; return cfCovers[slot]; }
  if (coverValid && coverImg && coverW > 0 && coverH > 0) {
    if (slot == 1) { sw = coverW; sh = coverH; return coverImg; }
    if (cfFallbackGen != coverGen || !cfFallback[slot]) cfBuildFallback();
    if (cfFallback[slot]) { sw = CFQ_PX; sh = CFQ_PX; return cfFallback[slot]; }
  }
  sw = CFQ_PX; sh = CFQ_PX;
  return cfPlaceholder(slot);
}

static void cfCard(const uint16_t *src, int sw, int sh, const CFGeom &g) {
  if (!src || sw <= 0 || sh <= 0 || g.xR <= g.xL) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  musicEnsureChords();
  const int xa = max(CF_BAND_X, g.xL), xb = min(CF_BAND_X + CF_BAND_W, g.xR);
  const float invW = 1.0f / (float)(g.xR - g.xL);
  const int32_t dtr = g.tr16 - g.tl16, dbr = g.br16 - g.bl16;
  const int32_t RAD = (int32_t)(0.045f * 65536.0f);
  for (int x = xa; x < xb; x++) {
    float uF = (x - g.xL + 0.5f) * invW;
    if (uF < 0.0f) uF = 0.0f; else if (uF > 1.0f) uF = 1.0f;
    const int32_t u16 = (int32_t)(uF * 65536.0f);
    const int32_t yt16 = g.tl16 + (int32_t)(((int64_t)dtr * u16) >> 16);
    const int32_t yb16 = g.bl16 + (int32_t)(((int64_t)dbr * u16) >> 16);
    const int32_t h16 = yb16 - yt16;
    if (h16 < 65536) continue;
    int y0 = max(CF_BAND_Y, (int)((yt16 + 65535) >> 16));
    int y1 = min(CF_BAND_Y + CF_BAND_H - 1, (int)(yb16 >> 16));
    if (y1 < y0) continue;
    int32_t v16 = (int32_t)(((int64_t)((int64_t)y0 * 65536 - yt16) << 16) / h16);
    const int32_t dv = (int32_t)(((int64_t)65536 << 16) / h16);
    int ui = (int)(((int64_t)u16 * sw) >> 16); if (ui >= sw) ui = sw - 1;
    const int32_t au = min(u16, 65536 - u16);
    float k = g.dim * (uF < 0.12f ? 1.12f : (0.88f + 0.12f * (1.0f - uF)));
    int dimK = (int)(k * 32.0f);
    if (dimK > 32) dimK = 32; else if (dimK < 4) dimK = 4;
    const bool leftEdge = (uF < 0.025f);
    for (int y = y0; y <= y1; y++, v16 += dv) {
      int hh = chordHalf[y];
      if (!hh || x < CX - hh || x >= CX + hh) continue;
      int32_t v = v16;
      if (v < 0) v = 0; else if (v > 65536) v = 65536;
      const int32_t av = min(v, 65536 - v);
      if (au < RAD && av < RAD) {
        int64_t dx = RAD - au, dy = RAD - av;
        if (dx * dx + dy * dy > (int64_t)RAD * RAD) continue;
      }
      int vi = (int)(((int64_t)v * sh) >> 16); if (vi >= sh) vi = sh - 1;
      uint16_t c = musicDim565(src[(size_t)vi * sw + ui], (uint32_t)dimK);
      if (leftEdge) c = blend565(c, 0xCE79, 140);
      fb[(size_t)y * LCD_WIDTH + x] = c;
    }
  }
}

static void cfMirror(const CFGeom &g, int mh, int strength) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || mh <= 0) return;
  const int y1 = (int)(min(g.bl16, g.br16) >> 16);
  const int xa = max(CF_BAND_X, g.xL), xb = min(CF_BAND_X + CF_BAND_W, g.xR);
  for (int j = 0; j < mh; j++) {
    const int sy = y1 - 1 - j, dy = y1 + j;
    if (sy < CF_BAND_Y || sy >= CF_BAND_Y + CF_BAND_H) continue;
    if (dy < CF_BAND_Y || dy >= CF_BAND_Y + CF_BAND_H) continue;
    const int hh = chordHalf[dy];
    if (!hh) continue;
    int fade = mh - j;
    const int a = strength * fade * fade / (mh * mh);
    if (a <= 0) continue;
    const int x0 = max(xa, CX - hh), x1 = min(xb, CX + hh);
    for (int x = x0; x < x1; x++) {
      uint16_t &d = fb[(size_t)dy * LCD_WIDTH + x];
      uint16_t s = musicDim565(fb[(size_t)sy * LCD_WIDTH + x], 20);
      d = blend565(d, s, a);
    }
  }
}

static void cfOutline(const CFGeom &g) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const int xa = max(CF_BAND_X, g.xL), xb = min(CF_BAND_X + CF_BAND_W, g.xR) - 1;
  const int yt = (int)(min(g.tl16, g.tr16) >> 16), yb = (int)(max(g.bl16, g.br16) >> 16);
  const uint16_t c = 0xDEFB;
  auto put = [&](int x, int y) {
    if (y < CF_BAND_Y || y >= CF_BAND_Y + CF_BAND_H) return;
    int hh = chordHalf[y];
    if (!hh || x < CX - hh || x >= CX + hh) return;
    fb[(size_t)y * LCD_WIDTH + x] = c;
  };
  for (int x = xa; x <= xb; x++) { put(x, yt); put(x, yb); }
  for (int y = yt; y <= yb; y++) { put(xa, y); put(xb, y); }
}

static void cfDrawDeck(float phase) {
  musicEnsureChords();
  for (int idx = 4; idx >= -2; idx--) {
    const float pos = (float)idx - phase;
    if (pos < -2.0f || pos > 4.0f) continue;
    CFGeom g; cfGeom(pos, g);
    int slot = ((idx + 1 + cfShift) % CFQ_SLOTS + CFQ_SLOTS) % CFQ_SLOTS;
    int sw = 0, sh = 0;
    const bool isHero = (idx == 0 && fabsf(phase) < 0.05f);
    const uint16_t *src = cfSrcFor(slot, isHero, sw, sh);
    if (!src) continue;
    cfCard(src, sw, sh, g);
    float a = fabsf(pos); if (a > 1.0f) a = 1.0f;
    int mh = (int)(34.0f - 18.0f * a);
    if (mh < 6) mh = 6;
    cfMirror(g, mh, a < 0.05f ? 82 : 38);
    if (a < 0.52f) cfOutline(g);
  }
}

static void cfCtrlPill(int by) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  musicEnsureChords();
  const int x0 = CX - 112, x1 = CX + 112;
  const int y0 = by - 27, y1 = by + 27, rr = 27;
  for (int y = y0; y <= y1; y++) {
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    const int h = chordHalf[y];
    if (!h) continue;
    const int xa = max(x0, CX - h), xb = min(x1, CX + h);
    for (int x = xa; x < xb; x++) {
      int dx = 0, dy = 0;
      if (x < x0 + rr) dx = x0 + rr - x; else if (x > x1 - rr) dx = x - (x1 - rr);
      if (y < y0 + rr) dy = y0 + rr - y; else if (y > y1 - rr) dy = y - (y1 - rr);
      if (dx * dx + dy * dy > rr * rr) continue;
      uint16_t *px = &fb[(size_t)y * LCD_WIDTH + x];
      if (y == y0 + 1 && x > x0 + rr && x < x1 - rr) *px = blend565(*px, 0xBDF8, 80);
      else *px = blend565(*px, 0x0000, 96);
    }
  }
}

static void cfSkipIcon(int cx, int cy, int sign, uint16_t c) {
  for (int k = 0; k < 2; k++) {
    const int ox = sign * (k * 9 - 8);
    gfx->fillTriangle(cx + ox - sign * 5, cy - 8,
                      cx + ox - sign * 5, cy + 8,
                      cx + ox + sign * 5, cy, c);
  }
  gfx->fillRect(sign > 0 ? cx + 9 : cx - 12, cy - 8, 3, 16, c);
}

static void cfCtrlButtons(int by, uint16_t *fb) {
  const int xs[2] = { CX - 64, CX + 64 };
  for (int i = 0; i < 2; i++) {
    const int idx = i == 0 ? 0 : 2;
    const bool pressed = musicPressed == idx;
    drawMusicGlassButton(xs[i], by, 19, true, pressed);
    gfx->drawCircle(xs[i], by, 20, pressed ? 0xFFFF : 0xBDF8);
    cfSkipIcon(xs[i], by, i == 0 ? -1 : 1, 0x0000);
  }
  const bool mainPressed = musicPressed == 1;
  gfx->fillCircle(CX, by, 22, mainPressed ? 0xFFFF : 0xEF7D);
  gfx->drawCircle(CX, by, 23, 0xFFFF);
  drawMusicControlIcons(CX, by, 1, false, musicPlaying, 0x0000);
  (void)fb;
}

static void cfChrome() {
  printCentered("N O W   P L A Y I N G", CX, 56, 1, MS_SUB);
  drawMusicMetaAlphaCentered(292, 334, 304);
  double dur = 0, el = musicElapsedNow(&dur);
  const int x0 = 104, barW = 258, py = 376;
  gfx->fillRect(x0, py, barW, 3, 0x4228);
  int fill = 0;
  if (dur > 0) {
    fill = (int)(barW * constrain((float)(el / dur), 0.0f, 1.0f));
    if (fill > 0) gfx->fillRect(x0, py, fill, 3, coverAccent);
  }
  gfx->fillCircle(x0 + fill, py + 1, 4, MS_WHITE);
  char lb[8], rb[8];
  int sec = (int)el, total = (int)dur;
  snprintf(lb, sizeof(lb), "%d:%02d", sec / 60, sec % 60);
  snprintf(rb, sizeof(rb), "%d:%02d", total / 60, total % 60);
  gfx->setTextSize(1);
  gfx->setTextColor(MS_SUB);
  gfx->setCursor(x0 - 8 - (int)strlen(lb) * 6, py - 4);
  gfx->print(lb);
  gfx->setCursor(x0 + barW + 8, py - 4);
  gfx->print(rb);
  const int by = 414;
  cfCtrlPill(by);
  cfCtrlButtons(by, gfx->getFramebuffer());
}

static void cfCaptureBand() {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  if (!cfBandBg) cfBandBg = (uint16_t *)ps_malloc((size_t)CF_BAND_W * CF_BAND_H * 2);
  if (!cfBandBg) return;
  for (int y = 0; y < CF_BAND_H; y++)
    memcpy(cfBandBg + (size_t)y * CF_BAND_W,
           fb + (size_t)(CF_BAND_Y + y) * LCD_WIDTH + CF_BAND_X,
           (size_t)CF_BAND_W * 2);
}
static void cfRestoreBand() {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !cfBandBg) return;
  for (int y = 0; y < CF_BAND_H; y++)
    memcpy(fb + (size_t)(CF_BAND_Y + y) * LCD_WIDTH + CF_BAND_X,
           cfBandBg + (size_t)y * CF_BAND_W,
           (size_t)CF_BAND_W * 2);
}

static void cfDrawFrame() {
  if (!cfBandBg) return;
  cfRestoreBand();
  cfDrawDeck(cfPhase);
  flushRect(CF_BAND_X, CF_BAND_Y, CF_BAND_W, CF_BAND_H);
}

static void drawMusicThemeCoverFlow() {
  drawMusicAmbient();
  cfChrome();
  cfCaptureBand();
  cfDrawDeck(cfPhase);
  needFlush = true;
  musicChromeReady = false;
}

static void cfSendButton(int button) {
  if (hidMusicMode && !wifi3dMode) {
    bool hidReady = hidMediaReady();
    if (!hidReady && !appleMedia.controlReady(button)) {
      musicAck = 7; musicAckUntil = millis() + 2500; musicDirty = true; return;
    }
    if (hidTapAt && millis() - hidTapAt < 120) return;
    hidTapAt = millis();
    if (hidReady) {
      if (!hidPulses.enqueue(button)) { musicAck = 8; musicAckUntil = millis() + 2500; musicDirty = true; }
    } else {
      musicAck = appleMedia.control(button) ? 11 : 10;
      musicAckUntil = millis() + 2500; musicDirty = true;
    }
    return;
  }
  if (!musicHave) return;
  pendingEvt = String("T,M,") + (button == 0 ? "P" : button == 1 ? "T" : "N") +
               ",233,414," + button;
  musicAck = 1; musicAckUntil = millis() + 2500;
  musicDirty = true;
}

static void cfStartSnap(int dir) {
  if (musicStyle != 2) return;
  if (cfSnap || cfGesture) return;
  if (dir != 1 && dir != -1) return;
  cfSnapFrom = cfPhase;
  cfSnapTo = cfSnapFrom + (float)dir;
  cfSnapAt = millis(); cfFrameAt = 0;
  cfSnap = true;
  musicDirty = true;
  Serial.printf("[CFQ] tap-snap dir=%d\n", dir);
}

static void cfSnapTick() {
  if (musicStyle != 2) {
    cfSnap = false; cfGesture = false; cfAdvanceAuto = false;
    cfPendingReady = false;
    cfPendingSlotOk[0] = cfPendingSlotOk[1] = cfPendingSlotOk[2] = false;
    cfPhase = 0.0f;
    cfReleaseResident();
    return;
  }
  unsigned long now = millis();
  if (now - cfFrameAt < 34) return;
  cfFrameAt = now;
  float t = (now - cfSnapAt) / 315.0f;
  if (t >= 1.0f) t = 1.0f;
  const float e = 1.0f - (1.0f - t) * (1.0f - t) * (1.0f - t);
  cfPhase = cfSnapFrom + (cfSnapTo - cfSnapFrom) * e;
  if (t < 1.0f) { cfDrawFrame(); return; }
  cfSnap = false;
  const int dir = cfSnapTo > 0.5f ? 1 : (cfSnapTo < -0.5f ? -1 : 0);
  cfPhase = 0.0f;
  if (cfAdvanceAuto) {
    if (cfPendingReady) {
      // 仅主封面先行到达时（未含 slot 0），先把旧主封留到左槽 slot 0
      if (!cfPendingSlotOk[0] && cfPendingSlotOk[1] && cfSlotOk[1] && cfCovers[1]) {
        if (!cfCovers[0]) cfCovers[0] = (uint16_t *)ps_malloc(CFQ_RAW);
        if (cfCovers[0]) { memcpy(cfCovers[0], cfCovers[1], CFQ_RAW); cfSlotOk[0] = true; }
      }
      for (int s = 0; s < CFQ_SLOTS; s++) {
        if (cfPendingSlotOk[s] && cfPending[s]) {
          uint16_t *tmp = cfCovers[s];
          cfCovers[s] = cfPending[s];
          cfPending[s] = tmp;
          cfSlotOk[s] = true;
        }
        cfPendingSlotOk[s] = false;
      }
      cfPendingReady = false;
      cfShift = 0;
    } else if (dir) {
      // musicA.244：新封面尚未通过蓝牙传完时停留在刚滑入卡片，绝不瞬间弹回旧封面
      cfShift += dir;
    }
    cfAdvanceAuto = false;
    musicBgDirty = true;
    musicDirty = true;
    return;
  }
  if (dir) {
    cfShift += dir;
    cfSendButton(dir > 0 ? 2 : 0);
    cfSelfAdvance = true; cfSelfAdvanceAt = millis();
  }
  musicDirty = true;
}

// 判断点按是否命中「切入/退出 3 行歌词」大热区（坐标已校正为画布系）
static bool musicHitLyricToggle(int x, int y) {
  if (musicStyle == 3) return false;                    // 样式 3 常驻歌词页，不叠浮层
  if (musicLyricOverlay) return y >= 326;               // 歌词页底部大热区一键回播放器
  if (musicStyle == 0) {
    // 样式 0 经典黑胶：整个下半歌名/歌手/时间区（y>=288）一键切歌词，无需寻找小胶囊！
    return y >= 288;
  }
  if (musicStyle == 1) {
    // 样式 1 悬浮唱片：中部歌名/歌手/歌词带（y=244..354）一键切歌词
    return y >= 244 && y < 354;
  }
  if (musicStyle == 2) {
    // 样式 2 封面流：卡带下方歌名/歌手带（y=286..370）一键切歌词
    return y >= 286 && y < 370;
  }
  return false;
}

// 按当前样式/歌词态命中 prev/play/next（0/1/2）；未命中 -1
static int musicButtonAtStyle(int x, int y) {
  if (musicLyricOverlay && musicStyle != 3) {
    if (y >= 326) return -1;                            // 留给退出歌词浮层
    if (y >= 110) {
      if (x < 78) return 0;
      if (x > 388) return 2;
      return 1;                                         // 中央轻点播/停
    }
    return -1;
  }
  if (musicStyle == 0) {
    // 左右对称磨砂圆键（扩大命中半径至 44px 防误触）
    if ((x - 62) * (x - 62) + (y - 248) * (y - 248) <= 44 * 44) return 0;
    if ((x - 404) * (x - 404) + (y - 248) * (y - 248) <= 44 * 44) return 2;
    // 唱片上半区轻点即播/停（底部 y>=288 归歌词切换）
    if (y < 288 && (x - CX) * (x - CX) + (y - M0_VINYL_CY) * (y - M0_VINYL_CY) <= (M0_VINYL_R + 12) * (M0_VINYL_R + 12)) return 1;
    return -1;
  }
  if (musicStyle == 1) {
    // 底部胶囊三键
    if (y >= 354) {
      if (x < CX - 36) return 0;
      if (x > CX + 36) return 2;
      return 1;
    }
    // 悬浮封面圆盘轻点播/停
    if ((x - CX) * (x - CX) + (y - M1_DISC_CY) * (y - M1_DISC_CY) <= (M1_DISC_R + 12) * (M1_DISC_R + 12)) return 1;
    return -1;
  }
  if (musicStyle == 2) {
    const int by = 414;
    if ((x - CX) * (x - CX) + (y - by) * (y - by) <= 28 * 28) return 1;
    if (musicAbs(x - (CX - 64)) <= 30 && musicAbs(y - by) <= 30) return 0;
    if (musicAbs(x - (CX + 64)) <= 30 && musicAbs(y - by) <= 30) return 2;
    if (y >= CF_HOT_Y0 && y <= CF_HOT_Y1) {
      if (x >= CF_BAND_X && x < CX - 86) return 0;
      if (x <= CF_BAND_X + CF_BAND_W && x > CX + 86) return 2;
      if (musicAbs(x - CX) <= 84) return 1;
    }
    return -1;
  }
  // 样式 3：沉浸歌词底部三键 + 中央播/停
  if (y >= 344) {
    if (x < CX - 42) return 0;
    if (x > CX + 42) return 2;
    return 1;
  }
  if (y >= 112 && y < 344) return 1;
  return -1;
}
