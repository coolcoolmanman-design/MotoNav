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

// 徽外环形进度(musicA.255 对齐参考图):12点起顺时针为剩余弧,随读秒减少尾端逆时针回收消失。
// 底轨淡色整圈(昼夜底图上都可辨),进度弧用灯色亮版;环带 r46..50,徽白描边 r44,间隙2px。
static void tlDrawBadgeRing(int cx, int cy, int status, unsigned permille) {
  tlDrawRingAlpha(cx, cy, 50, 46, nightOn ? 0xFFFF : 0x2104, 56);   // 底轨
  if (!permille) return;
  const uint16_t col = status == 1 ? 0xFC50 : status == 4 ? 0x4E8C : 0xFEE0; // 红/绿/黄亮版
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const float sweep = (float)permille / 1000.0f * 6.2831853f;
  for (int dy = -50; dy <= 50; dy++) {
    const int y = cy + dy;
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    const int hw = (int)sqrtf((float)(2500 - dy * dy));
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int dx = -hw; dx <= hw; dx++) {
      const int d2 = dx * dx + dy * dy;
      if (d2 < 2116 || d2 > 2500) continue;              // 46^2..50^2
      float a = atan2f((float)dx, (float)-dy);           // 0=正上方,顺时针为正
      if (a < 0) a += 6.2831853f;
      if (a > sweep) continue;
      const int x = cx + dx;
      if ((unsigned)x < (unsigned)LCD_WIDTH) row[x] = col;
    }
  }
}

static uint16_t tlPhaseColor(int status) {
  if (status == 1)  return 0xFA27;  // Vivid Red (#FF453A)
  if (status == 4)  return 0x368B;  // Vivid Green (#30D158)
  if (status == -1) return 0xFEA1;  // Vivid Yellow (#FFD60A)
  return 0x6BF1;                    // Muted slate-grey
}

static void tlDrawDirArrow(int slot, int cx, int cy, uint16_t col, int dir = 0) {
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
  } else if (slot == 3 && dir == 3) { // U-turn: up, arc left, arrow down
    gfx->fillRect(cx + 3, cy - 6, 4, 15, col);
    gfx->fillRect(cx - 7, cy - 9, 14, 4, col);
    gfx->fillRect(cx - 7, cy - 9, 4, 8, col);
    gfx->fillTriangle(cx - 5, cy + 7, cx - 11, cy - 1, cx + 1, cy - 1, col);
  } else {
    gfx->fillCircle(cx, cy, 5, col);
  }
}

// ---- musicA.217 借鉴实拍：临近路口读秒大徽接管顶部 ----
// 条件：导航中 + 有有效读秒（红/绿/黄且秒数>0）+ 距转向 ≤150m（MAP_NEAR_M，与近路口放大同阈值；
// 读秒包不带路口距离，navDist 是现有最近似）。预览（#TLP,1）直接进接管版式便于目视核对。
// 语义色锁定：徽底红/绿/黄不随节日/氛围换色，大数字恒白。
static bool tlSlotActive(int i, uint32_t now) {
  const TrafficLightPhase &p = trafficLightLab.phases[i];
  return p.valid(now) && (p.status == 1 || p.status == 4 || p.status == -1) && p.seconds(now) > 0;
}
static int tlPrimarySlot(uint32_t now) {
  // 主徽优先当前转向对应的灯控方向（左转看左灯、右转看右灯、其余直行灯），无则取第一个有效方向
  int want = (navDir == "UL") ? 3
           : (navDir == "L" || navDir == "SL") ? 0
           : (navDir == "R" || navDir == "SR" || navDir == "UR") ? 2 : 1;
  if (tlSlotActive(want, now)) return want;
  for (int i = 0; i < 4; ++i) if (tlSlotActive(i, now)) return i;
  return -1;
}
bool tlTakeoverActive() {
  if (isBeelineStyle()) return false;
  const uint32_t now = millis();
  if (trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil - now) > 0) return inNav && !crossReady();
  return inNav && !crossReady() && navDist > 0 && navDist <= MAP_NEAR_M && tlPrimarySlot(now) >= 0;
}
// 叠加层签名：接管/胶囊形态 + 各方向灯态/秒数。变化时整帧重绘再叠加，
// 否则无胶囊底的大数字逐秒跳变会在旧帧上留残影（胶囊版同理一并干净）。
static uint32_t tlSignature(uint32_t now) {
  const bool preview = trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil - now) > 0;
  uint32_t sig = preview ? 0x9E3779B9u : (tlTakeoverActive() ? 0x51EDu : 0x1234u);
  for (int i = 0; i < 4; ++i) {
    const TrafficLightPhase &p = trafficLightLab.phases[i];
    sig = sig * 31 + (p.valid(now) ? (uint32_t)((p.status + 2) * 1000 + p.seconds(now)) : 0)
        + (p.distance(now) >= 0 ? (uint32_t)(p.distance(now) + 1) : 0);
  }
  return sig;
}
static uint32_t tlDrawnSignature = 0;
bool tlOverlayDirty() {
  if (!inNav || crossReady()) return false;
  const uint32_t now = millis();
  const bool any = trafficLightLab.valid(now) ||
                   (trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil - now) > 0);
  return any && tlSignature(now) != tlDrawnSignature;
}
// 大徽内白箭头（灯控方向，非转向指令）：小箭头 ×3.2 的粗笔画版
static void tlDrawDirArrowBig(int slot, int cx, int cy, uint16_t col, int dir = 0) {
  if (slot == 1) {        // 直行 ↑
    gfx->fillRect(cx - 6, cy - 8, 12, 30, col);
    gfx->fillTriangle(cx, cy - 26, cx - 19, cy - 4, cx + 19, cy - 4, col);
  } else if (slot == 0) { // 左转 ←（竖杆+横臂+左箭头）
    gfx->fillRect(cx + 6, cy - 6, 12, 28, col);
    gfx->fillRect(cx - 12, cy - 14, 30, 12, col);
    gfx->fillTriangle(cx - 27, cy - 8, cx - 6, cy - 23, cx - 6, cy + 7, col);
  } else if (slot == 2) { // 右转 →
    gfx->fillRect(cx - 18, cy - 6, 12, 28, col);
    gfx->fillRect(cx - 18, cy - 14, 30, 12, col);
    gfx->fillTriangle(cx + 27, cy - 8, cx + 6, cy - 23, cx + 6, cy + 7, col);
  } else if (slot == 3 && dir == 3) { // 掉头大箭头
    gfx->fillRect(cx + 8, cy - 16, 12, 38, col);
    gfx->fillRect(cx - 20, cy - 24, 40, 12, col);
    gfx->fillRect(cx - 20, cy - 24, 12, 22, col);
    gfx->fillTriangle(cx - 14, cy + 20, cx - 29, cy - 2, cx + 1, cy - 2, col);
  } else {
    gfx->fillCircle(cx, cy, 13, col);
  }
}
// 接管版式：84px 灯色圆徽（白描边、白箭头、徽外环形进度）+ GA_X 约 89px 粗体白数字无胶囊底，
// 其余方向缩为数字右侧小圆徽（灯色底+白秒数）。逐秒硬跳变，无动画。
static void tlDrawTakeover(uint32_t now, bool preview) {
  const bool glass = isGlassStyle();
  const int bcx = glass ? 148 : 168, bcy = glass ? 112 : 88, br = 42;
  const int slot = preview ? 0 : tlPrimarySlot(now);
  if (slot < 0) return;
  const int st = preview ? 1 : trafficLightLab.phases[slot].status;
  const unsigned sec = preview ? 24 : trafficLightLab.phases[slot].seconds(now);
  tlDrawBadgeRing(bcx, bcy, st, preview ? 750 : trafficLightLab.phases[slot].ringPermille(now));
  aaDisc(bcx, bcy, br + 2, 0xFFFF);                    // 白描边：昼间浅底上徽形不糊
  aaDisc(bcx, bcy, br, tlPhaseColor(st));              // 语义色锁定，不随节日换色
  tlDrawDirArrowBig(slot, bcx, bcy, 0xFFFF, preview ? 0 : trafficLightLab.phases[slot].dir);
  const String num = String(sec);
  const int nx = bcx + br + 14, ny = bcy - 44;         // GA_X cap 89，数字与徽同高
  drawGlyphText(GA_X, num, nx + 2, ny + 3, 0x2104, GA_LEFT);   // 深影保昼间可读
  drawGlyphText(GA_X, num, nx, ny, 0xFFFF, GA_LEFT);
  // 次方向小徽（预览固定绿直行 14 / 黄右转 3）
  int mini = 0;
  for (int i = 0; i < 4 && mini < 2; ++i) {
    int s, sSt; unsigned sSec;
    if (preview) {
      if (i == 0) continue;
      s = i; sSt = (i == 1) ? 4 : -1; sSec = (i == 1) ? 14 : 3;
      if (i > 2) break;
    } else {
      if (i == slot || !tlSlotActive(i, now)) continue;
      s = i; sSt = trafficLightLab.phases[i].status; sSec = trafficLightLab.phases[i].seconds(now);
    }
    const int mx = nx + gaWidth(GA_X, num) + 30, my = bcy - 24 + mini * 48;
    aaDisc(mx, my, 17, 0xFFFF);
    aaDisc(mx, my, 15, tlPhaseColor(sSt));
    printCentered(String(sSec), mx, my - 8, 2, 0xFFFF);
    (void)s;
    mini++;
  }
}

void drawTrafficLightLab(uint32_t now) {
  // 路口放大图浮窗显示时自动隐藏避让；Beeline 纯净极简档(beelineMode==0)全程保持零干扰
  if (crossReady()) return;
  if (isBeelineStyle() && beelineMode == 0) return;

  const bool preview = trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil - now) > 0;
  int activeSlots[4];
  int activeCount = 0;
  for (int i = 0; i < 4; ++i) {
    const TrafficLightPhase &p = trafficLightLab.phases[i];
    if (!preview && p.valid(now) && (p.status == 1 || p.status == 4 || p.status == -1)) {
      activeSlots[activeCount++] = i;
    }
  }
  if (!preview && activeCount == 0) return;
  tlDrawnSignature = tlSignature(now);

  // musicA.242：Beeline 模式 B（轻增强）使用右侧极简黑白微胶囊读秒（不压路线/不抢戏）
  if (isBeelineStyle() && beelineMode == 1) {
    const int priSlot = tlPrimarySlot(now);
    const int slot = preview ? 1 : (priSlot >= 0 ? priSlot : activeSlots[0]);
    const int st = preview ? 1 : trafficLightLab.phases[slot].status;
    const unsigned sec = preview ? 18 : trafficLightLab.phases[slot].seconds(now);
    const uint16_t dotCol = tlPhaseColor(st);
    const int bx = 376, by = 198, bw = 66, bh = 58;
    tlFillRoundRectAlpha(bx, by, bw, bh, 20, 0x0841, 224);
    gfx->drawRoundRect(bx, by, bw, bh, 20, 0x4228);
    aaDisc(bx + bw / 2, by + 16, 6.0f, dotCol);
    String ns = sec > 0 ? String(sec) : String("--");
    printCentered(ns, bx + bw / 2, by + 30, 3, C_WHITE);
    needFlush = true;
    return;
  }
  // musicA.217：临近路口接管顶部大徽；远离/无转向距离时保留原毛玻璃胶囊
  if (preview ? inNav : tlTakeoverActive()) {
    tlDrawTakeover(now, preview);
    needFlush = true;
    return;
  }

  // musicA.209：改为顶部居中横排毛玻璃胶囊（只显示有效方向 1~3 路，左实心箭头 + 右彩色读秒数字），
  // 彻底避让右侧电子眼距离红徽 (395,228)、右侧限速牌 (380,298)、左侧车速圆 (86,228) 与车道条 (y=168..210)。
  const int showN = preview ? 3 : min(activeCount, 3);
  const int slotW = 74;
  const int padH = 4;
  const int cardW = showN * slotW + padH * 2;
  const int cardH = 38;
  const bool lanesShown = (laneN > 0) && (isGlassStyle() || ringActive);
  const int x = CX - cardW / 2;
  const int y = lanesShown ? 215 : 164;

  const uint16_t glassBg = nightOn ? 0x10E4 : 0x1966;      // 深海毛玻璃底
  const uint16_t glassEdge = nightOn ? 0x65B9 : 0x9F1E;    // 冰蓝玻璃描边
  uint16_t borderCol = glassEdge;
  if (!preview && showN == 1) {
    borderCol = tlPhaseColor(trafficLightLab.phases[activeSlots[0]].status);
  }

  tlFillRoundRectAlpha(x, y, cardW, cardH, 16, glassBg, 214);
  gfx->drawRoundRect(x, y, cardW, cardH, 16, borderCol);

  uint32_t signature = preview ? 0xFFFF : 0;
  const int cy = y + cardH / 2;

  for (int idx = 0; idx < showN; ++idx) {
    const int s = preview ? idx : activeSlots[idx];
    const TrafficLightPhase &p = trafficLightLab.phases[s];
    const int previewSt = (idx == 0) ? 1 : (idx == 1 ? 4 : -1);
    const unsigned previewSec = (idx == 0) ? 24 : (idx == 1 ? 14 : 3);
    const int effSt = preview ? previewSt : p.status;
    const unsigned sec = preview ? previewSec : p.seconds(now);
    const uint16_t col = tlPhaseColor(effSt);

    const int sx = x + padH + idx * slotW;
    if (idx > 0) {
      gfx->drawFastVLine(sx, y + 7, cardH - 14, glassEdge);
    }

    tlDrawDirArrow(s, sx + 19, cy, col, preview ? 0 : p.dir);
    String numStr = sec > 0 ? String(sec) : String("--");
    const int sz = sec >= 100 ? 2 : 3;
    printCentered(numStr, sx + 51, cy - 4 * sz, sz, col);
    // #TLD 到灯距离:胶囊版式不变,距离小字贴在该方向槽位正下方(无距离不画)
    const int distM = preview ? -1 : p.distance(now);
    if (distM >= 0) printOutlined(String(distM) + "m", sx + 37, y + cardH + 3, 1, C_GREY);

    signature = signature * 31 + (uint32_t)((s + 1) * 10000 + (effSt + 2) * 1000 + sec);
  }

  static uint32_t previous = 0;
  if (signature != previous) {
    Serial.printf("TL GLASS DRAW mode=horiz-pill count=%d y=%d L=%u S=%u R=%u\n",
      showN, y,
      trafficLightLab.phases[0].seconds(now),
      trafficLightLab.phases[1].seconds(now),
      trafficLightLab.phases[2].seconds(now));
    previous = signature;
  }
  needFlush = true;
}
