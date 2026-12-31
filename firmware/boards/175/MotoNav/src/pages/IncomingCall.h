#pragma once
// 触摸初始化与来电页面。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// ================= v5.1 来电显示 =================
// 手机来电时整屏显示：上面 “INCOMING CALL”，中间绿色电话图标带往外扩散的波纹，下面是名字（手机渲染好的
// 文字图片，图片栏 2）和号码；接听或挂断后回到原来的画面（地图 / 大箭头 / 首页）
bool callOn = false;
String callNum = "";
unsigned long callAt = 0, callSeenAt = 0;

// v5.2 触屏接电话：按住任意位置 HOLD_MS 毫秒 → 发 "T,A" 给手机（v6.9 800 → 200）
#define HOLD_MS 200
TouchDrvCST92xx touch;
bool touchOK = false;
unsigned long touchHoldAt = 0, touchLastSeen = 0;
float touchHold = 0;                 // 0~1 按住的进度
bool callAnswerSent = false;
unsigned long callAnswerAt = 0;
String pendingProf = "";             // v5.8 分步用时
String pendingEvt = "";              // 待发给手机的触摸事件

// v5.3 触摸芯片一有动静就拉低中断脚；平时只看这个标记，不用一直读 I2C
volatile bool touchIrq = false;
void IRAM_ATTR onTouchIrq() { touchIrq = true; }

void touchInit() {
  touch.setPins(TP_RESET, TP_INT);
  touchOK = touch.begin(Wire, 0x5A, IIC_SDA, IIC_SCL);
  Serial.println(touchOK ? "touch ok" : "touch not found");
  if (touchOK) attachInterrupt(TP_INT, onTouchIrq, FALLING);   // v5.3
}

bool touchDown = false;
int16_t touchX0 = 0, touchY0 = 0, touchX1 = 0, touchY1 = 0;
void dragMove(int dx, int dy, unsigned long now);   // v5.5 跟手换页
int musicButtonAt(int x, int y);
void musicTap(int x, int y);
void gTap(int x, int y);   // v7.12.9-ui.6 G 页 ZERO/RESET 按钮点按
void dragEnd();
void dragAbort();

// 读触摸：按下 → 报坐标；来电时按住够久 → 接听；拖动 → 跟手换页（v5.5）
// 手指离开超过 0.15 秒才算松开（防止读数偶尔丢一下）
void touchPoll() {
  static unsigned long lastPoll = 0;
  unsigned long now = millis();
  if (!touchOK) return;
  // musicA.23 屏保：任何触摸只负责唤醒。这里不动 touchIrq，留给下一圈正常读触点，
  // 唤醒的那一次点击由 svEatNext → touchEat 吃掉，避免唤醒同时误触发换页或按钮。
  if (saverActive) {
    if (touchIrq || touchDown) saverWake();
    return;
  }
  if (svEatNext) { svEatNext = false; touchEat = true; touchEatAt = now; }
  // musicA.148：吞点按标志要能自己过期。屏保唤醒的那一下如果手指已经抬起（touchDown=false、
  // 又没有新的 INT），下面的早退会把它永远留着 —— 之后每一次拖动都被 dragAbort() 掉，
  // 表现为「导航结束后怎么划都不换页」。800ms 内没有落指就当它作废。
  if (touchEat && !touchDown && !touchIrq && now - touchEatAt > 800) touchEat = false;
  // musicA.183：换页后要等手指真正离开（连续 300ms 没有触点）才解除手势吞并
  if (dragSwallow && now - touchLastSeen > 300) dragSwallow = false;
  if (!touchIrq && !touchDown && !callOn) return;
  if (now - lastPoll < 12) return;
  lastPoll = now;
  touchIrq = false;
  if (callAnswerSent && now - callAnswerAt > 4000) callAnswerSent = false;   // 4 秒还在响：允许再按一次
  int16_t x[5] = {0}, y[5] = {0};
  uint8_t n = touch.getPoint(x, y, 1);
  if (n > 0) {
    if (!touchDown) {
      touchDown = true;
      touchHoldAt = now;
      dragSwallow = false;              // musicA.184：新手势一律不吞（旧版 300ms 内再划会整段失灵）
      touchX0 = touchX1 = x[0]; touchY0 = touchY1 = y[0];
      pendingEvt = "T,P," + String(x[0]) + "," + String(y[0]);
      if (!powerMenuOn && page == 2 && !callOn && !pairOn) { musicPressed = musicButtonAt(x[0], y[0]); musicDirty = true; }
      if (fxOn && !callOn) {
        // 途经点：点屏即关；目的地：仅点中 OK 按钮才关（其余触点忽略，画面继续停留）
        // musicA.12：点 OK 时清导航状态，避免 App 未发 C 时 wasFx 回画到达导航帧
        if (fxWp || fxOkHit(x[0], y[0])) {
          const bool destOk = fxManual;
          stopArriveFx();
          touchEat = true;
          touchEatAt = now;
          if (destOk) { progReset(); resetNavState(); }
        }
      }
    }
    touchX1 = x[0]; touchY1 = y[0];
    touchLastSeen = now;
    // ui.15 电源菜单展开时：不做拖动换页，只记坐标留给松手时点选
    if (powerMenuOn || callOn || pairOn || touchEat || fxOn) dragAbort();
    else dragMove(touchX1 - touchX0, touchY1 - touchY0, now);
  } else if (touchDown && now - touchLastSeen > (wfUiActive() ? 30UL : 80UL)) {
    touchDown = false;
    touchHoldAt = 0;
    if (powerMenuOn) {
      if (abs(touchX1 - touchX0) < 36 && abs(touchY1 - touchY0) < 36) powerMenuTap(touchX0, touchY0);
      dragAbort();
    } else if (callOn || pairOn || touchEat || fxOn) dragAbort();
    else {
      // musicA.243：先锁定松手前所在页并互斥分发，防止表盘点音乐/倾角插件切页后同一点击穿透触发 musicTap（误暂停）/ gTap
      const int tapPage = page;
      const bool isTap = abs(touchX1 - touchX0) < 36 && abs(touchY1 - touchY0) < 36;
      bool pageJumped = false;
      if (tapPage == 0 && cycActive() && !dragSwallow && abs(touchX1 - touchX0) < 30 && abs(touchY1 - touchY0) < 30) {
        cycHandleTap(touchX0, touchY0, now);
      } else if (tapPage == 0 && !cycActive() && !inNav && !dragSwallow && isTap) {
        if (wfHandleTap(touchX0, touchY0, now) && page != tapPage) pageJumped = true;
      } else if (tapPage == 0 && !cycActive() && !mapZoomGesture && isTap) {
        mapTouchZoomTap(touchX0, touchY0, now);
      } else if (tapPage == 2 && isTap) {
        musicTap(touchX0, touchY0);
      } else if (tapPage == 1 && isTap) {
        weatherTap();
      } else if (tapPage == 3 && isTap) {
        gTap(touchX0, touchY0);   // v7.12.9-ui.6
      }
      if (pageJumped) {
        touchIrq = false;
      } else {
        dragEnd();
      }
    }
    touchEat = false;
    cfSwallowTap = false;                 // FO-225b：长拖没走到 musicTap 时也要清掉吞点按标志
    if (musicPressed >= 0) { musicPressed = -1; musicDirty = true; }
  }
  // 来电：按住不动才算（滑动不算）
  bool still = abs(touchX1 - touchX0) < 60 && abs(touchY1 - touchY0) < 60;
  cycPollHold(now, still);                                // musicA.232 骑行主屏长按暂停/继续
  wfPollHold(now, still);                                 // musicA.238 待机主屏 0.5s 长按表盘廊
  touchHold = (callOn && touchDown && still) ? min(1.0f, (now - touchHoldAt) / (float)HOLD_MS) : 0;
  if (touchHold >= 1 && !callAnswerSent) {
    callAnswerSent = true;
    callAnswerAt = now;
    touchHold = 0;
    pendingEvt = "T,A";
  }
}

// 电话听筒：一段拱形的圆点串当手柄，两头各一个大点当听筒和话筒，整体斜过来（常见的电话图标）
void drawHandset(float cx, float cy, float r, uint16_t c) {
  const float ROT = -35 * PI / 180, cr = cosf(ROT), sr = sinf(ROT);
  auto dot = [&](float x, float y, float rr) {
    aaDisc(cx + x * cr - y * sr, cy + x * sr + y * cr, rr, c);
  };
  for (int a = 25; a <= 155; a += 5) {
    float rad = a * PI / 180;
    dot(cosf(rad) * r, -sinf(rad) * r * 0.55f + r * 0.25f, r * 0.22f);
  }
  for (int k = 0; k < 2; k++) {
    float rad = (k ? 155 : 25) * PI / 180;
    dot(cosf(rad) * r + (k ? -1 : 1) * r * 0.04f, -sinf(rad) * r * 0.55f + r * 0.25f + r * 0.21f, r * 0.32f);
  }
}

void drawCallScreen() {
  onWaitScreen = false;
  frameIsMap = false;
  gfx->fillScreen(C_BLACK);
  unsigned long t = millis() - callAt;
  const float icy = 168;
  // 往外扩散的两圈波纹
  for (int k = 0; k < 2; k++) {
    float ph = fmodf(t / 1400.0f + k * 0.5f, 1.0f);
    float r = 52 + ph * 110;
    uint16_t c = blend565(C_GREEN, C_BLACK, (int)(ph * 255));
    for (int w = 0; w < 3; w++) gfx->drawCircle(CX, (int)icy, (int)r + w, c);
  }
  aaDisc(CX, icy, 50, 0x2DC6);
  aaDisc(CX, icy, 46, C_GREEN);
  // 听筒轻轻左右晃
  float wob = ((t / 120) % 4 < 2) ? -2.5f : 2.5f;
  drawHandset(CX + wob, icy, 26, C_WHITE);
  printCentered("INCOMING CALL", CX, 58, 2, C_GREEN);
  bool hasName = imgs[2].show && imgs[2].showW > 0;
  if (hasName) {
    drawTextImg(2, 252, 0xFF);
    if (callNum.length()) printCentered(callNum, CX, 318, 2, C_GREY);
  } else if (callNum.length()) {
    printCentered(callNum, CX, 262, callNum.length() > 12 ? 3 : 4, C_WHITE);
  } else {
    printCentered("UNKNOWN", CX, 262, 4, C_WHITE);
  }
  // v5.2 触屏接听提示；按住时绿圈外面一圈白点从正上方顺时针走满
  if (touchOK) {
    if (callAnswerSent) printCentered("ANSWERING...", CX, 392, 2, C_GREEN);
    else printCentered("TAP & HOLD", CX, 392, 2, C_GREY);      // v6.9
    if (touchHold > 0 && !callAnswerSent) {
      int steps = (int)(touchHold * 72);
      for (int k = 0; k <= steps; k++) {
        float a = k * 5 * PI / 180;
        aaDisc(CX + sinf(a) * 64, icy - cosf(a) * 64, 4, C_WHITE);
      }
    }
  }
  needFlush = true;
}
