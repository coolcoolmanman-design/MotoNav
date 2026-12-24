#pragma once
// musicA.214 氛围层 MVP + musicA.215 八节日补齐：粒子（雨/雪/花瓣/星尘/金粉/雾/落叶/彩带/柳竹叶/桂花）
// + 节日挂件（灯笼/圆月/柳枝/粽子/月桂/双星/双松/彩带）+ 精致化节日车标。
// 胶囊/图标底板/车道等 HUD 联动在 NavigationPage/CameraOverlay 用 FestivalSkin 调色板。
// 手机算好节日/天气后下发一条 #ATMO,<particle>,<density0-100>,<hang>；固件只渲染，状态存 NVS。
// 层级：drawMapFrame 内 profMark(5) 后、HUD 段前调用，天然在地图/路线/车标之上、全部 HUD 之下。
// 克制：粒子封顶 120（雨）/90（雪），>60km/h 密度减半，清爽模式关闭，路口浮窗时挂件隐藏；
// 交通语义色不参与（粒子/挂件不用红绿灯红绿做大面积色块）。
// 性能：全屏重绘架构下每帧全量画粒子，耗时计入 profMark(11) 段（Q 包末字段，0.1ms/帧）。

#define ATMO_MAX 120
struct AtmoP { float x, y, vx, vy, seed; };
static AtmoP atmoPool[ATMO_MAX];
static uint8_t atmoParticle = 0;    // 0无 1雨 2雪 3花瓣 4星尘 5金粉 6雾 7落叶 8彩带 9柳竹叶 10桂花
static uint8_t atmoDensity = 50;    // 0..100
static uint8_t atmoHang = 0;        // 0无 1灯笼对 2圆月 3叶簇 4五星 5松树 6彩带弧 7灯笼+月 8双松雪 9柳枝 10粽子 11月桂 12双星红弧
static uint32_t atmoLastMs = 0;
static uint32_t atmoRng = 0x9E3779B9u;
static bool atmoSeeded = false;
// atmoMarker 在 FestivalSkin.h 声明（HUD/图标联动共用）

static inline uint32_t atmoRand() { atmoRng ^= atmoRng << 13; atmoRng ^= atmoRng >> 17; atmoRng ^= atmoRng << 5; return atmoRng; }
static inline float atmoRandF() { return (atmoRand() & 0xFFFF) / 65535.0f; }
static inline uint16_t atmo565(int r, int g, int b) { return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)); }

static void atmoRespawn(AtmoP &p, bool anywhere) {
  p.x = atmoRandF() * 466.0f;
  p.y = anywhere ? atmoRandF() * 466.0f : -6.0f - atmoRandF() * 30.0f;
  p.seed = atmoRandF() * 6.283f;
  switch (atmoParticle) {
    case 1: p.vx = -55.0f - atmoRandF() * 30.0f; p.vy = 330.0f + atmoRandF() * 160.0f; break;   // 雨：斜落
    case 2: p.vx = -12.0f + atmoRandF() * 24.0f; p.vy = 34.0f + atmoRandF() * 34.0f; break;     // 雪：缓落
    case 3: p.vx = -26.0f + atmoRandF() * 20.0f; p.vy = 26.0f + atmoRandF() * 26.0f; break;     // 花瓣
    case 4: p.vx = -4.0f + atmoRandF() * 8.0f;   p.vy = 3.0f + atmoRandF() * 7.0f; break;       // 星尘
    case 5: p.vx = -16.0f + atmoRandF() * 32.0f; p.vy = 20.0f + atmoRandF() * 30.0f; break;     // 金粉
    case 7: p.vx = -42.0f + atmoRandF() * 26.0f; p.vy = 30.0f + atmoRandF() * 30.0f; break;     // 落叶
    case 8: p.vx = -30.0f + atmoRandF() * 60.0f; p.vy = 36.0f + atmoRandF() * 40.0f; break;     // 彩带
    case 9: p.vx = -38.0f + atmoRandF() * 24.0f; p.vy = 28.0f + atmoRandF() * 28.0f; break;     // 柳竹叶
    case 10: p.vx = -14.0f + atmoRandF() * 28.0f; p.vy = 18.0f + atmoRandF() * 24.0f; break;    // 桂花
    default: p.vx = 0; p.vy = 0; break;
  }
}

static void atmoApply(uint8_t particle, uint8_t density, uint8_t hang, bool persist, uint8_t marker = 0) {
  atmoMarker = marker > 8 ? 0 : marker;
  atmoParticle = particle > 10 ? 0 : particle;
  atmoDensity = density > 100 ? 100 : density;
  atmoHang = hang > 12 ? 0 : hang;
  atmoSeeded = false;
  if (persist) {
    Preferences pr;
    if (pr.begin("motonav", false)) {
      pr.putUChar("atmo_p", atmoParticle);
      pr.putUChar("atmo_d", atmoDensity);
      pr.putUChar("atmo_h", atmoHang);
      pr.putUChar("atmo_m", atmoMarker);
      pr.end();
    }
  }
}

static void atmoLoad(Preferences &pr) {
  atmoParticle = pr.getUChar("atmo_p", 0);
  atmoDensity = pr.getUChar("atmo_d", 50);
  atmoHang = pr.getUChar("atmo_h", 0);
  atmoMarker = pr.getUChar("atmo_m", 0);
  if (atmoMarker > 8) atmoMarker = 0;
  if (atmoParticle > 10) atmoParticle = 0;
  if (atmoHang > 12) atmoHang = 0;
}

// ---- 挂件（矢量手画，位置避 HUD：顶角内收）----
static void atmoDrawLantern(float cx, float cy, float sway) {
  float x = cx + sway;
  gfx->drawLine((int)cx, 0, (int)x, (int)(cy - 20), atmo565(150, 40, 30));
  aaDisc(x, cy, 19.0f, atmo565(196, 36, 28));
  aaDisc(x, cy, 15.0f, atmo565(222, 62, 40));
  aaDisc(x, cy, 9.0f, atmo565(244, 130, 62));
  // 竖向灯骨
  for (int i = -2; i <= 2; i++)
    gfx->drawLine((int)(x + i * 6), (int)(cy - 16), (int)(x + i * 6), (int)(cy + 16), atmo565(240, 190, 70));
  gfx->fillRect((int)x - 8, (int)cy - 24, 16, 6, atmo565(240, 190, 70));
  gfx->fillRect((int)x - 8, (int)cy + 18, 16, 6, atmo565(240, 190, 70));
  // 流苏
  for (int i = -2; i <= 2; i++)
    gfx->drawLine((int)(x + i * 3), (int)cy + 24, (int)(x + i * 4), (int)cy + 38, atmo565(240, 190, 70));
}
static void atmoDrawMoon(float cx, float cy, float r, bool fast, float ph) {
  float rr = r + (fast ? 0 : sinf(ph) * 1.2f);
  aaDisc(cx, cy, rr + 8, atmo565(62, 76, 112));
  aaDisc(cx, cy, rr, atmo565(248, 234, 192));
  aaDisc(cx - rr * 0.35f, cy - rr * 0.3f, rr * 0.18f, atmo565(234, 216, 170));
  aaDisc(cx + rr * 0.4f, cy + rr * 0.35f, rr * 0.14f, atmo565(234, 216, 170));
  aaDisc(cx + rr * 0.15f, cy - rr * 0.55f, rr * 0.1f, atmo565(240, 224, 182));
}
static void atmoDrawPine(float cx, float cy, float sc) {
  gfx->fillRect((int)(cx - 4 * sc), (int)(cy + 26 * sc), (int)(8 * sc), (int)(14 * sc), atmo565(110, 72, 40));
  gfx->fillTriangle(cx, cy - 38 * sc, cx - 24 * sc, cy + 2 * sc, cx + 24 * sc, cy + 2 * sc, atmo565(26, 96, 56));
  gfx->fillTriangle(cx, cy - 20 * sc, cx - 29 * sc, cy + 22 * sc, cx + 29 * sc, cy + 22 * sc, atmo565(34, 118, 68));
  gfx->fillTriangle(cx, cy - 2 * sc, cx - 33 * sc, cy + 34 * sc, cx + 33 * sc, cy + 34 * sc, atmo565(42, 136, 80));
  // 雪顶 + 彩球 + 星
  gfx->fillTriangle(cx, cy - 38 * sc, cx - 10 * sc, cy - 20 * sc, cx + 10 * sc, cy - 20 * sc, atmo565(246, 250, 252));
  aaDisc(cx, cy - 42 * sc, 4.5f * sc, atmo565(250, 210, 80));
  aaDisc(cx - 14 * sc, cy + 8 * sc, 3.4f * sc, atmo565(226, 64, 52));
  aaDisc(cx + 15 * sc, cy + 16 * sc, 3.4f * sc, atmo565(250, 205, 80));
  aaDisc(cx - 6 * sc, cy + 24 * sc, 3.0f * sc, atmo565(90, 170, 240));
  aaDisc(cx + 8 * sc, cy - 6 * sc, 3.0f * sc, atmo565(226, 64, 52));
}
static void atmoDrawStar(float cx, float cy, float R, uint16_t col) {
  float r = R * 0.42f;
  for (int i = 0; i < 5; i++) {
    float a1 = -1.5708f + i * 1.2566f, a2 = a1 + 0.6283f, a3 = a1 + 1.2566f;
    gfx->fillTriangle(cx, cy, (int)(cx + cosf(a1) * R), (int)(cy + sinf(a1) * R),
                      (int)(cx + cosf(a2) * r), (int)(cy + sinf(a2) * r), col);
    gfx->fillTriangle(cx, cy, (int)(cx + cosf(a2) * r), (int)(cy + sinf(a2) * r),
                      (int)(cx + cosf(a3) * R), (int)(cy + sinf(a3) * R), col);
  }
}
static void atmoDrawHang(uint32_t now) {
  if (!atmoHang || crossReady()) return;
  bool fast = speedKmh > 60;
  float ph = fast ? 0.0f : (now % 4000) / 4000.0f * 6.283f;   // >60km/h 挂件动画静止
  float sway = sinf(ph) * 3.0f;
  switch (atmoHang) {
    case 1:  // 春节：双灯笼 + 金币点
      atmoDrawLantern(80, 76, sway);
      atmoDrawLantern(386, 76, -sway);
      aaDisc(80, 132, 6, atmo565(250, 205, 80)); aaDisc(386, 132, 6, atmo565(250, 205, 80));
      aaDisc(80, 132, 2.5f, atmo565(196, 36, 28)); aaDisc(386, 132, 2.5f, atmo565(196, 36, 28));
      break;
    case 2: atmoDrawMoon(392, 98, 24, fast, ph); break;   // 圆月（兼容旧 id）
    case 7:  // 元宵：双灯笼 + 右上圆月
      atmoDrawLantern(76, 72, sway);
      atmoDrawLantern(392, 150, -sway);
      atmoDrawMoon(396, 66, 17, fast, ph);
      break;
    case 3: case 9: {  // 清明柳枝：双侧垂柳
      for (int side = 0; side < 2; side++) {
        float bx = side ? 398 : 68;
        for (int i = 0; i < 6; i++) {
          float a = (side ? 1 : -1) * (0.25f + i * 0.16f) + (fast ? 0 : sinf(ph + i) * 0.04f);
          float x1 = bx + sinf(a) * 46, y1 = 44 + cosf(a) * 52;
          gfx->drawLine((int)bx, 30, (int)x1, (int)y1, atmo565(72, 150, 92));
          aaDisc(x1, y1, 4.5f, i % 2 ? atmo565(96, 190, 120) : atmo565(64, 160, 96));
          aaDisc((bx + x1) / 2, (30 + y1) / 2, 3.4f, atmo565(120, 205, 140));
        }
      }
      break;
    }
    case 10: {  // 端午粽子挂件：双侧三角粽 + 红绳 + 艾叶
      for (int side = 0; side < 2; side++) {
        float cx = side ? 392 : 74, cy = 84 + (fast ? 0 : sinf(ph + side * 3.1f) * 2.0f);
        gfx->drawLine((int)cx, 0, (int)cx, (int)(cy - 24), atmo565(196, 48, 40));
        gfx->fillTriangle(cx, cy - 24, cx - 20, cy + 14, cx + 20, cy + 14, atmo565(52, 140, 82));
        gfx->fillTriangle(cx, cy - 24, cx - 20, cy + 14, cx, cy + 14, atmo565(72, 168, 100));
        gfx->drawLine((int)cx, (int)(cy - 24), (int)cx, (int)(cy + 14), atmo565(240, 230, 180));
        gfx->drawLine((int)(cx - 14), (int)(cy + 2), (int)(cx + 14), (int)(cy + 2), atmo565(226, 64, 52));
        aaDisc(cx, cy - 27, 4, atmo565(226, 64, 52));
      }
      break;
    }
    case 11:  // 中秋：大圆月 + 桂枝
      atmoDrawMoon(390, 92, 27, fast, ph);
      for (int i = 0; i < 5; i++) {
        float x = 70 + i * 9, y = 58 + (i % 2) * 12 + (fast ? 0 : sinf(ph + i) * 1.5f);
        aaDisc(x, y, 4.5f, atmo565(52, 120, 76));
        aaDisc(x + 4, y + 5, 2.6f, atmo565(250, 210, 110));
      }
      gfx->drawLine(58, 44, 112, 78, atmo565(90, 64, 40));
      break;
    case 4: case 12: {  // 国庆：双星 + 红金弧带
      atmoDrawStar(392, 88, 21, atmo565(250, 210, 80));
      atmoDrawStar(74, 80, 14, atmo565(250, 210, 80));
      for (int i = 0; i < 11; i++) {
        float t = i / 10.0f;
        float x = 110 + t * 246;
        float y = 30 + sinf(t * 3.1416f) * 14;
        aaDisc(x, y, 3.2f, i % 2 ? atmo565(226, 64, 52) : atmo565(250, 210, 80));
      }
      break;
    }
    case 5: atmoDrawPine(78, 78, 1.0f); break;   // 松树（兼容旧 id）
    case 8:  // 圣诞：左大松 + 右小松（避右徽）+ 雪地弧
      atmoDrawPine(76, 82, 1.05f);
      atmoDrawPine(398, 168, 0.62f);
      break;
    case 6: {  // 元旦彩带弧 + 金点
      static const uint16_t cols[4] = {0xF800, 0xFD20, 0x07E0, 0x3D9F};
      for (int i = 0; i < 15; i++) {
        float t = i / 14.0f;
        float x = 92 + t * 282;
        float y = 32 + sinf(t * 3.1416f) * 20 + (fast ? 0 : sinf(ph + i * 0.7f) * 2.0f);
        aaDisc(x, y, 4.2f, cols[i % 4]);
        if (i % 3 == 0) aaDisc(x, y + 12, 2.4f, atmo565(250, 210, 80));
      }
      break;
    }
  }
}

// ---- 粒子层（地图页每帧调用）----
static void atmoDrawMapLayer() {
  if (cleanOn) return;
  uint32_t now = millis();
  atmoDrawHang(now);
  if (!atmoParticle || atmoDensity == 0) { atmoLastMs = now; return; }
  if (atmoParticle == 6) {  // 雾：上半屏逐行渐变（远景淡出），强度定浓度
    uint16_t *fb = gfx->getFramebuffer();
    if (!fb) return;
    uint16_t fog = nightOn ? atmo565(90, 100, 118) : atmo565(226, 232, 238);
    int rows = 240;
    for (int y = 0; y < rows; y++) {
      int t = (int)((1.0f - y / (float)rows) * atmoDensity * 1.6f);   // 顶浓底淡，最高约 160/255
      if (t <= 0) continue;
      uint16_t *row = fb + y * LCD_WIDTH;
      for (int x = 0; x < LCD_WIDTH; x++) row[x] = blend565(row[x], fog, t);
    }
    atmoLastMs = now;
    return;
  }
  int cap = (atmoParticle == 1) ? 120 : (atmoParticle == 2 ? 90 : 70);   // 封顶不变：雨120/雪90/其余70
  int count = cap * atmoDensity / 100;
  if (speedKmh > 60) count /= 2;                 // 高速密度减半
  if (count <= 0) { atmoLastMs = now; return; }
  if (!atmoSeeded) {
    for (int i = 0; i < ATMO_MAX; i++) atmoRespawn(atmoPool[i], true);
    atmoSeeded = true;
    atmoLastMs = now;
  }
  float dt = (now - atmoLastMs) / 1000.0f;
  if (dt > 0.1f) dt = 0.1f;                     // 切页回来不跳变
  if (dt < 0) dt = 0;
  atmoLastMs = now;
  uint16_t col;
  switch (atmoParticle) {
    case 1: col = nightOn ? atmo565(120, 150, 190) : atmo565(170, 200, 235); break;
    case 2: col = nightOn ? atmo565(210, 220, 235) : atmo565(255, 255, 255); break;
    case 3: col = atmo565(248, 183, 205); break;   // 花瓣粉
    case 4: col = atmo565(255, 240, 190); break;   // 星尘暖白
    case 5: col = atmo565(250, 205, 80); break;    // 金粉
    case 9: col = atmo565(96, 190, 120); break;    // 柳竹叶
    case 10: col = atmo565(250, 214, 120); break;  // 桂花
    default: col = atmo565(196, 130, 60); break;   // 落叶
  }
  for (int i = 0; i < count; i++) {
    AtmoP &p = atmoPool[i];
    p.x += p.vx * dt;
    p.y += p.vy * dt;
    if (atmoParticle == 2 || atmoParticle == 3 || atmoParticle == 7 || atmoParticle == 8 || atmoParticle == 9 || atmoParticle == 10)
      p.x += sinf(now / 700.0f + p.seed) * 14.0f * dt;   // 摆动
    if (p.y > 472 || p.x < -12 || p.x > 478) { atmoRespawn(p, false); continue; }
    // 中央导航区（车头）避让：距车头 <52px 不画
    float dx = p.x - CX, dy = p.y - MAP_CAR_Y;
    if (dx * dx + dy * dy < 52.0f * 52.0f) continue;
    if (atmoParticle == 1) {
      gfx->drawLine((int)p.x, (int)p.y, (int)(p.x - p.vx * 0.045f), (int)(p.y - p.vy * 0.045f), col);
    } else if (atmoParticle == 8) {   // 彩带：多色小段（按 seed 取色，旋转感靠摆动）
      static const uint16_t cc[5] = {0xF800, 0xFD20, 0x07E0, 0x3D9F, 0xF81F};
      uint16_t c2 = cc[(int)(p.seed * 10) % 5];
      float a = p.seed + now / 500.0f;
      gfx->drawLine((int)(p.x - cosf(a) * 4), (int)(p.y - sinf(a) * 2),
                    (int)(p.x + cosf(a) * 4), (int)(p.y + sinf(a) * 2), c2);
    } else if (atmoParticle == 3 || atmoParticle == 7 || atmoParticle == 9) {
      aaDisc(p.x, p.y, 3.2f, col);
      aaDisc(p.x + 3.0f, p.y + 1.5f, 2.2f, col);
    } else {
      float tw = (atmoParticle == 4 || atmoParticle == 5) ? (0.6f + 0.4f * sinf(now / 300.0f + p.seed)) : 1.0f;
      aaDisc(p.x, p.y, (atmoParticle == 2 ? 2.6f : 2.0f) * tw, col);
    }
  }
}

// ---- 节日车标（musicA.215 精致化，与标准车标同级尺寸 ~36px，不放大遮挡地图）----
// atmoMarker = 节日 id（1春节舞狮 2元宵灯笼 3清明燕子 4端午龙舟 5中秋玉兔 6国庆五角星 7圣诞雪橇 8元旦彩带箭头）
// 底板走 FestivalSkin 节日色 + accent 描边，与胶囊/图标底板联动；语义色锁定。
// 朝向一律朝上（前进方向）：龙舟船头朝前、雪橇俯视对称（旧版侧视像靴子，已重画）。
static bool atmoDrawMarker(float x, float y) {
  if (!festActive() || cleanOn) return false;
  const FestPal &fp = festPal();
  gfx->fillRoundRect((int)x - 20, (int)y - 17, 40, 36, 11, fp.accent);
  gfx->fillRoundRect((int)x - 18, (int)y - 15, 36, 32, 10, fp.plate);
  switch (atmoMarker) {
    case 1: { // 舞狮头：绒毛边+铜镜独角+大眼+獠牙（对照 v2）
      for (int i = 0; i < 10; i++) {
        float a = i * 0.6283f;
        aaDisc(x + cosf(a) * 12.5f, y + sinf(a) * 11.0f, 4.2f, i % 2 ? atmo565(250, 205, 80) : atmo565(246, 240, 220));
      }
      aaDisc(x, y, 12.5f, atmo565(214, 48, 38));
      aaDisc(x, y + 3, 9.0f, atmo565(232, 84, 52));
      gfx->fillTriangle(x, y - 17, x - 4, y - 9, x + 4, y - 9, atmo565(250, 210, 80));  // 独角
      aaDisc(x, y - 10, 3.2f, atmo565(90, 190, 200));                                   // 铜镜
      aaDisc(x - 6, y - 5, 4.6f, atmo565(255, 255, 255)); aaDisc(x + 6, y - 5, 4.6f, atmo565(255, 255, 255));
      aaDisc(x - 6, y - 5, 2.4f, atmo565(25, 25, 30));    aaDisc(x + 6, y - 5, 2.4f, atmo565(25, 25, 30));
      aaDisc(x - 5, y - 6, 1.0f, atmo565(255, 255, 255)); aaDisc(x + 7, y - 6, 1.0f, atmo565(255, 255, 255));
      aaDisc(x, y + 1, 3.4f, atmo565(248, 150, 150));                                   // 鼻
      gfx->fillRoundRect((int)x - 7, (int)y + 6, 14, 6, 3, atmo565(255, 246, 230));      // 牙床
      for (int i = -2; i <= 2; i++) gfx->drawLine((int)(x + i * 3), (int)y + 7, (int)(x + i * 3), (int)y + 11, atmo565(190, 60, 50));
      break;
    }
    case 2: { // 圆灯笼：红本体+金骨+金穗+菱形福位
      gfx->fillRect((int)x - 6, (int)y - 16, 12, 4, atmo565(250, 210, 80));
      aaDisc(x, y - 1, 13.0f, atmo565(214, 48, 38));
      aaDisc(x, y - 1, 10.0f, atmo565(236, 84, 48));
      for (int i = -2; i <= 2; i++)
        gfx->drawLine((int)(x + i * 5), (int)(y - 12), (int)(x + i * 5), (int)(y + 10), atmo565(250, 205, 110));
      gfx->fillTriangle(x, y - 8, x - 5, y - 1, x + 5, y - 1, atmo565(250, 220, 130));
      gfx->fillTriangle(x, y + 6, x - 5, y - 1, x + 5, y - 1, atmo565(250, 220, 130));
      gfx->fillRect((int)x - 6, (int)y + 11, 12, 4, atmo565(250, 210, 80));
      for (int i = -2; i <= 2; i++)
        gfx->drawLine((int)(x + i * 2.5f), (int)y + 15, (int)(x + i * 3.5f), (int)y + 19, atmo565(250, 210, 80));
      break;
    }
    case 3: { // 燕子展翅：双层翼+白腹+红喉+剪尾朝后
      gfx->fillTriangle(x - 2, y - 4, x - 18, y - 10, x - 6, y + 4, atmo565(32, 48, 96));
      gfx->fillTriangle(x + 2, y - 4, x + 18, y - 10, x + 6, y + 4, atmo565(32, 48, 96));
      gfx->fillTriangle(x - 2, y - 2, x - 15, y + 2, x - 5, y + 6, atmo565(56, 84, 140));
      gfx->fillTriangle(x + 2, y - 2, x + 15, y + 2, x + 5, y + 6, atmo565(56, 84, 140));
      aaDisc(x, y + 1, 7.0f, atmo565(44, 66, 120));
      aaDisc(x, y + 4, 4.6f, atmo565(248, 250, 252));            // 白腹
      aaDisc(x, y - 7, 5.0f, atmo565(32, 48, 96));               // 头
      aaDisc(x, y - 4, 2.6f, atmo565(214, 64, 52));              // 红喉
      aaDisc(x - 2, y - 8, 1.1f, atmo565(255, 255, 255)); aaDisc(x + 2, y - 8, 1.1f, atmo565(255, 255, 255));
      gfx->fillTriangle(x, y - 13, x - 2, y - 10, x + 2, y - 10, atmo565(40, 40, 48));  // 喙
      gfx->fillTriangle(x - 2, y + 7, x - 9, y + 17, x - 1, y + 12, atmo565(32, 48, 96));  // 剪尾
      gfx->fillTriangle(x + 2, y + 7, x + 9, y + 17, x + 1, y + 12, atmo565(32, 48, 96));
      break;
    }
    case 4: { // 龙舟俯视：龙头朝前+船身鳞纹+双侧船桨
      for (int i = 0; i < 3; i++) {  // 船桨
        float py = y - 2 + i * 6;
        gfx->drawLine((int)(x - 8), (int)py, (int)(x - 16), (int)(py + 4), atmo565(210, 170, 100));
        gfx->drawLine((int)(x + 8), (int)py, (int)(x + 16), (int)(py + 4), atmo565(210, 170, 100));
      }
      gfx->fillTriangle(x, y - 10, x - 8, y + 4, x + 8, y + 4, atmo565(52, 140, 82));   // 船身前
      gfx->fillTriangle(x - 8, y + 4, x + 8, y + 4, x, y + 16, atmo565(40, 118, 70));   // 船尾
      aaDisc(x, y + 2, 5.5f, atmo565(240, 226, 190));                                  // 舱面
      for (int i = 0; i < 3; i++) aaDisc(x, y - 4 + i * 6, 1.8f, atmo565(226, 64, 52)); // 鼓点
      aaDisc(x, y - 12, 6.5f, atmo565(62, 164, 92));                                   // 龙头
      gfx->fillTriangle(x - 6, y - 18, x - 2, y - 13, x - 7, y - 11, atmo565(250, 210, 80));  // 角
      gfx->fillTriangle(x + 6, y - 18, x + 2, y - 13, x + 7, y - 11, atmo565(250, 210, 80));
      aaDisc(x - 3, y - 13, 2.0f, atmo565(255, 255, 255)); aaDisc(x + 3, y - 13, 2.0f, atmo565(255, 255, 255));
      aaDisc(x - 3, y - 13, 1.0f, atmo565(25, 25, 30));    aaDisc(x + 3, y - 13, 1.0f, atmo565(25, 25, 30));
      aaDisc(x, y - 8, 2.4f, atmo565(226, 64, 52));                                    // 龙鼻
      break;
    }
    case 5: { // 玉兔跃起：长耳+月牙+粉鼻+短尾
      aaDisc(x + 9, y - 8, 8.0f, atmo565(248, 230, 180));        // 月
      aaDisc(x + 13, y - 11, 7.0f, fp.plate);
      gfx->fillTriangle(x - 9, y - 18, x - 4, y - 18, x - 6, y - 4, atmo565(248, 248, 252));
      gfx->fillTriangle(x + 1, y - 18, x + 6, y - 18, x + 3, y - 4, atmo565(248, 248, 252));
      gfx->fillTriangle(x - 7.5f, y - 16, x - 5.5f, y - 16, x - 6.2f, y - 6, atmo565(248, 180, 200));
      gfx->fillTriangle(x + 2.5f, y - 16, x + 4.5f, y - 16, x + 3.2f, y - 6, atmo565(248, 180, 200));
      aaDisc(x - 1, y + 5, 10.5f, atmo565(248, 248, 252));       // 身
      aaDisc(x - 1, y - 2, 7.5f, atmo565(252, 252, 255));        // 头
      aaDisc(x - 4, y - 3, 1.5f, atmo565(40, 40, 52)); aaDisc(x + 2, y - 3, 1.5f, atmo565(40, 40, 52));
      aaDisc(x - 1, y + 1, 1.8f, atmo565(248, 150, 175));        // 鼻
      aaDisc(x - 7, y + 13, 4.0f, atmo565(240, 240, 246));       // 脚
      aaDisc(x + 5, y + 13, 4.0f, atmo565(240, 240, 246));
      aaDisc(x + 9, y + 8, 3.4f, atmo565(255, 255, 255));        // 尾
      break;
    }
    case 6: { // 立体五角星：双色刻面+描边
      float R = 16, r = 6.8f;
      for (int i = 0; i < 5; i++) {
        float a1 = -1.5708f + i * 1.2566f, a2 = a1 + 0.6283f, a3 = a1 + 1.2566f;
        gfx->fillTriangle(x, y, (int)(x + cosf(a1) * R), (int)(y + sinf(a1) * R),
                          (int)(x + cosf(a2) * r), (int)(y + sinf(a2) * r), atmo565(252, 218, 92));
        gfx->fillTriangle(x, y, (int)(x + cosf(a2) * r), (int)(y + sinf(a2) * r),
                          (int)(x + cosf(a3) * R), (int)(y + sinf(a3) * R), atmo565(232, 178, 52));
      }
      aaDisc(x, y, 3.2f, atmo565(255, 240, 180));
      break;
    }
    case 7: { // 圣诞雪橇俯视（重画，杜绝靴子感）：双橇轨前卷+红橇身+礼物袋
      // 橇轨：两条金轨，顶端向前卷起
      for (int sd = -1; sd <= 1; sd += 2) {
        float rx = x + sd * 11;
        gfx->drawLine((int)rx, (int)(y + 14), (int)rx, (int)(y - 8), atmo565(240, 200, 110));
        gfx->drawLine((int)rx, (int)(y - 8), (int)(rx - sd * 3), (int)(y - 14), atmo565(240, 200, 110));
        aaDisc(rx - sd * 3, y - 15, 2.2f, atmo565(250, 220, 140));
        gfx->drawLine((int)rx, (int)(y + 4), (int)(x + sd * 7), (int)(y + 4), atmo565(200, 160, 90));
      }
      // 橇身（俯视船形，前窄后宽）
      gfx->fillTriangle(x, y - 13, x - 8, y + 2, x + 8, y + 2, atmo565(196, 44, 38));
      gfx->fillTriangle(x - 8, y + 2, x + 8, y + 2, x, y + 13, atmo565(172, 34, 32));
      gfx->fillTriangle(x, y - 10, x - 5.5f, y + 1, x + 5.5f, y + 1, atmo565(222, 70, 54));
      // 礼物盒 ×3（十字缎带）
      gfx->fillRect((int)x - 6, (int)y - 8, 7, 7, atmo565(52, 150, 82));
      gfx->drawLine((int)x - 3, (int)y - 8, (int)x - 3, (int)y - 1, atmo565(250, 220, 130));
      gfx->drawLine((int)x - 6, (int)y - 5, (int)x + 1, (int)y - 5, atmo565(250, 220, 130));
      gfx->fillRect((int)x + 1, (int)y - 6, 6, 6, atmo565(250, 205, 80));
      gfx->drawLine((int)x + 4, (int)y - 6, (int)x + 4, (int)y, atmo565(196, 44, 38));
      gfx->fillRect((int)x - 4, (int)y + 2, 8, 7, atmo565(90, 140, 220));
      gfx->drawLine((int)x, (int)y + 2, (int)x, (int)y + 9, atmo565(255, 255, 255));
      gfx->drawLine((int)x - 4, (int)y + 5, (int)x + 4, (int)y + 5, atmo565(255, 255, 255));
      aaDisc(x - 9, y - 12, 2.0f, atmo565(255, 255, 255));   // 雪点
      aaDisc(x + 10, y + 10, 2.0f, atmo565(255, 255, 255));
      break;
    }
    default: { // 元旦彩带箭头：保留导航箭头语义+双侧彩带卷
      gfx->fillTriangle(x, y - 15, x - 11, y + 12, x + 11, y + 12, atmo565(226, 64, 52));
      gfx->fillTriangle(x, y - 15, x - 5, y + 12, x + 5, y + 12, atmo565(250, 205, 80));
      gfx->fillTriangle(x, y - 15, x - 2, y + 12, x + 2, y + 12, atmo565(90, 170, 240));
      aaDisc(x - 14, y - 6, 3.0f, atmo565(90, 200, 120));
      aaDisc(x + 14, y - 6, 3.0f, atmo565(240, 120, 180));
      aaDisc(x - 14, y + 6, 2.6f, atmo565(250, 205, 80));
      aaDisc(x + 14, y + 6, 2.6f, atmo565(90, 170, 240));
      break;
    }
  }
  return true;
}
