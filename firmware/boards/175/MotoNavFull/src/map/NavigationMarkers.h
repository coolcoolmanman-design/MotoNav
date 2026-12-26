#pragma once
// 信号灯标记、转向提示、北向和目的地。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// v3.2 红绿灯直接画在地图上的实际位置（图标始终竖直）；已经开过的不画；
//      下一个红绿灯在 300 米内时，旁边标出距离
// musicA.136：去重叠但必须可见——先画的灯锚点保留；过近的后续灯并入数量徽章（不平均位移、不整簇丢弃）
// musicA.137：地平线以上 / 地网 frustum 外不画；鸟瞰每路口锚点 ≤2（近路口优先）
void drawMapLights(float cx, float cy, float sc, float cs, float sn) {
  if (lightN == 0 || routeFrame != posFrame) return;
  const float minSep = t3dActive ? 22.0f : 16.0f;                      // ≥ 约 1 个图标直径
  const int MAX_DRAWN = t3dActive ? 6 : 12;
  const int MAX_PER_JUNC = t3dActive ? 2 : 12;                         // 鸟瞰：每路口 1–2
  float drawnX[12], drawnY[12], drawnU[12];
  int drawnCount[12];
  int drawnN = 0;
  bool first = true;
  for (int i = 0; i < lightN; i++) {
    if (routeProg >= 0 && lightU[i] <= routeProg + 0.02f) continue;     // 已经过了
    float dx = lightX[i] - cx, dy = lightY[i] - cy;
    float px = CX + sc * (dx * cs - dy * sn), py = MAP_PY - sc * (dx * sn + dy * cs);
    t3dXY(px, py);                                                      // musicA.134 3D 鸟瞰
    bool isNext = first;
    first = false;
    if (t3dActive) {
      // musicA.140：图标画在锚点上方（drawTrafficLight(py-17,30)，含距离文字约 47px），
      // 只判锚点 py 会让整个灯探进雾区/天空。用图标顶端 py-47 判，保证整枚灯落在地网内。
      if (!t3dOnGroundFrustum(px, py - 47.0f)) continue;               // 天空 / 视锥外（按图标顶端）
    } else {
      float ex = px - CX, ey = py - CX;
      if (ex * ex + ey * ey > 196.0f * 196.0f) continue;                // 雷达外面不画
    }
    int hit = -1;
    for (int d = 0; d < drawnN; d++) {
      float ddx = px - drawnX[d], ddy = py - drawnY[d];
      if (ddx * ddx + ddy * ddy < minSep * minSep) { hit = d; break; }
    }
    if (hit >= 0) {
      drawnCount[hit]++;                                                // 并入已画锚点；不挪位置
      continue;
    }
    if (drawnN >= MAX_DRAWN) continue;
    // 同路口（路线参数接近）：鸟瞰最多 2 个锚点，其余并入最近锚点徽章
    if (t3dActive) {
      int junc = -1, juncN = 0;
      float juncBest = 1e18f;
      for (int d = 0; d < drawnN; d++) {
        float du = fabsf(lightU[i] - drawnU[d]);
        if (du > 1.25f) continue;                                       // ~同路口窗
        juncN++;
        float ddx = px - drawnX[d], ddy = py - drawnY[d];
        float d2 = ddx * ddx + ddy * ddy;
        if (d2 < juncBest) { juncBest = d2; junc = d; }
      }
      if (juncN >= MAX_PER_JUNC && junc >= 0) {
        drawnCount[junc]++;
        continue;
      }
    }
    drawnX[drawnN] = px;
    drawnY[drawnN] = py;
    drawnU[drawnN] = lightU[i];
    drawnCount[drawnN] = 1;
    drawTrafficLight(px, py - 17, 30);
    obsAdd(px - 9, py - 34, px + 9, py);
    if (isNext && lightDist >= 0) {
      String t = String(lightDist) + "m";
      printOutlined(t, (int)px + 36, (int)py - 25, 2, C_WHITE);
      float tw = t.length() * 12;
      obsAdd(px + 36 - tw / 2 - 3, py - 27, px + 36 + tw / 2 + 3, py - 7);
    }
    drawnN++;
  }
  for (int d = 0; d < drawnN; d++) {
    if (drawnCount[d] < 2) continue;
    String badge = String(drawnCount[d]);
    printOutlined(badge, (int)drawnX[d] + 16, (int)drawnY[d] - 28, 1, C_WHITE);
    obsAdd(drawnX[d] + 8, drawnY[d] - 34, drawnX[d] + 24, drawnY[d] - 18);
  }
}

// 转向箭头 + 距离（浮在底部）；离路口 150 米内变大，车道放在半透明深色底上
void drawMapBadge() {
  drawBottomScrim();                                   // musicA.217 底部渐变压暗托底（昼夜托白字）
  if (cruiseOn) {                                      // v4.8 巡航：底部只写个“巡航”标记
    printOutlined("CRUISE", CX, 392, 2, C_CYAN);
    return;
  }
  bool isS = navDir == "S";
  bool far = !isS && navDist > STAGE_FAR_M;           // v2.4 远处：先显示直行
  bool nearJ = !isS && navDist <= MAP_NEAR_M;
  bool veryNear = !isS && navDist <= STAGE_NEAR_M;
  uint16_t col = veryNear ? C_ORANGE : C_WHITE;
  String dt = distText(navDist);
  iconHalo = true;
  if (!nearJ) {
    int up = tripOn ? 24 : 0;                          // v3.1 有行程信息时整体上移，下面留一行
    drawBigIconAt((isS || far) ? String("S") : navDir, C_WHITE, 395 - up, 1.0f, CX - 48, 368 - up, 418 - up, 60);
    int sz = dt.length() <= 4 ? 4 : 3;
    printOutlined(dt, CX + 46, (sz == 4 ? 378 : 382) - up, sz, C_WHITE);
    if (tripOn) drawTripLine(404);
  } else {
    const int top = 344;                               // v3.3 车道移到了上面，底部只放箭头和距离
    drawBigIconAt(navDir, col, top + 30, 1.0f, CX - 58, top, top + 60, 84);
    printOutlined(dt, CX + 54, top + 14, dt.length() <= 4 ? 5 : 4, col);
  }
  iconHalo = false;
}

// ---- v2.9 GTA 雷达元素 ----

// 雷达边缘渐暗：半径 r0~r1 之间越往外越暗（最多保留 maxDark/255 的亮度损失）
// v5.7 渐暗查表：每项 = 像素位置 << 8 | 保留亮度（0~255）
uint32_t *vigLut = nullptr;
int vigN = 0;
float vigR0 = -1, vigR1 = -1; int vigMax = -1;

bool buildVignette(float r0, float r1, int maxDark) {
  int cap = (int)(PI * (r1 * r1 - r0 * r0)) + 16 * (int)r1 + 64;
  if (!vigLut) vigLut = (uint32_t *)ps_malloc(sizeof(uint32_t) * cap);
  if (!vigLut) return false;
  vigN = 0;
  float ro2 = r1 * r1;
  for (int y = (int)(CX - r1); y <= (int)(CX + r1); y++) {
    if (y < 0 || y >= LCD_HEIGHT) continue;
    float dy = y + 0.5f - CX, dy2 = dy * dy;
    if (dy2 >= ro2) continue;
    for (int x = max(0, (int)(CX - r1) - 1); x <= min(LCD_WIDTH - 1, (int)(CX + r1) + 1); x++) {
      float dx = x + 0.5f - CX;
      float r = sqrtf(dx * dx + dy2);
      if (r < r0 || r > r1) continue;
      float k = (r - r0) / (r1 - r0);
      int dark = (int)(k * k * maxDark);
      if (dark <= 0 || vigN >= cap) continue;
      vigLut[vigN++] = ((uint32_t)(y * LCD_WIDTH + x) << 8) | (uint32_t)(255 - dark);
    }
  }
  vigR0 = r0; vigR1 = r1; vigMax = maxDark;
  return true;
}

void radarVignette(float r0, float r1, int maxDark) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  if ((vigR0 == r0 && vigR1 == r1 && vigMax == maxDark) || buildVignette(r0, r1, maxDark)) {
    for (int i = 0; i < vigN; i++) {                     // 查表：位置 + 保留多少亮度
      uint32_t e = vigLut[i];
      uint16_t &px = fb[e >> 8];
      uint32_t k = (e & 0xFF) + 1, c = px;
      px = (uint16_t)((((c >> 11) * k >> 8) << 11) | ((((c >> 5) & 63) * k >> 8) << 5) | ((c & 31) * k >> 8));
    }
    return;
  }
  // 内存不够时的老办法
  float ro2 = r1 * r1, ri2 = r0 * r0;
  for (int y = (int)(CX - r1); y <= (int)(CX + r1); y++) {
    if (y < 0 || y >= LCD_HEIGHT) continue;
    float dy = y + 0.5f - CX, dy2 = dy * dy;
    if (dy2 >= ro2) continue;
    float ho = sqrtf(ro2 - dy2), hi = dy2 < ri2 ? sqrtf(ri2 - dy2) : -1;
    uint16_t *row = fb + y * LCD_WIDTH;
    for (int side = 0; side < 2; side++) {
      int xa, xb;
      if (hi < 0) { if (side) break; xa = (int)(CX - ho); xb = (int)(CX + ho); }
      else if (side == 0) { xa = (int)(CX - ho); xb = (int)(CX - hi) + 1; }
      else { xa = (int)(CX + hi); xb = (int)(CX + ho) + 1; }
      xa = max(xa, 0); xb = min(xb, LCD_WIDTH - 1);
      for (int x = xa; x <= xb; x++) {
        float dx = x + 0.5f - CX;
        float r = sqrtf(dx * dx + dy2);
        if (r < r0 || r > r1) continue;
        float k = (r - r0) / (r1 - r0);
        int dark = (int)(k * k * maxDark);
        if (dark > 0) row[x] = blend565(row[x], C_BLACK, dark);
      }
    }
  }
}

// 北向标记：雷达边缘的黑底白色 “N”，位置随车头方向转动
void drawNorth(float hdgDeg) {
  float a = hdgDeg * PI / 180;
  float nx = CX - sinf(a) * 196, ny = CX - cosf(a) * 196;
  obsAdd(nx - 14, ny - 14, nx + 14, ny + 14);                          // v3.8
  aaDisc(nx, ny, 13, C_BLACK);
  aaDisc(nx, ny, 11, 0x2945);
  printCentered("N", (int)nx + 1, (int)ny - 7, 2, C_WHITE);
}

// musicA.226：样式19 左侧圆形指南针小盘（参考视频布局：深底细亮边 + 红白指北针）
void drawPrismCompass(float hdgDeg) {
  const float cx = 86.0f, cy = 228.0f;
  obsAdd(cx - 20, cy - 20, cx + 20, cy + 20);
  aaDisc(cx, cy, 18.0f, nightOn ? 0xCE79 : 0x528A);
  aaDisc(cx, cy, 16.0f, 0x18E3);
  const float a = hdgDeg * PI / 180.0f;
  const float nx = -sinf(a), ny = -cosf(a), px = -ny, py = nx;
  const float L = 11.5f, Wd = 3.2f, T = 9.0f;
  gfx->fillTriangle(cx + nx * L, cy + ny * L, cx + px * Wd, cy + py * Wd, cx - px * Wd, cy - py * Wd, 0xF9C6);
  gfx->fillTriangle(cx - nx * T, cy - ny * T, cx + px * Wd, cy + py * Wd, cx - px * Wd, cy - py * Wd, 0xEF9D);
  gfx->fillCircle(rnd(cx), rnd(cy), 2, 0xFFFF);
}

// musicA.226：样式19 居中半透明缩放视野胶囊（250m–1100m，25m 步进；双击回自动时带绿点）
void drawPrismZoomPill() {
  const float rawM = mapZoomManual ? mapZoomRangeM : (PRISM_ZOOM_REF_PX / fmaxf(0.30f, viewScale));
  int dispM = ((int)lroundf(constrain(rawM, PRISM_ZOOM_MIN_M, PRISM_ZOOM_MAX_M) / 25.0f)) * 25;
  if (dispM < (int)PRISM_ZOOM_MIN_M) dispM = (int)PRISM_ZOOM_MIN_M;
  if (dispM > (int)PRISM_ZOOM_MAX_M) dispM = (int)PRISM_ZOOM_MAX_M;
  const String num = String(dispM);
  const int nw = gaWidth(GA_B, num), mw = gaWidth(GA_F, "m");
  const int dotExtra = mapZoomAutoFlash ? 12 : 0;
  const int tot = dotExtra + nw + 2 + mw;
  const int pw = max(106, tot + 28), ph = 34;
  const int px = CX - pw / 2, py = 201;
  dimRect(px, py, pw, ph, 16, 52);
  int x0 = CX - tot / 2;
  if (mapZoomAutoFlash) {
    aaDisc(x0 + 4, py + ph / 2, 4.0f, 0x3F09);
    x0 += dotExtra;
  }
  const uint16_t col = 0x56FF;   // 亮青蓝 #54DFFF，对齐视频缩放胶囊
  drawGlyphText(GA_B, num, x0, py + 7, col, GA_LEFT);
  drawGlyphText(GA_F, "m", x0 + nw + 2, py + 11, col, GA_LEFT);
}

// 目的地标记：在雷达里就画在实际位置，在外面就贴着边缘指出方向（和游戏里的标记一样）
void drawDestBlip(float cx, float cy, float sc, float cs, float sn) {
  if (routeN < 2 || routeFrame != posFrame) return;
  float dx = routeX[routeN - 1] - cx, dy = routeY[routeN - 1] - cy;
  float sx = sc * (dx * cs - dy * sn), sy = -sc * (dx * sn + dy * cs);   // 相对车头位置
  float px = CX + sx, py = MAP_PY + sy;
  t3dXY(px, py);                                                        // musicA.134 3D 鸟瞰
  float ex = px - CX, ey = py - CX, er = sqrtf(ex * ex + ey * ey);
  const float RMAX = styleIdx() == ST_DRAGON ? 183 : 192;
  bool outside = er > RMAX;
  if (outside) { px = CX + ex / er * RMAX; py = CX + ey / er * RMAX; }
  if (styleIdx() == ST_DRAGON) {
    DragonRadar::drawBall(gfx, (int)px, (int)py);           // musicA.85：边缘已径向夹紧，省 placeEdgeBall
    obsAdd(px - 21, py - 21, px + 21, py + 21); return;
  }
  if (styleIdx() == ST_COMPASS) { drawCompassBlip(px, py, outside); obsAdd(px - 14, py - 14, px + 14, py + 14); return; }
  if (styleIdx() == ST_GTA6) {                                         // musicA.131：粉盘 + 青准星
    aaDisc(px, py, outside ? 8 : 10, TH.blip);
    aaDisc(px, py, outside ? 3 : 4, C_BLOCK);
    if (!outside) {
      const uint16_t ret = nightOn ? (uint16_t)0x46FD : (uint16_t)0x36DC;
      gfx->drawCircle(px, py, 14, ret);
      gfx->drawFastHLine(px - 18, (int)py, 8, ret);
      gfx->drawFastHLine(px + 10, (int)py, 8, ret);
      gfx->drawFastVLine((int)px, py - 18, 8, ret);
      gfx->drawFastVLine((int)px, py + 10, 8, ret);
    }
    obsAdd(px - 16, py - 16, px + 16, py + 16);
    return;
  }
  aaDisc(px, py, outside ? 9 : 11, C_BLACK);
  aaDisc(px, py, outside ? 7 : 9, TH.blip);
  obsAdd(px - 12, py - 12, px + 12, py + 12);                         // v3.8
  if (!outside) aaDisc(px, py, 3, C_BLACK);
}

// v5.0 路程（米）→ 路线上的位置（段号 + 段内比例）
float routeUAt(float m) {
  if (!routeCum || routeN < 2) return 0;
  if (m <= 0) return 0;
  if (m >= routeCum[routeN - 1]) return (float)(routeN - 1);
  int lo = 0, hi = routeN - 1;
  while (hi - lo > 1) { int mid = (lo + hi) / 2; if (routeCum[mid] <= m) lo = mid; else hi = mid; }
  float seg = routeCum[hi] - routeCum[lo];
  return lo + (seg > 0 ? (m - routeCum[lo]) / seg : 0);
}

// v5.0 路况颜色：缓行黄、拥堵红、严重拥堵深红，盖在导航路线上（已经走过的部分不画）
void drawTraffic(float cx, float cy, float sc, float cs, float sn, float viewR, float w0, float w1, float from) {
  if (trafN == 0 || routeN < 2 || routeFrame != posFrame) return;
  for (int i = 0; i < trafN; i++) {
    float a = fmaxf(routeUAt(trafA[i]), from), b = routeUAt(trafB[i]);
    if (b <= a) continue;
    uint16_t c = trafS[i] >= 4 ? 0x9000 : trafS[i] == 3 ? 0xE8E4 : 0xFDA0;
    drawRouteRange(a, b, cx, cy, sc, cs, sn, viewR, w0, w1, C_ROUTE2, c);
  }
}

// v5.0 地图上方/下方的提示条：半透明深色底 + 文字
void drawBanner(const String &t, int y, uint16_t col) {
  int w = t.length() * 12 + 24;
  dimRect(CX - w / 2, y - 6, w, 28, 13, 60);
  printCentered(t, CX, y, 2, col);
}

// v5.0 重新规划中 / 更快路线 / GPS 信号弱（地图模式和大箭头模式都用）
void drawNavHints(int bannerY) {
  unsigned long now = millis();
  if (rerouteAt && now - rerouteAt > 20000) rerouteAt = 0;        // 最多显示 20 秒
  if (fasterAt && now - fasterAt > 30000) fasterAt = 0;           // 更快路线提示 30 秒
  if (rerouteAt) {
    String dots = String("...").substring(0, 1 + (now / 400) % 3);
    drawBanner("REROUTING" + dots, bannerY, C_ORANGE);
  } else if (fasterAt) {
    drawBanner("FASTER ROUTE  -" + String(fasterMin) + "min", bannerY, C_GREEN);
  }
  // musicA.151 样式16 屏蔽 GPS 弱信号图标（参考稿中央只有红绿灯）
  if (gpsWeak && styleIdx() != ST_DAYNIGHT_GLASS) {                                                  // 左上角：橙色 “GPS” 加一条斜杠
    const int gx = CX - 128, gy = 150;
    aaDisc(gx, gy, 19, C_BLACK);
    aaDisc(gx, gy, 17, 0x4208);
    printCentered("GPS", gx + 1, gy - 7, 1, C_ORANGE);
    printCentered("GPS", gx, gy - 7, 1, C_ORANGE);
    gfx->drawLine(gx - 11, gy + 9, gx + 11, gy - 9, C_RED);
    gfx->drawLine(gx - 11, gy + 10, gx + 11, gy - 8, C_RED);
  }
}

// v3.8 顶部车速/测速牌/车道、底部箭头和行程信息、车头箭头占的地方（这些后画，电子眼图标要提前让开）
void addHudObstacles() {
  obsAdd(CX - 15, MAP_CAR_Y - 18, CX + 15, MAP_CAR_Y + 16);                 // 车头箭头
  if (speedKmh >= 0) {
    int sx = hasCam ? CX - 40 : CX;
    obsAdd(sx - 60, 36, sx + 60, 92);                                   // 车速数字 + km/h
    if (hasCam) obsAdd(CX + 52 - 34, 30, CX + 52 + 34, 98);             // 测速牌 + 距离
  }
  if (laneN > 0 && ringActive) {                                    // 与倒计时及车道绘制同步
    if (crossReady()) {                                             // musicA.33：胶囊压在浮窗下沿
      int lw = (int)(fminf(36.0f * CROSS_LANE_H / 32, (float)CROSS_LANE_MAXW / laneN) * laneN);
      const int laneY = crossLaneY();   // musicA.223 续作：随 inset 下沿
      obsAdd(CX - lw / 2 - 9, laneY - 4, CX + lw / 2 + 9, laneY + CROSS_LANE_H + 4);
    } else {
      const int H = 30, MAXW = 210;
      int lw = (int)(fminf(36.0f * H / 32, (float)MAXW / laneN) * laneN);
      int y = hasCam ? 114 : 100;
      obsAdd(CX - lw / 2 - 9, y - 5, CX + lw / 2 + 9, y + H + 5);
    }
  }
  obsAdd(0, 340, LCD_WIDTH, LCD_HEIGHT);                                // 底部箭头、距离、行程信息
}
