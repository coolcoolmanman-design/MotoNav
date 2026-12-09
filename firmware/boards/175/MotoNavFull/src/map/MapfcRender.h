#pragma once
// musicA.187：样式18 完整移植 PathGao/S3-Gate M04（moto_darkmap 夜 / moto_lightmap 昼）+ uk_map.c 双帧防闪断 + fmt 3 256色抗锯齿混色表。
// - 手机端按 S3-Gate A7 双截图（530×530 原生 0.42 m/px 45° 倾角，关楼/开楼差分）编码成 mapfc fmt 3（FMT_MIX8_DEFLATE）走 bulk type 14；
// - 固件端双帧缓冲（mfcCur + mfcOld）：新帧边角未覆盖时自动从上一帧补齐，彻底杜绝转弯/高速空白；
// - 256 项 RGB565 混色查色表（mfcPalCur[256] / mfcPalOld[256]），完整保留高德道路与 3D 楼体抗锯齿，零白点噪点。
#include "mapfc.h"

static mapfc_t mfcCur;
static mapfc_t mfcOld;
static uint32_t mfcAt = 0;
static uint16_t mfcFrameId = 0;
static uint16_t mfcPalCur[256];
static uint16_t mfcPalOld[256];
static uint32_t mfcPalKeyCur = 0;
static uint32_t mfcPalKeyOld = 0;

static void *mfcAlloc(size_t n) { return ps_malloc(n); }
static void mfcFree(void *p) { free(p); }

// 收满一帧 type14：校验头、解压、经 mapfc_push 推入双帧缓冲（旧帧自动降入 mfcOld 补边）。
bool parseMapfc(const uint8_t *p, uint32_t len) {
  mapfc_head_t h;
  if (!mapfc_head(p, len, &h)) { Serial.printf("[MFC] bad head len=%u\n", len); return false; }
  if (!mapfc_classy(h.fmt)) { Serial.printf("[MFC] fmt=%d not classy\n", h.fmt); return false; }
  mapfc_t fresh;
  memset(&fresh, 0, sizeof fresh);
  if (!mapfc_store(&fresh, &h, millis(), mfcAlloc, mfcFree)) { Serial.printf("[MFC] store fail\n"); return false; }
  mapfc_push(&mfcCur, &mfcOld, &fresh, mfcFree);
  mfcAt = millis();
  mfcFrameId = h.frame;
  mfcPalKeyCur = 0;
  mfcPalKeyOld = 0;
  Serial.printf("[MFC] ok fmt=%d %ux%u au=%u,%u mm=%u,%u brg=%.1f ncol=%u\n",
                h.fmt, h.w, h.h, h.au, h.av, h.mmx, h.mmy, h.brg_x10 / 10.0f, h.ncol);
  return true;
}

// 语义帧现在能不能画：有帧、样式对、新鲜（退后台超过 15s 且有 2D 瓦片时主动让位给 2D 瓦片；否则 90s 内保持）、车还在当前帧范围内。
static bool mfcUsableAt(float cx, float cy) {
  if (!mfcCur.have || !isMapfcStyle()) return false;
  unsigned long age = millis() - mfcAt;
  if (age > 90000UL) return false;
  if (rasterValid && age > 15000UL) return false;
  mapfc_xf_t xf;
  mapfc_xform(&mfcCur.h, cx, cy, 0, &xf);
  if (xf.cu < -16.0f || xf.cu >= (float)mfcCur.h.w + 16.0f ||
      xf.cv < -16.0f || xf.cv >= (float)mfcCur.h.h + 16.0f) return false;
  return true;
}
static bool mfcUsable() { return mfcUsableAt(posX, posY); }

// 严格采用 S3-Gate M04（moto_darkmap.c 夜）与 M05（moto_lightmap.c 昼）原版配色，展开 16 类 / 256 混色 RGB565 表。
static void mfcBuildPalFor(const mapfc_t *f, uint16_t out565[256], uint32_t *cacheKey) {
  if (!f->have) return;
  uint32_t key = ((uint32_t)f->seq << 4) | (nightOn ? 1u : 0u) | 2u;
  if (key == *cacheKey) return;
  uint32_t cls[MAPFC_NCLS];
  uint32_t col[4];
  uint32_t route, edge, passed, roof, side;
  if (nightOn) {
    // S3-Gate M04 (moto_darkmap.c) 原版暗色 3D 配色
    col[0] = 0x2A3542;   // C_MAP 地面
    col[1] = 0x4E5B6C;   // C_ROAD 灰蓝路面
    col[2] = 0x2B4739;   // C_GREEN 绿地
    col[3] = 0x1C3552;   // C_WATER 水面
    roof   = 0x384556;   // bld_roof 深蓝灰楼顶
    side   = 0x192028;   // bld_side 背光暗侧墙
    route  = 0x52C98E;
    edge   = 0x2C6ECF;
    passed = 0x5C636B;
  } else {
    // S3-Gate M05 (moto_lightmap.c) 原版浅色 3D 配色
    col[0] = 0xDCDDDA;   // C_BLOCK 浅灰地面
    col[1] = 0xFBFBFA;   // C_ROAD 白色路面
    col[2] = 0xC5DDBF;   // C_GREEN 绿地
    col[3] = 0xA8C6E6;   // C_WATER 水面
    roof   = 0xF0F0F0;   // bld_roof 近白楼顶
    side   = 0xA7A8A6;   // bld_side 浅灰侧墙
    route  = 0x7CC596;
    edge   = 0x2B5FD0;
    passed = 0x646E74;
  }
  mapfc_cls_pal(col, route, edge, passed, roof, side, cls);
  if (f->h.fmt == MAPFC_FMT_MIX8_DEFLATE && f->h.ncol > 0) {
    uint32_t mix[256];
    int n = f->h.ncol > 256 ? 256 : f->h.ncol;
    mapfc_mix_pal(cls, f->pal, n, mix);
    for (int i = 0; i < n; i++) out565[i] = mapfc_to565(mix[i]);
    uint16_t g565 = mapfc_to565(col[0]);
    for (int i = n; i < 256; i++) out565[i] = g565;
  } else {
    for (int i = 0; i < MAPFC_NCLS; i++) out565[i] = mapfc_to565(cls[i]);
    uint16_t g565 = mapfc_to565(col[0]);
    for (int i = MAPFC_NCLS; i < 256; i++) out565[i] = g565;
  }
  *cacheKey = key;
}

static inline uint8_t mfcSampleIdx(const mapfc_t *f, int u, int v) {
  size_t off = mapfc_tile_off(f->h.w, f->h.h, u, v);
  return mapfc_idx(f, off);
}

// 仿射采样：严格照搬 S3-Gate uk_map.c（平滑 cx/cy + 双帧补边；若底层已铺 2D 瓦片则帧外透出 2D 路网不盖灰雾）。
bool __attribute__((optimize("O3"))) mfcDrawScreen(uint16_t *fb, float cx, float cy, bool hasBg2D = false) {
  if (!mfcUsableAt(cx, cy)) return false;
  mfcBuildPalFor(&mfcCur, mfcPalCur, &mfcPalKeyCur);
  const bool hasOld = mfcOld.have && mfcOld.px && (millis() - mfcOld.t_ms < 25000UL);
  if (hasOld) mfcBuildPalFor(&mfcOld, mfcPalOld, &mfcPalKeyOld);

  const mapfc_head_t *h = &mfcCur.h;
  float k = 1000.0f / (viewScale * (float)h->mmx);
  if (k < 0.45f) k = 0.45f;
  if (k > 2.2f) k = 2.2f;

  mapfc_xf_t xf;
  mapfc_xform_k(h, cx, cy, viewHdg, k, &xf);
  int32_t fix = (int32_t)lroundf(xf.cs * 65536.0f), fiy = (int32_t)lroundf(xf.sn * 65536.0f);

  mapfc_xf_t oxf = {0};
  int32_t ofix = 0, ofiy = 0;
  if (hasOld) {
    float ok = 1000.0f / (viewScale * (float)mfcOld.h.mmx);
    if (ok < 0.45f) ok = 0.45f;
    if (ok > 2.2f) ok = 2.2f;
    mapfc_xform_k(&mfcOld.h, cx, cy, viewHdg, ok, &oxf);
    ofix = (int32_t)lroundf(oxf.cs * 65536.0f);
    ofiy = (int32_t)lroundf(oxf.sn * 65536.0f);
  }

  const float R = 232.0f;
  const uint16_t fogC = mapfc_to565(nightOn ? 0x2A3542 : 0xDCDDDA);
  const uint32_t W = h->w, H = h->h;
  const uint32_t OW = hasOld ? mfcOld.h.w : 0, OH = hasOld ? mfcOld.h.h : 0;

  for (int y = 0; y < LCD_HEIGHT; y++) {
    float dyc = y + 0.5f - CX;
    if (fabsf(dyc) >= R) continue;
    int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    float dx = xa + 0.5f - CX, dy = y + 0.5f - MAP_PY;
    int32_t u = (int32_t)lroundf((xf.cu + dx * xf.cs - dy * xf.sn - 0.5f) * 65536.0f);
    int32_t v = (int32_t)lroundf((xf.cv + dx * xf.sn + dy * xf.cs - 0.5f) * 65536.0f);
    int32_t ou = hasOld ? (int32_t)lroundf((oxf.cu + dx * oxf.cs - dy * oxf.sn - 0.5f) * 65536.0f) : 0;
    int32_t ov = hasOld ? (int32_t)lroundf((oxf.cv + dx * oxf.sn + dy * oxf.cs - 0.5f) * 65536.0f) : 0;
    uint16_t *row = fb + y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++, u += fix, v += fiy, ou += ofix, ov += ofiy) {
      int ui = u >> 16, vi = v >> 16;
      if ((uint32_t)ui < W && (uint32_t)vi < H) {
        row[x] = mfcPalCur[mfcSampleIdx(&mfcCur, ui, vi)];
      } else if (hasOld) {
        int oui = ou >> 16, ovi = ov >> 16;
        if ((uint32_t)oui < OW && (uint32_t)ovi < OH) {
          row[x] = mfcPalOld[mfcSampleIdx(&mfcOld, oui, ovi)];
        } else if (!hasBg2D) {
          row[x] = fogC;
        }
      } else if (!hasBg2D) {
        row[x] = fogC;
      }
    }
  }
  return true;
}
