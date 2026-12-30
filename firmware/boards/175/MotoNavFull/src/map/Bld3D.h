#pragma once
// musicA.227：样式19「立体城市3D」专用矢量多边形 3D 棱柱渲染引擎（B3D1）。
// - 彻底摒弃逐像素 PSRAM 垂直射线步进（解决海外密楼区低帧率与体素锯齿墙问题），也不依赖 M04 小视口截图；
// - 手机端提取独立建筑脚印并矢量化为旋转矩形（OBB）与简化多边形轮廓（4..14 顶点 + 真实比例楼高），经 bulk type 1（"B3D1"）下发；
// - 若新瓦片的 B3D1 尚未到达而栅格自带楼块脚印，自动一次性从栅格提取轻量包围盒棱柱兜底，零空窗等待；
// - 渲染采用远→近画家算法排序 + 屏幕空间朝向背面剔除 + 连续法线定向光照墙面 + 1px 屋顶/棱线描边，单帧 ~3-5ms。

#define BLD3D_MAX_BLDS   800
#define BLD3D_MAX_VERTS  7200
#define BLD3D_DRAW_CAP   140
#define BLD3D_MAX_NV     18

bool bld3dTurning = false;   // musicA.231：MapFrame 在快转弯（|dh|>6°）时置 true，动态收紧楼数与远景描边保丝滑高帧率

struct Bld3DRec {
  int16_t cxQ, cyQ;     // 中心坐标（相对 ox,oy，单位 0.25m）
  uint16_t radQ;        // 包围半径（单位 0.25m）
  uint16_t vOff;        // 顶点池起始下标
  uint8_t hM;           // 楼高（米）
  uint8_t nv;           // 顶点数（3..16）
};

struct Bld3DSet {
  Bld3DRec *recs = nullptr;
  int16_t *verts = nullptr;   // (xQ, yQ) 成对存储，相对 (ox, oy)，单位 0.25m
  int count = 0;
  int vCount = 0;
  int frame = -1;
  int32_t ox = 0, oy = 0;     // 原点（米）
  int32_t minX = 0, minY = 0, maxX = 0, maxY = 0;
  uint32_t rasTag = 0;
  bool valid = false;
  bool fromRaster = false;
};

static Bld3DSet bld3dCur;
static Bld3DSet bld3dPrev;

static bool bld3dEnsureAlloc(Bld3DSet &s) {
  if (!s.recs) s.recs = (Bld3DRec *)ps_malloc(sizeof(Bld3DRec) * BLD3D_MAX_BLDS);
  if (!s.verts) s.verts = (int16_t *)ps_malloc(sizeof(int16_t) * 2 * BLD3D_MAX_VERTS);
  return s.recs != nullptr && s.verts != nullptr;
}

static void bld3dSwapSets(Bld3DSet &a, Bld3DSet &b) {
  Bld3DSet tmp = a;
  a = b;
  b = tmp;
}

void bld3dClear() {
  bld3dCur.valid = false; bld3dCur.count = 0; bld3dCur.vCount = 0; bld3dCur.fromRaster = false;
  bld3dPrev.valid = false; bld3dPrev.count = 0; bld3dPrev.vCount = 0; bld3dPrev.fromRaster = false;
}

// 解析手机下发的 'B''3''D''1' 矢量 3D 建筑包（走 bulk type 1）
// 格式：'B''3''D''1'(4) + frame(u16) + ox(i32,m) + oy(i32,m) + count(u16)
//       每栋：heightM(u8) + nv(u8) + nv * (dxQ(i16), dyQ(i16)) [0.25m 单位]
bool parseBld3D(const uint8_t *p, uint32_t len) {
  if (len < 16 || p[0] != 'B' || p[1] != '3' || p[2] != 'D' || p[3] != '1') return false;
  if (!bld3dEnsureAlloc(bld3dCur) || !bld3dEnsureAlloc(bld3dPrev)) return false;

  const int frame = rdu16(p + 4);
  const int32_t ox = rd32(p + 6);
  const int32_t oy = rd32(p + 10);
  const int nIn = rdu16(p + 14);

  // 保留上一块真实 B3D1 用于换块重叠过渡
  if (bld3dCur.valid && !bld3dCur.fromRaster && bld3dCur.frame == frame &&
      (bld3dCur.ox != ox || bld3dCur.oy != oy)) {
    bld3dSwapSets(bld3dCur, bld3dPrev);
  } else if (bld3dPrev.frame != frame) {
    bld3dPrev.valid = false;
  }

  bld3dCur.valid = false;
  bld3dCur.count = 0;
  bld3dCur.vCount = 0;
  uint32_t pos = 16;
  int32_t gMinX = INT32_MAX, gMinY = INT32_MAX, gMaxX = INT32_MIN, gMaxY = INT32_MIN;

  for (int i = 0; i < nIn && bld3dCur.count < BLD3D_MAX_BLDS; i++) {
    if (pos + 2 > len) break;
    uint8_t hM = p[pos];
    uint8_t nv = p[pos + 1];
    pos += 2;
    if (nv < 3 || nv > 16 || pos + (uint32_t)nv * 4 > len) break;
    if (bld3dCur.vCount + nv > BLD3D_MAX_VERTS) break;

    const uint16_t vOff = (uint16_t)bld3dCur.vCount;
    int32_t sx = 0, sy = 0;
    int16_t bx0 = 32767, by0 = 32767, bx1 = -32768, by1 = -32768;
    for (int k = 0; k < nv; k++) {
      int16_t vx = rd16(p + pos + 4 * k);
      int16_t vy = rd16(p + pos + 4 * k + 2);
      bld3dCur.verts[2 * (vOff + k)]     = vx;
      bld3dCur.verts[2 * (vOff + k) + 1] = vy;
      sx += vx; sy += vy;
      if (vx < bx0) bx0 = vx;
      if (vx > bx1) bx1 = vx;
      if (vy < by0) by0 = vy;
      if (vy > by1) by1 = vy;
    }
    pos += (uint32_t)nv * 4;
    // 防御超大异常地块（跨度 > 150m = 600 quarter-meters 直接跳过，杜绝巨型蓝板）
    if ((int32_t)bx1 - (int32_t)bx0 > 600 || (int32_t)by1 - (int32_t)by0 > 600) continue;

    const int16_t cxQ = (int16_t)(sx / nv);
    const int16_t cyQ = (int16_t)(sy / nv);
    int32_t maxD2 = 16;
    for (int k = 0; k < nv; k++) {
      int32_t dx = (int32_t)bld3dCur.verts[2 * (vOff + k)] - cxQ;
      int32_t dy = (int32_t)bld3dCur.verts[2 * (vOff + k) + 1] - cyQ;
      int32_t d2 = dx * dx + dy * dy;
      if (d2 > maxD2) maxD2 = d2;
    }
    Bld3DRec &rec = bld3dCur.recs[bld3dCur.count++];
    rec.cxQ = cxQ;
    rec.cyQ = cyQ;
    rec.radQ = (uint16_t)min(600, (int)ceilf(sqrtf((float)maxD2)));
    rec.vOff = vOff;
    rec.hM = hM < 8 ? 8 : (hM > 72 ? 72 : hM);
    rec.nv = nv;
    bld3dCur.vCount += nv;

    int32_t wx0 = ox + (bx0 >> 2), wx1 = ox + (bx1 >> 2);
    int32_t wy0 = oy + (by0 >> 2), wy1 = oy + (by1 >> 2);
    if (wx0 < gMinX) gMinX = wx0;
    if (wx1 > gMaxX) gMaxX = wx1;
    if (wy0 < gMinY) gMinY = wy0;
    if (wy1 > gMaxY) gMaxY = wy1;
  }

  bld3dCur.frame = frame;
  bld3dCur.ox = ox;
  bld3dCur.oy = oy;
  bld3dCur.minX = (bld3dCur.count > 0) ? gMinX : ox - 1200;
  bld3dCur.maxX = (bld3dCur.count > 0) ? gMaxX : ox + 1200;
  bld3dCur.minY = (bld3dCur.count > 0) ? gMinY : oy - 1200;
  bld3dCur.maxY = (bld3dCur.count > 0) ? gMaxY : oy + 1200;
  bld3dCur.fromRaster = false;
  bld3dCur.valid = bld3dCur.count > 0;
  Serial.printf("[B3D] rx frame=%d ox=%ld oy=%ld blds=%d verts=%d len=%u\n",
                frame, (long)ox, (long)oy, bld3dCur.count, bld3dCur.vCount, (unsigned)len);
  return bld3dCur.valid;
}

// 轻量栅格连通域兜底：仅当当前瓦片带楼块标记但手机 B3D1 尚未收齐时一次性提取（<6ms）
static void bld3dFallbackFromRaster() {
  if (!rasterValid || !rasterCarriesBuildings || rasterViceValid || !rasterBuf || rasW < 32 || rasH < 32) return;
  const int32_t rxMid = rasX0 + (int32_t)(rasW * rasMpp * 0.5f);
  const int32_t ryMid = rasY0 - (int32_t)(rasH * rasMpp * 0.5f);
  if (bld3dCur.valid && !bld3dCur.fromRaster && bld3dCur.frame == rasterFrame &&
      abs(bld3dCur.ox - rxMid) < 900 && abs(bld3dCur.oy - ryMid) < 900) {
    return;   // 已有手机下发的高精度矢量 B3D1
  }
  if (bld3dCur.valid && bld3dCur.fromRaster && bld3dCur.rasTag == rasInstallCnt) return;
  if (!bld3dEnsureAlloc(bld3dCur)) return;

  // 按 2×2 降采样网格（600×600 = 45KB 临时标记）快速聚类，避免 1.44M 全图 BFS
  const int gw = rasW >> 1, gh = rasH >> 1;
  const size_t gN = (size_t)gw * (size_t)gh;
  uint8_t *vis = (uint8_t *)ps_malloc(gN);
  uint32_t *que = (uint32_t *)ps_malloc(sizeof(uint32_t) * 4096);
  if (!vis || !que) { if (vis) free(vis); if (que) free(que); return; }
  memset(vis, 0, gN);

  for (int gy = 0; gy < gh; gy++) {
    const int vi = gy << 1;
    const size_t rowOff = (size_t)gy * gw;
    for (int gx = 0; gx < gw; gx++) {
      const uint8_t idx = t3dIdx(gx << 1, vi);
      if (t3dIsBld(idx)) vis[rowOff + gx] = 1;
    }
  }

  bld3dCur.count = 0;
  bld3dCur.vCount = 0;
  const float cellM = rasMpp * 2.0f;   // 4m / grid cell

  for (int gy = 1; gy < gh - 1 && bld3dCur.count < 520; gy++) {
    for (int gx = 1; gx < gw - 1 && bld3dCur.count < 520; gx++) {
      const size_t st = (size_t)gy * gw + gx;
      if (vis[st] != 1) continue;
      int head = 0, tail = 0;
      que[tail++] = (uint32_t)st;
      vis[st] = 2;
      int minX = gx, maxX = gx, minY = gy, maxY = gy, area = 0;
      bool overflow = false;
      while (head < tail) {
        uint32_t cur = que[head++];
        int cy0 = (int)(cur / gw), cx0 = (int)(cur % gw);
        area++;
        if (cx0 < minX) minX = cx0;
        if (cx0 > maxX) maxX = cx0;
        if (cy0 < minY) minY = cy0;
        if (cy0 > maxY) maxY = cy0;
        const int nb[4] = { (int)cur - 1, (int)cur + 1, (int)cur - gw, (int)cur + gw };
        if (cx0 > 0 && vis[nb[0]] == 1)      { vis[nb[0]] = 2; if (tail < 4096) que[tail++] = (uint32_t)nb[0]; else overflow = true; }
        if (cx0 + 1 < gw && vis[nb[1]] == 1) { vis[nb[1]] = 2; if (tail < 4096) que[tail++] = (uint32_t)nb[1]; else overflow = true; }
        if (cy0 > 0 && vis[nb[2]] == 1)      { vis[nb[2]] = 2; if (tail < 4096) que[tail++] = (uint32_t)nb[2]; else overflow = true; }
        if (cy0 + 1 < gh && vis[nb[3]] == 1) { vis[nb[3]] = 2; if (tail < 4096) que[tail++] = (uint32_t)nb[3]; else overflow = true; }
      }
      int bw = maxX - minX + 1, bh = maxY - minY + 1;
      if (overflow || area < 2 || bw > 32 || bh > 32) continue;   // 跳过噪点与 >128m 的异常合并街区
      if (bld3dCur.vCount + 4 > BLD3D_MAX_VERTS) break;

      float wx0 = (rasX0 + minX * cellM) - rxMid;
      float wx1 = (rasX0 + (maxX + 1) * cellM) - rxMid;
      float wy1 = (rasY0 - minY * cellM) - ryMid;
      float wy0 = (rasY0 - (maxY + 1) * cellM) - ryMid;
      int16_t qx0 = (int16_t)lroundf(wx0 * 4.0f), qx1 = (int16_t)lroundf(wx1 * 4.0f);
      int16_t qy0 = (int16_t)lroundf(wy0 * 4.0f), qy1 = (int16_t)lroundf(wy1 * 4.0f);
      uint16_t vOff = (uint16_t)bld3dCur.vCount;
      // 逆时针世界坐标 (East, North)
      bld3dCur.verts[2 * (vOff + 0)] = qx0; bld3dCur.verts[2 * (vOff + 0) + 1] = qy0;
      bld3dCur.verts[2 * (vOff + 1)] = qx1; bld3dCur.verts[2 * (vOff + 1) + 1] = qy0;
      bld3dCur.verts[2 * (vOff + 2)] = qx1; bld3dCur.verts[2 * (vOff + 2) + 1] = qy1;
      bld3dCur.verts[2 * (vOff + 3)] = qx0; bld3dCur.verts[2 * (vOff + 3) + 1] = qy1;
      bld3dCur.vCount += 4;

      uint32_t hsh = (uint32_t)(minX * 73856093u) ^ (uint32_t)(minY * 19349663u);
      uint8_t hM = (uint8_t)(area >= 24 ? (30 + (hsh % 18)) : (15 + (hsh % 14)));
      Bld3DRec &rec = bld3dCur.recs[bld3dCur.count++];
      rec.cxQ = (int16_t)((qx0 + qx1) / 2);
      rec.cyQ = (int16_t)((qy0 + qy1) / 2);
      float dxQ = (float)(qx1 - qx0) * 0.5f, dyQ = (float)(qy1 - qy0) * 0.5f;
      rec.radQ = (uint16_t)ceilf(sqrtf(dxQ * dxQ + dyQ * dyQ));
      rec.vOff = vOff;
      rec.hM = hM;
      rec.nv = 4;
    }
  }
  free(que);
  free(vis);
  bld3dCur.frame = rasterFrame;
  bld3dCur.ox = rxMid;
  bld3dCur.oy = ryMid;
  bld3dCur.minX = rasX0;
  bld3dCur.maxX = rasX0 + (int32_t)(rasW * rasMpp);
  bld3dCur.minY = rasY0 - (int32_t)(rasH * rasMpp);
  bld3dCur.maxY = rasY0;
  bld3dCur.rasTag = rasInstallCnt;
  bld3dCur.fromRaster = true;
  bld3dCur.valid = bld3dCur.count > 0;
}

// musicA.231：32 位双像素对齐高速水平扫描线填充（PSRAM 写入带宽翻倍）
static inline void bld3dFillSpan32(uint16_t *row, int xa, int xb, uint16_t col) {
  if (xa > xb) return;
  if (xa & 1) { row[xa++] = col; if (xa > xb) return; }
  const uint32_t c32 = ((uint32_t)col << 16) | col;
  uint32_t *p32 = (uint32_t *)(row + xa);
  int pairs = (xb - xa + 1) >> 1;
  while (pairs >= 4) { p32[0] = c32; p32[1] = c32; p32[2] = c32; p32[3] = c32; p32 += 4; pairs -= 4; }
  while (pairs--) *p32++ = c32;
  if (((xb - xa + 1) & 1) != 0) row[xb] = col;
}

// musicA.231：垂直侧墙专用梯形光栅器（xL..xR 恒定，中段零交点运算直接 32 位填行，比通用多边形快 4-5×）
static void __attribute__((optimize("O3"))) bld3dFillWallBand(
    uint16_t *fb, int bandY0, int bandY1,
    float xL, float xR, float yTopL, float yTopR, float yBotL, float yBotR, uint16_t col) {
  const float yMinF = fminf(yTopL, yTopR);
  const float yMaxF = fmaxf(yBotL, yBotR);
  const int y0 = max(bandY0, (int)ceilf(yMinF - 0.5f));
  const int y1 = min(bandY1 - 1, (int)floorf(yMaxF - 0.5f));
  if (y0 > y1) return;
  const int ixL = (int)ceilf(xL - 0.5f);
  const int ixR = (int)floorf(xR - 0.5f);
  if (ixL > ixR || ixR < 0 || ixL >= LCD_WIDTH) return;

  const float dyTop = yTopR - yTopL;
  const float dyBot = yBotR - yBotL;
  const bool topSlope = fabsf(dyTop) > 0.25f;
  const bool botSlope = fabsf(dyBot) > 0.25f;
  const float invTop = topSlope ? ((xR - xL) / dyTop) : 0.0f;
  const float invBot = botSlope ? ((xR - xL) / dyBot) : 0.0f;
  const float yTopMax = fmaxf(yTopL, yTopR);
  const float yBotMin = fminf(yBotL, yBotR);

  for (int y = y0; y <= y1; y++) {
    const int cL = dnCircleRows.left[y], cR = dnCircleRows.right[y];
    if (cL > cR) continue;
    const float sy = y + 0.5f;
    int xa = ixL, xb = ixR;
    if (topSlope && sy < yTopMax) {
      if (dyTop > 0.0f) {
        const int rx = (int)floorf(xL + (sy - yTopL) * invTop - 0.5f);
        if (rx < xb) xb = rx;
      } else {
        const int lx = (int)ceilf(xR + (sy - yTopR) * invTop - 0.5f);
        if (lx > xa) xa = lx;
      }
    }
    if (botSlope && sy > yBotMin) {
      if (dyBot > 0.0f) {
        const int lx = (int)ceilf(xL + (sy - yBotL) * invBot - 0.5f);
        if (lx > xa) xa = lx;
      } else {
        const int rx = (int)floorf(xR + (sy - yBotR) * invBot - 0.5f);
        if (rx < xb) xb = rx;
      }
    }
    if (xa < cL) xa = cL;
    if (xb > cR) xb = cR;
    if (xa <= xb) bld3dFillSpan32(fb + y * LCD_WIDTH, xa, xb, col);
  }
}

// musicA.231：分带裁剪多边形屋顶填充（边斜率循环外预计算，零逐行 fdiv + 32 位双像素直写 PSRAM）
static void __attribute__((optimize("O3"))) bld3dFillPolyBand(
    uint16_t *fb, int bandY0, int bandY1, const float *xs, const float *ys, int n, uint16_t col) {
  if (n < 3) return;
  float ymin = ys[0], ymax = ys[0];
  for (int i = 1; i < n; i++) {
    if (ys[i] < ymin) ymin = ys[i];
    if (ys[i] > ymax) ymax = ys[i];
  }
  const int y0 = max(bandY0, (int)ceilf(ymin - 0.5f));
  const int y1 = min(bandY1 - 1, (int)floorf(ymax - 0.5f));
  if (y0 > y1) return;

  float eYLo[BLD3D_MAX_NV], eYHi[BLD3D_MAX_NV], eX0[BLD3D_MAX_NV], eInv[BLD3D_MAX_NV];
  int ne = 0;
  for (int i = 0, j = n - 1; i < n; j = i++) {
    const float ya = ys[j], yb = ys[i];
    const float dy = yb - ya;
    if (fabsf(dy) < 0.01f) continue;
    if (ya < yb) {
      if (yb <= (float)y0 || ya >= (float)(y1 + 1)) continue;
      eYLo[ne] = ya; eYHi[ne] = yb; eX0[ne] = xs[j]; eInv[ne] = (xs[i] - xs[j]) / dy;
    } else {
      if (ya <= (float)y0 || yb >= (float)(y1 + 1)) continue;
      eYLo[ne] = yb; eYHi[ne] = ya; eX0[ne] = xs[i]; eInv[ne] = (xs[j] - xs[i]) / (-dy);
    }
    ne++;
  }
  if (ne < 2) return;

  float xHit[BLD3D_MAX_NV];
  for (int y = y0; y <= y1; y++) {
    const int cL = dnCircleRows.left[y], cR = dnCircleRows.right[y];
    if (cL > cR) continue;
    const float sy = y + 0.5f;
    int k = 0;
    for (int e = 0; e < ne; e++) {
      if (eYLo[e] <= sy && eYHi[e] > sy) {
        xHit[k++] = eX0[e] + (sy - eYLo[e]) * eInv[e];
      }
    }
    if (k < 2) continue;
    if (k == 2) {
      if (xHit[0] > xHit[1]) { float t = xHit[0]; xHit[0] = xHit[1]; xHit[1] = t; }
    } else {
      for (int a = 1; a < k; a++) {
        float v = xHit[a]; int b = a - 1;
        while (b >= 0 && xHit[b] > v) { xHit[b + 1] = xHit[b]; b--; }
        xHit[b + 1] = v;
      }
    }
    uint16_t *row = fb + y * LCD_WIDTH;
    for (int a = 0; a + 1 < k; a += 2) {
      int xa = max(cL, (int)ceilf(xHit[a] - 0.5f));
      int xb = min(cR, (int)floorf(xHit[a + 1] - 0.5f));
      if (xa <= xb) bld3dFillSpan32(row, xa, xb, col);
    }
  }
}

// musicA.231：带内整数裁剪 1px 建筑棱线（零 fabsf，严格限制在 [bandY0, bandY1) 内保双核无竞态）
static void __attribute__((optimize("O3"))) bld3dLineBand(
    uint16_t *fb, int bandY0, int bandY1, float fx0, float fy0, float fx1, float fy1, uint16_t col) {
  int x0 = (int)lroundf(fx0), y0 = (int)lroundf(fy0);
  int x1 = (int)lroundf(fx1), y1 = (int)lroundf(fy1);
  if ((y0 < bandY0 && y1 < bandY0) || (y0 >= bandY1 && y1 >= bandY1)) return;
  if ((x0 < 0 && x1 < 0) || (x0 >= LCD_WIDTH && x1 >= LCD_WIDTH)) return;
  int dx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1;
  int dy = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1;
  int err = dx + dy, steps = 0;
  const int maxSteps = dx - dy + 2;
  while (steps++ <= maxSteps) {
    if (y0 >= bandY0 && y0 < bandY1) {
      if (x0 >= dnCircleRows.left[y0] && x0 <= dnCircleRows.right[y0]) {
        fb[y0 * LCD_WIDTH + x0] = col;
      }
    }
    if (x0 == x1 && y0 == y1) break;
    int e2 = err << 1;
    if (e2 >= dy) { err += dy; x0 += sx; }
    if (e2 <= dx) { err += dx; y0 += sy; }
  }
}

struct Bld3DVis {
  const Bld3DSet *set;
  uint16_t idx;
  float depth;
};

struct Bld3DProj {
  float px[BLD3D_MAX_NV];
  float py[BLD3D_MAX_NV];
  float ry[BLD3D_MAX_NV];
  int16_t yMin, yMax;
  uint16_t roofCol, edgeCol;
  uint16_t wallCol[BLD3D_MAX_NV];
  uint8_t wallK[BLD3D_MAX_NV];
  uint8_t nv;
  uint8_t nWalls;
  uint8_t flags;   // bit0 = drawRoofEdge, bit1 = drawWallEdge
};

static Bld3DProj *bld3dProjBuf = nullptr;
static int bld3dProjN = 0;
static uint16_t *bld3dBandFb = nullptr;

static void __attribute__((optimize("O3"))) bld3dBandRows(int bandY0, int bandY1, int step) {
  (void)step;
  uint16_t *fb = bld3dBandFb;
  const Bld3DProj *projs = bld3dProjBuf;
  const int nP = bld3dProjN;
  if (!fb || !projs || nP <= 0) return;

  for (int i = 0; i < nP; i++) {
    const Bld3DProj &p = projs[i];
    if (p.yMax < bandY0 || p.yMin >= bandY1) continue;
    const int nv = p.nv;
    const bool wallEdge = (p.flags & 2) != 0;
    for (int w = 0; w < p.nWalls; w++) {
      const int k = p.wallK[w];
      const int kn = (k + 1 == nv) ? 0 : k + 1;
      bld3dFillWallBand(fb, bandY0, bandY1,
                        p.px[kn], p.px[k], p.ry[kn], p.ry[k], p.py[kn], p.py[k], p.wallCol[w]);
      if (wallEdge) {
        const int vx = (int)lroundf(p.px[k]);
        if ((unsigned)vx < (unsigned)LCD_WIDTH) {
          const int vya = max(bandY0, (int)lroundf(p.ry[k]));
          const int vyb = min(bandY1 - 1, (int)lroundf(p.py[k]));
          for (int y = vya; y <= vyb; y++) {
            if (vx >= dnCircleRows.left[y] && vx <= dnCircleRows.right[y]) fb[y * LCD_WIDTH + vx] = p.edgeCol;
          }
        }
      }
    }
    bld3dFillPolyBand(fb, bandY0, bandY1, p.px, p.ry, nv, p.roofCol);
    if (p.flags & 1) {
      for (int k = 0; k < nv; k++) {
        const int kn = (k + 1 == nv) ? 0 : k + 1;
        bld3dLineBand(fb, bandY0, bandY1, p.px[k], p.ry[k], p.px[kn], p.ry[kn], p.edgeCol);
      }
    }
  }
}

static void bld3dCollectSet(const Bld3DSet &s, float cx, float cy, float sc, float cs, float sn,
                            float ryMax, float latBase, int drawCap, const Bld3DSet *excludeBox,
                            Bld3DVis *out, int &nVis) {
  if (!s.valid || s.count <= 0) return;
  for (int i = 0; i < s.count; i++) {
    const Bld3DRec &r = s.recs[i];
    const float wx = (float)s.ox + (float)r.cxQ * 0.25f;
    const float wy = (float)s.oy + (float)r.cyQ * 0.25f;
    if (excludeBox && wx >= excludeBox->minX + 20 && wx <= excludeBox->maxX - 20 &&
        wy >= excludeBox->minY + 20 && wy <= excludeBox->maxY - 20) {
      continue;
    }
    const float rad = (float)r.radQ * 0.25f;
    const float dx = wx - cx, dy = wy - cy;
    const float ry = dx * sn + dy * cs;
    if (ry + rad < -80.0f || ry - rad > ryMax) continue;
    const float rx = dx * cs - dy * sn;
    const float latLim = latBase + fmaxf(0.0f, ry) * 0.92f;
    if (fabsf(rx) - rad > latLim) continue;

    // 远景小碎楼 LOD 剔除：投影直径 < 3.0px 且高度 < 3.4px 的极小远景楼块跳过，保帧率与画面干净
    const float approxK = 240.0f / (240.0f + fmaxf(0.0f, ry * sc));
    if (rad * 2.0f * sc * approxK < 3.0f && r.hM * sc * approxK < 3.4f) continue;

    const float depth = ry + fabsf(rx) * 0.08f;
    if (nVis < drawCap) {
      out[nVis++] = { &s, (uint16_t)i, depth };
    } else {
      int farIdx = 0;
      float farD = out[0].depth;
      for (int m = 1; m < nVis; m++) {
        if (out[m].depth > farD) { farD = out[m].depth; farIdx = m; }
      }
      if (depth < farD) out[farIdx] = { &s, (uint16_t)i, depth };
    }
  }
}

void __attribute__((optimize("O3"))) bld3dDraw(float cx, float cy, float sc, float cs, float sn) {
  const bool mf3d = isMapfc3dMode();
  const bool pr = isPrism3dPipeline();
  const bool gl = isGlassStyle();
  if (!(pr || gl) || !t3dActive) return;
  if (pr) bld3dFallbackFromRaster();

  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  if (!bld3dProjBuf) {
    bld3dProjBuf = (Bld3DProj *)ps_malloc(sizeof(Bld3DProj) * BLD3D_DRAW_CAP);
    if (!bld3dProjBuf) return;
  }

  static Bld3DVis vis[BLD3D_DRAW_CAP];
  int nVis = 0;
  const int drawCap = bld3dTurning ? 96 : 136;
  const float invSc = 1.0f / fmaxf(0.32f, sc);
  const float ryMax = fminf(1220.0f, 545.0f * invSc);
  const float latBase = 248.0f * invSc;

  const bool curOk = bld3dCur.valid && (bld3dCur.frame == posFrame || bld3dCur.frame == rasterFrame || bld3dCur.frame == mapFrame);
  const bool prevOk = bld3dPrev.valid && (bld3dPrev.frame == posFrame || bld3dPrev.frame == rasterFrame || bld3dPrev.frame == mapFrame);
  if (curOk) bld3dCollectSet(bld3dCur, cx, cy, sc, cs, sn, ryMax, latBase, drawCap, nullptr, vis, nVis);
  if (prevOk) bld3dCollectSet(bld3dPrev, cx, cy, sc, cs, sn, ryMax, latBase, drawCap, curOk ? &bld3dCur : nullptr, vis, nVis);
  if (nVis <= 0) return;

  // 按距离从远到近排序（画家算法：近楼严格遮挡远楼）
  for (int i = 1; i < nVis; i++) {
    Bld3DVis key = vis[i];
    int j = i - 1;
    while (j >= 0 && vis[j].depth < key.depth) {
      vis[j + 1] = vis[j];
      j--;
    }
    vis[j + 1] = key;
  }

  uint16_t haze, baseRoof, tallRoof, baseEdge, wLitBase, wMidBase, wShdBase;
  if (mf3d) {
    haze     = nightOn ? MFC3D_N_HAZE     : MFC3D_D_HAZE;
    baseRoof = nightOn ? MFC3D_N_ROOF     : MFC3D_D_ROOF;
    tallRoof = nightOn ? MFC3D_N_ROOF_T   : MFC3D_D_ROOF_T;
    baseEdge = nightOn ? MFC3D_N_ROOF_E   : MFC3D_D_ROOF_E;
    wLitBase = nightOn ? MFC3D_N_WALL_LIT : MFC3D_D_WALL_LIT;
    wMidBase = nightOn ? MFC3D_N_WALL_MID : MFC3D_D_WALL_MID;
    wShdBase = nightOn ? MFC3D_N_WALL_SHD : MFC3D_D_WALL_SHD;
  } else if (pr) {
    haze     = nightOn ? PRISM_N_HAZE     : PRISM_D_HAZE;
    baseRoof = nightOn ? PRISM_N_ROOF     : PRISM_D_ROOF;
    tallRoof = nightOn ? PRISM_N_ROOF_T   : PRISM_D_ROOF_T;
    baseEdge = nightOn ? PRISM_N_ROOF_E   : PRISM_D_ROOF_E;
    wLitBase = nightOn ? PRISM_N_WALL_LIT : PRISM_D_WALL_LIT;
    wMidBase = nightOn ? PRISM_N_WALL_MID : PRISM_D_WALL_MID;
    wShdBase = nightOn ? PRISM_N_WALL_SHD : PRISM_D_WALL_SHD;
  } else if (styleIdx() == ST_VICE_GLASS) {
    haze     = T3dSt.haze;
    baseRoof = nightOn ? 0x41CA : 0xFF7A;
    tallRoof = nightOn ? 0x5A2F : 0xFFDD;
    baseEdge = nightOn ? 0xD35A : 0xC332;
    wLitBase = nightOn ? 0x3968 : 0xF5D5;
    wMidBase = nightOn ? 0x28E6 : 0xDC50;
    wShdBase = nightOn ? 0x1864 : 0x9A8B;
  } else {
    haze     = T3dSt.haze;
    baseRoof = nightOn ? DN_N_ROOF     : 0xF7DF;
    tallRoof = nightOn ? DN_N_ROOF_T   : DN_D_ROOF;
    baseEdge = nightOn ? DN_N_ROOF_E   : DN_D_ROOF_E;
    wLitBase = nightOn ? 0x2A8E        : 0xDEFB;
    wMidBase = nightOn ? DN_N_WALL     : DN_D_WALL;
    wShdBase = nightOn ? DN_N_WALL_SHD : DN_D_WALL_SHD;
  }
  const float yHorizonCut = t3dGroundEdgeY() - 8.0f;
  const float hScale = sc * T3D_VK * t3dDrawnBlend();
  const float ryNear = -0.45f * t3dD() / fmaxf(0.25f, sc);
  const uint16_t edgeFogLim = bld3dTurning ? 120 : 185;
  const float edgeMinH = bld3dTurning ? 5.5f : 3.2f;

  float cxCam[BLD3D_MAX_NV], cyCam[BLD3D_MAX_NV], ks[BLD3D_MAX_NV];
  int nProj = 0;

  // 阶段 1：核 1 统一完成裁剪、投影、法线明暗预计算（使用 LUT 零 logf，约 1.5ms）
  for (int vi = 0; vi < nVis && nProj < BLD3D_DRAW_CAP; vi++) {
    const Bld3DSet &s = *vis[vi].set;
    const Bld3DRec &rec = s.recs[vis[vi].idx];
    const int nvIn = rec.nv;
    const int16_t *vp = s.verts + 2 * rec.vOff;

    int nv = 0;
    float prevX = 0.0f, prevY = 0.0f;
    bool prevIn = false;
    {
      const int kLast = nvIn - 1;
      const float dx = ((float)s.ox + (float)vp[2 * kLast] * 0.25f) - cx;
      const float dy = ((float)s.oy + (float)vp[2 * kLast + 1] * 0.25f) - cy;
      prevX = dx * cs - dy * sn;
      prevY = dx * sn + dy * cs;
      prevIn = prevY >= ryNear;
    }
    for (int k = 0; k < nvIn; k++) {
      const float dx = ((float)s.ox + (float)vp[2 * k] * 0.25f) - cx;
      const float dy = ((float)s.oy + (float)vp[2 * k + 1] * 0.25f) - cy;
      const float curX = dx * cs - dy * sn;
      const float curY = dx * sn + dy * cs;
      const bool curIn = curY >= ryNear;
      if (curIn != prevIn && nv < BLD3D_MAX_NV) {
        const float t = (ryNear - prevY) / (curY - prevY);
        cxCam[nv] = prevX + t * (curX - prevX);
        cyCam[nv] = ryNear;
        nv++;
      }
      if (curIn && nv < BLD3D_MAX_NV) {
        cxCam[nv] = curX;
        cyCam[nv] = curY;
        nv++;
      }
      prevX = curX; prevY = curY; prevIn = curIn;
    }
    if (nv < 3) continue;

    Bld3DProj &out = bld3dProjBuf[nProj];
    float minY = 1e9f, maxY = -1e9f, minX = 1e9f, maxX = -1e9f, ySum = 0.0f;
    for (int k = 0; k < nv; k++) {
      float sx = CX + sc * cxCam[k];
      float sy = MAP_PY - sc * cyCam[k];
      ks[k] = t3dPt(sx, sy);
      out.px[k] = sx; out.py[k] = sy;
      ySum += sy;
      if (sy < minY) minY = sy;
      if (sy > maxY) maxY = sy;
      if (sx < minX) minX = sx;
      if (sx > maxX) maxX = sx;
    }
    if (maxY < yHorizonCut || minY >= (float)LCD_HEIGHT || maxX < 4.0f || minX >= (float)(LCD_WIDTH - 4)) continue;

    float sArea = 0.0f;
    for (int k = 0; k < nv; k++) {
      const int kn = (k + 1 == nv) ? 0 : k + 1;
      sArea += out.px[k] * out.py[kn] - out.px[kn] * out.py[k];
    }
    if (fabsf(sArea) < 1.5f) continue;
    if (sArea < 0.0f) {
      for (int a = 0, b = nv - 1; a < b; a++, b--) {
        float t;
        t = out.px[a]; out.px[a] = out.px[b]; out.px[b] = t;
        t = out.py[a]; out.py[a] = out.py[b]; out.py[b] = t;
        t = ks[a]; ks[a] = ks[b]; ks[b] = t;
      }
    }

    float maxHPx = 0.0f, roofMinY = minY;
    for (int k = 0; k < nv; k++) {
      float hPx = (float)rec.hM * hScale * ks[k];
      if (hPx > 66.0f) hPx = 66.0f;
      if (hPx > maxHPx) maxHPx = hPx;
      float ryk = out.py[k] - hPx;
      out.ry[k] = ryk;
      if (ryk < roofMinY) roofMinY = ryk;
    }

    const int iyMin = max(0, (int)floorf(roofMinY) - 1);
    const int iyMax = min(LCD_HEIGHT - 1, (int)ceilf(maxY) + 1);
    if (iyMin > iyMax) continue;

    const int yc = constrain((int)(ySum / nv), 0, LCD_HEIGHT - 1);
    const uint16_t fogA = t3dRows[yc].ok ? t3dRows[yc].fog : 220;
    uint16_t roofCol = (rec.hM >= 32) ? tallRoof : baseRoof;
    uint16_t edgeCol = baseEdge;
    uint16_t wLit = wLitBase, wMid = wMidBase, wShd = wShdBase;
    if (fogA >= 8) {
      const uint32_t fa = fogA > 245 ? 245 : fogA;
      roofCol = blendF(roofCol, haze, fa);
      edgeCol = blendF(edgeCol, haze, fa);
      wLit = blendF(wLit, haze, fa);
      wMid = blendF(wMid, haze, fa);
      wShd = blendF(wShd, haze, fa);
    }

    int nWalls = 0;
    if (maxHPx >= 1.2f) {
      for (int k = 0; k < nv; k++) {
        const int kn = (k + 1 == nv) ? 0 : k + 1;
        if (out.px[k] > out.px[kn] + 0.35f) out.wallK[nWalls++] = (uint8_t)k;
      }
      for (int a = 1; a < nWalls; a++) {
        uint8_t wk = out.wallK[a];
        float wyMid = out.py[wk] + out.py[(wk + 1 == nv) ? 0 : wk + 1];
        int b = a - 1;
        while (b >= 0) {
          uint8_t wb = out.wallK[b];
          if (out.py[wb] + out.py[(wb + 1 == nv) ? 0 : wb + 1] <= wyMid) break;
          out.wallK[b + 1] = out.wallK[b];
          b--;
        }
        out.wallK[b + 1] = wk;
      }
      for (int w = 0; w < nWalls; w++) {
        const int k = out.wallK[w];
        const int kn = (k + 1 == nv) ? 0 : k + 1;
        const float edx = out.px[k] - out.px[kn];
        const float edy = out.py[k] - out.py[kn];
        // 快速 L1 近似归一化避免小墙面调用 sqrtf
        const float l1 = fabsf(edx) + fabsf(edy);
        uint16_t wCol = wMid;
        if (l1 > 0.3f) {
          const float invL = (l1 > 4.0f) ? (1.0f / sqrtf(edx * edx + edy * edy)) : (1.18f / l1);
          const float dotSun = (edy * 0.80f + edx * 0.42f) * invL;
          if (dotSun >= 0.15f) {
            uint32_t t = (uint32_t)min(256, (int)((dotSun - 0.15f) * 300.0f));
            wCol = blendF(wMid, wLit, t);
          } else {
            uint32_t t = (uint32_t)min(256, (int)((0.15f - dotSun) * 240.0f));
            wCol = blendF(wMid, wShd, t);
          }
        }
        out.wallCol[w] = wCol;
      }
    }

    out.nv = (uint8_t)nv;
    out.nWalls = (uint8_t)nWalls;
    out.yMin = (int16_t)iyMin;
    out.yMax = (int16_t)iyMax;
    out.roofCol = roofCol;
    out.edgeCol = edgeCol;
    uint8_t fl = 0;
    if (maxHPx >= edgeMinH && fogA < edgeFogLim && (maxX - minX) >= 4.5f) fl |= 1;
    if (maxHPx >= 6.5f && fogA < (bld3dTurning ? 100 : 160)) fl |= 2;
    out.flags = fl;
    nProj++;
  }

  if (nProj <= 0) return;

  // 阶段 2：双核按 48 行条带并行光栅化（同一条带内严格按画家算法远→近绘制，零数据竞态）
  bld3dProjN = nProj;
  bld3dBandFb = fb;
  parallelRowsSteal(bld3dBandRows, 0, LCD_HEIGHT, 48);
  bld3dProjN = 0;
}

// musicA.247：样式1「罪恶都市」2D 矢量建筑脚印 + 精致投影 + 锐利轮廓描边（复用 B3D1 多边形，任意旋转缩放无锯齿）
void __attribute__((optimize("O3"))) bld2dDrawFootprints(float cx, float cy, float sc, float cs, float sn) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const bool curOk = bld3dCur.valid && (bld3dCur.frame == posFrame || bld3dCur.frame == mapFrame || bld3dCur.frame == rasterFrame);
  const bool prevOk = bld3dPrev.valid && (bld3dPrev.frame == posFrame || bld3dPrev.frame == mapFrame || bld3dPrev.frame == rasterFrame);
  if (!curOk && !prevOk) return;

  const uint16_t roofLo  = nightOn ? (uint16_t)0x314A : (uint16_t)0xD635;
  const uint16_t roofHi  = nightOn ? (uint16_t)0x398C : (uint16_t)0xCE14;
  const uint16_t shadowC = nightOn ? (uint16_t)0x1064 : (uint16_t)0xBD71;
  const uint16_t edgeC   = nightOn ? (uint16_t)0x7335 : (uint16_t)0x8C30;
  const float viewR = (212.0f + fabsf((float)MAP_PY - (float)CX) + 20.0f) / fmaxf(0.25f, sc);
  int drawn = 0;

  auto drawSet = [&](const Bld3DSet &s, const Bld3DSet *excludeBox) {
    if (!s.valid || s.count <= 0) return;
    float px[BLD3D_MAX_NV], py[BLD3D_MAX_NV], shx[BLD3D_MAX_NV], shy[BLD3D_MAX_NV];
    for (int i = 0; i < s.count && drawn < 160; i++) {
      const Bld3DRec &rec = s.recs[i];
      const float wx = (float)s.ox + (float)rec.cxQ * 0.25f;
      const float wy = (float)s.oy + (float)rec.cyQ * 0.25f;
      if (excludeBox && wx >= excludeBox->minX + 20 && wx <= excludeBox->maxX - 20 &&
          wy >= excludeBox->minY + 20 && wy <= excludeBox->maxY - 20) continue;
      const float rad = (float)rec.radQ * 0.25f;
      const float dcx = wx - cx, dcy = wy - cy;
      if (fabsf(dcx) - rad > viewR || fabsf(dcy) - rad > viewR) continue;
      if (rad * 2.0f * sc < 3.2f) continue;

      const int nv = min((int)rec.nv, BLD3D_MAX_NV);
      if (nv < 3) continue;
      const int16_t *vp = s.verts + 2 * rec.vOff;
      float minX = 1e9f, maxX = -1e9f, minY = 1e9f, maxY = -1e9f;
      for (int k = 0; k < nv; k++) {
        const float dx = ((float)s.ox + (float)vp[2 * k] * 0.25f) - cx;
        const float dy = ((float)s.oy + (float)vp[2 * k + 1] * 0.25f) - cy;
        const float sx = CX + sc * (dx * cs - dy * sn);
        const float sy = MAP_PY - sc * (dx * sn + dy * cs);
        px[k] = sx; py[k] = sy;
        shx[k] = sx + 2.0f; shy[k] = sy + 2.0f;
        if (sx < minX) minX = sx; if (sx > maxX) maxX = sx;
        if (sy < minY) minY = sy; if (sy > maxY) maxY = sy;
      }
      if (maxX < 20.0f || minX > (LCD_WIDTH - 20.0f) || maxY < 20.0f || minY > (LCD_HEIGHT - 20.0f)) continue;
      const int y0 = max(20, (int)floorf(minY) - 1), y1 = min(LCD_HEIGHT - 20, (int)ceilf(maxY) + 3);
      if (y0 >= y1) continue;
      bld3dFillPolyBand(fb, y0, y1, shx, shy, nv, shadowC);
      bld3dFillPolyBand(fb, y0, y1, px, py, nv, rec.hM >= 26 ? roofHi : roofLo);
      for (int k = 0; k < nv; k++) {
        const int kn = (k + 1 == nv) ? 0 : k + 1;
        bld3dLineBand(fb, y0, y1, px[k], py[k], px[kn], py[kn], edgeC);
      }
      drawn++;
    }
  };
  if (prevOk) drawSet(bld3dPrev, curOk ? &bld3dCur : nullptr);
  if (curOk) drawSet(bld3dCur, nullptr);
}
