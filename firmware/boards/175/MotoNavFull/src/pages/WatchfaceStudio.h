#pragma once
// ================= musicA.240 Apple Watch 级高清暗夜 AMOLED 表盘工坊（12 款影棚终极精修版） =================
// 升级要点：
//   1. 零重叠 Apple Watch 四角弧：Infograph / Wayfinder / Nike Globe 全线升级完整光谱渐变轨 + 黑边空心指示点 + 弧外大号读数；
//   2. 12 款表盘尺寸/字号/质感全面精修：Bayer 抖动消色带、Flux 多段柔光波浪液态、各款大子盘与大胶囊、底部分页点自动淡隐；
//   3. 25~30fps 高帧动效：wfSdfArc 平方距离极速剔除 + Nike Globe / Mod Ultra / Hermès 局部 QSPI DMA (flushRect) + Stage/Flux 双缓冲异步推屏；
//   4. 丝滑大触控表盘廊与原地编辑：移除慢速逐像素暗化循环（切盘 <25ms），巨型内收 ‹/› 与 EDIT/OK/COLOR/STYLE/DONE 胶囊 + 实时反馈条 + 20px 轻划切盘。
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

static const char *WF_PAL_NAMES[5]  = { "ULTRA", "AURORA", "VOLT", "HERMES", "TITAN" };
static const char *WF_COMP_NAMES[13] = { "TEMP","RAIN","AQI","UVI","COMPASS","SUN","RINGS","TPMS","MUSIC","BPM","BAT","LEAN","OFF" };
static const char *WF_MID_NAMES[7]  = { "HR BAR","RAIN BAR","MUSIC","COMPASS","ZELDA","GTA VI","SHENHUA" };
static const char *WF_HERO_NAMES[6] = { "PURE","ZELDA","GTA VI","SHENHUA","RIDER","CUSTOM" };

static WfPersistState wfState;
static bool wfInited = false;
static uint8_t wfUiMode = 0;         // 0=正常待机, 1=表盘廊, 2=编辑槽位
static uint8_t wfGalleryIdx = 0;
static bool wfLongFired = false;
static unsigned long wfLastDrawMs = 0;
static int wfLastSec = -1;
static int wfLastMin = -1;
static bool wfDirty = true;
static bool wfDotsShown = false;
static bool wfHermesBlinkShown = false;
static char wfEditToast[24] = "";
static unsigned long wfEditToastUntil = 0;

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
    case 2: c.pal = 1; c.variant = 0; c.slots[0] = WFC_UVI;     c.slots[1] = WFC_WEATHER; c.slots[2] = WFC_AQI; c.slots[3] = WFC_BATTERY;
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
    case 0: addC(126, 356, 41); addC(233, 374, 41); addC(340, 356, 41); break;
    case 1: addC(142, 98, 34);  addC(233, 84, 34);  addC(324, 98, 34);  addR(72, 212, 322, 92, 1);
            addC(138, 354, 38); addC(233, 372, 38); addC(328, 354, 38); break;
    case 2: addC(92, 92, 42);   addC(374, 92, 42);  addC(92, 374, 42);  addC(374, 374, 42);
            addC(233, 140, 41); addC(140, 233, 41); addC(326, 233, 41); addC(233, 326, 41); break;
    case 3: addC(92, 92, 42);   addC(374, 92, 42);  addC(162, 233, 35); addC(304, 233, 35); addC(233, 302, 34); break;
    case 4: addC(106, 108, 39); addC(360, 108, 39); break;
    case 5: addC(92, 92, 42);   addC(374, 92, 42);  addC(92, 374, 42);  addC(374, 374, 42); break;
    case 6: addR(158, 114, 150, 38); addR(158, 314, 150, 38); break;
    case 7: addC(146, 233, 38); addC(233, 314, 38); break;
    case 8: addR(158, 118, 150, 38); addC(233, 308, 42); break;
    case 9: addR(161, 304, 144, 38); break;
    case 10: addR(135, 42, 196, 40); addR(135, 384, 196, 40); break;
    case 11: addC(124, 356, 40); addC(233, 374, 40); addC(342, 356, 40); break;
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

bool wfNeedsFastLoop() {
  if (!onWaitScreen || sliding || inNav || cycActive() || wfUiMode != 0 || lpModeOn) return false;
  uint8_t f = wfState.activeFace;
  if (f == 0 && (wfState.stageHero != WFH_PURE || dynBgActive())) return true;
  if (f == 5 && !(wfState.faces[5].variant & 1)) return true;
  if (f == 1 && wfState.faces[1].slots[3] >= WFM_ANIM_ZELDA) return true;
  if (f == 10 && !(wfState.faces[10].variant & 1)) return true;
  return false;
}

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
    int r = (c >> 11) & 31, b = c & 31;
    if (r > b + 4) {
      int lum = r;
      buf[i] = (uint16_t)(((tr * lum / 31) << 11) | ((tg * lum / 31) << 5) | (tb * lum / 31));
    }
  }
}

static void wfTintGmtSprite(uint16_t *buf) {
  for (int y = 0; y < LCD_HEIGHT; y++) {
    uint16_t *row = buf + (size_t)y * LCD_WIDTH;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      if (!c) continue;
      int r = (c >> 11) & 31, b = c & 31;
      if (b > r + 4 && b > 8) {
        row[x] = (uint16_t)(((r / 2) << 11) | (min(63, b * 2 + 4) << 5) | (b / 2));
      } else if (r > b + 5 && r > 7) {
        int lum = max(2, r / 4);
        row[x] = (uint16_t)((lum << 11) | ((lum * 2) << 5) | (lum + 1));
      }
    }
  }
}

static void wfTintCalifornia(uint16_t *buf, uint8_t mode) {
  for (int i = 0; i < LCD_WIDTH * LCD_HEIGHT; i++) {
    uint16_t c = buf[i];
    if (!c) continue;
    int r = (c >> 11) & 31, g = (c >> 5) & 63, b = c & 31;
    if (r < 12 && b >= r) {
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

static inline void wfBlitBaseDisc(int cx, int cy, int r) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !wfBaseBuf) return;
  int y0 = max(0, cy - r), y1 = min(LCD_HEIGHT - 1, cy + r);
  const int r2 = r * r;
  for (int y = y0; y <= y1; y++) {
    int dy = y - cy;
    int hw = (int)sqrtf((float)max(0, r2 - dy * dy));
    int x0 = max(0, cx - hw), x1 = min(LCD_WIDTH, cx + hw + 1);
    if (x1 > x0) {
      memcpy(fb + (size_t)y * LCD_WIDTH + x0, wfBaseBuf + (size_t)y * LCD_WIDTH + x0, (size_t)(x1 - x0) * 2);
    }
  }
}

static inline void wfBlitBaseRect(int x, int y, int w, int h) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !wfBaseBuf) return;
  if (x < 0) { w += x; x = 0; }
  if (y < 0) { h += y; y = 0; }
  if (x + w > LCD_WIDTH)  w = LCD_WIDTH - x;
  if (y + h > LCD_HEIGHT) h = LCD_HEIGHT - y;
  if (w <= 0 || h <= 0) return;
  for (int yy = 0; yy < h; yy++) {
    memcpy(fb + (size_t)(y + yy) * LCD_WIDTH + x, wfBaseBuf + (size_t)(y + yy) * LCD_WIDTH + x, (size_t)w * 2);
  }
}

// ================= 高速 SDF 抗锯齿原语 & 抗锯齿 TTF 排版 =================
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

static int wfTextC(const GlyphTier &t, const String &s, int cx, int cy, uint16_t col, bool shadow = false) {
  int yTop = cy - (int)t.capH / 2;
  if (shadow) drawGlyphText(t, s, cx + 1, yTop + 2, 0x0000, GA_CENTER);
  return drawGlyphText(t, s, cx, yTop, col, GA_CENTER);
}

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
      float rr = max(2.6f, 4.8f * sx);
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

// 极速真 SDF 抗锯齿圆弧（平方距离先行剔除 5x 提速 + 支持 2/3 色光谱渐变 + 3D 端点阴影）
static void wfSdfArc3(float cx, float cy, float r, float thick, float deg0, float deg1,
                      uint16_t colA, uint16_t colM, uint16_t colB, bool tipShadow = false) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  float span = deg1 - deg0;
  if (span <= 0.2f) return;
  if (span > 359.8f) span = 359.8f;
  const float halfT = thick * 0.5f;
  const float rOuter = r + halfT + 1.4f;
  const float rInner = max(0.0f, r - halfT - 1.4f);
  const float rOuter2 = rOuter * rOuter;
  const float rInner2 = rInner * rInner;
  const float invSpan = 1.0f / span;
  int x0 = max(0, (int)floorf(cx - rOuter)), x1 = min(LCD_WIDTH - 1, (int)ceilf(cx + rOuter));
  int y0 = max(0, (int)floorf(cy - rOuter)), y1 = min(LCD_HEIGHT - 1, (int)ceilf(cy + rOuter));

  float rad0 = deg0 * 0.01745329f, rad1 = (deg0 + span) * 0.01745329f;
  float c0x = cx + cosf(rad0) * r, c0y = cy + sinf(rad0) * r;
  float c1x = cx + cosf(rad1) * r, c1y = cy + sinf(rad1) * r;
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

  const bool solid = (colA == colB && (colM == 0 || colM == colA));
  for (int py = y0; py <= y1; py++) {
    float dy = (float)py - cy;
    float dy2 = dy * dy;
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    for (int px = x0; px <= x1; px++) {
      float dx = (float)px - cx;
      float d2 = dx * dx + dy2;
      if (d2 > rOuter2 || d2 < rInner2) continue;
      float dist = sqrtf(d2);
      float ang = atan2f(dy, dx) * 57.29578f;
      float rel = ang - deg0;
      if (rel < 0.0f) rel += 360.0f;
      if (rel < 0.0f) rel += 360.0f;
      if (rel >= 360.0f) rel -= 360.0f;
      float sdf, tGrad;
      if (rel <= span) {
        sdf = fabsf(dist - r) - halfT;
        tGrad = rel * invSpan;
      } else {
        float dx0 = (float)px - c0x, dy0 = (float)py - c0y;
        float dx1 = (float)px - c1x, dy1 = (float)py - c1y;
        float e0 = dx0 * dx0 + dy0 * dy0;
        float e1 = dx1 * dx1 + dy1 * dy1;
        if (e0 < e1) { sdf = sqrtf(e0) - halfT; tGrad = 0.0f; }
        else         { sdf = sqrtf(e1) - halfT; tGrad = 1.0f; }
      }
      if (sdf >= 1.05f) continue;
      uint8_t a = (sdf <= -0.55f) ? 255 : (uint8_t)lroundf((1.05f - sdf) * 159.375f);
      uint16_t c;
      if (solid) c = colA;
      else if (colM) {
        c = (tGrad < 0.5f) ? blend565(colA, colM, (int)(tGrad * 510.0f))
                           : blend565(colM, colB, (int)((tGrad - 0.5f) * 510.0f));
      } else c = blend565(colA, colB, (int)(tGrad * 255.0f));
      row[px] = (a >= 255) ? c : blend565(row[px], c, a);
    }
  }
}

static inline void wfSdfArc(float cx, float cy, float r, float thick, float deg0, float deg1,
                            uint16_t colA, uint16_t colB, bool tipShadow = false) {
  wfSdfArc3(cx, cy, r, thick, deg0, deg1, colA, 0, colB, tipShadow);
}

static void wfSdfCapsule(float x0, float y0, float x1, float y1, float halfW, uint16_t col, uint8_t alpha = 255) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  float vx = x1 - x0, vy = y1 - y0;
  float len2 = vx * vx + vy * vy;
  if (len2 < 0.01f) return;
  float invLen2 = 1.0f / len2;
  float pad = halfW + 1.6f;
  float cut2 = (halfW + 1.1f) * (halfW + 1.1f);
  int bx0 = max(0, (int)floorf(min(x0, x1) - pad));
  int bx1 = min(LCD_WIDTH - 1, (int)ceilf(max(x0, x1) + pad));
  int by0 = max(0, (int)floorf(min(y0, y1) - pad));
  int by1 = min(LCD_HEIGHT - 1, (int)ceilf(max(y0, y1) + pad));
  for (int py = by0; py <= by1; py++) {
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    float wy = (float)py - y0;
    for (int px = bx0; px <= bx1; px++) {
      float wx = (float)px - x0;
      float t = (wx * vx + wy * vy) * invLen2;
      if (t < 0.0f) t = 0.0f; else if (t > 1.0f) t = 1.0f;
      float dx = wx - vx * t, dy = wy - vy * t;
      float d2 = dx * dx + dy * dy;
      if (d2 >= cut2) continue;
      float sdf = sqrtf(d2) - halfW;
      float cov = (sdf <= -0.5f) ? 1.0f : (1.1f - sdf) * 0.625f;
      uint8_t a = (uint8_t)lroundf(cov * alpha);
      if (a) row[px] = (a >= 255) ? col : blend565(row[px], col, a);
    }
  }
}

static void wfDrawProHands(int cx, int cy, int r, int H, int Mi, int S, uint16_t secCol, bool showGmt = false) {
  float ah = ((H % 12) + Mi / 60.0f) * 0.52359878f - 1.5707963f;
  float am = (Mi + S / 60.0f) * 0.10471976f - 1.5707963f;
  float as = S * 0.10471976f - 1.5707963f;

  float hx = cx + cosf(ah) * r * 0.56f, hy = cy + sinf(ah) * r * 0.56f;
  float hMidX = cx + cosf(ah) * 24.0f,  hMidY = cy + sinf(ah) * 24.0f;
  float mx = cx + cosf(am) * r * 0.86f, my = cy + sinf(am) * r * 0.86f;
  float mMidX = cx + cosf(am) * 24.0f,  mMidY = cy + sinf(am) * 24.0f;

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

  wfSdfCapsule(cx + 3, cy + 4, hx + 3, hy + 4, 6.2f, 0x0000, 130);
  wfSdfCapsule(cx, cy, hx, hy, 2.4f, 0xAD55, 255);
  wfSdfCapsule(hMidX, hMidY, hx, hy, 6.0f, 0xBDF7, 255);
  wfSdfCapsule(hMidX + cosf(ah) * 3.0f, hMidY + sinf(ah) * 3.0f,
               hx - cosf(ah) * 2.0f, hy - sinf(ah) * 2.0f, 4.2f, C_WHITE, 255);

  wfSdfCapsule(cx + 3, cy + 4, mx + 3, my + 4, 5.0f, 0x0000, 130);
  wfSdfCapsule(cx, cy, mx, my, 2.0f, 0xAD55, 255);
  wfSdfCapsule(mMidX, mMidY, mx, my, 4.8f, 0xBDF7, 255);
  wfSdfCapsule(mMidX + cosf(am) * 3.0f, mMidY + sinf(am) * 3.0f,
               mx - cosf(am) * 2.0f, my - sinf(am) * 2.0f, 3.2f, C_WHITE, 255);

  float sx = cx + cosf(as) * r * 0.95f, sy = cy + sinf(as) * r * 0.95f;
  float tx = cx - cosf(as) * 28.0f,     ty = cy - sinf(as) * 28.0f;
  wfSdfCapsule(tx + 2, ty + 3, sx + 2, sy + 3, 1.8f, 0x0000, 110);
  wfSdfCapsule(tx, ty, sx, sy, 1.6f, secCol, 255);
  aaDisc(cx + 1, cy + 2, 10.5f, 0x0000);
  aaDisc(cx, cy, 9.2f, 0xDEFB);
  aaDisc(cx, cy, 7.2f, secCol);
  aaDisc(cx, cy, 3.4f, C_BLACK);
}

static void wfFillGlassDisc(int cx, int cy, int r, uint16_t fill, uint8_t alpha, uint16_t rim) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const float rf = (float)r;
  const float rOut2 = (rf + 1.0f) * (rf + 1.0f);
  const float rIn2  = (rf - 2.0f) * (rf - 2.0f);
  int x0 = max(0, cx - r - 1), x1 = min(LCD_WIDTH - 1, cx + r + 1);
  int y0 = max(0, cy - r - 1), y1 = min(LCD_HEIGHT - 1, cy + r + 1);
  for (int y = y0; y <= y1; y++) {
    float dy = (float)(y - cy), dy2 = dy * dy;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = x0; x <= x1; x++) {
      float dx = (float)(x - cx);
      float d2 = dx * dx + dy2;
      if (d2 > rOut2) continue;
      if (d2 < rIn2) {
        row[x] = wfBlendAlpha(row[x], fill, alpha);
      } else {
        float d = sqrtf(d2);
        float cov = (d <= rf - 0.6f) ? 1.0f : constrain((rf + 1.0f - d) * 0.625f, 0.0f, 1.0f);
        uint8_t ra = (uint8_t)(cov * (dy < 0 ? 125.0f : 60.0f));
        row[x] = wfBlendAlpha(row[x], rim, ra);
      }
    }
  }
}

static void wfFillGlassRect(int x, int y, int w, int h, int rad, uint16_t fill, uint8_t alpha, uint16_t rim) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  int x0 = max(0, x), y0 = max(0, y);
  int x1 = min(LCD_WIDTH - 1, x + w - 1), y1 = min(LCD_HEIGHT - 1, y + h - 1);
  int r2 = rad * rad, rIn2 = (rad > 2) ? (rad - 2) * (rad - 2) : 0;
  for (int py = y0; py <= y1; py++) {
    uint16_t *row = fb + (size_t)py * LCD_WIDTH;
    int dy = 0;
    if (py < y + rad) dy = (y + rad) - py;
    else if (py > y + h - 1 - rad) dy = py - (y + h - 1 - rad);
    int dy2 = dy * dy;
    for (int px = x0; px <= x1; px++) {
      int dx = 0;
      if (px < x + rad) dx = (x + rad) - px;
      else if (px > x + w - 1 - rad) dx = px - (x + w - 1 - rad);
      int d2 = dx * dx + dy2;
      if (d2 > r2) continue;
      bool edge = (px <= x + 1 || px >= x + w - 2 || py <= y + 1 || py >= y + h - 2 || (rad > 2 && d2 >= rIn2));
      row[px] = wfBlendAlpha(row[px], edge ? rim : fill, edge ? 145 : alpha);
    }
  }
}

static void wfDrawDashedCircle(int cx, int cy, int r, uint16_t col) {
  for (int d = 0; d < 360; d += 18) wfSdfArc(cx, cy, r, 3.2f, (float)d, (float)(d + 9), col, col);
}

static void wfDrawDashedRect(int x, int y, int w, int h, uint16_t col) {
  for (int xx = x; xx < x + w; xx += 14) {
    int l = min(8, x + w - xx);
    gfx->fillRect(xx, y, l, 3, col); gfx->fillRect(xx, y + h - 3, l, 3, col);
  }
  for (int yy = y; yy < y + h; yy += 14) {
    int l = min(8, y + h - yy);
    gfx->fillRect(x, yy, 3, l, col); gfx->fillRect(x + w - 3, yy, 3, l, col);
  }
}

// ================= 12 项活插件数据 + 3 色光谱渐变 =================
struct WfCompView {
  char shortLb[8];
  char val[12];
  char sub[10];
  uint16_t colA, colM, colB;
  float frac;
};

static const char *wfDirLabel(int deg) {
  static const char *D[8] = {"N","NE","E","SE","S","SW","W","NW"};
  return D[((deg + 22) % 360) / 45];
}

static void wfBuildComp(uint8_t id, WfCompView &v) {
  v.shortLb[0] = v.val[0] = v.sub[0] = 0;
  v.colA = 0x3DFD; v.colM = 0; v.colB = 0x3DFD; v.frac = 0.5f;
  switch (id) {
    case WFC_WEATHER:
      strcpy(v.shortLb, "TMP"); v.colA = 0x3DFD; v.colM = 0x4EE8; v.colB = 0xFCA3;
      if (wxHave) {
        snprintf(v.val, sizeof(v.val), "%d~", wxTemp);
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
        v.frac = constrain((float)(wxTemp - lo) / (float)max(1, hi - lo), 0.14f, 0.94f);
      } else { strcpy(v.val, "--~"); strcpy(v.sub, "WX"); v.frac = 0.10f; }
      break;
    case WFC_RAIN: {
      strcpy(v.shortLb, "RAIN"); v.colA = 0x25DF; v.colM = 0x3DFD; v.colB = 0x87FF;
      int pk = 0;
      for (int i = 0; i < wxRainN && i < 24; i++) if (wxRain[i] > pk) pk = wxRain[i];
      if (wxRainN > 0) {
        int pct = min(100, pk > 0 ? max(15, pk / 3) : 0);
        snprintf(v.val, sizeof(v.val), "%d%%", pct); strcpy(v.sub, pk > 0 ? "2H" : "DRY"); v.frac = pct / 100.0f;
      } else if (wxHave && wxHourly && wxN > 0) {
        snprintf(v.val, sizeof(v.val), "%d%%", wxFl[0]); strcpy(v.sub, "1H"); v.frac = constrain(wxFl[0] / 100.0f, 0.05f, 1.0f);
      } else { strcpy(v.val, "0%"); strcpy(v.sub, "DRY"); v.frac = 0.08f; }
      break;
    }
    case WFC_AQI:
      strcpy(v.shortLb, "AQI"); v.colA = 0x2747; v.colM = 0xFDE4; v.colB = 0xF928;
      if (wxAQI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxAQI);
        strcpy(v.sub, wxAQI <= 50 ? "GOOD" : (wxAQI <= 100 ? "MOD" : "POOR"));
        v.frac = constrain(wxAQI / 200.0f, 0.08f, 0.96f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "AIR"); v.frac = 0.08f; }
      break;
    case WFC_UVI:
      strcpy(v.shortLb, "UVI"); v.colA = 0x2747; v.colM = 0xFDE4; v.colB = 0xF9CE;
      if (wxUVI >= 0) {
        snprintf(v.val, sizeof(v.val), "%d", wxUVI);
        strcpy(v.sub, wxUVI <= 2 ? "LOW" : wxUVI <= 5 ? "MOD" : "HIGH");
        v.frac = constrain(wxUVI / 11.0f, 0.12f, 0.96f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "UV"); v.frac = 0.08f; }
      break;
    case WFC_COMPASS:
      strcpy(v.shortLb, wfDirLabel(wfHeadingDeg));
      snprintf(v.val, sizeof(v.val), "%d~", wfHeadingDeg);
      if (cyc.eleM != 0) snprintf(v.sub, sizeof(v.sub), "%dM", cyc.eleM);
      else strcpy(v.sub, "DEG");
      v.colA = 0xFA23; v.colM = 0xFC84; v.colB = 0xFDE4; v.frac = wfHeadingDeg / 360.0f;
      break;
    case WFC_SUN: {
      int Y, Mo, D, H, Mi, S; int curM = 12 * 60;
      if (clkSyncMs) { clkNow(Y, Mo, D, H, Mi, S); curM = H * 60 + Mi; }
      bool toSet = (curM >= wfSunriseMin && curM < wfSunsetMin);
      int tgt = toSet ? wfSunsetMin : wfSunriseMin;
      strcpy(v.shortLb, toSet ? "SET" : "RISE");
      snprintf(v.val, sizeof(v.val), "%02d:%02d", tgt / 60, tgt % 60);
      strcpy(v.sub, "SUN"); v.colA = 0xFDE4; v.colM = 0xFCA3; v.colB = 0xFA23;
      v.frac = toSet ? constrain((float)(curM - wfSunriseMin) / (float)max(60, wfSunsetMin - wfSunriseMin), 0.08f, 0.96f) : 0.25f;
      break;
    }
    case WFC_RINGS:
      strcpy(v.shortLb, "KM"); snprintf(v.val, sizeof(v.val), "%.1f", wfTodayKm10 / 10.0f);
      strcpy(v.sub, "RIDE"); v.colA = 0xF889; v.colM = 0x9745; v.colB = 0x06DF;
      v.frac = constrain(wfTodayKm10 / 300.0f, 0.10f, 0.96f);
      break;
    case WFC_TPMS:
      strcpy(v.shortLb, "TPMS");
      if (tpValid) {
        snprintf(v.val, sizeof(v.val), "%d", tpFrontKpa);
        snprintf(v.sub, sizeof(v.sub), "R%d", tpRearKpa);
        bool warn = (tpFrontKpa < 180 || tpRearKpa < 180 || tpFrontTemp > 60 || tpRearTemp > 60);
        v.colA = warn ? 0xF800 : 0x26EB; v.colM = 0; v.colB = warn ? 0xFA23 : 0x4EE8;
        v.frac = constrain(tpFrontKpa / 300.0f, 0.15f, 0.96f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "KPA"); v.colA = 0x26EB; v.colB = 0x4EE8; v.frac = 0.10f; }
      break;
    case WFC_MUSIC:
      strcpy(v.shortLb, musicPlaying ? "PLAY" : "MUS");
      strcpy(v.val, musicPlaying ? "ON" : (musicHave ? "II" : "--"));
      strcpy(v.sub, "TAP"); v.colA = 0x3DFD; v.colM = 0x6C9F; v.colB = 0xB47F; v.frac = musicPlaying ? 0.78f : 0.18f;
      break;
    case WFC_HR:
      strcpy(v.shortLb, "BPM");
      if (cyc.hr > 0) {
        snprintf(v.val, sizeof(v.val), "%d", cyc.hr); snprintf(v.sub, sizeof(v.sub), "Z%d", cyc.zone);
        v.colA = cycZoneColor(cyc.zone); v.colM = 0; v.colB = 0xF889;
        v.frac = constrain((cyc.hr - 50) / 140.0f, 0.10f, 0.96f);
      } else { strcpy(v.val, "--"); strcpy(v.sub, "HR"); v.colA = 0xF9CC; v.colB = 0xF889; v.frac = 0.08f; }
      break;
    case WFC_BATTERY:
      strcpy(v.shortLb, "BAT");
      if (batPct >= 0) {
        snprintf(v.val, sizeof(v.val), "%d%%", batPct); strcpy(v.sub, "PWR");
        v.colA = batPct <= 15 ? 0xF800 : (batPct <= 35 ? 0xFCE0 : 0x26EB);
        v.colB = batPct <= 15 ? 0xFA23 : 0x87F4;
        v.frac = constrain(batPct / 100.0f, 0.06f, 0.98f);
      } else { strcpy(v.val, "USB"); strcpy(v.sub, "PWR"); v.colA = 0x26EB; v.colB = 0x87F4; v.frac = 0.96f; }
      break;
    case WFC_LEAN: {
      strcpy(v.shortLb, "LEAN"); float gv = liveG(); int ld = (int)lroundf(fabsf(leanDeg));
      snprintf(v.val, sizeof(v.val), "%d~", ld); snprintf(v.sub, sizeof(v.sub), "%.1fG", gv);
      v.colA = 0x847F; v.colM = 0; v.colB = 0xF396; v.frac = constrain(ld / 45.0f, 0.08f, 0.96f);
      break;
    }
    default: break;
  }
}

// ================= 高清复杂功能绘制（大字号 + 零重叠 Apple Watch 四角光谱弧） =================
static void wfDrawCompCircle(int cx, int cy, int r, uint8_t compId, uint16_t monoCol, bool glass, unsigned long now = 0) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t cA = monoCol ? monoCol : v.colA;
  uint16_t cM = monoCol ? 0       : v.colM;
  uint16_t cB = monoCol ? monoCol : v.colB;
  wfFillGlassDisc(cx, cy, r, glass ? 0x0842 : 0x10A3, glass ? 198 : 238, 0x6B4D);

  if (compId == WFC_RINGS) {
    const uint16_t rc[3] = { monoCol ? monoCol : (uint16_t)0xF889,
                             monoCol ? monoCol : (uint16_t)0x9745,
                             monoCol ? monoCol : (uint16_t)0x06DF };
    const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.14f, 0.96f),
                          constrain(wfTodayMin  / 60.0f,  0.14f, 0.96f),
                          constrain(wfTodayKcal / 500.0f, 0.14f, 0.96f) };
    const float rr[3] = { r * 0.72f, r * 0.50f, r * 0.28f };
    float th = max(4.4f, r * 0.16f);
    for (int i = 0; i < 3; i++) {
      wfSdfArc(cx, cy, rr[i], th, -90.0f, 269.5f, 0x2104, 0x2104);
      wfSdfArc(cx, cy, rr[i], th, -90.0f, -90.0f + 356.0f * rf[i], rc[i], rc[i], true);
    }
    return;
  }

  float arcR = r - 3.2f;
  wfSdfArc(cx, cy, arcR, 4.4f, 135.0f, 405.0f, 0x2945, 0x2945);
  if (v.frac > 0.01f) wfSdfArc3(cx, cy, arcR, 4.4f, 135.0f, 135.0f + 270.0f * v.frac, cA, cM, cB);

  wfTextC(WF_F12, String(v.shortLb), cx, cy - r * 46 / 100, cB);
  if (compId == WFC_MUSIC && musicPlaying) {
    for (int b = 0; b < 4; b++) {
      int bh = 9 + (int)(12.0f * (0.5f + 0.5f * sinf((now / 130.0f) + b * 1.4f)));
      gfx->fillRoundRect(cx - 14 + b * 8, cy + 9 - bh, 5, bh, 2, cA);
    }
    wfTextC(WF_F12, "PLAY", cx, cy + r * 46 / 100, 0xAD55);
  } else {
    bool useSmall = (strlen(v.val) >= 5) || (r < 34);
    wfTextC(useSmall ? WF_F12 : WF_F18, String(v.val), cx, cy + 1, C_WHITE);
    wfTextC(WF_F12, String(v.sub), cx, cy + r * 48 / 100, 0xAD55);
  }
}

// 100% 零重叠 Apple Watch 风格四角光谱弧：完整渐变轨 + 滑动黑边空心圆环指示点 + 弧端短标 + 弧外大号白字
static void wfDrawCornerArc(uint8_t quad, uint8_t compId, uint16_t monoCol,
                            float arcR = 180.0f, float valR = 209.0f, float lbR = 186.0f) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t cA = monoCol ? monoCol : v.colA;
  uint16_t cM = monoCol ? 0       : v.colM;
  uint16_t cB = monoCol ? blend565(monoCol, 0xFFE0, 85) : v.colB;

  static const float A0[4]     = { 204.0f, 294.0f, 114.0f,  24.0f };
  static const float A1[4]     = { 246.0f, 336.0f, 156.0f,  66.0f };
  static const float LB_ANG[4] = { 191.0f, 349.0f, 169.0f,  11.0f };
  static const float MD_ANG[4] = { 225.0f, 315.0f, 135.0f,  45.0f };

  // 1. 完整光谱渐变弧条（贴齐真实 Apple Watch Infograph 观感）
  wfSdfArc3(CX, CX, arcR, 7.6f, A0[quad], A1[quad], cA, cM, cB);

  // 2. Apple Watch 标志性黑边白环滑动指示点
  float t = constrain(v.frac, 0.04f, 0.96f);
  float indAng = (A0[quad] + (A1[quad] - A0[quad]) * t) * 0.01745329f;
  float ix = CX + cosf(indAng) * arcR;
  float iy = CX + sinf(indAng) * arcR;
  uint16_t dotC = cM ? ((t < 0.5f) ? blend565(cA, cM, (int)(t * 510.0f)) : blend565(cM, cB, (int)((t - 0.5f) * 510.0f)))
                     : blend565(cA, cB, (int)(t * 255.0f));
  aaDisc(ix, iy, 6.2f, C_BLACK);
  aaDisc(ix, iy, 4.9f, C_WHITE);
  aaDisc(ix, iy, 3.0f, dotC);

  // 3. 弧端彩色短标（远离刻度与渐变弧，零重叠）
  float la = LB_ANG[quad] * 0.01745329f;
  wfTextC(WF_F12, String(v.shortLb), (int)lroundf(CX + cosf(la) * lbR), (int)lroundf(CX + sinf(la) * lbR), cA, true);

  // 4. 弧外居中大号白色数值（1~3字符用 WF_F24 28px，4+字符如 100% 用 WF_F18 22px，绝不触碰弧条或圆边）
  float va = MD_ANG[quad] * 0.01745329f;
  const GlyphTier &vt = (strlen(v.val) >= 4) ? WF_F18 : WF_F24;
  wfTextC(vt, String(v.val), (int)lroundf(CX + cosf(va) * valR), (int)lroundf(CX + sinf(va) * valR), C_WHITE, true);
}

static void wfDrawCompPill(int x, int y, int w, int h, uint8_t compId, uint16_t monoCol) {
  if (compId >= WFC_NONE) return;
  WfCompView v; wfBuildComp(compId, v);
  uint16_t col = monoCol ? monoCol : v.colB;
  wfFillGlassRect(x, y, w, h, h / 2, 0x10A3, 224, 0x6B4D);
  String s = String(v.shortLb) + " " + String(v.val);
  const GlyphTier &ft = (s.length() >= 10) ? WF_F12 : WF_F18;
  wfTextC(ft, s, x + w / 2, y + h / 2, col);
}

static void wfApplyStageVignette(uint8_t level) {
  if (level == 0) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  static const int TOP_A[4] = { 0, 100, 155, 208 };
  static const int BOT_A[4] = { 0, 125, 182, 230 };
  const int topMax = TOP_A[min((int)level, 3)];
  const int botMax = BOT_A[min((int)level, 3)];
  for (int y = 0; y < 156; y++) {
    float t = (float)(156 - y) / 156.0f;
    int a = (int)(topMax * t * t);
    if (a <= 3) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    uint32_t k = 256 - a;
    for (int x = 0; x < LCD_WIDTH; x++) {
      uint16_t c = row[x];
      row[x] = (uint16_t)(((((c >> 11) & 31) * k >> 8) << 11) | ((((c >> 5) & 63) * k >> 8) << 5) | (((c & 31) * k) >> 8));
    }
  }
  for (int y = 290; y < LCD_HEIGHT; y++) {
    float t = (float)(y - 290) / (float)(LCD_HEIGHT - 290);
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

// ================= 局部高速动效子例程（30fps 局部 DMA 刷屏用） =================
static void wfDrawNikeGlobeCore(unsigned long now, const char *hhStr, const char *mmStr) {
  float ph = (now % 14000UL) / 14000.0f * 3.1415926f;
  const float R_G = 132.0f;
  for (int m = -3; m <= 3; m++) {
    float angM = ph + m * 0.45f;
    float rx = cosf(angM) * R_G;
    uint8_t al = (uint8_t)(52 + 54 * fabsf(sinf(angM)));
    float px = CX, py = CX - R_G;
    for (int step = 1; step <= 22; step++) {
      float th = -1.5707963f + step * (3.1415926f / 22.0f);
      float nx = CX + rx * cosf(th), ny = CX + R_G * sinf(th);
      wfAaLine(px, py, nx, ny, 0xCE79, al);
      px = nx; py = ny;
    }
  }
  for (int lat = -60; lat <= 60; lat += 30) {
    float yOff = sinf(lat * 0.01745329f) * R_G;
    float w = cosf(lat * 0.01745329f) * R_G;
    wfAaLine(CX - w, CX + yOff, CX + w, CX + yOff, 0xCE79, 74);
  }
  wfScaledTextC(WF_NIKE, hhStr, CX + 5, CX - 46, 1.28f, 1.28f, C_WHITE, true);
  wfScaledTextC(WF_NIKE, mmStr, CX - 5, CX + 44, 1.28f, 1.28f, C_WHITE, true);
}

static void wfDrawUltraMidModule(uint8_t mid, uint16_t pri, unsigned long now) {
  if (mid == WFM_MUSIC) {
    if (imgs[5].showW > 0) drawTextImgC(5, 226, 0xEE, C_WHITE);
    else wfTextC(WF_F18, musicPlaying ? "NOW PLAYING" : "MUSIC READY", CX, 240, C_WHITE);
    gfx->fillRoundRect(104, 274, 258, 8, 4, 0x2945);
    gfx->fillRoundRect(104, 274, musicPlaying ? 178 : 48, 8, 4, pri);
  } else if (mid == WFM_COMPASS) {
    char cb[32]; snprintf(cb, sizeof(cb), "%s %d~  ELE %dM", wfDirLabel(wfHeadingDeg), wfHeadingDeg, cyc.eleM);
    wfTextC(WF_F18, String(cb), CX, 240, pri);
    for (int x = 94; x <= 372; x += 14) {
      int h = ((x - 94) % 56 == 0) ? 20 : 10;
      gfx->fillRect(x, 290 - h, 3, h, (x == 234) ? C_WHITE : 0x5AEB);
    }
  } else if (mid == WFM_ANIM_ZELDA) {
    bool slash = (now / Z_ONLINE_FRAME_MS) % 2;
    int dy = (int)lroundf(3.0f * sinf((now % 2200UL) / 2200.0f * 6.2831853f));
    zBlit(CX - Z_ON_RAISE_W / 2 - 54, 229 + dy, Z_ON_RAISE_W, Z_ON_RAISE_H,
          slash ? Z_ON_SLASH_RGB : Z_ON_RAISE_RGB, slash ? Z_ON_SLASH_MASK : Z_ON_RAISE_MASK, 1);
    wfTextC(WF_F18, "ZELDA 40TH", CX + 44, 244, 0x3DFD);
    wfTextC(WF_F12, shownConn ? "MASTER CYCLE READY" : "STANDBY", CX + 44, 272, 0xAD55);
  } else if (mid == WFM_ANIM_GTA || mid == WFM_ANIM_SHENHUA) {
    bool gta = (mid == WFM_ANIM_GTA);
    uint16_t ac = gta ? 0xF396 : 0x3DFD;
    wfTextC(WF_F18, gta ? "GTA VI CHASE" : "SHENHUA FC", CX, 242, ac);
    float u = (float)(now % 2400UL) / 2400.0f;
    float wave = 0.5f - 0.5f * cosf(u * 6.2831853f);
    int ph = (int)lroundf(wave * 224.0f);
    gfx->fillRoundRect(96, 274, 274, 8, 4, 0x2104);
    gfx->fillRoundRect(96 + ph, 270, 50, 16, 8, ac);
  } else if (mid == WFM_BAR_RAIN) {
    wfTextC(WF_F12, "NEXT 2H PRECIPITATION", CX, 228, 0x3DFD);
    int pk = 10;
    for (int i = 0; i < min(12, wxRainN); i++) if (wxRain[i * 2 % wxRainN] > pk) pk = wxRain[i * 2 % wxRainN];
    for (int i = 0; i < 12; i++) {
      int raw = (wxRainN > 0) ? max(0, wxRain[(i * wxRainN) / 12]) : ((i == 3 || i == 4) ? 20 : 4);
      int bh = max(9, min(50, raw * 50 / pk));
      gfx->fillRoundRect(94 + i * 24, 294 - bh, 15, bh, 5, 0x3DFD);
    }
  } else {
    wfTextC(WF_F12, cyc.hr > 0 ? "LIVE HEART RATE TREND" : "ELEVATION * ACTIVITY", CX, 228, pri);
    for (int i = 0; i < 12; i++) {
      int vv = (cyc.hrHistN > 0) ? cyc.hrHist[(i * cyc.hrHistN) / 12] : (84 + ((i * 19 + 7) % 58));
      int bh = constrain((vv - 55) / 2, 11, 52);
      gfx->fillRoundRect(94 + i * 24, 294 - bh, 15, bh, 5, pri);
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
  char timeStr[8], hhStr[4], mmStr[4], dateStr[24], shortDate[14];
  if (hasClk) {
    snprintf(timeStr, sizeof(timeStr), "%02d:%02d", H, Mi);
    snprintf(hhStr, sizeof(hhStr), "%02d", H);
    snprintf(mmStr, sizeof(mmStr), "%02d", Mi);
    static const char *WD[7] = {"SUN","MON","TUE","WED","THU","FRI","SAT"};
    static const char *MN[12] = {"JAN","FEB","MAR","APR","MAY","JUN","JUL","AUG","SEP","OCT","NOV","DEC"};
    int wd = csWeekday(Y, Mo, D);
    snprintf(dateStr, sizeof(dateStr), "%s %s %d", WD[wd % 7], MN[(max(1, min(12, Mo)) - 1)], D);
    snprintf(shortDate, sizeof(shortDate), "%s %d", WD[wd % 7], D);
  } else {
    strcpy(timeStr, "--:--"); strcpy(hhStr, "--"); strcpy(mmStr, "--");
    strcpy(dateStr, "SYNC PHONE"); strcpy(shortDate, "READY");
  }

  switch (idx) {
    // -------- 0: 动效与壁纸（方案 A：自定义壁纸 > 动态背景 > 纯黑 OLED） --------
    case 0: {
      if (dynBgActive()) dynBgRenderFrame(now);
      zbgRect(0, 0, LCD_WIDTH, LCD_HEIGHT);
      bool online = shownConn;
      unsigned long animNow = now;
      static unsigned long wfLpFreeze = 0;
      if (lpModeOn || wfUiMode != 0) { if (!wfLpFreeze) wfLpFreeze = now; animNow = wfLpFreeze; }
      else wfLpFreeze = 0;

      if (wfState.stageHero == WFH_ZELDA) { if (online) drawZeldaOnline(animNow); else drawZeldaOffline(animNow); }
      else if (wfState.stageHero == WFH_GTA)     drawGtaCenter(animNow, online);
      else if (wfState.stageHero == WFH_SHENHUA) drawShenhuaCenter(animNow, online);
      else if (wfState.stageHero == WFH_COMBO) { if (comboUseBuiltin) drawComboBuiltin(animNow, online); else drawRiderPixel(animNow, online); }
      else if (wfState.stageHero == WFH_CUSTOM) { if (cspReady()) drawCustomCenter(animNow, online); else drawRiderPixel(animNow, online); }

      if (bgCustomOn || dynBgActive()) wfApplyStageVignette(wfState.stageVig);

      const bool bigClk = (c.variant & 1) != 0;
      wfTextC(WF_F18, String(dateStr), CX, bigClk ? 44 : 42, online ? pal.pri : 0xAD55, true);
      wfScaledTextC(GA_X, timeStr, CX, bigClk ? 112 : 98,
                    bigClk ? 0.98f : 0.78f, bigClk ? 0.98f : 0.78f, C_WHITE, true);

      wfDrawCompCircle(126, 356, 41, c.slots[0], 0, true, animNow);
      wfDrawCompCircle(233, 374, 41, c.slots[1], 0, true, animNow);
      wfDrawCompCircle(340, 356, 41, c.slots[2], 0, true, animNow);
      break;
    }

    // -------- 1: Modular Ultra (高清 120 格夜视外圈 + 7 大槽) --------
    case 1: {
      uint16_t pri = (c.variant & 1) ? WF_PALS[1].pri : pal.pri;
      if (wfEnsureBase(1, c.variant, c.pal)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      if (hasClk) {
        float sa = (S * 6.0f - 90.0f) * 0.01745329f;
        aaDisc(CX + cosf(sa) * 221.0f, CX + sinf(sa) * 221.0f, 4.6f, C_WHITE);
      }
      wfDrawCompCircle(142, 98, 34, c.slots[0], pri, false, now);
      wfDrawCompCircle(233, 84, 34, c.slots[1], pri, false, now);
      wfDrawCompCircle(324, 98, 34, c.slots[2], pri, false, now);
      wfScaledTextC(GA_X, timeStr, CX, 164, 0.94f, 0.94f, pri, false);
      wfDrawUltraMidModule(c.slots[3], pri, now);
      wfDrawCompCircle(138, 354, 38, c.slots[4], pri, false, now);
      wfDrawCompCircle(233, 372, 38, c.slots[5], pri, false, now);
      wfDrawCompCircle(328, 354, 38, c.slots[6], pri, false, now);
      break;
    }

    // -------- 2: Infograph 图文暗夜（100% 对齐实机 Apple Watch 零重叠分层） --------
    case 2: {
      if (wfEnsureBase(2, 0, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t mono = (c.variant & 1) ? 0xE73C : 0;
      // 12 点刻度缺口顶标（如 "TUE 29"），致敬 Apple Watch Infograph 弧顶状态栏
      wfTextC(WF_F18, String(shortDate), CX, 75, mono ? mono : 0xF7DF, true);
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], mono, 180.0f, 209.0f, 186.0f);
      wfDrawCompCircle(233, 140, 41, c.slots[4], mono, false, now);
      wfDrawCompCircle(140, 233, 41, c.slots[5], mono, false, now);
      wfDrawCompCircle(326, 233, 41, c.slots[6], mono, false, now);
      wfDrawCompCircle(233, 326, 41, c.slots[7], mono, false, now);
      wfDrawProHands(CX, CX, 168, H, Mi, S, mono ? mono : 0xFA23);
      break;
    }

    // -------- 3: Wayfinder 暗夜寻路者（紧致战术罗盘 + 零重叠外角弧 + 立体指针） --------
    case 3: {
      bool compMode = (c.variant & 1) != 0;
      if (wfEnsureBase(3, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t pri = pal.pri;
      if (compMode) {
        char hb[16]; snprintf(hb, sizeof(hb), "%s %d~", wfDirLabel(wfHeadingDeg), wfHeadingDeg);
        wfTextC(WF_F24, String(hb), CX, 148, pri, true);
      } else {
        wfTextC(WF_F18, String(shortDate), CX, 148, 0xDF1C, true);
      }
      wfDrawCornerArc(0, c.slots[0], pri, 182.0f, 210.0f, 190.0f);
      wfDrawCornerArc(1, c.slots[1], pri, 182.0f, 210.0f, 190.0f);
      wfDrawCompCircle(162, 233, 35, c.slots[2], pri, false, now);
      wfDrawCompCircle(304, 233, 35, c.slots[3], pri, false, now);
      wfDrawCompCircle(233, 302, 34, c.slots[4], pri, false, now);
      wfDrawProHands(CX, CX, 152, H, Mi, S, pri);
      break;
    }

    // -------- 4: Hermès 爱马仕暗夜（高清幸运马 + 自动眨眼 / 黑橙斜拼 + 立体指针） --------
    case 4: {
      if (wfEnsureBase(4, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      if (!(c.variant & 1)) {
        bool blink = (wfUiMode == 0) && ((now / 3400UL) % 4 == 0) && ((now % 3400UL) < 180UL);
        wfHermesBlinkShown = blink;
        if (blink) {
          aaDisc(196, 187, 13.0f, 0xF282);
          wfSdfCapsule(185, 188, 207, 188, 2.0f, 0x1082, 255);
        }
      }
      wfDrawCompCircle(106, 108, 39, c.slots[0], 0, true, now);
      wfDrawCompCircle(360, 108, 39, c.slots[1], 0, true, now);
      wfDrawProHands(CX, CX, 174, H, Mi, S, 0xF2A2);
      break;
    }

    // -------- 5: Nike Globe 3D 地球 / 霓虹双翼（30fps 局部刷屏 + 零重叠四角弧） --------
    case 5: {
      if (wfEnsureBase(5, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      uint16_t nk = pal.nike;
      if (c.variant & 1) {
        wfScaledTextC(WF_NIKE, hhStr, 316, 218, 1.24f, 1.24f, C_WHITE, true);
        wfScaledTextC(WF_NIKE, mmStr, 302, 316, 1.24f, 1.24f, C_WHITE, true);
      } else {
        wfDrawNikeGlobeCore(now, hhStr, mmStr);
      }
      for (uint8_t q = 0; q < 4; q++) wfDrawCornerArc(q, c.slots[q], nk, 180.0f, 209.0f, 186.0f);
      break;
    }

    // -------- 6: Solar Analog 暗夜日晷（Bayer 消色带钴蓝光影 + 大胶囊） --------
    case 6: {
      if (wfEnsureBase(6, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(158, 114, 150, 38, c.slots[0], 0x967F);
      wfDrawCompPill(158, 314, 150, 38, c.slots[1], 0x967F);
      wfDrawProHands(CX, CX, 186, H, Mi, S, 0x3DFD);
      break;
    }

    // -------- 7: GMT 百事圈 / 雪碧圈（大号 24h 表圈 + 大号 3 点日历 + GMT 副针） --------
    case 7: {
      if (wfEnsureBase(7, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfTextC(WF_F24, String(D), 331, 233, C_WHITE);
      wfDrawCompCircle(146, 233, 38, c.slots[0], 0, false, now);
      wfDrawCompCircle(233, 314, 38, c.slots[1], 0, false, now);
      wfDrawProHands(CX, CX, 174, H, Mi, S, 0xFA23, true);
      break;
    }

    // -------- 8: California 加利福尼亚（Bayer 消色带 + 大号混排字 + 大子盘） --------
    case 8: {
      if (wfEnsureBase(8, c.variant, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(158, 118, 150, 38, c.slots[0], 0xFDE4);
      wfDrawCompCircle(233, 308, 42, c.slots[1], 0, false, now);
      wfDrawProHands(CX, CX, 182, H, Mi, S, 0xFDE4);
      break;
    }

    // -------- 9: Metropolitan 大都会（Bayer 消色带英伦暗墨绿 + 大号拉伸数字） --------
    case 9: {
      if (wfEnsureBase(9, 0, 0)) wfBlitBase(); else gfx->fillScreen(C_BLACK);
      wfDrawCompPill(161, 304, 144, 38, c.slots[0], 0x8775);
      wfDrawProHands(CX, CX, 184, H, Mi, S, 0xE73C);
      break;
    }

    // -------- 10: Flux 液态流光（多段柔光渐变 + 灵动波浪液面 + 25fps 丝滑上涨 + 巨幅字） --------
    case 10: {
      uint16_t *fb = gfx->getFramebuffer();
      if (c.variant & 1) {
        gfx->fillScreen(C_BLACK);
        wfScaledTextC(WF_FLUX, hhStr, CX, 170, 1.56f, 1.56f, 0xFF31, false);
        wfScaledTextC(WF_FLUX, mmStr, CX, 306, 1.56f, 1.56f, pal.pri, false);
      } else if (fb) {
        // 5 套影棚级多段柔光液态色板：高光冠 / 液顶亮色 / 主体浓郁色 / 底部天鹅绒深色
        static const uint16_t FP[5][4] = {
          { 0xFFE8, 0xFC44, 0xE063, 0x4802 },  // 0 熔岩珊瑚红橙
          { 0xD7FF, 0x3EBF, 0x131D, 0x00E8 },  // 1 极光深海冰蓝
          { 0xF7F2, 0xC7E0, 0x2684, 0x0941 },  // 2 Nike 荧光翡翠
          { 0xFF32, 0xFB83, 0xC9E1, 0x40A0 },  // 3 爱马仕琥珀橙
          { 0xFFFF, 0xCE79, 0x634D, 0x18C4 }   // 4 钛金流银
        };
        const uint16_t *fp = FP[c.pal % 5];
        float secF = hasClk ? ((float)S + (wfUiMode == 0 ? (float)(now % 1000UL) * 0.001f : 0.0f)) : 32.0f;
        float baseY = 414.0f - (secF / 60.0f) * 324.0f;
        float wPh = (float)(now % 4000UL) * 0.0015708f;
        int16_t surfY[LCD_WIDTH];
        for (int x = 0; x < LCD_WIDTH; x++) {
          float wv = 3.2f * sinf(x * 0.022f + wPh) + 1.6f * cosf(x * 0.052f - wPh * 1.4f);
          surfY[x] = (int16_t)lroundf(baseY + wv);
        }
        int minSurf = (int)floorf(baseY - 10.0f);
        if (minSurf < 0) minSurf = 0;
        if (minSurf > 0) memset(fb, 0, (size_t)minSurf * LCD_WIDTH * 2);
        const float bodyDen = max(16.0f, (float)(LCD_HEIGHT - baseY));
        for (int y = minSurf; y < LCD_HEIGHT; y++) {
          uint16_t *row = fb + (size_t)y * LCD_WIDTH;
          float tDepth = constrain(((float)y - baseY) / bodyDen, 0.0f, 1.0f);
          uint16_t bodyC = (tDepth < 0.45f)
            ? blend565(fp[1], fp[2], (int)(tDepth * 566.0f))
            : blend565(fp[2], fp[3], (int)((tDepth - 0.45f) * 463.0f));
          // 轻微 2x2 Bayer 抖动抑制大面积渐变色带
          uint16_t bodyAlt = blend565(bodyC, fp[2], 14);
          for (int x = 0; x < LCD_WIDTH; x++) {
            int d = y - surfY[x];
            if (d < -4) {
              row[x] = 0x0000;
            } else if (d < 0) {
              // 液面上沿 4px 柔光雾化过渡（消除生硬白杠）
              row[x] = blend565(0x0000, fp[0], (d + 4) * 56);
            } else if (d < 6) {
              // 液面下沿 6px 柔和霓虹亮脊渐变融入液身
              row[x] = blend565(fp[0], fp[1], d * 42);
            } else {
              row[x] = ((x ^ y) & 1) ? bodyC : bodyAlt;
            }
          }
        }
        wfScaledTextC(WF_FLUX, hhStr, CX, 170, 1.56f, 1.56f, C_WHITE, true);
        wfScaledTextC(WF_FLUX, mmStr, CX, 306, 1.56f, 1.56f, C_WHITE, true);
      }
      wfDrawCompPill(135, 42,  196, 40, c.slots[0], C_WHITE);
      wfDrawCompPill(135, 384, 196, 40, c.slots[1], C_WHITE);
      break;
    }

    // -------- 11: Activity 活力三环（放大 3D 发光重叠三环 + 大号时钟 + 3 大槽） --------
    case 11: {
      gfx->fillScreen(C_BLACK);
      wfScaledTextC(GA_X, timeStr, CX, 74, 0.78f, 0.78f, C_WHITE, false);
      const uint16_t cA[3] = { 0xE008, 0x4EA3, 0x059F };
      const uint16_t cB[3] = { 0xF9CE, 0xB7E4, 0x57FF };
      const uint16_t bg[3] = { 0x3002, 0x11A0, 0x0164 };
      const float rf[3] = { constrain(wfTodayKm10 / 300.0f, 0.14f, 0.96f),
                            constrain(wfTodayMin  / 60.0f,  0.14f, 0.96f),
                            constrain(wfTodayKcal / 500.0f, 0.14f, 0.96f) };
      const float rr[3] = { 100.0f, 72.0f, 44.0f };
      for (int i = 0; i < 3; i++) {
        wfSdfArc(CX, 222, rr[i], 21.0f, -90.0f, 269.5f, bg[i], bg[i]);
        wfSdfArc(CX, 222, rr[i], 21.0f, -90.0f, -90.0f + 356.0f * rf[i], cA[i], cB[i], true);
      }
      wfDrawCompCircle(124, 356, 40, c.slots[0], 0, false, now);
      wfDrawCompCircle(233, 374, 40, c.slots[1], 0, false, now);
      wfDrawCompCircle(342, 356, 40, c.slots[2], 0, false, now);
      break;
    }
  }
}

// ================= 表盘廊 (wfUiMode==1) & 原地编辑 (wfUiMode==2) 极速大触控 =================
static void wfSetEditToast(const char *msg, unsigned long now) {
  strncpy(wfEditToast, msg, sizeof(wfEditToast) - 1);
  wfEditToast[sizeof(wfEditToast) - 1] = 0;
  wfEditToastUntil = now + 2200UL;
}

static void wfDrawGalleryOverlay() {
  // 不再做 466x466 逐像素暗化循环，切盘响应 <25ms！只叠精致荧光边框与内收巨型玻璃按钮
  wfSdfArc(CX, CX, 166.0f, 3.6f, 0.0f, 359.5f, 0x3DFD, 0x847F);

  // 顶部表盘名称与序号胶囊（内收避开弧边）
  wfFillGlassRect(108, 26, 250, 42, 21, 0x0842, 242, 0x3DFD);
  char title[28];
  snprintf(title, sizeof(title), "%d/12 %s", (int)wfGalleryIdx + 1, WF_NAMES[wfGalleryIdx]);
  wfTextC(WF_F18, String(title), CX, 47, C_WHITE);

  // 左右巨型内收玻璃切换耳（62×98，热区覆盖左右各 1/3 屏幕！）
  wfFillGlassRect(24,  184, 62, 98, 26, 0x10A3, 232, 0x6B4D);
  wfTextC(WF_F24, "<", 55,  233, C_WHITE);
  wfFillGlassRect(380, 184, 62, 98, 26, 0x10A3, 232, 0x6B4D);
  wfTextC(WF_F24, ">", 411, 233, C_WHITE);

  // 底部巨型内收 EDIT / OK 胶囊（大幅上移至 y=344..400，避开圆边，闭眼可按！）
  wfFillGlassRect(86,  344, 140, 56, 28, 0x18E4, 242, 0x8C71);
  wfTextC(WF_F24, "EDIT", 156, 372, C_WHITE);
  wfFillGlassRect(240, 344, 140, 56, 28, 0x14DF, 248, 0x3DFD);
  wfTextC(WF_F24, "OK",   310, 372, C_WHITE);
}

static void wfDrawEditOverlay(unsigned long now) {
  WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
  wfGetSlots(wfGalleryIdx, hits, n);
  for (int i = 0; i < n; i++) {
    if (hits[i].kind == 0) wfDrawDashedCircle(hits[i].x, hits[i].y, hits[i].w + 4, 0x3DFD);
    else wfDrawDashedRect(hits[i].x - 3, hits[i].y - 3, hits[i].w + 6, hits[i].h + 6, 0x3DFD);
  }
  if (wfGalleryIdx == 0) wfDrawDashedRect(96, 150, 274, 152, 0xFDE4);

  // 顶部提示条（刚点过槽位/配色/样式时实时播报当前选定项）
  bool showToast = (wfEditToast[0] && (long)(wfEditToastUntil - now) > 0);
  wfFillGlassRect(92, 24, 282, 38, 19, 0x0842, 244, showToast ? 0xFDE4 : 0x3DFD);
  wfTextC(WF_F18, showToast ? String(wfEditToast) : String("TAP SLOT TO EDIT"), CX, 43, showToast ? 0xFDE4 : 0x3DFD);

  // 底部三颗内收加高大按钮（y=358..410，52px 高，绝不贴圆边！）
  wfFillGlassRect(58,  358, 110, 52, 24, 0x18E4, 244, 0x8C71);
  wfTextC(WF_F18, "COLOR", 113, 384, C_WHITE);
  wfFillGlassRect(178, 358, 110, 52, 24, 0x18E4, 244, 0x8C71);
  wfTextC(WF_F18, "STYLE", 233, 384, C_WHITE);
  wfFillGlassRect(298, 358, 110, 52, 24, 0x14DF, 248, 0x3DFD);
  wfTextC(WF_F18, "DONE",  353, 384, C_WHITE);
}

// ================= 主渲染入口（30fps 局部 DMA / 双缓冲异步推屏）& 大触控交互 =================
void wfDrawStandby(bool force) {
  if (!wfInited) wfLoadNvs();
  if (!onWaitScreen || sliding) return;
  if (touchDown && wfUiMode == 0 && !force) return;

  unsigned long now = millis();
  int Y = 2026, Mo = 12, D = 29, H = 10, Mi = 9, S = -1;
  bool hasClk = (clkSyncMs != 0);
  if (hasClk) clkNow(Y, Mo, D, H, Mi, S);

  const uint8_t targetFace = (wfUiMode != 0) ? wfGalleryIdx : wfState.activeFace;
  const bool dotsNow = (wfUiMode == 0 && (now - pageAt < 2500UL));
  if (dotsNow != wfDotsShown) wfDirty = true;

  // 编辑模式过期 toast 触发一次刷新
  if (wfUiMode == 2 && wfEditToast[0] && (long)(now - wfEditToastUntil) >= 0) {
    wfEditToast[0] = 0; wfDirty = true;
  }

  // ---- 高速局部 DMA 刷屏路径（无需整屏重绘：Nike 地球仪 30fps 圆裁恢复 / Mod Ultra 迷你动效 30fps） ----
  const bool canPartial = (wfUiMode == 0 && !force && !wfDirty && !lpModeOn && !rotFree && screenRot == 0 && wfBaseBuf);
  if (canPartial && targetFace == 5 && !(wfState.faces[5].variant & 1) && Mi == wfLastMin) {
    if (now - wfLastDrawMs < 32UL) return;
    wfLastDrawMs = now;
    char hhStr[4], mmStr[4];
    if (hasClk) { snprintf(hhStr, sizeof(hhStr), "%02d", H); snprintf(mmStr, sizeof(mmStr), "%02d", Mi); }
    else { strcpy(hhStr, "--"); strcpy(mmStr, "--"); }
    // 圆形裁剪仅恢复球体半径 r=135 内底图，绝不擦损 r=176+ 四角渐变弧！
    wfBlitBaseDisc(CX, CX, 135);
    wfDrawNikeGlobeCore(now, hhStr, mmStr);
    flushRect(98, 98, 270, 270);
    return;
  }
  if (canPartial && targetFace == 1 && wfState.faces[1].slots[3] >= WFM_ANIM_ZELDA && S == wfLastSec) {
    if (now - wfLastDrawMs < 33UL) return;
    wfLastDrawMs = now;
    uint16_t pri = (wfState.faces[1].variant & 1) ? WF_PALS[1].pri : WF_PALS[wfState.faces[1].pal % 5].pri;
    wfBlitBaseRect(72, 212, 322, 92);
    wfDrawUltraMidModule(wfState.faces[1].slots[3], pri, now);
    flushRect(72, 212, 322, 92);
    return;
  }
  if (wfUiMode == 0 && targetFace == 4 && !(wfState.faces[4].variant & 1)) {
    bool blink = ((now / 3400UL) % 4 == 0) && ((now % 3400UL) < 180UL);
    if (blink != wfHermesBlinkShown) wfDirty = true;
  }

  // ---- 整屏重绘路径（Stage / Flux 启用双缓冲异步推屏 25~30fps；其余表盘按需整屏刷新） ----
  const bool asyncAnim = (wfUiMode == 0 && !lpModeOn) && (
      (targetFace == 0 && (wfState.stageHero != WFH_PURE || dynBgActive())) ||
      (targetFace == 10 && !(wfState.faces[10].variant & 1)) ||
      ((rotFree || screenRot != 0) && (
          (targetFace == 5 && !(wfState.faces[5].variant & 1)) ||
          (targetFace == 1 && wfState.faces[1].slots[3] >= WFM_ANIM_ZELDA)))
  );
  const unsigned long minInterval = asyncAnim ? 33UL : 220UL;
  if (!force && !wfDirty && !asyncAnim && S == wfLastSec) return;
  if (!force && !wfDirty && (now - wfLastDrawMs < minInterval)) return;

  wfLastDrawMs = now; wfLastSec = S; wfLastMin = Mi; wfDirty = false; wfDotsShown = dotsNow;
  wfRenderFace(targetFace, now);

  if (wfUiMode == 1) wfDrawGalleryOverlay();
  else if (wfUiMode == 2) wfDrawEditOverlay(now);
  else {
    if (waitSt == WAIT_LOST) {
      drawRedRing();
      wfTextC(WF_F18, "LINK LOST", CX, 418, C_RED, true);
    }
    if (dotsNow) drawPageDots();
  }
  frameIsMap = asyncAnim;  // Stage / Flux 双缓冲核心0异步推屏，非局部刷屏表盘走同步推屏保一致性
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
  if (!wfLongFired && still && touchHoldAt && (now - touchHoldAt >= 480UL)) {
    wfLongFired = true; wfUiMode = 1; wfGalleryIdx = wfState.activeFace;
    wfEditToast[0] = 0; wfDirty = true; dragAbort(); wfDrawStandby(true);
  }
}

bool wfHandleSwipe(int dx) {
  if (wfUiMode == 1) {
    if (dx < -18) wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT;
    else if (dx > 18) wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT;
    else return false;
    wfDirty = true; wfDrawStandby(true);
    return true;
  }
  return wfUiMode == 2;
}

bool wfHandleTap(int rawX, int rawY, unsigned long now) {
  if (!wfInited) wfLoadNvs();
  if (wfLongFired) { wfLongFired = false; return true; }
  if (page != 0 || !onWaitScreen || inNav || cycActive()) return false;

  float vx = (float)rawX - CX, vy = (float)rawY - CX;
  touchVectorToCanvas(vx, vy);
  int x = (int)lroundf(CX + vx), y = (int)lroundf(CX + vy);

  // ---- 表盘廊大热区（底部 y>=326 左=EDIT 右=OK；左1/3=上一款；右1/3=下一款；正中=应用OK） ----
  if (wfUiMode == 1) {
    if (y >= 326) {
      if (x < CX) {
        wfUiMode = 2; wfEditToast[0] = 0; wfDirty = true; wfDrawStandby(true); return true;
      }
      wfState.activeFace = wfGalleryIdx; wfSaveNvs(); wfNotifyPhone();
      wfUiMode = 0; wfDirty = true; wfDrawStandby(true); return true;
    }
    if (x < 145) { wfGalleryIdx = (wfGalleryIdx + WF_COUNT - 1) % WF_COUNT; wfDirty = true; wfDrawStandby(true); return true; }
    if (x > 321) { wfGalleryIdx = (wfGalleryIdx + 1) % WF_COUNT; wfDirty = true; wfDrawStandby(true); return true; }
    wfState.activeFace = wfGalleryIdx; wfSaveNvs(); wfNotifyPhone();
    wfUiMode = 0; wfDirty = true; wfDrawStandby(true); return true;
  }

  // ---- 原地编辑大热区（底部 y>=344 三等分 COLOR / STYLE / DONE + 宽容槽位点按 + 实时提示条） ----
  if (wfUiMode == 2) {
    WfFaceCfg &c = wfState.faces[wfGalleryIdx];
    if (y >= 344) {
      if (x < 173) {
        c.pal = (c.pal + 1) % 5;
        char tb[24]; snprintf(tb, sizeof(tb), "COLOR: %s", WF_PAL_NAMES[c.pal]);
        wfSetEditToast(tb, now);
      } else if (x < 293) {
        uint8_t mod = (wfGalleryIdx == 8) ? 3 : ((wfGalleryIdx == 6) ? 4 : 2);
        c.variant = (c.variant + 1) % mod;
        char tb[24]; snprintf(tb, sizeof(tb), "STYLE %d/%d", (int)c.variant + 1, (int)mod);
        wfSetEditToast(tb, now);
      } else {
        wfState.activeFace = wfGalleryIdx; wfSaveNvs(); wfNotifyPhone();
        wfUiMode = 0; wfEditToast[0] = 0;
      }
      wfDirty = true; wfDrawStandby(true); return true;
    }
    if (wfGalleryIdx == 0 && x >= 86 && x <= 380 && y >= 144 && y <= 310) {
      wfState.stageHero = (wfState.stageHero + 1) % WFH_COUNT;
      char tb[24]; snprintf(tb, sizeof(tb), "HERO: %s", WF_HERO_NAMES[wfState.stageHero]);
      wfSetEditToast(tb, now);
      wfDirty = true; wfDrawStandby(true); return true;
    }
    WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
    wfGetSlots(wfGalleryIdx, hits, n);
    for (int i = 0; i < n; i++) {
      bool hit = (hits[i].kind == 0)
        ? ((x - hits[i].x) * (x - hits[i].x) + (y - hits[i].y) * (y - hits[i].y) <= (hits[i].w + 14) * (hits[i].w + 14))
        : (x >= hits[i].x - 10 && x <= hits[i].x + hits[i].w + 10 && y >= hits[i].y - 10 && y <= hits[i].y + hits[i].h + 10);
      if (hit) {
        if (hits[i].type == 1) {
          c.slots[i] = (c.slots[i] + 1) % WFM_COUNT;
          char tb[24]; snprintf(tb, sizeof(tb), "MID: %s", WF_MID_NAMES[c.slots[i]]);
          wfSetEditToast(tb, now);
        } else {
          c.slots[i] = (c.slots[i] + 1) % WF_COMP_COUNT;
          char tb[24]; snprintf(tb, sizeof(tb), "SLOT: %s", WF_COMP_NAMES[c.slots[i]]);
          wfSetEditToast(tb, now);
        }
        wfDirty = true; wfDrawStandby(true); return true;
      }
    }
    return true;
  }

  // ---- 正常待机快捷直达 ----
  if (wfState.activeFace == 3 && (x - CX) * (x - CX) + (y - CX) * (y - CX) <= 95 * 95) {
    wfState.faces[3].variant ^= 1; wfSaveNvs(); wfNotifyPhone();
    wfDirty = true; wfDrawStandby(true); return true;
  }
  WfSlotHit hits[WF_MAX_SLOTS]; int n = 0;
  wfGetSlots(wfState.activeFace, hits, n);
  const WfFaceCfg &c = wfState.faces[wfState.activeFace];
  for (int i = 0; i < n; i++) {
    bool hit = (hits[i].kind == 0)
      ? ((x - hits[i].x) * (x - hits[i].x) + (y - hits[i].y) * (y - hits[i].y) <= (hits[i].w + 8) * (hits[i].w + 8))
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
