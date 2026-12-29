#pragma once
// 路口放大图（bulk type 9 = 全图 / type 10 = 预览）。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// App 侧把高德 driveManager:showCrossImage: 给的位图按昼夜配色、缩到 272×150，
// 量化成索引图，用和栅格地图同一套 nibble RLE 压过来。固件只负责解码 + 贴图。
//
// musicA.28 B 方案：整页接管（A 方案）在圆屏上会切掉导航上下文、上下大片黑边，
// 改成「地图照常 + 上方浮窗」——小地图、转向牌、行程行、车头全都还在，路口图只占上半。
// musicA.223 续作借鉴参考视频：浮窗本已水平居中，改两段式居中 inset——图到先 216x119
// 小窗（不遮中央导航信息），临近路口（navDist<=MAP_NEAR_M=150m）接管放大 248x137
// （约屏宽一半）；读秒大徽让位 crossReady（JunctionOverlay），车道胶囊压 inset 下沿，
// 顶部车速在 inset 上沿 96 之上。源图尺寸不变（全图 272x150/预览 136x75），显示时缩放。
//
// musicA.30 两段式：手机锁屏时 iOS 把 BLE 连接间隔拉到 ~90ms，一片一个连接事件，
// 全图十五六片就要 1.4~2.1 秒。所以 App 先发 136×75 的预览（片数只有 1/4），
// 圆屏 2 倍放大先顶上，全图到了再替换。同时调色板 16 色 → 6 色（4 级灰 + 2 彩色槽）。
//
// musicA.32 昼夜成套：固件本来有 THEMES / THEMES_NIGHT + nightOn（App 按日出日落发 #n,1/0），
// 但路口图一直是「永久夜间」——App 固定灰阶反相 + 深底，固件固定深色投影/描边，
// 白天浅色地图上就贴着一块夜间浮窗。现在 App 按 paletteNight 出两套调色板，
// 固件按 nightOn 切描边色；调色板随包下发，所以协议不用为昼夜改。
//
// 包格式（小端）：
//   'X'(0x58) | ver=1(旧,16 色) 或 2(5 色) | u16 w | u16 h | 16 × u16 RGB565 | RLE
//   调色板永远占 32 字节，ver=2 时只有前 CROSS_PAL_N 个有效，其余填 0。
//   RLE：每字节 低 4 位 = 颜色号，高 4 位 n。n < 15 → 连续 n+1 个；n = 15 → 连续 16+下一字节 个。
//   尺寸决定目标缓冲：272×150 → 全图（type 9）；136×75 → 预览（type 10）。

// 有图、开关打开、正在导航、且没过期 → 这一帧叠路口图浮窗
bool crossReady() {
  // ui.6：大字转向样式不叠路口浮窗。这也是硬约束——crossReady() 会在
  // mapModeActive() 里强制返回 true，不屏蔽就会把大字页挤回地图页。
  if (themeIdx == ST_BIGTURN || isVectorHeroTheme() || isBeelineStyle()) return false;
  if (!crossEnabled || !inNav) return false;
  if (!crossOn && !crossPrevOn) return false;
  unsigned long now = millis();
  if (crossOn && crossAt && now - crossAt > CROSS_HOLD_MS) crossOn = false;
  if (crossPrevOn && crossPrevAt && now - crossPrevAt > CROSS_HOLD_MS) crossPrevOn = false;
  return crossOn || crossPrevOn;
}

// 解包 + RLE 展开。失败不动旧图（宁可继续显示上一张，也不要闪黑）。
// 全图和预览共用这一个解析器，按包里的 w/h 决定写进哪块缓冲、用哪套调色板。
bool parseCross(const uint8_t *b, uint32_t n, int gen) {
  if (n < CROSS_HDR) { Serial.printf("[CROSS] parse: 包太短 %u\n", (unsigned)n); return false; }
  // musicA.35：静默窗只丢「被隐藏那一代」的迟到残包。
  // #CXH 时记下当前显示那张图的 gen；新 gen 一到就说明是下一个路口，立即解禁，
  // 连它随后的全图也照常收。旧版按时间无差别丢 2 秒，会把相邻第二个路口的新图一起杀掉。
  if (crossHideAt && millis() - crossHideAt < CROSS_MUTE_MS) {
    if (crossHiddenGen < 0 || gen == crossHiddenGen) {
      Serial.printf("[CROSS] 已过路口，丢弃同代迟到整包 gen=%d %uB\n", gen, (unsigned)n);
      return false;
    }
    Serial.printf("[CROSS] 新一代路口图 gen=%d（隐藏的是 %d），解除静默\n", gen, crossHiddenGen);
    crossHideAt = 0;
  }
  if (b[0] != 0x58) { Serial.printf("[CROSS] parse: magic 不对 %02X\n", b[0]); return false; }
  const int ver = b[1];
  const int w = (int)rdu16(b + 2), h = (int)rdu16(b + 4);
  const bool full = (w == CROSS_W && h == CROSS_H);
  const bool prev = (w == CROSS_PW && h == CROSS_PH);
  if (!full && !prev) {
    Serial.printf("[CROSS] parse: 尺寸 %dx%d 不认识（全图 %dx%d / 预览 %dx%d）\n",
                  w, h, CROSS_W, CROSS_H, CROSS_PW, CROSS_PH);
    return false;
  }
  if (ver != 1 && ver != CROSS_VER) {
    Serial.printf("[CROSS] parse: 协议版本 %d 不支持（要 1 或 %d）\n", ver, CROSS_VER);
    return false;
  }
  uint8_t *dst = full ? crossIdx : crossPrev;
  if (!dst) { Serial.println("[CROSS] parse: 缓冲未分配"); return false; }
  uint16_t *pal = full ? crossPal : crossPrevPal;
  const int pw = full ? CROSS_W : CROSS_PW;
  const int ph = full ? CROSS_H : CROSS_PH;
  const int totalPx = pw * ph;

  // 审核 #6：先完整校验 RLE（不写显示缓冲、不动调色板），确认整图可解后再提交，
  // 失败时旧图原样保留，不会出现新旧拼接图。
  {
    uint32_t p = CROSS_HDR;
    int k = 0;
    while (p < n && k < totalPx) {
      uint8_t v = b[p++];
      int run = (v >> 4) + 1;
      if ((v >> 4) == 15) { if (p >= n) return false; run = 16 + (int)b[p++]; }
      if (k + run > totalPx) { Serial.printf("[CROSS] parse: RLE 溢出 k=%d run=%d\n", k, run); return false; }
      k += run;
    }
    if (k != totalPx) { Serial.printf("[CROSS] parse: 像素不足 %d/%d\n", k, totalPx); return false; }
  }
  uint16_t palNew[16];
  for (int i = 0; i < 16; i++) palNew[i] = rdu16(b + 6 + i * 2);
  {
    uint32_t p = CROSS_HDR;
    int k = 0;
    while (p < n && k < totalPx) {
      uint8_t v = b[p++];
      int run = (v >> 4) + 1;
      if ((v >> 4) == 15) run = 16 + (int)b[p++];       // 校验已保证不越界
      uint8_t c = v & 15;
      if (c >= (ver == 1 ? 16 : CROSS_PAL_N)) c = 0;    // 越界颜色兜到底色，别去读调色板外
      memset(dst + k, c, run);
      k += run;
    }
  }
  memcpy(pal, palNew, sizeof(palNew));
  // musicA.232：仅对旧版 6 色包（ver==2）保留兼容去饱和；新版真 16 色自适应量化包（ver==1）原色直出不失真
  if (ver == 2) {
    for (int i = 4; i <= 5; i++) {
      uint16_t c = pal[i];
      int r = (c >> 11) << 3, g = ((c >> 5) & 63) << 2, bl = (c & 31) << 3;
      int lum = (r * 299 + g * 587 + bl * 114) / 1000;
      float k = nightOn ? (i == 4 ? 0.72f : 0.55f) : (i == 4 ? 0.62f : 0.42f);
      r = lum + (int)((r - lum) * k); g = lum + (int)((g - lum) * k); bl = lum + (int)((bl - lum) * k);
      pal[i] = (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (bl >> 3));
    }
  }

  lastCrossGen = gen;                 // #CXH 时据此判断「隐藏的是哪一代」
  if (full) {
    crossOn = true; crossAt = millis();
  } else {
    crossPrevOn = true; crossPrevAt = millis();
  }
  Serial.printf("[CROSS] parse ok %s %dx%d %uB ver=%d pal=%04X,%04X,%04X,%04X,%04X,%04X\n",
                full ? "full" : "preview", w, h, (unsigned)n, ver,
                pal[0], pal[1], pal[2], pal[3], pal[4], pal[5]);
  return true;
}

// musicA.223 续作：居中 inset 显示矩形（两段式接管）。
// 临近锁存：一旦 navDist<=MAP_NEAR_M 就保持接管尺寸到本代图隐藏，避免 150m 边界
// 来回抖动尺寸；换一代（lastCrossGen 变）重置。navDist=0（未知/正到路口）按临近算，
// 只有明确 >150m 才用小窗。x 恒居中，y 固定 CROSS_DY 让开顶部车速。
void crossDispRect(int &x, int &y, int &w, int &h) {
  static bool nearLatch = false;
  static int latchGen = -999;
  if (lastCrossGen != latchGen) { latchGen = lastCrossGen; nearLatch = false; }
  if (!crossOn && !crossPrevOn) nearLatch = false;
  if (navDist <= MAP_NEAR_M) nearLatch = true;
  w = nearLatch ? CROSS_DW_NEAR : CROSS_DW_FAR;
  h = nearLatch ? CROSS_DH_NEAR : CROSS_DH_FAR;
  x = (LCD_WIDTH - w) / 2;
  y = CROSS_DY;
}
// 车道胶囊压 inset 下沿（drawCrossLanes/addHudObstacles 共用）
int crossLaneY() {
  int x, y, w, h;
  crossDispRect(x, y, w, h);
  return y + h - 22;
}

// 圆角行内缩：j 是相对 inset 顶部的行号，dh 是 inset 高，返回该行左右各内缩多少
static inline int crossRowInset(int j, int dh) {
  const int R = CROSS_CORNER;
  if (j < R) {
    int dy = R - j;
    return R - (int)sqrtf((float)(R * R - dy * dy));
  }
  if (j >= dh - R) {
    int dy = j - (dh - R - 1);
    return R - (int)sqrtf((float)(R * R - dy * dy));
  }
  return 0;
}

// 源图（全图 272x150 / 预览 136x75）最近邻缩放贴进居中 inset。
// 索引色不做插值；全图略缩小、预览放大 ~1.8 倍，同一套缩放公式。
static void crossBlitScaled(const uint8_t *src, int sw, int sh, const uint16_t *pal) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb || !src) return;
  int rx, ry, rw, rh;
  crossDispRect(rx, ry, rw, rh);
  for (int j = 0; j < rh; j++) {
    int y = ry + j;
    if (y < 0 || y >= LCD_HEIGHT) continue;
    int sy = j * sh / rh;
    if (sy >= sh) sy = sh - 1;
    int inset = crossRowInset(j, rh);
    int x0 = rx + inset, x1 = rx + rw - inset;
    if (x0 < 0) x0 = 0;
    if (x1 > LCD_WIDTH) x1 = LCD_WIDTH;
    if (x1 <= x0) continue;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const uint8_t *srcRow = src + sy * sw;
    for (int x = x0; x < x1; x++) {
      int sx = (x - rx) * sw / rw;
      if (sx >= sw) sx = sw - 1;
      row[x] = pal[srcRow[sx]];
    }
  }
}

void crossBlit() {
  if (crossOn) crossBlitScaled(crossIdx, CROSS_W, CROSS_H, crossPal);            // 有全图就用全图
  else if (crossPrevOn) crossBlitScaled(crossPrev, CROSS_PW, CROSS_PH, crossPrevPal);  // 预览先顶着
}

// musicA.32 轻外框：不再叠两层投影（圆屏 + 橙环 + 矢量底图已经够重，卡片本身要退让）。
// 描边按昼夜切：夜间青绿细边配深色路口图，白天深灰细边配浅色路口图。
// 图的内容和底色由 App 随包下发的 5 色调色板决定，固件这里只负责一条边。
void crossBlitFrame() {
  crossBlit();
  // musicA.232：清透双像素圆角框（夜冷青银 / 昼深石板灰），凸显放大路口卡片轮廓
  const uint16_t edge = nightOn ? 0x6B94 : 0x528A;
  int rx, ry, rw, rh;
  crossDispRect(rx, ry, rw, rh);
  gfx->drawRoundRect(rx - 2, ry - 2, rw + 4, rh + 4, CROSS_CORNER + 2, edge);
  gfx->drawRoundRect(rx - 1, ry - 1, rw + 2, rh + 2, CROSS_CORNER + 1, edge);
}

// 限速牌改挂在浮窗右上角：浮窗模式下顶部中央要给车速和单位让位
void drawCrossCamBadge() {
  if (!hasCam || camLimit <= 0) return;
  int rx, ry, rw, rh;
  crossDispRect(rx, ry, rw, rh);
  const int bx = rx + rw - 12, by = ry + 12;
  bool over = speedKmh >= 0 && speedKmh > camLimit;
  aaDisc(bx, by, 24, C_BLACK);
  aaDisc(bx, by, 22, C_SIGNRED);
  aaDisc(bx, by, 17, C_WHITE);
  String lim = String(camLimit);
  int sz = lim.length() >= 3 ? 2 : 3;
  printCentered(lim, bx, by - 4 * sz, sz, C_BLACK);
  printOutlined(distText(camDist), bx, by + 28, 2, over ? 0xFC10 : C_WHITE);
}

// musicA.28 B 方案：路口图浮窗。小地图/HUD 由 drawMapFrame 正常画完，这里只叠浮窗。
// 车速、km/h、转向牌、行程行沿用地图页布局；musicA.33 起车道胶囊画在卡片下沿（此处最后调用）。
void drawCrossOverlay() {
  static unsigned long loggedAt = 0;
  // 预览和全图各自会刷新时间戳，取较大者做去重键：先打 preview、再打 full
  unsigned long key = crossPrevAt > crossAt ? crossPrevAt : crossAt;
  if (loggedAt != key) {
    loggedAt = key;
    int rx, ry, rw, rh;
    crossDispRect(rx, ry, rw, rh);
    Serial.printf("[CROSS] overlay on (%s %dx%d -> inset %dx%d@%d,%d %s crossAt=%lu prevAt=%lu)\n",
                  crossOn ? "full" : "preview",
                  crossOn ? CROSS_W : CROSS_PW, crossOn ? CROSS_H : CROSS_PH,
                  rw, rh, rx, ry, rw == CROSS_DW_NEAR ? "near-takeover" : "far",
                  crossAt, crossPrevAt);
  }
  crossBlitFrame();
  drawCrossCamBadge();
  drawCrossLanes();              // musicA.33：必须最后画，压住卡片下沿和车头三角尖
}
