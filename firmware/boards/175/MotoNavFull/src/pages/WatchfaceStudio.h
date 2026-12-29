#pragma once
// ================= musicA.238 Apple Watch 级暗夜 AMOLED 表盘工坊（12 款 + 方案 A 壁纸舞台） =================
// 由 MotoNavFull.ino 在 CyclingPage.h 之后包含，可直读天气/胎压/心率/音乐/IMU/壁纸/动态背景全部实况数据。
//
// 协议：
//   下行 #WF,<face 0..11>,<pal 0..4>,<var 0..3>,<hero 0..5>,<vig 0..3>,<s0>,<s1>,<s2>,<s3>,<s4>,<s5>,<s6>,<s7>
//   下行 #TODAY,<km10>,<min>,<kcal>,<trips>,<hdgDeg>,<srMin>,<ssMin>
//   上行 WF,<face>,<pal>,<var>,<hero>,<vig>,<s0>,...,<s7>（圆屏长按/编辑变更时主动回传 App 双向同步）

#define WF_COUNT      12
#define WF_MAX_SLOTS  8
#define WF_COMP_COUNT 13  // 0..11 活插件 + 12=隐藏

enum WfComp : uint8_t {
  WFC_WEATHER = 0,
  WFC_RAIN    = 1,
  WFC_AQI     = 2,
  WFC_UVI     = 3,
  WFC_COMPASS = 4,
  WFC_SUN     = 5,
  WFC_RINGS   = 6,
  WFC_TPMS    = 7,
  WFC_MUSIC   = 8,
  WFC_HR      = 9,
  WFC_BATTERY = 10,
  WFC_LEAN    = 11,
  WFC_NONE    = 12
};

// Modular Ultra 中央宽幅主槽选项（0..6）
enum WfMid : uint8_t {
  WFM_BAR_HR      = 0,
  WFM_BAR_RAIN    = 1,
  WFM_MUSIC       = 2,
  WFM_COMPASS     = 3,
  WFM_ANIM_ZELDA  = 4,
  WFM_ANIM_GTA    = 5,
  WFM_ANIM_SHENHUA = 6,
  WFM_COUNT       = 7
};

// 表盘 0「动效与壁纸」中央主角（方案 A）
enum WfHero : uint8_t {
  WFH_PURE    = 0,   // 纯壁纸（隐藏中央动画）
  WFH_ZELDA   = 1,
  WFH_GTA     = 2,
  WFH_SHENHUA = 3,
  WFH_COMBO   = 4,
  WFH_CUSTOM  = 5,
  WFH_COUNT   = 6
};

struct WfFaceCfg {
  uint8_t pal;
  uint8_t variant;
  uint8_t slots[WF_MAX_SLOTS];
};

struct WfPersistState {
  uint8_t magic;       // 0xA8
  uint8_t version;     // 1
  uint8_t activeFace;  // 0..11
  uint8_t stageHero;   // 0..5
  uint8_t stageVig;    // 0..3
  uint8_t reserved[3];
  WfFaceCfg faces[WF_COUNT];
};

struct WfSlotHit {
  int16_t x, y, w, h;  // kind==0: 圆心(x,y) 半径w; kind==1: 矩形(x,y,w,h)
  uint8_t kind;        // 0=circle, 1=rect
  uint8_t type;        // 0=comp, 1=mid(Ultra), 2=hero(Stage)
};

struct WfPalette {
  uint16_t pri, sec, metro, cali, nike;
};

static const WfPalette WF_PALS[5] = {
  { 0xFA23, 0xFC47, 0x1143, 0x08E6, 0xFAC3 },  // 0 Ultra 红橙 (#FF4518 / #FF8A3D)
  { 0x3DFD, 0x847F, 0x0907, 0x0862, 0x3DFD },  // 1 极光冰蓝 (#38BDF8 / #818CF8)
  { 0xCFE0, 0x269D, 0x10A3, 0x1123, 0xCFE0 },  // 2 Nike 荧光绿 (#C8FF00 / #22D3EE)
  { 0xF2A2, 0xE655, 0x28A3, 0x20A1, 0xF396 },  // 3 爱马仕暗橙 (#F35613 / #E6C9A8)
  { 0xE73C, 0x9517, 0x0862, 0x0841, 0xF7DF }   // 4 钛金纯银 (#E2E8F0 / #94A3B8)
};

static const char *WF_NAMES[WF_COUNT] = {
  "STAGE", "MOD ULTRA", "INFOGRAPH", "WAYFINDER",
  "HERMES", "NIKE GLOBE", "SOLAR", "GMT DIVE",
  "CALIFORNIA", "METRO", "FLUX", "ACTIVITY"
};

static WfPersistState wfState;
static bool wfInited = false;
static uint8_t wfUiMode = 0;         // 0=正常待机, 1=表盘廊, 2=编辑槽位
static uint8_t wfGalleryIdx = 0;
static bool wfLongFired = false;
static unsigned long wfLastDrawMs = 0;
static int wfLastSec = -1;
static bool wfDirty = true;

// 今日骑行三环 & 日出日落/指南针扩展数据（来自 #TODAY）
static int wfTodayKm10 = 0;          // 今日里程 ×10 (km)
static int wfTodayMin = 0;           // 今日骑行分钟
static int wfTodayKcal = 0;          // 今日消耗千卡
static int wfTodayTrips = 0;         // 今日行程次数
static int wfHeadingDeg = 45;        // 指南针方位 0..359
static int wfSunriseMin = 6 * 60 + 48;
static int wfSunsetMin  = 17 * 60 + 12;

String pendingWfAck = "";

// ================= 默认配置表（与 iOS 预览 1:1 一致） =================
static void wfInitFaceDefault(uint8_t idx, WfFaceCfg &c) {
  memset(&c, 0, sizeof(c));
  for (int i = 0; i < WF_MAX_SLOTS; i++) c.slots[i] = WFC_NONE;
  switch (idx) {
    case 0: // 动效与壁纸 (Stage)
      c.pal = 1; c.variant = 0;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_MUSIC; c.slots[2] = WFC_TPMS;
      break;
    case 1: // Modular Ultra (7 槽: t0,t1,t2,mid,b0,b1,b2)
      c.pal = 0; c.variant = 0;
      c.slots[0] = WFC_BATTERY; c.slots[1] = WFC_COMPASS; c.slots[2] = WFC_WEATHER;
      c.slots[3] = WFM_BAR_HR;
      c.slots[4] = WFC_RINGS;   c.slots[5] = WFC_TPMS;    c.slots[6] = WFC_MUSIC;
      break;
    case 2: // Infograph 图文暗夜 (8 槽: TL,TR,BL,BR,T,L,R,B)
      c.pal = 1; c.variant = 0;
      c.slots[0] = WFC_UVI;     c.slots[1] = WFC_WEATHER; c.slots[2] = WFC_BATTERY; c.slots[3] = WFC_AQI;
      c.slots[4] = WFC_WEATHER; c.slots[5] = WFC_RINGS;   c.slots[6] = WFC_MUSIC;   c.slots[7] = WFC_TPMS;
      break;
    case 3: // Wayfinder 暗夜寻路者 (5 槽: TL,TR,L,R,B; variant 1=指南针)
      c.pal = 0; c.variant = 1;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_BATTERY;
      c.slots[2] = WFC_TPMS;    c.slots[3] = WFC_HR;      c.slots[4] = WFC_MUSIC;
      break;
    case 4: // Hermès 爱马仕暗夜 (2 槽: TL,TR; variant 0=幸运马 1=黑橙斜拼)
      c.pal = 3; c.variant = 0;
      c.slots[0] = WFC_RINGS;   c.slots[1] = WFC_BATTERY;
      break;
    case 5: // Nike Globe 3D 地球 (4 弧: TL,TR,BL,BR; variant 0=3D地球 1=双翼)
      c.pal = 0; c.variant = 0;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_RINGS;
      c.slots[2] = WFC_TPMS;    c.slots[3] = WFC_MUSIC;
      break;
    case 6: // Solar Analog 日晷 (2 槽: 12点,6点)
      c.pal = 1; c.variant = 1;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_SUN;
      break;
    case 7: // GMT 百事圈 (2 槽: 9点,6点; variant 0=百事 1=雪碧)
      c.pal = 0; c.variant = 0;
      c.slots[0] = WFC_TPMS;    c.slots[1] = WFC_BATTERY;
      break;
    case 8: // California (2 槽: 12点,6点; variant 0=岩蓝 1=纯黑 2=暗绿)
      c.pal = 0; c.variant = 0;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_TPMS;
      break;
    case 9: // Metropolitan 大都会 (1 槽: 6点; variant 0/1/2 字重拉伸)
      c.pal = 0; c.variant = 1;
      c.slots[0] = WFC_BATTERY;
      break;
    case 10: // Flux 液态流光 (2 槽: 顶,底; variant 0=流光 1=撞色巨字)
      c.pal = 0; c.variant = 0;
      c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_MUSIC;
      break;
    case 11: // Activity 活力三环 (3 槽: 底左,底中,底右)
      c.pal = 2; c.variant = 0;
      c.slots[0] = WFC_RINGS;   c.slots[1] = WFC_HR;      c.slots[2] = WFC_TPMS;
      break;
  }
}

static uint8_t wfSlotCount(uint8_t face) {
  static const uint8_t N[WF_COUNT] = { 3, 7, 8, 5, 2, 4, 2, 2, 2, 1, 2, 3 };
  return face < WF_COUNT ? N[face] : 0;
}

static void wfGetSlots(uint8_t face, WfSlotHit *out, int &n) {
  n = 0;
  auto addC = [&](int16_t x, int16_t y, int16_t r, uint8_t t = 0) {
    out[n++] = {x, y, r, r, 0, t};
  };
  auto addR = [&](int16_t x, int16_t y, int16_t w, int16_t h, uint8_t t = 0) {
    out[n++] = {x, y, w, h, 1, t};
  };
  switch (face) {
    case 0: // Stage: 3 bottom circular + center hero tap in edit mode
      addC(132, 362, 36); addC(233, 378, 36); addC(334, 362, 36);
      break;
    case 1: // Modular Ultra
      addC(146, 98, 30); addC(233, 86, 30); addC(320, 98, 30);
      addR(74, 214, 318, 90, 1);
      addC(142, 356, 34); addC(233, 372, 34); addC(324, 356, 34);
      break;
    case 2: // Infograph
      addC(96, 96, 40);  addC(370, 96, 40);  addC(96, 370, 40);  addC(370, 370, 40);
      addC(233, 146, 34); addC(146, 233, 36); addC(320, 233, 36); addC(233, 320, 34);
      break;
    case 3: // Wayfinder
      addC(96, 96, 40); addC(370, 96, 40);
      addC(162, 233, 32); addC(304, 233, 32); addC(233, 300, 30);
      break;
    case 4: // Hermes
      addC(112, 112, 34); addC(354, 112, 34);
      break;
    case 5: // Nike Globe
      addC(100, 100, 40); addC(366, 100, 40); addC(100, 366, 40); addC(366, 366, 40);
      break;
    case 6: // Solar Analog
      addR(174, 120, 118, 32); addR(174, 318, 118, 32);
      break;
    case 7: // GMT
      addC(148, 233, 34); addC(233, 314, 34);
      break;
    case 8: // California
      addR(174, 124, 118, 36); addC(233, 312, 40);
      break;
    case 9: // Metropolitan
      addR(180, 308, 106, 34);
      break;
    case 10: // Flux
      addR(150, 46, 166, 32); addR(138, 386, 190, 36);
      break;
    case 11: // Activity
      addC(128, 356, 36); addC(233, 372, 36); addC(338, 356, 36);
      break;
  }
}

static uint8_t wfVehToHero(uint8_t v) {
  switch (v) {
    case 0: return WFH_ZELDA;
    case 3: return WFH_GTA;
    case 5: return WFH_SHENHUA;
    case 4: return comboUseBuiltin ? WFH_COMBO : WFH_CUSTOM;
    default: return WFH_COMBO;
  }
}

static void wfInitDefaults() {
  memset(&wfState, 0, sizeof(wfState));
  wfState.magic = 0xA8;
  wfState.version = 1;
  wfState.activeFace = 0;
  wfState.stageHero = wfVehToHero(vehId);
  wfState.stageVig = 2;
  for (uint8_t i = 0; i < WF_COUNT; i++) wfInitFaceDefault(i, wfState.faces[i]);
}

void wfSaveNvs() {
  Preferences pr;
  if (pr.begin("motonav", false)) {
    pr.putBytes("wf_state", &wfState, sizeof(wfState));
    pr.end();
  }
}

void wfLoadNvs() {
  wfInitDefaults();
  Preferences pr;
  if (pr.begin("motonav", true)) {
    if (pr.getBytesLength("wf_state") == sizeof(wfState)) {
      WfPersistState tmp;
      if (pr.getBytes("wf_state", &tmp, sizeof(tmp)) == sizeof(tmp) && tmp.magic == 0xA8 && tmp.version == 1) {
        wfState = tmp;
        if (wfState.activeFace >= WF_COUNT) wfState.activeFace = 0;
        if (wfState.stageHero >= WFH_COUNT) wfState.stageHero = WFH_ZELDA;
        if (wfState.stageVig > 3) wfState.stageVig = 2;
        for (int i = 0; i < WF_COUNT; i++) {
          if (wfState.faces[i].pal >= 5) wfState.faces[i].pal = 0;
          if (wfState.faces[i].variant > 3) wfState.faces[i].variant = 0;
        }
      }
    }
    pr.end();
  }
  wfInited = true;
  wfGalleryIdx = wfState.activeFace;
}

String wfFormatSyncMsg(uint8_t faceIdx) {
  if (faceIdx >= WF_COUNT) faceIdx = 0;
  const WfFaceCfg &c = wfState.faces[faceIdx];
  char buf[96];
  snprintf(buf, sizeof(buf), "WF,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u,%u",
           (unsigned)faceIdx, (unsigned)c.pal, (unsigned)c.variant,
           (unsigned)wfState.stageHero, (unsigned)wfState.stageVig,
           (unsigned)c.slots[0], (unsigned)c.slots[1], (unsigned)c.slots[2], (unsigned)c.slots[3],
           (unsigned)c.slots[4], (unsigned)c.slots[5], (unsigned)c.slots[6], (unsigned)c.slots[7]);
  return String(buf);
}

void wfNotifyPhone() {
  pendingWfAck = wfFormatSyncMsg(wfState.activeFace);
}

void wfSyncVehFromLegacy(uint8_t v) {
  if (!wfInited) return;
  wfState.stageHero = wfVehToHero(v);
  wfSaveNvs();
  wfDirty = true;
}

void wfHandleCmd(const String &m) {
  if (!wfInited) wfLoadNvs();
  int v[13] = {0};
  int cnt = sscanf(m.c_str(), "#WF,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
                   &v[0], &v[1], &v[2], &v[3], &v[4], &v[5], &v[6], &v[7],
                   &v[8], &v[9], &v[10], &v[11], &v[12]);
  if (cnt < 5) return;
  uint8_t fi = (uint8_t)constrain(v[0], 0, WF_COUNT - 1);
  wfState.activeFace = fi;
  wfGalleryIdx = fi;
  WfFaceCfg &c = wfState.faces[fi];
  c.pal     = (uint8_t)constrain(v[1], 0, 4);
  c.variant = (uint8_t)constrain(v[2], 0, 3);
  wfState.stageHero = (uint8_t)constrain(v[3], 0, WFH_COUNT - 1);
  wfState.stageVig  = (uint8_t)constrain(v[4], 0, 3);
  for (int i = 0; i < WF_MAX_SLOTS && (5 + i) < cnt; i++) {
    int maxV = (fi == 1 && i == 3) ? (WFM_COUNT - 1) : (WF_COMP_COUNT - 1);
    c.slots[i] = (uint8_t)constrain(v[5 + i], 0, maxV);
  }
  wfSaveNvs();
  wfUiMode = 0;
  wfDirty = true;
  faceDirty = true;
  pendingWfAck = wfFormatSyncMsg(fi);
}

void wfHandleTodayCmd(const String &m) {
  int km10 = 0, mn = 0, kc = 0, tr = 0, hdg = wfHeadingDeg, sr = wfSunriseMin, ss = wfSunsetMin;
  int cnt = sscanf(m.c_str(), "#TODAY,%d,%d,%d,%d,%d,%d,%d", &km10, &mn, &kc, &tr, &hdg, &sr, &ss);
  if (cnt >= 4) {
    wfTodayKm10 = max(0, km10);
    wfTodayMin  = max(0, mn);
    wfTodayKcal = max(0, kc);
    wfTodayTrips = max(0, tr);
    if (cnt >= 5 && hdg >= 0 && hdg < 360) wfHeadingDeg = hdg;
    if (cnt >= 6 && sr > 0 && sr < 1440) wfSunriseMin = sr;
    if (cnt >= 7 && ss > 0 && ss < 1440) wfSunsetMin = ss;
    wfDirty = true;
  }
}

bool wfUiActive() { return wfUiMode != 0; }
void wfAbortUi() { if (wfUiMode != 0) { wfUiMode = 0; wfDirty = true; faceDirty = true; } }

// ================= 轻量高速抗锯齿绘图原语 =================
static inline uint16_t wfRgb(uint8_t r, uint8_t g, uint8_t b) {
  return (uint16_t)(((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3));
}

static inline uint16_t wfBlendAlpha(uint16_t dst, uint16_t src, uint8_t a) {
  if (a == 0) return dst;
  if (a >= 255) return src;
  return blend565(dst, src, a);
}

// 缩放 + 可选斜体切变渲染 GA_X / GA_S 抗锯齿字形（高速，不分配内存）
static int wfDrawScaledGlyphs(const GlyphTier &t, const char *s, int cx, int cy,
                              float sx, float sy, float italic, uint16_t col, bool shadow = false) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !s) return 0;
  int rawW = 0;
  int len = (int)strlen(s);
  for (int i = 0; i < len; i++) {
    if (s[i] == ':') rawW += (int)(t.tabAdv * 0.44f);
    else {
      const GlyphRec *r = gaFind(t, s[i]);
      rawW += r ? r->adv : t.spaceAdv;
    }
  }
  const float totW = rawW * sx;
  const float totH = t.capH * sy;
  float pen = cx - totW * 0.5f;
  const float topY = cy - totH * 0.5f;

  for (int i = 0; i < len; i++) {
    char ch = s[i];
    if (ch == ':') {
      float dotX = pen + t.tabAdv * 0.22f * sx;
      float rr = max(2.2f, 4.8f * sx);
      if (shadow) {
        aaDisc(dotX + 2, cy - totH * 0.20f + 2, rr + 1, 0x0000);
        aaDisc(dotX + 2, cy + totH * 0.20f + 2, rr + 1, 0x0000);
      }
      aaDisc(dotX + italic * totH * 0.20f, cy - totH * 0.20f, rr, col);
      aaDisc(dotX - italic * totH * 0.20f, cy + totH * 0.20f, rr, col);
      pen += t.tabAdv * 0.44f * sx;
      continue;
    }
    const GlyphRec *r = gaFind(t, ch);
    if (!r) { pen += t.spaceAdv * sx; continue; }
    const int bpr = (r->w + 1) >> 1;
    const uint8_t *base = t.data + r->off;
    const int dstW = max(1, (int)lroundf(r->w * sx));
    const int dstH = max(1, (int)lroundf(r->h * sy));
    const int x0 = (int)lroundf(pen + r->bx * sx);
    const int y0 = (int)lroundf(topY + r->dy * sy);
    for (int yy = 0; yy < dstH; yy++) {
      int py = y0 + yy;
      if ((unsigned)py >= (unsigned)LCD_HEIGHT) continue;
      int srcY = (yy * r->h) / dstH;
      const uint8_t *row = base + srcY * bpr;
      int shearX = (int)lroundf(italic * ((float)(dstH - yy) - dstH * 0.5f));
      uint16_t *dstRow = fb + (size_t)py * LCD_WIDTH;
      for (int xx = 0; xx < dstW; xx++) {
        int srcX = (xx * r->w) / dstW;
        uint8_t b = row[srcX >> 1];
        uint8_t a = (srcX & 1) ? (b & 0x0F) : (b >> 4);
        if (!a) continue;
        int px = x0 + xx + shearX;
        if ((unsigned)px >= (unsigned)LCD_WIDTH) continue;
        if (shadow && px + 2 < LCD_WIDTH && py + 2 < LCD_HEIGHT) {
          uint16_t &sp = fb[(size_t)(py + 2) * LCD_WIDTH + (px + 2)];
          sp = gaBlend((uint8_t)(a * 3 / 5), 0x0000, sp);
        }
        dstRow[px] = gaBlend(a, col, dstRow[px]);
      }
    }
    pen += r->adv * sx;
  }
  return (int)totW;
}

static void wfDrawArc(float cx, float cy, float r, float thick, float deg0, float deg1, uint16_t col) {
  float span = deg1 - deg0;
  if (fabsf(span) < 0.5f) return;
  int steps = max(4, (int)(fabsf(span) * r * 0.01745f / 2.2f));
  float rad = thick * 0.5f;
  for (int i = 0; i <= steps; i++) {
    float a = (deg0 + span * (float)i / (float)steps) * 0.01745329f;
    aaDisc(cx + cosf(a) * r, cy + sinf(a) * r, rad, col);
  }
}

static void wfDrawDashedCircle(int cx, int cy, int r, uint16_t col) {
  for (int d = 0; d < 360; d += 14) {
    wfDrawArc(cx, cy, r, 3.0f, (float)d, (float)(d + 7), col);
  }
}

static void wfDrawDashedRect(int x, int y, int w, int h, uint16_t col) {
  for (int xx = x; xx < x + w; xx += 12) {
    int l = min(7, x + w - xx);
    gfx->fillRect(xx, y, l, 3, col);
    gfx->fillRect(xx, y + h - 3, l, 3, col);
  }
  for (int yy = y; yy < y + h; yy += 12) {
    int l = min(7, y + h - yy);
    gfx->fillRect(x, yy, 3, l, col);
    gfx->fillRect(x + w - 3, yy, 3, l, col);
  }
}

static void wfFillGlassDisc(int cx, int cy, int r, uint16_t fill, uint8_t alpha, uint16_t rim) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const int r2 = r * r, rIn2 = (r - 2) * (r - 2);
  for (int dy = -r; dy <= r; dy++) {
    int y = cy + dy;
    if ((unsigned)y >= (unsigned)LCD_HEIGHT) continue;
    int span = (int)sqrtf((float)max(0, r2 - dy * dy));
    int x0 = max(0, cx - span), x1 = min(LCD_WIDTH - 1, cx + span);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = x0; x <= x1; x++) {
      int dx = x - cx, d2 = dx * dx + dy * dy;
      if (d2 > rIn2) row[x] = wfBlendAlpha(row[x], rim, 95);
      else row[x] = wfBlendAlpha(row[x], fill, alpha);
    }
  }
}

static void wfFillGlassRect(int x, int y, int w, int h, int rad, uint16_t fill, uint8_t alpha, uint16_t rim) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  int x0 = max(0, x), y0 = max(0, y);
  int x1 = min(LCD_WIDTH - 1, x + w - 1), y1 = min(LCD_HEIGHT - 1, y + h - 1);
  for (int py = y0; py <= y1; py++) {
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int px = x0; px <= x1; px++) {
      int dx = 0, dy = 0;
      if (px < x + rad) dx = (x + rad) - px;
      else if (px > x + w - 1 - rad) dx = px - (x + w - 1 - rad);
      if (py < y + rad) dy = (y + rad) - py;
      else if (py > y + h - 1 - rad) dy = py - (y + h - 1 - rad);
      int d2 = dx * dx + dy * dy;
      if (d2 > rad * rad) continue;
      bool edge = (px == x || px == x + w - 1 || py == y || py == y + h - 1 || (rad > 2 && d2 >= (rad - 1) * (rad - 1)));
      row[px] = wfBlendAlpha(row[px], edge ? rim : fill, edge ? 110 : alpha);
    }
  }
}

// ================= 12 项活插件实时数据抽取 =================
struct WfCompView {
  char shortLb[8];
  char val[12];
  char sub[10];
  uint16_t col;
  float frac;
};

static const char *wfDirLabel(int deg) {
  static const char *D[8] = {"N","NE","E","SE","S","SW","W","NW"};
  return D[((deg + 22) % 360) / 45];
}

static void wfBuildComp(uint8_t id, WfCompView &v) {
  v.shortLb[0] = v.val[0] = v.sub[0] = 0;
  v.col = 0x3DFD; v.frac = 0.5f;
  switch (id) {
    case WFC_WEATHER:
      strcpy(v.shortLb, "TEMP"); v.col = 0xFDE4; // 琥珀金
      if (wxHave) {
        snprintf(v.val, sizeof(v.val), "%d", wxTemp);
        int lo = wxTemp - 4, hi = wxTemp + 4;
        if (wxN > 0) {
          lo = wxHourly ? wxFh[0] : wxFl[0]; hi = wxFh[0];
          for (int i = 0; i < wxN; i++) {
            int tlo = wxHourly ? wxFh[i] : wxFl[i];
            if (tlo < lo) lo = tlo;
            if (wxFh[i] > hi) hi = wxFh[i];
          }
        }
        snprintf(v.sub, sizeof(v.sub), "%d/%d", lo, hi);
        v.frac = constrain((float)(wxTemp - lo) / (float)max(1, hi - lo), 0.12f, 0.96f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "WX"); v.frac = 0.0f; }
      break;
    case WFC_RAIN: {
      strcpy(v.shortLb, "RAIN"); v.col = 0x3DFD;
      int pk = 0;
      for (int i = 0; i < wxRainN && i < 24; i++) if (wxRain[i] > pk) pk = wxRain[i];
      if (wxRainN > 0) {
        int pct = min(100, pk > 0 ? max(15, pk / 3) : 0);
        snprintf(v.val, sizeof(v.val), "%d%%", pct);
        strcpy(v.sub, pk > 0 ? "2H" : "DRY");
        v.frac = pct / 100.0f;
      } else if (wxHave && wxHourly && wxN > 0) {
        snprintf(v.val, sizeof(v.val), "%d%%", wxFl[0]);
        strcpy(v.sub, "1H"); v.frac = constrain(wxFl[0] / 100.0f, 0.0f, 1.0f);
      } else { strcpy(v.val, "0%"); strcpy(v.sub, "DRY"); v.frac = 0.05f; }
      break;
    }
    case WFC_AQI:
      strcpy(v.shortLb, "AQI");
      if (wxAQI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxAQI);
        if (wxAQI <= 50) { strcpy(v.sub, "GOOD"); v.col = 0x262B; }
        else if (wxAQI <= 100) { strcpy(v.sub, "MOD"); v.col = 0xFDE4; }
        else { strcpy(v.sub, "POOR"); v.col = 0xFA23; }
        v.frac = constrain(wxAQI / 200.0f, 0.08f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "AIR"); v.col = 0x262B; v.frac = 0.0f; }
      break;
    case WFC_UVI:
      strcpy(v.shortLb, "UVI"); v.col = 0xFCE0;
      if (wxUVI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxUVI);
        strcpy(v.sub, wxUVI <= 2 ? "LOW" : wxUVI <= 5 ? "MOD" : "HIGH");
        v.frac = constrain(wxUVI / 11.0f, 0.08f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "UV"); v.frac = 0.0f; }
      break;
    case WFC_COMPASS:
      strcpy(v.shortLb, wfDirLabel(wfHeadingDeg));
      snprintf(v.val, sizeof(v.val), "%d", wfHeadingDeg);
      if (cyc.eleM != 0) snprintf(v.sub, sizeof(v.sub), "%dm", cyc.eleM);
      else strcpy(v.sub, "DEG");
      v.col = 0xFA23; v.frac = wfHeadingDeg / 360.0f;
      break;
    case WFC_SUN: {
      int Y, Mo, D, H, Mi, S;
      int curM = 12 * 60;
      if (clkSyncMs) { clkNow(Y, Mo, D, H, Mi, S); curM = H * 60 + Mi; }
      bool toSet = (curM >= wfSunriseMin && curM < wfSunsetMin);
      int tgt = toSet ? wfSunsetMin : wfSunriseMin;
      strcpy(v.shortLb, toSet ? "SET" : "RISE");
      snprintf(v.val, sizeof(v.val), "%02d:%02d", tgt / 60, tgt % 60);
      strcpy(v.sub, "SUN");
      v.col = 0xFCA7;
      v.frac = toSet ? constrain((float)(curM - wfSunriseMin) / (float)max(60, wfSunsetMin - wfSunriseMin), 0.05f, 0.98f) : 0.25f;
      break;
    }
    case WFC_RINGS:
      strcpy(v.shortLb, "RIDE");
      snprintf(v.val, sizeof(v.val), "%.1f", wfTodayKm10 / 10.0f);
      strcpy(v.sub, "KM");
      v.col = 0xF889; v.frac = constrain(wfTodayKm10 / 300.0f, 0.05f, 1.0f);
      break;
    case WFC_TPMS:
      strcpy(v.shortLb, "TPMS");
      if (tpValid) {
        snprintf(v.val, sizeof(v.val), "%d", tpFrontKpa);
        snprintf(v.sub, sizeof(v.sub), "R%d", tpRearKpa);
        bool warn = (tpFrontKpa < 180 || tpRearKpa < 180 || tpFrontTemp > 60 || tpRearTemp > 60);
        v.col = warn ? 0xF800 : 0x262B;
        v.frac = constrain(tpFrontKpa / 300.0f, 0.15f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "KPA"); v.col = 0x262B; v.frac = 0.0f; }
      break;
    case WFC_MUSIC:
      strcpy(v.shortLb, musicPlaying ? "PLAY" : "MUS");
      strcpy(v.val, musicPlaying ? "ON" : (musicHave ? "II" : "--"));
      strcpy(v.sub, musicPlaying ? "LIVE" : "TAP");
      v.col = 0x3DFD; v.frac = musicPlaying ? 0.72f : 0.15f;
      break;
    case WFC_HR:
      strcpy(v.shortLb, "BPM");
      if (cyc.hr > 0) {
        snprintf(v.val, sizeof(v.val), "%d", cyc.hr);
        snprintf(v.sub, sizeof(v.sub), "Z%d", cyc.zone);
        v.col = cycZoneColor(cyc.zone);
        v.frac = constrain((cyc.hr - 50) / 140.0f, 0.1f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "HR"); v.col = 0xF9CC; v.frac = 0.0f; }
      break;
    case WFC_BATTERY:
      strcpy(v.shortLb, "BAT");
      if (batPct >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", batPct);
        strcpy(v.sub, "%");
        v.col = batPct <= 15 ? 0xF800 : (batPct <= 35 ? 0xFCE0 : 0x4EE8);
        v.frac = constrain(batPct / 100.0f, 0.05f, 1.0f);
      } else { strcpy(v.val, "USB"); strcpy(v.sub, "PWR"); v.col = 0x4EE8; v.frac = 1.0f; }
      break;
    case WFC_LEAN: {
      strcpy(v.shortLb, "LEAN");
      float gv = liveG();
      int ld = (int)lroundf(fabsf(leanDeg));
      snprintf(v.val, sizeof(v.val), "%d", ld);
      snprintf(v.sub, sizeof(v.sub), "%.1fG", gv);
      v.col = 0xC43F; v.frac = constrain(ld / 45.0f, 0.06f, 1.0f);
      break;
    }
    default: break;
  }
}

// ================= 共享复杂功能圆盘 / 边角弧 / 微胶囊 =================
static void wfDrawCompCircle(int cx, int cy, int r, uint8_t compId, uint16_t monoCol, bool glass) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t col = monoCol ? monoCol : v.col;
  wfFillGlassDisc(cx, cy, r, glass ? 0x0842 : 0x10A3, glass ? 185 : 235, 0x39E7);

  if (compId == WFC_RINGS) {
    const uint16_t rc[3] = { monoCol ? monoCol : (uint16_t)0xF889,
                             monoCol ? monoCol : (uint16_t)0x9745,
                             monoCol ? monoCol : (uint16_t)0x06DF };
    const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.08f, 1.0f),
                          constrain(wfTodayMin  / 60.0f,  0.08f, 1.0f),
                          constrain(wfTodayKcal / 500.0f, 0.08f, 1.0f) };
    const float rr[3] = { r * 0.72f, r * 0.50f, r * 0.28f };
    for (int i = 0; i < 3; i++) {
      wfDrawArc(cx, cy, rr[i], max(3.5f, r * 0.14f), -90.0f, 269.0f, 0x2124);
      wfDrawArc(cx, cy, rr[i], max(3.5f, r * 0.14f), -90.0f, -90.0f + 358.0f * rf[i], rc[i]);
    }
    return;
  }

  float arcR = r - 3.0f;
  wfDrawArc(cx, cy, arcR, 4.0f, 135.0f, 405.0f, 0x2965);
  if (v.frac > 0.01f) wfDrawArc(cx, cy, arcR, 4.0f, 135.0f, 135.0f + 270.0f * v.frac, col);

  printCentered(String(v.shortLb), cx, cy - r * 52 / 100, 1, col);
  int valLen = (int)strlen(v.val);
  if (valLen <= 3 && r >= 32 && v.val[0] >= '0' && v.val[0] <= '9') {
    drawGlyphText(GA_B, String(v.val), cx, cy - 9, C_WHITE, GA_CENTER);
  } else {
    printCentered(String(v.val), cx, cy - 7, valLen <= 3 ? 2 : 1, C_WHITE);
  }
  printCentered(String(v.sub), cx, cy + r * 36 / 100, 1, 0x9CF3);
}

static void wfDrawCornerArc(uint8_t quad, uint8_t compId, uint16_t monoCol) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t col = monoCol ? monoCol : v.col;
  static const float A0[4] = { 196, 288, 108, 16 };
  static const float A1[4] = { 252, 344, 164, 72 };
  static const int16_t LX[4] = { 84, 382, 84, 382 };
  static const int16_t LY[4] = { 96, 96, 370, 370 };
  wfDrawArc(CX, CX, 214.0f, 8.0f, A0[quad], A1[quad], 0x2945);
  if (v.frac > 0.01f) wfDrawArc(CX, CX, 214.0f, 8.0f, A0[quad], A0[quad] + (A1[quad] - A0[quad]) * v.frac, col);
  printCentered(String(v.shortLb), LX[quad], LY[quad] - 14, 1, col);
  printCentered(String(v.val), LX[quad], LY[quad] + 2, 2, C_WHITE);
}

static void wfDrawCompPill(int x, int y, int w, int h, uint8_t compId, uint16_t monoCol) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t col = monoCol ? monoCol : v.col;
  wfFillGlassRect(x, y, w, h, h / 2, 0x10A3, 215, 0x39E7);
  String s = String(v.shortLb) + " " + String(v.val);
  printCentered(s, x + w / 2, y + h / 2 - 4, 1, col);
}

static void wfDrawHands(int cx, int cy, int r, int H, int Mi, int S, uint16_t secCol) {
  float ah = ((H % 12) + Mi / 60.0f) * 0.52359878f - 1.5707963f;
  float am = (Mi + S / 60.0f) * 0.10471976f - 1.5707963f;
  float as = S * 0.10471976f - 1.5707963f;
  // 暗影描边 + 亮白指针（高对比）
  int hx = cx + (int)(r * 0.56f * cosf(ah)), hy = cy + (int)(r * 0.56f * sinf(ah));
  int mx = cx + (int)(r * 0.84f * cosf(am)), my = cy + (int)(r * 0.84f * sinf(am));
  int sx = cx + (int)(r * 0.94f * cosf(as)), sy = cy + (int)(r * 0.94f * sinf(as));
  int tx = cx - (int)(26.0f * cosf(as)),     ty = cy - (int)(26.0f * sinf(as));
  thickLine(cx, cy, hx, hy, 12, 0x0000);
  thickLine(cx, cy, hx, hy, 8,  C_WHITE);
  thickLine(cx, cy, mx, my, 9,  0x0000);
  thickLine(cx, cy, mx, my, 5,  C_WHITE);
  thickLine(tx, ty, sx, sy, 3,  secCol);
  aaDisc(cx, cy, 8, secCol);
  aaDisc(cx, cy, 3, C_BLACK);
}

// 方案 A：顶部/底部/OLED 边缘柔和暗角（仅在自定义壁纸或动态背景上叠，保证白字始终清晰）
static void wfApplyStageVignette(uint8_t level) {
  if (level == 0) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  static const int TOP_A[4] = { 0, 95, 148, 200 };
  static const int BOT_A[4] = { 0, 120, 175, 224 };
  const int topMax = TOP_A[min((int)level, 3)];
  const int botMax = BOT_A[min((int)level, 3)];
  for (int y = 0; y < 146; y++) {
    int a = topMax * (146 - y) / 146;
    if (a <= 4) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    uint32_t k = 256 - a;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      uint32_t r = ((c >> 11) & 31) * k >> 8;
      uint32_t g = ((c >> 5) & 63) * k >> 8;
      uint32_t b = (c & 31) * k >> 8;
      row[x] = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
  for (int y = 300; y < LCD_HEIGHT; y++) {
    int a = botMax * (y - 300) / (LCD_HEIGHT - 300);
    if (a <= 4) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    uint32_t k = 256 - a;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      uint32_t r = ((c >> 11) & 31) * k >> 8;
      uint32_t g = ((c >> 5) & 63) * k >> 8;
      uint32_t b = (c & 31) * k >> 8;
      row[x] = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
}

// ================= 12 款纯黑 / 极夜 AMOLED 表盘核心绘制 =================
static void wfRenderFace(uint8_t idx, unsigned long now) {
  if (idx >= WF_COUNT) idx = 0;
  const WfFaceCfg &c = wfState.faces[idx];
  const WfPalette &pal = WF_PALS[c.pal % 5];

  int Y = 2026, Mo = 12, D = 29, H = 10, Mi = 9, S = 0;
  bool hasClk = (clkSyncMs != 0);
  if (hasClk) clkNow(Y, Mo, D, H, Mi, S);
  char timeStr[8], hhStr[4], mmStr[4], dateStr[20];
  if (hasClk) {
    snprintf(timeStr, sizeof(timeStr), "%02d:%02d", H, Mi);
    snprintf(hhStr, sizeof(hhStr), "%02d", H);
    snprintf(mmStr, sizeof(mmStr), "%02d", Mi);
    csDateText(dateStr, sizeof(dateStr), Y, Mo, D);
  } else {
    strcpy(timeStr, "--:--"); strcpy(hhStr, "--"); strcpy(mmStr, "--"); strcpy(dateStr, "SYNC PHONE");
  }

  // 除表盘 0「动效与壁纸」外，全部纯黑 OLED 起底
  if (idx != 0) gfx->fillScreen(C_BLACK);

  switch (idx) {
    // -------- 0: 动效与壁纸（方案 A：自定义壁纸 > 动态背景 > 纯黑 OLED） --------
    case 0: {
      if (dynBgActive()) dynBgRenderFrame(now);
      zbgRect(0, 0, LCD_WIDTH, LCD_HEIGHT);

      bool online = shownConn;
      unsigned long animNow = now;
      static unsigned long wfLpFreeze = 0;
      if (lpModeOn) { if (!wfLpFreeze) wfLpFreeze = now; animNow = wfLpFreeze; }
      else wfLpFreeze = 0;

      // 中央主角（先画精灵，再叠顶/底暗角与时钟/3圆槽，避免塞尔达场景带擦掉顶/底元素）
      if (wfState.stageHero == WFH_ZELDA) {
        if (online) drawZeldaOnline(animNow);
        else drawZeldaOffline(animNow);
      } else if (wfState.stageHero == WFH_GTA) {
        drawGtaCenter(animNow, online);
      } else if (wfState.stageHero == WFH_SHENHUA) {
        drawShenhuaCenter(animNow, online);
      } else if (wfState.stageHero == WFH_COMBO) {
        if (comboUseBuiltin) drawComboBuiltin(animNow, online);
        else drawRiderPixel(animNow, online);
      } else if (wfState.stageHero == WFH_CUSTOM) {
        if (cspReady()) drawCustomCenter(animNow, online);
        else drawRiderPixel(animNow, online);
      }

      if (bgCustomOn || dynBgActive()) wfApplyStageVignette(wfState.stageVig);

      // 顶部时间与日期
      const bool bigClk = (c.variant & 1) != 0;
      String topSub = String(dateStr) + (online ? " * READY" : " * OFFLINE");
      printCentered(topSub, CX, bigClk ? 44 : 38, 1, online ? pal.pri : C_GREY);
      if (hasClk) {
        wfDrawScaledGlyphs(GA_X, timeStr, CX, bigClk ? 106 : 88,
                           bigClk ? 0.86f : 0.64f, bigClk ? 0.86f : 0.64f, 0.0f, C_WHITE, true);
      } else {
        printCentered("--:--", CX, 66, 6, C_GREY);
      }

      // 底部 3 枚毛玻璃活插件
      wfDrawCompCircle(132, 362, 36, c.slots[0], 0, true);
      wfDrawCompCircle(233, 378, 36, c.slots[1], 0, true);
      wfDrawCompCircle(334, 362, 36, c.slots[2], 0, true);
      break;
    }

    // -------- 1: Modular Ultra (120 格精细外圈 + 7 槽) --------
    case 1: {
      uint16_t pri = (c.variant & 1) ? WF_PALS[1].pri : pal.pri;
      for (int i = 0; i < 120; i++) {
        float a = (i * 3.0f - 90.0f) * 0.01745329f;
        bool maj = (i % 5 == 0);
        int r0 = maj ? 214 : 220;
        gfx->drawLine(CX + (int)(r0 * cosf(a)), CX + (int)(r0 * sinf(a)),
                      CX + (int)(228 * cosf(a)), CX + (int)(228 * sinf(a)),
                      maj ? pri : 0x3186);
      }
      // 实时秒标高亮
      if (hasClk) {
        float sa = (S * 6.0f - 90.0f) * 0.01745329f;
        aaDisc(CX + cosf(sa) * 221.0f, CX + sinf(sa) * 221.0f, 4.0f, C_WHITE);
      }
      wfDrawCompCircle(146, 98, 30, c.slots[0], pri, false);
      wfDrawCompCircle(233, 86, 30, c.slots[1], pri, false);
      wfDrawCompCircle(320, 98, 30, c.slots[2], pri, false);

      if (hasClk) wfDrawScaledGlyphs(GA_X, timeStr, CX, 166, 0.82f, 0.82f, 0.0f, pri, false);
      else printCentered("--:--", CX, 146, 6, pri);

      // 中央宽幅槽（柱图 / 播控 / 指南针 / 迷你动画）
      wfFillGlassRect(74, 214, 318, 90, 18, 0x0842, 235, pri);
      uint8_t mid = c.slots[3];
      if (mid == WFM_MUSIC) {
        if (imgs[5].showW > 0) drawTextImgC(5, 228, 0xEE, C_WHITE);
        else printCentered(musicPlaying ? "NOW PLAYING" : "MUSIC READY", CX, 234, 2, C_WHITE);
        gfx->fillRect(108, 276, 250, 5, 0x2945);
        gfx->fillRect(108, 276, musicPlaying ? 165 : 40, 5, pri);
      } else if (mid == WFM_COMPASS) {
        char cb[28]; snprintf(cb, sizeof(cb), "%s  %d DEG  ELE %dm", wfDirLabel(wfHeadingDeg), wfHeadingDeg, cyc.eleM);
        printCentered(String(cb), CX, 234, 2, pri);
        for (int x = 96; x <= 370; x += 14) {
          int h = ((x - 96) % 56 == 0) ? 18 : 9;
          gfx->fillRect(x, 286 - h, 2, h, (x == 236) ? C_WHITE : 0x5AEB);
        }
      } else if (mid == WFM_ANIM_ZELDA) {
        bool slash = (now / Z_ONLINE_FRAME_MS) % 2;
        const uint16_t *rgb = slash ? Z_ON_SLASH_RGB : Z_ON_RAISE_RGB;
        const uint8_t *mk = slash ? Z_ON_SLASH_MASK : Z_ON_RAISE_MASK;
        int dy = (int)lroundf(2.0f * sinf((now % 2600) / 2600.0f * 6.2831853f));
        zBlit(CX - Z_ON_RAISE_W / 2 - 42, 231 + dy, Z_ON_RAISE_W, Z_ON_RAISE_H, rgb, mk, 1);
        printCentered("ZELDA 40TH", CX + 44, 244, 2, 0x3DFD);
        printCentered(shownConn ? "LINK READY" : "STANDBY", CX + 44, 268, 1, 0x9CF3);
      } else if (mid == WFM_ANIM_GTA) {
        printCentered("GTA VI CHASE", CX, 238, 2, 0xF396);
        int ph = (int)((now / 40) % 240);
        gfx->fillRect(96, 274, 274, 4, 0x2104);
        gfx->fillRoundRect(96 + ph, 270, 34, 10, 4, 0xF396);
      } else if (mid == WFM_ANIM_SHENHUA) {
        printCentered("SHENHUA FC", CX, 238, 2, 0x3DFD);
        int ph = (int)((now / 50) % 240);
        gfx->fillRect(96, 274, 274, 4, 0x1147);
        gfx->fillRoundRect(96 + ph, 270, 34, 10, 4, 0x3DFD);
      } else if (mid == WFM_BAR_RAIN) {
        printCentered("2H PRECIPITATION", CX, 222, 1, 0x3DFD);
        int nBars = (wxRainN > 0) ? min(12, wxRainN) : 12;
        int pk = 10;
        for (int i = 0; i < nBars; i++) if (wxRainN > 0 && wxRain[i * 2 % wxRainN] > pk) pk = wxRain[i * 2 % wxRainN];
        for (int i = 0; i < 12; i++) {
          int raw = (wxRainN > 0) ? max(0, wxRain[(i * wxRainN) / 12]) : ((i == 3 || i == 4) ? 20 : 4);
          int bh = max(6, min(52, raw * 52 / pk));
          gfx->fillRoundRect(94 + i * 24, 294 - bh, 14, bh, 3, 0x3DFD);
        }
      } else {
        printCentered(cyc.hr > 0 ? "HEART RATE TREND" : "ALT / ACTIVITY", CX, 222, 1, pri);
        for (int i = 0; i < 12; i++) {
          int v = (cyc.hrHistN > 0) ? cyc.hrHist[(i * cyc.hrHistN) / 12] : (82 + ((i * 19 + 7) % 58));
          int bh = constrain((v - 55) / 2, 10, 54);
          gfx->fillRoundRect(94 + i * 24, 294 - bh, 14, bh, 3, pri);
        }
      }

      wfDrawCompCircle(142, 356, 34, c.slots[4], pri, false);
      wfDrawCompCircle(233, 372, 34, c.slots[5], pri, false);
      wfDrawCompCircle(324, 356, 34, c.slots[6], pri, false);
      break;
    }

    // -------- 2: Infograph 图文暗夜（纯矢量免烘焙底图 + 8 槽） --------
    case 2: {
      uint16_t mono = (c.variant & 1) ? 0xE73C : 0;
      for (int i = 0; i < 60; i++) {
        float a = (i * 6.0f - 90.0f) * 0.01745329f;
        bool maj = (i % 5 == 0);
        int r0 = maj ? 174 : 182;
        gfx->drawLine(CX + (int)(r0 * cosf(a)), CX + (int)(r0 * sinf(a)),
                      CX + (int)(192 * cosf(a)), CX + (int)(192 * sinf(a)),
                      maj ? 0xCE59 : 0x4208);
      }
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], mono);
      wfDrawCompCircle(233, 146, 34, c.slots[4], mono, false);
      wfDrawCompCircle(146, 233, 36, c.slots[5], mono, false);
      wfDrawCompCircle(320, 233, 36, c.slots[6], mono, false);
      wfDrawCompCircle(233, 320, 34, c.slots[7], mono, false);
      wfDrawHands(CX, CX, 186, H, Mi, S, mono ? mono : 0xFA23);
      break;
    }

    // -------- 3: Wayfinder 暗夜寻路者（点中心切指南针/刻度 + 5 槽） --------
    case 3: {
      bool compMode = (c.variant & 1) != 0;
      uint16_t pri = pal.pri;
      wfDrawArc(CX, CX, 184.0f, 20.0f, 0.0f, 359.0f, compMode ? pri : 0x39E7);
      aaDisc(CX, CX, 168, 0x0841);
      static const char *CL[4] = {"N","E","S","W"};
      static const char *TL[4] = {"60","15","30","45"};
      for (int i = 0; i < 4; i++) {
        float a = (i * 90.0f - 90.0f - (compMode ? (float)wfHeadingDeg : 0.0f)) * 0.01745329f;
        int tx = CX + (int)(184 * cosf(a)), ty = CX + (int)(184 * sinf(a)) - 6;
        printCentered(String(compMode ? CL[i] : TL[i]), tx, ty, 2, (i == 0 && compMode) ? C_WHITE : C_BLACK);
      }
      if (compMode) {
        char hb[16]; snprintf(hb, sizeof(hb), "%s %d", wfDirLabel(wfHeadingDeg), wfHeadingDeg);
        printCentered(String(hb), CX, 134, 2, pri);
      } else {
        printCentered(String(dateStr), CX, 136, 1, 0xAD55);
      }
      wfDrawCornerArc(0, c.slots[0], pri);
      wfDrawCornerArc(1, c.slots[1], pri);
      wfDrawCompCircle(162, 233, 32, c.slots[2], pri, false);
      wfDrawCompCircle(304, 233, 32, c.slots[3], pri, false);
      wfDrawCompCircle(233, 300, 30, c.slots[4], pri, false);
      wfDrawHands(CX, CX, 162, H, Mi, S, pri);
      break;
    }

    // -------- 4: Hermès 爱马仕暗夜（Lucky Horse / 黑橙斜拼 + 2 槽） --------
    case 4: {
      const uint16_t H_ORG = 0xF2A2;
      if (c.variant & 1) {
        // 暗夜炭黑 × 爱马仕橙斜拼
        gfx->fillScreen(0x0841);
        gfx->fillTriangle(0, 310, 466, 140, 466, 260, H_ORG);
        gfx->fillTriangle(0, 310, 466, 260, 0, 430, H_ORG);
        printCentered("HERMES", CX, 136, 2, C_WHITE);
        printCentered("PARIS",  CX, 158, 1, 0xCE79);
        for (int i = 1; i <= 12; i++) {
          float a = (i * 30.0f - 90.0f) * 0.01745329f;
          printCentered(String(i), CX + (int)(190 * cosf(a)), CX + (int)(190 * sinf(a)) - 7, 2, C_WHITE);
        }
      } else {
        // 纯黑 OLED 幸运马（会眨眼）
        gfx->fillTriangle(156, 420, 192, 232, 318, 420, H_ORG);
        gfx->fillTriangle(192, 232, 286, 166, 318, 420, H_ORG);
        gfx->fillTriangle(108, 224, 176, 152, 222, 148, H_ORG);
        gfx->fillTriangle(108, 224, 222, 148, 192, 232, H_ORG);
        gfx->fillTriangle(176, 152, 200, 112, 222, 148, H_ORG); // 耳朵
        gfx->fillTriangle(108, 224, 132, 268, 192, 232, H_ORG); // 嘴吻
        // 眨眼
        bool blink = ((now / 3200) % 4 == 0) && ((now % 3200) < 160);
        if (blink) gfx->fillRect(168, 196, 18, 4, C_BLACK);
        else aaDisc(177, 198, 6, C_BLACK);
        // 蓝马蹄铁 + 绿四叶草
        wfDrawArc(220, 344, 24.0f, 8.0f, 40.0f, 320.0f, 0x231D);
        aaDisc(148, 344, 14, 0x262B);
        printCentered("HERMES", 296, 386, 1, 0xCE79);
      }
      wfDrawCompCircle(112, 112, 34, c.slots[0], 0, true);
      wfDrawCompCircle(354, 112, 34, c.slots[1], 0, true);
      wfDrawHands(CX, CX, 172, H, Mi, S, H_ORG);
      break;
    }

    // -------- 5: Nike Globe 3D 线框地球 / 荧光双翼（4 弧） --------
    case 5: {
      uint16_t nk = pal.nike;
      if (c.variant & 1) {
        // Nike 纯黑荧光双翼
        thickLine(88, 270, 188, 294, 14, nk);
        thickLine(188, 294, 346, 174, 12, nk);
        thickLine(152, 196, 202, 208, 7, nk);
        thickLine(202, 208, 270, 152, 6, nk);
        wfDrawScaledGlyphs(GA_X, hhStr, 304, 246, 0.92f, 0.92f, 0.16f, C_WHITE, false);
        wfDrawScaledGlyphs(GA_X, mmStr, 292, 336, 0.92f, 0.92f, 0.16f, C_WHITE, false);
      } else {
        // 深蓝星穹渐隐纯黑 + 3D 线框地球仪自转
        aaDisc(CX, CX, 174, 0x08A4);
        aaDisc(CX, CX, 146, 0x1147);
        aaDisc(CX, CX, 134, 0x11A9);
        gfx->drawCircle(CX, CX, 134, 0x4A69);
        float ph = (now % 16000) / 16000.0f * 3.14159f;
        for (int m = -3; m <= 3; m++) {
          float rx = fabsf(sinf(ph + m * 0.45f)) * 134.0f;
          for (int deg = 0; deg < 360; deg += 10) {
            float a0 = deg * 0.01745f, a1 = (deg + 10) * 0.01745f;
            gfx->drawLine(CX + (int)(rx * cosf(a0)), CX + (int)(134 * sinf(a0)),
                          CX + (int)(rx * cosf(a1)), CX + (int)(134 * sinf(a1)), 0x3A2C);
          }
        }
        for (int dy = -90; dy <= 90; dy += 45) {
          int w = (int)sqrtf(max(0.0f, 134.0f * 134.0f - (float)(dy * dy)));
          gfx->drawFastHLine(CX - w, CX + dy, w * 2, 0x3A2C);
        }
        wfDrawScaledGlyphs(GA_X, hhStr, CX, CX - 42, 0.88f, 0.88f, 0.16f, C_WHITE, true);
        wfDrawScaledGlyphs(GA_X, mmStr, CX, CX + 44, 0.88f, 0.88f, 0.16f, C_WHITE, true);
      }
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], nk);
      break;
    }

    // -------- 6: Solar Analog 暗夜日晷（2 微窗） --------
    case 6: {
      float ang = ((H + Mi / 60.0f) / 24.0f + c.variant * 0.25f) * 6.2831853f;
      int sx = CX + (int)(74 * cosf(ang)), sy = CX + (int)(74 * sinf(ang));
      aaDisc(CX, CX, 224, 0x0044);
      aaDisc(sx, sy, 155, 0x092A);
      aaDisc(sx, sy, 102, 0x1A52);
      aaDisc(sx, sy, 52,  0x3B9B);
      // 柔和黑框收边融入圆屏
      wfDrawArc(CX, CX, 226.0f, 16.0f, 0.0f, 359.0f, C_BLACK);
      for (int i = 0; i < 12; i++) {
        float a = i * 30.0f * 0.01745329f;
        gfx->drawLine(CX + (int)(178 * cosf(a)), CX + (int)(178 * sinf(a)),
                      CX + (int)(208 * cosf(a)), CX + (int)(208 * sinf(a)), 0xB5F9);
      }
      wfDrawCompPill(174, 120, 118, 32, c.slots[0], 0x967F);
      wfDrawCompPill(174, 318, 118, 32, c.slots[1], 0x967F);
      wfDrawHands(CX, CX, 186, H, Mi, S, 0x3DFD);
      break;
    }

    // -------- 7: GMT 百事圈 / 雪碧圈双时区（2 子盘） --------
    case 7: {
      bool sprite = (c.variant & 1) != 0;
      wfDrawArc(CX, CX, 206.0f, 30.0f, 180.0f, 360.0f, sprite ? 0x12A5 : 0x19D1);
      wfDrawArc(CX, CX, 206.0f, 30.0f, 0.0f,   180.0f, sprite ? 0x0841 : 0x98C3);
      aaDisc(CX, CX, 188, C_BLACK);
      for (int i = 0; i < 12; i++) {
        float a = (i * 30.0f - 90.0f) * 0.01745329f;
        int lx = CX + (int)(206 * cosf(a)), ly = CX + (int)(206 * sinf(a)) - 4;
        if (i % 2 == 0) printCentered(String(i == 0 ? 24 : i * 2), lx, ly, 1, C_WHITE);
        aaDisc(CX + cosf(a) * 164.0f, CX + sinf(a) * 164.0f, (i % 3 == 0) ? 7.0f : 4.0f, 0xE73C);
      }
      // 3点日历窗
      wfFillGlassRect(310, 219, 44, 28, 6, 0x18C3, 240, 0x6B4D);
      printCentered(String(D), 332, 226, 2, C_WHITE);
      wfDrawCompCircle(148, 233, 34, c.slots[0], 0, false);
      wfDrawCompCircle(233, 314, 34, c.slots[1], 0, false);
      // 24h GMT 副针
      float gAng = ((H + Mi / 60.0f) * 15.0f - 90.0f) * 0.01745329f;
      thickLine(CX, CX, CX + (int)(172 * cosf(gAng)), CX + (int)(172 * sinf(gAng)), 3, 0xFA23);
      wfDrawHands(CX, CX, 174, H, Mi, S, 0xFA23);
      break;
    }

    // -------- 8: California 加利福尼亚（半罗马+半阿拉伯 + 2 槽） --------
    case 8: {
      static const uint16_t BG[3] = { 0x0907, 0x0000, 0x0943 };
      uint16_t base = BG[c.variant % 3];
      aaDisc(CX, CX, 224, base);
      wfDrawArc(CX, CX, 226.0f, 14.0f, 0.0f, 359.0f, C_BLACK);
      static const char *CAL[12] = {"V","I","II","-","4","5","6","7","8","-","X","XI"};
      for (int i = 0; i < 12; i++) {
        float a = (i * 30.0f - 90.0f) * 0.01745329f;
        int tx = CX + (int)(182 * cosf(a)), ty = CX + (int)(182 * sinf(a)) - 10;
        if (i == 0) gfx->fillTriangle(CX - 10, 42, CX + 10, 42, CX, 62, 0xF7DF);
        else printCentered(String(CAL[i]), tx, ty, 3, 0xF7DF);
      }
      wfDrawCompPill(174, 124, 118, 36, c.slots[0], 0xFDE4);
      wfDrawCompCircle(233, 312, 40, c.slots[1], 0, false);
      wfDrawHands(CX, CX, 180, H, Mi, S, 0xFDE4);
      break;
    }

    // -------- 9: Metropolitan 大都会（暗墨绿 + 3 档拉伸数字 + 1 槽） --------
    case 9: {
      aaDisc(CX, CX, 220, pal.metro);
      wfDrawArc(CX, CX, 224.0f, 20.0f, 0.0f, 359.0f, C_BLACK);
      static const float SY[3] = { 0.80f, 1.08f, 1.38f };
      static const float SX[3] = { 1.05f, 0.85f, 0.72f };
      uint8_t st = c.variant % 3;
      for (int i = 1; i <= 12; i++) {
        float a = (i * 30.0f - 90.0f) * 0.01745329f;
        char nb[4]; snprintf(nb, sizeof(nb), "%d", i);
        wfDrawScaledGlyphs(GA_S, nb, CX + (int)(178 * cosf(a)), CX + (int)(178 * sinf(a)),
                           SX[st], SY[st], 0.0f, 0xE75D, false);
      }
      wfDrawCompPill(180, 308, 106, 34, c.slots[0], 0x8775);
      wfDrawHands(CX, CX, 184, H, Mi, S, 0xE73C);
      break;
    }

    // -------- 10: Flux 液态流光 / 撞色巨字（2 微插件） --------
    case 10: {
      if (c.variant & 1) {
        // Numerals Duo 纯黑撞色巨字
        wfDrawScaledGlyphs(GA_X, hhStr, CX, 174, 1.36f, 1.36f, 0.0f, 0xFF31, false);
        wfDrawScaledGlyphs(GA_X, mmStr, CX, 302, 1.36f, 1.36f, 0.0f, pal.pri, false);
      } else {
        // Flux 随秒平滑上升霓虹幕布
        int level = 420 - (S * 340) / 59;
        for (int y = level; y < LCD_HEIGHT; y += 2) {
          uint8_t t = (uint8_t)((y - level) * 200 / max(1, LCD_HEIGHT - level));
          uint16_t rowC = blend565(pal.pri, 0x0842, t);
          gfx->fillRect(0, y, LCD_WIDTH, 2, rowC);
        }
        wfDrawScaledGlyphs(GA_X, hhStr, CX, 172, 1.34f, 1.34f, 0.0f, C_WHITE, true);
        wfDrawScaledGlyphs(GA_X, mmStr, CX, 300, 1.34f, 1.34f, 0.0f, C_WHITE, true);
      }
      wfDrawCompPill(150, 46,  166, 32, c.slots[0], C_WHITE);
      wfDrawCompPill(138, 386, 190, 36, c.slots[1], C_WHITE);
      break;
    }

    // -------- 11: Activity 活力三环（3 圆槽） --------
    case 11: {
      if (hasClk) wfDrawScaledGlyphs(GA_X, timeStr, CX, 86, 0.64f, 0.64f, 0.0f, C_WHITE, false);
      else printCentered("--:--", CX, 66, 6, C_WHITE);
      const uint16_t rc[3] = { 0xF889, 0x9745, 0x06DF };
      const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.08f, 1.0f),
                            constrain(wfTodayMin  / 60.0f,  0.08f, 1.0f),
                            constrain(wfTodayKcal / 500.0f, 0.08f, 1.0f) };
      const float rr[3] = { 92.0f, 66.0f, 40.0f };
      for (int i = 0; i < 3; i++) {
        wfDrawArc(CX, 224, rr[i], 18.0f, -90.0f, 269.0f, 0x2104);
        wfDrawArc(CX, 224, rr[i], 18.0f, -90.0f, -90.0f + 358.0f * rf[i], rc[i]);
      }
      wfDrawCompCircle(128, 356, 36, c.slots[0], 0, false);
      wfDrawCompCircle(233, 372, 36, c.slots[1], 0, false);
      wfDrawCompCircle(338, 356, 36, c.slots[2], 0, false);
      break;
    }
  }
}

// ================= 表盘廊 (wfUiMode==1) & 原地编辑 (wfUiMode==2) 叠层 =================
static void wfDrawGalleryOverlay() {
  uint16_t *fb = gfx->getFramebuffer();
  // 外圈轻压暗 + 青色选中框（r=166），模拟 Apple Watch 缩略表盘廊
  if (fb) {
    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX;
      uint16_t *row = fb + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX;
        int d2 = dx * dx + dy * dy;
        if (d2 > 168 * 168) {
          uint16_t c = row[x];
          row[x] = (uint16_t)((((c >> 11) & 31) >> 2) << 11 | (((c >> 5) & 63) >> 2) << 5 | ((c & 31) >> 2));
        }
      }
    }
  }
  wfDrawArc(CX, CX, 168.0f, 4.0f, 0.0f, 359.0f, 0x3DFD);

  // 顶部表盘名称胶囊
  wfFillGlassRect(126, 22, 214, 38, 19, 0x0842, 235, 0x3DFD);
  char title[28];
  snprintf(title, sizeof(title), "%d/12 %s", (int)wfGalleryIdx + 1, WF_NAMES[wfGalleryIdx]);
  printCentered(String(title), CX, 34, 2, C_WHITE);

  // 左右切换箭头热区
  wfFillGlassDisc(38, CX, 24, 0x10A3, 230, 0x5AEB);
  printCentered("<", 38, CX - 8, 2, C_WHITE);
  wfFillGlassDisc(428, CX, 24, 0x10A3, 230, 0x5AEB);
  printCentered(">", 428, CX - 8, 2, C_WHITE);

  // 底部「EDIT」+「OK」双钮
  wfFillGlassRect(108, 392, 114, 42, 21, 0x18E4, 240, 0x6B4D);
  printCentered("EDIT", 165, 406, 2, C_WHITE);
  wfFillGlassRect(244, 392, 114, 42, 21, 0x1C7F, 245, 0x3DFD);
  printCentered("OK", 301, 406, 2, C_WHITE);
}

static void wfDrawEditOverlay() {
  WfSlotHit hits[WF_MAX_SLOTS];
  int n = 0;
  wfGetSlots(wfGalleryIdx, hits, n);
  for (int i = 0; i < n; i++) {
    if (hits[i].kind == 0) wfDrawDashedCircle(hits[i].x, hits[i].y, hits[i].w + 4, 0x3DFD);
    else wfDrawDashedRect(hits[i].x - 3, hits[i].y - 3, hits[i].w + 6, hits[i].h + 6, 0x3DFD);
  }
  // 表盘 0 额外虚框标出中央主角热区
  if (wfGalleryIdx == 0) wfDrawDashedRect(96, 152, 274, 154, 0xFDE4);

  // 顶部提示胶囊
  wfFillGlassRect(138, 18, 190, 32, 16, 0x0842, 235, 0x3DFD);
  printCentered("TAP SLOT TO EDIT", CX, 30, 1, 0x3DFD);

  // 底部三键：配色 / 风格 / 完成
  wfFillGlassRect(78,  404, 92, 36, 18, 0x18E4, 240, 0x6B4D);
  printCentered("COLOR", 124, 418, 1, C_WHITE);
  wfFillGlassRect(184, 404, 98, 36, 18, 0x18E4, 240, 0x6B4D);
  printCentered("STYLE", 233, 418, 1, C_WHITE);
  wfFillGlassRect(296, 404, 92, 36, 18, 0x1C7F, 245, 0x3DFD);
  printCentered("DONE",  342, 418, 1, C_WHITE);
}

// ================= 主渲染入口（供 HomePage.h drawWaiting / animateCat 调用） =================
void wfDrawStandby(bool force) {
  if (!wfInited) wfLoadNvs();
  if (!onWaitScreen || sliding) return;
  if (touchDown && wfUiMode == 0 && !force) return;

  unsigned long now = millis();
  int Y, Mo, D, H, Mi, S = -1;
  if (clkSyncMs) clkNow(Y, Mo, D, H, Mi, S);

  uint8_t targetFace = (wfUiMode != 0) ? wfGalleryIdx : wfState.activeFace;
  // 需 10fps 的动态表盘：Stage(有动画或动态背景) / Nike 3D地球 / Modular Ultra 迷你动画 / Hermes 眨眼
  bool fastAnim = (targetFace == 0 && (wfState.stageHero != WFH_PURE || dynBgActive()))
               || (targetFace == 5 && !(wfState.faces[5].variant & 1))
               || (targetFace == 1 && wfState.faces[1].slots[3] >= WFM_ANIM_ZELDA)
               || (targetFace == 4 && !(wfState.faces[4].variant & 1));
  unsigned long minInterval = fastAnim ? 100UL : 250UL;
  if (!force && !wfDirty && !fastAnim && S == wfLastSec) return;
  if (!force && !wfDirty && (now - wfLastDrawMs < minInterval)) return;

  wfLastDrawMs = now;
  wfLastSec = S;
  wfDirty = false;

  wfRenderFace(targetFace, now);

  if (wfUiMode == 1) {
    wfDrawGalleryOverlay();
  } else if (wfUiMode == 2) {
    wfDrawEditOverlay();
  } else {
    if (waitSt == WAIT_LOST) {
      drawRedRing();
      printCentered("LINK LOST", CX, 414, 3, C_RED);
    }
    drawPageDots();
  }
  needFlush = true;
}

// ================= 触控交互：0.5s 长按表盘廊 / 滑动切表盘 / 原地编辑 / 快捷跳转 =================
void wfPollHold(unsigned long now, bool still) {
  if (!wfInited) wfLoadNvs();
  if (wfUiMode != 0 || page != 0 || !onWaitScreen || inNav || cycActive() ||
      callOn || pairOn || powerMenuOn || fxOn || saverActive || dragging || sliding) {
    if (!touchDown) wfLongFired = false;
    return;
  }
  if (!touchDown) { wfLongFired = false; return; }
  if (!wfLongFired && still && touchHoldAt && (now - touchHoldAt >= 500UL)) {
    wfLongFired = true;
    wfUiMode = 1;
    wfGalleryIdx = wfState.activeFace;
    wfDirty = true;
    dragAbort();
    wfDrawStandby(true);
  }
}

bool wfHandleSwipe(int dx) {
  if (wfUiMode == 1) {
    if (dx < -30) wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT;
    else if (dx > 30) wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT;
    else return false;
    wfDirty = true;
    wfDrawStandby(true);
    return true;
  }
  return wfUiMode == 2; // 编辑模式下吞掉滑页，防误划
}

bool wfHandleTap(int rawX, int rawY, unsigned long now) {
  (void)now;
  if (!wfInited) wfLoadNvs();
  if (wfLongFired) { wfLongFired = false; return true; }
  if (page != 0 || !onWaitScreen || inNav || cycActive()) return false;

  float vx = (float)rawX - CX, vy = (float)rawY - CX;
  touchVectorToCanvas(vx, vy);
  int x = (int)lroundf(CX + vx), y = (int)lroundf(CX + vy);

  // 模式 1：表盘廊点按
  if (wfUiMode == 1) {
    if (x < 82 && abs(y - CX) < 70) {
      wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT;
      wfDirty = true; wfDrawStandby(true); return true;
    }
    if (x > 384 && abs(y - CX) < 70) {
      wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT;
      wfDirty = true; wfDrawStandby(true); return true;
    }
    if (y >= 382 && x < CX) { // EDIT
      wfUiMode = 2; wfDirty = true; wfDrawStandby(true); return true;
    }
    // OK 或点中心确认应用
    wfState.activeFace = wfGalleryIdx;
    wfSaveNvs(); wfNotifyPhone();
    wfUiMode = 0; wfDirty = true; wfDrawStandby(true);
    return true;
  }

  // 模式 2：原地编辑槽位
  if (wfUiMode == 2) {
    if (y >= 396) {
      WfFaceCfg &c = wfState.faces[wfGalleryIdx];
      if (x < 178) {
        c.pal = (c.pal + 1) % 5;
      } else if (x < 288) {
        c.variant = (c.variant + 1) % ((wfGalleryIdx == 8 || wfGalleryIdx == 9) ? 3 : 2);
      } else {
        wfState.activeFace = wfGalleryIdx;
        wfSaveNvs(); wfNotifyPhone();
        wfUiMode = 0;
      }
      wfDirty = true; wfDrawStandby(true);
      return true;
    }
    // 表盘 0 点中央切主角（纯壁纸/塞尔达/GTA/申花/组合/自定义）
    if (wfGalleryIdx == 0 && x >= 90 && x <= 376 && y >= 150 && y <= 312) {
      wfState.stageHero = (wfState.stageHero + 1) % WFH_COUNT;
      wfDirty = true; wfDrawStandby(true);
      return true;
    }
    WfSlotHit hits[WF_MAX_SLOTS];
    int n = 0;
    wfGetSlots(wfGalleryIdx, hits, n);
    WfFaceCfg &c = wfState.faces[wfGalleryIdx];
    for (int i = 0; i < n; i++) {
      bool hit = false;
      if (hits[i].kind == 0) {
        int dx = x - hits[i].x, dy = y - hits[i].y;
        hit = (dx * dx + dy * dy) <= (hits[i].w + 10) * (hits[i].w + 10);
      } else {
        hit = (x >= hits[i].x - 6 && x <= hits[i].x + hits[i].w + 6 &&
               y >= hits[i].y - 6 && y <= hits[i].y + hits[i].h + 6);
      }
      if (hit) {
        if (hits[i].type == 1) c.slots[i] = (c.slots[i] + 1) % WFM_COUNT;
        else c.slots[i] = (c.slots[i] + 1) % WF_COMP_COUNT;
        wfDirty = true; wfDrawStandby(true);
        return true;
      }
    }
    return true;
  }

  // 模式 0：正常待机点击快捷交互
  // Wayfinder 点中心切换刻度 / 指南针
  if (wfState.activeFace == 3 && (x - CX) * (x - CX) + (y - CX) * (y - CX) <= 95 * 95) {
    wfState.faces[3].variant ^= 1;
    wfSaveNvs(); wfNotifyPhone();
    wfDirty = true; wfDrawStandby(true);
    return true;
  }
  // 点任意插件槽快捷跳功能页（音乐 / 胎压 / G 值）
  WfSlotHit hits[WF_MAX_SLOTS];
  int n = 0;
  wfGetSlots(wfState.activeFace, hits, n);
  const WfFaceCfg &c = wfState.faces[wfState.activeFace];
  for (int i = 0; i < n; i++) {
    bool hit = false;
    if (hits[i].kind == 0) {
      int dx = x - hits[i].x, dy = y - hits[i].y;
      hit = (dx * dx + dy * dy) <= (hits[i].w + 6) * (hits[i].w + 6);
    } else {
      hit = (x >= hits[i].x && x <= hits[i].x + hits[i].w && y >= hits[i].y && y <= hits[i].y + hits[i].h);
    }
    if (!hit) continue;
    uint8_t comp = c.slots[i];
    if (hits[i].type == 1 && comp == WFM_MUSIC) { showPageAnimated(2, 1, 0); return true; }
    if (hits[i].type == 0) {
      if (comp == WFC_MUSIC) { showPageAnimated(2, 1, 0); return true; }
      if (comp == WFC_TPMS)  { showPageAnimated(4, 0, 1); return true; }
      if (comp == WFC_LEAN)  { showPageAnimated(3, 0, -1); return true; }
    }
  }
  return false;
}
