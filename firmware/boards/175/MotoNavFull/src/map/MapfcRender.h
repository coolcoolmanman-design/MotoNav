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

// PSRAM 预算：手机实际帧 530×530 fmt3 = 280,900B/帧，双帧 561,800B。
// 旧版按协议上限 MAPFC_MAX_PX（640×512=327,680B）预留，双帧多占约 93.6KB 常驻。
// 改按实际尺寸预留；万一手机发更大帧，mapfc_store 会先申请新缓冲再释放旧的扩容，
// 申请失败保留旧槽位、丢弃该帧，不影响当前显示帧。
#define MFC_FRAME_PX (530 * 530)

// 开机时预分配双帧 PSRAM 缓冲（与 mapInit 同阶段），运行期原地解压缩+指针交换，彻底杜绝运行期 PSRAM 不足/碎片导致 [MFC] store fail。
void mfcInitBufs() {
  // musicA.210：M04 帧解码改用开机常驻的共享 tinfl，不再每帧申请 11 KB PSRAM（[MFC] store fail 根因）
  mapfc_set_inflater(motonavSharedInflater());
  if (!mfcCur.px) {
    mfcCur.px = (uint8_t *)ps_malloc(MFC_FRAME_PX);
    mfcCur.cap = mfcCur.px ? MFC_FRAME_PX : 0;
  }
  if (!mfcOld.px) {
    mfcOld.px = (uint8_t *)ps_malloc(MFC_FRAME_PX);
    mfcOld.cap = mfcOld.px ? MFC_FRAME_PX : 0;
  }
  Serial.printf("[MFC] init bufs cur=%p(%u) old=%p(%u) psram_free=%u\n",
                (void *)mfcCur.px, (unsigned)mfcCur.cap,
                (void *)mfcOld.px, (unsigned)mfcOld.cap,
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
}

// 收满一帧 type14：校验头、直接原地解压进 mfcOld 槽，成功后与 mfcCur 交换（零运行时 malloc/free）。
bool parseMapfc(const uint8_t *p, uint32_t len) {
  // 共享 tinfl 开机分配失败不能锁死：motonavSharedInflater() 在为空时每次调用都重试
  // 分配，这里发现还没装上就再试一次装进 mapfc，避免退回每帧临时申请 11KB 的旧路径。
  static bool mfcInflaterOk = false;
  if (!mfcInflaterOk) {
    void *inf = motonavSharedInflater();
    if (inf) { mapfc_set_inflater(inf); mfcInflaterOk = true; }
  }
  mapfc_head_t h;
  if (!mapfc_head(p, len, &h)) { Serial.printf("[MFC] bad head len=%u\n", len); return false; }
  if (!mapfc_classy(h.fmt)) { Serial.printf("[MFC] fmt=%d not classy\n", h.fmt); return false; }
  if (!mfcOld.px) {
    // 开机预分配失败（或首帧交换后旧槽为空）时按实际帧尺寸重试补齐双缓冲，
    // 成功后走正常双帧路径；仍失败才退化单帧。
    size_t need = mapfc_bytes(&h);
    mfcOld.px = (uint8_t *)ps_malloc(need);
    mfcOld.cap = mfcOld.px ? need : 0;
  }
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
    // 旧帧只在与新帧同坐标系/同样式（tok+frame 一致，mapfc_push 的 keep 条件）时才保留补边；
    // 不一致（切样式/换坐标系/重连新会话）直接作废旧帧，px 缓冲留作下一帧解码槽。
    // 旧帧 t_ms 保持它自己接收的时刻，不刷新成新帧时间，年龄判断才真实。
    const bool keepOld = mfcCur.have && mapfc_classy(mfcCur.h.fmt) &&
                         mfcCur.h.tok == h.tok && mfcCur.h.frame == h.frame;
    mapfc_t tmp = mfcCur;
    mfcCur = mfcOld;
    mfcOld = tmp;
    if (!keepOld) mfcOld.have = false;
  }
  mfcAt = millis();
  mfcFrameId = h.frame;
  mfcPalKeyCur = 0;
  mfcPalKeyOld = 0;
  // 逐帧日志节流：高频推流时每帧格式化打印挤占渲染预算，只留首帧与每 60 帧抽样；
  // 失败日志（bad head/store fail）是状态变化，照常打。
  static uint32_t mfcOkCnt = 0;
  if ((mfcOkCnt++ % 60) == 0)
    Serial.printf("[MFC] ok #%u fmt=%d %ux%u au=%u,%u mm=%u,%u brg=%.1f ncol=%u\n",
                  (unsigned)mfcOkCnt, h.fmt, h.w, h.h, h.au, h.av, h.mmx, h.mmy, h.brg_x10 / 10.0f, h.ncol);
  return true;
}

// 语义帧现在能不能画：有帧、样式对、新鲜（切后台由 #mfc,0 瞬切 2D；前台宽裕 25s 绝不因 BLE 稍慢闪回 2D）、车还在帧范围内。
static bool mfcUsableAt(float cx, float cy) {
  if (!mfcCur.have || !isMapfcStyle()) return false;
  unsigned long age = millis() - mfcAt;
  if (age > 90000UL) return false;
  // musicA.213：去掉「2D 底图有效时 25s 过期」的严门闸——切后台手机挂起/回放中断时，
  // 海外 HTTP 2D 底图一直新鲜反而把建筑顶掉（约 25s 后消失）。统一 90s；
  // 车开出帧范围仍由下方 cu/cv 检查拦截，过期帧不会与真实位置脱节显示。
  (void)rasterValid;
  mapfc_xf_t xf;
  mapfc_xform(&mfcCur.h, cx, cy, 0, &xf);
  if (xf.cu < -16.0f || xf.cu >= (float)mfcCur.h.w + 16.0f ||
      xf.cv < -16.0f || xf.cv >= (float)mfcCur.h.h + 16.0f) return false;
  return true;
}
static bool mfcUsable() { return mfcUsableAt(posX, posY); }

// musicA.212：按当前样式（16 昼夜通透 / 17 GTA通透 / 18 晨昏双景 M04/M05）、昼夜与国内外标记（h.tok == 2 为海外，冷色系微差）展开 16 类 / 256 混色 RGB565 表。
static void mfcBuildPalFor(const mapfc_t *f, uint16_t out565[256], uint32_t *cacheKey) {
  if (!f->have) return;
  const bool overseas = (f->h.tok == 2);
  uint32_t key = ((uint32_t)f->seq << 9) | ((uint32_t)(themeIdx & 0x1F) << 3) | (overseas ? 4u : 0u) | (nightOn ? 1u : 0u) | 2u;
  if (key == *cacheKey) return;
  uint32_t cls[MAPFC_NCLS];
  uint32_t col[4];
  uint32_t route, edge, passed, roof, side;
  if (themeIdx == ST_DAYNIGHT_GLASS) {
    if (nightOn) {
      // 样式16 昼夜通透·夜（musicA.218 提亮）：与 THEMES_NIGHT[16] 一致（深蓝底 / 钢蓝路 / 深林绿 / 午夜蓝水）
      col[0] = 0x0D1E30;
      col[1] = 0x2A465E;
      col[2] = 0x0F2E22;
      col[3] = 0x0A2A44;
      roof   = overseas ? 0x3E6084 : 0x35536E;   // musicA.218 夜提亮：深蓝底+蓝建筑块可辨（海外略亮保留微差）
      side   = overseas ? 0x1A344F : 0x16283C;
      route  = 0xFFDA6B;
      edge   = 0x422031;
      passed = 0x6B6E7B;
    } else {
      // 样式16 昼夜通透·昼（musicA.218 压暗）：国内冰蓝楼宇 / 海外同档冷色
      col[0] = 0x359FC0;
      col[1] = 0xE8F1F2;
      col[2] = 0x57B586;
      col[3] = 0x2E8CC4;
      roof   = overseas ? 0x6FC4DC : 0x8FD3E8;   // musicA.218 昼压暗：雾白路/冰蓝顶防过曝（海外顶更深防 Apple 白片）
      side   = overseas ? 0x12546E : 0x175E7A;
      route  = 0xFFDA6B;
      edge   = 0xAD0031;
      passed = 0x94969C;
    }
  } else if (themeIdx == ST_VICE_GLASS) {
    if (nightOn) {
      // 样式17 GTA通透·夜（musicA.196）：与 THEMES_NIGHT[17] 后台底色 100% 一致
      col[0] = 0x291029;
      col[1] = 0xCE92A5;
      col[2] = 0x945939;
      col[3] = 0x6B3C7B;
      roof   = overseas ? 0x3E3A5C : 0x522B5C;   // 海外冷靛灰（国内为紫）
      side   = overseas ? 0x191624 : 0x160818;
      route  = 0xFF327B;
      edge   = 0xCE1C5A;
      passed = 0x522839;
    } else {
      // 样式17 GTA通透·昼（musicA.196）：与 THEMES[17] 后台底色 100% 一致
      col[0] = 0xF7968C;
      col[1] = 0xFFEACE;
      col[2] = 0xFFBD6B;
      col[3] = 0xE7A6CE;
      roof   = overseas ? 0x9FD4E6 : 0xFFD9C7;   // musicA.215 海外粉彩青压深（防白）
      side   = overseas ? 0x256B7A : 0xB85E58;   // 海外深青侧墙
      route  = 0xEF1C63;
      edge   = 0xB51442;
      passed = 0x8C455A;
    }
  } else if (nightOn) {
    // 样式18 S3-Gate M04 (moto_darkmap.c) 原版暗色 3D 配色
    col[0] = 0x2A3542;   // C_MAP 地面
    col[1] = 0x4E5B6C;   // C_ROAD 灰蓝路面
    col[2] = 0x2B4739;   // C_GREEN 绿地
    col[3] = 0x1C3552;   // C_WATER 水面
    roof   = overseas ? 0x3D4E63 : 0x384556;   // 海外冷灰蓝（略亮/偏蓝于国内）
    side   = overseas ? 0x1A2430 : 0x192028;
    route  = 0x52C98E;
    edge   = 0x2C6ECF;
    passed = 0x5C636B;
  } else {
    // 样式18 S3-Gate M05 (moto_lightmap.c) 原版浅色 3D 配色
    col[0] = 0xDCDDDA;   // C_BLOCK 浅灰地面
    col[1] = 0xFBFBFA;   // C_ROAD 白色路面
    col[2] = 0xC5DDBF;   // C_GREEN 绿地
    col[3] = 0xA8C6E6;   // C_WATER 水面
    roof   = overseas ? 0x9CC4E2 : 0xF0F0F0;   // musicA.215 海外浅蓝屋顶压深（防白）
    side   = overseas ? 0x4E708C : 0xA7A8A6;   // 海外深蓝灰侧墙
    route  = 0x7CC596;
    edge   = 0x2B5FD0;
    passed = 0x646E74;
  }
  if (overseas) {
    // musicA.217 借鉴实拍海外底图/建筑（国内管线不动，Google/Apple 同一语义帧共用本表）：
    // 昼 = 浅青灰通透地面 + 白/浅屋顶靠侧墙三阶与楼边描边分形 + 青色水系 + 道路深于地面一档；
    // 夜 = 深蓝地面 + 蓝建筑块（屋顶亮于地面约 50 明度，侧墙三阶间隔约 10-19）。
    // musicA.218 昼压暗/夜提亮向实拍靠。离线明度：16昼海外 地187/路163/绿170/水165/顶233/侧177/140/109
    // （旧210/176/189/183/245/189/152/120）；16夜海外 地35/路69/顶91/侧72/59/48（旧27/54/76/58/47/37）。
    // 国内16昼 地139/路239/顶198/侧145/110/81（旧151/255/215/159/121/89）；夜 地28/路66/顶79/侧60/48/38（旧0/49/48/35/25/18）。
    if (themeIdx == ST_DAYNIGHT_GLASS) {
      if (nightOn) { col[0]=0x10263E; col[1]=0x274A6B; col[2]=0x14362A; col[3]=0x0F3552; roof=0x3E6084; side=0x1A344F; }
      else         { col[0]=0xA9BFC7; col[1]=0x8FA8B2; col[2]=0x93B48E; col[3]=0x6FB2C8; roof=0xE2EBEC; side=0x547282; }
    } else if (themeIdx == ST_VICE_GLASS) {
      // GTA 保留暖灰/靛紫主题身份，仅地面降饱和、建筑统一白顶蓝灰墙（昼）/蓝块（夜）
      if (nightOn) { col[0]=0x141A33; col[1]=0x2A3358; col[2]=0x14281F; col[3]=0x102E4A; roof=0x3A4E73; side=0x16233A; }
      else         { col[0]=0xE3D5CE; col[1]=0xB9A8A2; col[2]=0xB5C4A8; col[3]=0x8FC6D4; roof=0xEDF3F4; side=0x6E7F8C; }
    } else {
      if (nightOn) { col[0]=0x0D2138; col[1]=0x24425F; col[2]=0x123026; col[3]=0x0E3352; roof=0x38587A; side=0x162E47; }
      else         { col[0]=0xCBD8DC; col[1]=0xA7BCC4; col[2]=0xB3CDB0; col[3]=0x86C2D6; roof=0xF4F7F7; side=0x64808F; }
    }
  }
  mapfc_cls_pal(col, route, edge, passed, roof, side, cls);
  if (overseas) {
    // 海外形态强化（仅海外）：道路三级分层（支路浅/主路深）、楼边描边加深（白楼靠描边分形，
    // 昼楼边明度约129 vs 地面187/屋顶233）、特殊屋顶微青与普通屋顶区分。
    cls[MAPFC_C_ROAD_MINOR] = mapfc_mix(col[1], col[0], 90);
    cls[MAPFC_C_ROAD_MAIN]  = mapfc_mix(col[1], side, 70);
    cls[MAPFC_C_BLD_EDGE]   = nightOn ? mapfc_mix(col[0], roof, 70) : mapfc_mix(col[0], side, 190);
    cls[MAPFC_C_ROOF_SP]    = mapfc_mix(roof, col[3], 60);
  }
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
  float invX, invY, oInvX, oInvY;
  float sc, span, py, D;
  uint32_t W, H, OW, OH;
  uint16_t fogC;
  bool hasOld, hasBg2D;
};
static MfcRowCtx mfcCtx;

// musicA.196：样式16/17 鸟瞰透视投影（与切后台后的 rasterRows3D 采用同一套 t3d 几何，前后台底色与视角 100% 统一）
static void __attribute__((optimize("O3"))) mfcRows3D(int y0, int y1, int step) {
  const MfcRowCtx &C = mfcCtx;
  const float R = DN_MAP_R;
  const float invSc = 1.0f / C.sc;
  for (int y = y0; y < y1; y += step) {
    float dyc = y + 0.5f - CX;
    if (fabsf(dyc) >= R) continue;
    int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    uint16_t *row = C.fb + y * LCD_WIDTH;
    float s = (C.py - (y + 0.5f)) / C.span;
    if (s >= 0.97f) {
      if (!C.hasBg2D) {
        for (int x = xa; x <= xb; x++) row[x] = C.fogC;
      }
      continue;
    }
    if (s < -1.5f) s = -1.5f;
    const float k = 1.0f - s;
    const float ry = (C.D * s / k) * invSc;
    const float lat = invSc / k;
    const float rx0 = (xa + 0.5f - CX) * lat;

    const float du0 = (rx0 * C.xf.cs + ry * C.xf.sn) * C.invX;
    const float dv0 = (rx0 * C.xf.sn - ry * C.xf.cs) * C.invY;
    int32_t u = (int32_t)lroundf((C.xf.cu + du0 - 0.5f) * 65536.0f);
    int32_t v = (int32_t)lroundf((C.xf.cv + dv0 - 0.5f) * 65536.0f);
    const int32_t du = (int32_t)lroundf((lat * C.xf.cs * C.invX) * 65536.0f);
    const int32_t dv = (int32_t)lroundf((lat * C.xf.sn * C.invY) * 65536.0f);

    int32_t ou = 0, ov = 0, odu = 0, odv = 0;
    if (C.hasOld) {
      const float odu0 = (rx0 * C.oxf.cs + ry * C.oxf.sn) * C.oInvX;
      const float odv0 = (rx0 * C.oxf.sn - ry * C.oxf.cs) * C.oInvY;
      ou = (int32_t)lroundf((C.oxf.cu + odu0 - 0.5f) * 65536.0f);
      ov = (int32_t)lroundf((C.oxf.cv + odv0 - 0.5f) * 65536.0f);
      odu = (int32_t)lroundf((lat * C.oxf.cs * C.oInvX) * 65536.0f);
      odv = (int32_t)lroundf((lat * C.oxf.sn * C.oInvY) * 65536.0f);
    }

    float ff = (s - 0.78f) / (0.97f - 0.78f);
    uint16_t fogA = ff <= 0 ? 0 : (ff >= 1.0f ? 180 : (uint16_t)(ff * 180.0f));
    const int W1 = (int)C.W - 1, H1 = (int)C.H - 1;
    const int OW1 = (int)C.OW - 1, OH1 = (int)C.OH - 1;

    for (int x = xa; x <= xb; x++, u += du, v += dv, ou += odu, ov += odv) {
      int ui = u >> 16, vi = v >> 16;
      if ((uint32_t)ui < C.W && (uint32_t)vi < C.H) {
        uint16_t col = mfcPalCur[mfcSampleIdx(&mfcCur, ui, vi)];
        if (fogA) col = blendF(col, C.fogC, fogA);
        if (C.hasBg2D) {
          int ex = ui < (W1 - ui) ? ui : (W1 - ui);
          int ey = vi < (H1 - vi) ? vi : (H1 - vi);
          int ed = ex < ey ? ex : ey;
          row[x] = (ed < 16) ? blendF(row[x], col, (uint32_t)(ed + 1) * 16) : col;
        } else {
          row[x] = col;
        }
      } else if (C.hasOld) {
        int oui = ou >> 16, ovi = ov >> 16;
        if ((uint32_t)oui < C.OW && (uint32_t)ovi < C.OH) {
          uint16_t col = mfcPalOld[mfcSampleIdx(&mfcOld, oui, ovi)];
          if (fogA) col = blendF(col, C.fogC, fogA);
          if (C.hasBg2D) {
            int ex = oui < (OW1 - oui) ? oui : (OW1 - oui);
            int ey = ovi < (OH1 - ovi) ? ovi : (OH1 - ovi);
            int ed = ex < ey ? ex : ey;
            row[x] = (ed < 16) ? blendF(row[x], col, (uint32_t)(ed + 1) * 16) : col;
          } else {
            row[x] = col;
          }
        } else if (!C.hasBg2D) {
          row[x] = C.fogC;
        }
      } else if (!C.hasBg2D) {
        row[x] = C.fogC;
      }
    }
  }
}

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

// musicA.198：准备 M04 渲染上下文（供 Style 18 的 mfcDrawScreen 和 Style 16/17 的单遍融合 mfcRows3DFused 共用）
bool mfcPrepareCtx(uint16_t *fb, float cx, float cy, bool hasBg2D = false) {
  if (!mfcUsableAt(cx, cy)) return false;
  mfcBuildPalFor(&mfcCur, mfcPalCur, &mfcPalKeyCur);
  // 补边旧帧必须与当前帧同 tok/frame（同坐标系同样式），年龄从旧帧自身接收时间算；
  // 不一致宁可露底色也不拿错位旧帧补边。
  const bool hasOld = mfcOld.have && mfcOld.px &&
                      mfcOld.h.tok == mfcCur.h.tok && mfcOld.h.frame == mfcCur.h.frame &&
                      mapfc_classy(mfcOld.h.fmt) &&
                      (millis() - (unsigned long)mfcOld.t_ms < 25000UL);
  if (hasOld) mfcBuildPalFor(&mfcOld, mfcPalOld, &mfcPalKeyOld);

  const mapfc_head_t *h = &mfcCur.h;
  mfcCtx.fb = fb;
  mfcCtx.hasOld = hasOld;
  mfcCtx.hasBg2D = hasBg2D;
  // musicA.217 海外帧远景雾色跟海外地面（昼浅青灰/夜深蓝），不与新底图打架；国内不变
  mfcCtx.fogC = (mfcCur.h.tok == 2)
      ? mapfc_to565(themeIdx == ST_VICE_GLASS ? (nightOn ? 0x141A33 : 0xE3D5CE)
                    : themeIdx == ST_DAYNIGHT_GLASS ? (nightOn ? 0x10263E : 0xA9BFC7)
                    : (nightOn ? 0x0D2138 : 0xCBD8DC))
      : (isGlassStyle() ? C_BLOCK : mapfc_to565(nightOn ? 0x2A3542 : 0xDCDDDA));
  mfcCtx.W = h->w; mfcCtx.H = h->h;
  mfcCtx.OW = hasOld ? mfcOld.h.w : 0; mfcCtx.OH = hasOld ? mfcOld.h.h : 0;
  mfcCtx.invX = 1000.0f / (float)h->mmx;
  mfcCtx.invY = 1000.0f / (float)h->mmy;
  mfcCtx.oInvX = hasOld ? (1000.0f / (float)mfcOld.h.mmx) : 0.0f;
  mfcCtx.oInvY = hasOld ? (1000.0f / (float)mfcOld.h.mmy) : 0.0f;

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
  return true;
}

// 仿射采样：双核并行渲染（parallelRows），将 M04 绘制耗时从 53ms 降至 ~26ms，帧率提升至 ~14-15 fps。
bool mfcDrawScreen(uint16_t *fb, float cx, float cy, bool hasBg2D = false) {
  if (!mfcPrepareCtx(fb, cx, cy, hasBg2D)) return false;
  if (isGlassStyle() && t3dActive) {
    mfcCtx.sc = viewScale;
    mfcCtx.span = t3dSpan();
    mfcCtx.py = t3dPy();
    mfcCtx.D = t3dD();
    parallelRows(mfcRows3D, 0, LCD_HEIGHT);
  } else {
    parallelRows(mfcRows, 0, LCD_HEIGHT);
  }
  return true;
}
