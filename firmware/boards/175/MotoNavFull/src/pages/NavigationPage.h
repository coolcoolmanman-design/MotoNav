#pragma once
// 进度环动画和导航页面。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// musicA.246：小地图精简至 7 款核心样式，已移除下线的大字转向/矢量简图/昼夜通透独立 HUD 释放大量 Flash。
#include "../../TurnRingMotion.h"
TurnRingMotion turnRingMotion;
uint32_t ringAnimationDrawAt = 0;

void updateRingTarget() {
  bool hasRing = (navDir != "S") && navDist <= STAGE_FAR_M;
  float target = hasRing ? (float)(STAGE_FAR_M - navDist) / STAGE_FAR_M : 0;
  const uint32_t now = millis();
  turnRingMotion.update(ringShown, target, navDir != ringDir || !ringActive || !hasRing, now);
  ringShown = turnRingMotion.value(now);
  ringTarget = target;
  ringActive = hasRing;
  ringDir = navDir;
}

void animateRing() {
  if (!inNav || !ringActive || staleShown || rerouteAt) return;
  const uint32_t now = millis();
  if (now - ringAnimationDrawAt < 33) return;
  ringAnimationDrawAt = now;
  const float next = turnRingMotion.value(now);
  if (next == ringShown) return;
  ringShown = next;
  navDirty = true;
}

// ================= 样式16「晨昏双景(原昼夜通透)」（id 16）：musicA.150/248 完整复刻专属毛玻璃 HUD =================
#define DN_HUD_CX (CX + 5)

static void dnGradDisc(float cx, float cy, float r, uint16_t colTop, uint16_t colBot, int alpha) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || r <= 0) return;
  int x0 = max(0, (int)floorf(cx - r - 1)), x1 = min(LCD_WIDTH - 1, (int)ceilf(cx + r + 1));
  int y0 = max(0, (int)floorf(cy - r - 1)), y1 = min(LCD_HEIGHT - 1, (int)ceilf(cy + r + 1));
  const float d = 2.0f * r;
  for (int y = y0; y <= y1; y++) {
    const float dy = y + 0.5f - cy;
    const float ady = fabsf(dy);
    if (ady > r) continue;
    float t = (dy + r) / d; if (t < 0) t = 0; else if (t > 1) t = 1;
    const uint16_t col = smMix(colTop, colBot, (int)(t * 255.0f + 0.5f));
    const int halfW = (int)(sqrtf(r * r - ady * ady) + 0.5f);
    int xa = max(x0, (int)ceilf(cx - halfW)), xb = min(x1, (int)floorf(cx + halfW));
    if (xb < xa) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++) row[x] = blend565(row[x], col, alpha);
  }
}

static void dnGradPill(int x0, int y0, int w, int h, int rad, uint16_t colTop, uint16_t colBot, int alpha) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || w <= 0 || h <= 0) return;
  if (rad > h / 2) rad = h / 2;
  if (rad > w / 2) rad = w / 2;
  for (int y = 0; y < h; y++) {
    float t = (y + 0.5f) / h; if (t < 0) t = 0; else if (t > 1) t = 1;
    const uint16_t col = smMix(colTop, colBot, (int)(t * 255.0f + 0.5f));
    int ins = 0;
    if (y < rad)           { int d2 = rad - 1 - y; ins = rad - (int)(sqrtf((float)(rad * rad - d2 * d2)) + 0.5f); }
    else if (y >= h - rad) { int d2 = y - (h - rad); ins = rad - (int)(sqrtf((float)(rad * rad - d2 * d2)) + 0.5f); }
    if (ins < 0) ins = 0;
    const int ry = y0 + y; if (ry < 0 || ry >= LCD_HEIGHT) continue;
    uint16_t *row = fb + (size_t)ry * LCD_WIDTH;
    for (int x = x0 + ins; x < x0 + w - ins; x++) {
      if (x < 0 || x >= LCD_WIDTH) continue;
      row[x] = blend565(row[x], col, alpha);
    }
  }
}

static void dnGlassPill(int x0, int y0, int w, int h, int r, uint16_t col, int a) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || w <= 0 || h <= 0) return;
  if (r > h / 2) r = h / 2;
  if (r > w / 2) r = w / 2;
  for (int y = 0; y < h; y++) {
    int ins = 0;
    if (y < r)            { int dy = r - 1 - y; ins = r - (int)(sqrtf((float)(r * r - dy * dy)) + 0.5f); }
    else if (y >= h - r)  { int dy = y - (h - r); ins = r - (int)(sqrtf((float)(r * r - dy * dy)) + 0.5f); }
    if (ins < 0) ins = 0;
    const int ry = y0 + y;
    if (ry < 0 || ry >= LCD_HEIGHT) continue;
    uint16_t *row = fb + (size_t)ry * LCD_WIDTH;
    for (int x = x0 + ins; x < x0 + w - ins; x++) {
      if (x < 0 || x >= LCD_WIDTH) continue;
      row[x] = blend565(row[x], col, a);
    }
  }
}

static int dnGlassEtaMin() {
  if (tripEta <= 0) return -1;
  int Y, Mo, D, H, Mi, Se;
  clkNow(Y, Mo, D, H, Mi, Se);
  int emin = ((tripEta / 100) * 60 + (tripEta % 100)) - (H * 60 + Mi);
  if (emin < 0) emin += 1440;
  return emin;
}

static void ringBandFaded(float a0, float a1, float rIn, float rOut, uint16_t c, int alpha) {
  if (a1 <= a0 || alpha <= 0) return;
  const float HIDE = 20.0f, FADE = 38.0f;
  static const float win[4][2] = {{-180.0f, -FADE}, {-FADE, -HIDE}, {HIDE, FADE}, {FADE, 180.0f}};
  for (int w = 0; w < 4; w++) {
    float s0 = a0 > win[w][0] ? a0 : win[w][0];
    float s1 = a1 < win[w][1] ? a1 : win[w][1];
    if (s1 <= s0) continue;
    if (w == 1 || w == 2) {
      for (float x = s0; x < s1; x += 4.0f) {
        float x2 = x + 4.0f; if (x2 > s1) x2 = s1;
        const float k = (fabsf((x + x2) * 0.5f) - HIDE) / (FADE - HIDE);
        const int a = (int)(alpha * (k < 0 ? 0 : (k > 1 ? 1 : k)));
        if (a > 6) arcBand(x, x2, rIn, rOut, c, a);
      }
    } else {
      arcBand(s0, s1, rIn, rOut, c, alpha);
    }
  }
}

static void dnGlassCountRing() {
  const float R = 216.5f, rIn = R - 2.5f, rOut = R + 2.5f;
  const float sIn = R - 2.0f, sOut = R + 2.0f;
  const float A0 = -140.0f, SPAN = 280.0f;
  const uint16_t cBar = festActive() ? festPal().accent : (uint16_t)0x973F;
  ringBandFaded(A0, A0 + SPAN, sIn, sOut, 0x0000, 150);
  float p = ringActive ? ringShown : 0.0f;
  if (p < 0) p = 0; if (p > 1) p = 1;
  const float ah = A0 + SPAN * p;
  ringBandFaded(A0, ah, rIn, rOut, cBar, 255);
  const float ad = ah * PI / 180.0f;
  float dr = 4.5f;
  if (navDist > 0 && navDist <= 120)
    dr = 4.5f + 1.8f * (0.5f + 0.5f * sinf((float)(millis() % 900) * (2 * PI / 900.0f)));
  aaDisc(CX + R * sinf(ad), CX - R * cosf(ad), dr, festActive() ? festPal().ink : (uint16_t)0xEA90);
}

static void dnGlassSpeedBadge(uint16_t ink, uint16_t sub, bool over, int ccx, int ccy) {
  if (festActive()) {
    aaDisc(ccx, ccy, 33.5f, festPal().accent);
    dnGradDisc(ccx, ccy, 30.5f, festPal().plate, festPal().plate2, 235);
  } else {
    aaDisc(ccx, ccy, 33.5f, nightOn ? 0xF79E : 0xC618);
    dnGradDisc(ccx, ccy, 30.5f, nightOn ? 0x2B58 : 0x3BEE, nightOn ? 0x0C67 : 0x12CB, 215);
  }
  const String spd = String(max(0, speedKmh));
  drawGlyphShadowS(SM_SLOT_SPEED, GA_B, spd, ccx, ccy - 22, GA_CENTER, 1, 3, 3, 170);
  drawGlyphText(GA_B, spd, ccx, ccy - 22, over ? 0xF9C5 : ink, GA_CENTER);
  drawGlyphText(GA_F, "km/h", ccx, ccy + 5, sub, GA_CENTER);
}

static void dnGlassRightBadges(int bx) {
  if (festActive()) {
    aaDisc(bx, 228, 28.0f, festPal().accent);
    dnGradDisc(bx, 228, 25.5f, festPal().plate, festPal().plate2, 255);
  } else {
    aaDisc(bx, 228, 28.0f, 0xDBD0);
    dnGradDisc(bx, 228, 25.5f, 0x4862, 0x2821, 255);
  }
  if (hasCam && camDist > 0) {
    if (camDist >= 1000) {
      drawGlyphText(GA_F, String(camDist / 1000.0, 1), bx, 213, 0xFFFF, GA_CENTER);
      drawGlyphText(GA_F, "km", bx, 233, 0xEF9D, GA_CENTER);
    } else {
      drawGlyphText(GA_B, String(camDist), bx, 212, 0xFFFF, GA_CENTER);
      drawGlyphText(GA_F, "m", bx, 233, 0xEF9D, GA_CENTER);
    }
  } else {
    drawGlyphText(GA_F, "--", bx, 216, 0xEF9D, GA_CENTER);
  }
  if (hasCam && camLimit > 0) {
    aaDisc(380, 298, 22.5f, 0xD227);
    aaDisc(380, 298, 19.5f, 0xFFFF);
    drawGlyphText(GA_B, String(camLimit), 380, 288, 0x0000, GA_CENTER);
  }
}

static void dnGlassCompass(float hdg) {
  const float cx = 92, cy = 296;
  aaDisc(cx, cy, 17.0f, festActive() ? festPal().accent : (uint16_t)0xC618);
  aaDisc(cx, cy, 15.5f, festActive() ? festPal().plate : (uint16_t)0x1165);
  const float a = hdg * PI / 180.0f;
  const float nx = -sinf(a), ny = -cosf(a), px = -ny, py = nx;
  const float L = 10.5f, Wd = 3.0f, T = 8.5f;
  gfx->fillTriangle(cx + nx * L, cy + ny * L, cx + px * Wd, cy + py * Wd, cx - px * Wd, cy - py * Wd, 0xD227);
  gfx->fillTriangle(cx - nx * T, cy - ny * T, cx + px * Wd, cy + py * Wd, cx - px * Wd, cy - py * Wd, 0xEF9D);
  gfx->fillCircle(rnd(cx), rnd(cy), 2, 0xEF9D);
  dnGlassPill(rnd(cx) - 12, 313, 24, 16, 8, festActive() ? festPal().plate : (uint16_t)0x0988, 230);
  gfx->setTextSize(1);
  gfx->setTextColor(0xFFFF);
  gfx->setCursor(rnd(cx) - 3, 317);
  gfx->print("N");
}

static String dnGlassFooterText() {
  int emin = dnGlassEtaMin();
  String s;
  if (emin >= 0 && tripRemainM > 0) s = String(emin) + "# * " + distText(tripRemainM);
  else if (tripRemainM > 0)         s = distText(tripRemainM);
  else                              s = "--";
  return gaAscii(s);
}

static void dnGlassFooter(uint16_t ink) {
  String t = dnGlassFooterText();
  if (festActive()) {
    dnGlassPill(CX - 92, 391, 184, 34, 17, festPal().accent, 255);
    dnGradPill(CX - 90, 393, 180, 30, 15, festPal().plate, festPal().plate2, 245);
    aaDisc(CX - 78, 408, 3.0f, festPal().accent);
    aaDisc(CX + 78, 408, 3.0f, festPal().accent);
  } else {
    dnGlassPill(CX - 91, 392, 182, 32, 16, 0x4A52, 90);
    dnGradPill(CX - 90, 393, 180, 30, 15, nightOn ? 0x0145 : 0x01C8, nightOn ? 0x00C3 : 0x0166, 225);
  }
  drawGlyphShadowS(GA_SM_TIME, GA_F, t, CX, 399, GA_CENTER, 1, 2, 2, 120);
  drawGlyphText(GA_F, t, CX, 399, ink, GA_CENTER);
}

static void dnGlassBattery(uint16_t ink) {
  if (batPct < 0) return;
  const int bw = 46, bh = 24;
  const int x0 = CX - bw / 2, y0 = 428;
  uint16_t edge = 0x965A, numc = ink;
  if (batChg) { edge = 0x571F; numc = 0x07FF; }
  else if (batPct < 20) { edge = 0xFD07; numc = 0xFD47; }
  if (festActive() && !batChg && batPct >= 20) edge = festPal().accent;
  dnGlassPill(x0 - 2, y0 - 2, bw + 4, bh + 4, 9, edge, 200);
  dnGradPill(x0, y0, bw, bh, 7, festActive() ? festPal().plate : (nightOn ? 0x00E5 : 0x0167),
                                 festActive() ? festPal().plate2 : (nightOn ? 0x0041 : 0x00C2), 235);
  dnGlassPill(x0 + bw + 2, y0 + bh / 2 - 4, 3, 8, 1, edge, 200);
  const String t = String(batPct);
  drawGlyphShadowS(GA_SM_BAT, GA_F, t, CX, y0 + 3, GA_CENTER, 1, 2, 2, 130);
  drawGlyphText(GA_F, t, CX, y0 + 3, numc, GA_CENTER);
}

static void dnGlassLanes(float cx, float y0, float cell, float h) {
  if (laneN <= 0) return;
  if (!laneCol) {
    laneCol = (uint16_t *)ps_malloc(LANE_BUF_W * LANE_BUF_H * 2);
    if (!laneCol) laneCol = (uint16_t *)malloc(LANE_BUF_W * LANE_BUF_H * 2);
    laneA = (uint8_t *)ps_malloc(LANE_BUF_W * LANE_BUF_H);
    if (!laneA) laneA = (uint8_t *)malloc(LANE_BUF_W * LANE_BUF_H);
    if (!laneCol || !laneA) return;
  }
  float lw = fminf(cell, 212.0f / laneN);
  float totalW = lw * laneN;
  float x0 = cx - totalW / 2;

  laneGlassCapsule(rnd(x0 - 7), (int)y0 - 5, rnd(totalW + 14), (int)h + 10, 13,
                   nightOn ? 0x0883 : 0x08A4, nightOn ? 228 : 216,
                   nightOn ? 0xA6BF : 0xFFFF, nightOn ? 85 : 105);

  for (int i = 1; i < laneN; i++) {
    if (laneFr[i - 1] != 0xF || laneFr[i] != 0xF) continue;
    laneDashedDivider(rnd(x0 + lw * i), (int)y0 + 5, (int)(y0 + h) - 5, 0xCEFE, 72);
  }

  for (int i = 0; i < laneN; i++)
    if (laneFr[i] != 0xF) {
      const int px = rnd(x0 + lw * i + 2), py = (int)y0, pw = rnd(lw - 4), ph = (int)h;
      const uint16_t topC  = festActive() ? festPal().plate  : (nightOn ? 0x0CEE : 0x15B0);
      const uint16_t botC  = festActive() ? festPal().plate2 : (nightOn ? 0x0B6A : 0x0BEB);
      const uint16_t edgeC = festActive() ? festPal().accent : (uint16_t)0xA79A;
      laneGradPlate(px, py, pw, ph, 9, topC, botC, 255, edgeC, festActive() ? 220 : 145);
    }

  primN = 0; recIcon = true;
  const uint16_t comboDim = festActive() ? 0xDEFB : 0x7ED6;
  for (int i = 0; i < laneN; i++) {
    float lx = x0 + lw * (i + 0.5f);
    bool rec = laneFr[i] != 0xF;
    if (!rec || laneBg[i] != laneFr[i])
      drawLaneGlyph(lx, y0 + 7, 28, laneFlags(laneBg[i]), rec ? comboDim : 0xDF3E);
    if (rec) drawLaneGlyph(lx, y0 + 7, 28, laneFlags(laneFr[i]), 0xFFFF);
  }
  recIcon = false;
  uint32_t hs = 2166136261u;
  const uint8_t *bytes = (const uint8_t *)prims;
  for (size_t i = 0; i < sizeof(Prim) * primN; i++) { hs ^= bytes[i]; hs *= 16777619u; }
  hs ^= primN * 7919u;
  if (hs != laneHash) { laneRender(); laneHash = hs; }
  primN = 0;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  for (int y = 0; y < laneBH; y++) {
    uint16_t *dst = fb + (size_t)(laneBY + y) * LCD_WIDTH + laneBX;
    const uint16_t *sc = laneCol + y * LANE_BUF_W;
    const uint8_t *sa = laneA + y * LANE_BUF_W;
    for (int x = 0; x < laneBW; x++) {
      uint8_t a = sa[x];
      if (!a) continue;
      dst[x] = a == 255 ? sc[x] : blend565(dst[x], sc[x], a);
    }
  }
}

#define HUDT_MARK(i) do { uint32_t _hn = micros(); hudTAcc[i] += (uint32_t)(_hn - _hudTk); _hudTk = _hn; } while (0)
static void drawDayNightGlassHud() {
  uint32_t _hudTk = micros();
  hudTFrames++;
  const uint16_t ink = festActive() ? festPal().ink : (uint16_t)0xFFFF;
  const uint16_t sub = festActive() ? festPal().sub : (nightOn ? (uint16_t)0xC618 : (uint16_t)0xEF9D);
  const bool over = hasCam && camLimit > 0 && speedKmh > camLimit;
  const bool cross = crossReady();

  int yy, mm, dd, hh, mi, ss;
  clkNow(yy, mm, dd, hh, mi, ss);
  char timeBuf[8];
  snprintf(timeBuf, sizeof(timeBuf), "%02d:%02d", hh, mi);
  const String ts = String(timeBuf);

  String d = distText(navDist), num = d, unit = "";
  if (d.endsWith("km"))      { num = d.substring(0, d.length() - 2); unit = "km"; }
  else if (d.endsWith("m"))  { num = d.substring(0, d.length() - 1); unit = "m"; }

  if (cross) {
    if (festActive()) {
      dnGlassPill(118, 38, 230, 58, 20, festPal().accent, 255);
      dnGradPill(120, 40, 226, 54, 18, festPal().plate, festPal().plate2, 245);
    }
    drawGlyphShadowS(GA_SM_TIME, GA_M, ts, DN_HUD_CX, 12, GA_CENTER, 1, 2, 2, 120);
    drawGlyphText(GA_M, ts, DN_HUD_CX, 12, ink, GA_CENTER);
    const int aw = 46, nw = gaWidth(GA_A, num), uw = gaWidth(GA_F, unit);
    const int total = aw + 8 + nw + 4 + uw;
    const int gx0 = DN_HUD_CX - total / 2;
    drawGlassArrowAt(navDir, ink, gx0 + aw / 2, 46, 90, 46, 3, 130);
    const int nx0 = gx0 + aw + 8;
    drawGlyphShadowS(GA_SM_NUM, GA_A, num, nx0, 56, GA_LEFT, 1, 2, 2, 140);
    drawGlyphText(GA_A, num, nx0, 56, ink, GA_LEFT);
    drawGlyphText(GA_F, unit, nx0 + nw + 4, 64, sub, GA_LEFT);
    dnGlassSpeedBadge(ink, sub, over, 62, 256);
    dnGlassRightBadges(402);
  } else {
    const bool tlTake = tlTakeoverActive();
    if (festActive() && !tlTake) {
      dnGlassPill(102, 56, 272, 108, 26, festPal().accent, 255);
      dnGradPill(104, 58, 268, 104, 24, festPal().plate, festPal().plate2, 242);
      if (atmoMarker == 7) {
        for (int i = 0; i < 9; i++) aaDisc(126 + i * 28, 58, 7.0f, 0xFFFF);
      } else {
        for (int i = 0; i < 7; i++) aaDisc(140 + i * 33, 66, 2.6f, festPal().accent);
      }
    }
    drawGlyphShadowS(GA_SM_TIME, GA_M, ts, DN_HUD_CX, 33, GA_CENTER, 1, 3, 3, 165);
    drawGlyphText(GA_M, ts, DN_HUD_CX, 33, ink, GA_CENTER);
    HUDT_MARK(0);

    if (tlTake) {
      drawGlassArrowAt(navDir, ink, 384, 78, 122, 40, 3, 130);
      const int dw = gaWidth(GA_A, num) + 3 + gaWidth(GA_F, unit);
      drawGlyphShadowS(GA_SM_NUM, GA_A, num, 384 - dw / 2, 128, GA_LEFT, 1, 2, 2, 140);
      drawGlyphText(GA_A, num, 384 - dw / 2, 128, ink, GA_LEFT);
      drawGlyphText(GA_F, unit, 384 - dw / 2 + gaWidth(GA_A, num) + 3, 134, sub, GA_LEFT);
      HUDT_MARK(1); HUDT_MARK(2); HUDT_MARK(3);
    } else {
      const int nx = 207, ny = 71;
      int nw = gaWidth(GA_X, num);
      if (nw > 4 * 41 + 20) nw = 4 * 41 + 20;
      drawGlyphShadowS(GA_SM_NUM, GA_X, num, nx, ny, GA_LEFT, 2, 5, 3, 185);
      HUDT_MARK(1);
      const int ux = nx + nw + 6, uy = 160 - 33;
      drawGlyphShadowS(GA_SM_UNIT, GA_S, unit, ux, uy, GA_LEFT, 1, 3, 2, 120);
      drawGlyphText(GA_S, unit, ux, uy, sub, GA_LEFT);
      drawGlyphText(GA_X, num, nx, ny, ink, GA_LEFT);
      HUDT_MARK(2);

      drawGlassArrowAt(navDir, ink, 156, 65.5f, 160.5f, 82, 4, 150);
      HUDT_MARK(3);
    }

    dnGlassSpeedBadge(ink, sub, over, 76, 222);
    HUDT_MARK(4);
    dnGlassRightBadges(395);
    HUDT_MARK(5);
  }

  dnGlassFooter(ink);
  dnGlassBattery(ink);
  if (imgs[0].show && imgs[0].showW) drawTextImgGlass(0, 364 - imgs[0].showH / 2, ink, 2, 3, 170, DN_HUD_CX);
  HUDT_MARK(6);
  dnGlassCompass(viewHdg);

  if (!cross && laneN > 0) dnGlassLanes(240.5f, 168, 41, 42);
  HUDT_MARK(7);

  dnGlassCountRing();
  HUDT_MARK(8);
  needFlush = true;
}

// 按当前全部状态画一整帧导航画面
void drawNavFrame() {
  onWaitScreen = false;                                 // v3.6 离开首页，猫猫不再动
  if (mapModeActive()) {
    drawMapFrame();
    if (isGlassStyle() && !(cycActive() && cycPage == 2)) drawDayNightGlassHud();
    return;
  }      // v2.0 小地图
  viewInit = false;
  if (cruiseOn) {                                       // v4.8 巡航但还没有地图：只显示车速和测速
    gfx->fillScreen(C_BLACK);
    bool over = hasCam && camLimit > 0 && speedKmh > camLimit;
    if (over) fillRingBand(0, 1, 228, 233, C_RED);
    drawStatus();
    drawSpeedBlock(over);
    printCentered("CRUISE", CX, 300, 4, C_CYAN);
    needFlush = true;
    return;
  }
  gfx->fillScreen(C_BLACK);
  bool isS = (navDir == "S");
  bool isFar = !isS && navDist > STAGE_FAR_M;
  bool lanes = laneN > 0 && ringActive;                 // 与地图页一样，跟随转弯倒计时
  bool over = hasCam && camLimit > 0 && speedKmh > camLimit;
  float laneK = lanes ? 0.85f : 1.0f;
  float iconCy = lanes ? ICON_CY_LANE : ICON_CY;

  // 边缘：进度环 / 超速红边
  float tp = ringActive ? -1 : tripFrac();              // v7.4 平时外圈是行程环，转弯倒计时时让位
  if (tp >= 0) drawTripRing(tp);
  else if (!isS) drawRingTrack();
  if (ringActive) {
    bool isNear = navDist <= STAGE_NEAR_M;
    drawRingProgress(ringShown, isNear ? 14 : 10, isNear ? C_ORANGE : C_YELLOW);
  }
  if (over) fillRingBand(0, 1, 228, 233, C_RED);

  drawStatus();
  drawSpeedBlock(over);

  // 中间图标
  // v1.8.2 图标可用区域：车速下方 ~ 车道（或距离数字）上方，各留 8 像素
  float iconTop = ICON_TOP, iconBot = (lanes ? LANES_Y : DIST_Y) - 8;
  if (isFar)     drawPreview(navDir, iconCy, 0.66f * laneK, iconTop, iconBot);
  else if (isS)  drawBigIcon("S", C_WHITE, iconCy, laneK, iconTop, iconBot);
  else           drawBigIcon(navDir, navDist <= STAGE_NEAR_M ? C_ORANGE : C_WHITE, iconCy, laneK, iconTop, iconBot);

  // 车道、距离、路名、底部信息
  if (lanes) drawLanes(LANES_Y);
  printCentered(distText(navDist), CX, lanes ? DIST_Y_LANE : DIST_Y, lanes ? 6 : 7, C_WHITE);
  drawTextImg(0, lanes ? ROAD_Y_LANE : ROAD_Y, 0xDD);
  drawTextImg(1, BOTTOM_Y, 0x99);                      // v1.7.3：常驻显示
  drawNavHints(128);                                    // v5.0
  needFlush = true;
}
