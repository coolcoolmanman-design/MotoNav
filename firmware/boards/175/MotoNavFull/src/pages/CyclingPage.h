#pragma once
// musicA.232：自行车健身骑行码表三页 UI（主码表盘 / 心率与爬坡分析页 / 骑行小地图胶囊）。
// 由 MotoNavFull.ino 在 MapFrame.h 之前包含（供 MapFrame 末尾叠加骑行小地图胶囊），仅编译一次。
//
// 协议（1Hz 轻量文本，向后兼容）：
//   #CYC,<mode>,<paused>,<distM>,<moveSec>,<avgKmh10>,<maxKmh10>,<eleM>,<grade10>,<ascentM>,<lapN>
//   #HLT,<hr>,<zone1to5>,<avgHr>,<maxHr>,<kcal>,<cadence>,<powerW>,<srcFlags>
//   #CYC_PG,<0|1|2>
// 触控上行：
//   T,CYC,LAP   （双击圆屏计圈）
//   T,CYC,PAUSE （长按圆屏暂停/继续）

#define CYC_HIST_N 64

struct CycState {
  int mode = 0;                 // 0=关闭, 1=自由骑行, 2=路线骑行
  bool paused = false;
  int32_t distM = 0;
  int32_t moveSec = 0;
  int avgKmh10 = 0;
  int maxKmh10 = 0;
  int eleM = 0;
  int grade10 = 0;
  int ascentM = 0;
  int lapN = 0;

  int hr = 0;
  int zone = 1;                 // 1..5
  int avgHr = 0;
  int maxHr = 0;
  int kcal = 0;
  int cadence = 0;
  int powerW = 0;
  int srcFlags = 0;

  unsigned long lastRxAt = 0;
  unsigned long hltAt = 0;
  unsigned long lapToastUntil = 0;
  int lapToastNum = 0;
  float hrAnim = 0.0f;          // 平滑插值心率/进度光标

  uint8_t hrHist[CYC_HIST_N];
  int16_t eleHist[CYC_HIST_N];
  int hrHistN = 0;
  int eleHistN = 0;
  unsigned long lastHrSampleAt = 0;
  unsigned long lastEleSampleAt = 0;
};

CycState cyc;
int cycPage = 0;                // 0=主码表盘, 1=心率与海拔曲线, 2=骑行小地图
bool cycDirty = false;
static unsigned long cycLastTapAt = 0;
static bool cycLongFired = false;

bool cycActive() {
  return cyc.mode > 0 && bleConnected && cyc.lastRxAt && (millis() - cyc.lastRxAt < 25000UL);
}

static inline uint16_t cycZoneColor(int z) {
  switch (z) {
    case 1: return 0x632C;      // Z1 灰蓝 #64748B
    case 2: return 0x35DF;      // Z2 冰青 #38BDF8
    case 3: return 0x262B;      // Z3 活力绿 #22C55E
    case 4: return 0xFD02;      // Z4 琥珀橙 #F59E0B
    default: return 0xF9CC;     // Z5 珊瑚红 #FF3B6B
  }
}

void cycReset() {
  bool was = cyc.mode > 0;
  memset(&cyc, 0, sizeof(cyc));
  cyc.zone = 1;
  cycPage = 0;
  cycDirty = false;
  cycLastTapAt = 0;
  cycLongFired = false;
  if (was) {
    page = 0;
    sliding = false;
    dragging = false;
    nbSliding = false;
    frameIsMap = false;
    if (inNav) {
      navDirty = true;
    } else {
      onWaitScreen = true;
      catForce = true;
      drawWaiting(bleConnected ? WAIT_READY : WAIT_NOLINK);
    }
    needFlush = true;
  }
}

void cycPushHrSample(int hr) {
  if (hr <= 30 || hr >= 240) return;
  unsigned long now = millis();
  if (cyc.hrHistN > 0 && now - cyc.lastHrSampleAt < 2000UL) return;
  cyc.lastHrSampleAt = now;
  if (cyc.hrHistN < CYC_HIST_N) {
    cyc.hrHist[cyc.hrHistN++] = (uint8_t)hr;
  } else {
    memmove(cyc.hrHist, cyc.hrHist + 1, CYC_HIST_N - 1);
    cyc.hrHist[CYC_HIST_N - 1] = (uint8_t)hr;
  }
}

void cycPushEleSample(int ele) {
  unsigned long now = millis();
  if (cyc.eleHistN > 0 && now - cyc.lastEleSampleAt < 3000UL) return;
  cyc.lastEleSampleAt = now;
  if (cyc.eleHistN < CYC_HIST_N) {
    cyc.eleHist[cyc.eleHistN++] = (int16_t)ele;
  } else {
    memmove(cyc.eleHist, cyc.eleHist + 1, (CYC_HIST_N - 1) * sizeof(int16_t));
    cyc.eleHist[CYC_HIST_N - 1] = (int16_t)ele;
  }
}

void cycHandleCycCmd(const String &m) {
  int mode = 0, paused = 0, distM = 0, moveSec = 0, avg10 = 0, max10 = 0, eleM = 0, grade10 = 0, ascM = 0, lapN = 0;
  if (sscanf(m.c_str(), "#CYC,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
             &mode, &paused, &distM, &moveSec, &avg10, &max10, &eleM, &grade10, &ascM, &lapN) < 4) return;
  if (mode <= 0) {
    const int prevMode = cyc.mode;
    // musicA.233：自由骑行或路线骑行结束时彻底清理导航与地图残留态并强制回待机页，杜绝卡在小地图不动
    if (prevMode == 1 || prevMode == 2) {
      resetNavState();
    }
    cycReset();
    return;
  }
  const bool entering = (cyc.mode == 0);
  if (entering) {
    memset(&cyc, 0, sizeof(cyc));
    cyc.zone = 1;
    // musicA.233：无论自由骑行还是路线骑行，首次进入优先落主码表盘（顶栏自带路线转向简标），
    // 一眼确认已进入健身模式；左右轻滑丝滑切「心率曲线页 / 骑行小地图页」
    cycPage = 0;
    onWaitScreen = false;
    sliding = false;
    dragging = false;
    nbSliding = false;
    page = 0;
  }
  if (!entering && lapN > cyc.lapN) {
    cyc.lapToastNum = lapN;
    cyc.lapToastUntil = millis() + 2400UL;
  }
  cyc.mode = mode;
  cyc.paused = paused != 0;
  cyc.distM = distM;
  cyc.moveSec = moveSec;
  cyc.avgKmh10 = avg10;
  cyc.maxKmh10 = max10;
  cyc.eleM = eleM;
  cyc.grade10 = grade10;
  cyc.ascentM = ascM;
  cyc.lapN = lapN;
  cyc.lastRxAt = millis();
  cycPushEleSample(eleM);
  idlePowerOffReset(&idlePowerOffTimer, millis());
  cycDirty = true;
}

void cycHandleHltCmd(const String &m) {
  int hr = 0, zone = 1, avgHr = 0, maxHr = 0, kcal = 0, cad = 0, pwr = 0, flags = 0;
  if (sscanf(m.c_str(), "#HLT,%d,%d,%d,%d,%d,%d,%d,%d",
             &hr, &zone, &avgHr, &maxHr, &kcal, &cad, &pwr, &flags) < 5) return;
  cyc.hr = constrain(hr, 0, 240);
  cyc.zone = constrain(zone, 1, 5);
  cyc.avgHr = avgHr;
  cyc.maxHr = maxHr;
  cyc.kcal = kcal;
  cyc.cadence = cad;
  cyc.powerW = pwr;
  cyc.srcFlags = flags;
  cyc.hltAt = millis();
  if (cyc.hr > 0) cycPushHrSample(cyc.hr);
  cycDirty = true;
}

void cycHandlePageCmd(const String &m) {
  int p = 0;
  if (sscanf(m.c_str(), "#CYC_PG,%d", &p) == 1) {
    cycPage = constrain(p, 0, 2);
    cycDirty = true;
  }
}

// 简洁像素爱心图标（支持尺寸缩放）
static void cycDrawHeart(int cx, int cy, int r, uint16_t col) {
  aaDisc((float)(cx - r), (float)(cy - r / 2), (float)r, col);
  aaDisc((float)(cx + r), (float)(cy - r / 2), (float)r, col);
  gfx->fillTriangle(cx - 2 * r, cy - r / 3, cx + 2 * r, cy - r / 3, cx, cy + 2 * r, col);
}

static void cycDrawPageDots(int activeIdx) {
  const int y = 434;
  for (int i = 0; i < 3; i++) {
    int x = CX + (i - 1) * 18;
    if (i == activeIdx) {
      gfx->fillRoundRect(x - 7, y - 3, 14, 6, 3, 0x262B);
    } else {
      aaDisc((float)x, (float)y, 3.0f, 0x4228);
    }
  }
}

static String cycFmtDur(int32_t sec) {
  if (sec < 0) sec = 0;
  int h = sec / 3600;
  int m = (sec % 3600) / 60;
  int s = sec % 60;
  char buf[16];
  if (h > 0) snprintf(buf, sizeof(buf), "%d:%02d:%02d", h, m, s);
  else snprintf(buf, sizeof(buf), "%02d:%02d", m, s);
  return String(buf);
}

static String cycClockStr() {
  if (clkSyncMs) {
    int Y, Mo, D, H, Mi, S;
    clkNow(Y, Mo, D, H, Mi, S);
    char b[8];
    snprintf(b, sizeof(b), "%02d:%02d", H, Mi);
    return String(b);
  }
  return "";
}

// 计圈浮层（双击圆屏或手表点计圈后弹 2.4 秒）
static void cycDrawLapToast() {
  if (!cyc.lapToastUntil || (long)(millis() - cyc.lapToastUntil) >= 0) return;
  const int w = 240, h = 54, x = CX - w / 2, y = 342;
  gfx->fillRoundRect(x, y, w, h, 16, 0x08C5);
  gfx->drawRoundRect(x, y, w, h, 16, 0xB7E5);
  gfx->drawRoundRect(x + 1, y + 1, w - 2, h - 2, 15, 0xB7E5);
  char l1[24], l2[32];
  snprintf(l1, sizeof(l1), "LAP %d RECORDED", cyc.lapToastNum);
  snprintf(l2, sizeof(l2), "AVG %.1f  HR %d", cyc.avgKmh10 / 10.0f, cyc.avgHr);
  printCentered(String(l1), CX, y + 8, 2, 0xB7E5);
  printCentered(String(l2), CX, y + 30, 2, C_WHITE);
}

// ================= ① 骑行主码表盘（466×466 默认首屏） =================
void drawCycMainDial() {
  gfx->fillScreen(C_BLACK);
  const bool hrOk = cyc.hr > 0 && cyc.hltAt && (millis() - cyc.hltAt < 28000UL);
  const float spd = speedKmh >= 0 ? (float)speedKmh : (cyc.avgKmh10 / 10.0f);

  // 1. 外圈 5 区间心率彩弧（-130° 到 +130°，顺时针 0=正上）
  static const float zA0[5] = { 230.0f, 282.0f, 334.0f,  26.0f,  78.0f };
  static const float zA1[5] = { 278.0f, 330.0f,  22.0f,  74.0f, 128.0f };
  const int activeZ = hrOk ? cyc.zone : constrain(1 + (int)(spd / 10.0f), 1, 5);
  for (int i = 0; i < 5; i++) {
    const uint16_t zc = cycZoneColor(i + 1);
    const bool act = (i + 1 == activeZ);
    const float rIn = act ? 215.0f : 218.0f;
    const float rOut = act ? 228.0f : 226.0f;
    const int alpha = act ? 255 : 95;
    if (zA0[i] > zA1[i]) {
      // 跨 0° 的 Z3 顶部段拆两段
      arcBand(zA0[i], 359.9f, rIn, rOut, zc, alpha);
      arcBand(0.0f, zA1[i], rIn, rOut, zc, alpha);
    } else {
      arcBand(zA0[i], zA1[i], rIn, rOut, zc, alpha);
    }
  }
  // 顺滑插值外圈游标光点
  float targetNorm = hrOk
      ? constrain(((float)cyc.hr - 95.0f) / 95.0f, 0.0f, 1.0f)
      : constrain(spd / 48.0f, 0.0f, 1.0f);
  if (cyc.hrAnim <= 0.001f) cyc.hrAnim = targetNorm;
  else cyc.hrAnim += (targetNorm - cyc.hrAnim) * 0.35f;
  float angDeg = 230.0f + cyc.hrAnim * 258.0f;
  if (angDeg >= 360.0f) angDeg -= 360.0f;
  float rad = angDeg * (float)PI / 180.0f;
  float nx = CX + 221.5f * sinf(rad), ny = CX - 221.5f * cosf(rad);
  aaDisc(nx, ny, 9.0f, cycZoneColor(activeZ));
  aaDisc(nx, ny, 5.5f, C_WHITE);

  // 2. 顶部时钟 + 暂停/转向简标胶囊
  String clk = cycClockStr();
  if (clk.length()) printCentered(clk, CX - 56, 76, 3, 0xCE79);
  if (cyc.paused) {
    gfx->fillRoundRect(CX + 2, 70, 114, 30, 15, 0x5240);
    gfx->drawRoundRect(CX + 2, 70, 114, 30, 15, 0xFD02);
    printCentered("PAUSED", CX + 59, 78, 2, 0xFD02);
  } else if (inNav && navDir.length()) {
    gfx->fillRoundRect(CX + 2, 70, 114, 30, 15, 0x0A30);
    gfx->drawRoundRect(CX + 2, 70, 114, 30, 15, 0x35DF);
    String dTxt = navDir + " " + distText(navDist);
    printCentered(dTxt, CX + 59, 78, 2, 0x35DF);
  } else {
    gfx->fillRoundRect(CX + 2, 70, 102, 30, 15, 0x10C5);
    char lb[16];
    snprintf(lb, sizeof(lb), "LAP %d", cyc.lapN + 1);
    printCentered(String(lb), CX + 53, 78, 2, 0x262B);
  }

  // 3. 中上超大时速 + 均速对比箭
  char spBuf[12];
  snprintf(spBuf, sizeof(spBuf), "%.1f", spd);
  printCentered(String(spBuf), CX - 20, 126, 8, cyc.paused ? 0x7BEF : C_WHITE);
  printCentered("km/h", CX + 114, 174, 2, 0x94B2);
  if (!cyc.paused && cyc.avgKmh10 > 0) {
    bool faster = (int)(spd * 10.0f + 0.5f) >= cyc.avgKmh10;
    if (faster) {
      gfx->fillTriangle(CX + 114, 140, CX + 102, 160, CX + 126, 160, 0x262B);
    } else {
      gfx->fillTriangle(CX + 102, 142, CX + 126, 142, CX + 114, 162, 0xFD02);
    }
  }

  // 4. 细分隔线 + 中部双主打格（左：心率 + 区间标；右：实时坡度）
  gfx->drawFastHLine(52, 224, 362, 0x2965);
  gfx->drawFastVLine(CX, 232, 86, 0x2965);
  gfx->drawFastHLine(72, 326, 322, 0x2965);

  uint16_t hrCol = hrOk ? cycZoneColor(cyc.zone) : 0x52AA;
  cycDrawHeart(94, 274, 9, hrOk ? 0xF9CC : 0x52AA);
  String hrTxt = hrOk ? String(cyc.hr) : "--";
  printCentered(hrTxt, 152, 256, 5, hrOk ? C_WHITE : 0x6B4D);
  if (hrOk) {
    gfx->fillRoundRect(190, 263, 34, 24, 10, hrCol);
    char zb[8]; snprintf(zb, sizeof(zb), "Z%d", cyc.zone);
    printCentered(String(zb), 207, 268, 2, C_BLACK);
  }

  char grBuf[16];
  snprintf(grBuf, sizeof(grBuf), "%+.1f%%", cyc.grade10 / 10.0f);
  uint16_t grCol = cyc.grade10 >= 30 ? 0xFD02 : (cyc.grade10 <= -20 ? 0x35DF : 0xEF7D);
  printCentered(String(grBuf), CX + 94, 256, 4, grCol);
  if (cyc.powerW > 0) {
    char pwBuf[16]; snprintf(pwBuf, sizeof(pwBuf), "eP %dW", cyc.powerW);
    printCentered(String(pwBuf), CX + 94, 298, 2, 0x8430);
  }

  // 5. 下部三栏（里程 | 移动时长 | 累计爬升）
  char dBuf[16], aBuf[16];
  snprintf(dBuf, sizeof(dBuf), "%.1fkm", cyc.distM / 1000.0f);
  snprintf(aBuf, sizeof(aBuf), "+%dm", cyc.ascentM);
  printCentered(String(dBuf), 118, 346, 3, 0xEF7D);
  printCentered(cycFmtDur(cyc.moveSec), CX, 346, 3, C_WHITE);
  printCentered(String(aBuf), 348, 346, 3, 0x35DF);

  char subBuf[32];
  snprintf(subBuf, sizeof(subBuf), "AVG %.1f   %d KCAL", cyc.avgKmh10 / 10.0f, cyc.kcal);
  printCentered(String(subBuf), CX, 384, 2, 0x7BEF);

  cycDrawPageDots(0);
  cycDrawLapToast();
  needFlush = true;
  frameIsMap = false;
}

// ================= ② 心率与海拔爬坡分析页（右滑） =================
void drawCycChartsPage() {
  gfx->fillScreen(C_BLACK);
  fillAnnulus(226.0f, 231.0f, 0x18E3);

  const bool hrOk = cyc.hr > 0 && cyc.hltAt && (millis() - cyc.hltAt < 28000UL);
  // 上半圆：心率趋势曲线 + 区间色条
  cycDrawHeart(160, 74, 7, 0xF9CC);
  char hrHead[24];
  if (hrOk) snprintf(hrHead, sizeof(hrHead), "HR %d  Z%d", cyc.hr, cyc.zone);
  else snprintf(hrHead, sizeof(hrHead), "HR --");
  printCentered(String(hrHead), CX + 22, 62, 3, hrOk ? cycZoneColor(cyc.zone) : 0x7BEF);

  const int gx0 = 64, gx1 = 402, gw = gx1 - gx0;
  const int hy0 = 102, hy1 = 176, hh = hy1 - hy0;
  gfx->drawFastHLine(gx0, hy1, gw, 0x2124);
  if (cyc.hrHistN >= 2) {
    int lo = 255, hi = 0;
    for (int i = 0; i < cyc.hrHistN; i++) {
      if (cyc.hrHist[i] < lo) lo = cyc.hrHist[i];
      if (cyc.hrHist[i] > hi) hi = cyc.hrHist[i];
    }
    lo = max(55, lo - 8);
    hi = max(lo + 20, hi + 6);
    for (int i = 1; i < cyc.hrHistN; i++) {
      int x0 = gx0 + (i - 1) * gw / (cyc.hrHistN - 1);
      int x1 = gx0 + i * gw / (cyc.hrHistN - 1);
      int y0 = hy1 - (cyc.hrHist[i - 1] - lo) * hh / (hi - lo);
      int y1 = hy1 - (cyc.hrHist[i] - lo) * hh / (hi - lo);
      uint16_t lc = cycZoneColor(cyc.hrHist[i] >= 170 ? 5 : (cyc.hrHist[i] >= 153 ? 4 : (cyc.hrHist[i] >= 134 ? 3 : 2)));
      gfx->drawLine(x0, y0, x1, y1, lc);
      gfx->drawLine(x0, y0 + 1, x1, y1 + 1, lc);
    }
  } else {
    printCentered("WAITING WATCH HR", CX, 132, 2, 0x528A);
  }
  // 5 区间色条
  for (int z = 0; z < 5; z++) {
    int bx = 76 + z * 64;
    gfx->fillRoundRect(bx, 184, 56, 7, 3, cycZoneColor(z + 1));
  }
  char hrSub[40];
  snprintf(hrSub, sizeof(hrSub), "AVG %d   MAX %d   %d KCAL", cyc.avgHr, cyc.maxHr, cyc.kcal);
  printCentered(String(hrSub), CX, 200, 2, 0xAD55);

  gfx->drawFastHLine(44, 232, 378, 0x2965);

  // 下半圆：海拔剖面填充图
  char eleHead[28];
  snprintf(eleHead, sizeof(eleHead), "ELE %dm  %+.1f%%", cyc.eleM, cyc.grade10 / 10.0f);
  printCentered(String(eleHead), CX, 248, 3, 0x35DF);

  const int ey0 = 286, ey1 = 362, eh = ey1 - ey0;
  gfx->drawFastHLine(gx0, ey1, gw, 0x2124);
  if (cyc.eleHistN >= 2) {
    int lo = 32767, hi = -32768;
    for (int i = 0; i < cyc.eleHistN; i++) {
      if (cyc.eleHist[i] < lo) lo = cyc.eleHist[i];
      if (cyc.eleHist[i] > hi) hi = cyc.eleHist[i];
    }
    if (hi - lo < 12) { lo -= 6; hi += 6; }
    for (int i = 1; i < cyc.eleHistN; i++) {
      int x0 = gx0 + (i - 1) * gw / (cyc.eleHistN - 1);
      int x1 = gx0 + i * gw / (cyc.eleHistN - 1);
      int y0 = ey1 - (cyc.eleHist[i - 1] - lo) * eh / (hi - lo);
      int y1 = ey1 - (cyc.eleHist[i] - lo) * eh / (hi - lo);
      // 柔和蓝青填充柱
      for (int xx = x0; xx <= x1; xx++) {
        int yy = (x1 == x0) ? y1 : (y0 + (y1 - y0) * (xx - x0) / (x1 - x0));
        if (yy < ey1) gfx->drawFastVLine(xx, yy, ey1 - yy, 0x0A2E);
      }
      gfx->drawLine(x0, y0, x1, y1, 0x35DF);
      gfx->drawLine(x0, y0 + 1, x1, y1 + 1, 0x35DF);
    }
  } else {
    printCentered("RECORDING ALTITUDE", CX, 318, 2, 0x528A);
  }
  char eleSub[44];
  if (cyc.cadence > 0) {
    snprintf(eleSub, sizeof(eleSub), "+%dm   %d RPM   %dW", cyc.ascentM, cyc.cadence, cyc.powerW);
  } else {
    snprintf(eleSub, sizeof(eleSub), "+%dm   MAX %.1f   %dW", cyc.ascentM, cyc.maxKmh10 / 10.0f, cyc.powerW);
  }
  printCentered(String(eleSub), CX, 376, 2, 0xAD55);

  cycDrawPageDots(1);
  cycDrawLapToast();
  needFlush = true;
  frameIsMap = false;
}

// ================= ③ 骑行小地图顶部转向栏 + 底部悬浮胶囊（由 MapFrame 末尾调用） =================
void drawCycMapCapsule() {
  if (!cycActive() || cycPage != 2) return;

  // 1. 顶部深色渐隐导航栏（对齐效果图 ③：清晰白色矢量转向箭头 + 大号剩余距离）
  gfx->fillRect(0, 0, SCR_W, 88, 0x0841);
  dimRect(0, 88, SCR_W, 8, 0, 76);
  dimRect(0, 96, SCR_W, 8, 0, 146);
  dimRect(0, 104, SCR_W, 8, 0, 206);

  if (inNav && navDir.length()) {
    const uint16_t turnCol = (navDist <= STAGE_NEAR_M && navDir != "S") ? C_ORANGE : C_WHITE;
    const String dt = distText(navDist);
    const int dSize = dt.length() <= 4 ? 5 : 4;
    const int dY = dSize == 5 ? 42 : 46;
    iconHalo = false;
    drawBigIconAt(navDir, turnCol, 59, 0.92f, CX - 64, 34, 82, 54);
    printCentered(dt, CX + 34, dY, dSize, turnCol);
    if (cyc.paused) {
      gfx->fillRoundRect(CX - 46, 90, 92, 22, 11, 0x5240);
      gfx->drawRoundRect(CX - 46, 90, 92, 22, 11, 0xFD02);
      printCentered("PAUSED", CX, 94, 2, 0xFD02);
    }
  } else {
    // 自由骑行无路线时显示简洁时钟与状态胶囊
    String clk = cycClockStr();
    if (clk.length()) printCentered(clk, CX - 50, 48, 3, 0xCE79);
    if (cyc.paused) {
      gfx->fillRoundRect(CX + 4, 45, 98, 28, 14, 0x5240);
      gfx->drawRoundRect(CX + 4, 45, 98, 28, 14, 0xFD02);
      printCentered("PAUSED", CX + 53, 52, 2, 0xFD02);
    } else {
      gfx->fillRoundRect(CX + 4, 45, 98, 28, 14, 0x10C5);
      gfx->drawRoundRect(CX + 4, 45, 98, 28, 14, 0x262B);
      char lb[16];
      snprintf(lb, sizeof(lb), "LAP %d", cyc.lapN + 1);
      printCentered(String(lb), CX + 53, 52, 2, 0x262B);
    }
  }

  // 2. 底部高对比骑行数据胶囊（车速 | 心率·坡度 | 里程·时长）
  const int w = 316, h = 54, x = CX - w / 2, y = 368;
  gfx->fillRoundRect(x, y, w, h, 24, 0x0863);
  gfx->drawRoundRect(x, y, w, h, 24, 0x262B);
  gfx->drawRoundRect(x + 1, y + 1, w - 2, h - 2, 23, 0x262B);

  const float spd = speedKmh >= 0 ? (float)speedKmh : (cyc.avgKmh10 / 10.0f);
  const bool hrOk = cyc.hr > 0 && cyc.hltAt && (millis() - cyc.hltAt < 28000UL);
  char s1[12], s2[16], s3[16];
  snprintf(s1, sizeof(s1), "%.1f", spd);
  snprintf(s2, sizeof(s2), "%+.1f%%", cyc.grade10 / 10.0f);
  snprintf(s3, sizeof(s3), "%.1fkm", cyc.distM / 1000.0f);

  printCentered(String(s1), x + 52, y + 9, 3, C_WHITE);
  printCentered("km/h", x + 52, y + 35, 1, 0x94B2);
  gfx->drawFastVLine(x + 104, y + 11, 32, 0x39E7);

  cycDrawHeart(x + 124, y + 21, 5, hrOk ? 0xF9CC : 0x52AA);
  printCentered(hrOk ? String(cyc.hr) : "--", x + 160, y + 11, 2, hrOk ? cycZoneColor(cyc.zone) : 0x7BEF);
  printCentered(String(s2), x + 150, y + 31, 2, cyc.grade10 >= 30 ? 0xFD02 : 0x35DF);
  gfx->drawFastVLine(x + 208, y + 11, 32, 0x39E7);

  printCentered(String(s3), x + 262, y + 11, 2, C_WHITE);
  printCentered(cycFmtDur(cyc.moveSec), x + 262, y + 31, 2, 0x94B2);
  cycDrawPageDots(2);
  cycDrawLapToast();
}

void drawCycCurrentPage() {
  if (cycPage == 0) drawCycMainDial();
  else if (cycPage == 1) drawCycChartsPage();
  else drawMapFrame();
}

bool cycHandleSwipe(int dx) {
  if (!cycActive() || page != 0) return false;
  if (dx <= -32) cycPage = (cycPage + 1) % 3;
  else if (dx >= 32) cycPage = (cycPage + 2) % 3;
  else return false;
  cycDirty = true;
  drawCycCurrentPage();
  return true;
}

// 骑行态触摸与手势处理（返回 true 表示已消费）
bool cycHandleTap(unsigned long now) {
  if (!cycActive() || page != 0) return false;
  if (cycLongFired) { cycLongFired = false; return true; }
  if (cycPage == 0 || cycPage == 1) {
    if (cycLastTapAt && now - cycLastTapAt < 400UL) {
      cycLastTapAt = 0;
      pendingEvt = "T,CYC,LAP";
      cyc.lapToastNum = cyc.lapN + 1;
      cyc.lapToastUntil = now + 2400UL;
      cycDirty = true;
      return true;
    }
    cycLastTapAt = now;
    return true;
  }
  return false;
}

void cycPollHold(unsigned long now, bool still) {
  if (!cycActive() || page != 0 || (cycPage != 0 && cycPage != 1)) { cycLongFired = false; return; }
  if (touchDown && still && !cycLongFired && touchHoldAt && (now - touchHoldAt >= 750UL)) {
    cycLongFired = true;
    pendingEvt = "T,CYC,PAUSE";
    cyc.paused = !cyc.paused;
    cycDirty = true;
  }
}

void cycTick() {
  if (!cyc.mode) return;
  if (!bleConnected || (cyc.lastRxAt && millis() - cyc.lastRxAt >= 25000UL)) {
    inNav = false; navDirty = false;
    cycReset();
    return;
  }
  if (page != 0 || sliding || callOn || pairOn || fxOn) return;
  static unsigned long lastDrawAt = 0;
  unsigned long now = millis();
  if (cycPage == 2) {
    // 骑行小地图页：复用高速导航小地图渲染，每帧叠加骑行胶囊
    if (cycDirty || now - lastDrawAt >= 60UL) {
      cycDirty = false;
      lastDrawAt = now;
      drawMapFrame();
    }
    return;
  }
  // 主码表盘 / 曲线页：10Hz 丝滑刷新（光标插值 + 计圈弹窗）
  if (cycDirty || now - lastDrawAt >= 120UL) {
    cycDirty = false;
    lastDrawAt = now;
    if (cycPage == 0) drawCycMainDial();
    else drawCycChartsPage();
  }
}
