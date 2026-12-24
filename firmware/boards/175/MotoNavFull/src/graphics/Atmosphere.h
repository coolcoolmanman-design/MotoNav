#pragma once
// musicA.214 氛围层 MVP：粒子（雨/雪/花瓣/星尘/金粉/雾/落叶）+ 节日挂件（灯笼/圆月/粽叶/星/松树/彩带）。
// 手机算好节日/天气后下发一条 #ATMO,<particle>,<density0-100>,<hang>；固件只渲染，状态存 NVS。
// 层级：drawMapFrame 内 profMark(5) 后、HUD 段前调用，天然在地图/路线/车标之上、全部 HUD 之下。
// 克制：粒子封顶 120（雨）/90（雪），>60km/h 密度减半，清爽模式关闭，路口浮窗时挂件隐藏；
// 交通语义色不参与（粒子/挂件不用红绿灯红绿做大面积色块）。
// 性能：全屏重绘架构下每帧全量画粒子，耗时计入 profMark(11) 段（Q 包末字段，0.1ms/帧）。

#define ATMO_MAX 120
struct AtmoP { float x, y, vx, vy, seed; };
static AtmoP atmoPool[ATMO_MAX];
static uint8_t atmoParticle = 0;    // 0无 1雨 2雪 3花瓣 4星尘 5金粉 6雾 7落叶
static uint8_t atmoDensity = 50;    // 0..100
static uint8_t atmoHang = 0;        // 0无 1灯笼 2圆月 3粽叶 4五角星 5松树 6彩带
static uint32_t atmoLastMs = 0;
static uint32_t atmoRng = 0x9E3779B9u;
static bool atmoSeeded = false;
static uint8_t atmoMarker = 0;   // 节日车标 id（=节日 id，0=标准车标）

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
    default: p.vx = 0; p.vy = 0; break;
  }
}

static void atmoApply(uint8_t particle, uint8_t density, uint8_t hang, bool persist, uint8_t marker = 0) {
  atmoMarker = marker > 8 ? 0 : marker;
  atmoParticle = particle > 7 ? 0 : particle;
  atmoDensity = density > 100 ? 100 : density;
  atmoHang = hang > 6 ? 0 : hang;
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
  if (atmoParticle > 7) atmoParticle = 0;
  if (atmoHang > 6) atmoHang = 0;
}

// ---- 挂件（矢量手画，位置避 HUD：顶角内收）----
static void atmoDrawLantern(float cx, float cy, float sway) {
  float x = cx + sway;
  gfx->drawLine((int)cx, 0, (int)x, (int)(cy - 20), atmo565(150, 40, 30));
  aaDisc(x, cy, 19.0f, atmo565(214, 48, 38));
  aaDisc(x, cy, 12.0f, atmo565(238, 96, 52));
  gfx->fillRect((int)x - 7, (int)cy - 23, 14, 5, atmo565(240, 190, 70));
  gfx->fillRect((int)x - 7, (int)cy + 18, 14, 5, atmo565(240, 190, 70));
  gfx->drawLine((int)x, (int)cy + 23, (int)x, (int)cy + 34, atmo565(240, 190, 70));
}
static void atmoDrawHang(uint32_t now) {
  if (!atmoHang || crossReady()) return;
  bool fast = speedKmh > 60;
  float ph = fast ? 0.0f : (now % 4000) / 4000.0f * 6.283f;   // >60km/h 挂件动画静止
  switch (atmoHang) {
    case 1: {  // 灯笼一对（春节/元宵）
      float sway = sinf(ph) * 3.0f;
      atmoDrawLantern(80, 76, sway);
      atmoDrawLantern(386, 76, -sway);
      break;
    }
    case 2: {  // 圆月（中秋/元宵）：右上，呼吸光晕
      float r = 27.0f + (fast ? 0 : sinf(ph) * 1.5f);
      aaDisc(378, 112, r + 9, atmo565(70, 84, 120));
      aaDisc(378, 112, r, atmo565(246, 232, 190));
      aaDisc(368, 104, 5.0f, atmo565(232, 214, 168));
      aaDisc(388, 122, 4.0f, atmo565(232, 214, 168));
      break;
    }
    case 3: {  // 粽叶（端午/清明柳叶）：左上青绿叶簇
      for (int i = 0; i < 5; i++) {
        float a = -0.9f + i * 0.42f + (fast ? 0 : sinf(ph + i) * 0.05f);
        float x1 = 78 + sinf(a) * 34, y1 = 62 + cosf(a) * 34;
        gfx->fillTriangle(78, 62, (int)(x1 - 6), (int)y1, (int)(x1 + 6), (int)y1,
                          i % 2 ? atmo565(46, 140, 82) : atmo565(72, 170, 96));
      }
      break;
    }
    case 4: {  // 五角星（国庆）：右上单星
      float cx = 382, cy = 96, R = 20, r = 8;
      for (int i = 0; i < 5; i++) {
        float a1 = -1.5708f + i * 1.2566f, a2 = a1 + 0.6283f, a3 = a1 + 1.2566f;
        gfx->fillTriangle(cx, cy, (int)(cx + cosf(a1) * R), (int)(cy + sinf(a1) * R),
                          (int)(cx + cosf(a2) * r), (int)(cy + sinf(a2) * r), atmo565(240, 196, 64));
        gfx->fillTriangle(cx, cy, (int)(cx + cosf(a2) * r), (int)(cy + sinf(a2) * r),
                          (int)(cx + cosf(a3) * R), (int)(cy + sinf(a3) * R), atmo565(240, 196, 64));
      }
      break;
    }
    case 5: {  // 松树（圣诞）：左上
      gfx->fillRect(74, 104, 8, 14, atmo565(110, 72, 40));
      gfx->fillTriangle(78, 34, 52, 78, 104, 78, atmo565(34, 110, 66));
      gfx->fillTriangle(78, 56, 46, 104, 110, 104, atmo565(42, 130, 78));
      aaDisc(78, 32, 4.0f, atmo565(240, 196, 64));
      aaDisc(66, 84, 3.0f, atmo565(220, 60, 60));
      aaDisc(90, 92, 3.0f, atmo565(240, 200, 80));
      break;
    }
    case 6: {  // 彩带（元旦）：顶部弧线彩点
      static const uint16_t cols[4] = {0xF800, 0xFD20, 0x07E0, 0x3D9F};
      for (int i = 0; i < 13; i++) {
        float t = i / 12.0f;
        float x = 96 + t * 274;
        float y = 34 + sinf(t * 3.1416f) * 20 + (fast ? 0 : sinf(ph + i * 0.7f) * 2.0f);
        aaDisc(x, y, 4.0f, cols[i % 4]);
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
  int cap = (atmoParticle == 1) ? 120 : (atmoParticle == 2 ? 90 : 70);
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
    default: col = atmo565(196, 130, 60); break;   // 落叶
  }
  for (int i = 0; i < count; i++) {
    AtmoP &p = atmoPool[i];
    p.x += p.vx * dt;
    p.y += p.vy * dt;
    if (atmoParticle == 2 || atmoParticle == 3 || atmoParticle == 7)
      p.x += sinf(now / 700.0f + p.seed) * 14.0f * dt;   // 摆动
    if (p.y > 472 || p.x < -12 || p.x > 478) { atmoRespawn(p, false); continue; }
    // 中央导航区（车头）避让：距车头 <52px 不画
    float dx = p.x - CX, dy = p.y - MAP_CAR_Y;
    if (dx * dx + dy * dy < 52.0f * 52.0f) continue;
    if (atmoParticle == 1) {
      gfx->drawLine((int)p.x, (int)p.y, (int)(p.x - p.vx * 0.045f), (int)(p.y - p.vy * 0.045f), col);
    } else if (atmoParticle == 3 || atmoParticle == 7) {
      aaDisc(p.x, p.y, 3.2f, col);
      aaDisc(p.x + 3.0f, p.y + 1.5f, 2.2f, col);
    } else {
      float tw = (atmoParticle == 4 || atmoParticle == 5) ? (0.6f + 0.4f * sinf(now / 300.0f + p.seed)) : 1.0f;
      aaDisc(p.x, p.y, (atmoParticle == 2 ? 2.6f : 2.0f) * tw, col);
    }
  }
}

// ---- 节日车标（musicA.214，与标准车标同级尺寸 ~36px，不放大遮挡地图）----
// atmoMarker = 节日 id（1春节舞狮 2元宵灯笼 3清明燕子 4端午龙舟 5中秋玉兔 6国庆五角星 7圣诞雪橇 8元旦彩带箭头）
// 图标底板/胶囊联动：车标下垫节日色小底板 +  accent 弧，语义色（红绿灯/限速）不参与。
static bool atmoDrawMarker(float x, float y) {
  if (!atmoMarker || cleanOn) return false;
  static const uint16_t plate[9] = {0, 0xC8A8, 0xC8A8, 0x2C6B, 0x2C6B, 0x3A6F, 0xC8A8, 0x2C6B, 0xC8A8};
  gfx->fillRoundRect((int)x - 19, (int)y - 14, 38, 30, 9, plate[atmoMarker]);
  gfx->drawRoundRect((int)x - 19, (int)y - 14, 38, 30, 9, atmo565(255, 220, 130));
  switch (atmoMarker) {
    case 1: { // 舞狮头：红金圆头+白眉+独角
      aaDisc(x, y, 13, atmo565(214, 48, 38));
      aaDisc(x - 6, y - 4, 4, atmo565(255, 255, 255));
      aaDisc(x + 6, y - 4, 4, atmo565(255, 255, 255));
      aaDisc(x - 6, y - 4, 2, atmo565(30, 30, 30));
      aaDisc(x + 6, y - 4, 2, atmo565(30, 30, 30));
      gfx->fillTriangle(x, y - 20, x - 4, y - 11, x + 4, y - 11, atmo565(240, 196, 64));
      aaDisc(x, y + 6, 4, atmo565(255, 240, 210));
      break;
    }
    case 2: { // 灯笼
      aaDisc(x, y, 12, atmo565(220, 60, 44));
      aaDisc(x, y, 7, atmo565(248, 170, 70));
      gfx->fillRect((int)x - 6, (int)y - 16, 12, 4, atmo565(240, 196, 64));
      gfx->drawLine((int)x, (int)y + 12, (int)x, (int)y + 18, atmo565(240, 196, 64));
      break;
    }
    case 3: { // 燕子：深蓝双翼+剪尾
      gfx->fillTriangle(x, y - 10, x - 17, y + 2, x - 3, y + 3, atmo565(40, 60, 110));
      gfx->fillTriangle(x, y - 10, x + 17, y + 2, x + 3, y + 3, atmo565(40, 60, 110));
      aaDisc(x, y - 2, 6, atmo565(60, 90, 150));
      gfx->fillTriangle(x - 2, y + 6, x - 8, y + 16, x, y + 10, atmo565(40, 60, 110));
      gfx->fillTriangle(x + 2, y + 6, x + 8, y + 16, x, y + 10, atmo565(40, 60, 110));
      break;
    }
    case 4: { // 龙舟（简化：船身+龙头+2 桨）
      gfx->fillTriangle(x - 17, y + 4, x + 17, y + 4, x + 11, y + 12, atmo565(150, 96, 44));
      gfx->fillTriangle(x - 17, y + 4, x - 11, y + 12, x + 11, y + 12, atmo565(120, 74, 34));
      aaDisc(x + 14, y - 4, 6, atmo565(46, 150, 82));
      gfx->fillTriangle(x + 14, y - 13, x + 10, y - 6, x + 18, y - 6, atmo565(240, 196, 64));
      gfx->drawLine((int)x - 6, (int)y, (int)x - 10, (int)y + 10, atmo565(200, 160, 90));
      gfx->drawLine((int)x + 4, (int)y, (int)x, (int)y + 10, atmo565(200, 160, 90));
      break;
    }
    case 5: { // 玉兔：白身+长耳
      gfx->fillTriangle(x - 8, y - 18, x - 3, y - 18, x - 5, y - 4, atmo565(245, 245, 250));
      gfx->fillTriangle(x + 3, y - 18, x + 8, y - 18, x + 5, y - 4, atmo565(245, 245, 250));
      aaDisc(x, y + 2, 11, atmo565(245, 245, 250));
      aaDisc(x - 4, y, 1.8f, atmo565(40, 40, 50));
      aaDisc(x + 4, y, 1.8f, atmo565(40, 40, 50));
      aaDisc(x, y + 5, 2.2f, atmo565(248, 170, 190));
      break;
    }
    case 6: { // 五角星
      float R = 15, r = 6;
      for (int i = 0; i < 5; i++) {
        float a1 = -1.5708f + i * 1.2566f, a2 = a1 + 0.6283f, a3 = a1 + 1.2566f;
        gfx->fillTriangle(x, y, (int)(x + cosf(a1) * R), (int)(y + sinf(a1) * R),
                          (int)(x + cosf(a2) * r), (int)(y + sinf(a2) * r), atmo565(250, 205, 64));
        gfx->fillTriangle(x, y, (int)(x + cosf(a2) * r), (int)(y + sinf(a2) * r),
                          (int)(x + cosf(a3) * R), (int)(y + sinf(a3) * R), atmo565(250, 205, 64));
      }
      break;
    }
    case 7: { // 雪橇（简化：橇身+2 礼物盒）
      gfx->drawLine((int)x - 16, (int)y + 11, (int)x + 14, (int)y + 11, atmo565(220, 180, 90));
      gfx->fillTriangle(x - 14, y + 2, x + 12, y + 2, x + 8, y + 10, atmo565(190, 50, 44));
      gfx->fillRect((int)x - 10, (int)y - 8, 10, 10, atmo565(52, 150, 82));
      gfx->fillRect((int)x + 2, (int)y - 6, 9, 8, atmo565(240, 196, 64));
      break;
    }
    default: { // 元旦：彩带箭头（保留导航箭头语义）
      gfx->fillTriangle(x, y - 15, x - 11, y + 11, x + 11, y + 11, atmo565(230, 70, 60));
      gfx->fillTriangle(x, y - 15, x - 5, y + 11, x + 5, y + 11, atmo565(250, 205, 64));
      break;
    }
  }
  return true;
}
