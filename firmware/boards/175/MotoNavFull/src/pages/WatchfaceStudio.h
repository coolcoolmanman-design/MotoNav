#pragma once
// ================= musicA.239 Apple Watch 级高清暗夜 AMOLED 表盘工坊（12 款 + 方案 A 壁纸舞台） =================
// 升级要点：
//   1. 2x 超采样 (932²→466² Lanczos) 影棚级表盘底图（WfArtAssets.h），PSRAM 单缓冲缓存，每帧 memcpy <1.5ms；
//   2. 5 档 4bit 抗锯齿 TTF 字形图集（WfFontAtlas.h），彻底消除一切 5x7 锯齿点阵字；
//   3. 真 SDF 抗锯齿渐变弧、3D 重叠阴影活力三环、带软阴影与夜光芯的立体指针、Wu 亚像素抗锯齿 3D 线框地球。
//
// 协议：
//   下行 #WF,<face 0..11>,<pal 0..4>,<var 0..3>,<hero 0..5>,<vig 0..3>,<s0..s7>
//   下行 #TODAY,<km10>,<min>,<kcal>,<trips>,<hdgDeg>,<srMin>,<ssMin>
//   上行 WF,<face>,<pal>,<var>,<hero>,<vig>,<s0..s7>（双向同步）

#include "../../resources/WfArtAssets.h"
#include "../../resources/WfFontAtlas.h"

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

enum WfMid : uint8_t {
  WFM_BAR_HR       = 0,
  WFM_BAR_RAIN     = 1,
  WFM_MUSIC        = 2,
  WFM_COMPASS      = 3,
  WFM_ANIM_ZELDA   = 4,
  WFM_ANIM_GTA     = 5,
  WFM_ANIM_SHENHUA = 6,
  WFM_COUNT        = 7
};

enum WfHero : uint8_t {
  WFH_PURE    = 0,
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
  uint8_t magic;
  uint8_t version;
  uint8_t activeFace;
  uint8_t stageHero;
  uint8_t stageVig;
  uint8_t reserved[3];
  WfFaceCfg faces[WF_COUNT];
};

struct WfSlotHit {
  int16_t x, y, w, h;
  uint8_t kind;  // 0=circle, 1=rect
  uint8_t type;  // 0=comp, 1=mid(Ultra)
};

struct WfPalette {
  uint16_t pri, sec, metro, cali, nike;
};

static const WfPalette WF_PALS[5] = {
  { 0xFA23, 0xFC47, 0x11C4, 0x0907, 0xFAC3 },  // 0 Ultra 红橙
  { 0x3DFD, 0x847F, 0x0927, 0x0862, 0x3DFD },  // 1 极光冰蓝
  { 0xCFE0, 0x269D, 0x1143, 0x1143, 0xCFE0 },  // 2 Nike 荧光绿
  { 0xF2A2, 0xE655, 0x28A3, 0x20A1, 0xF396 },  // 3 爱马仕暗橙
  { 0xE73C, 0x9517, 0x0862, 0x0841, 0xF7DF }   // 4 钛金纯银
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

// PSRAM 高清底图单缓冲缓存（仅切表盘/变体时解码一次）
static uint16_t *wfBaseBuf = nullptr;
static uint32_t wfBaseKey = 0xFFFFFFFFu;

// 今日骑行三环 & 日出日落/指南针数据（#TODAY）
static int wfTodayKm10  = 0;
static int wfTodayMin   = 0;
static int wfTodayKcal  = 0;
static int wfTodayTrips = 0;
static int wfHeadingDeg = 45;
static int wfSunriseMin = 6 * 60 + 48;
static int wfSunsetMin  = 17 * 60 + 12;

String pendingWfAck = "";

// ================= 默认配置 & NVS =================
static void wfInitFaceDefault(uint8_t idx, WfFaceCfg &c) {
  memset(&c, 0, sizeof(c));
  for (int i = 0; i < WF_MAX_SLOTS; i++) c.slots[i] = WFC_NONE;
  switch (idx) {
    case 0: c.pal = 1; c.variant = 0; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_MUSIC; c.slots[2] = WFC_TPMS; break;
    case 1: c.pal = 0; c.variant = 0; c.slots[0] = WFC_BATTERY; c.slots[1] = WFC_COMPASS; c.slots[2] = WFC_WEATHER;
            c.slots[3] = WFM_BAR_HR;  c.slots[4] = WFC_RINGS;   c.slots[5] = WFC_TPMS;    c.slots[6] = WFC_MUSIC; break;
    case 2: c.pal = 1; c.variant = 0; c.slots[0] = WFC_UVI;     c.slots[1] = WFC_WEATHER; c.slots[2] = WFC_BATTERY; c.slots[3] = WFC_AQI;
            c.slots[4] = WFC_WEATHER; c.slots[5] = WFC_RINGS;   c.slots[6] = WFC_MUSIC;   c.slots[7] = WFC_TPMS; break;
    case 3: c.pal = 0; c.variant = 1; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_BATTERY;
            c.slots[2] = WFC_TPMS;    c.slots[3] = WFC_HR;      c.slots[4] = WFC_MUSIC; break;
    case 4: c.pal = 3; c.variant = 0; c.slots[0] = WFC_RINGS;   c.slots[1] = WFC_BATTERY; break;
    case 5: c.pal = 0; c.variant = 0; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_RINGS; c.slots[2] = WFC_TPMS; c.slots[3] = WFC_MUSIC; break;
    case 6: c.pal = 1; c.variant = 0; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_SUN; break;
    case 7: c.pal = 0; c.variant = 0; c.slots[0] = WFC_TPMS;    c.slots[1] = WFC_BATTERY; break;
    case 8: c.pal = 0; c.variant = 0; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_TPMS; break;
    case 9: c.pal = 0; c.variant = 1; c.slots[0] = WFC_BATTERY; break;
    case 10: c.pal = 0; c.variant = 0; c.slots[0] = WFC_WEATHER; c.slots[1] = WFC_MUSIC; break;
    case 11: c.pal = 2; c.variant = 0; c.slots[0] = WFC_RINGS;   c.slots[1] = WFC_HR; c.slots[2] = WFC_TPMS; break;
  }
}

static void wfGetSlots(uint8_t face, WfSlotHit *out, int &n) {
  n = 0;
  auto addC = [&](int16_t x, int16_t y, int16_t r, uint8_t t = 0) { out[n++] = {x, y, r, r, 0, t}; };
  auto addR = [&](int16_t x, int16_t y, int16_t w, int16_t h, uint8_t t = 0) { out[n++] = {x, y, w, h, 1, t}; };
  switch (face) {
    case 0: addC(132, 362, 36); addC(233, 378, 36); addC(334, 362, 36); break;
    case 1: addC(146, 98, 30); addC(233, 86, 30); addC(320, 98, 30); addR(74, 214, 318, 90, 1);
            addC(142, 356, 34); addC(233, 372, 34); addC(324, 356, 34); break;
    case 2: addC(96, 96, 40); addC(370, 96, 40); addC(96, 370, 40); addC(370, 370, 40);
            addC(233, 146, 34); addC(146, 233, 36); addC(320, 233, 36); addC(233, 320, 34); break;
    case 3: addC(96, 96, 40); addC(370, 96, 40); addC(162, 233, 32); addC(304, 233, 32); addC(233, 300, 30); break;
    case 4: addC(112, 112, 34); addC(354, 112, 34); break;
    case 5: addC(100, 100, 40); addC(366, 100, 40); addC(100, 366, 40); addC(366, 366, 40); break;
    case 6: addR(174, 120, 118, 32); addR(174, 318, 118, 32); break;
    case 7: addC(148, 233, 34); addC(233, 314, 34); break;
    case 8: addR(174, 124, 118, 34); addC(233, 312, 38); break;
    case 9: addR(180, 308, 106, 32); break;
    case 10: addR(150, 46, 166, 32); addR(138, 386, 190, 34); break;
    case 11: addC(128, 356, 36); addC(233, 372, 36); addC(338, 356, 36); break;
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
  wfState.magic = 0xA8; wfState.version = 1;
  wfState.activeFace = 0; wfState.stageHero = wfVehToHero(vehId); wfState.stageVig = 2;
  for (uint8_t i = 0; i < WF_COUNT; i++) wfInitFaceDefault(i, wfState.faces[i]);
}

void wfSaveNvs() {
  Preferences pr;
  if (pr.begin("motonav", false)) { pr.putBytes("wf_state", &wfState, sizeof(wfState)); pr.end(); }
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

void wfNotifyPhone() { pendingWfAck = wfFormatSyncMsg(wfState.activeFace); }
void wfSyncVehFromLegacy(uint8_t v) { if (!wfInited) return; wfState.stageHero = wfVehToHero(v); wfSaveNvs(); wfDirty = true; }
bool wfUiActive() { return wfUiMode != 0; }
void wfAbortUi() { if (wfUiMode != 0) { wfUiMode = 0; wfDirty = true; faceDirty = true; } }

void wfHandleCmd(const String &m) {
  if (!wfInited) wfLoadNvs();
  int v[13] = {0};
  int cnt = sscanf(m.c_str(), "#WF,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
                   &v[0],&v[1],&v[2],&v[3],&v[4],&v[5],&v[6],&v[7],&v[8],&v[9],&v[10],&v[11],&v[12]);
  if (cnt < 5) return;
  uint8_t fi = (uint8_t)constrain(v[0], 0, WF_COUNT - 1);
  wfState.activeFace = fi; wfGalleryIdx = fi;
  WfFaceCfg &c = wfState.faces[fi];
  c.pal = (uint8_t)constrain(v[1], 0, 4);
  c.variant = (uint8_t)constrain(v[2], 0, 3);
  wfState.stageHero = (uint8_t)constrain(v[3], 0, WFH_COUNT - 1);
  wfState.stageVig  = (uint8_t)constrain(v[4], 0, 3);
  for (int i = 0; i < WF_MAX_SLOTS && (5 + i) < cnt; i++) {
    int maxV = (fi == 1 && i == 3) ? (WFM_COUNT - 1) : (WF_COMP_COUNT - 1);
    c.slots[i] = (uint8_t)constrain(v[5 + i], 0, maxV);
  }
  wfSaveNvs(); wfUiMode = 0; wfDirty = true; faceDirty = true;
  pendingWfAck = wfFormatSyncMsg(fi);
}

void wfHandleTodayCmd(const String &m) {
  int km10 = 0, mn = 0, kc = 0, tr = 0, hdg = wfHeadingDeg, sr = wfSunriseMin, ss = wfSunsetMin;
  int cnt = sscanf(m.c_str(), "#TODAY,%d,%d,%d,%d,%d,%d,%d", &km10, &mn, &kc, &tr, &hdg, &sr, &ss);
  if (cnt >= 4) {
    wfTodayKm10 = max(0, km10); wfTodayMin = max(0, mn); wfTodayKcal = max(0, kc); wfTodayTrips = max(0, tr);
    if (cnt >= 5 && hdg >= 0 && hdg < 360) wfHeadingDeg = hdg;
    if (cnt >= 6 && sr > 0 && sr < 1440) wfSunriseMin = sr;
    if (cnt >= 7 && ss > 0 && ss < 1440) wfSunsetMin = ss;
    wfDirty = true;
  }
}

// ================= PSRAM 高清底图解码与实时色域变换 =================
static void wfTintUltra(uint16_t *buf, uint16_t targetCol) {
  const int tr = (targetCol >> 11) & 31, tg = (targetCol >> 5) & 63, tb = targetCol & 31;
  for (int i = 0; i < LCD_WIDTH * LCD_HEIGHT; i++) {
    uint16_t c = buf[i];
    if (!c) continue;
    int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
    if (r > b + 4) {
      int lum = r; // 0..31 红色主通道即亮度
      buf[i] = (uint16_t)(((tr * lum / 31) << 11) | ((tg * lum / 31) << 5) | (tb * lum / 31));
    }
  }
}

static void wfTintGmtSprite(uint16_t *buf) {
  // 把 Pepsi 上半皇家蓝转祖母绿、下半深红转亮黑曜石，保留全部白字与高光
  for (int y = 0; y < LCD_HEIGHT; y++) {
    uint16_t *row = buf + (size_t)y * LCD_WIDTH;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      if (!c) continue;
      int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
      if (b > r + 4 && b > 8) {
        // 蓝 → 祖母绿
        row[x] = (uint16_t)(((r / 2) << 11) | (min(63, b * 2 + 4) << 5) | (b / 2));
      } else if (r > b + 5 && r > 7) {
        // 红 → 暗黑曜石
        int lum = max(2, r / 4);
        row[x] = (uint16_t)((lum << 11) | ((lum * 2) << 5) | (lum + 1));
      }
    }
  }
}

static void wfTintCalifornia(uint16_t *buf, uint8_t mode) {
  // mode 1: 纯黑 OLED; mode 2: 深林绿
  for (int i = 0; i < LCD_WIDTH * LCD_HEIGHT; i++) {
    uint16_t c = buf[i];
    if (!c) continue;
    int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
    if (r < 12 && b >= r) { // 仅改深岩蓝底色，保留暖白字与金刻度
      if (mode == 1) buf[i] = 0x0000;
      else buf[i] = (uint16_t)(((r / 2) << 11) | (min(63, g + b / 2) << 5) | (b / 3));
    }
  }
}

static bool wfEnsureBase(uint8_t face, uint8_t variant, uint8_t pal) {
  const uint8_t *jpg = nullptr; uint32_t jlen = 0;
  uint8_t effKeyVar = variant, effKeyPal = pal;
  switch (face) {
    case 1: jpg = WF_ART_ULTRA; jlen = WF_ART_ULTRA_LEN; break;
    case 2: jpg = WF_ART_INFOGRAPH; jlen = WF_ART_INFOGRAPH_LEN; effKeyVar = 0; effKeyPal = 0; break;
    case 3: jpg = (variant & 1) ? WF_ART_WAYFINDER_COMP : WF_ART_WAYFINDER_TICK;
            jlen = (variant & 1) ? WF_ART_WAYFINDER_COMP_LEN : WF_ART_WAYFINDER_TICK_LEN; effKeyPal = 0; break;
    case 4: jpg = (variant & 1) ? WF_ART_HERMES_DIAG : WF_ART_HERMES_HORSE;
            jlen = (variant & 1) ? WF_ART_HERMES_DIAG_LEN : WF_ART_HERMES_HORSE_LEN; effKeyPal = 0; break;
    case 5: jpg = (variant & 1) ? WF_ART_NIKE_WINGS : WF_ART_NIKE_GLOBE;
            jlen = (variant & 1) ? WF_ART_NIKE_WINGS_LEN : WF_ART_NIKE_GLOBE_LEN; effKeyPal = 0; break;
    case 6: jpg = WF_ART_SOLAR; jlen = WF_ART_SOLAR_LEN; effKeyVar = variant & 3; effKeyPal = 0; break;
    case 7: jpg = WF_ART_GMT_PEPSI; jlen = WF_ART_GMT_PEPSI_LEN; effKeyVar = variant & 1; effKeyPal = 0; break;
    case 8: jpg = WF_ART_CALIFORNIA; jlen = WF_ART_CALIFORNIA_LEN; effKeyVar = variant % 3; effKeyPal = 0; break;
    case 9: jpg = WF_ART_METRO; jlen = WF_ART_METRO_LEN; effKeyVar = 0; effKeyPal = 0; break;
    default: return false;
  }
  uint32_t key = ((uint32_t)face << 12) | ((uint32_t)effKeyVar << 4) | effKeyPal;
  if (!wfBaseBuf) wfBaseBuf = (uint16_t *)ps_malloc((size_t)LCD_WIDTH * LCD_HEIGHT * 2);
  if (!wfBaseBuf) return false;
  if (wfBaseKey == key) return true;
  int jw = 0, jh = 0;
  if (!cvrJpegDecode(jpg, jlen, wfBaseBuf, LCD_WIDTH, LCD_HEIGHT, jw, jh)) return false;
  if (face == 1) {
    uint8_t ep = (variant & 1) ? 1 : pal;
    if (ep != 0) wfTintUltra(wfBaseBuf, WF_PALS[ep % 5].pri);
  } else if (face == 6 && (variant & 3) != 0) {
    // 90°/180°/270° 旋转日晷光束方向
    uint8_t rot = variant & 3;
    for (int y = 0; y < LCD_HEIGHT / 2; y++) {
      for (int x = 0; x < (LCD_WIDTH + 1) / 2; x++) {
        int x1 = LCD_WIDTH - 1 - y, y1 = x;
        int x2 = LCD_WIDTH - 1 - x, y2 = LCD_HEIGHT - 1 - y;
        int x3 = y, y3 = LCD_HEIGHT - 1 - x;
        uint16_t p0 = wfBaseBuf[y * LCD_WIDTH + x];
        uint16_t p1 = wfBaseBuf[y1 * LCD_WIDTH + x1];
        uint16_t p2 = wfBaseBuf[y2 * LCD_WIDTH + x2];
        uint16_t p3 = wfBaseBuf[y3 * LCD_WIDTH + x3];
        if (rot == 1) {
          wfBaseBuf[y1 * LCD_WIDTH + x1] = p0; wfBaseBuf[y2 * LCD_WIDTH + x2] = p1;
          wfBaseBuf[y3 * LCD_WIDTH + x3] = p2; wfBaseBuf[y * LCD_WIDTH + x]   = p3;
        } else if (rot == 2) {
          wfBaseBuf[y2 * LCD_WIDTH + x2] = p0; wfBaseBuf[y * LCD_WIDTH + x]   = p2;
          wfBaseBuf[y3 * LCD_WIDTH + x3] = p1; wfBaseBuf[y1 * LCD_WIDTH + x1] = p3;
        } else {
          wfBaseBuf[y3 * LCD_WIDTH + x3] = p0; wfBaseBuf[y2 * LCD_WIDTH + x2] = p3;
          wfBaseBuf[y1 * LCD_WIDTH + x1] = p2; wfBaseBuf[y * LCD_WIDTH + x]   = p1;
        }
      }
    }
  } else if (face == 7 && (variant & 1)) {
    wfTintGmtSprite(wfBaseBuf);
  } else if (face == 8 && (variant % 3) != 0) {
    wfTintCalifornia(wfBaseBuf, variant % 3);
  }
  wfBaseKey = key;
  return true;
}

static inline void wfBlitBase() {
  uint16_t *fb = gfx->getFramebuffer();
  if (fb && wfBaseBuf) memcpy(fb, wfBaseBuf, (size_t)LCD_WIDTH * LCD_HEIGHT * 2);
}

// ================= 高精度 SDF 抗锯齿原语 & 抗锯齿 TTF 排版 =================
static inline uint16_t wfBlendAlpha(uint16_t dst, uint16_t src, uint8_t a) {
  if (a == 0) return dst;
  if (a >= 255) return src;
  return blend565(dst, src, a);
}

static inline void wfPutAA(uint16_t *fb, int x, int y, uint16_t col, uint8_t a) {
  if (!a || (unsigned)x >= (unsigned)LCD_WIDTH || (unsigned)y >= (unsigned)LCD_HEIGHT) return;
  uint16_t &p = fb[(size_t)y * LCD_WIDTH + x];
  p = (a >= 255) ? col : blend565(p, col, a);
}

// 居中绘制任意抗锯齿 TTF 字形档（支持轻微投影）
static int wfTextC(const GlyphTier &t, const String &s, int cx, int cy, uint16_t col, bool shadow = false) {
  int yTop = cy - (int)t.capH / 2;
  if (shadow) drawGlyphText(t, s, cx + 1, yTop + 2, 0x0000, GA_CENTER);
  return drawGlyphText(t, s, cx, yTop, col, GA_CENTER);
}

// 缩放渲染高分辨率字形（GA_X / WF_NIKE / WF_FLUX），带柔和软影
static void wfScaledTextC(const GlyphTier &t, const char *s, int cx, int cy,
                          float sx, float sy, uint16_t col, bool shadow = false) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !s) return;
  int len = (int)strlen(s);
  int rawW = 0;
  for (int i = 0; i < len; i++) {
    if (s[i] == ':') {
      const GlyphRec *rc = gaFind(t, ':');
      rawW += rc ? rc->adv : (int)(t.tabAdv * 0.44f);
    } else {
      const GlyphRec *r = gaFind(t, s[i]);
      rawW += r ? r->adv : t.spaceAdv;
    }
  }
  float pen = cx - (rawW * sx) * 0.5f;
  float topY = cy - (t.capH * sy) * 0.5f;
  for (int i = 0; i < len; i++) {
    char ch = s[i];
    const GlyphRec *r = gaFind(t, ch);
    if (ch == ':' && !r) {
      float dx = pen + t.tabAdv * 0.22f * sx;
      float rr = max(2.4f, 4.6f * sx);
      if (shadow) {
        aaDisc(dx + 2, cy - t.capH * sy * 0.19f + 2, rr + 1, 0x0000);
        aaDisc(dx + 2, cy + t.capH * sy * 0.19f + 2, rr + 1, 0x0000);
      }
      aaDisc(dx, cy - t.capH * sy * 0.19f, rr, col);
      aaDisc(dx, cy + t.capH * sy * 0.19f, rr, col);
      pen += t.tabAdv * 0.44f * sx;
      continue;
    }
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
      uint16_t *dstRow = fb + (size_t)py * LCD_WIDTH;
      for (int xx = 0; xx < dstW; xx++) {
        int srcX = (xx * r->w) / dstW;
        uint8_t b = row[srcX >> 1];
        uint8_t a = (srcX & 1) ? (b & 0x0F) : (b >> 4);
        if (!a) continue;
        int px = x0 + xx;
        if ((unsigned)px >= (unsigned)LCD_WIDTH) continue;
        if (shadow && px + 2 < LCD_WIDTH && py + 3 < LCD_HEIGHT) {
          uint16_t &sp = fb[(size_t)(py + 3) * LCD_WIDTH + (px + 2)];
          sp = gaBlend((uint8_t)(a * 3 / 5), 0x0000, sp);
        }
        dstRow[px] = gaBlend(a, col, dstRow[px]);
      }
    }
    pen += r->adv * sx;
  }
}

// Wu 亚像素抗锯齿直线（用于 Nike 3D 线框地球仪）
static void wfAaLine(float x0, float y0, float x1, float y1, uint16_t col, uint8_t maxA) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  bool steep = fabsf(y1 - y0) > fabsf(x1 - x0);
  if (steep) { float t = x0; x0 = y0; y0 = t; t = x1; x1 = y1; y1 = t; }
  if (x0 > x1) { float t = x0; x0 = x1; x1 = t; t = y0; y0 = y1; y1 = t; }
  float dx = x1 - x0, dy = y1 - y0;
  float grad = (dx < 0.001f) ? 0.0f : (dy / dx);
  int ix0 = (int)floorf(x0), ix1 = (int)ceilf(x1);
  float intery = y0 + grad * ((float)ix0 - x0);
  for (int x = ix0; x <= ix1; x++) {
    int iy = (int)floorf(intery);
    float f = intery - (float)iy;
    uint8_t a0 = (uint8_t)((1.0f - f) * maxA);
    uint8_t a1 = (uint8_t)(f * maxA);
    if (steep) { wfPutAA(fb, iy, x, col, a0); wfPutAA(fb, iy + 1, x, col, a1); }
    else       { wfPutAA(fb, x, iy, col, a0); wfPutAA(fb, x, iy + 1, col, a1); }
    intery += grad;
  }
}

// 真 SDF 抗锯齿平滑圆弧（带双色渐变 + 可选 3D 端点重叠阴影）
static void wfSdfArc(float cx, float cy, float r, float thick, float deg0, float deg1,
                     uint16_t colA, uint16_t colB, bool tipShadow = false) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  float span = deg1 - deg0;
  if (span <= 0.2f) return;
  if (span > 359.8f) span = 359.8f;
  const float halfT = thick * 0.5f;
  const float rOuter = r + halfT + 1.5f;
  const float rInner = max(0.0f, r - halfT - 1.5f);
  int x0 = max(0, (int)floorf(cx - rOuter)), x1 = min(LCD_WIDTH - 1, (int)ceilf(cx + rOuter));
  int y0 = max(0, (int)floorf(cy - rOuter)), y1 = min(LCD_HEIGHT - 1, (int)ceilf(cy + rOuter));

  float rad0 = deg0 * 0.01745329f, rad1 = (deg0 + span) * 0.01745329f;
  float c0x = cx + cosf(rad0) * r, c0y = cy + sinf(rad0) * r;
  float c1x = cx + cosf(rad1) * r, c1y = cy + sinf(rad1) * r;
  // 若带 3D 端点阴影（Activity 活力三环），先在终点前方投一片软黑影
  if (tipShadow) {
    float shRad = (deg0 + span + 4.5f) * 0.01745329f;
    float shx = cx + cosf(shRad) * r, shy = cy + sinf(shRad) * r;
    int sr = (int)ceilf(halfT + 3.0f);
    for (int py = max(0, (int)shy - sr); py <= min(LCD_HEIGHT - 1, (int)shy + sr); py++) {
      for (int px = max(0, (int)shx - sr); px <= min(LCD_WIDTH - 1, (int)shx + sr); px++) {
        float d = hypotf((float)px - shx, (float)py - shy);
        if (d < halfT + 2.5f) {
          uint8_t sa = (uint8_t)(constrain(1.0f - d / (halfT + 2.5f), 0.0f, 1.0f) * 155.0f);
          wfPutAA(fb, px, py, 0x0000, sa);
        }
      }
    }
  }

  for (int py = y0; py <= y1; py++) {
    float dy = (float)py - cy;
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int px = x0; px <= x1; px++) {
      float dx = (float)px - cx;
      float dist = sqrtf(dx * dx + dy * dy);
      if (dist > rOuter || dist < rInner) continue;
      float ang = atan2f(dy, dx) * 57.29578f;
      float rel = fmodf(ang - deg0 + 720.0f, 360.0f);
      float sdf;
      float tGrad;
      if (rel <= span) {
        sdf = fabsf(dist - r) - halfT;
        tGrad = rel / span;
      } else {
        float d0 = hypotf((float)px - c0x, (float)py - c0y) - halfT;
        float d1 = hypotf((float)px - c1x, (float)py - c1y) - halfT;
        if (d0 < d1) { sdf = d0; tGrad = 0.0f; }
        else         { sdf = d1; tGrad = 1.0f; }
      }
      if (sdf >= 1.1f) continue;
      uint8_t a = (sdf <= -0.6f) ? 255 : (uint8_t)lroundf((1.1f - sdf) / 1.7f * 255.0f);
      uint16_t c = (colA == colB) ? colA : blend565(colA, colB, (int)(tGrad * 255.0f));
      row[px] = (a >= 255) ? c : blend565(row[px], c, a);
    }
  }
}

// 真 SDF 抗锯齿胶囊线段（支持软阴影与亮芯，用来画 Apple Watch 级立体指针）
static void wfSdfCapsule(float x0, float y0, float x1, float y1, float halfW, uint16_t col, uint8_t alpha = 255) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  float vx = x1 - x0, vy = y1 - y0;
  float len2 = vx * vx + vy * vy;
  if (len2 < 0.01f) return;
  float pad = halfW + 1.8f;
  int bx0 = max(0, (int)floorf(min(x0, x1) - pad));
  int bx1 = min(LCD_WIDTH - 1, (int)ceilf(max(x0, x1) + pad));
  int by0 = max(0, (int)floorf(min(y0, y1) - pad));
  int by1 = min(LCD_HEIGHT - 1, (int)ceilf(max(y0, y1) + pad));
  for (int py = by0; py <= by1; py++) {
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int px = bx0; px <= bx1; px++) {
      float wx = (float)px - x0, wy = (float)py - y0;
      float t = constrain((wx * vx + wy * vy) / len2, 0.0f, 1.0f);
      float dx = wx - vx * t, dy = wy - vy * t;
      float sdf = sqrtf(dx * dx + dy * dy) - halfW;
      if (sdf >= 1.1f) continue;
      float cov = (sdf <= -0.5f) ? 1.0f : (1.1f - sdf) / 1.6f;
      uint8_t a = (uint8_t)lroundf(cov * alpha);
      if (a) row[px] = (a >= 255) ? col : blend565(row[px], col, a);
    }
  }
}

// Apple Watch 标志性立体双层指针（软投影 + 金属细柄 + 夜光白芯 + 配重秒针 + 3D 轴心宝石）
static void wfDrawProHands(int cx, int cy, int r, int H, int Mi, int S, uint16_t secCol, bool showGmt = false) {
  float ah = ((H % 12) + Mi / 60.0f) * 0.52359878f - 1.5707963f;
  float am = (Mi + S / 60.0f) * 0.10471976f - 1.5707963f;
  float as = S * 0.10471976f - 1.5707963f;

  float hx = cx + cosf(ah) * r * 0.55f, hy = cy + sinf(ah) * r * 0.55f;
  float hMidX = cx + cosf(ah) * 24.0f,  hMidY = cy + sinf(ah) * 24.0f;
  float mx = cx + cosf(am) * r * 0.85f, my = cy + sinf(am) * r * 0.85f;
  float mMidX = cx + cosf(am) * 24.0f,  mMidY = cy + sinf(am) * 24.0f;

  // 可选 24h GMT 红色三角针
  if (showGmt) {
    float ag = ((H + Mi / 60.0f) * 15.0f - 90.0f) * 0.01745329f;
    float gx = cx + cosf(ag) * r * 0.90f, gy = cy + sinf(ag) * r * 0.90f;
    wfSdfCapsule(cx + 2, cy + 3, gx + 2, gy + 3, 2.0f, 0x0000, 120);
    wfSdfCapsule(cx, cy, gx, gy, 1.8f, 0xFA23, 255);
    float nx = -sinf(ag), ny = cosf(ag);
    float bx = cx + cosf(ag) * (r * 0.90f - 16.0f), by = cy + sinf(ag) * (r * 0.90f - 16.0f);
    gfx->fillTriangle((int)gx, (int)gy, (int)(bx + nx * 8), (int)(by + ny * 8),
                      (int)(bx - nx * 8), (int)(by - ny * 8), 0xFA23);
  }

  // 时针：偏移软影 + 细柄 + 银边夜光白芯
  wfSdfCapsule(cx + 3, cy + 4, hx + 3, hy + 4, 5.8f, 0x0000, 130);
  wfSdfCapsule(cx, cy, hx, hy, 2.2f, 0xAD55, 255);
  wfSdfCapsule(hMidX, hMidY, hx, hy, 5.6f, 0xBDF7, 255);
  wfSdfCapsule(hMidX + cosf(ah) * 3.0f, hMidY + sinf(ah) * 3.0f,
               hx - cosf(ah) * 2.0f, hy - sinf(ah) * 2.0f, 3.8f, C_WHITE, 255);

  // 分针：偏移软影 + 细柄 + 银边夜光白芯
  wfSdfCapsule(cx + 3, cy + 4, mx + 3, my + 4, 4.8f, 0x0000, 130);
  wfSdfCapsule(cx, cy, mx, my, 2.0f, 0xAD55, 255);
  wfSdfCapsule(mMidX, mMidY, mx, my, 4.6f, 0xBDF7, 255);
  wfSdfCapsule(mMidX + cosf(am) * 3.0f, mMidY + sinf(am) * 3.0f,
               mx - cosf(am) * 2.0f, my - sinf(am) * 2.0f, 3.0f, C_WHITE, 255);

  // 配重秒针 + 3D 中心宝石轴
  float sx = cx + cosf(as) * r * 0.95f, sy = cy + sinf(as) * r * 0.95f;
  float tx = cx - cosf(as) * 28.0f,     ty = cy - sinf(as) * 28.0f;
  wfSdfCapsule(tx + 2, ty + 3, sx + 2, sy + 3, 1.8f, 0x0000, 110);
  wfSdfCapsule(tx, ty, sx, sy, 1.6f, secCol, 255);
  aaDisc(cx + 1, cy + 2, 10.0f, 0x0000);
  aaDisc(cx, cy, 9.0f, 0xDEFB);
  aaDisc(cx, cy, 7.0f, secCol);
  aaDisc(cx, cy, 3.2f, C_BLACK);
}

static void wfFillGlassDisc(int cx, int cy, int r, uint16_t fill, uint8_t alpha, uint16_t rim) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const float rf = (float)r;
  int x0 = max(0, cx - r - 1), x1 = min(LCD_WIDTH - 1, cx + r + 1);
  int y0 = max(0, cy - r - 1), y1 = min(LCD_HEIGHT - 1, cy + r + 1);
  for (int y = y0; y <= y1; y++) {
    float dy = (float)(y - cy);
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = x0; x <= x1; x++) {
      float dx = (float)(x - cx);
      float d = sqrtf(dx * dx + dy * dy);
      if (d > rf + 1.0f) continue;
      float cov = (d <= rf - 0.6f) ? 1.0f : constrain((rf + 1.0f - d) / 1.6f, 0.0f, 1.0f);
      if (d > rf - 1.8f) {
        // 顶部柔和玻璃高光边
        uint8_t ra = (uint8_t)(cov * (dy < 0 ? 115.0f : 55.0f));
        row[x] = wfBlendAlpha(row[x], rim, ra);
      } else {
        row[x] = wfBlendAlpha(row[x], fill, (uint8_t)(cov * alpha));
      }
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
      row[px] = wfBlendAlpha(row[px], edge ? rim : fill, edge ? 115 : alpha);
    }
  }
}

static void wfDrawDashedCircle(int cx, int cy, int r, uint16_t col) {
  for (int d = 0; d < 360; d += 15) wfSdfArc(cx, cy, r, 3.0f, (float)d, (float)(d + 8), col, col);
}

static void wfDrawDashedRect(int x, int y, int w, int h, uint16_t col) {
  for (int xx = x; xx < x + w; xx += 12) {
    int l = min(7, x + w - xx);
    gfx->fillRect(xx, y, l, 3, col); gfx->fillRect(xx, y + h - 3, l, 3, col);
  }
  for (int yy = y; yy < y + h; yy += 12) {
    int l = min(7, y + h - yy);
    gfx->fillRect(x, yy, 3, l, col); gfx->fillRect(x + w - 3, yy, 3, l, col);
  }
}

// ================= 12 项活插件数据 + 渐变双色 =================
struct WfCompView {
  char shortLb[8];
  char val[12];
  char sub[10];
  uint16_t colA, colB;
  float frac;
};

static const char *wfDirLabel(int deg) {
  static const char *D[8] = {"N","NE","E","SE","S","SW","W","NW"};
  return D[((deg + 22) % 360) / 45];
}

static void wfBuildComp(uint8_t id, WfCompView &v) {
  v.shortLb[0] = v.val[0] = v.sub[0] = 0;
  v.colA = 0x3DFD; v.colB = 0x3DFD; v.frac = 0.5f;
  switch (id) {
    case WFC_WEATHER:
      strcpy(v.shortLb, "TEMP"); v.colA = 0x3DFD; v.colB = 0xFCA3; // 冰蓝→暖橙渐变温度弧
      if (wxHave) {
        snprintf(v.val, sizeof(v.val), "%d~", wxTemp); // ~ = 抗锯齿度数符号 °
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
        v.frac = constrain((float)(wxTemp - lo) / (float)max(1, hi - lo), 0.14f, 0.96f);
      } else { strcpy(v.val, "--~"); strcpy(v.sub, "WX"); v.frac = 0.0f; }
      break;
    case WFC_RAIN: {
      strcpy(v.shortLb, "RAIN"); v.colA = 0x25DF; v.colB = 0x67FF;
      int pk = 0;
      for (int i = 0; i < wxRainN && i < 24; i++) if (wxRain[i] > pk) pk = wxRain[i];
      if (wxRainN > 0) {
        int pct = min(100, pk > 0 ? max(15, pk / 3) : 0);
        snprintf(v.val, sizeof(v.val), "%d%%", pct); strcpy(v.sub, pk > 0 ? "2H" : "DRY"); v.frac = pct / 100.0f;
      } else if (wxHave && wxHourly && wxN > 0) {
        snprintf(v.val, sizeof(v.val), "%d%%", wxFl[0]); strcpy(v.sub, "1H"); v.frac = constrain(wxFl[0] / 100.0f, 0.0f, 1.0f);
      } else { strcpy(v.val, "0%"); strcpy(v.sub, "DRY"); v.frac = 0.05f; }
      break;
    }
    case WFC_AQI:
      strcpy(v.shortLb, "AQI"); v.colA = 0x262B; v.colB = 0xFDE4;
      if (wxAQI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxAQI);
        if (wxAQI <= 50) { strcpy(v.sub, "GOOD"); v.colA = 0x262B; v.colB = 0x26DF; }
        else if (wxAQI <= 100) { strcpy(v.sub, "MOD"); v.colA = 0xFDE4; v.colB = 0xFC20; }
        else { strcpy(v.sub, "POOR"); v.colA = 0xFA23; v.colB = 0xF800; }
        v.frac = constrain(wxAQI / 200.0f, 0.08f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "AIR"); v.frac = 0.0f; }
      break;
    case WFC_UVI:
      strcpy(v.shortLb, "UVI"); v.colA = 0x262B; v.colB = 0xF9CE; // 绿→黄→粉红 紫外线光谱
      if (wxUVI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxUVI);
        strcpy(v.sub, wxUVI <= 2 ? "LOW" : wxUVI <= 5 ? "MOD" : "HIGH");
        v.frac = constrain(wxUVI / 11.0f, 0.12f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "UV"); v.frac = 0.0f; }
      break;
    case WFC_COMPASS:
      strcpy(v.shortLb, wfDirLabel(wfHeadingDeg));
      snprintf(v.val, sizeof(v.val), "%d~", wfHeadingDeg);
      if (cyc.eleM != 0) snprintf(v.sub, sizeof(v.sub), "%dM", cyc.eleM);
      else strcpy(v.sub, "DEG");
      v.colA = 0xFA23; v.colB = 0xFDE4; v.frac = wfHeadingDeg / 360.0f;
      break;
    case WFC_SUN: {
      int Y, Mo, D, H, Mi, S; int curM = 12 * 60;
      if (clkSyncMs) { clkNow(Y, Mo, D, H, Mi, S); curM = H * 60 + Mi; }
      bool toSet = (curM >= wfSunriseMin && curM < wfSunsetMin);
      int tgt = toSet ? wfSunsetMin : wfSunriseMin;
      strcpy(v.shortLb, toSet ? "SET" : "RISE");
      snprintf(v.val, sizeof(v.val), "%02d:%02d", tgt / 60, tgt % 60);
      strcpy(v.sub, "SUN"); v.colA = 0xFDE4; v.colB = 0xFA23;
      v.frac = toSet ? constrain((float)(curM - wfSunriseMin) / (float)max(60, wfSunsetMin - wfSunriseMin), 0.08f, 0.98f) : 0.25f;
      break;
    }
    case WFC_RINGS:
      strcpy(v.shortLb, "RIDE"); snprintf(v.val, sizeof(v.val), "%.1f", wfTodayKm10 / 10.0f);
      strcpy(v.sub, "KM"); v.colA = 0xF889; v.colB = 0x9745;
      v.frac = constrain(wfTodayKm10 / 300.0f, 0.08f, 1.0f);
      break;
    case WFC_TPMS:
      strcpy(v.shortLb, "TPMS");
      if (tpValid) {
        snprintf(v.val, sizeof(v.val), "%d", tpFrontKpa);
        snprintf(v.sub, sizeof(v.sub), "R%d", tpRearKpa);
        bool warn = (tpFrontKpa < 180 || tpRearKpa < 180 || tpFrontTemp > 60 || tpRearTemp > 60);
        v.colA = warn ? 0xF800 : 0x262B; v.colB = warn ? 0xFA23 : 0x4EE8;
        v.frac = constrain(tpFrontKpa / 300.0f, 0.15f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "KPA"); v.colA = 0x262B; v.colB = 0x4EE8; v.frac = 0.0f; }
      break;
    case WFC_MUSIC:
      strcpy(v.shortLb, musicPlaying ? "PLAY" : "MUS");
      strcpy(v.val, musicPlaying ? "LIVE" : (musicHave ? "II" : "--"));
      strcpy(v.sub, "TAP"); v.colA = 0x3DFD; v.colB = 0xA47F; v.frac = musicPlaying ? 0.78f : 0.18f;
      break;
    case WFC_HR:
      strcpy(v.shortLb, "BPM");
      if (cyc.hr > 0) {
        snprintf(v.val, sizeof(v.val), "%d", cyc.hr); snprintf(v.sub, sizeof(v.sub), "Z%d", cyc.zone);
        v.colA = cycZoneColor(cyc.zone); v.colB = 0xF889;
        v.frac = constrain((cyc.hr - 50) / 140.0f, 0.1f, 1.0f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "HR"); v.colA = 0xF9CC; v.colB = 0xF889; v.frac = 0.0f; }
      break;
    case WFC_BATTERY:
      strcpy(v.shortLb, "BAT");
      if (batPct >= 0) {
        snprintf(v.val, sizeof(v.val), "%d%%", batPct); strcpy(v.sub, "PWR");
        v.colA = batPct <= 15 ? 0xF800 : (batPct <= 35 ? 0xFCE0 : 0x262B);
        v.colB = batPct <= 15 ? 0xFA23 : 0x8775;
        v.frac = constrain(batPct / 100.0f, 0.06f, 1.0f);
      } else { strcpy(v.val, "USB"); strcpy(v.sub, "PWR"); v.colA = 0x262B; v.colB = 0x8775; v.frac = 1.0f; }
      break;
    case WFC_LEAN: {
      strcpy(v.shortLb, "LEAN"); float gv = liveG(); int ld = (int)lroundf(fabsf(leanDeg));
      snprintf(v.val, sizeof(v.val), "%d~", ld); snprintf(v.sub, sizeof(v.sub), "%.1fG", gv);
      v.colA = 0x847F; v.colB = 0xF396; v.frac = constrain(ld / 45.0f, 0.06f, 1.0f);
      break;
    }
    default: break;
  }
}

// ================= 高清复杂功能绘制（全抗锯齿字体 + SDF 渐变弧） =================
static void wfDrawCompCircle(int cx, int cy, int r, uint8_t compId, uint16_t monoCol, bool glass, unsigned long now = 0) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t cA = monoCol ? monoCol : v.colA;
  uint16_t cB = monoCol ? monoCol : v.colB;
  wfFillGlassDisc(cx, cy, r, glass ? 0x0842 : 0x10A3, glass ? 195 : 238, 0x5AEB);

  if (compId == WFC_RINGS) {
    const uint16_t rc[3] = { monoCol ? monoCol : (uint16_t)0xF889,
                             monoCol ? monoCol : (uint16_t)0x9745,
                             monoCol ? monoCol : (uint16_t)0x06DF };
    const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.12f, 0.96f),
                          constrain(wfTodayMin  / 60.0f,  0.12f, 0.96f),
                          constrain(wfTodayKcal / 500.0f, 0.12f, 0.96f) };
    const float rr[3] = { r * 0.72f, r * 0.50f, r * 0.28f };
    float th = max(4.0f, r * 0.15f);
    for (int i = 0; i < 3; i++) {
      wfSdfArc(cx, cy, rr[i], th, -90.0f, 269.5f, 0x2104, 0x2104);
      wfSdfArc(cx, cy, rr[i], th, -90.0f, -90.0f + 356.0f * rf[i], rc[i], rc[i], true);
    }
    return;
  }

  float arcR = r - 3.2f;
  wfSdfArc(cx, cy, arcR, 4.2f, 135.0f, 405.0f, 0x2945, 0x2945);
  if (v.frac > 0.01f) wfSdfArc(cx, cy, arcR, 4.2f, 135.0f, 135.0f + 270.0f * v.frac, cA, cB);

  wfTextC(WF_F12, String(v.shortLb), cx, cy - r * 44 / 100, cB);
  if (compId == WFC_MUSIC && musicPlaying) {
    // 灵动音乐律动条
    for (int b = 0; b < 4; b++) {
      int bh = 8 + (int)(10.0f * (0.5f + 0.5f * sinf((now / 130.0f) + b * 1.4f)));
      gfx->fillRoundRect(cx - 13 + b * 7, cy + 8 - bh, 4, bh, 2, cA);
    }
    wfTextC(WF_F12, "PLAY", cx, cy + r * 44 / 100, 0x9CF3);
  } else {
    bool useSmall = (strlen(v.val) >= 5) || (r < 32);
    wfTextC(useSmall ? WF_F12 : WF_F18, String(v.val), cx, cy + 2, C_WHITE);
    wfTextC(WF_F12, String(v.sub), cx, cy + r * 48 / 100, 0x9CF3);
  }
}

static void wfDrawCornerArc(uint8_t quad, uint8_t compId, uint16_t monoCol) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t cA = monoCol ? monoCol : v.colA;
  uint16_t cB = monoCol ? monoCol : v.colB;
  static const float A0[4] = { 196, 288, 108, 16 };
  static const float A1[4] = { 252, 344, 164, 72 };
  static const int16_t LX[4] = { 84, 382, 84, 382 };
  static const int16_t LY[4] = { 96, 96, 370, 370 };
  wfSdfArc(CX, CX, 214.0f, 8.5f, A0[quad], A1[quad], 0x2124, 0x2124);
  if (v.frac > 0.01f) wfSdfArc(CX, CX, 214.0f, 8.5f, A0[quad], A0[quad] + (A1[quad] - A0[quad]) * v.frac, cA, cB);
  wfTextC(WF_F12, String(v.shortLb), LX[quad], LY[quad] - 11, cB, true);
  wfTextC(WF_F18, String(v.val),     LX[quad], LY[quad] + 9,  C_WHITE, true);
}

static void wfDrawCompPill(int x, int y, int w, int h, uint8_t compId, uint16_t monoCol) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t col = monoCol ? monoCol : v.colB;
  wfFillGlassRect(x, y, w, h, h / 2, 0x10A3, 218, 0x5AEB);
  String s = String(v.shortLb) + " " + String(v.val);
  wfTextC(WF_F12, s, x + w / 2, y + h / 2, col);
}

// 方案 A：顶部/底部柔和暗角（保证亮色相册壁纸上白字依然高级清晰）
static void wfApplyStageVignette(uint8_t level) {
  if (level == 0) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  static const int TOP_A[4] = { 0, 100, 155, 208 };
  static const int BOT_A[4] = { 0, 125, 182, 230 };
  const int topMax = TOP_A[min((int)level, 3)];
  const int botMax = BOT_A[min((int)level, 3)];
  for (int y = 0; y < 152; y++) {
    float t = (float)(152 - y) / 152.0f;
    int a = (int)(topMax * t * t);
    if (a <= 3) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    uint32_t k = 256 - a;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      row[x] = (uint16_t)(((((c >> 11) & 31) * k >> 8) << 11) | ((((c >> 5) & 63) * k >> 8) << 5) | (((c & 31) * k) >> 8));
    }
  }
  for (int y = 296; y < LCD_HEIGHT; y++) {
    float t = (float)(y - 296) / (float)(LCD_HEIGHT - 296);
    int a = (int)(botMax * t * t);
    if (a <= 3) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    uint32_t k = 256 - a;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      row[x] = (uint16_t)(((((c >> 11) & 31) * k >> 8) << 11) | ((((c >> 5) & 63) * k >> 8) << 5) | (((c & 31) * k) >> 8));
    }
  }
}

// ================= 12 款影棚高清 AMOLED 表盘核心绘制 =================
static void wfRenderFace(uint8_t idx, unsigned long now) {
  if (idx >= WF_COUNT) idx = 0;
  const WfFaceCfg &c = wfState.faces[idx];
  const WfPalette &pal = WF_PALS[c.pal % 5];

  int Y = 2026, Mo = 12, D = 29, H = 10, Mi = 9, S = 0;
  bool hasClk = (clkSyncMs != 0);
  if (hasClk) clkNow(Y, Mo, D, H, Mi, S);
  char timeStr[8], hhStr[4], mmStr[4], dateStr[24];
  if (hasClk) {
    snprintf(timeStr, sizeof(timeStr), "%02d:%02d", H, Mi);
    snprintf(hhStr, sizeof(hhStr), "%02d", H);
    snprintf(mmStr, sizeof(mmStr), "%02d", Mi);
    static const char *WD[7] = {"SUN","MON","TUE","WED","THU","FRI","SAT"};
    static const char *MN[12] = {"JAN","FEB","MAR","APR","MAY","JUN","JUL","AUG","SEP","OCT","NOV","DEC"};
    int wd = csWeekday(Y, Mo, D);
    snprintf(dateStr, sizeof(dateStr), "%s %s %d", WD[wd % 7], MN[(max(1, min(12, Mo)) - 1)], D);
  } else {
    strcpy(timeStr, "--:--"); strcpy(hhStr, "--"); strcpy(mmStr, "--"); strcpy(dateStr, "SYNC PHONE");
  }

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

      if (wfState.stageHero == WFH_ZELDA) { if (online) drawZeldaOnline(animNow); else drawZeldaOffline(animNow); }
      else if (wfState.stageHero == WFH_GTA)     drawGtaCenter(animNow, online);
      else if (wfState.stageHero == WFH_SHENHUA) drawShenhuaCenter(animNow, online);
      else if (wfState.stageHero == WFH_COMBO) { if (comboUseBuiltin) drawComboBuiltin(animNow, online); else drawRiderPixel(animNow, online); }
      else if (wfState.stageHero == WFH_CUSTOM) { if (cspReady()) drawCustomCenter(animNow, online); else drawRiderPixel(animNow, online); }

      if (bgCustomOn || dynBgActive()) wfApplyStageVignette(wfState.stageVig);

      const bool bigClk = (c.variant & 1) != 0;
      String topSub = String(dateStr) + (online ? " * READY" : " * OFFLINE");
      wfTextC(WF_F12, topSub, CX, bigClk ? 44 : 40, online ? pal.pri : 0xAD55, true);
      wfScaledTextC(GA_X, timeStr, CX, bigClk ? 106 : 88,
                    bigClk ? 0.88f : 0.66f, bigClk ? 0.88f : 0.66f, C_WHITE, true);

      wfDrawCompCircle(132, 362, 36, c.slots[0], 0, true, now);
      wfDrawCompCircle(233, 378, 36, c.slots[1], 0, true, now);
      wfDrawCompCircle(334, 362, 36, c.slots[2], 0, true, now);
      break;
    }

    // -------- 1: Modular Ultra (高清 120 格夜视外圈 + 7 槽) --------
    case 1: {
      uint16_t pri = (c.variant & 1) ? WF_PALS[1].pri : pal.pri;
      if (wfEnsureBase(1, c.variant, c.pal)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      if (hasClk) {
        float sa = (S * 6.0f - 90.0f) * 0.01745329f;
        aaDisc(CX + cosf(sa) * 221.0f, CX + sinf(sa) * 221.0f, 4.2f, C_WHITE);
      }
      wfDrawCompCircle(146, 98, 30, c.slots[0], pri, false, now);
      wfDrawCompCircle(233, 86, 30, c.slots[1], pri, false, now);
      wfDrawCompCircle(320, 98, 30, c.slots[2], pri, false, now);
      wfScaledTextC(GA_X, timeStr, CX, 166, 0.84f, 0.84f, pri, false);

      // 中央宽幅主槽内容（底框与网格线已由超采样底图绘制）
      uint8_t mid = c.slots[3];
      if (mid == WFM_MUSIC) {
        if (imgs[5].showW > 0) drawTextImgC(5, 228, 0xEE, C_WHITE);
        else wfTextC(WF_F18, musicPlaying ? "NOW PLAYING" : "MUSIC READY", CX, 240, C_WHITE);
        gfx->fillRoundRect(108, 274, 250, 6, 3, 0x2945);
        gfx->fillRoundRect(108, 274, musicPlaying ? 172 : 42, 6, 3, pri);
      } else if (mid == WFM_COMPASS) {
        char cb[32]; snprintf(cb, sizeof(cb), "%s %d~  ELE %dM", wfDirLabel(wfHeadingDeg), wfHeadingDeg, cyc.eleM);
        wfTextC(WF_F18, String(cb), CX, 242, pri);
        for (int x = 96; x <= 370; x += 14) {
          int h = ((x - 96) % 56 == 0) ? 18 : 9;
          gfx->fillRect(x, 288 - h, 2, h, (x == 236) ? C_WHITE : 0x5AEB);
        }
      } else if (mid == WFM_ANIM_ZELDA) {
        bool slash = (now / Z_ONLINE_FRAME_MS) % 2;
        int dy = (int)lroundf(2.0f * sinf((now % 2600) / 2600.0f * 6.2831853f));
        zBlit(CX - Z_ON_RAISE_W / 2 - 52, 231 + dy, Z_ON_RAISE_W, Z_ON_RAISE_H,
              slash ? Z_ON_SLASH_RGB : Z_ON_RAISE_RGB, slash ? Z_ON_SLASH_MASK : Z_ON_RAISE_MASK, 1);
        wfTextC(WF_F18, "ZELDA 40TH", CX + 44, 246, 0x3DFD);
        wfTextC(WF_F12, shownConn ? "MASTER CYCLE READY" : "STANDBY", CX + 44, 272, 0x9CF3);
      } else if (mid == WFM_ANIM_GTA || mid == WFM_ANIM_SHENHUA) {
        bool gta = (mid == WFM_ANIM_GTA);
        uint16_t ac = gta ? 0xF396 : 0x3DFD;
        wfTextC(WF_F18, gta ? "GTA VI CHASE" : "SHENHUA FC", CX, 244, ac);
        int ph = (int)((now / 36) % 236);
        gfx->fillRoundRect(98, 274, 270, 6, 3, 0x2104);
        gfx->fillRoundRect(98 + ph, 271, 38, 12, 6, ac);
      } else if (mid == WFM_BAR_RAIN) {
        wfTextC(WF_F12, "NEXT 2H PRECIPITATION", CX, 228, 0x3DFD);
        int pk = 10;
        for (int i = 0; i < min(12, wxRainN); i++) if (wxRain[i * 2 % wxRainN] > pk) pk = wxRain[i * 2 % wxRainN];
        for (int i = 0; i < 12; i++) {
          int raw = (wxRainN > 0) ? max(0, wxRain[(i * wxRainN) / 12]) : ((i == 3 || i == 4) ? 20 : 4);
          int bh = max(8, min(50, raw * 50 / pk));
          gfx->fillRoundRect(96 + i * 24, 294 - bh, 14, bh, 4, 0x3DFD);
        }
      } else {
        wfTextC(WF_F12, cyc.hr > 0 ? "LIVE HEART RATE TREND" : "ELEVATION * ACTIVITY", CX, 228, pri);
        for (int i = 0; i < 12; i++) {
          int vv = (cyc.hrHistN > 0) ? cyc.hrHist[(i * cyc.hrHistN) / 12] : (84 + ((i * 19 + 7) % 58));
          int bh = constrain((vv - 55) / 2, 10, 52);
          gfx->fillRoundRect(96 + i * 24, 294 - bh, 14, bh, 4, pri);
        }
      }
      wfDrawCompCircle(142, 356, 34, c.slots[4], pri, false, now);
      wfDrawCompCircle(233, 372, 34, c.slots[5], pri, false, now);
      wfDrawCompCircle(324, 356, 34, c.slots[6], pri, false, now);
      break;
    }

    // -------- 2: Infograph 图文暗夜（影棚金属刻度环 + 4 渐变弧 + 4 子盘 + 立体指针） --------
    case 2: {
      if (wfEnsureBase(2, 0, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t mono = (c.variant & 1) ? 0xE73C : 0;
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], mono);
      wfDrawCompCircle(233, 146, 34, c.slots[4], mono, false, now);
      wfDrawCompCircle(146, 233, 36, c.slots[5], mono, false, now);
      wfDrawCompCircle(320, 233, 36, c.slots[6], mono, false, now);
      wfDrawCompCircle(233, 320, 34, c.slots[7], mono, false, now);
      wfDrawProHands(CX, CX, 186, H, Mi, S, mono ? mono : 0xFA23);
      break;
    }

    // -------- 3: Wayfinder 暗夜寻路者（双圈战术罗盘 + 5 槽 + 立体指针） --------
    case 3: {
      bool compMode = (c.variant & 1) != 0;
      if (wfEnsureBase(3, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t pri = pal.pri;
      if (compMode) {
        char hb[16]; snprintf(hb, sizeof(hb), "%s %d~", wfDirLabel(wfHeadingDeg), wfHeadingDeg);
        wfTextC(WF_F18, String(hb), CX, 134, pri, true);
      } else {
        wfTextC(WF_F12, String(dateStr), CX, 136, 0xCE79, true);
      }
      wfDrawCornerArc(0, c.slots[0], pri);
      wfDrawCornerArc(1, c.slots[1], pri);
      wfDrawCompCircle(162, 233, 32, c.slots[2], pri, false, now);
      wfDrawCompCircle(304, 233, 32, c.slots[3], pri, false, now);
      wfDrawCompCircle(233, 300, 30, c.slots[4], pri, false, now);
      wfDrawProHands(CX, CX, 162, H, Mi, S, pri);
      break;
    }

    // -------- 4: Hermès 爱马仕暗夜（影棚幸运马 + 自动眨眼 / 黑橙斜拼 + 立体指针） --------
    case 4: {
      if (wfEnsureBase(4, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      if (!(c.variant & 1)) {
        // 幸运马眨眼动画（精确覆盖马眼 195,188）
        bool blink = ((now / 3400) % 4 == 0) && ((now % 3400) < 170);
        if (blink) {
          aaDisc(195, 188, 12.5f, 0xF282);
          wfSdfCapsule(185, 189, 205, 189, 1.8f, 0x1082, 255);
        }
      }
      wfDrawCompCircle(112, 112, 34, c.slots[0], 0, true, now);
      wfDrawCompCircle(354, 112, 34, c.slots[1], 0, true, now);
      wfDrawProHands(CX, CX, 174, H, Mi, S, 0xF2A2);
      break;
    }

    // -------- 5: Nike Globe 3D 地球 / 霓虹双翼（真曲率 Swoosh + 抗锯齿粗斜体字） --------
    case 5: {
      if (wfEnsureBase(5, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t nk = pal.nike;
      if (c.variant & 1) {
        // Nike 荧光双翼 + 右侧粗斜体数字
        wfScaledTextC(WF_NIKE, hhStr, 316, 224, 1.12f, 1.12f, C_WHITE, true);
        wfScaledTextC(WF_NIKE, mmStr, 302, 314, 1.12f, 1.12f, C_WHITE, true);
      } else {
        // Wu 亚像素抗锯齿 3D 自转经纬地球线框
        float ph = (now % 18000) / 18000.0f * 3.14159f;
        const float R_G = 132.0f;
        for (int m = -3; m <= 3; m++) {
          float angM = ph + m * 0.45f;
          float rx = cosf(angM) * R_G;
          uint8_t al = (uint8_t)(48 + 46 * fabsf(sinf(angM)));
          float px = CX + rx * 0.0f, py = CX - R_G;
          for (int step = 1; step <= 24; step++) {
            float th = -1.5707963f + step * (3.1415926f / 24.0f);
            float nx = CX + rx * cosf(th), ny = CX + R_G * sinf(th);
            wfAaLine(px, py, nx, ny, 0xCE79, al);
            px = nx; py = ny;
          }
        }
        for (int lat = -60; lat <= 60; lat += 30) {
          float yOff = sinf(lat * 0.01745329f) * R_G;
          float w = cosf(lat * 0.01745329f) * R_G;
          wfAaLine(CX - w, CX + yOff, CX + w, CX + yOff, 0xCE79, 68);
        }
        // 真抗锯齿超粗斜体叠字 10 / 09
        wfScaledTextC(WF_NIKE, hhStr, CX + 4, CX - 42, 1.16f, 1.16f, C_WHITE, true);
        wfScaledTextC(WF_NIKE, mmStr, CX - 4, CX + 40, 1.16f, 1.16f, C_WHITE, true);
      }
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], nk);
      break;
    }

    // -------- 6: Solar Analog 暗夜日晷（24bit 丝滑钴蓝光影 + 立体指针） --------
    case 6: {
      if (wfEnsureBase(6, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(174, 120, 118, 32, c.slots[0], 0x967F);
      wfDrawCompPill(174, 318, 118, 32, c.slots[1], 0x967F);
      wfDrawProHands(CX, CX, 186, H, Mi, S, 0x3DFD);
      break;
    }

    // -------- 7: GMT 百事圈 / 雪碧圈（陶瓷 24h 表圈 + 3点日历 + GMT 副针） --------
    case 7: {
      if (wfEnsureBase(7, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfTextC(WF_F18, String(D), 332, 233, C_WHITE);
      wfDrawCompCircle(148, 233, 34, c.slots[0], 0, false, now);
      wfDrawCompCircle(233, 314, 34, c.slots[1], 0, false, now);
      wfDrawProHands(CX, CX, 174, H, Mi, S, 0xFA23, true);
      break;
    }

    // -------- 8: California 加利福尼亚（复古半罗马半阿拉伯 + 立体指针） --------
    case 8: {
      if (wfEnsureBase(8, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(174, 124, 118, 34, c.slots[0], 0xFDE4);
      wfDrawCompCircle(233, 312, 38, c.slots[1], 0, false, now);
      wfDrawProHands(CX, CX, 182, H, Mi, S, 0xFDE4);
      break;
    }

    // -------- 9: Metropolitan 大都会（英伦暗墨绿 + 纤长艺术数字 + 立体指针） --------
    case 9: {
      if (wfEnsureBase(9, 0, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(180, 308, 106, 32, c.slots[0], 0x8775);
      wfDrawProHands(CX, CX, 184, H, Mi, S, 0xE73C);
      break;
    }

    // -------- 10: Flux 液态流光 / Numerals Duo 撞色巨字 --------
    case 10: {
      gfx->fillScreen(C_BLACK);
      if (c.variant & 1) {
        wfScaledTextC(WF_FLUX, hhStr, CX, 174, 1.38f, 1.38f, 0xFF31, false);
        wfScaledTextC(WF_FLUX, mmStr, CX, 304, 1.38f, 1.38f, pal.pri, false);
      } else {
        int level = 418 - (S * 336) / 59;
        for (int y = level; y < LCD_HEIGHT; y++) {
          float t = (float)(y - level) / (float)max(1, LCD_HEIGHT - level);
          uint16_t rowC = blend565(pal.pri, 0x0842, (int)(t * 215.0f));
          gfx->drawFastHLine(0, y, LCD_WIDTH, rowC);
        }
        // 液面发光高光边线
        gfx->drawFastHLine(0, max(0, level - 1), LCD_WIDTH, blend565(pal.pri, C_WHITE, 140));
        gfx->drawFastHLine(0, level, LCD_WIDTH, C_WHITE);
        wfScaledTextC(WF_FLUX, hhStr, CX, 174, 1.38f, 1.38f, C_WHITE, true);
        wfScaledTextC(WF_FLUX, mmStr, CX, 304, 1.38f, 1.38f, C_WHITE, true);
      }
      wfDrawCompPill(150, 46,  166, 32, c.slots[0], C_WHITE);
      wfDrawCompPill(138, 386, 190, 34, c.slots[1], C_WHITE);
      break;
    }

    // -------- 11: Activity 活力三环（真 SDF 3D 重叠光环 + 抗锯齿时钟 + 3 槽） --------
    case 11: {
      gfx->fillScreen(C_BLACK);
      wfScaledTextC(GA_X, timeStr, CX, 82, 0.66f, 0.66f, C_WHITE, false);
      const uint16_t cA[3] = { 0xE008, 0x4EA3, 0x059F };
      const uint16_t cB[3] = { 0xF9CE, 0xB7E4, 0x57FF };
      const uint16_t bg[3] = { 0x3002, 0x11A0, 0x0164 };
      const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.14f, 0.96f),
                            constrain(wfTodayMin  / 60.0f,  0.14f, 0.96f),
                            constrain(wfTodayKcal / 500.0f, 0.14f, 0.96f) };
      const float rr[3] = { 92.0f, 66.0f, 40.0f };
      for (int i = 0; i < 3; i++) {
        wfSdfArc(CX, 224, rr[i], 19.0f, -90.0f, 269.5f, bg[i], bg[i]);
        wfSdfArc(CX, 224, rr[i], 19.0f, -90.0f, -90.0f + 356.0f * rf[i], cA[i], cB[i], true);
      }
      wfDrawCompCircle(128, 356, 36, c.slots[0], 0, false, now);
      wfDrawCompCircle(233, 372, 36, c.slots[1], 0, false, now);
      wfDrawCompCircle(338, 356, 36, c.slots[2], 0, false, now);
      break;
    }
  }
}

// ================= 表盘廊 (wfUiMode==1) & 原地编辑 (wfUiMode==2) =================
static void wfDrawGalleryOverlay() {
  uint16_t *fb = gfx->getFramebuffer();
  if (fb) {
    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX;
      uint16_t *row = fb + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX;
        if (dx * dx + dy * dy > 168 * 168) {
          uint16_t c = row[x];
          row[x] = (uint16_t)((((c >> 11) & 31) >> 2) << 11 | (((c >> 5) & 63) >> 2) << 5 | ((c & 31) >> 2));
        }
      }
    }
  }
  wfSdfArc(CX, CX, 168.0f, 4.0f, 0.0f, 359.5f, 0x3DFD, 0x847F);

  wfFillGlassRect(118, 22, 230, 38, 19, 0x0842, 238, 0x3DFD);
  char title[28];
  snprintf(title, sizeof(title), "%d/12 %s", (int)wfGalleryIdx + 1, WF_NAMES[wfGalleryIdx]);
  wfTextC(WF_F18, String(title), CX, 41, C_WHITE);

  wfFillGlassDisc(38, CX, 24, 0x10A3, 230, 0x5AEB);
  wfTextC(WF_F18, "-", 38, CX, C_WHITE);
  wfFillGlassDisc(428, CX, 24, 0x10A3, 230, 0x5AEB);
  wfTextC(WF_F18, "+", 428, CX, C_WHITE);

  wfFillGlassRect(108, 392, 114, 42, 21, 0x18E4, 240, 0x6B4D);
  wfTextC(WF_F18, "EDIT", 165, 413, C_WHITE);
  wfFillGlassRect(244, 392, 114, 42, 21, 0x1C7F, 245, 0x3DFD);
  wfTextC(WF_F18, "OK", 301, 413, C_WHITE);
}

static void wfDrawEditOverlay() {
  WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
  wfGetSlots(wfGalleryIdx, hits, n);
  for (int i = 0; i < n; i++) {
    if (hits[i].kind == 0) wfDrawDashedCircle(hits[i].x, hits[i].y, hits[i].w + 4, 0x3DFD);
    else wfDrawDashedRect(hits[i].x - 3, hits[i].y - 3, hits[i].w + 6, hits[i].h + 6, 0x3DFD);
  }
  if (wfGalleryIdx == 0) wfDrawDashedRect(96, 152, 274, 154, 0xFDE4);

  wfFillGlassRect(128, 18, 210, 32, 16, 0x0842, 238, 0x3DFD);
  wfTextC(WF_F12, "TAP SLOT TO EDIT", CX, 34, 0x3DFD);

  wfFillGlassRect(78,  404, 92, 36, 18, 0x18E4, 240, 0x6B4D);
  wfTextC(WF_F12, "COLOR", 124, 422, C_WHITE);
  wfFillGlassRect(184, 404, 98, 36, 18, 0x18E4, 240, 0x6B4D);
  wfTextC(WF_F12, "STYLE", 233, 422, C_WHITE);
  wfFillGlassRect(296, 404, 92, 36, 18, 0x1C7F, 245, 0x3DFD);
  wfTextC(WF_F12, "DONE",  342, 422, C_WHITE);
}

// ================= 主渲染入口 & 触控交互 =================
void wfDrawStandby(bool force) {
  if (!wfInited) wfLoadNvs();
  if (!onWaitScreen || sliding) return;
  if (touchDown && wfUiMode == 0 && !force) return;

  unsigned long now = millis();
  int Y, Mo, D, H, Mi, S = -1;
  if (clkSyncMs) clkNow(Y, Mo, D, H, Mi, S);

  uint8_t targetFace = (wfUiMode != 0) ? wfGalleryIdx : wfState.activeFace;
  bool fastAnim = (targetFace == 0 && (wfState.stageHero != WFH_PURE || dynBgActive()))
               || (targetFace == 5 && !(wfState.faces[5].variant & 1))
               || (targetFace == 1 && wfState.faces[1].slots[3] >= WFM_ANIM_ZELDA)
               || (targetFace == 4 && !(wfState.faces[4].variant & 1));
  unsigned long minInterval = fastAnim ? 100UL : 250UL;
  if (!force && !wfDirty && !fastAnim && S == wfLastSec) return;
  if (!force && !wfDirty && (now - wfLastDrawMs < minInterval)) return;

  wfLastDrawMs = now; wfLastSec = S; wfDirty = false;
  wfRenderFace(targetFace, now);

  if (wfUiMode == 1) wfDrawGalleryOverlay();
  else if (wfUiMode == 2) wfDrawEditOverlay();
  else {
    if (waitSt == WAIT_LOST) {
      drawRedRing();
      wfTextC(WF_F18, "LINK LOST", CX, 418, C_RED, true);
    }
    drawPageDots();
  }
  needFlush = true;
}

void wfPollHold(unsigned long now, bool still) {
  if (!wfInited) wfLoadNvs();
  if (wfUiMode != 0 || page != 0 || !onWaitScreen || inNav || cycActive() ||
      callOn || pairOn || powerMenuOn || fxOn || saverActive || dragging || sliding) {
    if (!touchDown) wfLongFired = false;
    return;
  }
  if (!touchDown) { wfLongFired = false; return; }
  if (!wfLongFired && still && touchHoldAt && (now - touchHoldAt >= 500UL)) {
    wfLongFired = true; wfUiMode = 1; wfGalleryIdx = wfState.activeFace;
    wfDirty = true; dragAbort(); wfDrawStandby(true);
  }
}

bool wfHandleSwipe(int dx) {
  if (wfUiMode == 1) {
    if (dx < -30) wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT;
    else if (dx > 30) wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT;
    else return false;
    wfDirty = true; wfDrawStandby(true);
    return true;
  }
  return wfUiMode == 2;
}

bool wfHandleTap(int rawX, int rawY, unsigned long now) {
  (void)now;
  if (!wfInited) wfLoadNvs();
  if (wfLongFired) { wfLongFired = false; return true; }
  if (page != 0 || !onWaitScreen || inNav || cycActive()) return false;

  float vx = (float)rawX - CX, vy = (float)rawY - CX;
  touchVectorToCanvas(vx, vy);
  int x = (int)lroundf(CX + vx), y = (int)lroundf(CX + vy);

  if (wfUiMode == 1) {
    if (x < 82 && abs(y - CX) < 70) { wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT; wfDirty = true; wfDrawStandby(true); return true; }
    if (x > 384 && abs(y - CX) < 70) { wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT; wfDirty = true; wfDrawStandby(true); return true; }
    if (y >= 382 && x < CX) { wfUiMode = 2; wfDirty = true; wfDrawStandby(true); return true; }
    wfState.activeFace = wfGalleryIdx; wfSaveNvs(); wfNotifyPhone();
    wfUiMode = 0; wfDirty = true; wfDrawStandby(true); return true;
  }

  if (wfUiMode == 2) {
    if (y >= 396) {
      WfFaceCfg &c = wfState.faces[wfGalleryIdx];
      if (x < 178) c.pal = (c.pal + 1) % 5;
      else if (x < 288) c.variant = (c.variant + 1) % ((wfGalleryIdx == 8) ? 3 : 2);
      else { wfState.activeFace = wfGalleryIdx; wfSaveNvs(); wfNotifyPhone(); wfUiMode = 0; }
      wfDirty = true; wfDrawStandby(true); return true;
    }
    if (wfGalleryIdx == 0 && x >= 90 && x <= 376 && y >= 150 && y <= 312) {
      wfState.stageHero = (wfState.stageHero + 1) % WFH_COUNT;
      wfDirty = true; wfDrawStandby(true); return true;
    }
    WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
    wfGetSlots(wfGalleryIdx, hits, n);
    WfFaceCfg &c = wfState.faces[wfGalleryIdx];
    for (int i = 0; i < n; i++) {
      bool hit = (hits[i].kind == 0)
        ? ((x - hits[i].x) * (x - hits[i].x) + (y - hits[i].y) * (y - hits[i].y) <= (hits[i].w + 10) * (hits[i].w + 10))
        : (x >= hits[i].x - 6 && x <= hits[i].x + hits[i].w + 6 && y >= hits[i].y - 6 && y <= hits[i].y + hits[i].h + 6);
      if (hit) {
        c.slots[i] = (hits[i].type == 1) ? ((c.slots[i] + 1) % WFM_COUNT) : ((c.slots[i] + 1) % WF_COMP_COUNT);
        wfDirty = true; wfDrawStandby(true); return true;
      }
    }
    return true;
  }

  if (wfState.activeFace == 3 && (x - CX) * (x - CX) + (y - CX) * (y - CX) <= 95 * 95) {
    wfState.faces[3].variant ^= 1; wfSaveNvs(); wfNotifyPhone();
    wfDirty = true; wfDrawStandby(true); return true;
  }
  WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
  wfGetSlots(wfState.activeFace, hits, n);
  const WfFaceCfg &c = wfState.faces[wfState.activeFace];
  for (int i = 0; i < n; i++) {
    bool hit = (hits[i].kind == 0)
      ? ((x - hits[i].x) * (x - hits[i].x) + (y - hits[i].y) * (y - hits[i].y) <= (hits[i].w + 6) * (hits[i].w + 6))
      : (x >= hits[i].x && x <= hits[i].x + hits[i].w && y >= hits[i].y && y <= hits[i].y + hits[i].h);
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
