#pragma once
// 右侧信号灯读秒浮窗（同步安卓 Wi-Fi 3D 毛玻璃视觉，适用于 BLE 下全部 18 种样式，含样式 16/17）。
// - 单灯（如 iOS 腾讯读秒 / 单方向路口）：右侧半透明毛玻璃圆环发光徽章 + 顶部小方向箭头 + 居中大号数字
// - 多灯（≥2 路或预览）：右侧一体化毛玻璃竖排卡片（左/直/右，无冗余英文标签）
// - 路口放大图浮窗显示时自动隐藏避让

static void tlFillRoundRectAlpha(int x0, int y0, int w, int h, int r, uint16_t col, uint8_t alpha) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || w <= 0 || h <= 0) return;
  if (r > w / 2) r = w / 2;
  if (r > h / 2) r = h / 2;
  const int r2 = r * r;
  for (int dy = 0; dy < h; dy++) {
    const int y = y0 + dy;
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    int inset = 0;
    if (dy < r) {
      int ry = r - 1 - dy;
      inset = r - (int)sqrtf((float)(r2 - ry * ry));
    } else if (dy >= h - r) {
      int ry = dy - (h - r);
      inset = r - (int)sqrtf((float)(r2 - ry * ry));
    }
    const int xa = max(0, x0 + inset);
    const int xb = min(LCD_WIDTH - 1, x0 + w - 1 - inset);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++) row[x] = blend565(row[x], col, alpha);
  }
}

static void tlFillCircleAlpha(int cx, int cy, int r, uint16_t col, uint8_t alpha) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || r <= 0) return;
  const int r2 = r * r;
  for (int dy = -r; dy <= r; dy++) {
    const int y = cy + dy;
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    const int hw = (int)sqrtf((float)(r2 - dy * dy));
    const int xa = max(0, cx - hw);
    const int xb = min(LCD_WIDTH - 1, cx + hw);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++) row[x] = blend565(row[x], col, alpha);
  }
}

static void tlDrawRingAlpha(int cx, int cy, int rOut, int rIn, uint16_t col, uint8_t alpha) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || rOut <= rIn) return;
  const int o2 = rOut * rOut, i2 = rIn * rIn;
  for (int dy = -rOut; dy <= rOut; dy++) {
    const int y = cy + dy;
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    const int dy2 = dy * dy;
    const int hw = (int)sqrtf((float)(o2 - dy2));
    const int xa = max(0, cx - hw);
    const int xb = min(LCD_WIDTH - 1, cx + hw);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++) {
      const int d2 = (x - cx) * (x - cx) + dy2;
      if (d2 >= i2 && d2 <= o2) row[x] = blend565(row[x], col, alpha);
    }
  }
}

static uint16_t tlPhaseColor(int status) {
  if (status == 1)  return 0xFA27;  // Vivid Red (#FF453A)
  if (status == 4)  return 0x368B;  // Vivid Green (#30D158)
  if (status == -1) return 0xFEA1;  // Vivid Yellow (#FFD60A)
  return 0x6BF1;                    // Muted slate-grey
}

static void tlDrawDirArrow(int slot, int cx, int cy, uint16_t col) {
  if (slot == 1) { // Straight
    gfx->fillRect(cx - 2, cy - 3, 4, 12, col);
    gfx->fillTriangle(cx, cy - 10, cx - 7, cy - 1, cx + 7, cy - 1, col);
  } else if (slot == 0) { // Left
    gfx->fillRect(cx + 2, cy - 2, 4, 11, col);
    gfx->fillRect(cx - 4, cy - 5, 10, 4, col);
    gfx->fillTriangle(cx - 10, cy - 3, cx - 2, cy - 9, cx - 2, cy + 3, col);
  } else if (slot == 2) { // Right
    gfx->fillRect(cx - 6, cy - 2, 4, 11, col);
    gfx->fillRect(cx - 6, cy - 5, 10, 4, col);
    gfx->fillTriangle(cx + 10, cy - 3, cx + 2, cy - 9, cx + 2, cy + 3, col);
  } else {
    gfx->fillCircle(cx, cy, 5, col);
  }
}

void drawTrafficLightLab(uint32_t now) {
  // 路口放大图浮窗显示时自动隐藏避让
  if (crossReady()) return;

  const bool preview = trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil - now) > 0;
  int activeSlots[4];
  int activeCount = 0;
  for (int i = 0; i < 4; ++i) {
    const TrafficLightPhase &p = trafficLightLab.phases[i];
    if (!preview && p.valid(now) && (p.status == 1 || p.status == 4 || p.status == -1)) {
      activeSlots[activeCount++] = i;
    }
  }

  const uint16_t glassBg = nightOn ? 0x10E4 : 0x1966;      // 深海毛玻璃底
  const uint16_t glassEdge = nightOn ? 0x65B9 : 0x9F1E;    // 冰蓝玻璃描边
  uint32_t signature = preview ? 0xFFFF : 0;

  // ---- 模式 A：单灯读秒 → 毛玻璃发光圆环徽章（对齐安卓 Wi-Fi 3D）----
  if (!preview && activeCount == 1) {
    const int s = activeSlots[0];
    const TrafficLightPhase &p = trafficLightLab.phases[s];
    const unsigned sec = p.seconds(now);
    const uint16_t col = tlPhaseColor(p.status);
    const int bx = 398, by = 238, br = 31;

    tlFillCircleAlpha(bx, by, br + 5, col, 64);            // 柔和外光晕
    tlFillCircleAlpha(bx, by, br, glassBg, 212);           // 半透明毛玻璃内芯
    tlDrawRingAlpha(bx, by, br + 1, br - 3, col, 245);     // 3px 亮色信号环

    // 顶部迷你方向指示
    if (s == 0)      gfx->fillTriangle(bx - 7, by - 17, bx + 1, by - 22, bx + 1, by - 12, col);
    else if (s == 2) gfx->fillTriangle(bx + 7, by - 17, bx - 1, by - 22, bx - 1, by - 12, col);
    else             gfx->fillTriangle(bx, by - 23, bx - 5, by - 15, bx + 5, by - 15, col);

    String numStr = sec > 0 ? String(sec) : String("--");
    printCentered(numStr, bx, by - 8, sec >= 100 ? 2 : 3, C_WHITE);

    signature = 100000u + (uint32_t)(s * 10000 + (p.status + 2) * 1000 + sec);
  } else {
    // ---- 模式 B：多灯读秒 / 预览 → 一体化毛玻璃竖排圆角卡片（对齐安卓 Wi-Fi 3D）----
    const bool other = !preview && trafficLightLab.phases[3].valid(now);
    const int rows = other ? 4 : 3;
    const int rowH = 36, padV = 8, cardW = 84;
    const int cardH = rows * rowH + padV * 2;
    const int x = 426 - cardW;
    const int y = 242 - cardH / 2;

    tlFillRoundRectAlpha(x, y, cardW, cardH, 16, glassBg, 210);
    gfx->drawRoundRect(x, y, cardW, cardH, 16, glassEdge);

    for (int i = 0; i < rows; ++i) {
      const TrafficLightPhase &p = trafficLightLab.phases[i];
      const bool present = !preview && p.valid(now);
      const bool known = present && (p.status == 1 || p.status == 4 || p.status == -1);
      const int previewSt = (i == 0) ? 1 : (i == 1 ? 4 : -1);
      const unsigned previewSec = (i == 0) ? 24 : (i == 1 ? 14 : 3);
      const int effSt = preview ? previewSt : (known ? p.status : 0);
      const unsigned sec = preview ? previewSec : (present ? p.seconds(now) : 0);
      const uint16_t col = tlPhaseColor(effSt);
      const int ry = y + padV + i * rowH + rowH / 2;

      tlDrawDirArrow(i, x + 22, ry, col);
      if ((preview || known) && sec > 0) {
        printCentered(String(sec), x + 58, ry - 10, sec >= 100 ? 2 : 3, col);
      } else {
        gfx->fillCircle(x + 58, ry, 3, 0x6BF1);
      }
      signature = signature * 31 + (present ? ((p.status + 2) * 1000 + sec) : 0);
    }
  }

  static uint32_t previous = 0;
  if (signature != previous) {
    Serial.printf("TL GLASS DRAW mode=%s count=%d L=%u S=%u R=%u\n",
      (!preview && activeCount == 1) ? "single-ring" : "multi-card",
      activeCount,
      trafficLightLab.phases[0].seconds(now),
      trafficLightLab.phases[1].seconds(now),
      trafficLightLab.phases[2].seconds(now));
    previous = signature;
  }
  needFlush = true;
}
