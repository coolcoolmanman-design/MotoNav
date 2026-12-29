#pragma once
// 地图帧组合及帧率统计。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// v5.8 分步计时（微秒累计，每 2 秒发一次）
#define PROF_N 12   // musicA.214：段 11 = 氛围层耗时（Q 包末字段）
uint32_t profAcc[PROF_N];
uint32_t profT = 0;
static inline void profMark(int i) { uint32_t n = micros(); profAcc[i] += n - profT; profT = n; crumb((uint32_t)i); }   // musicA.143：同时记重启面包屑

// musicA.242：Beeline 极简黑白线稿导航两档切换（0 纯净极简 / 1 路名读秒轻增强）与专属 HUD
void beelineHandleCmd(const String &m) {
  int v = m.substring(5).toInt();
  uint8_t nm = (v != 0) ? 1 : 0;
  if (nm != beelineMode) {
    beelineMode = nm;
    Preferences pr;
    if (pr.begin("motonav", false)) { pr.putUChar("bee_mode", beelineMode); pr.end(); }
  }
  beelineToastUntil = millis() + 1800UL;
  pendingBeeAck = "BEE," + String((int)beelineMode);
  navDirty = true;
}

static void drawBeelineChevron(int cx, int cy) {
  // 纯白 Beeline 锐利三角车标 + 深黑细描边（高对比不喧宾夺主）
  gfx->fillTriangle(cx, cy - 18, cx - 15, cy + 14, cx, cy + 7, 0x0000);
  gfx->fillTriangle(cx, cy - 18, cx + 15, cy + 14, cx, cy + 7, 0x0000);
  gfx->fillTriangle(cx, cy - 15, cx - 12, cy + 11, cx, cy + 5, C_WHITE);
  gfx->fillTriangle(cx, cy - 15, cx + 12, cy + 11, cx, cy + 5, 0xDEFB);
}

// musicA.245：极速环带弦段扫描外圈进度弧（仅扫 ~4,500 环形像素，零 atan2f/每像素 sqrtf，<0.5ms 替代 50ms wfSdfArc！）
static void __attribute__((optimize("O3"))) beeDrawOuterArc(float frac, uint16_t trackCol, uint16_t fgCol, bool fullCircle) {
  uint16_t *fb = gfx->getFramebuffer();
  if (!fb) return;
  const float rIn = 226.5f, rOut = 230.5f;
  const float rIn2 = rIn * rIn, rOut2 = rOut * rOut;
  const bool halfOrLess = (!fullCircle && frac <= 0.5f);
  const float ang = constrain(frac, 0.0f, 1.0f) * (2.0f * (float)PI);
  const float ux = sinf(ang), uy = -cosf(ang);
  for (int y = 0; y < LCD_HEIGHT; y++) {
    const float dy = (float)(y - CX);
    const float dy2 = dy * dy;
    if (dy2 > rOut2) continue;
    const int xo = (int)sqrtf(rOut2 - dy2);
    const int xi = (dy2 < rIn2) ? (int)sqrtf(rIn2 - dy2) : 0;
    uint16_t *row = fb + (size_t)y * LCD_WIDTH;
    const int l0 = max(0, CX - xo), l1 = max(0, CX - xi);
    const int r0 = min(LCD_WIDTH - 1, CX + xi), r1 = min(LCD_WIDTH - 1, CX + xo);
    auto paintSpan = [&](int xa, int xb) {
      for (int x = xa; x <= xb; x++) {
        const float dx = (float)(x - CX);
        const float d2 = dx * dx + dy2;
        if (d2 < rIn2 || d2 > rOut2) continue;
        bool on = fullCircle;
        if (!on) {
          const float cross = ux * dy - uy * dx;
          on = halfOrLess ? (dx >= 0.0f && cross <= 0.0f) : (dx >= 0.0f || cross <= 0.0f);
        }
        row[x] = on ? fgCol : trackCol;
      }
    };
    if (xi == 0) {
      paintSpan(l0, r1);
    } else {
      paintSpan(l0, l1);
      paintSpan(r0, r1);
    }
  }
}

void drawBeelineHud() {
  unsigned long now = millis();
  // 1. 仅对底部巨幅转向/距离居中紧致区做轻羽化（路网已在 rasterBeelineRows 双核融合淡出，此处仅柔化穿过文字的白路线，<0.4ms）
  uint16_t *fb = gfx->getFramebuffer();
  if (fb) {
    const int y0 = 326, y1 = 428, x0 = CX - 134, x1 = CX + 134;
    for (int y = y0; y < y1; y++) {
      uint32_t t = (uint32_t)(y - y0) * 255u / (uint32_t)(y1 - y0);
      uint32_t k = 255u - ((228u * t) >> 8);
      uint16_t *row = fb + (size_t)y * LCD_WIDTH;
      for (int x = x0; x <= x1; x++) {
        uint16_t c = row[x];
        if (!c) continue;
        row[x] = (uint16_t)(((((c >> 11) & 31) * k >> 8) << 11) |
                            ((((c >> 5) & 63) * k >> 8) << 5) |
                            (((c & 31) * k) >> 8));
      }
    }
  }

  // 2. 极细外圈纯白进度弧（<0.5ms 弦段扫环，替代 50ms 全屏 wfSdfArc）
  const bool over = hasCam && camLimit > 0 && speedKmh > camLimit;
  const float tp = ringActive ? -1.0f : tripFrac();
  if (over) {
    beeDrawOuterArc(1.0f, 0xF800, 0xF800, true);
  } else if (ringActive) {
    uint16_t ac = (navDist <= STAGE_NEAR_M) ? (uint16_t)0xFDA0 : C_WHITE;
    beeDrawOuterArc(constrain(ringShown, 0.02f, 1.0f), 0x18E3, ac, false);
  } else if (tp >= 0.0f) {
    beeDrawOuterArc(constrain(tp, 0.02f, 1.0f), 0x18E3, C_WHITE, false);
  }

  // 3. 模式 B（轻增强）：顶部极淡暗灰路名胶囊 + 临近路口极简车道
  if (beelineMode == 1) {
    if (imgs[0].show && imgs[0].showW > 0) {
      int pw = min(244, (int)imgs[0].showW + 28);
      int ph = max(30, (int)imgs[0].showH + 10);
      wfFillGlassRect(CX - pw / 2, 22, pw, ph, ph / 2, 0x0841, 214, 0x39E7);
      drawTextImgC(0, 22 + (ph - (int)imgs[0].showH) / 2, 0xF0, C_WHITE);
    }
    if (laneN > 0 && ringActive) {
      drawLanesAt(CX, 64, 176, 26);
    }
  }

  // 4. 底部悬浮巨幅黑白转向 + 距离（纯净极简核心视觉，取消 5× iconHalo 冗余重画）
  const bool enhanced = (beelineMode == 1);
  if (cruiseOn) {
    int sp = speedKmh >= 0 ? speedKmh : 0;
    char sb[16]; snprintf(sb, sizeof(sb), "%d", sp);
    wfScaledTextC(GA_X, sb, CX, 354, 0.88f, 0.88f, C_WHITE, true);
    wfTextC(WF_F12, "CRUISE  km/h", CX, 404, 0x9CF3);
  } else {
    const bool isS = (navDir == "S");
    const bool far = !isS && navDist > STAGE_FAR_M;
    const bool veryNear = !isS && navDist <= STAGE_NEAR_M;
    const uint16_t col = veryNear ? (uint16_t)0xFDA0 : C_WHITE;
    const int baseY = enhanced ? 350 : 368;
    String dirSym = (isS || far) ? String("S") : navDir;
    iconHalo = false;
    drawBigIconAt(dirSym, col, baseY + 18, 0.92f, CX - 66, baseY - 12, baseY + 42, 68);

    String dt = distText(navDist);
    // 格式化 "120m" → "120 m", "1.4km" → "1.4 km" 呈现极致排版呼吸感
    String num = dt, unit = "";
    if (dt.endsWith("km"))     { num = dt.substring(0, dt.length() - 2); unit = "km"; }
    else if (dt.endsWith("m")) { num = dt.substring(0, dt.length() - 1); unit = "m"; }
    if (num.length() <= 4) {
      wfScaledTextC(GA_X, num.c_str(), CX + 22, baseY + 14, 0.68f, 0.68f, col, true);
      wfTextC(WF_F18, unit, CX + 22 + (int)num.length() * 17 + 16, baseY + 24, 0x9CF3);
    } else {
      wfTextC(WF_F24, dt, CX + 36, baseY + 16, col, true);
    }

    // 模式 B（轻增强）底部极简次级信息：车速 · 剩余里程（白字微灰，绝不抢主视线）
    if (enhanced) {
      char foot[32];
      int sp = speedKmh >= 0 ? speedKmh : 0;
      if (tripOn && tripRemainM > 0) {
        String rem = tripRemainM >= 100000 ? (String(tripRemainM / 1000) + "km") : distText(tripRemainM);
        snprintf(foot, sizeof(foot), "%d km/h  *  %s", sp, rem.c_str());
      } else {
        snprintf(foot, sizeof(foot), "%d km/h", sp);
      }
      wfTextC(WF_F12, String(foot), CX, 412, 0x9CF3);
    }
  }

  // 5. 双击切换档位时的 1.8s 极简反馈胶囊
  if (beelineToastUntil && (long)(beelineToastUntil - now) > 0) {
    wfFillGlassRect(CX - 94, 108, 188, 34, 17, 0x0841, 236, C_WHITE);
    wfTextC(WF_F12, beelineMode ? "MODE B: ENHANCED" : "MODE A: PURE MINIMAL", CX, 125, C_WHITE);
  }
}

void drawMapFrame() {
  crumb(200); crumbFrames++; crumbHeap();                // musicA.143：重启面包屑
  unsigned long t = millis();
  lastMapDraw = t;
  frameIsMap = true;
  // musicA.28 B 方案：有路口图时不再整页接管，地图照常画，最后把浮窗叠上去（见函数末尾）
  // 位置：按车速和转弯速度往前推算（v6.7 沿弧线，再加一点提前量），让画面连续移动、少“慢半拍”
  float cx, cy, hPred;
  predictPose(t, leadMs / 1000.0f, cx, cy, hPred);
  viewTargetHdg = hPred;
  if (corrAt) {                                         // v2.6 平滑修正
    float f = fmaxf(0, 1 - (t - corrAt) / 400.0f);
    cx += corrX * f; cy += corrY * f;
  }
  // 朝向平滑转动，缩放跟车速（越快看得越远）
  if (!viewInit) { viewHdg = hPred; viewInit = true; }
  float dh = hPred - viewHdg;
  while (dh > 180) dh -= 360;
  while (dh < -180) dh += 360;
  // v3.7 按时间平滑转动（和帧率无关）：时间常数 0.35 秒，最快每秒转 70 度。
  //      每一帧之间画面变化更小、更均匀，转弯时的撕裂感会轻很多（这块板子没接屏幕的刷新同步信号，
  //      没法从硬件上完全消除撕裂，只能让相邻两帧尽量接近）
  static unsigned long lastViewAt = 0;
  float vdt = lastViewAt ? (t - lastViewAt) / 1000.0f : 0.05f;
  lastViewAt = t;
  if (vdt > 0.25f) vdt = 0.25f;
  const bool fastRot = isPrismStyle() || isGlassStyle() || isBeelineStyle();
  const float hTau = fastRot ? 0.15f : 0.22f;
  float hstep = dh * (1.0f - expf(-vdt / hTau));        // musicA.229/230：推屏已消除撕裂，样式 16/17/19 均启用 0.15s 快速平滑转弯（90° 约 0.8s）
  float hmax = fastRot ? fminf(150.0f * vdt, 14.0f) : fminf(70.0f * vdt, 3.5f);
  if (hstep > hmax) hstep = hmax;
  if (hstep < -hmax) hstep = -hmax;
  viewHdg += hstep;
  const bool dragon = styleIdx() == ST_DRAGON;
  // musicA.10 sticky + musicA.11 视口覆盖门闸：帧对齐优先；错帧仅当瓦片仍盖住视口。
  float scGuess = viewScale > 0.05f ? viewScale : 0.55f;
  bool vecOK = !dragon && mapValid && (mapFrame == posFrame);
  // musicA.150：样式16 只要手上有瓦片就一直铺（ sticky 不再要求「整视口在瓦片内」）——
  // 车驶出瓦片后由 rasterRows3D 把边界色向外延伸并渐隐，而不是整块地图消失（.149 实机「瓦片一会儿就没了」）。
  const bool dnGlass = isGlassStyle();
  const bool prism3d = isPrismStyle();
  const bool beeline = isBeelineStyle();
  const bool sticky3d = dnGlass || prism3d || beeline;
  // musicA.151/226/242：样式16/19/20 只要在 6h sticky 窗内就一直铺。
  bool rasFrameOK = !dragon && rasterValid && (sticky3d || rasterFrame == posFrame);
  bool rasStickyOK = !dragon && rasterValid && !rasFrameOK &&
                     (sticky3d ? (millis() - rasterAt < 21600000UL) : rasterCoversView(cx, cy, scGuess));
  bool rasOK = rasFrameOK || rasStickyOK;
  // musicA.151/226：样式16/19 不透矢量底图；样式20 Beeline 允许栅格优先、无栅格时走矢量细路网
  bool useRaster = rasOK && ((dnGlass || prism3d) || !vecOK || rasterAt >= vectorAt);   // v2.5 两种都有时用最新收到的
  {                                                     // musicA.134 3D 鸟瞰：带网格/特效的风格仍是平面，不开透视
    const int st3 = styleIdx();
    // style 15/19 自动开；也接受 "#3D,1"（其它可用透视的风格）
    // musicA.147c：样式16「昼夜通透」必须是透视视角（参考图/视频都是斜俯视，楼块有厚度），不能再走 90° 正俯视
    const bool want3d = t3dOn || themeIdx == ST_VECTOR_3D_BIRDSEYE || isGlassStyle() || prism3d;
    t3dActive = want3d && st3 != ST_DRAGON && st3 != ST_MINIMAL && st3 != ST_BEELINE &&
                st3 != ST_BLUEPRINT && st3 != ST_RADAR && st3 != ST_COMPASS && st3 != ST_PIXEL;
    if (t3dActive) t3dSyncBg();
  }
  const bool p3dOn = p3dModeOn();                       // musicA.168：原生 3D 底图开着 → 瓦片不参与绘制（与瓦片开关独立）
  // musicA.195：样式16/17/18 前台有可用 M04 3D 语义帧时接管（mfcHas=true，关 t3dActive）；
  // 退后台 M04 过期后 mfcHas=false：样式16/17 保持 t3dActive=true 和 useRaster=true，100% 沿用现有 3D 斜俯视 2D 瓦片效果！
  const bool mfcHas = isMapfcStyle() && mfcUsableAt(cx, cy);
  const bool mfcOn = (themeIdx == ST_MAPFC) || mfcHas;
  if (p3dOn || mfcOn) useRaster = false;
  // musicA.196：样式16/17 前台也保持 t3dActive=true（鸟瞰透视视角与后台 100% 统一），只有样式18 关闭 t3dActive
  if (themeIdx == ST_MAPFC) t3dActive = false;
  // 路线/幽灵仍要求 frame 对齐，避免串进上一次导航的线。
  const bool routeOK = !cruiseOn && routeN > 1 && routeFrame == posFrame;
  // 图片地图每像素 2 米，放太大会显得粗糙；musicA.235 高清 2m/px 卫星图放宽上限至 0.72f 呈现更清晰细节
  const float rasMaxS = (rasHasPal && rasMpp > 0.01f && rasMpp <= 2.1f) ? 0.72f : 0.6f;
  float speedS = constrain(0.85f - posKmh * 0.006f, 0.38f, useRaster ? rasMaxS : 0.85f);
  // musicA.80 Option A · 微远推：导航/巡航会话 + 开关开 + 低速延时进入；
  // viewScale 在近端(停车跟车) ↔ 微远端之间 3–20s 呼吸；起步立刻交回车速公式；等待态藏网格。
  static bool rlWait = false;
  static unsigned long rlStillSince = 0;
  static unsigned long rlPhaseAt = 0;
  const bool rlSession = rlZoomOn && inNav;          // 巡航也会置 inNav
  const bool rlStill = posKmh < 2.5f;
  const bool rlMoving = posKmh > 4.0f;
  if (!rlSession || rlMoving) {
    rlWait = false;
    rlStillSince = 0;
  } else if (rlStill) {
    if (!rlStillSince) rlStillSince = t;
    if (!rlWait && (t - rlStillSince) >= 3000ul) {
      rlWait = true;
      rlPhaseAt = t;
    }
  } else {
    rlStillSince = 0;                                // 蠕行未达退出阈值：重置进入计时
  }
  float targetS = speedS;
  if (rlWait) {
    const float nearS = constrain(0.85f, 0.38f, useRaster ? 0.6f : 0.85f);
    const float farS = fmaxf(0.38f, nearS - 0.08f);  // 微远推振幅
    const float period = 10.0f;                      // 呼吸周期 10s（落在 3–20s）
    float phase = (t - rlPhaseAt) / 1000.0f;
    float wave = 0.5f + 0.5f * sinf(phase * (2.0f * PI / period));
    targetS = nearS + (farS - nearS) * wave;
  }
  // musicA.139 等红灯平视化：样式15/3D 鸟瞰下，停稳 5 秒把倾斜系数平滑降到 0.02（≈平面），
  // 同时放大 1.25x 看清路口；起步（>4km/h）立即平滑恢复到全 3D。植被/楼块/路线共用 t3dBlend。
  static unsigned long birdStillSince = 0;
  const bool birdFlatAvail = t3dActive && inNav && !prism3d; // 样式19 停车/巡航恒保持立体 3D，不压平
  const bool birdStill = birdFlatAvail && posKmh >= 0 && posKmh < 2.0f;
  if (!birdStill) birdStillSince = 0;
  else if (!birdStillSince) birdStillSince = t;
  const bool birdShouldFlat = birdStillSince && (t - birdStillSince) >= 5000ul;
  {
    const float tgt = birdShouldFlat ? T3D_BLEND_MIN : 1.0f;
    const float tau = birdShouldFlat ? 0.9f : 0.55f;    // 切平视稍慢、起步回 3D 稍快，都无跳变
    t3dBlend += (tgt - t3dBlend) * (1.0f - expf(-vdt / tau));
    if (t3dBlend < T3D_BLEND_MIN) t3dBlend = T3D_BLEND_MIN;
    if (t3dBlend > 1.0f) t3dBlend = 1.0f;
  }
  if (t3dActive) targetS *= 1.0f + 0.25f * (1.0f - t3dBlend);   // 平视态放大 1.25x
  {                                                     // musicA.142：高架悬浮高度平滑（上桥略缓、下桥略快）
    const float tgtE = elevTgtPx();
    const float tauE = tgtE > elevCur ? 0.55f : 0.40f;
    elevCur += (tgtE - elevCur) * (1.0f - expf(-vdt / tauE));
    if (elevCur < 0.05f) elevCur = 0.0f;
  }
  // 等待态用稍慢平滑（~2.0s）减轻眩晕；退出交回车速公式仍用 1.2s
  float zoomTau = rlWait ? 2.0f : 1.2f;
  if (prism3d) {
    if (mapZoomManual) {
      targetS = PRISM_ZOOM_REF_PX / constrain(mapZoomRangeM, PRISM_ZOOM_MIN_M, PRISM_ZOOM_MAX_M);
      zoomTau = mapZoomGesture ? 0.08f : 0.22f;         // 单指拖动缩放即时跟手，松手平滑定格
    } else {
      const float autoRangeM = constrain(450.0f + posKmh * 4.2f, 350.0f, 950.0f);
      targetS = PRISM_ZOOM_REF_PX / autoRangeM;
      if (mapZoomAutoFlash && mapZoomHudUntil && (long)(t - mapZoomHudUntil) < 0) zoomTau = 0.25f;
    }
  }
  viewScale += (targetS - viewScale) * (1.0f - expf(-vdt / zoomTau));
  if (p3dOn) {                                          // musicA.168：P3D 帧与 3D 几何（缩放、倾斜）绑定，生效时锁住
    if (p3dHasFrame()) viewScale = p3dSc;
    t3dBlend = 1.0f;
  }
  if (mfcHas) {                                         // musicA.221：样式16/17 鸟瞰 0.90→0.68 px/m（近景线性尺寸 -24%，与后台 2D speedS 上限 0.6 更接近、前后台切换跳变小；手机 1.1m/px+cf150 时帧顶约 y=195，其上由 2D 底图+雾接续）；样式18 原生 1:1
    viewScale = isGlassStyle() ? ((mfcCur.h.tok == 2) ? 0.98f : 0.88f) : (1.0f / 0.65f);   // musicA.225 海外 mm901 sc0.88 帧只盖420/466屏宽、远景~210px 露2D蓝底；海外0.98盖满屏宽，国内0.88不变防回归
  }
  float sc = viewScale, hs = viewHdg * PI / 180, cs = cosf(hs), sn = sinf(hs);
  float viewR = (CX + (MAP_PY - CX) + 30) / sc;
  if (t3dActive) viewR *= 1.9f;                         // musicA.134 透视能看到更远，路线/路网剔除半径放大

  float wk = prism3d ? constrain(0.65f + 0.45f * (sc / 0.75f), 0.75f, 1.55f)
                     : ((mfcHas && !isGlassStyle()) ? 1.15f : (sc / 0.6f));
  profT = micros();
  // 先铺主题陆地，避免瓦片外/未写像素残留纯黑弧（平切上方发黑）。
  // musicA.138：3D 鸟瞰且有位图时，背景由 rasterRows3D 在逐行遍历里一次写完（同为 T3D_FILL），
  // 跳过这次整屏填充，省掉第二遍 466² 写入；没有位图时仍按原路径铺底。
  // musicA.163：P3D（高德原生 3D 底图）可用时，即使没有普通瓦片也要走底图绘制

  // 样式16/17 有 M04 但无合格栅格（rasOK=false）时融合路径不跑，M04 只写圆内行段，
  // 必须先整屏填底色，否则圆外四角残留上一帧。
  // musicA.245：Beeline 且有合格栅格时，rasterBeelineRows 会整屏重写全部 466 行（含纯黑圆外），跳过冗余 fillScreen 省 7ms PSRAM 写
  if (!(beeline && rasOK && rasterValid) &&
      (!t3dActive || (!useRaster && !p3dOn && !mfcOn) || (mfcOn && isGlassStyle() && !rasOK)))
    gfx->fillScreen(t3dActive ? T3D_FILL : C_BLOCK);
  if (useRaster || p3dOn || mfcOn || beeline) drawRasterMap(cx, cy, sc, cs, sn, rasOK);   // v2.5 图片地图；musicA.185 mfcOn；musicA.242 Beeline 纯黑银灰线稿
  if ((prism3d || (dnGlass && !mfcHas)) && t3dActive) {
    bld3dTurning = fabsf(dh) > 6.0f;
    bld3dDraw(cx, cy, sc, cs, sn);   // musicA.227/230/231：双核分带矢量 3D 建筑棱柱（远→近画家算法，高速 ~4-6ms）
  }
  profMark(0);
  // 地图块里的要素（文件里已按：水面、绿地、细路 → 粗路 排好序）
  float lx = cx - mapOx, ly = cy - mapOy;
  const float roadW[6] = {0, 15, 12, 10, 7, 5};
  for (int i = 0; i < ((dragon || useRaster || p3dOn || mfcOn) ? 0 : mapFeatN); i++) {   // musicA.163/185：P3D/语义帧跳过矢量要素
    const int16_t *bx = featBox + 4 * i;
    if (bx[2] < lx - viewR || bx[0] > lx + viewR || bx[3] < ly - viewR || bx[1] > ly + viewR) continue;
    int np = featNp[i];
    if (np > POLY_PTS) np = POLY_PTS;
    const uint8_t *pp = mapShow + featOff[i];
    for (int k = 0; k < np; k++) {
      float dx = rd16(pp + 4 * k) - lx, dy = rd16(pp + 4 * k + 2) - ly;
      tmpX[k] = CX + sc * (dx * cs - dy * sn);
      tmpY[k] = MAP_PY - sc * (dx * sn + dy * cs);
    }
    t3dArray(tmpX, tmpY, np);                           // musicA.134 3D 鸟瞰（矢量地图）
    uint8_t cls = featCls[i];
    if (cls & 0x80) {
      if (!beeline) mapFillPoly(tmpX, tmpY, np, (cls & 0x7F) == 11 ? C_WATER : C_PARK);
    } else {
      int c = cls & 0x7F;
      if (c < 1 || c > 5) c = 5;
      if (beeline) mapPolyline(tmpX, tmpY, np, fmaxf(1.8f, roadW[c] * 0.36f * wk), c <= 2 ? 0x8430 : 0x528A, false);
      else mapPolyline(tmpX, tmpY, np, fmaxf(2.0f, roadW[c] * wk), C_ROADM, false);
    }
  }
  {                                                     // v6.1 风格特效（画在路线下面）
    int st = styleIdx();
    const bool hideGrid = rlWait;                       // 等待态藏主题网格
    if (st == ST_DRAGON && !hideGrid) {
      DragonRadar::drawGrid(gfx, LCD_WIDTH, LCD_HEIGHT, nightOn);  // v3 方格十字
      drawDragonRadarSweep();                                      // v3 软束扇扫
    } else if (st == ST_BLUEPRINT && !hideGrid) drawBlueprintGrid(cx, cy, sc, cs, sn, viewR);
    else if (st == ST_RADAR) drawRadarSweep();
    else if (st == ST_COMPASS && !hideGrid) drawHexGrid();
  }
  profMark(1);
  // 导航路线（带深色描边）；v3.0 车已经走过的部分变灰或不画
  // v7.6 巡航没有路线：上一次导航留下的路线、原路线、路况、红绿灯、终点都不画，道路保持原色
  if (!dragon && !cruiseOn) drawGhost(cx, cy, sc, cs, sn, viewR, fmaxf(3, 5 * wk));   // v4.4 原路线（导入的分享路线）
  if (routeOK) {
    updateRouteProgress(cx, cy);
    float split = routeProg >= 0 ? routeProg : 0;
    float w0 = fmaxf(6, 13 * wk), w1 = fmaxf(4, 9 * wk);
    if (split > 0 && trailMode == 1)
      drawRouteRange(0, split, cx, cy, sc, cs, sn, viewR, w0 * 0.8f, w1 * 0.75f, TH.done2, TH.done);
    if (styleIdx() == ST_GTA6) {
      // musicA.131：粉虚线块 trail（MapFrame 早于 VectorTilt，就地画）
      float phase = 0;
      for (int bi = 0; bi * RB_STEP < routeN - 1; bi++) {
        int s = bi * RB_STEP, e = min(routeN - 1, s + RB_STEP);
        if (e <= split || s >= (float)(routeN - 1)) continue;
        const int32_t *bb = rbBox + 4 * bi;
        if (bb[2] < cx - viewR || bb[0] > cx + viewR || bb[3] < cy - viewR || bb[1] > cy + viewR) continue;
        float a0 = fmaxf(split, (float)s), a1 = fminf((float)(routeN - 1), (float)e);
        int m = 0; float x, y;
        routePt(a0, x, y);
        tmpX[m] = CX + sc * ((x - cx) * cs - (y - cy) * sn); tmpY[m] = MAP_PY - sc * ((x - cx) * sn + (y - cy) * cs); m++;
        for (int k = (int)floorf(a0) + 1; k < a1; k++) {
          float dx = routeX[k] - cx, dy = routeY[k] - cy;
          tmpX[m] = CX + sc * (dx * cs - dy * sn); tmpY[m] = MAP_PY - sc * (dx * sn + dy * cs); m++;
        }
        routePt(a1, x, y);
        tmpX[m] = CX + sc * ((x - cx) * cs - (y - cy) * sn); tmpY[m] = MAP_PY - sc * ((x - cx) * sn + (y - cy) * cs); m++;
        for (int i = 1; i < m; i++) {
          float x0 = tmpX[i - 1], y0 = tmpY[i - 1], x1 = tmpX[i], y1 = tmpY[i];
          float dx = x1 - x0, dy = y1 - y0, len = sqrtf(dx * dx + dy * dy);
          if (len < 0.5f) continue;
          float ux = dx / len, uy = dy / len, t = 0;
          while (t < len - 0.01f) {
            float cycle = 30.0f, mod = fmodf(phase, cycle); if (mod < 0) mod += cycle;
            bool on = mod < 18.0f;
            float slot = on ? (18.0f - mod) : (cycle - mod);
            if (slot > len - t) slot = len - t;
            if (on && slot > 1.2f) {
              float ax = x0 + ux * t, ay = y0 + uy * t, bx = x0 + ux * (t + slot), by = y0 + uy * (t + slot);
              float px[2] = {ax, bx}, py[2] = {ay, by};
              mapPolyline(px, py, 2, w1, C_ROUTE, true);
            }
            t += slot; phase += slot;
          }
        }
      }
    } else if (beeline) {
      // musicA.242：Beeline 粗纯白高亮主路线（宽 11px，微暗描边防与背景路粘连）
      drawRouteRange(split, (float)(routeN - 1), cx, cy, sc, cs, sn, viewR, 15.0f, 11.0f, 0x18E3, C_WHITE);
    } else {
      drawRouteRange(split, (float)(routeN - 1), cx, cy, sc, cs, sn, viewR, w0, w1, C_ROUTE2, C_ROUTE);
    }
    if (!dragon && !beeline && styleIdx()!=ST_MINIMAL && styleIdx()!=ST_GTA6 && curveOn && routeCurv) drawRouteCurved(split, (float)(routeN - 1), cx, cy, sc, cs, sn, viewR, w1);
    if (!dragon && !beeline && styleIdx()!=ST_MINIMAL && styleIdx()!=ST_GTA6) drawTraffic(cx, cy, sc, cs, sn, viewR, w0, w1, split);
  }
  profMark(2);
  obsN = 0;                                             // v3.8 占位框从头登记
  if (dragon || beeline) {
    bool hudCam = hasCam; hasCam = false; // This style hides the camera badge.
    addHudObstacles(); hasCam = hudCam;
  } else addHudObstacles();
  if (!dragon && !beeline && !cleanOn && !cruiseOn) drawMapLights(cx, cy, sc, cs, sn);   // v3.2 路线上的红绿灯
  // musicA.208：全样式（Beeline 极简除外）均开启地图电子眼与海外 OSM 交通图标
  if (!dragon && !beeline) drawMapCams(cx, cy, sc, cs, sn);
  if (!cruiseOn) drawDestBlip(cx, cy, sc, cs, sn);      // v2.9 目的地标记
  if (beeline) {
    drawBeelineChevron(CX, MAP_CAR_Y);
  } else if (!atmoDrawMarker(CX, MAP_CAR_Y)) {   // musicA.214 节日车标优先（同级尺寸）
    if (isGlassStyle()) dnGlassPlayer(CX, MAP_CAR_Y);
    else drawPlayer(CX, MAP_CAR_Y);
  }
  profMark(3);
  {
    int st = styleIdx();                                // v6.1 纸地图、蓝图、掌机像素不压暗边缘
    // musicA.150/226/242：样式16/19/20 不叠默认暗环（Beeline 自带像素级径向淡出）
    if (st != 0 && st != ST_MINIMAL && st != ST_BEELINE && st != ST_DRAGON && st != ST_PAPER && st != ST_BLUEPRINT && st != ST_PIXEL && !isGlassStyle() && !prism3d) drawVignette(178, 211, 150);
  }
  profMark(4);
  if (styleIdx() == ST_COMPASS) drawCompassRose(viewHdg);   // v6.1 罗盘刻度
  else if (prism3d) drawPrismCompass(viewHdg);              // musicA.226：样式19 左侧圆指南针
  else if (!dragon && !dnGlass && !beeline) drawNorth(viewHdg);
  if (!dragon && !beeline && !cleanOn) drawCamIcons(cx, cy, sc, cs, sn);
  profMark(5);
  if (!beeline) atmoDrawMapLayer();                                 // Beeline 纯净黑白不叠彩色氛围粒子
  profMark(11);
  unsigned long tMapDone = millis();                   // v2.6 统计：画地图用时
  mapMsAcc += tMapDone - t;

  // 边框和信息
  bool saveCam = hasCam, saveTrip = tripOn;
  if (cleanOn || dragon) { hasCam = false; tripOn = false; }
  bool over = hasCam && camLimit > 0 && speedKmh > camLimit;
  const bool cycMapMode = cycActive() && cycPage == 2;
  if (!dnGlass && !cycMapMode && !beeline) {
    {                                                   // v5.9 外圈一次画完
      bool isNear = navDist <= STAGE_NEAR_M;
      float tp = ringActive ? -1 : tripFrac();
      drawRingLayer(navDir != "S" && tp < 0, ringActive ? ringShown : 0, isNear ? 14 : 10, isNear ? C_ORANGE : C_YELLOW, over, tp);
    }
    profMark(6);
    drawMapSpeed(over);
    profMark(7);
    drawMapLanes();                                     // v3.3 车道（车速下面）
    profMark(8);
    drawMapBadge();
    profMark(9);
  }
  hasCam = saveCam; tripOn = saveTrip;
  if (beeline && !cycMapMode) drawBeelineHud();         // musicA.242 Beeline 极简两档 HUD
  drawNavHints(beeline ? 156 : 300);                    // v5.0 重新规划中 / 更快路线 / GPS 信号弱
  if (!dnGlass && !cycMapMode && !beeline) drawBattery(CX - 16, 18, true);
  if (dnGlass && !cycMapMode) { dnGlassTopScrim(); dnGlassBottomScrim(); }
  if (crossReady()) drawCrossOverlay();
  if (prism3d && mapZoomHudUntil && (long)(millis() - mapZoomHudUntil) < 0) drawPrismZoomPill();
  drawCycMapCapsule();                                    // musicA.234 骑行小地图顶部转向栏 + 底部数据胶囊
  profMark(10);
  // v2.9 小地图里不画顶部的蓝牙小圆点（会和 N 标记重叠；能收到地图就说明连着）
  needFlush = true;
  mapFrames++;
  mapDrawMsAcc += millis() - t;
  ovlMsAcc += millis() - tMapDone;
}

// musicA.157：样式16 HUD 分段计时（微秒累计）。mapDrawMsAcc 只统计 drawMapFrame()，
// 不含 drawDayNightGlassHud()，所以帧率掉一半却看不出在哪。这里把 HUD 拆成 9 段。
uint32_t hudTAcc[10] = {0};
uint32_t hudTFrames = 0;

// v2.2 每 2 秒统计一次帧率，发给手机显示
void updateStats() {
  unsigned long now = millis();
  if (now - statAt < 2000) return;
  float secs = (now - statAt) / 1000.0f;
  if (statAt != 0 && mapFrames > 0) {
    uint32_t fc = flushCnt, fm = flushMsAcc;
    pendingStat = "S," + String(mapFrames / secs, 1) + "," + String(mapDrawMsAcc / mapFrames) + "," +
                  String(fc ? fm / fc : 0) + "," + String(qspiMHz) + "," +
                  String(mapMsAcc / mapFrames) + "," + String(ovlMsAcc / mapFrames) + "," + String(fastDev ? 1 : 0) + "," +
                  String(rasMsAcc / mapFrames) + "," + String(helperTask ? 2 : 1);   // v5.7 底图用时、几个核心在画
    String q = "Q";                                    // v5.8 分步用时（0.1 毫秒/帧）
    for (int i = 0; i < PROF_N; i++) q += "," + String(profAcc[i] / 100 / mapFrames);
    pendingProf = q;
#if FPS_SERIAL_DIAGNOSTICS
    Serial.printf("FPSSTAT %s %s %d\n",pendingStat.c_str(),q.c_str(),screenDeg);
    if (hudTFrames > 0) {
      // 段序：时间 / 大距离 / 单位 / 箭头 / 车速 / 右徽 / 底胶囊+路名 / 指南针+车道 / 双环
      Serial.printf("RAST v=%d age=%lus ins=%u rej=%u blank=%u mapV=%d psram=%u\n",
                    rasterValid ? 1 : 0,
                    (unsigned long)(rasterValid ? (millis() - rasterAt) / 1000 : 0),
                    (unsigned)rasInstallCnt, (unsigned)rasRejectCnt, (unsigned)rasBlankCnt,
                    mapValid ? 1 : 0,
                    (unsigned)(heap_caps_get_free_size(MALLOC_CAP_SPIRAM) / 1024));
      Serial.printf("HUDT %u %u %u %u %u %u %u %u %u (ms/frame, n=%u)\n",
                    hudTAcc[0] / hudTFrames / 1000, hudTAcc[1] / hudTFrames / 1000,
                    hudTAcc[2] / hudTFrames / 1000, hudTAcc[3] / hudTFrames / 1000,
                    hudTAcc[4] / hudTFrames / 1000, hudTAcc[5] / hudTFrames / 1000,
                    hudTAcc[6] / hudTFrames / 1000, hudTAcc[7] / hudTFrames / 1000,
                    hudTAcc[8] / hudTFrames / 1000, (unsigned)hudTFrames);
    }
#endif
  }
  for (int i = 0; i < PROF_N; i++) profAcc[i] = 0;
  statAt = now; mapFrames = 0; mapDrawMsAcc = 0; mapMsAcc = 0; ovlMsAcc = 0; flushCnt = 0; flushMsAcc = 0; rasMsAcc = 0;
  for (int i = 0; i < 10; i++) hudTAcc[i] = 0;
  hudTFrames = 0;
}
