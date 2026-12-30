#pragma once
// 位图地图采样和绘制。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// v5.7 改成按行分给两个核心画（参数放在全局变量里）
struct { float cx, cy, sc, cs, sn; uint16_t pal[16]; uint16_t *fb; bool pix2; int32_t viceGain; int viceRotation; } RM;
#define PIXB 3                                      // v6.1 掌机像素：3×3 个屏幕像素当一个大像素

// ui.4：旧卫星块的调色板要跟当前块一样做夜间压暗，否则补边会明显偏亮。
static inline uint16_t rasBackColor(uint8_t idx) {
  uint16_t c = rasBackPal[idx & 15];
  return (isGlassStyle() && nightOn) ? blendF(c,C_BLACK,210) : ((themeIdx != 0 && nightOn) ? blendF(c,C_BLACK,110) : c);
}

// ui.4：视口越出当前图块时，不再用 pal[0]（卫星图调色板里最暗的一色）涂成一整片黑，
// 而是把最近的边界像素向外延伸，再按越界距离渐隐到主题底色。高速换块 / 新图未到时
// 屏幕上方不再是突兀的深色缺块，而像地图自然淡出。
static inline uint16_t rasterEdgeColor(int ui,int vi) {
  if (!rasterBuf || rasW < 1 || rasH < 1) return C_BLOCK;
  int cx = ui < 0 ? 0 : (ui >= (int)rasW ? (int)rasW - 1 : ui);
  int cy = vi < 0 ? 0 : (vi >= (int)rasH ? (int)rasH - 1 : vi);
  uint32_t k = ((uint32_t)((cy >> 4) * rasBW + (cx >> 4)) << 8) | ((cy & 15) << 4) | (cx & 15);
  uint8_t b = rasterBuf[k >> 1];
  uint8_t idx = (k & 1) ? (b >> 4) : (b & 15);
  uint16_t edge = RM.pal[idx & 15];
  int d = 0;
  if (ui < 0) d = -ui; else if (ui >= (int)rasW) d = ui - (int)rasW + 1;
  if (vi < 0) d = max(d,-vi); else if (vi >= (int)rasH) d = max(d,vi - (int)rasH + 1);
  uint32_t a = d >= 22 ? 0 : (uint32_t)(256 - d * 12);
  return blendF(C_BLOCK,edge,a);
}

void __attribute__((optimize("O3"))) rasterRows(int y0, int y1, int step) {
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  float cx = RM.cx, cy = RM.cy, sc = RM.sc, cs = RM.cs, sn = RM.sn;
  float inv = 1.0f / sc, kpx = inv / rasMpp;
  int32_t DU = (int32_t)(cs * kpx * 65536.0f), DV = (int32_t)(sn * kpx * 65536.0f);
  // ui.4：卫星图也允许用上一块补边（旧块的索引由 rasBackPal 解码，见下）。
  const bool useBack=rasterBackValid && rasterBackHeader.frame==rasterFrame && !rasterViceValid;
  const int backU=useBack ? (int)lroundf((rasX0-rasterBackHeader.x0)/rasMpp) : 0;
  const int backV=useBack ? (int)lroundf((rasterBackHeader.y0-rasY0)/rasMpp) : 0;
  const float R = 212;
  for (int y = y0; y < y1; y += step) {
    float dyc = y + 0.5f - CX;
    if (RM.pix2 && (y % PIXB) && y > y0 && fabsf(dyc) < R - 2) {  // v6.1 掌机像素：每 3 行只算第一行，其余照抄
      int xa = mapCircleRows.left[y], xb = mapCircleRows.right[y];
      memcpy(fb + y * LCD_WIDTH + xa, fb + (y - 1) * LCD_WIDTH + xa, (xb - xa + 1) * 2);
      continue;
    }
    if (fabsf(dyc) >= R) continue;
    int xa = mapCircleRows.left[y], xb = mapCircleRows.right[y];
    if (RM.pix2) xa -= xa % PIXB;                       // 掌机像素：列也按 3 个一组对齐
    float rx = (xa + 0.5f - CX) * inv, ry = (MAP_PY - (y + 0.5f)) * inv;
    float dx = rx * cs + ry * sn, dy = -rx * sn + ry * cs;
    float u = (cx + dx - rasX0) / rasMpp, v = (rasY0 - (cy + dy)) / rasMpp;
    int32_t U = (int32_t)(u * 65536.0f), V = (int32_t)(v * 65536.0f);
    uint16_t *row = fb+y*LCD_WIDTH;
    int xstep = RM.pix2 ? PIXB : 1;
    if (RM.pix2) { DU *= PIXB; DV *= PIXB; }
    for (int x = xa; x <= xb; x += xstep) {
      int32_t ui = U >> 16, vi = V >> 16;
      uint16_t color;
      if ((uint32_t)ui < (uint32_t)rasW && (uint32_t)vi < (uint32_t)rasH) {
        uint32_t k = ((uint32_t)((vi >> 4) * rasBW + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
        uint8_t idx;
        if (rasterViceValid) {
          idx = (rasterVice[k] >> viceBaseShift) & 3;
        } else {
          uint8_t b = rasterBuf[k >> 1];
          idx = (k & 1) ? (b >> 4) : (b & 15);
        }
        color = pal[idx];
      } else {
        uint8_t bidx = 0;
        if (useBack && rasterRead(rasterBackBuf,rasterBackHeader,ui+backU,vi+backV,bidx)) {
          // 旧块是卫星图时用它自己的调色板（含夜间压暗），不能用新块的 16 色。
          color = rasBackHasPal ? rasBackColor(bidx) : pal[bidx];
        } else {
          color = rasterEdgeColor(ui,vi);        // 新旧块都没盖到：边缘延伸 + 渐隐
        }
      }
      row[x] = color;
      for (int k = 1; k < xstep && x + k <= xb; k++) row[x + k] = color;
      U += DU; V += DV;
    }
    if (RM.pix2) { DU /= PIXB; DV /= PIXB; }
  }
}

// musicA.247：卫星图双核 2×2 双线性 RGB565 插值采样，彻底消除旋转/放大时的方块马赛克（4-bit 定点权重零除法）
static inline uint16_t satSampleAt(int ui, int vi, const uint16_t *pal, bool useBack, int backU, int backV) {
  if ((uint32_t)ui < (uint32_t)rasW && (uint32_t)vi < (uint32_t)rasH) {
    const uint32_t k = ((uint32_t)((vi >> 4) * rasBW + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
    const uint8_t b = rasterBuf[k >> 1];
    return pal[(k & 1) ? (b >> 4) : (b & 15)];
  }
  if (useBack) {
    uint8_t bidx = 0;
    if (rasterRead(rasterBackBuf, rasterBackHeader, ui + backU, vi + backV, bidx)) {
      return rasBackHasPal ? rasBackColor(bidx) : pal[bidx & 15];
    }
  }
  return rasterEdgeColor(ui, vi);
}

void __attribute__((optimize("O3"))) rasterSatBilinearRows(int y0, int y1, int step) {
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const float cx = RM.cx, cy = RM.cy, sc = RM.sc, cs = RM.cs, sn = RM.sn;
  const float inv = 1.0f / sc, kpx = inv / rasMpp;
  const int32_t DU = (int32_t)(cs * kpx * 65536.0f), DV = (int32_t)(sn * kpx * 65536.0f);
  const bool useBack = rasterBackValid && rasterBackHeader.frame == rasterFrame && !rasterViceValid && rasterBackBuf != nullptr;
  const int backU = useBack ? (int)lroundf((rasX0 - rasterBackHeader.x0) / rasMpp) : 0;
  const int backV = useBack ? (int)lroundf((rasterBackHeader.y0 - rasY0) / rasMpp) : 0;
  const uint32_t rw1 = (rasW > 1) ? (uint32_t)(rasW - 1) : 0u;
  const uint32_t rh1 = (rasH > 1) ? (uint32_t)(rasH - 1) : 0u;
  const int rbw = rasBW;
  uint16_t line[LCD_WIDTH];

  for (int y = y0; y < y1; y += step) {
    if (fabsf(y + 0.5f - CX) >= 212.0f) continue;
    const int xa = mapCircleRows.left[y], xb = mapCircleRows.right[y];
    if (xa > xb) continue;
    const float rx = (xa + 0.5f - CX) * inv, ry = (MAP_PY - (y + 0.5f)) * inv;
    const float dx = rx * cs + ry * sn, dy = -rx * sn + ry * cs;
    int32_t U = (int32_t)(((cx + dx - rasX0) / rasMpp - 0.5f) * 65536.0f);
    int32_t V = (int32_t)(((rasY0 - (cy + dy)) / rasMpp - 0.5f) * 65536.0f);
    for (int x = xa; x <= xb; x++, U += DU, V += DV) {
      const int32_t ui = U >> 16, vi = V >> 16;
      uint16_t c00, c10, c01, c11;
      if ((uint32_t)ui < rw1 && (uint32_t)vi < rh1) {
        const uint32_t bx0 = (uint32_t)(ui >> 4), by0 = (uint32_t)(vi >> 4);
        const uint32_t lx0 = (uint32_t)(ui & 15), ly0 = (uint32_t)(vi & 15);
        const uint32_t k00 = ((by0 * rbw + bx0) << 8) | (ly0 << 4) | lx0;
        const uint8_t b00 = rasterBuf[k00 >> 1];
        c00 = pal[(k00 & 1) ? (b00 >> 4) : (b00 & 15)];
        const uint32_t ui1 = (uint32_t)(ui + 1), vi1 = (uint32_t)(vi + 1);
        const uint32_t k10 = ((by0 * rbw + (ui1 >> 4)) << 8) | (ly0 << 4) | (ui1 & 15);
        const uint8_t b10 = rasterBuf[k10 >> 1];
        c10 = pal[(k10 & 1) ? (b10 >> 4) : (b10 & 15)];
        const uint32_t by1 = vi1 >> 4, ly1 = vi1 & 15;
        const uint32_t k01 = ((by1 * rbw + bx0) << 8) | (ly1 << 4) | lx0;
        const uint8_t b01 = rasterBuf[k01 >> 1];
        c01 = pal[(k01 & 1) ? (b01 >> 4) : (b01 & 15)];
        const uint32_t k11 = ((by1 * rbw + (ui1 >> 4)) << 8) | (ly1 << 4) | (ui1 & 15);
        const uint8_t b11 = rasterBuf[k11 >> 1];
        c11 = pal[(k11 & 1) ? (b11 >> 4) : (b11 & 15)];
      } else {
        c00 = satSampleAt(ui, vi, pal, useBack, backU, backV);
        c10 = satSampleAt(ui + 1, vi, pal, useBack, backU, backV);
        c01 = satSampleAt(ui, vi + 1, pal, useBack, backU, backV);
        c11 = satSampleAt(ui + 1, vi + 1, pal, useBack, backU, backV);
      }
      if (c00 == c10 && c00 == c01 && c00 == c11) {
        line[x] = c00;
      } else {
        // musicA.248：对称边缘锐化权重 LUT（texel 核心 50% 保持 100% 锐利零糊化，仅像素接缝柔化去马赛克）
        static const uint8_t kSatSharpW[16] = { 0, 0, 0, 0, 2, 4, 6, 8, 8, 10, 12, 14, 16, 16, 16, 16 };
        const uint32_t fx = kSatSharpW[(U >> 12) & 15];
        const uint32_t fy = kSatSharpW[(V >> 12) & 15];
        if ((fx == 0u || fx == 16u) && (fy == 0u || fy == 16u)) {
          line[x] = fy ? (fx ? c11 : c01) : (fx ? c10 : c00);
        } else {
          const uint32_t ix = 16u - fx, iy = 16u - fy;
          const uint32_t w00 = ix * iy, w10 = fx * iy, w01 = ix * fy, w11 = fx * fy;
          const uint32_t r = ((c00 >> 11) * w00 + (c10 >> 11) * w10 + (c01 >> 11) * w01 + (c11 >> 11) * w11 + 128u) >> 8;
          const uint32_t g = (((c00 >> 5) & 63u) * w00 + ((c10 >> 5) & 63u) * w10 + ((c01 >> 5) & 63u) * w01 + ((c11 >> 5) & 63u) * w11 + 128u) >> 8;
          const uint32_t b = ((c00 & 31u) * w00 + (c10 & 31u) * w10 + (c01 & 31u) * w01 + (c11 & 31u) * w11 + 128u) >> 8;
          line[x] = (uint16_t)((r << 11) | (g << 5) | b);
        }
      }
    }
    memcpy(fb + (size_t)y * LCD_WIDTH + xa, line + xa, (size_t)(xb - xa + 1) * 2);
  }
}

static inline uint16_t vicePatchColor(uint16_t cell, int fx, int fy) {
  uint16_t base = RM.pal[(cell >> 14) & 3];
  uint32_t index = cell & 2047;
  if (index >= vicePatchCount || !vicePatchData) return base;
  const uint16_t *q = vicePatchData + index * 4;
  int tx = max(0, min(256, fx + 128)), ty = max(0, min(256, fy + 128));
  uint32_t r = 0, g = 0, b = 0;
  for (int c = 0; c < 4; c++) {
    int shift = c * 4;
    int a = (q[0] >> shift) & 15, e = (q[1] >> shift) & 15;
    int f = (q[2] >> shift) & 15, d = (q[3] >> shift) & 15;
    int top = a * 256 + (e - a) * tx, bottom = f * 256 + (d - f) * tx;
    uint32_t mass = top * (256 - ty) + bottom * ty;
    uint16_t color = RM.pal[c];
    r += (color >> 11) * mass;
    g += ((color >> 5) & 63) * mass;
    b += (color & 31) * mass;
  }
  // 每个顶点的四材质权重之和固定为 15；双线性权重之和固定为 65536。
  return (uint16_t)((((r + 491520) / 983040) << 11) |
      (((g + 491520) / 983040) << 5) | ((b + 491520) / 983040));
}

static inline bool viceReadColor(int x, int y, int fx, int fy, uint16_t &color) {
  if ((uint32_t)x >= (uint32_t)rasW || (uint32_t)y >= (uint32_t)rasH) return false;
  uint32_t k = ((uint32_t)((y >> 4) * rasBW + (x >> 4)) << 8) | ((y & 15) << 4) | (x & 15);
  uint16_t cell = rasterVice[k];
  int pair = (cell >> 11) & 7;
  color = RM.pal[(cell >> 14) & 3];
  if (pair == 7) { color = vicePatchColor(cell, fx, fy); return true; }
  if (pair == 0) return true;
  int direction = cell & 63, offset = (cell >> 6) & 31;
  int distance = viceNX[direction] * fx + viceNY[direction] * fy + viceOffsets[1][offset];
  int index = 128 + (int)((distance * RM.viceGain) >> 16);
  index = max(0, min(256, index));
  int angle = (direction - RM.viceRotation) & 15;
  if (angle > 8) angle = 16 - angle;
  color = viceEdgePal[pair][viceCoverage[angle][index]];
  return true;
}

static inline uint16_t viceJoinColor(uint16_t color, int x, int y, int qx, int qy) {
  // 仅在格子交界的 1/8 源像素带内过渡；内部轮廓保持原来的清晰度。
  int sx = qx < 32 ? -1 : (qx > 224 ? 1 : 0);
  int sy = qy < 32 ? -1 : (qy > 224 ? 1 : 0);
  int wx = sx < 0 ? (32 - qx) * 4 : (sx > 0 ? (qx - 224) * 4 : 0);
  int wy = sy < 0 ? (32 - qy) * 4 : (sy > 0 ? (qy - 224) * 4 : 0);
  int fx = qx - 128, fy = qy - 128;
  uint16_t bx = color, by = color, diagonal = color;
  if (wx && !viceReadColor(x + sx, y, fx - sx * 256, fy, bx)) wx = 0;
  if (wy && !viceReadColor(x, y + sy, fx, fy - sy * 256, by)) wy = 0;
  if (!wx) return wy ? blendF(color, by, wy) : color;
  if (!wy) return blendF(color, bx, wx);
  if (!viceReadColor(x + sx, y + sy, fx - sx * 256, fy - sy * 256, diagonal)) diagonal = by;
  uint32_t weights[4] = {(uint32_t)((256 - wx) * (256 - wy)),
    (uint32_t)(wx * (256 - wy)), (uint32_t)((256 - wx) * wy), (uint32_t)(wx * wy)};
  uint16_t colors[4] = {color, bx, by, diagonal};
  uint32_t r = 0, g = 0, b = 0;
  for (int i = 0; i < 4; i++) {
    r += (colors[i] >> 11) * weights[i];
    g += ((colors[i] >> 5) & 63) * weights[i];
    b += (colors[i] & 31) * weights[i];
  }
  return (uint16_t)((((r + 32768) >> 16) << 11) |
      (((g + 32768) >> 16) << 5) | ((b + 32768) >> 16));
}

void rasterViceRows(int y0, int y1, int step) {
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const uint16_t *cells = rasterVice;
  float inv = 1.0f / RM.sc, kpx = inv / rasMpp;
  int32_t du = (int32_t)(RM.cs * kpx * 65536.0f), dv = (int32_t)(RM.sn * kpx * 65536.0f);
  const int32_t gain = RM.viceGain;
  const int pairShift = rasterViceFine ? 11 : 10;
  const int offsetShift = rasterViceFine ? 6 : 5;
  const int baseShift = viceBaseShift;
  const int32_t *offsets = viceOffsets[rasterViceFine ? 1 : 0];
  const bool fine = rasterViceFine;
  const bool joins = rasterViceVersion == 3;
  const int rotation = RM.viceRotation;
  for (int y = y0; y < y1; y += step) {
    float dyc = y + 0.5f - CX;
    if (fabsf(dyc) >= 212) continue;
    int xa = mapCircleRows.left[y], xb = mapCircleRows.right[y];
    float rx = (xa + 0.5f - CX) * inv, ry = (MAP_PY - (y + 0.5f)) * inv;
    float dx = rx * RM.cs + ry * RM.sn, dy = -rx * RM.sn + ry * RM.cs;
    int32_t u = (int32_t)(((RM.cx + dx - rasX0) / rasMpp) * 65536.0f);
    int32_t v = (int32_t)(((rasY0 - (RM.cy + dy)) / rasMpp) * 65536.0f);
    uint16_t *out = fb + y * LCD_WIDTH;
    for (int x = xa; x <= xb; x++, u += du, v += dv) {
      int ui = u >> 16, vi = v >> 16;
      uint16_t color = pal[0];
      if ((uint32_t)ui < (uint32_t)rasW && (uint32_t)vi < (uint32_t)rasH) {
        uint32_t k = ((uint32_t)((vi >> 4) * rasBW + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
        uint16_t cell = cells[k];
        uint32_t pair = (cell >> pairShift) & 7;
        color = pal[(cell >> baseShift) & 3];
        if (pair > 0 && (pair <= 6 || joins)) {
          int qx = (u >> 8) & 255, qy = (v >> 8) & 255;
          int fx = qx - 128, fy = qy - 128;
          if (pair <= 6) {
            int direction = fine ? (cell & 63) : ((cell & 31) << 1);
            int offset = (cell >> offsetShift) & 31;
            int distance = viceNX[direction] * fx + viceNY[direction] * fy + offsets[offset];
            int index = 128 + (int)((distance * gain) >> 16);
            index = max(0, min(256, index));
            int angle = (direction - rotation) & 15;
            if (angle > 8) angle = 16 - angle;
            color = viceEdgePal[pair][viceCoverage[angle][index]];
          } else {
            color = vicePatchColor(cell, fx, fy);
          }
          if (joins && (qx < 32 || qx > 224 || qy < 32 || qy > 224))
            color = viceJoinColor(color, ui, vi, qx, qy);
        }
      }
      out[x] = color;
    }
  }
}

#include "Tilt3DRaster.h"                  // musicA.134 3D 鸟瞰：位图地面 + 楼块拉伸

// musicA.198/248：样式16「晨昏双景(原昼夜通透)」国内单遍融合鸟瞰渲染（M04 3D 建筑 + 全屏 1200m 2D 底图 + 24px 羽化 + SRAM 行缓冲）
static void __attribute__((optimize("O3"))) mfcRows3DFused(int y0, int y1, int step) {
  const MfcRowCtx &C = mfcCtx;
  uint16_t *fb = C.fb;
  const uint16_t *pal = RM.pal;
  const uint16_t haze = T3dSt.haze;
  const float invSc = 1.0f / C.sc;
  const int W1 = (int)C.W - 1, H1 = (int)C.H - 1;
  const int OW1 = (int)C.OW - 1, OH1 = (int)C.OH - 1;
  uint16_t lineBuf[LCD_WIDTH];
  for (int y = y0; y < y1; y += step) {
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const int xa = dnCircleRows.left[y], xb = dnCircleRows.right[y];
    if (xa > xb) {
      t3dFillRow32(row, 0, LCD_WIDTH, T3D_FILL);
      continue;
    }
    t3dFillRow32(row, 0, xa, T3D_FILL);
    t3dFillRow32(row, xb + 1, LCD_WIDTH, T3D_FILL);

    const T3dRow &r = t3dRows[y];
    if (!r.ok) {
      t3dFillRow32(row, xa, xb + 1, haze);
      continue;
    }

    float s = (C.py - (y + 0.5f)) / C.span;
    if (s < -1.5f) s = -1.5f;
    const float k = 1.0f - s;
    const float uc = t3dCompressU(C.D * s / k);
    const float ry = uc * invSc;
    const float lat = invSc * (C.D + uc) / C.D;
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

    int32_t rU = r.U0 + (xa - CX) * r.DU;
    int32_t rV = r.V0 + (xa - CX) * r.DV;
    const uint16_t fog = r.fog;
    const uint16_t bldExtra = mfcBldFogExtra(s);

    for (int x = xa; x <= xb; x++, u += du, v += dv, ou += odu, ov += odv, rU += r.DU, rV += r.DV) {
      int ui = u >> 16, vi = v >> 16;
      uint16_t color;
      bool isBld = false;
      if ((uint32_t)ui < C.W && (uint32_t)vi < C.H) {
        uint8_t midx = mfcSampleIdx(&mfcCur, ui, vi);
        color = mfcPalCur[midx];
        isBld = bldExtra && mfcIsBld(&mfcCur, midx);
        if (C.hasBg2D) {
          int ex = ui < (W1 - ui) ? ui : (W1 - ui);
          int ey = vi < (H1 - vi) ? vi : (H1 - vi);
          int ed = ex < ey ? ex : ey;
          if (ed < 24) {
            const int rui = rU >> 16, rvi = rV >> 16;
            const uint8_t idx = t3dIdx(rui, rvi);
            uint16_t bg = (idx == 0xFF) ? t3dOutColor(rui, rvi, pal, haze) : pal[idx];
            color = blendF(bg, color, (uint32_t)(ed + 1) * 11);
          }
        }
      } else if (C.hasOld && (uint32_t)(ou >> 16) < C.OW && (uint32_t)(ov >> 16) < C.OH) {
        int oui = ou >> 16, ovi = ov >> 16;
        uint8_t midx = mfcSampleIdx(&mfcOld, oui, ovi);
        color = mfcPalOld[midx];
        isBld = bldExtra && mfcIsBld(&mfcOld, midx);
        if (C.hasBg2D) {
          int ex = oui < (OW1 - oui) ? oui : (OW1 - oui);
          int ey = ovi < (OH1 - ovi) ? ovi : (OH1 - ovi);
          int ed = ex < ey ? ex : ey;
          if (ed < 24) {
            const int rui = rU >> 16, rvi = rV >> 16;
            const uint8_t idx = t3dIdx(rui, rvi);
            uint16_t bg = (idx == 0xFF) ? t3dOutColor(rui, rvi, pal, haze) : pal[idx];
            color = blendF(bg, color, (uint32_t)(ed + 1) * 11);
          }
        }
      } else if (C.hasBg2D) {
        const int rui = rU >> 16, rvi = rV >> 16;
        const uint8_t idx = t3dIdx(rui, rvi);
        color = (idx == 0xFF) ? t3dOutColor(rui, rvi, pal, haze) : pal[idx];
      } else {
        color = haze;
      }
      uint32_t fogEff = fog + (isBld ? bldExtra : 0);
      if (fogEff >= 6) color = (fogEff >= 256) ? haze : blendF(color, haze, fogEff);
      lineBuf[x] = color;
    }
    memcpy(row + xa, lineBuf + xa, (size_t)(xb - xa + 1) * 2);
  }
}

// musicA.245：Beeline 极简黑白线稿导航极速双核行渲染（SRAM 行缓冲 + d2>>8 查表零 sqrtf + 融合底部羽化，2 核 ~4ms/帧）
static uint8_t beeFadeD2Lut[256];
static uint8_t beeBotKeepLut[LCD_HEIGHT];
static int16_t beeHalfW[LCD_HEIGHT];
static bool beeFadeInited = false;
static void beeInitFadeLut() {
  if (beeFadeInited) return;
  for (int i = 0; i < 256; i++) {
    float r = sqrtf((float)(i * 256 + 128));
    if (r <= 152.0f) beeFadeD2Lut[i] = 255;
    else if (r >= 228.0f) beeFadeD2Lut[i] = 0;
    else {
      float t = (228.0f - r) / 76.0f;
      beeFadeD2Lut[i] = (uint8_t)lroundf(t * t * 255.0f);
    }
  }
  for (int y = 0; y < LCD_HEIGHT; y++) {
    float dyc = y + 0.5f - CX;
    beeHalfW[y] = (fabsf(dyc) >= 228.0f) ? 0 : (int16_t)sqrtf(fmaxf(0.0f, 228.0f * 228.0f - dyc * dyc));
    if (y < 308) {
      beeBotKeepLut[y] = 255;
    } else {
      float t = (float)(y - 308) / (float)(LCD_HEIGHT - 308);
      int keep = 255 - (int)(242.0f * t * t);
      beeBotKeepLut[y] = (uint8_t)(keep < 12 ? 12 : keep);
    }
  }
  beeFadeInited = true;
}

static inline uint16_t beeScale565(uint16_t c, uint32_t k) {
  return (uint16_t)((((((c >> 11) & 31) * k) >> 8) << 11) |
                    (((((c >> 5) & 63) * k) >> 8) << 5) |
                    (((c & 31) * k) >> 8));
}

void __attribute__((optimize("O3"))) rasterBeelineRows(int y0, int y1, int step) {
  uint16_t *fb = RM.fb;
  const uint16_t *pal = RM.pal;
  const float cx = RM.cx, cy = RM.cy, sc = RM.sc, cs = RM.cs, sn = RM.sn;
  const float inv = 1.0f / sc, kpx = inv / rasMpp;
  const int32_t DU = (int32_t)(cs * kpx * 65536.0f), DV = (int32_t)(sn * kpx * 65536.0f);
  const bool vice = rasterViceValid;
  const bool useBack = rasterBackValid && rasterBackHeader.frame == rasterFrame && !vice && rasterBackBuf != nullptr;
  const int backU = useBack ? (int)lroundf((rasX0 - rasterBackHeader.x0) / rasMpp) : 0;
  const int backV = useBack ? (int)lroundf((rasterBackHeader.y0 - rasY0) / rasMpp) : 0;
  const uint32_t rw = (uint32_t)rasW, rh = (uint32_t)rasH;
  const int rbw = rasBW;
  uint16_t line[LCD_WIDTH];

  for (int y = y0; y < y1; y += step) {
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const int hw = beeHalfW[y];
    if (hw <= 0) {
      memset(row, 0, LCD_WIDTH * 2);
      continue;
    }
    memset(line, 0, sizeof(line));
    const int xa = max(0, CX - hw), xb = min(LCD_WIDTH - 1, CX + hw);
    const int dyi = y - CX;
    const int dy2 = dyi * dyi;
    const uint32_t botKeep = beeBotKeepLut[y];

    const float rx = (xa + 0.5f - CX) * inv, ry = (MAP_PY - (y + 0.5f)) * inv;
    const float dx = rx * cs + ry * sn, dy = -rx * sn + ry * cs;
    int32_t U = (int32_t)(((cx + dx - rasX0) / rasMpp) * 65536.0f);
    int32_t V = (int32_t)(((rasY0 - (cy + dy)) / rasMpp) * 65536.0f);

    if (!vice && !useBack) {
      for (int x = xa; x <= xb; x++, U += DU, V += DV) {
        const uint32_t ui = (uint32_t)(U >> 16), vi = (uint32_t)(V >> 16);
        if (ui >= rw || vi >= rh) continue;
        const uint32_t k = ((uint32_t)((vi >> 4) * rbw + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
        const uint8_t b = rasterBuf[k >> 1];
        const uint8_t idx = (k & 1) ? (b >> 4) : (b & 15);
        const uint16_t color = pal[idx];
        if (!color) continue;
        const int dxi = x - CX;
        const uint32_t d2 = (uint32_t)(dxi * dxi + dy2);
        uint32_t fa = (d2 > 152u * 152u) ? beeFadeD2Lut[min((uint32_t)255u, d2 >> 8)] : 255u;
        if (botKeep < 255u) fa = (fa * botKeep) >> 8;
        if (fa >= 252u) line[x] = color;
        else if (fa > 4u) line[x] = beeScale565(color, fa);
      }
    } else {
      for (int x = xa; x <= xb; x++, U += DU, V += DV) {
        const int32_t ui = U >> 16, vi = V >> 16;
        uint16_t color = 0x0000;
        if ((uint32_t)ui < rw && (uint32_t)vi < rh) {
          const uint32_t k = ((uint32_t)((vi >> 4) * rbw + (ui >> 4)) << 8) | ((vi & 15) << 4) | (ui & 15);
          uint8_t idx = vice ? ((rasterVice[k] >> viceBaseShift) & 3)
                             : ((k & 1) ? (rasterBuf[k >> 1] >> 4) : (rasterBuf[k >> 1] & 15));
          color = pal[idx];
        } else if (useBack) {
          uint8_t bidx = 0;
          if (rasterRead(rasterBackBuf, rasterBackHeader, ui + backU, vi + backV, bidx)) color = pal[bidx & 15];
        }
        if (!color) continue;
        const int dxi = x - CX;
        const uint32_t d2 = (uint32_t)(dxi * dxi + dy2);
        uint32_t fa = (d2 > 152u * 152u) ? beeFadeD2Lut[min((uint32_t)255u, d2 >> 8)] : 255u;
        if (botKeep < 255u) fa = (fa * botKeep) >> 8;
        if (fa >= 252u) line[x] = color;
        else if (fa > 4u) line[x] = beeScale565(color, fa);
      }
    }
    memcpy(row, line, LCD_WIDTH * 2);
  }
}

uint32_t rasMsAcc = 0;                     // v5.7 统计：底图用时
bool t3dAllowBldExt = true;                // musicA.248：海外样式16 已有 B3D1 矢量棱柱时抑制栅格挤出防重叠
// rasOK：MapFrame 算好的栅格合格标志（帧号对齐或 sticky 覆盖/年龄合格）。
// 融合与回退只认 rasOK，不再只看 rasterValid，避免拿过期/错坐标系栅格作底。
// 默认 false：其它调用方没传时按无合格栅格降级（填底色+M04），不误用旧栅格。
void drawRasterMap(float cx, float cy, float sc, float cs, float sn, bool rasOK = false) {
  unsigned long t0 = millis();
  RM.fb = gfx->getFramebuffer();
  if (rasHasPal) {                                     // v6.1 卫星图：用照片自带的颜色（夜间压暗）
    for (int i = 0; i < 16; i++) RM.pal[i] = (isGlassStyle() && nightOn) ? blendF(rasPal[i], C_BLACK, 210) : ((themeIdx != 0 && nightOn) ? blendF(rasPal[i], C_BLACK, 110) : rasPal[i]);
    if (themeIdx == ST_DAYNIGHT_GLASS) {               // musicA.221 防御：样式16 海外 2D 块若带 pal，饱和蓝不得盖主题色，地/路/绿/水强制主题表
      RM.pal[0] = C_BLOCK; RM.pal[1] = C_ROADM; RM.pal[2] = C_PARK; RM.pal[3] = nightOn ? C_WATER : blendF(C_WATER, C_BLOCK, 128);  // musicA.225 海外地面误分水类去饱和，与M04地面同档消接缝
      RM.pal[13]=0xFECD; RM.pal[14]=0x324B; RM.pal[15]=0x94B3;  // musicA.225 pal13-15全覆盖堵手机原色泄漏
      if (!nightOn) { RM.pal[4]=RM.pal[6]=RM.pal[11]=0xFFFF; RM.pal[5]=RM.pal[7]=RM.pal[12]=0x324B; RM.pal[8]=0x5370; RM.pal[9]=0xF7BF; RM.pal[10]=0x5370; }  // musicA.223 手机pal建筑索引不得盖主题白顶/深描边（续作描边/背光墙再压暗）
    }
  } else {
    for (int i = 0; i < 16; i++) RM.pal[i] = C_BLOCK;
    RM.pal[1] = C_ROADM; RM.pal[2] = C_PARK; RM.pal[3] = C_WATER;
    // musicA.247：拉高罪恶都市栅格兜底下的建筑屋顶与轮廓对比度，清晰可见不发闷
    if (themeIdx == 1) {
      RM.pal[4] = nightOn ? (uint16_t)0x314A : (uint16_t)0xCE14;   // 俯视屋顶
      RM.pal[5] = nightOn ? (uint16_t)0x7335 : (uint16_t)0x8C30;   // 锐利轮廓描边
    } else {
      RM.pal[4] = blendF(C_BLOCK,C_ROADM,64);   // 俯视屋顶
      RM.pal[5] = blendF(C_BLOCK,C_ROADM,112);  // 屋顶轮廓
    }
    RM.pal[6] = RM.pal[4]; RM.pal[7] = RM.pal[5]; // 保留原绿地类别的屋顶
    RM.pal[8] = C_BLOCK; RM.pal[9] = C_ROADM; RM.pal[10] = C_BLOCK;
    RM.pal[11] = RM.pal[4]; RM.pal[12] = RM.pal[5];
  }
  if (styleIdx() == ST_MINIMAL) {
    for (int i=0;i<16;i++) RM.pal[i]=0x0000;
    RM.pal[1]=0x8410; // independent monochrome road mask; no building/park/water layer
  } else if (isBeelineStyle()) {
    for (int i = 0; i < 16; i++) RM.pal[i] = 0x0000;
    RM.pal[1] = 0x6B6F;  // 主次道路银灰线稿 (#6C7684)
    RM.pal[8] = 0x2945;  // 细微路缘抗锯齿灰
    RM.pal[9] = 0x94D3;  // 主干道/高架亮银线稿 (#96A2B0)
  }
  RM.pix2 = styleIdx() == ST_PIXEL;
  RM.cx = cx; RM.cy = cy; RM.sc = sc; RM.cs = cs; RM.sn = sn;
  if (isBeelineStyle()) {
    beeInitFadeLut();
    if (rasOK && rasterValid) parallelRowsSteal(rasterBeelineRows, 0, LCD_HEIGHT, 16);
    else gfx->fillScreen(C_BLACK);
  } else if (isGlassStyle() && t3dActive && rasOK && rasterValid && rasMpp > 0.0f && mfcPrepareCtx(RM.fb, RM.cx, RM.cy, true)) {
    // musicA.198/248：样式16「晨昏双景(原昼夜通透)」国内单遍融合渲染（M04 3D 建筑 + 全屏 1200m 鸟瞰底图 + 24px 羽化）
    t3dPrepare(cx, cy, sc, cs, sn, false);
    mfcCtx.sc = sc;
    mfcCtx.span = t3dSpan();
    mfcCtx.py = t3dPy();
    mfcCtx.D = t3dD();
    parallelRowsSteal(mfcRows3DFused, 0, LCD_HEIGHT, 16);
  } else if (isMapfcStyle() && mfcDrawScreen(RM.fb, RM.cx, RM.cy, false)) {
    // 无 2D 底图时纯 M04 3D 透视渲染
  } else if (p3dModeOn()) {
    p3dDrawScreen(RM.fb);
  } else if (t3dActive && isPrismStyle()) {            // musicA.226：样式19「立体城市3D」双核 3D 地面兜底
    t3dPrepare(cx, cy, sc, cs, sn, rasterCarriesBuildings && !rasterViceValid);
    parallelRowsSteal(prismRows3D, 0, LCD_HEIGHT, 16);
  } else if (t3dActive) {                              // musicA.248：样式16 退后台或海外无矢量时 3D 鸟瞰 2D 瓦片
    t3dPrepare(cx, cy, sc, cs, sn, t3dAllowBldExt && rasterCarriesBuildings && !rasterViceValid);
    parallelRowsSteal(rasterRows3D, 0, LCD_HEIGHT, 16);
  } else if (rasHasPal && themeIdx == ST_SAT && !RM.pix2) {
    // musicA.248：卫星图双核边缘锐化 2×2 双线性插值
    parallelRowsSteal(rasterSatBilinearRows, (int)(CX - 213), (int)(CX + 213), 16);
  } else if (isViceLikeStyle() && !rasHasPal && rasterViceValid) {
    prepareVicePalette(RM.pal);
    // 按方形像素的面积覆盖率过渡，斜边的支撑范围自然扩展到约 1.414 像素。
    RM.viceGain = (int32_t)(sc * rasMpp * (65536.0f / (127.0f * 1.5f)));
    RM.viceRotation = (int)lroundf(atan2f(sn, cs) * (32.0f / PI));
    parallelRowsSteal(rasterViceRows, (int)(CX - 213), (int)(CX + 213), 16);
  } else {
    parallelRowsSteal(rasterRows, (int)(CX - 213), (int)(CX + 213), 16);
  }
  rasMsAcc += millis() - t0;
}
