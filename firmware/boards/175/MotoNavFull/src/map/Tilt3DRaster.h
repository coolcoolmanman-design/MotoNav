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
struct T3dRow { int32_t U0, V0, DU, DV; uint16_t fog; int16_t hTall, hMid, hLow, hReach; uint8_t ok; };
static T3dRow t3dRows[LCD_HEIGHT];
// musicA.226：16×16 位图块「是否含楼块」位掩码（最多 84×84=7056 块 → 224×4=896B 静态内存），
// 仅在瓦片变更时扫描一次，prismRows3D 垂直射线步进遇到无楼块区域直接跳过 PSRAM 读取。
static uint32_t prismBlkBld[224];
static uint32_t prismBlkTag = 0xFFFFFFFFu;
static bool prismBlkCarry = false;
static int prismBlkCount = 0;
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

// 屏幕行 → 位图采样起点/步长；同时准备本帧的颜色。必须在 RM.pal 填好之后调用。
static void t3dPrepare(float cx, float cy, float sc, float cs, float sn, bool buildings) {
  const bool dn = isGlassStyle();
  const bool pr = isPrismStyle();
  const bool fullCircle = dn || pr;
  t3dSyncBg();
#if T3D_OWN_PALETTE
  if (pr) {
    // musicA.226 样式19「立体城市3D」：昼蓝紫立体楼 + 暖白主干道 + 鲜薄荷绿地；夜深海军蓝 + 皇家蓝楼 + 钢蓝路
    if (!rasHasPal) {
      RM.pal[0] = nightOn ? PRISM_N_GROUND : PRISM_D_GROUND;
      RM.pal[1] = nightOn ? PRISM_N_ROAD   : PRISM_D_ROAD;
      RM.pal[2] = nightOn ? PRISM_N_PARK   : PRISM_D_PARK;
      RM.pal[3] = nightOn ? PRISM_N_WATER  : PRISM_D_WATER;
      RM.pal[4] = RM.pal[6] = nightOn ? PRISM_N_ROOF   : PRISM_D_ROOF;
      RM.pal[5] = RM.pal[7] = nightOn ? PRISM_N_ROOF_E : PRISM_D_ROOF_E;
      RM.pal[8]  = nightOn ? PRISM_N_ROAD_CAS : PRISM_D_ROAD_CAS;
      RM.pal[9]  = nightOn ? PRISM_N_ROAD_ART : PRISM_D_ROAD_ART;
      RM.pal[10] = nightOn ? PRISM_N_SHADOW   : PRISM_D_SHADOW;
      RM.pal[11] = nightOn ? PRISM_N_ROOF_T   : PRISM_D_ROOF_T;
      RM.pal[12] = nightOn ? PRISM_N_ROOF_E   : PRISM_D_ROOF_E;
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
  const uint16_t roof = pr ? (nightOn ? PRISM_N_ROOF : PRISM_D_ROOF)
                           : (dn ? (nightOn ? DN_N_ROOF : DN_D_ROOF)
                                 : (nightOn ? T3D_N_ROOF : T3D_D_ROOF));
  const uint16_t wall = pr ? (nightOn ? PRISM_N_WALL_MID : PRISM_D_WALL_MID)
                           : (dn ? (nightOn ? DN_N_WALL : DN_D_WALL)
                                 : (nightOn ? T3D_N_WALL : T3D_D_WALL));
  const uint16_t roofE = pr ? (nightOn ? PRISM_N_ROOF_E : PRISM_D_ROOF_E)
                            : (dn ? (nightOn ? DN_N_ROOF_E : DN_D_ROOF_E)
                                  : (nightOn ? T3D_N_ROOF_E : T3D_D_ROOF_E));
  // musicA.136：画质固定「均衡」密楼（对齐 musicA.134）；不再按 TQ 关掉挤出 / 远场清零
  // musicA.139：等红灯平视化时楼块随倾斜系数压平；blend<0.15 直接关楼块探测（省性能且视觉已平）
  const float blend = t3dDrawnBlend();
  T3dSt.ext = buildings && T3D_QUALITY > 0 && !rasHasPal && blend >= 0.15f;
  T3dSt.glass2Tier = (styleIdx() == ST_DAYNIGHT_GLASS);
  T3dSt.prism3d = pr;
  T3dSt.haze   = pr ? (nightOn ? PRISM_N_HAZE : PRISM_D_HAZE) : RM.pal[0];
  T3dSt.skyTop = pr ? (nightOn ? PRISM_N_SKY  : PRISM_D_SKY)  : T3dSt.haze;
  T3dSt.roofL = roof;                                     // 矮楼：屋顶 = 基础色
  T3dSt.roofT = pr ? (nightOn ? PRISM_N_ROOF_T : PRISM_D_ROOF_T)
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
  if (pr && T3dSt.ext && rasterBuf && (prismBlkTag != rasInstallCnt || prismBlkCarry != rasterCarriesBuildings)) {
    memset(prismBlkBld, 0, sizeof(prismBlkBld));
    const int bh = (rasH + 15) >> 4;
    const int nb = min(rasBW * bh, (int)(sizeof(prismBlkBld) * 8));
    prismBlkCount = nb;
    for (int blk = 0; blk < nb; blk++) {
      const uint8_t *bp = rasterBuf + (size_t)blk * 128;
      for (int bi = 0; bi < 128; bi++) {
        const uint8_t v = bp[bi];
        const uint8_t c0 = v & 15, c1 = v >> 4;
        if ((c0 >= 4 && c0 <= 7) || c0 == 11 || c0 == 12 ||
            (c1 >= 4 && c1 <= 7) || c1 == 11 || c1 == 12) {
          prismBlkBld[blk >> 5] |= (1u << (blk & 31));
          break;
        }
      }
    }
    prismBlkTag = rasInstallCnt;
    prismBlkCarry = rasterCarriesBuildings;
  }
  const float inv = 1.0f / sc, mpp = rasMpp;
  const float span = t3dSpan();                         // musicA.139：随倾斜系数（停车→∞ 退化平面）
  const float py = t3dPy();
  for (int y = 0; y < LCD_HEIGHT; y++) {
    T3dRow &r = t3dRows[y];
    r.hReach = 0;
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
  if (pr && T3dSt.ext) {
    // 预计算每行能被下方楼块触及的最大垂直跨度，支持高层天际线自然探入地平线天空带
    for (int yb = 1; yb < LCD_HEIGHT; yb++) {
      if (!t3dRows[yb].ok || t3dRows[yb].hTall <= 0) continue;
      int yTop = yb - t3dRows[yb].hTall;
      if (yTop < 0) yTop = 0;
      for (int y = yTop; y < yb; y++) {
        int16_t j = (int16_t)(yb - y);
        if (j > t3dRows[y].hReach) t3dRows[y].hReach = j;
      }
    }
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
        w[y] = (t3dRows[y].ok || t3dRows[y].hReach > 0) ? wd * (T3dSt.ext ? 2.2f : 1.0f) : 0.1f * wd;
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
static inline uint8_t t3dIdxClamped(int ui, int vi, bool dn = false) {  // musicA.150/152：越界补边
  int bu = ui < 0 ? 0 : (ui >= (int)rasW ? (int)rasW - 1 : ui);
  int bv = vi < 0 ? 0 : (vi >= (int)rasH ? (int)rasH - 1 : vi);
  int d = 0;
  if (ui < 0) d = -ui; else if (ui >= (int)rasW) d = ui - (int)rasW + 1;
  if (vi < 0) d = max(d, -vi); else if (vi >= (int)rasH) d = max(d, vi - (int)rasH + 1);
  const uint8_t idx = t3dIdx(bu, bv);
  // musicA.152：样式16 补边距离 48→320 位图像素（640m），边界楼块回地面色而不是整块雾色。
  if (idx > 3 && idx != 8 && idx != 9) return dn ? 0 : 0xFF;
  if (d >= (dn ? 320 : 48)) return 0xFF;
  return idx;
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
void __attribute__((optimize("O3"))) rasterRows3D(int y0, int y1, int step) {
  (void)step;
  const uint32_t t3dT0 = micros();                      // musicA.143：计时（y0 == 0 是主核心那一半）
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const bool ext = T3dSt.ext;
  const bool dn = isGlassStyle();                 // musicA.150：样式16 铺满到 DN_MAP_R，越界补边
  const float mapR = dn ? DN_MAP_R : 212.0f;
  const CircleRowBounds<LCD_WIDTH,LCD_HEIGHT> &rows = dn ? dnCircleRows : mapCircleRows;
  uint16_t bcol[(LCD_WIDTH >> 1) + 2];
  uint8_t  bdone[(LCD_WIDTH >> 1) + 2];
  for (int y = y0; y < y1; y += 2) {
    // 本组两行的圆内公共 x 范围 + 取样基准行（只用其中一行算楼块颜色）
    int xaLo = LCD_WIDTH, xbHi = -1, baseY = -1;
    for (int k = 0; k < 2; k++) {
      const int yy = y + k;
      if (yy < 0 || yy >= LCD_HEIGHT) continue;
      if (fabsf(yy + 0.5f - CX) >= mapR) continue;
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
      if (fabsf(yy + 0.5f - CX) >= mapR) {                 // 圆外行：整行填背景（替代 fillScreen）
        for (int x = 0; x < LCD_WIDTH; x++) row[x] = T3D_FILL;
        continue;
      }
      const int xa = rows.left[yy], xb = rows.right[yy];
      for (int x = 0; x < xa; x++) row[x] = T3D_FILL;      // 圆外像素：背景，一次写完
      for (int x = xb + 1; x < LCD_WIDTH; x++) row[x] = T3D_FILL;
      const T3dRow &r = t3dRows[yy];
      if (!r.ok) { for (int x = xa; x <= xb; x++) row[x] = T3dSt.haze; continue; }
      int32_t U = r.U0 + (xa - CX) * r.DU, V = r.V0 + (xa - CX) * r.DV;
      for (int x = xa; x <= xb; x++, U += r.DU, V += r.DV) {
        const int ui = U >> 16, vi = V >> 16;
        uint16_t color;
        bool done = false;
        if (ext && bdone[x >> 1]) { color = bcol[x >> 1]; done = true; }
        if (!done) {
          const uint8_t idx = t3dIdx(ui, vi);
          if (idx == 0xFF) {                                               // 越出位图：样式16 取最近边界色向外延伸并渐隐（否则驶出瓦片就整块消失）
            const uint8_t bi = dn ? t3dIdxClamped(ui, vi, true) : 0xFF;
            // musicA.152：样式16 越界只轻微向雾色渐变（32），不再 160 直接糊掉。
            color = bi == 0xFF ? T3dSt.haze : blendF(pal[bi], T3dSt.haze, dn ? 32 : (r.fog ? r.fog : 160));
          }
          else if (ext && t3dIsBld(idx))                                   // 自己就是脚印：底座墙面（带微压暗接地感）
            color = T3dSt.glass2Tier ? T3dSt.wallShdL : ((T3D_QUALITY >= 2 && !t3dTall(ui, vi)) ? T3dSt.wallL : T3dSt.wallT);
          else color = pal[idx];
        }
        if (r.fog) color = (r.fog >= 256) ? T3dSt.haze : blendF(color, T3dSt.haze, r.fog);
        row[x] = color;
      }
    }
  }
  { const uint32_t dt = micros() - t3dT0; if (y0 == 0) t3dTMain = dt; else t3dTHelp = dt; }
}

// musicA.226 样式19「立体城市3D」：实心三档高度垂直棱柱步进 + 三面定向光影 + 天际渐变 + 近景45°斜边柔化
static inline uint16_t prismHalf(uint16_t a, uint16_t b) {
  const uint32_t lo = ((uint32_t)(a & 0xF81F) + (uint32_t)(b & 0xF81F)) >> 1;
  const uint32_t hi = ((uint32_t)(a & 0x07E0) + (uint32_t)(b & 0x07E0)) >> 1;
  return (uint16_t)((lo & 0xF81F) | (hi & 0x07E0));
}

static inline bool prismBlkMayHaveBld(int ui, int vi) {
  if ((uint32_t)ui >= (uint32_t)rasW || (uint32_t)vi >= (uint32_t)rasH) return false;
  const int blk = (vi >> 4) * rasBW + (ui >> 4);
  if ((uint32_t)blk >= (uint32_t)prismBlkCount) return false;
  return (prismBlkBld[blk >> 5] & (1u << (blk & 31))) != 0;
}

static inline int prismHeightAt(uint8_t idx, int bu, int bv, const T3dRow &rb) {
  if (idx == 11 || idx == 12) return rb.hTall;
  return t3dTall(bu, bv) ? rb.hMid : rb.hLow;
}

static inline uint16_t prismBuildingAt(int y, int dx, int hReach, bool &done, uint16_t &hitFog) {
  done = false;
  if (hReach <= 0) return 0;
  int jMax = hReach;
  if (y + jMax >= LCD_HEIGHT) jMax = LCD_HEIGHT - 1 - y;
  if (jMax <= 0) return 0;
  const int step = (jMax > 10) ? 2 : 1;
  for (int j = jMax; j >= 1; j -= step) {
    const int yb = y + j;
    const T3dRow &rb = t3dRows[yb];
    if (!rb.ok || rb.hTall < j) continue;
    const int bu = (rb.U0 + dx * rb.DU) >> 16;
    const int bv = (rb.V0 + dx * rb.DV) >> 16;
    if (!prismBlkMayHaveBld(bu, bv)) continue;
    uint8_t idx = t3dIdx(bu, bv);
    if (!t3dIsBld(idx)) continue;
    int hb = prismHeightAt(idx, bu, bv, rb);
    if (j > hb) continue;
    // 步长=2 时向上精修 1px，保证屋顶前缘 1px 锐利不锯齿
    int jj = j, yHit = yb;
    if (step == 2 && jj + 1 <= jMax) {
      const T3dRow &rb1 = t3dRows[y + jj + 1];
      if (rb1.ok && rb1.hTall >= jj + 1) {
        const int u1 = (rb1.U0 + dx * rb1.DU) >> 16;
        const int v1 = (rb1.V0 + dx * rb1.DV) >> 16;
        if (prismBlkMayHaveBld(u1, v1)) {
          const uint8_t idx1 = t3dIdx(u1, v1);
          if (t3dIsBld(idx1)) {
            const int hb1 = prismHeightAt(idx1, u1, v1, rb1);
            if (jj + 1 <= hb1) {
              jj++; yHit = y + jj; idx = idx1; hb = hb1;
            }
          }
        }
      }
    }
    done = true;
    hitFog = t3dRows[yHit].fog;
    const bool tall = (idx == 11 || idx == 12) || (hb >= t3dRows[yHit].hMid && t3dRows[yHit].hMid > t3dRows[yHit].hLow);
    if (jj >= hb - 1) {
      const bool edge = (idx == 12) || (idx <= 7 && (idx & 1));
      return tall ? (edge ? T3dSt.roofTe : T3dSt.roofT) : (edge ? T3dSt.roofLe : T3dSt.roofL);
    }
    // 垂直墙面三面光影：探测左右邻域区分受光左侧墙 / 正面墙 / 背光右侧墙
    const T3dRow &rh = t3dRows[yHit];
    const uint8_t idxL = t3dIdx((rh.U0 + (dx - 2) * rh.DU) >> 16, (rh.V0 + (dx - 2) * rh.DV) >> 16);
    const uint8_t idxR = t3dIdx((rh.U0 + (dx + 2) * rh.DU) >> 16, (rh.V0 + (dx + 2) * rh.DV) >> 16);
    const bool bL = t3dIsBld(idxL), bR = t3dIsBld(idxR);
    uint16_t wcol;
    if (!bL && bR)      wcol = tall ? T3dSt.wallLitT : T3dSt.wallLitL;
    else if (!bR && bL) wcol = tall ? T3dSt.wallShdT : T3dSt.wallShdL;
    else                wcol = tall ? T3dSt.wallMidT : T3dSt.wallMidL;
    if (jj <= 2) wcol = blendF(wcol, C_BLACK, nightOn ? 24 : 30);   // 墙根轻度环境光遮蔽
    return wcol;
  }
  return 0;
}

void __attribute__((optimize("O3"))) prismRows3D(int y0, int y1, int step) {
  (void)step;
  const uint32_t t0 = micros();
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const bool ext = T3dSt.ext;
  const uint16_t haze = T3dSt.haze;
  const uint16_t skyTop = T3dSt.skyTop;
  const bool bevelRoads = (RM.sc >= 0.72f);   // 近景缩放（≤660m）对斜向道路/绿地/水岸做 45° 抗锯齿柔边
  for (int y = y0; y < y1; y++) {
    uint16_t *row = fb + y * LCD_WIDTH;
    if (fabsf(y + 0.5f - CX) >= DN_MAP_R) {
      for (int x = 0; x < LCD_WIDTH; x++) row[x] = T3D_FILL;
      continue;
    }
    const int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    for (int x = 0; x < xa; x++) row[x] = T3D_FILL;
    for (int x = xb + 1; x < LCD_WIDTH; x++) row[x] = T3D_FILL;
    const T3dRow &r = t3dRows[y];
    // 地平线以上：平滑天空渐变，同时允许高层建筑轮廓向上探入天空
    uint16_t skyCol = haze;
    if (!r.ok) {
      int tSky = (104 - y) * 256 / 90;
      if (tSky < 0) tSky = 0; else if (tSky > 256) tSky = 256;
      skyCol = (tSky == 0) ? haze : ((tSky >= 256) ? skyTop : blendF(haze, skyTop, (uint32_t)tSky));
      if (!ext || r.hReach <= 0) {
        for (int x = xa; x <= xb; x++) row[x] = skyCol;
        continue;
      }
      for (int x = xa; x <= xb; x++) {
        bool hit = false; uint16_t hfog = 0;
        uint16_t col = prismBuildingAt(y, x - CX, r.hReach, hit, hfog);
        if (hit) {
          if (hfog >= 6) col = (hfog >= 256) ? haze : blendF(col, haze, hfog);
          row[x] = col;
        } else {
          row[x] = skyCol;
        }
      }
      continue;
    }
    int32_t U = r.U0 + (xa - CX) * r.DU, V = r.V0 + (xa - CX) * r.DV;
    const uint16_t rfog = r.fog;
    const int hReach = ext ? r.hReach : 0;
    for (int x = xa; x <= xb; x++, U += r.DU, V += r.DV) {
      uint16_t color;
      uint16_t fogUse = rfog;
      bool done = false;
      if (hReach > 0) {
        color = prismBuildingAt(y, x - CX, hReach, done, fogUse);
      }
      if (!done) {
        const int ui = U >> 16, vi = V >> 16;
        const uint8_t idx = t3dIdx(ui, vi);
        if (idx == 0xFF) {
          const uint8_t bi = t3dIdxClamped(ui, vi, true);
          color = (bi == 0xFF) ? haze : blendF(pal[bi], haze, 40);
        } else if (ext && t3dIsBld(idx)) {
          color = T3dSt.wallShdL;
        } else {
          color = pal[idx];
          if (bevelRoads) {
            const int fu = (U >> 8) & 255, fv = (V >> 8) & 255;
            const int sx = (fu >= 128) ? 1 : -1;
            const int sy = (fv >= 128) ? 1 : -1;
            const int dxq = (fu >= 128) ? (255 - fu) : fu;
            const int dyq = (fv >= 128) ? (255 - fv) : fv;
            const int qsum = dxq + dyq;
            if (qsum < 156) {
              const uint8_t cH = t3dIdx(ui + sx, vi);
              if (cH != idx && cH < 16 && !t3dIsBld(cH)) {
                const uint8_t cV = t3dIdx(ui, vi + sy);
                if (cV == cH) {
                  color = (qsum < 112) ? pal[cH] : prismHalf(color, pal[cH]);
                }
              }
            }
          }
        }
      }
      if (fogUse >= 6) color = (fogUse >= 256) ? haze : blendF(color, haze, fogUse);
      row[x] = color;
    }
  }
  { const uint32_t dt = micros() - t0; if (y0 == 0) t3dTMain = dt; else t3dTHelp = dt; }
}
