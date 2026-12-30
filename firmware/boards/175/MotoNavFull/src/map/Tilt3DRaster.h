#pragma once
// musicA.130：3D 鸟瞰的位图地面 + 楼块拉伸。由 RasterRenderer.h 在 drawRasterMap 之前包含。
// 每个屏幕像素独立算出颜色（只读位图、只写自己），所以可以放心按行分给两个核心。
//
// 地面：每一行屏幕对应地面上的一条横线，行内的步长是常数（和平面版一样只是多了 1/k），
//       所以每帧只需要给 466 行各算一次起点和步长。
// 楼块：位图里的楼块是「脚印」。一座高 H 像素的楼，屏幕上占据脚印整体向上平移 0..H 的区域：
//       - 平移 H 处 = 屋顶；其余 = 正面墙。
//       对屏幕像素 P，往下 H 行（该行地面点）若是楼块脚印，P 就是这座楼的屋顶；往下 H/2 行是脚印则是墙。
//       最近的楼优先（下面的行离相机更近），所以先查高楼再查矮楼。
struct T3dRow { int32_t U0, V0, DU, DV; uint16_t fog; int16_t hTall, hMid, hLow; uint8_t ok; };
static T3dRow t3dRows[LCD_HEIGHT];
// musicA.143：两个核心的分界行。[0, t3dMid) 由主核心（核心 1）画，[t3dMid, LCD_HEIGHT) 由核心 0 上的第二个任务画。
// 原来按行数对半劈（parallelRows），但近处带楼块的行（下半）比远处雾 / 天空行（上半）贵得多，而且核心 0 还要推屏 + 蓝牙，
// 于是核心 0 成了瓶颈。这里：第一帧按每行开销估一个分界，之后每帧用「上一帧两个核心各自的实际用时」反馈微调，
// 自动把活儿往空闲的核心挪（核心 0 被推屏抢占变慢时，主核心会自动多分到行）。
static int t3dMid = LCD_HEIGHT / 2;
static bool t3dMidInit = false;
static volatile uint32_t t3dTMain = 0, t3dTHelp = 0;   // 上一帧两个核心各自画底图用了多少微秒
static struct {
  uint16_t haze, skyTop, roofT, roofTe, wallT, roofL, roofLe, wallL;
  uint16_t wallLitT, wallMidT, wallShdT, wallLitL, wallMidL, wallShdL;
  bool ext, glass2Tier, prism3d;
} T3dSt;

#if T3D_OWN_PALETTE
#define T3D_D_GROUND 0xEF5D
#define T3D_D_ROAD   0xBE39
#define T3D_D_PARK   0xD71A
#define T3D_D_WATER  0xCEFD
// musicA.142：白天楼顶拉到纯白（L255）压在地面 0xEF5D（L236）之上，轮廓压到深灰 L106。
// 原 0xF7BF+blendF(...,70) 在停车压平成 2D 后轮廓≈L240，与地面 L236 无法区分。
#define T3D_D_ROOF   0xFFFF
#define T3D_D_ROOF_E 0x6B4D
#define T3D_D_WALL   0x9D16
#define T3D_N_GROUND 0x18E5
#define T3D_N_ROAD   0x3A0B
#define T3D_N_PARK   0x19C6
#define T3D_N_WATER  0x11A9
#define T3D_N_ROOF   0x530F
#define T3D_N_ROOF_E 0x39E7
#define T3D_N_WALL   0x2988
#endif

static bool t3dUseBack = false;
static int t3dBackU = 0, t3dBackV = 0;

// 屏幕行 → 位图采样起点/步长；同时准备本帧的颜色。必须在 RM.pal 填好之后调用。
static void t3dPrepare(float cx, float cy, float sc, float cs, float sn, bool buildings) {
  const bool dn = isGlassStyle();
  const bool mf3d = isMapfc3dMode();
  const bool pr = isPrism3dPipeline();
  const bool fullCircle = dn || pr;
  t3dUseBack = rasterBackValid && rasterBackHeader.frame == rasterFrame && !rasterViceValid && rasterBackBuf != nullptr && rasMpp > 0.0f;
  t3dBackU = t3dUseBack ? (int)lroundf((rasX0 - rasterBackHeader.x0) / rasMpp) : 0;
  t3dBackV = t3dUseBack ? (int)lroundf((rasterBackHeader.y0 - rasY0) / rasMpp) : 0;
  t3dSyncBg();
#if T3D_OWN_PALETTE
  if (pr) {
    // musicA.227/247：样式19「立体城市3D」与海外样式18「晨昏双景」共用自研矢量 3D 棱柱管线
    if (!rasHasPal) {
      if (mf3d) {
        const uint16_t pad = nightOn ? MFC3D_N_PAD : MFC3D_D_PAD;
        RM.pal[0] = nightOn ? MFC3D_N_GROUND : MFC3D_D_GROUND;
        RM.pal[1] = nightOn ? MFC3D_N_ROAD   : MFC3D_D_ROAD;
        RM.pal[2] = nightOn ? MFC3D_N_PARK   : MFC3D_D_PARK;
        RM.pal[3] = nightOn ? MFC3D_N_WATER  : MFC3D_D_WATER;
        RM.pal[4] = RM.pal[5] = RM.pal[6] = RM.pal[7] = pad;
        RM.pal[8]  = nightOn ? MFC3D_N_ROAD_CAS : MFC3D_D_ROAD_CAS;
        RM.pal[9]  = nightOn ? MFC3D_N_ROAD_ART : MFC3D_D_ROAD_ART;
        RM.pal[10] = nightOn ? MFC3D_N_SHADOW   : MFC3D_D_SHADOW;
        RM.pal[11] = RM.pal[12] = pad;
      } else {
        const uint16_t pad = nightOn ? PRISM_N_PAD : PRISM_D_PAD;
        RM.pal[0] = nightOn ? PRISM_N_GROUND : PRISM_D_GROUND;
        RM.pal[1] = nightOn ? PRISM_N_ROAD   : PRISM_D_ROAD;
        RM.pal[2] = nightOn ? PRISM_N_PARK   : PRISM_D_PARK;
        RM.pal[3] = nightOn ? PRISM_N_WATER  : PRISM_D_WATER;
        RM.pal[4] = RM.pal[5] = RM.pal[6] = RM.pal[7] = pad;
        RM.pal[8]  = nightOn ? PRISM_N_ROAD_CAS : PRISM_D_ROAD_CAS;
        RM.pal[9]  = nightOn ? PRISM_N_ROAD_ART : PRISM_D_ROAD_ART;
        RM.pal[10] = nightOn ? PRISM_N_SHADOW   : PRISM_D_SHADOW;
        RM.pal[11] = RM.pal[12] = pad;
      }
    }
  } else if (dn) {
    // musicA.147c / Option B 样式16「昼夜通透」：地面直接用主题表，扩展索引 8..12 负责路缘描边/投影/高层楼顶
    if (!rasHasPal) {
      RM.pal[0] = C_BLOCK; RM.pal[1] = C_ROADM; RM.pal[2] = C_PARK; RM.pal[3] = C_WATER;
      RM.pal[4] = RM.pal[6] = nightOn ? DN_N_ROOF : DN_D_ROOF;
      RM.pal[5] = RM.pal[7] = nightOn ? DN_N_ROOF_E : DN_D_ROOF_E;
      RM.pal[8]  = nightOn ? DN_N_ROAD_CAS : DN_D_ROAD_CAS;
      RM.pal[9]  = nightOn ? DN_N_ROAD_ART : DN_D_ROAD_ART;
      RM.pal[10] = nightOn ? DN_N_SHADOW   : DN_D_SHADOW;
      RM.pal[11] = nightOn ? DN_N_ROOF_T   : DN_D_ROOF_T;
      RM.pal[12] = nightOn ? DN_N_ROOF_E   : DN_D_ROOF_E;
    }
  } else if (!rasHasPal) {
    RM.pal[0] = nightOn ? T3D_N_GROUND : T3D_D_GROUND;
    RM.pal[1] = nightOn ? T3D_N_ROAD   : T3D_D_ROAD;
    RM.pal[2] = nightOn ? T3D_N_PARK   : T3D_D_PARK;
    RM.pal[3] = nightOn ? T3D_N_WATER  : T3D_D_WATER;
    // musicA.142：停车平视（blend<0.15）时楼块不再挤出，走 idx 4..7 直接取 pal，
    // 这里必须给出与地面明确分离的楼顶/轮廓，否则轮廓≈地面亮度，看着「建筑没有轮廓」。
    RM.pal[4] = RM.pal[6] = nightOn ? T3D_N_ROOF   : T3D_D_ROOF;
    RM.pal[5] = RM.pal[7] = nightOn ? T3D_N_ROOF_E : T3D_D_ROOF_E;
  }
#endif
  const uint16_t roof = pr ? (mf3d ? (nightOn ? MFC3D_N_ROOF : MFC3D_D_ROOF) : (nightOn ? PRISM_N_ROOF : PRISM_D_ROOF))
                           : (dn ? (nightOn ? DN_N_ROOF : DN_D_ROOF)
                                 : (nightOn ? T3D_N_ROOF : T3D_D_ROOF));
  const uint16_t wall = pr ? (mf3d ? (nightOn ? MFC3D_N_WALL_MID : MFC3D_D_WALL_MID) : (nightOn ? PRISM_N_WALL_MID : PRISM_D_WALL_MID))
                           : (dn ? (nightOn ? DN_N_WALL : DN_D_WALL)
                                 : (nightOn ? T3D_N_WALL : T3D_D_WALL));
  const uint16_t roofE = pr ? (mf3d ? (nightOn ? MFC3D_N_ROOF_E : MFC3D_D_ROOF_E) : (nightOn ? PRISM_N_ROOF_E : PRISM_D_ROOF_E))
                            : (dn ? (nightOn ? DN_N_ROOF_E : DN_D_ROOF_E)
                                  : (nightOn ? T3D_N_ROOF_E : T3D_D_ROOF_E));
  const float blend = t3dDrawnBlend();
  T3dSt.ext = !pr && buildings && T3D_QUALITY > 0 && !rasHasPal && blend >= 0.15f;
  T3dSt.glass2Tier = (styleIdx() == ST_DAYNIGHT_GLASS);
  T3dSt.prism3d = pr;
  T3dSt.haze   = pr ? (mf3d ? (nightOn ? MFC3D_N_HAZE : MFC3D_D_HAZE) : (nightOn ? PRISM_N_HAZE : PRISM_D_HAZE)) : RM.pal[0];
  T3dSt.skyTop = pr ? (mf3d ? (nightOn ? MFC3D_N_SKY  : MFC3D_D_SKY)  : (nightOn ? PRISM_N_SKY  : PRISM_D_SKY))  : T3dSt.haze;
  T3dSt.roofL = roof;
  T3dSt.roofT = pr ? (mf3d ? (nightOn ? MFC3D_N_ROOF_T : MFC3D_D_ROOF_T) : (nightOn ? PRISM_N_ROOF_T : PRISM_D_ROOF_T))
                   : (T3dSt.glass2Tier ? (nightOn ? DN_N_ROOF_T : DN_D_ROOF_T)
                                       : (nightOn ? blendF(roof, C_WHITE, 40) : roof));
  T3dSt.roofLe = roofE;                                   // musicA.142：轮廓不再按 roof 混黑，直接给深灰
  T3dSt.roofTe = (pr || T3dSt.glass2Tier) ? roofE : blendF(T3dSt.roofT, C_BLACK, 70);
  T3dSt.wallL = blendF(wall, C_BLACK, 25);                // 矮楼墙：略深
  T3dSt.wallT = blendF(wall, C_BLACK, 60);                // 高楼墙：更深，层次更明显
  if (pr) {
    T3dSt.wallLitT = nightOn ? PRISM_N_WALL_LIT : PRISM_D_WALL_LIT;
    T3dSt.wallMidT = nightOn ? PRISM_N_WALL_MID : PRISM_D_WALL_MID;
    T3dSt.wallShdT = nightOn ? PRISM_N_WALL_SHD : PRISM_D_WALL_SHD;
    T3dSt.wallLitL = blendF(T3dSt.wallLitT, T3dSt.wallMidT, 36);
    T3dSt.wallMidL = blendF(T3dSt.wallMidT, T3dSt.wallShdT, 28);
    T3dSt.wallShdL = blendF(T3dSt.wallShdT, C_BLACK, nightOn ? 24 : 18);
  } else if (T3dSt.glass2Tier) {
    T3dSt.wallLitT = nightOn ? DN_N_WALL_LIT : DN_D_WALL_LIT;
    T3dSt.wallMidT = T3dSt.wallLitT;
    T3dSt.wallShdT = nightOn ? DN_N_WALL_SHD : DN_D_WALL_SHD;
    T3dSt.wallLitL = blendF(T3dSt.wallLitT, T3dSt.wallShdT, 32);
    T3dSt.wallMidL = T3dSt.wallLitL;
    T3dSt.wallShdL = blendF(T3dSt.wallShdT, C_BLACK, nightOn ? 30 : 25);
  } else {
    T3dSt.wallLitT = T3dSt.wallMidT = T3dSt.wallShdT = T3dSt.wallT;
    T3dSt.wallLitL = T3dSt.wallMidL = T3dSt.wallShdL = T3dSt.wallL;
  }
  const float inv = 1.0f / sc, mpp = rasMpp > 0.01f ? rasMpp : 2.0f;
  const float span = t3dSpan();                         // musicA.139：随倾斜系数（停车→∞ 退化平面）
  const float py = t3dPy();
  for (int y = 0; y < LCD_HEIGHT; y++) {
    T3dRow &r = t3dRows[y];
    float s = (py - (y + 0.5f)) / span;                 // = u/(u+D)
    if (s >= (pr ? 0.96f : 0.97f)) { r.ok = 0; r.hTall = r.hMid = r.hLow = 0; continue; }  // 地平线以上：天空/雾
    if (s < -1.5f) s = -1.5f;
    const float k = 1.0f - s;
    const float u = t3dCompressU(t3dD() * s / k);       // musicA.220 远景软压缩，防上半屏道路放射拉伸
    const float ry = u * inv;                           // 前方米数
    const float lat = inv * (t3dD() + u) / t3dD();      // musicA.220 横向步长随压缩 u，防横向拉伸
    const float rx0 = 0.5f * lat;                       // x = CX 这一列的像素中心
    const float dx0 = rx0 * cs + ry * sn, dy0 = -rx0 * sn + ry * cs;
    r.U0 = (int32_t)(((cx + dx0 - rasX0) / mpp) * 65536.0f);
    r.V0 = (int32_t)(((rasY0 - (cy + dy0)) / mpp) * 65536.0f);
    r.DU = (int32_t)(cs * lat / mpp * 65536.0f);
    r.DV = (int32_t)(sn * lat / mpp * 65536.0f);
    // musicA.152：样式16 把远处雾的起点从 s=0.50 推到 0.78、上限 256→180，
    // 让参考图那种「上半屏仍看得见路网、只是压暗」的效果成立（原来半屏起就糊成纯雾色）。
    const float fs = pr ? 0.66f : (dn ? 0.62f : 0.50f); // musicA.220/226 远景雾淡出
    const float fm = pr ? 236.0f : (dn ? 210.0f : 256.0f);
    float f = (s - fs) / ((pr ? 0.96f : 0.97f) - fs);
    r.fog = f <= 0 ? 0 : (uint16_t)(f >= 1 ? (uint16_t)fm : f * fm);
    const float hk = sc * k * T3D_VK * blend;           // 此行 1 米楼高对应的屏幕像素（musicA.139 随倾斜压平）
    if (pr) {
      int ht = (int)(44.0f * hk + 0.5f);
      int hm = (int)(28.0f * hk + 0.5f);
      int hl = (int)(17.0f * hk + 0.5f);
      r.hTall = (int16_t)(ht > 52 ? 52 : ht);
      r.hMid  = (int16_t)(hm > 36 ? 36 : hm);
      r.hLow  = (int16_t)(hl > 24 ? 24 : hl);
    } else {
      int ht = (int)(T3D_H_TALL_M * hk + 0.5f), hl = (int)(T3D_H_LOW_M * hk + 0.5f);
      r.hTall = (int16_t)(ht > 48 ? 48 : ht); r.hMid = r.hTall; r.hLow = (int16_t)(hl > 48 ? 48 : hl);
    }
    r.ok = 1;
  }
  // ---- musicA.143：分核 ----
  if (!t3dMidInit || !t3dTMain || !t3dTHelp) {          // 第一帧 / 没有可用的计时：按每行估算的开销切
    float w[LCD_HEIGHT], wsum = 0;
    for (int y = 0; y < LCD_HEIGHT; y++) {
      const float mapR = fullCircle ? DN_MAP_R : 212.0f;
      const CircleRowBounds<LCD_WIDTH,LCD_HEIGHT> &rows = fullCircle ? dnCircleRows : mapCircleRows;
      if (fabsf(y + 0.5f - CX) >= mapR) w[y] = 0.15f * LCD_WIDTH;                  // 圆外行：只填背景
      else {
        const int wd = rows.right[y] - rows.left[y] + 1;
        w[y] = t3dRows[y].ok ? wd * (T3dSt.ext ? 2.2f : 1.0f) : 0.1f * wd;
      }
      wsum += w[y];
    }
    float acc = 0; int mid = LCD_HEIGHT / 2;
    for (int y = 0; y < LCD_HEIGHT; y++) { acc += w[y]; if (acc >= wsum * T3D_MAIN_SHARE) { mid = y + 1; break; } }
    t3dMid = mid; t3dMidInit = true;
  } else {                                              // 反馈：主核心慢 → 分界上移（主核心少画），反之下移
    const float e = ((float)t3dTMain - (float)t3dTHelp) / (float)(t3dTMain + t3dTHelp);   // -1 .. 1
    t3dMid -= (int)lroundf(e * 20.0f);
  }
  t3dTMain = t3dTHelp = 0;
  if (t3dMid < 60) t3dMid = 60;
  if (t3dMid > LCD_HEIGHT - 60) t3dMid = LCD_HEIGHT - 60;
  t3dMid &= ~1;                                         // rasterRows3D 两行一组，分界必须是偶数行
}

static inline uint8_t t3dIdx(int ui, int vi) {          // 0xFF = 越出位图
  if ((uint32_t)ui >= (uint32_t)rasW || (uint32_t)vi >= (uint32_t)rasH) return 0xFF;
  uint32_t k = ((uint32_t)((vi >> 4) * rasBW + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
  if (rasterViceValid) return (rasterVice[k] >> viceBaseShift) & 3;      // 罪恶都市平滑位图：只取基础 4 色（无斜边平滑、无楼块）
  uint8_t b = rasterBuf[k >> 1];
  return (k & 1) ? (b >> 4) : (b & 15);
}
// musicA.230：越出当前 2400m×2400m 瓦片时的无缝补边：
// 1) 优先从上一块瓦片（rasterBackBuf，同坐标系）读真实路网，换块过渡零断层；
// 2) 若两块瓦片都未覆盖，绝不把边界道路（idx=1/8/9）向外拉伸 640m（彻底消除远景道路拉伸），
//    改由地色 pal[0] 随越界距离平滑溶入地平线雾色 haze。
static inline uint16_t t3dOutColor(int ui, int vi, const uint16_t *pal, uint16_t haze) {
  if (t3dUseBack) {
    uint8_t bidx = 0;
    if (rasterRead(rasterBackBuf, rasterBackHeader, ui + t3dBackU, vi + t3dBackV, bidx)) {
      return rasBackHasPal ? rasBackColor(bidx) : pal[bidx & 15];
    }
  }
  int d = 0;
  if (ui < 0) d = -ui; else if (ui >= (int)rasW) d = ui - (int)rasW + 1;
  if (vi < 0) d = max(d, -vi); else if (vi >= (int)rasH) d = max(d, vi - (int)rasH + 1);
  const uint32_t a = d >= 36 ? 256u : (uint32_t)(24 + d * 6);
  return (a >= 256u) ? haze : blendF(pal[0], haze, a);
}

// 同一片区域（16×16 位图像素）共用一档楼高：返回 true = 高楼
static inline bool t3dTall(int ui, int vi) {
  uint32_t h = (uint32_t)(ui >> 4) * 73856093u ^ (uint32_t)(vi >> 4) * 19349663u;
  h ^= h >> 13; h *= 0x5bd1e995u; h ^= h >> 15;
  return (h & 3) == 0;                                  // 约 1/4 高楼
}

// musicA.138：楼块探测抽成独立函数，供 2×2 块缓存调用。
// 高楼 → 矮楼；每档先查屋顶（往下 H 行），再查墙（往下 H/2 行）。
// musicA.177: quality 1 (the compiled default) only needs the tall tier.
// Both probe rows are pre-resolved by the caller, so no per-block row lookup.
static inline bool t3dIsBld(uint8_t idx) {
  return (idx >= 4 && idx <= 7) || idx == 11 || idx == 12;
}
static inline bool t3dIsTallBld(uint8_t idx) {
  return idx == 11 || idx == 12;
}

// Option B 昼夜通透：2 档楼高（11/12 高层 + 4..7 常规）+ 3 面定向光影墙（右侧背光面压暗）
static inline uint16_t t3dBuildingAtGlass(int x, const T3dRow *rTH, const T3dRow *rTQ,
                                          const T3dRow *rLH, const T3dRow *rLQ, bool &done) {
  done = false;
  if (!T3dSt.ext) return 0;
  const int dx = x - CX;
  // 1) 高层屋顶
  if (rTH) {
    const int bu = (rTH->U0 + dx * rTH->DU) >> 16, bv = (rTH->V0 + dx * rTH->DV) >> 16;
    const uint8_t idx = t3dIdx(bu, bv);
    if (t3dIsTallBld(idx)) { done = true; return (idx == 12) ? T3dSt.roofTe : T3dSt.roofT; }
  }
  // 2) 高层上部墙面
  if (rTQ) {
    const int bu = (rTQ->U0 + dx * rTQ->DU) >> 16, bv = (rTQ->V0 + dx * rTQ->DV) >> 16;
    const uint8_t idx = t3dIdx(bu, bv);
    if (t3dIsTallBld(idx)) {
      done = true;
      const uint8_t idxR = t3dIdx((rTQ->U0 + (dx + 3) * rTQ->DU) >> 16, (rTQ->V0 + (dx + 3) * rTQ->DV) >> 16);
      return t3dIsBld(idxR) ? T3dSt.wallLitT : T3dSt.wallShdT;
    }
  }
  // 3) 常规屋顶 / 高层下部墙面
  if (rLH) {
    const int bu = (rLH->U0 + dx * rLH->DU) >> 16, bv = (rLH->V0 + dx * rLH->DV) >> 16;
    const uint8_t idx = t3dIdx(bu, bv);
    if (t3dIsTallBld(idx)) {
      done = true;
      const uint8_t idxR = t3dIdx((rLH->U0 + (dx + 3) * rLH->DU) >> 16, (rLH->V0 + (dx + 3) * rLH->DV) >> 16);
      return t3dIsBld(idxR) ? T3dSt.wallLitT : T3dSt.wallShdT;
    }
    if (idx >= 4 && idx <= 7) { done = true; return (idx & 1) ? T3dSt.roofLe : T3dSt.roofL; }
  }
  // 4) 常规墙面 / 高层底层墙面
  if (rLQ) {
    const int bu = (rLQ->U0 + dx * rLQ->DU) >> 16, bv = (rLQ->V0 + dx * rLQ->DV) >> 16;
    const uint8_t idx = t3dIdx(bu, bv);
    if (t3dIsBld(idx)) {
      done = true;
      const uint8_t idxR = t3dIdx((rLQ->U0 + (dx + 3) * rLQ->DU) >> 16, (rLQ->V0 + (dx + 3) * rLQ->DV) >> 16);
      return t3dIsBld(idxR) ? T3dSt.wallLitL : T3dSt.wallShdL;
    }
  }
  return 0;
}

static inline uint16_t t3dBuildingAtFast(int x, const T3dRow *rTH, const T3dRow *rTQ, bool &done) {
  done = false;
  if (!T3dSt.ext) return 0;
  const int dx = x - CX;
  const T3dRow *rows[2] = { rTH, rTQ };
  for (int w = 0; w < 2 && !done; w++) {
    const T3dRow *rb = rows[w];
    if (!rb) continue;
    const int bu = (rb->U0 + dx * rb->DU) >> 16, bv = (rb->V0 + dx * rb->DV) >> 16;
    const uint8_t idx = t3dIdx(bu, bv);
    if (!t3dIsBld(idx)) continue;
    done = true;
    const bool edge = (idx == 12) || (idx <= 7 && (idx & 1));
    return w == 0 ? (edge ? T3dSt.roofTe : T3dSt.roofT) : T3dSt.wallT;
  }
  return 0;
}

static inline uint16_t t3dBuildingAt(int y, int x, const T3dRow &r, bool &done) {
  done = false;
  if (!T3dSt.ext) return 0;
  const int dx = x - CX;
  for (int t = 0; t < (T3D_QUALITY >= 2 ? 2 : 1); t++) {
    const bool tallTier = (t == 0);
    for (int w = 0; w < 2 && !done; w++) {
      const int h = tallTier ? r.hTall : r.hLow;
      const int j = (w == 0) ? h : (h >> 1);
      if (j < 1) continue;
      const int yb = y + j;
      if (yb >= LCD_HEIGHT) continue;
      const T3dRow &rb = t3dRows[yb];
      if (!rb.ok) continue;
      const int bu = (rb.U0 + dx * rb.DU) >> 16, bv = (rb.V0 + dx * rb.DV) >> 16;
      const uint8_t idx = t3dIdx(bu, bv);
      if (idx < 4 || idx > 7) continue;
      if (T3D_QUALITY >= 2 && t3dTall(bu, bv) != tallTier) continue;   // 这座楼不是这一档
      const bool edge = idx & 1;
      done = true;
      if (w == 0) return tallTier ? (edge ? T3dSt.roofTe : T3dSt.roofT) : (edge ? T3dSt.roofLe : T3dSt.roofL);
      return tallTier ? T3dSt.wallT : T3dSt.wallL;
    }
  }
  return 0;
}

// musicA.138 提帧（视觉基本不变）：
//  ① 楼块颜色按 2×2 屏幕块共用一次探测（原来每像素 2 次 t3dIdx → 每 4 像素 2 次，-75%）；
//     楼块脚印来自 16×16 位图块，近处一个屏幕像素 < 1 位图像素，边缘差 ≤1px，远处由雾色遮盖。
//  ② 整行只遍历一次：圆外直接写 T3D_FILL，圆内写地图色，省掉 MapFrame 的第二次 466² fillScreen。
//  ③ fog 取极值时跳过 blendF。
// 两个核心各有自己的栈上缓存，不共享状态。
static inline void t3dFillRow32(uint16_t *dst, int x0, int x1, uint16_t col) {
  if (x0 >= x1) return;
  if (x0 & 1) { dst[x0++] = col; if (x0 >= x1) return; }
  uint32_t c32 = ((uint32_t)col << 16) | col;
  uint32_t *p = (uint32_t *)(dst + x0);
  int pairs = (x1 - x0) >> 1;
  while (pairs >= 4) { p[0] = c32; p[1] = c32; p[2] = c32; p[3] = c32; p += 4; pairs -= 4; }
  while (pairs--) *p++ = c32;
  if ((x1 - x0) & 1) dst[x1 - 1] = col;
}

void __attribute__((optimize("O3"))) rasterRows3D(int y0, int y1, int step) {
  (void)step;
  const uint32_t t3dT0 = micros();                      // musicA.143：计时（y0 == 0 是主核心那一半）
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const bool ext = T3dSt.ext;
  const bool dn = isGlassStyle();                 // musicA.150：样式16 铺满到 DN_MAP_R，越界补边
  const CircleRowBounds<LCD_WIDTH,LCD_HEIGHT> &rows = dn ? dnCircleRows : mapCircleRows;
  uint16_t bcol[(LCD_WIDTH >> 1) + 2];
  uint8_t  bdone[(LCD_WIDTH >> 1) + 2];
  uint16_t lineBuf[LCD_WIDTH];                    // musicA.231：内部 SRAM 行缓冲，整行画完一次 burst 写 PSRAM
  for (int y = y0; y < y1; y += 2) {
    // 本组两行的圆内公共 x 范围 + 取样基准行（只用其中一行算楼块颜色）
    int xaLo = LCD_WIDTH, xbHi = -1, baseY = -1;
    for (int k = 0; k < 2; k++) {
      const int yy = y + k;
      if (yy < 0 || yy >= LCD_HEIGHT) continue;
      if (rows.left[yy] > rows.right[yy]) continue;
      if (baseY < 0) baseY = yy;
      if (rows.left[yy] < xaLo) xaLo = rows.left[yy];
      if (rows.right[yy] > xbHi) xbHi = rows.right[yy];
    }
    if (ext && xaLo <= xbHi) {
      const bool baseOK = baseY >= 0 && t3dRows[baseY].ok;
      // musicA.177: 2px probe keeps outlines crisp; rows resolved once per group.
      const T3dRow *rTH = nullptr, *rTQ = nullptr, *rLH = nullptr, *rLQ = nullptr;
      const bool g2 = T3dSt.glass2Tier;
      if (baseOK) {
        const T3dRow &br = t3dRows[baseY];
        const int yh = baseY + br.hTall, yq = baseY + (br.hTall >> 1);
        if (yh >= 0 && yh < LCD_HEIGHT && t3dRows[yh].ok) rTH = &t3dRows[yh];
        if (yq >= 0 && yq < LCD_HEIGHT && t3dRows[yq].ok) rTQ = &t3dRows[yq];
        if (g2) {
          const int ylh = baseY + br.hLow, ylq = baseY + (br.hLow >> 1);
          if (ylh >= 0 && ylh < LCD_HEIGHT && t3dRows[ylh].ok) rLH = &t3dRows[ylh];
          if (ylq >= 0 && ylq < LCD_HEIGHT && t3dRows[ylq].ok) rLQ = &t3dRows[ylq];
        }
      }
      for (int x = xaLo & ~1; x <= xbHi; x += 2) {
        bool d = false;
        const uint16_t bc = baseOK
          ? (g2 ? t3dBuildingAtGlass(x, rTH, rTQ, rLH, rLQ, d) : t3dBuildingAtFast(x, rTH, rTQ, d))
          : 0;
        bcol[x >> 1] = bc;
        bdone[x >> 1] = (baseOK && d) ? 1 : 0;
      }
    }
    for (int k = 0; k < 2; k++) {
      const int yy = y + k;
      if (yy < 0 || yy >= LCD_HEIGHT) continue;
      uint16_t *row = fb + yy * LCD_WIDTH;
      const int xa = rows.left[yy], xb = rows.right[yy];
      if (xa > xb) {                                       // 圆外行：32位成对填背景
        t3dFillRow32(row, 0, LCD_WIDTH, T3D_FILL);
        continue;
      }
      t3dFillRow32(row, 0, xa, T3D_FILL);
      t3dFillRow32(row, xb + 1, LCD_WIDTH, T3D_FILL);
      const T3dRow &r = t3dRows[yy];
      if (!r.ok) { t3dFillRow32(row, xa, xb + 1, T3dSt.haze); continue; }
      int32_t U = r.U0 + (xa - CX) * r.DU, V = r.V0 + (xa - CX) * r.DV;
      const uint16_t rfog = r.fog;
      int lastUi = INT32_MIN, lastVi = INT32_MIN;
      uint16_t lastCol = 0;
      for (int x = xa; x <= xb; x++, U += r.DU, V += r.DV) {
        uint16_t color;
        if (ext && bdone[x >> 1]) {
          color = bcol[x >> 1];
        } else {
          const int ui = U >> 16, vi = V >> 16;
          if (!ext && ui == lastUi && vi == lastVi) {
            color = lastCol;
          } else {
            const uint8_t idx = t3dIdx(ui, vi);
            if (idx == 0xFF) {
              color = t3dOutColor(ui, vi, pal, T3dSt.haze);
            } else if (ext && t3dIsBld(idx)) {
              color = T3dSt.glass2Tier ? T3dSt.wallShdL : ((T3D_QUALITY >= 2 && !t3dTall(ui, vi)) ? T3dSt.wallL : T3dSt.wallT);
            } else {
              color = pal[idx];
            }
            if (!ext) { lastUi = ui; lastVi = vi; lastCol = color; }
          }
        }
        if (rfog >= 6) color = (rfog >= 256) ? T3dSt.haze : blendF(color, T3dSt.haze, rfog);
        lineBuf[x] = color;
      }
      memcpy(row + xa, lineBuf + xa, (size_t)(xb - xa + 1) * 2);
    }
  }
  { const uint32_t dt = micros() - t3dT0; if (y0 == 0) t3dTMain = dt; else t3dTHelp = dt; }
}

// musicA.227 样式19「立体城市3D」：双核高速 3D 透视地面 + 天际渐变 + 动态 1px 路缘与 45° 斜路柔化（3D 楼块由 Bld3D.h 矢量棱柱绘制）
static inline uint16_t prismHalf(uint16_t a, uint16_t b) {
  const uint32_t lo = ((uint32_t)(a & 0xF81F) + (uint32_t)(b & 0xF81F)) >> 1;
  const uint32_t hi = ((uint32_t)(a & 0x07E0) + (uint32_t)(b & 0x07E0)) >> 1;
  return (uint16_t)((lo & 0xF81F) | (hi & 0x07E0));
}

void __attribute__((optimize("O3"))) prismRows3D(int y0, int y1, int step) {
  (void)step;
  const uint32_t t0 = micros();
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const uint16_t haze = T3dSt.haze;
  const uint16_t skyTop = T3dSt.skyTop;
  const uint16_t roadCas = pal[8];
  const bool wantCasing = !rasterCarriesBuildings && !rasHasPal;
  const bool wantBevel = (RM.sc >= 0.72f) && !rasHasPal;
  uint16_t lineBuf[LCD_WIDTH];   // musicA.231：内部 SRAM 行缓冲，零 PSRAM 单像素写停顿
  for (int y = y0; y < y1; y++) {
    uint16_t *row = fb + y * LCD_WIDTH;
    const int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    if (xa > xb) {
      t3dFillRow32(row, 0, LCD_WIDTH, T3D_FILL);
      continue;
    }
    t3dFillRow32(row, 0, xa, T3D_FILL);
    t3dFillRow32(row, xb + 1, LCD_WIDTH, T3D_FILL);
    const T3dRow &r = t3dRows[y];
    if (!r.ok) {
      int tSky = (104 - y) * 256 / 90;
      if (tSky < 0) tSky = 0; else if (tSky > 256) tSky = 256;
      const uint16_t skyCol = (tSky == 0) ? haze : ((tSky >= 256) ? skyTop : blendF(haze, skyTop, (uint32_t)tSky));
      t3dFillRow32(row, xa, xb + 1, skyCol);
      continue;
    }
    int32_t U = r.U0 + (xa - CX) * r.DU, V = r.V0 + (xa - CX) * r.DV;
    const uint16_t rfog = r.fog;
    // musicA.231：远景行（y < 220）已被透视与雾化压缩，关闭逐像素邻域路缘/斜边查表砍掉 ~65% PSRAM 随机读
    const bool nearDetail = (y >= 220) && (rfog < 40);
    const bool dynCasing = nearDetail && wantCasing;
    const bool bevelRoads = nearDetail && wantBevel;
    int lastUi = INT32_MIN, lastVi = INT32_MIN;
    uint16_t lastCol = 0;
    uint8_t lastIdx = 0;
    bool lastCased = false;
    for (int x = xa; x <= xb; x++, U += r.DU, V += r.DV) {
      const int ui = U >> 16, vi = V >> 16;
      uint16_t color;
      uint8_t idx;
      bool cased;
      if (ui == lastUi && vi == lastVi) {
        color = lastCol;
        idx = lastIdx;
        cased = lastCased;
      } else {
        idx = t3dIdx(ui, vi);
        cased = false;
        if (idx == 0xFF) {
          color = t3dOutColor(ui, vi, pal, haze);
        } else {
          color = pal[idx];
          if (dynCasing && idx == 0) {
            // 2 邻域方向路缘线（右/下 1px），相比 4 邻域减少 50% PSRAM 查表且保留清晰道路边界
            if (t3dIdx(ui + 1, vi) == 1 || t3dIdx(ui, vi + 1) == 1) {
              color = roadCas;
              cased = true;
            }
          }
        }
        lastUi = ui; lastVi = vi; lastCol = color; lastIdx = idx; lastCased = cased;
      }
      if (bevelRoads && !cased && idx != 0xFF) {
        const int fu = (U >> 8) & 255, fv = (V >> 8) & 255;
        const int sx = (fu >= 128) ? 1 : -1;
        const int sy = (fv >= 128) ? 1 : -1;
        const int dxq = (fu >= 128) ? (255 - fu) : fu;
        const int dyq = (fv >= 128) ? (255 - fv) : fv;
        const int qsum = dxq + dyq;
        if (qsum < 156) {
          const uint8_t cH = t3dIdx(ui + sx, vi);
          if (cH != idx && cH < 16) {
            const uint8_t cV = t3dIdx(ui, vi + sy);
            if (cV == cH) {
              color = (qsum < 112) ? pal[cH] : prismHalf(color, pal[cH]);
            }
          }
        }
      }
      if (rfog >= 6) color = (rfog >= 256) ? haze : blendF(color, haze, rfog);
      lineBuf[x] = color;
    }
    memcpy(row + xa, lineBuf + xa, (size_t)(xb - xa + 1) * 2);
  }
  { const uint32_t dt = micros() - t0; if (y0 == 0) t3dTMain = dt; else t3dTHelp = dt; }
}

// musicA.247：样式19「立体城市3D」& 海外样式18「晨昏双景」纯矢量地面双核底色（天际渐变 + 远景薄雾 + 地面底色，~2ms）
void __attribute__((optimize("O3"))) prismVectorSkyGroundRows(int y0, int y1, int step) {
  (void)step;
  uint16_t *fb = RM.fb;
  const uint16_t ground = RM.pal[0];
  const uint16_t haze = T3dSt.haze;
  const uint16_t skyTop = T3dSt.skyTop;
  for (int y = y0; y < y1; y++) {
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    if (xa > xb) {
      t3dFillRow32(row, 0, LCD_WIDTH, T3D_FILL);
      continue;
    }
    t3dFillRow32(row, 0, xa, T3D_FILL);
    t3dFillRow32(row, xb + 1, LCD_WIDTH, T3D_FILL);
    const T3dRow &r = t3dRows[y];
    uint16_t col;
    if (!r.ok) {
      int tSky = (104 - y) * 256 / 90;
      if (tSky < 0) tSky = 0; else if (tSky > 256) tSky = 256;
      col = (tSky == 0) ? haze : ((tSky >= 256) ? skyTop : blendF(haze, skyTop, (uint32_t)tSky));
    } else if (r.fog >= 6) {
      col = (r.fog >= 256) ? haze : blendF(ground, haze, r.fog);
    } else {
      col = ground;
    }
    t3dFillRow32(row, xa, xb + 1, col);
  }
}
