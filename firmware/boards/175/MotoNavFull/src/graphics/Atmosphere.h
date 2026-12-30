#pragma once
// musicA.252 轻奢微氛围系统（A1 圆弧光带微徽 + B1 高定宝石切面涂装箭头 + 双层景深半透明粒子 + 环形边缘薄雾 + 可选待机表盘轻叠加）：
// - 手机下发 #ATMO,<particle>,<density0-100>,<hang>,<marker>[,<standby0|1>]；固件存 NVS 并独立回执 pendingAtmoAck。
// - A1 挂件：顺圆屏上肩弧线（r=208）晕染柔光弧 + ±50° 精雕微徽（100% 内收圆屏安全带，0% 裁切、0% 压字）。
// - B1 车标：超跑车机级 3D 左右双切面涂装箭头 + 金属镶边 + 节日核心微纹，彻底告别不透明大方块与幼稚简笔画。
// - 粒子：雨(2层景深渐隐雨丝+水波涟漪) / 雪(3层景深+6瓣微晶星雪) / 雾(边缘环形薄雾不糊主路) /
//         花瓣·落叶·竹叶·桂花(带倾角翻滚菱叶瓣) / 星尘·金粉(4向十字星芒，白天加深暖琥珀防发淡)。

#define ATMO_MAX 110
struct AtmoP { float x, y, vx, vy, seed; };
static AtmoP atmoPool[ATMO_MAX];
static uint8_t atmoParticle = 0;    // 0无 1雨 2雪 3花瓣 4星尘 5金粉 6雾 7落叶 8彩带 9柳竹叶 10桂花
static uint8_t atmoDensity  = 50;   // 0..100
static uint8_t atmoHang     = 0;    // 0无 1..12（映射到对应节日圆弧微徽）
static bool    atmoStandby  = true; // 待机表盘轻叠加粒子开关（NVS "atmo_sb"，默认开）
static uint32_t atmoLastMs  = 0;
static uint32_t atmoRng     = 0x9E3779B9u;
static bool atmoSeeded      = false;

static inline uint32_t atmoRand() { atmoRng ^= atmoRng << 13; atmoRng ^= atmoRng >> 17; atmoRng ^= atmoRng << 5; return atmoRng; }
static inline float atmoRandF() { return (atmoRand() & 0xFFFF) / 65535.0f; }
static inline uint16_t atmo565(int r, int g, int b) { return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)); }

// 是否在待机表盘叠加轻量粒子（雾仅用于导航边缘透视，不在待机表盘叠加）
static inline bool atmoStandbyActive() {
  return atmoStandby && atmoParticle > 0 && atmoParticle != 6 && atmoDensity > 0 && !cleanOn;
}

static inline void atmoPutA(uint16_t *fb, int x, int y, uint16_t col, int a) {
  if (a <= 0 || (unsigned)x >= (unsigned)LCD_WIDTH || (unsigned)y >= (unsigned)LCD_HEIGHT) return;
  int dx = x - CX, dy = y - CX;
  if (dx * dx + dy * dy > 231 * 231) return;
  uint16_t &p = fb[(size_t)y * LCD_WIDTH + x];
  p = (a >= 250) ? col : blend565(p, col, a);
}

static void atmoGlow(uint16_t *fb, float cx, float cy, float rMax, uint16_t col, int peakA) {
  if (!fb || peakA <= 0 || rMax <= 1.0f) return;
  int x0 = max(0, (int)floorf(cx - rMax)), x1 = min(LCD_WIDTH - 1, (int)ceilf(cx + rMax));
  int y0 = max(0, (int)floorf(cy - rMax)), y1 = min(LCD_HEIGHT - 1, (int)ceilf(cy + rMax));
  float invR = 1.0f / rMax;
  for (int y = y0; y <= y1; y++) {
    float dy = (float)y - cy;
    float dy2 = dy * dy;
    int sy = y - CX;
    int sy2 = sy * sy;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    for (int x = x0; x <= x1; x++) {
      int sx = x - CX;
      if (sx * sx + sy2 > 231 * 231) continue;
      float d2 = ((float)x - cx) * ((float)x - cx) + dy2;
      if (d2 >= rMax * rMax) continue;
      float k = 1.0f - sqrtf(d2) * invR;
      int a = (int)(peakA * k * k);
      if (a > 2) row[x] = blend565(row[x], col, a);
    }
  }
}

static void atmoLineA(uint16_t *fb, float x0, float y0, float x1, float y1, uint16_t col, int a0, int a1, bool thick = false) {
  float dx = x1 - x0, dy = y1 - y0;
  int steps = (int)fmaxf(fabsf(dx), fabsf(dy));
  if (steps < 1) { atmoPutA(fb, (int)lroundf(x0), (int)lroundf(y0), col, a1); return; }
  float inv = 1.0f / (float)steps;
  for (int i = 0; i <= steps; i++) {
    float t = i * inv;
    int x = (int)lroundf(x0 + dx * t), y = (int)lroundf(y0 + dy * t);
    int a = a0 + (int)((a1 - a0) * t);
    atmoPutA(fb, x, y, col, a);
    if (thick) atmoPutA(fb, x + 1, y, col, (a * 3) >> 2);
  }
}

static void atmoArcA(uint16_t *fb, float cx, float cy, float r, float deg0, float deg1, float halfW, uint16_t col, int a) {
  int steps = max(12, (int)(fabsf(deg1 - deg0) * r * 0.022f));
  float inv = 1.0f / (float)steps;
  for (int i = 0; i <= steps; i++) {
    float deg = deg0 + (deg1 - deg0) * (i * inv);
    float rad = deg * 0.01745329f;
    float cs = cosf(rad), sn = sinf(rad);
    for (float dr = -halfW; dr <= halfW; dr += 1.0f) {
      float w = (halfW > 0.5f) ? (1.0f - fabsf(dr) / (halfW + 0.6f)) : 1.0f;
      int aa = (int)(a * w);
      atmoPutA(fb, (int)lroundf(cx + (r + dr) * cs), (int)lroundf(cy + (r + dr) * sn), col, aa);
    }
  }
}

static void atmoSparkle(uint16_t *fb, float x, float y, float r, uint16_t col, int a) {
  atmoPutA(fb, (int)lroundf(x), (int)lroundf(y), col, a);
  atmoPutA(fb, (int)lroundf(x + 1), (int)lroundf(y), col, (a * 3) >> 2);
  atmoPutA(fb, (int)lroundf(x - 1), (int)lroundf(y), col, (a * 3) >> 2);
  atmoPutA(fb, (int)lroundf(x), (int)lroundf(y + 1), col, (a * 3) >> 2);
  atmoPutA(fb, (int)lroundf(x), (int)lroundf(y - 1), col, (a * 3) >> 2);
  int arm = max(2, (int)lroundf(r * 1.65f));
  for (int d = 1; d <= arm; d++) {
    int aa = a * (arm + 1 - d) / (arm + 2);
    atmoPutA(fb, (int)lroundf(x + d), (int)lroundf(y), col, aa);
    atmoPutA(fb, (int)lroundf(x - d), (int)lroundf(y), col, aa);
    atmoPutA(fb, (int)lroundf(x), (int)lroundf(y + d), col, aa);
    atmoPutA(fb, (int)lroundf(x), (int)lroundf(y - d), col, aa);
  }
}

static void atmoPetal(uint16_t *fb, float cx, float cy, float len, float wid, float ang, uint16_t col, int a) {
  float cs = cosf(ang), sn = sinf(ang);
  int rad = (int)ceilf(len) + 1;
  int x0 = (int)floorf(cx - rad), x1 = (int)ceilf(cx + rad);
  int y0 = (int)floorf(cy - rad), y1 = (int)ceilf(cy + rad);
  float invL = 1.0f / fmaxf(1.0f, len), invW = 1.0f / fmaxf(0.8f, wid);
  for (int y = y0; y <= y1; y++) {
    float dy = (float)y - cy;
    for (int x = x0; x <= x1; x++) {
      float dx = (float)x - cx;
      float u = fabsf(dx * cs + dy * sn) * invL;
      float v = fabsf(-dx * sn + dy * cs) * invW;
      float d = u + v;
      if (d <= 1.0f) {
        int aa = (d < 0.65f) ? a : (int)(a * (1.0f - d) / 0.35f);
        atmoPutA(fb, x, y, col, aa);
      }
    }
  }
}

static void atmoFacetedStar(float cx, float cy, float R, float r, uint16_t colL, uint16_t colR) {
  for (int i = 0; i < 5; i++) {
    float a1 = -1.5708f + i * 1.25664f, a2 = a1 + 0.62832f, a3 = a1 + 1.25664f;
    gfx->fillTriangle((int)cx, (int)cy, (int)lroundf(cx + cosf(a1) * R), (int)lroundf(cy + sinf(a1) * R),
                      (int)lroundf(cx + cosf(a2) * r), (int)lroundf(cy + sinf(a2) * r), colL);
    gfx->fillTriangle((int)cx, (int)cy, (int)lroundf(cx + cosf(a2) * r), (int)lroundf(cy + sinf(a2) * r),
                      (int)lroundf(cx + cosf(a3) * R), (int)lroundf(cy + sinf(a3) * R), colR);
  }
}

static void atmoRespawn(AtmoP &p, bool anywhere) {
  p.x = atmoRandF() * 466.0f;
  p.y = anywhere ? atmoRandF() * 466.0f : -8.0f - atmoRandF() * 32.0f;
  p.seed = atmoRandF() * 6.283f;
  switch (atmoParticle) {
    case 1: p.vx = -48.0f - atmoRandF() * 28.0f; p.vy = 320.0f + atmoRandF() * 170.0f; break;
    case 2: p.vx = -10.0f + atmoRandF() * 20.0f; p.vy = 28.0f + atmoRandF() * 34.0f; break;
    case 3: p.vx = -24.0f + atmoRandF() * 18.0f; p.vy = 24.0f + atmoRandF() * 24.0f; break;
    case 4: p.vx = -4.0f + atmoRandF() * 8.0f;   p.vy = 4.0f + atmoRandF() * 7.0f; break;
    case 5: p.vx = -14.0f + atmoRandF() * 28.0f; p.vy = 18.0f + atmoRandF() * 26.0f; break;
    case 7: p.vx = -36.0f + atmoRandF() * 22.0f; p.vy = 28.0f + atmoRandF() * 26.0f; break;
    case 8: p.vx = -28.0f + atmoRandF() * 56.0f; p.vy = 34.0f + atmoRandF() * 36.0f; break;
    case 9: p.vx = -34.0f + atmoRandF() * 22.0f; p.vy = 26.0f + atmoRandF() * 24.0f; break;
    case 10: p.vx = -14.0f + atmoRandF() * 26.0f; p.vy = 18.0f + atmoRandF() * 22.0f; break;
    default: p.vx = 0; p.vy = 0; break;
  }
}

static void atmoApply(uint8_t particle, uint8_t density, uint8_t hang, bool persist, uint8_t marker = 0, int standbyArg = -1) {
  atmoMarker = marker > 8 ? 0 : marker;
  atmoParticle = particle > 10 ? 0 : particle;
  atmoDensity = density > 100 ? 100 : density;
  atmoHang = hang > 12 ? 0 : hang;
  if (standbyArg >= 0) atmoStandby = (standbyArg != 0);
  atmoSeeded = false;
  if (persist) {
    Preferences pr;
    if (pr.begin("motonav", false)) {
      pr.putUChar("atmo_p", atmoParticle);
      pr.putUChar("atmo_d", atmoDensity);
      pr.putUChar("atmo_h", atmoHang);
      pr.putUChar("atmo_m", atmoMarker);
      pr.putBool("atmo_sb", atmoStandby);
      pr.end();
    }
  }
}

static void atmoLoad(Preferences &pr) {
  atmoParticle = pr.getUChar("atmo_p", 0);
  atmoDensity  = pr.getUChar("atmo_d", 50);
  atmoHang     = pr.getUChar("atmo_h", 0);
  atmoMarker   = pr.getUChar("atmo_m", 0);
  atmoStandby  = pr.getBool("atmo_sb", true);
  if (atmoMarker > 8) atmoMarker = 0;
  if (atmoParticle > 10) atmoParticle = 0;
  if (atmoHang > 12) atmoHang = 0;
}

// 兼容旧 hang id（1..12）推导出节日 id（1..8）
static inline uint8_t atmoCrestFestId() {
  if (festActive()) return atmoMarker;
  switch (atmoHang) {
    case 1: return 1;
    case 7: return 2;
    case 3: case 9: return 3;
    case 10: return 4;
    case 2: case 11: return 5;
    case 4: case 12: return 6;
    case 5: case 8: return 7;
    case 6: return 8;
    default: return 0;
  }
}

// ---- 方案 A1：圆弧光带微徽（顺圆屏顶部肩弧 r=208 晕染柔光 + ±50° 极简肩徽，100% 零裁切、零悬浮贴纸感）----
static void atmoDrawArcCrest(uint32_t now) {
  if (!atmoHang || crossReady()) return;
  uint8_t fid = atmoCrestFestId();
  if (!fid) return;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const FestPal &fp = FEST_PAL[fid];
  const bool fast = speedKmh > 60;
  const float ph = fast ? 0.0f : (now % 3600UL) * (6.283185f / 3600.0f);
  const float pulse = 0.86f + 0.14f * sinf(ph);

  // 1. 顶部上肩柔光流光弧（r=208，214°..326°）+ 内沿 1.5px 金属细弦
  atmoArcA(fb, CX, CX, 208.0f, 214.0f, 326.0f, 3.5f, fp.glow, (int)(58 * pulse));
  atmoArcA(fb, CX, CX, 208.0f, 224.0f, 316.0f, 1.0f, fp.accent, (int)(195 * pulse));

  // 2. 左右肩对称极简发光微徽（±50°、r=198，距圆边安全余量 22+px，绝不压车速/时间）
  for (int sign = -1; sign <= 1; sign += 2) {
    float ang = (-90.0f + sign * 50.0f) * 0.01745329f;
    float mx = CX + 198.0f * cosf(ang);
    float my = CX + 198.0f * sinf(ang);
    switch (fid) {
      case 1: {  // 春节：朱金菱纹微徽 + 极细垂直流苏金丝
        atmoGlow(fb, mx, my, 15.0f, fp.glow, (int)(88 * pulse));
        gfx->fillTriangle((int)mx, (int)(my - 7), (int)(mx - 6), (int)my, (int)(mx + 6), (int)my, fp.plate);
        gfx->fillTriangle((int)mx, (int)(my + 7), (int)(mx - 6), (int)my, (int)(mx + 6), (int)my, fp.plate2);
        atmoLineA(fb, mx, my - 7, mx - 6, my, fp.accent, 230, 230);
        atmoLineA(fb, mx, my - 7, mx + 6, my, fp.accent, 230, 230);
        atmoLineA(fb, mx, my + 7, mx - 6, my, fp.accent, 230, 230);
        atmoLineA(fb, mx, my + 7, mx + 6, my, fp.accent, 230, 230);
        aaDisc(mx, my, 2.2f, fp.accent);
        float sw = fast ? 0.0f : sinf(ph + sign) * 1.4f;
        atmoLineA(fb, mx, my + 8, mx + sw, my + 20, fp.accent, 205, 95);
        atmoPutA(fb, (int)lroundf(mx + sw), (int)lroundf(my + 20), fp.accent, 210);
        break;
      }
      case 2: {  // 元宵：暖烛菱光徽 + 星芒点
        atmoGlow(fb, mx, my, 16.0f, fp.glow, (int)(105 * pulse));
        atmoSparkle(fb, mx, my, 4.5f, fp.accent, 235);
        aaDisc(mx, my, 3.0f, fp.plate);
        aaDisc(mx, my, 1.5f, fp.ink);
        break;
      }
      case 3: {  // 清明：青瓷细柳弯弧
        atmoGlow(fb, mx, my, 13.0f, fp.glow, 68);
        atmoPetal(fb, mx - sign * 2, my - 2, 7.0f, 2.4f, sign > 0 ? 0.65f : 2.49f, fp.plate, 215);
        atmoPetal(fb, mx + sign * 2, my + 5, 5.5f, 2.0f, sign > 0 ? 0.95f : 2.19f, fp.accent, 195);
        break;
      }
      case 4: {  // 端午：翡翠鎏金三角几何徽 + 水波金弦
        atmoGlow(fb, mx, my, 14.0f, fp.glow, 78);
        gfx->fillTriangle((int)mx, (int)(my - 7), (int)(mx - 7), (int)(my + 4), (int)(mx + 7), (int)(my + 4), fp.plate);
        atmoLineA(fb, mx, my - 7, mx - 7, my + 4, fp.accent, 230, 230);
        atmoLineA(fb, mx, my - 7, mx + 7, my + 4, fp.accent, 230, 230);
        atmoLineA(fb, mx - 6, my + 7, mx + 6, my + 7, fp.accent, 200, 200);
        break;
      }
      case 5: {  // 中秋：右肩光学柔光弯月 + 左肩星芒双点
        if (sign > 0) {
          float cx = mx - 5, cy = my + 3;
          atmoGlow(fb, cx, cy, 22.0f, fp.glow, (int)(110 * pulse));
          aaDisc(cx, cy, 9.5f, fp.ink);
          // 弯月切口用柔和深蓝微压，避免白天出现硬黑洞
          uint16_t cutC = nightOn ? atmo565(22, 30, 48) : atmo565(172, 186, 204);
          aaDisc(cx + 4.2f, cy - 2.6f, 8.2f, cutC);
        } else {
          atmoSparkle(fb, mx + 4, my + 2, 3.6f, fp.accent, (int)(225 * pulse));
          atmoSparkle(fb, mx + 14, my - 7, 2.2f, fp.accent, 180);
        }
        break;
      }
      case 6: {  // 国庆：精雕立体五角金星
        atmoGlow(fb, mx, my, 15.0f, fp.glow, (int)(92 * pulse));
        atmoFacetedStar(mx, my, 8.2f, 3.4f, fp.accent, atmo565(228, 174, 48));
        break;
      }
      case 7: {  // 圣诞：北欧六芒冰晶雪花 + 红宝石芯
        atmoGlow(fb, mx, my, 15.0f, atmo565(180, 232, 255), (int)(85 * pulse));
        const float r = 8.0f;
        for (int k = 0; k < 3; k++) {
          float a = k * 1.0472f;
          float dx = cosf(a) * r, dy = sinf(a) * r;
          atmoLineA(fb, mx - dx, my - dy, mx + dx, my + dy, fp.accent, 220, 220);
        }
        aaDisc(mx, my, 2.4f, fp.glow);
        break;
      }
      default: { // 元旦：香槟铂金星芒双点
        atmoGlow(fb, mx, my, 15.0f, fp.glow, (int)(90 * pulse));
        atmoSparkle(fb, mx, my, 4.8f, fp.ink, (int)(240 * pulse));
        atmoSparkle(fb, mx - sign * 11, my + 8, 2.4f, fp.glow, 195);
        break;
      }
    }
  }
}

// ---- 升级粒子渲染核心（导航地图 & 待机表盘共用；standby=true 为极轻待机模式）----
static void atmoDrawParticles(bool standby) {
  if (cleanOn) return;
  uint32_t now = millis();
  if (!atmoParticle || atmoDensity == 0) { atmoLastMs = now; return; }
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;

  // 雾（case 6）：仅导航地图渲染「边缘环形薄雾」，外缘轻柔朦胧、中央主路 100% 清晰！
  if (atmoParticle == 6) {
    if (standby) { atmoLastMs = now; return; }
    uint16_t mist = nightOn ? atmo565(82, 96, 120) : atmo565(232, 238, 246);
    int peakA = 90 + (int)atmoDensity * 92 / 100;   // ~90..182/255
    if (peakA > 188) peakA = 188;
    const int rStart = 140;
    const int rSpan = 233 - rStart;
    for (int y = 0; y < LCD_HEIGHT; y++) {
      int dy = y - CX, dy2 = dy * dy;
      uint16_t *row = fb + (size_t)y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) {
        int dx = x - CX;
        int d2 = dx * dx + dy2;
        if (d2 <= rStart * rStart || d2 > 233 * 233) continue;
        int d = (int)sqrtf((float)d2);
        int t = (d - rStart) * 255 / rSpan;
        int a = (t * t * peakA) >> 16;
        if (a > 3) row[x] = blend565(row[x], mist, a);
      }
    }
    atmoLastMs = now;
    return;
  }

  int cap = standby ? 32 : ((atmoParticle == 1) ? 92 : (atmoParticle == 2 ? 72 : 56));
  int count = cap * atmoDensity / 100;
  if (!standby && speedKmh > 60) count /= 2;
  if (count > ATMO_MAX) count = ATMO_MAX;
  if (count <= 0) { atmoLastMs = now; return; }

  if (!atmoSeeded) {
    for (int i = 0; i < ATMO_MAX; i++) atmoRespawn(atmoPool[i], true);
    atmoSeeded = true;
    atmoLastMs = now;
  }
  float dt = (now - atmoLastMs) / 1000.0f;
  if (dt > 0.1f) dt = 0.1f;
  if (dt < 0) dt = 0;
  atmoLastMs = now;

  // 昼夜自适应对比色（白天浅底自动压深饱和度，夜底提亮发光）
  const bool darkBg = standby || nightOn;
  uint16_t col;
  switch (atmoParticle) {
    case 1: col = darkBg ? atmo565(132, 194, 248) : atmo565(52, 102, 166); break;  // 雨
    case 2: col = darkBg ? atmo565(238, 248, 255) : atmo565(245, 250, 255); break; // 雪
    case 3: col = darkBg ? atmo565(255, 178, 208) : atmo565(238, 118, 162); break; // 樱花花瓣
    case 4: col = darkBg ? atmo565(255, 242, 196) : atmo565(212, 152, 46); break;  // 星尘
    case 5: col = darkBg ? atmo565(255, 218, 104) : atmo565(228, 146, 26); break;  // 金粉（白天深琥珀防发淡）
    case 9: col = darkBg ? atmo565(104, 214, 138) : atmo565(34, 142, 82); break;   // 柳竹叶
    case 10: col = darkBg ? atmo565(255, 218, 112) : atmo565(218, 148, 32); break; // 桂花
    default: col = darkBg ? atmo565(236, 148, 72) : atmo565(194, 96, 36); break;   // 秋日落叶
  }
  const float avoidY = standby ? (float)CX : (float)MAP_CAR_Y;
  const float avoidR2 = standby ? (54.0f * 54.0f) : (56.0f * 56.0f);

  for (int i = 0; i < count; i++) {
    AtmoP &p = atmoPool[i];
    p.x += p.vx * dt;
    p.y += p.vy * dt;
    if (atmoParticle == 2 || atmoParticle == 3 || atmoParticle == 7 || atmoParticle == 8 || atmoParticle == 9 || atmoParticle == 10)
      p.x += sinf(now * 0.0014f + p.seed) * 15.0f * dt;
    if (p.y > 472 || p.x < -14 || p.x > 480) { atmoRespawn(p, false); continue; }
    float cdx = p.x - CX, cdy = p.y - CX;
    if (cdx * cdx + cdy * cdy > 214.0f * 214.0f) continue;
    float adx = p.x - CX, ady = p.y - avoidY;
    if (adx * adx + ady * ady < avoidR2) continue;

    // 导航顶部大转向/距离数字区柔和淡化（不糊字）
    int hudK = (!standby && p.y < 152.0f && p.x > 118.0f && p.x < 348.0f) ? 140 : 255;

    if (atmoParticle == 1) {
      // 双层景深半透明渐隐斜雨丝
      bool near = (i % 3 == 0);
      float kLen = near ? 0.056f : 0.032f;
      int aHead = ((near ? 215 : 132) * hudK) >> 8;
      atmoLineA(fb, p.x - p.vx * kLen, p.y - p.vy * kLen, p.x, p.y, col, 16, aHead, near);
    } else if (atmoParticle == 2) {
      // 3 级景深雪花（远微尘 / 中柔边 / 近 6 瓣星雪；白天浅底自带淡冰蓝外圈防隐形）
      int layer = i % 3;
      int a = ((layer == 0 ? 135 : 225) * hudK) >> 8;
      if (!darkBg && layer > 0) atmoPutA(fb, (int)p.x + 1, (int)p.y + 1, atmo565(120, 162, 208), a >> 1);
      if (layer == 2) {
        const float sr = 4.2f;
        for (int k = 0; k < 3; k++) {
          float ang = k * 1.0472f + p.seed;
          float rx = cosf(ang) * sr, ry = sinf(ang) * sr;
          atmoLineA(fb, p.x - rx, p.y - ry, p.x + rx, p.y + ry, col, a, a);
        }
      } else {
        atmoPutA(fb, (int)p.x, (int)p.y, col, a);
        if (layer == 1) {
          atmoPutA(fb, (int)p.x + 1, (int)p.y, col, a >> 1);
          atmoPutA(fb, (int)p.x - 1, (int)p.y, col, a >> 1);
          atmoPutA(fb, (int)p.x, (int)p.y + 1, col, a >> 1);
          atmoPutA(fb, (int)p.x, (int)p.y - 1, col, a >> 1);
        }
      }
    } else if (atmoParticle == 8) {
      static const uint16_t cc[5] = {0xF948, 0xFD64, 0x3EEB, 0x563F, 0xF9B8};
      uint16_t c2 = cc[(int)(p.seed * 10.0f) % 5];
      float ang = p.seed + now * 0.0022f;
      atmoPetal(fb, p.x, p.y, 4.6f, 1.8f, ang, c2, (210 * hudK) >> 8);
    } else if (atmoParticle == 3 || atmoParticle == 7 || atmoParticle == 9 || atmoParticle == 10) {
      // 翻滚倾角菱叶瓣（彻底告别两圆粘连花生米）
      float ang = p.seed + sinf(now * 0.002f + p.seed) * 1.2f;
      float ln = (atmoParticle == 10) ? 3.8f : ((atmoParticle == 7) ? 5.6f : 5.0f);
      float wd = (atmoParticle == 9) ? 1.8f : 2.5f;
      atmoPetal(fb, p.x, p.y, ln, wd, ang, col, (215 * hudK) >> 8);
    } else {
      // 星尘 / 金粉：柔和 4 向十字星芒闪烁
      float tw = 0.55f + 0.45f * sinf(now * 0.0034f + p.seed);
      int a = (int)(((235 * hudK) >> 8) * tw);
      atmoSparkle(fb, p.x, p.y, (i % 3 == 0 ? 3.4f : 2.2f) * tw, col, a);
    }
  }

  // 下雨外圈微水波涟漪（导航地图专属，4 组交替扩散淡出，增强真实雨天临场感）
  if (!standby && atmoParticle == 1 && atmoDensity >= 30) {
    static const int16_t RIP_XY[4][2] = {{104, 168}, {356, 162}, {116, 344}, {348, 340}};
    uint16_t rc = darkBg ? atmo565(132, 198, 250) : atmo565(68, 126, 192);
    for (int k = 0; k < 4; k++) {
      float ph = fmodf(now * 0.0009f + k * 0.27f, 1.0f);
      float rr = 3.0f + ph * 10.0f;
      int ra = (int)((1.0f - ph) * 135.0f);
      if (ra > 12) atmoArcA(fb, RIP_XY[k][0], RIP_XY[k][1], rr, 0.0f, 360.0f, 0.4f, rc, ra);
    }
  }
}

static void atmoDrawMapLayer() {
  if (cleanOn) return;
  atmoDrawArcCrest(millis());
  atmoDrawParticles(false);
}

static void atmoDrawStandbyLayer() {
  if (!atmoStandbyActive()) return;
  atmoDrawParticles(true);
}

// ---- 方案 B1：高定宝石切面涂装箭头（全 8 节日专属 3D 双切面涂装 + 金属镶边 + 核心微纹，零实心方块！）----
static bool atmoDrawMarker(float x, float y) {
  if (!festActive() || cleanOn) return false;
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return false;
  const FestPal &fp = festPal();

  // 1. 底部柔和节日光晕 + 微投影（保持底层路线透视）
  atmoGlow(fb, x, y + 2.0f, 24.0f, fp.glow, 98);

  // 2. 节日专属光翼/尾焰饰件（位于主箭头后方）
  if (atmoMarker == 1) {          // 春节：祥云金丝尾焰
    atmoLineA(fb, x - 8, y + 14, x - 13, y + 23, fp.accent, 210, 40, true);
    atmoLineA(fb, x + 8, y + 14, x + 13, y + 23, fp.accent, 210, 40, true);
    atmoLineA(fb, x,     y + 11, x,      y + 22, fp.accent, 170, 30);
  } else if (atmoMarker == 2) {   // 元宵：暖烛金光环
    atmoArcA(fb, x, y + 2.0f, 18.5f, 0.0f, 360.0f, 0.6f, fp.accent, 145);
  } else if (atmoMarker == 5) {   // 中秋：环绕鎏金弯月弧
    atmoArcA(fb, x, y + 2.5f, 20.5f, 26.0f, 154.0f, 1.4f, fp.accent, 235);
    atmoArcA(fb, x, y + 2.5f, 22.0f, 36.0f, 144.0f, 1.8f, fp.glow, 88);
  } else if (atmoMarker == 7) {   // 圣诞：冰晶微光环
    atmoArcA(fb, x, y + 2.0f, 19.5f, 130.0f, 410.0f, 0.7f, atmo565(208, 238, 255), 115);
  } else if (atmoMarker == 8) {   // 元旦：礼花星芒尾迹
    atmoSparkle(fb, x - 14, y + 15, 2.2f, fp.glow, 225);
    atmoSparkle(fb, x + 15, y + 13, 2.4f, atmo565(255, 132, 174), 225);
    atmoSparkle(fb, x,      y + 21, 2.0f, fp.accent, 215);
  }

  // 3. 3D 双切面高定导航箭头（清明自动拉伸为优雅青瓷燕尾翼）
  const float tipY   = y - 20.0f;
  const float wingX  = (atmoMarker == 3) ? 19.5f : 16.5f;
  const float wingY  = (atmoMarker == 3) ? (y + 17.5f) : (y + 15.5f);
  const float notchY = (atmoMarker == 3) ? (y + 3.0f)  : (y + 7.0f);

  // 金属外镶边（锐利描边轮廓）
  gfx->fillTriangle((int)x, (int)(tipY - 2.2f), (int)(x - wingX - 2.0f), (int)(wingY + 1.4f), (int)x, (int)(notchY + 2.2f), fp.accent);
  gfx->fillTriangle((int)x, (int)(tipY - 2.2f), (int)(x + wingX + 2.0f), (int)(wingY + 1.4f), (int)x, (int)(notchY + 2.2f), fp.accent);
  // 左亮面 + 右深面（双切面立体漆面质感）
  gfx->fillTriangle((int)x, (int)tipY, (int)(x - wingX), (int)wingY, (int)x, (int)notchY, fp.plate);
  gfx->fillTriangle((int)x, (int)tipY, (int)(x + wingX), (int)wingY, (int)x, (int)notchY, fp.plate2);
  // 中脊金属高光线
  atmoLineA(fb, x, tipY + 2.0f, x, notchY - 1.0f, fp.accent, 220, 180);

  // 4. 箭芯高定微徽点缀
  switch (atmoMarker) {
    case 1: // 春节：鎏金春菱芯
      gfx->fillTriangle((int)x, (int)(y - 5), (int)(x - 4), (int)y, (int)(x + 4), (int)y, fp.accent);
      gfx->fillTriangle((int)x, (int)(y + 5), (int)(x - 4), (int)y, (int)(x + 4), (int)y, fp.accent);
      break;
    case 2: // 元宵：暖金珠芯
      atmoGlow(fb, x, y + 0.5f, 6.5f, fp.accent, 195);
      aaDisc(x, y + 0.5f, 3.0f, fp.ink);
      break;
    case 3: // 清明：青瓷玉翼内筋
      atmoLineA(fb, x - 9, y + 7, x, y - 7, fp.accent, 210, 210);
      atmoLineA(fb, x + 9, y + 7, x, y - 7, fp.accent, 210, 210);
      break;
    case 4: // 端午：鎏金龙脊折纹 + 双侧桨芒
      atmoLineA(fb, x - 7, y + 3, x, y - 4, fp.accent, 235, 235, true);
      atmoLineA(fb, x + 7, y + 3, x, y - 4, fp.accent, 235, 235, true);
      atmoLineA(fb, x - 13, y + 5, x - 20, y + 9, fp.accent, 195, 110);
      atmoLineA(fb, x + 13, y + 5, x + 20, y + 9, fp.accent, 195, 110);
      break;
    case 5: // 中秋：皎洁满月珠
      aaDisc(x, y + 0.5f, 3.6f, fp.ink);
      break;
    case 6: // 国庆：立体五角金星芯
      atmoFacetedStar(x, y + 1.0f, 5.6f, 2.3f, fp.accent, atmo565(228, 174, 48));
      break;
    case 7: // 圣诞：霜白箭尖 + 红宝石芯
      gfx->fillTriangle((int)x, (int)(tipY + 1), (int)(x - 4), (int)(tipY + 9), (int)(x + 4), (int)(tipY + 9), fp.accent);
      aaDisc(x, y + 2.0f, 3.6f, fp.glow);
      aaDisc(x, y + 2.0f, 1.5f, atmo565(255, 224, 128));
      break;
    default: // 元旦：铂金四芒星芯
      atmoSparkle(fb, x, y + 0.5f, 3.6f, 0xFFFF, 245);
      break;
  }
  return true;
}
