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

// 开机时预分配双帧 PSRAM 缓冲（与 mapInit 同阶段），运行期原地解压缩+指针交换，彻底杜绝运行期 PSRAM 不足/碎片导致 [MFC] store fail。
static void mfcInitBufs() {
  if (!mfcCur.px) {
    mfcCur.px = (uint8_t *)ps_malloc(MAPFC_MAX_PX);
    mfcCur.cap = mfcCur.px ? MAPFC_MAX_PX : 0;
  }
  if (!mfcOld.px) {
    mfcOld.px = (uint8_t *)ps_malloc(MAPFC_MAX_PX);
    mfcOld.cap = mfcOld.px ? MAPFC_MAX_PX : 0;
  }
  Serial.printf("[MFC] init bufs cur=%p(%u) old=%p(%u) psram_free=%u\n",
                (void *)mfcCur.px, (unsigned)mfcCur.cap,
                (void *)mfcOld.px, (unsigned)mfcOld.cap,
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
}

// 收满一帧 type14：校验头、直接原地解压进 mfcOld 槽，成功后与 mfcCur 交换（零运行时 malloc/free）。
bool parseMapfc(const uint8_t *p, uint32_t len) {
  mapfc_head_t h;
  if (!mapfc_head(p, len, &h)) { Serial.printf("[MFC] bad head len=%u\n", len); return false; }
  if (!mapfc_classy(h.fmt)) { Serial.printf("[MFC] fmt=%d not classy\n", h.fmt); return false; }
  if (!mfcOld.px && mfcCur.px) {
    // 极端内存紧张时退化为单帧原地解压
    if (!mapfc_store(&mfcCur, &h, millis(), mfcAlloc, mfcFree)) {
      Serial.printf("[MFC] store fail(1) fmt=%d %ux%u ncol=%u zn=%u psram=%u\n",
                    h.fmt, h.w, h.h, h.ncol, (unsigned)h.zn, (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
      return false;
    }
  } else {
    if (!mapfc_store(&mfcOld, &h, millis(), mfcAlloc, mfcFree)) {
      Serial.printf("[MFC] store fail fmt=%d %ux%u ncol=%u zn=%u cap=%u psram=%u\n",
                    h.fmt, h.w, h.h, h.ncol, (unsigned)h.zn, (unsigned)mfcOld.cap,
                    (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
      return false;
    }
    mapfc_t tmp = mfcCur;
    mfcCur = mfcOld;
    mfcOld = tmp;
    if (mfcOld.have) mfcOld.t_ms = mfcCur.t_ms;
  }
  mfcAt = millis();
  mfcFrameId = h.frame;
  mfcPalKeyCur = 0;
  mfcPalKeyOld = 0;
  Serial.printf("[MFC] ok fmt=%d %ux%u au=%u,%u mm=%u,%u brg=%.1f ncol=%u\n",
                h.fmt, h.w, h.h, h.au, h.av, h.mmx, h.mmy, h.brg_x10 / 10.0f, h.ncol);
  return true;
}

// 语义帧现在能不能画：有帧、样式对、新鲜（退后台行驶 >7s 或静止 >15s 且有 2D 瓦片时立刻切换 2D 天地图）、车还在帧范围内。
static bool mfcUsableAt(float cx, float cy) {
  if (!mfcCur.have || !isMapfcStyle()) return false;
  unsigned long age = millis() - mfcAt;
  if (age > 90000UL) return false;
  if (rasterValid && ((posKmh > 3.0f && age > 7000UL) || age > 15000UL)) return false;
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

struct MfcRowCtx {
  uint16_t *fb;
  mapfc_xf_t xf, oxf;
  int32_t fix, fiy, ofix, ofiy;
  uint32_t W, H, OW, OH;
  uint16_t fogC;
  bool hasOld, hasBg2D;
};
static MfcRowCtx mfcCtx;

static void __attribute__((optimize("O3"))) mfcRows(int y0, int y1, int step) {
  const MfcRowCtx &C = mfcCtx;
  const float R = 232.0f;
  for (int y = y0; y < y1; y += step) {
    float dyc = y + 0.5f - CX;
    if (fabsf(dyc) >= R) continue;
    int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    float dx = xa + 0.5f - CX, dy = y + 0.5f - MAP_PY;
    int32_t u = (int32_t)lroundf((C.xf.cu + dx * C.xf.cs - dy * C.xf.sn - 0.5f) * 65536.0f);
    int32_t v = (int32_t)lroundf((C.xf.cv + dx * C.xf.sn + dy * C.xf.cs - 0.5f) * 65536.0f);
    int32_t ou = C.hasOld ? (int32_t)lroundf((C.oxf.cu + dx * C.oxf.cs - dy * C.oxf.sn - 0.5f) * 65536.0f) : 0;
    int32_t ov = C.hasOld ? (int32_t)lroundf((C.oxf.cv + dx * C.oxf.sn + dy * C.oxf.cs - 0.5f) * 65536.0f) : 0;
    uint16_t *row = C.fb + y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++, u += C.fix, v += C.fiy, ou += C.ofix, ov += C.ofiy) {
      int ui = u >> 16, vi = v >> 16;
      if ((uint32_t)ui < C.W && (uint32_t)vi < C.H) {
        row[x] = mfcPalCur[mfcSampleIdx(&mfcCur, ui, vi)];
      } else if (C.hasOld) {
        int oui = ou >> 16, ovi = ov >> 16;
        if ((uint32_t)oui < C.OW && (uint32_t)ovi < C.OH) {
          row[x] = mfcPalOld[mfcSampleIdx(&mfcOld, oui, ovi)];
        } else if (!C.hasBg2D) {
          row[x] = C.fogC;
        }
      } else if (!C.hasBg2D) {
        row[x] = C.fogC;
      }
    }
  }
}

// 仿射采样：双核并行渲染（parallelRows），将 M04 绘制耗时从 53ms 降至 ~26ms，帧率提升至 ~14-15 fps。
bool mfcDrawScreen(uint16_t *fb, float cx, float cy, bool hasBg2D = false) {
  if (!mfcUsableAt(cx, cy)) return false;
  mfcBuildPalFor(&mfcCur, mfcPalCur, &mfcPalKeyCur);
  const bool hasOld = mfcOld.have && mfcOld.px && (millis() - mfcOld.t_ms < 25000UL);
  if (hasOld) mfcBuildPalFor(&mfcOld, mfcPalOld, &mfcPalKeyOld);

  const mapfc_head_t *h = &mfcCur.h;
  mfcCtx.fb = fb;
  mfcCtx.hasOld = hasOld;
  mfcCtx.hasBg2D = hasBg2D;
  mfcCtx.fogC = mapfc_to565(nightOn ? 0x2A3542 : 0xDCDDDA);
  mfcCtx.W = h->w; mfcCtx.H = h->h;
  mfcCtx.OW = hasOld ? mfcOld.h.w : 0; mfcCtx.OH = hasOld ? mfcOld.h.h : 0;

  mapfc_xform_k(h, cx, cy, viewHdg, 1.0f, &mfcCtx.xf);
  mfcCtx.fix = (int32_t)lroundf(mfcCtx.xf.cs * 65536.0f);
  mfcCtx.fiy = (int32_t)lroundf(mfcCtx.xf.sn * 65536.0f);

  if (hasOld) {
    mapfc_xform_k(&mfcOld.h, cx, cy, viewHdg, 1.0f, &mfcCtx.oxf);
    mfcCtx.ofix = (int32_t)lroundf(mfcCtx.oxf.cs * 65536.0f);
    mfcCtx.ofiy = (int32_t)lroundf(mfcCtx.oxf.sn * 65536.0f);
  } else {
    mfcCtx.ofix = 0; mfcCtx.ofiy = 0;
  }

  parallelRows(mfcRows, 0, LCD_HEIGHT);
  return true;
}
