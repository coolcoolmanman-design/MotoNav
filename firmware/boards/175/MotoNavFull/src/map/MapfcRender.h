#pragma once
// musicA.185：样式18「晨昏双景」——m04 16 类语义帧（bulk type 14）的接收、查色、仿射采样渲染。
// 语义帧由手机端按 m04 FullColor 方案出图：高德双截图差分 → 楼顶/侧墙明暗分档 → 量化 16 类 →
// 16×16 分块 4bit → raw deflate。固件只做查色换色 + 2D 仿射采样，楼块立体明暗全在语义类别里。
// 协议解析/解压/存储沿用 mapfc.c/h（从 S3-Gate 移植的纯 C），本文件是 MotoNav 栅格架构的接入层。
#include "mapfc.h"

// type14 帧走 bulks[14] 的 PSRAM 缓冲；解出的语义像素放独立的 mapfc_t（自己的 px 缓冲，PSRAM）。
static mapfc_t mfcFrame;
static uint32_t mfcAt = 0;          // 最近一次成功上帧的时刻（ms）
static uint16_t mfcFrameId = 0;
static uint16_t mfcPal565[MAPFC_NCLS];
static uint32_t mfcPalKey = 0;      // 查色表缓存键（主题 + 昼夜），换配色时重算

static void *mfcAlloc(size_t n) { return ps_malloc(n); }
static void mfcFree(void *p) { free(p); }

// 收满一帧 type14：校验头、解压、存进 mfcFrame。失败保留上一帧。
bool parseMapfc(const uint8_t *p, uint32_t len) {
  mapfc_head_t h;
  if (!mapfc_head(p, len, &h)) { Serial.printf("[MFC] bad head len=%u\n", len); return false; }
  if (!mapfc_classy(h.fmt)) { Serial.printf("[MFC] fmt=%d not classy\n", h.fmt); return false; }
  mapfc_t fresh;
  memset(&fresh, 0, sizeof fresh);
  if (!mapfc_store(&fresh, &h, millis(), mfcAlloc, mfcFree)) { Serial.printf("[MFC] store fail\n"); return false; }
  // 单帧缓冲（省 PSRAM）：新旧帧双缓冲会多占 ~140KB，导航中 PSRAM 吃紧，样式18 用单帧 + 铺底色兜底。
  if (mfcFrame.px) mfcFree(mfcFrame.px);
  mfcFrame = fresh;
  mfcAt = millis();
  mfcFrameId = h.frame;
  mfcPalKey = 0;
  Serial.printf("[MFC] ok fmt=%d %ux%u mm=%u,%u brg=%.1f tok=%u px=%u\n",
                h.fmt, h.w, h.h, h.mmx, h.mmy, h.brg_x10 / 10.0f, h.tok, (unsigned)(mapfc_bytes(&h)));
  return true;
}

// 语义帧现在能不能画：有帧、样式对、新鲜（<90s，配 iOS 12s 保活）、车还在 800m 范围内（防高速闪断消失）。
static bool mfcUsable() {
  if (!mfcFrame.have || !isMapfcStyle()) return false;
  if (millis() - mfcAt > 90000UL) return false;
  float dE = posX - mfcFrame.h.x_dm / 10.0f, dN = posY - mfcFrame.h.y_dm / 10.0f;
  if (fabsf(dE) > 800 || fabsf(dN) > 800) return false;
  return true;
}

// musicA.186：按方案 A（S3-Gate M04 精调沙盘 · 晨曦暖白 / 午夜极光）直出 16 类精确 RGB565 查色表，
// 彻底拉开地面 / 三级路网 / 楼顶 / 亮中暗三面侧墙 / 暗线楼边的立体层次，根绝白点与发灰糊片。
static void mfcBuildPal() {
  uint32_t key = (uint32_t)themeIdx * 2 + (nightOn ? 1 : 0);
  if (key == mfcPalKey && mfcPalKey) return;
  uint32_t cls[MAPFC_NCLS];
  if (nightOn) {
    cls[MAPFC_C_GROUND]     = 0x060A10;   // 深邃 OLED 近黑底
    cls[MAPFC_C_ROAD_MINOR] = 0x101F2E;   // 支路
    cls[MAPFC_C_ROAD]       = 0x16293D;   // 次干道
    cls[MAPFC_C_ROAD_MAIN]  = 0x1F364D;   // 钢蓝主路
    cls[MAPFC_C_ROAD_EDGE]  = 0x2C4A68;   // 路缘细线
    cls[MAPFC_C_GREEN]      = 0x091D19;   // 深林绿地
    cls[MAPFC_C_WATER]      = 0x091C30;   // 午夜蓝水面
    cls[MAPFC_C_ROOF]       = 0x243B50;   // 深青灰楼顶（清晰立于黑底之上）
    cls[MAPFC_C_ROOF_SP]    = 0x2A4158;   // 特殊楼顶
    cls[MAPFC_C_SIDE_LIT]   = 0x1B2E40;   // 亮墙
    cls[MAPFC_C_SIDE_MID]   = 0x12202E;   // 中墙
    cls[MAPFC_C_SIDE_DARK]  = 0x0B141E;   // 暗墙
    cls[MAPFC_C_BLD_EDGE]   = 0x3E7D96;   // 克制冰青细棱边
    cls[MAPFC_C_ROUTE]      = MFC_N_ROUTE;
    cls[MAPFC_C_ROUTE_EDGE] = MFC_N_EDGE;
    cls[MAPFC_C_PASSED]     = MFC_N_PASSED;
  } else {
    cls[MAPFC_C_GROUND]     = 0xD9D6CE;   // 温润浅米灰地面
    cls[MAPFC_C_ROAD_MINOR] = 0xEAE7DF;   // 支路
    cls[MAPFC_C_ROAD]       = 0xF4F2EC;   // 次干道
    cls[MAPFC_C_ROAD_MAIN]  = 0xFFFFFF;   // 纯白主路
    cls[MAPFC_C_ROAD_EDGE]  = 0xABA79E;   // 暖灰路缘线
    cls[MAPFC_C_GREEN]      = 0xB2D8B2;   // 清新薄荷绿地
    cls[MAPFC_C_WATER]      = 0x84C0E8;   // 晴空蓝水面
    cls[MAPFC_C_ROOF]       = 0xFAF9F5;   // 雪白楼顶
    cls[MAPFC_C_ROOF_SP]    = 0xF2EDE6;   // 微暖特殊楼顶
    cls[MAPFC_C_SIDE_LIT]   = 0xDCD9D0;   // 浅灰亮墙
    cls[MAPFC_C_SIDE_MID]   = 0xB8B5AC;   // 中灰中墙
    cls[MAPFC_C_SIDE_DARK]  = 0x8A8880;   // 深石板暗墙
    cls[MAPFC_C_BLD_EDGE]   = 0x5F6268;   // 深炭暗线勾边（彻底告别白点！）
    cls[MAPFC_C_ROUTE]      = MFC_D_ROUTE;
    cls[MAPFC_C_ROUTE_EDGE] = MFC_D_EDGE;
    cls[MAPFC_C_PASSED]     = MFC_D_PASSED;
  }
  if (mfcFrame.have && mfcFrame.h.fmt == MAPFC_FMT_MIX8_DEFLATE && mfcFrame.h.ncol) {
    uint32_t mix[MAPFC_NCLS];
    mapfc_mix_pal(cls, mfcFrame.pal, mfcFrame.h.ncol, mix);
    for (int i = 0; i < MAPFC_NCLS; i++) mfcPal565[i] = mapfc_to565(mix[i]);
  } else {
    for (int i = 0; i < MAPFC_NCLS; i++) mfcPal565[i] = mapfc_to565(cls[i]);
  }
  mfcPalKey = key ? key : 1;
}

// 读语义帧某像素类别（分块布局，fmt2 每像素 4bit / fmt3 每像素 8bit）。
static inline uint8_t mfcIdxAt(int u, int v) {
  size_t off = mapfc_tile_off(mfcFrame.h.w, mfcFrame.h.h, u, v);
  return mapfc_idx(&mfcFrame, off);
}

// 仿射采样：整屏逐行画到圆屏。坐标公式严格照搬 m04 的 mapfc_xform + row_smooth：
//   车相对锚点(米) → 图右/前 → 锚点帧像素 (cu, cv)
//   dx/dy = 屏幕像素相对车；u = cu + dx·cs − dy·sn，v = cv + dx·sn + dy·cs
//   其中 cs = k·cos(hdg−brg), sn = k·sin(hdg−brg), k = 1000/(sc·mmx)（屏幕1像素=图片k像素）
void __attribute__((optimize("O3"))) mfcDrawScreen(uint16_t *fb) {
  if (!mfcUsable()) return;   // 调用方已铺底色
  mfcBuildPal();
  const mapfc_head_t *h = &mfcFrame.h;
  const float D = 3.14159265f / 180.0f;
  float brg = h->brg_x10 / 10.0f * D;
  float d = viewHdg * D - brg;
  // k：屏幕 1 像素对应的图片像素数。viewScale(sc)=像素/米，mmx=毫米/图片像素。
  float k = 1000.0f / (viewScale * h->mmx);
  float cs = k * cosf(d), sn = k * sinf(d);
  float cb = cosf(brg), sb = sinf(brg);
  float dE = posX - h->x_dm / 10.0f, dN = posY - h->y_dm / 10.0f;
  float r = dE * cb - dN * sb, fw = dE * sb + dN * cb;
  float cu = h->au + r * 1000.0f / h->mmx;
  float cv = h->av - fw * 1000.0f / h->mmy;
  int32_t fix = (int32_t)lroundf(cs * 65536.0f), fiy = (int32_t)lroundf(sn * 65536.0f);
  const float R = 232.0f;
  const uint16_t fogC = mfcPal565[MAPFC_C_GROUND];   // 帧外/圆外统一铺地面色，别用 C_BLOCK（会和楼块撞色）
  for (int y = 0; y < LCD_HEIGHT; y++) {
    float dyc = y + 0.5f - CX;
    if (fabsf(dyc) >= R) continue;
    int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    float dx = xa + 0.5f - CX, dy = y + 0.5f - MAP_PY;   // 屏幕像素相对车（向下为正，同 m04）
    int32_t u = (int32_t)lroundf((cu + dx * cs - dy * sn - 0.5f) * 65536.0f);
    int32_t v = (int32_t)lroundf((cv + dx * sn + dy * cs - 0.5f) * 65536.0f);
    uint16_t *row = fb + y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++, u += fix, v += fiy) {
      int ui = u >> 16, vi = v >> 16;
      uint16_t color = fogC;
      if ((uint32_t)ui < (uint32_t)h->w && (uint32_t)vi < (uint32_t)h->h) {
        color = mfcPal565[mfcIdxAt(ui, vi) & 15];
      }
      row[x] = color;
    }
  }
}
