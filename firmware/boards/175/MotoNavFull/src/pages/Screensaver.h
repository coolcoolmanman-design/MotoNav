#pragma once
// musicA.23 待机屏保：程序化眼睛动画（呼吸 / 随机眨眼 / 扫视 / 2.5D 轻微头转）
// musicA.24：亮度改为跟随用户设定（45%，40~120 夹紧）+ 320ms 渐变；加四层 IMU 互动
//            ①重力朝向跟随 ②敲击/猛晃惊跳 ③陀螺惯性滞后 ④睡意演化（犯困→半睡→打盹）
// FO-221：表情包扩充。参考 xAI《Designing Grok Bot》六态动效与 nasawz/GrokBot
//            （25 眼型 / 39 状态 / 阻尼弹簧形变 / 球面转头），把原来「4 档睡意压扁同一
//            对胶囊眼」扩成 16 种参数化眼型 + 9 种装饰 + 8 组动作，全部纯代码绘制。
//            刻意不加 App 特效开关：仍只用现有 #SV 总开关，选上屏保即自动获得整套表情。
// FO-224：装饰「方案 B」——去掉青/粉红/灰蓝的彩色点串细线，全部收敛到中灰 SV_EDGE_C
//            的连续实线笔触（尾迹单弧 + 端点、轨道实线圈、闪线 8px），仅小圆点用亮灰。
//            头顶 28px 空间内不再叠三条弧，45% 亮度下也不会再出现锯齿彩边。
//
// 为什么不用图片序列帧：466×466 一帧 RGB565 就是 434KB，几十帧要几十 MB flash，
// 而且解码加整屏推送只能跑到约 12fps。改成纯代码绘制后不占存储空间，
// 配合 DisplayPipeline 的局部推送（flushRect）可以稳定在 30fps 以上。
//
// 三个必须守住的约束：
//   1. 每帧只刷「眼睛活动区」一个脏矩形，其余区域保持纯黑不动（这是帧率的全部来源）；
//      所有新增装饰与尾迹也全部收在 74..392 / 132..300 内，不扩大脏矩形；
//   2. AMOLED 防烧屏：整体画面做极缓慢的圆周漂移 + 屏保亮度降到待机亮度的 45%；
//      不加彩色大色块 blob 身体（长期点亮易烧屏、也破坏亮度对比），装饰只用中灰小面积；
//   3. 屏保期间触摸只做唤醒，绝不产生滑动手势（touchPoll 里提前返回）。
//
// 依赖：gfx / panel / C_BLACK / C_WHITE / CX（DeviceContext.h）、flushSync / flushRect
//       （DisplayPipeline.h）、drawWaiting / WAIT_* （HomePage.h）、
//       lastBrightness / screenOff（PowerKey.h）、imuOK / imuSample / imuAX..（Imu.h）。
//       须在 PowerKey.h 之后、IncomingCall.h 之前包含。

extern bool wifi3dMode;             // 定义在 Wifi3DStream.h（后包含）；Wi-Fi 模式禁用屏保，见 saverEnter

#define SAVER_IDLE_MS    60000UL    // 待机页静置多久进入屏保（DEBUG 时临时改小）
#define SAVER_DIM_PCT    45         // 屏保亮度 = 待机亮度 × 45%
#define SAVER_DIM_MIN    40         // 下限（再暗白眼睛也看得见）
#define SAVER_DIM_MAX    120        // 上限（夜间不至于刺眼）
#define SAVER_FRAME_MS   33         // 目标 30fps

#define SV_BRIGHT_MS     320        // 亮度渐变时长

// 眼睛几何（像素，针对 466×466）
#define SV_EYE_W     92             // 单眼基准宽
#define SV_EYE_H     112            // 单眼基准高
#define SV_EYE_GAP   172            // 两眼中心距
#define SV_EYE_CY    216            // 两眼中心 y

// 脏矩形：覆盖眼睛 + 呼吸缩放 + 惊跳放大 + 漂移 + 微扫视 + 全部装饰的活动范围
// 左右 74..392（宽 318），上下 132..300（高 168）→ 318×168×2 ≈ 107KB/帧
#define SV_BOX_X     74
#define SV_BOX_Y     132
#define SV_BOX_W     318
#define SV_BOX_H     168

// ---------------------------- IMU 互动参数 ----------------------------
#define SV_IMU_MS        50         // IMU 采样周期 = 20Hz（I2C 12 字节约 0.3ms，可忽略）
#define SV_TILT_DEAD     0.045f     // 倾角死区（重力偏移 g，约 2.6°）——水平放置时不抖
#define SV_TILT_FULL     0.42f      // 满偏（约 25°），超过不再加量
#define SV_TILT_LP       0.28f      // 倾角低通（20Hz 采样 → 约 1.6Hz），滤掉路面/发动机振动
#define SV_IMU_SX        1.0f       // 横轴方向（实机若反了改成 -1.0f）
#define SV_IMU_SY        1.0f       // 纵轴方向
#define SV_MOVE_G        0.22f      // 判"有人在动"的动态 g 阈值（重置睡意计时）
#define SV_SHOCK_G       0.62f      // 敲击/猛晃 ⇒ 惊跳（动态 g）
#define SV_SHOCK_DPS     200.0f     // 甩动角速度 ⇒ 惊跳（dps）
#define SV_SPIN_K        0.00005f   // 陀螺惯性滞后的注入系数

// ---------------------------- FO-221 表情 / 装饰枚举 ----------------------------
// 眼型：全部参数化，不存位图。设计稿里的 5~9° 逐眼旋转在固件里折成「两眼高低差」
// （歪头），视觉等价但零额外绘制开销，也不破坏「眨眼时底边固定」的语义。
enum { SVK_CAPSULE = 0, SVK_LINE = 1, SVK_ARC = 2, SVK_HEART = 3, SVK_SPIRAL = 4 };
enum { SVD_NONE = 0, SVD_ZZZ = 1, SVD_LOVE = 2, SVD_SWEAT = 3, SVD_BROW = 4,
       SVD_RAYS = 5, SVD_DOTS = 6, SVD_BANG = 7, SVD_ORBIT = 8, SVD_TRAIL = 9 };
enum { SVE_CALM = 0, SVE_CURIOUS, SVE_HAPPY, SVE_WINK, SVE_PROUD, SVE_EXCITED,
       SVE_SURPRISED, SVE_CONFUSED, SVE_SUSPICIOUS, SVE_LOVE, SVE_DIZZY,
       SVE_DROWSY, SVE_HALF, SVE_SLEEP, SVE_SHOCK, SVE_WAITING };

struct SvExpr {
  int16_t w, h;         // 单眼基准宽 / 高
  int8_t  rot;          // 歪头量（度，折算成两眼高低差）
  int8_t  dyL, dyR;     // 左右眼 y 偏移
  uint8_t kind, deco;   // 眼型 / 装饰
  uint8_t scale;        // 整体缩放百分比（100 = 1.00）
  uint8_t lid;          // 上眼睑压下比例（0..42%）
};
static const SvExpr SV_EXPRS[16] = {
  { 92,112,  0,  0,  0, SVK_CAPSULE, SVD_NONE,  100,  0},  //  0 平静   idle
  { 96,118, -7, -6,  8, SVK_CAPSULE, SVD_NONE,  104,  0},  //  1 好奇   扫视 / 新通知
  { 92, 62,  0,  0,  0, SVK_ARC,     SVD_NONE,  100,  0},  //  2 开心   连上手机 / 到站
  { 92,112,  0,  0,  0, SVK_CAPSULE, SVD_NONE,  100,  0},  //  3 眨眼   左眼横线（特判）
  { 88, 74,  9,  0,  0, SVK_CAPSULE, SVD_BROW,  100,  0},  //  4 得意   里程达成
  {108,128,  0,  0,  0, SVK_CAPSULE, SVD_RAYS,  110,  0},  //  5 兴奋   音乐 / 来电
  {116,124,  0,  0,  0, SVK_CAPSULE, SVD_SWEAT, 112,  0},  //  6 震惊   急刹 / 敲击
  { 92,108, -5,-14, 12, SVK_CAPSULE, SVD_BROW,  100,  0},  //  7 疑惑   导航重算
  { 96, 44, -6,  0,  0, SVK_CAPSULE, SVD_BROW,  100, 30},  //  8 怀疑   超速 / 低电量
  { 88, 88,  0,  0,  0, SVK_HEART,   SVD_LOVE,  100,  0},  //  9 爱心眼 充电中
  { 92, 92,  0,  0,  0, SVK_SPIRAL,  SVD_NONE,  100,  0},  // 10 晕眩   连续甩动
  { 92, 74,  0,  8,  8, SVK_CAPSULE, SVD_NONE,   92, 22},  // 11 困倦   静置 90 秒
  { 92, 26,  0, 12, 12, SVK_CAPSULE, SVD_NONE,   90, 42},  // 12 半睡   静置 3 分钟
  { 92, 12,  0, 16, 16, SVK_LINE,    SVD_ZZZ,    88,  0},  // 13 睡熟   静置 5 分钟
  {118,134,  0, -4, -4, SVK_CAPSULE, SVD_RAYS,  114,  0},  // 14 惊跳   IMU 猛晃
  { 96, 18,  7,  6,  6, SVK_LINE,    SVD_NONE,  100,  0},  // 15 等待   无手机连接
};
// 清醒时的表情池：9~16s 自动漂移一张脸，避免长时间定格
static const uint8_t SV_POOL[8] = { 0, 1, 2, 4, 5, 7, 9, 15 };

// FO-224：全部点缀收敛为中性灰。原来青/粉红/灰蓝的「点串细弧」在头顶 28px 空间里
// 叠成锯齿彩边，45% 亮度下更糊；现统一用眼睛羽化外圈的中灰 SV_EDGE_C 画连续实线，
// 仅两端小圆点用略亮的 SV_HI_C 提一下层次，不再出现任何彩色细线。
#define SV_EDGE_C   0x8C71         // 中灰：眼睛 1px 羽化外圈 + 全部装饰笔触
#define SV_HI_C     0xBDF8         // 亮灰：弧线端点 / 轨道亮点（小面积，不刺眼）

bool          svEatNext   = false;   // 唤醒时吃掉的那次触摸（touchPoll 消费）
bool          saverEnabled = true;   // musicA.25：屏保总开关（App 的「屏幕保护」开关，存 NVS "saver"）
bool          saverStyle  = false;   // musicA.182：屏保样式 false=表情 true=赛博鱼缸（NVS "saverStyle"）
bool          svBlinking  = false;
bool          svWinking   = false;   // 单眼眨
unsigned long svActAt     = 0;       // 最近一次用户活动时刻（空闲计时的基准）
unsigned long svBlinkAt   = 0, svNextBlink   = 0;
unsigned long svNextSaccade = 0, svNextMicro = 0;
unsigned long svWinkAt    = 0;
unsigned long svFrameAt   = 0;
unsigned long svFpsAt     = 0;       // 帧率统计起点
uint32_t      svFpsCnt    = 0;       // 实际画了多少帧
uint8_t       svFpsReport = 0;       // 已打印过几次帧率（只报前三次）
float         svYaw = 0, svPitch = 0;        // 当前头转（-1..1）
float         svYawT = 0, svPitchT = 0;      // 目标头转
float         svMicroX = 0, svMicroY = 0;    // 微扫视叠加

// 睡意状态：0 清醒 1 犯困 2 半睡 3 打盹
uint8_t       svState     = 0;
unsigned long svMoveAt    = 0;       // 最近一次 IMU 检测到"动"的时刻

// 重力跟随 / 惯性滞后
float         svG0X = 0, svG0Y = 0;  // 进入屏保时的重力基准（相对基准做差，安装角度无关）
float         svTiltX = 0, svTiltY = 0;  // 平滑后的倾角分量（g）
float         svImuW = 0;            // 重力跟随权重 0..1（死区内为 0，越大越由倾斜主导）
float         svSpin = 0;            // 陀螺惯性滞后叠加（-0.22..0.22）
unsigned long svImuAt = 0;
unsigned long svShockAt = 0, svShockCool = 0;

// FO-221：表情池 / 弹簧形变 / 8 组动效调度
uint8_t       svExpr = 0, svExprFrom = 0, svExprTo = 0;
float         svMorph = 1.0f, svMorphV = 0.0f;
unsigned long svNextExpr = 0;
uint8_t       svMotion = 0;          // 0 无 / 1 球面转头 / 2 三点脉动 / 3 轨道环绕 / 4 惊跳拖尾
unsigned long svMotionAt = 0, svNextMotion = 0;
unsigned long svDizzyAt = 0;         // 连续甩动 → 晕眩表情的截止依据

// 亮度渐变（persist 到退出后继续由主循环推进）
int           svBrightFrom = 200, svBrightTo = 200, svBrightCur = 200;
unsigned long svBrightAt = 0;

// 五个观察方向：正前 / 右上 / 左上 / 右下 / 左下
static const float SV_DIRS[5][2] = {
  { 0.00f,  0.00f }, { 0.85f, -0.25f }, { -0.75f, -0.20f },
  { 0.45f,  0.55f }, { -0.50f, 0.45f },
};

static inline float svRand01() { return (float)random(0, 10000) / 10000.0f; }
static inline float svRandRange(float lo, float hi) { return lo + (hi - lo) * svRand01(); }

// ---------------------------- 亮度渐变 ----------------------------
static void svBrightBegin(int to) {
  svBrightFrom = svBrightCur;
  svBrightTo   = to;
  svBrightAt   = millis();
}

// 主循环与屏保每帧都要调（淡入 320ms，退出后淡回用户亮度）
void svBrightRampTick() {
  if (svBrightCur == svBrightTo) return;
  if (screenOff) { svBrightCur = svBrightTo; return; }   // 息屏期间不写亮度，只记账
  unsigned long e = millis() - svBrightAt;
  int v;
  if (e >= SV_BRIGHT_MS) v = svBrightTo;
  else v = svBrightFrom + (int)((long)(svBrightTo - svBrightFrom) * (long)e / (long)SV_BRIGHT_MS);
  if (v != svBrightCur) { svBrightCur = v; panel->setBrightness(v); }
}

// ---------------------------- 基础绘制 ----------------------------
// 任意方向的粗线（两端圆头），用于眉毛 / 闪线 / Z 字斜笔；自己实现，不依赖 include 顺序
static void svThick(float x0, float y0, float x1, float y1, float w, uint16_t c) {
  float dx = x1 - x0, dy = y1 - y0;
  float len = sqrtf(dx * dx + dy * dy);
  int r = (int)(w * 0.5f + 0.5f);
  if (len < 0.5f || r < 1) { gfx->fillCircle((int)x0, (int)y0, r > 0 ? r : 1, c); return; }
  float nx = -dy / len * w * 0.5f, ny = dx / len * w * 0.5f;
  gfx->fillTriangle((int)(x0 + nx), (int)(y0 + ny), (int)(x0 - nx), (int)(y0 - ny),
                    (int)(x1 + nx), (int)(y1 + ny), c);
  gfx->fillTriangle((int)(x0 - nx), (int)(y0 - ny), (int)(x1 + nx), (int)(y1 + ny),
                    (int)(x1 - nx), (int)(y1 - ny), c);
  gfx->fillCircle((int)x0, (int)y0, r, c);
  gfx->fillCircle((int)x1, (int)y1, r, c);
}

static void svHeart(int x, int y, int r, uint16_t c) {
  int rr = r / 2;
  gfx->fillCircle(x - rr, y - rr / 2, rr, c);
  gfx->fillCircle(x + rr, y - rr / 2, rr, c);
  gfx->fillTriangle(x - r, y - r / 8, x + r, y - r / 8, x, y + r, c);
}

// FO-224：连续实线弧 / 椭圆。密集圆点串（点距 < 直径即连成等宽实线），
// 比逐段粗线省一半绘制指令，也不会像旧版点串那样碎成彩色锯齿。
static void svArcStroke(float cx, float cy, float rx, float ry,
                        float a0, float a1, float step, int r, uint16_t c) {
  for (float a = a0; a <= a1; a += step)
    gfx->fillCircle((int)(cx + cosf(a) * rx), (int)(cy + sinf(a) * ry), r, c);
}

// 单只眼睛。hFull 是未眨眼的完整高度：眨眼时底边固定、只收窄上沿，观感接近上眼皮落下。
// 外圈先铺 1px 中灰做羽化，降低纯黑纯白交界处的锯齿感。
static void svDrawEye(float cx, float cy, float w, float h, float hFull,
                      uint8_t kind, uint8_t lid, uint16_t col) {
  if (h < 7) h = 7;
  bool bottomFixed = (kind == SVK_CAPSULE || kind == SVK_LINE);
  float baseY = bottomFixed ? (cy + hFull * 0.5f) : (cy + h * 0.5f);
  int iw = (int)(w + 0.5f), ih = (int)(h + 0.5f);
  int ix = (int)(cx - w * 0.5f + 0.5f), iy = (int)(baseY - h + 0.5f);
  // 极端组合（惊跳放大 + 满偏头转 + 漂移）可能越出脏矩形：把整只眼推进框内，
  // 保证局部推送不会把眼尾切掉，也不需要扩大脏矩形。
  if (ix < SV_BOX_X + 1) ix = SV_BOX_X + 1;
  if (ix + iw > SV_BOX_X + SV_BOX_W - 1) ix = SV_BOX_X + SV_BOX_W - 1 - iw;
  if (iy < SV_BOX_Y + 1) iy = SV_BOX_Y + 1;
  if (iy + ih > SV_BOX_Y + SV_BOX_H - 1) iy = SV_BOX_Y + SV_BOX_H - 1 - ih;
  float dcx = ix + iw * 0.5f, dcy = iy + ih * 0.5f;
  int r = iw / 2; if (r > ih / 2) r = ih / 2;

  if (kind == SVK_HEART) {
    int rr = (iw < ih ? iw : ih) / 2;
    gfx->fillCircle(ix + rr + 1, iy + rr, rr + 1, SV_EDGE_C);
    gfx->fillCircle(ix + iw - rr - 1, iy + rr, rr + 1, SV_EDGE_C);
    gfx->fillCircle(ix + rr, iy + rr, rr, col);
    gfx->fillCircle(ix + iw - rr, iy + rr, rr, col);
    gfx->fillTriangle(ix, iy + rr, ix + iw, iy + rr, ix + iw / 2, iy + ih, col);
    return;
  }
  if (kind == SVK_SPIRAL) {
    for (int s = 0; s < 3; s++) {
      float rr = w * (0.46f - s * 0.15f);
      for (float a = s * 0.7f; a < 5.4f + s * 0.7f; a += 0.13f)
        gfx->fillCircle((int)(dcx + cosf(a) * rr), (int)(dcy + sinf(a) * rr * 0.95f),
                        (int)(h * 0.055f) + 1, col);
    }
    return;
  }

  gfx->fillRoundRect(ix - 1, iy - 1, iw + 2, ih + 2, r + 1, SV_EDGE_C);
  gfx->fillRoundRect(ix, iy, iw, ih, r, col);
  if (kind == SVK_ARC) {                 // 笑眼：从上方压掉一块，留下上弯月牙
    int cut = (int)(h * 0.62f);
    gfx->fillRoundRect(ix - 2, iy - cut, iw + 4, ih, r + 1, C_BLACK);
  }
  if (lid)                              // 上眼睑：困倦 / 半睡 / 怀疑
    gfx->fillRect(ix - 2, iy - 1, iw + 4, (int)(h * lid / 100.0f) + 1, C_BLACK);
}

// 9 种装饰 / 动效笔触，全部落在脏矩形 74..392 / 132..300 内。
// t 是 0..1 的相位；脸中心固定 233,216（不叠漂移，漂移只作用于眼睛本身）。
static void svDeco(uint8_t id, float t) {
  const int cx = 233, cy = 216;
  switch (id) {
    case SVD_ZZZ: {                    // 睡熟：三个递减的 Z
      static const int Z[3][3] = {{329,158,9},{349,146,7},{365,138,5}};
      for (int i = 0; i < 3; i++) {
        int x = Z[i][0], y = Z[i][1], r = Z[i][2];
        gfx->fillRect(x - r, y - r, 2 * r, 2, SV_EDGE_C);
        gfx->fillRect(x - r, y + r - 2, 2 * r, 2, SV_EDGE_C);
        for (int k = -r; k <= r; k += 2)
          gfx->fillRect(x + k - 1, y - k - 1, 3, 3, SV_EDGE_C);
      }
    } break;
    case SVD_LOVE:                     // 爱心眼：三颗小心
      svHeart(309, 150, 8, SV_EDGE_C);
      svHeart(343, 142, 6, SV_EDGE_C);
      svHeart(365, 155, 5, SV_EDGE_C);
      break;
    case SVD_SWEAT:                    // 震惊：一滴汗
      gfx->fillCircle(345, 158, 7, SV_EDGE_C);
      gfx->fillTriangle(345, 140, 338, 155, 352, 155, SV_EDGE_C);
      break;
    case SVD_BROW:                     // 得意 / 疑惑 / 怀疑：两条斜眉
      svThick(117, 146, 177, 154, 6, SV_EDGE_C);
      svThick(289, 154, 349, 146, 6, SV_EDGE_C);
      break;
    case SVD_RAYS:                     // 兴奋 / 惊跳：两眼外侧短闪线，FO-224 4px→8px
      for (int s = -1; s <= 1; s += 2)
        for (int i = 0; i < 3; i++) {
          int ln = (i == 1) ? 22 : 16, y = cy + (i == 0 ? -62 : (i == 1 ? -30 : 2));
          int x = cx + s * 150;
          gfx->fillRect(x - 4, y - ln, 8, ln, SV_EDGE_C);
        }
      break;
    case SVD_DOTS:                     // 三点脉动（思考 / 等待），眼睛退场
      for (int i = 0; i < 3; i++) {
        float s = sinf(t * 3.14159f - i * 0.9f);
        int r = (int)(9 + 10 * (s > 0 ? s : 0));
        gfx->fillCircle(cx - 54 + i * 54, cy, r, C_WHITE);
      }
      break;
    case SVD_BANG:                     // 惊跳：感叹号
      gfx->fillRoundRect(cx - 13, 146, 26, 92, 13, C_WHITE);
      gfx->fillCircle(cx, 270, 13, C_WHITE);
      break;
    case SVD_ORBIT: {                  // FO-224：断续点串椭圆 → 5px 连续实线圈
      svArcStroke(cx, cy + 71, 116, 12, 0.0f, 6.283f, 0.035f, 2, SV_EDGE_C);
      float a2 = t * 6.283f;
      gfx->fillCircle((int)(cx + cosf(a2) * 116), (int)(cy + 71 + sinf(a2) * 12),
                      10, SV_HI_C);
    } break;
    case SVD_TRAIL: {                  // FO-224：三条彩色点串弧 → 一道中灰实线弧 + 两端亮灰点
      // 头顶可用高度只有脏矩形上沿 132 到眼睛上沿 160 的 28px，三条弧必然叠成彩边；
      // 只留一道 7px 弧（点半径 3、点距 3.8px），两端各点一颗 r5 亮灰圆点提层次。
      const float a0 = 3.78f, a1 = 5.64f, rr = 108.0f;
      svArcStroke(cx, cy - 58, rr, 16, a0, a1, 0.035f, 3, SV_EDGE_C);
      gfx->fillCircle((int)(cx + cosf(a0) * rr), (int)(cy - 58 + sinf(a0) * 16), 5, SV_HI_C);
      gfx->fillCircle((int)(cx + cosf(a1) * rr), (int)(cy - 58 + sinf(a1) * 16), 5, SV_HI_C);
    } break;
    default: break;
  }
}

// ---------------------------- 表情切换（阻尼弹簧） ----------------------------
static void svSetExpr(uint8_t e) {
  if (e == svExprTo) return;
  svExprFrom = svExpr;
  svExprTo = e;
  svMorph = 0.0f;                      // ω≈7 / ζ≈0.6：先挤压再带轻微过冲弹出
  svMorphV = 0.0f;
  Serial.printf("[SAVER] expr=%u -> %u\n", (unsigned)svExprFrom, (unsigned)e);
}

// ---------------------------- IMU 采样与事件 ----------------------------
static void svImuTick(unsigned long now) {
  if (now - svImuAt < SV_IMU_MS) return;
  svImuAt = now;

  // 动作检测同时服务"睡意计时"，先衰减惯性滞后
  svSpin *= 0.90f;

  if (!imuOK) { svImuW = 0; return; }
  float g = 0, dps = 0;
  if (!imuSample(g, dps)) return;

  // ① 重力朝向跟随：相对进入时的重力基准做差，跟安装角度无关
  float dx = (imuAX - svG0X) * SV_IMU_SX;
  float dy = (imuAY - svG0Y) * SV_IMU_SY;
  svTiltX += (dx - svTiltX) * SV_TILT_LP;
  svTiltY += (dy - svTiltY) * SV_TILT_LP;

  float mag = sqrtf(svTiltX * svTiltX + svTiltY * svTiltY);
  float w = (mag - SV_TILT_DEAD) / (SV_TILT_FULL - SV_TILT_DEAD);
  if (w < 0) w = 0; if (w > 1) w = 1;
  svImuW += (w - svImuW) * 0.25f;

  // ③ 陀螺惯性滞后：取横滚轴/俯仰轴里较大的角速度给眼神拖尾
  if (dps > 25.0f) {
    float sz = (fabsf(imuRZ) > fabsf(imuRX)) ? imuRZ : imuRX;
    svSpin -= sz * SV_SPIN_K;
    if (svSpin > 0.22f) svSpin = 0.22f;
    else if (svSpin < -0.22f) svSpin = -0.22f;
  }
  if (fabsf(svSpin) > 0.16f) svDizzyAt = now;   // 连续甩动 → 晕眩表情

  // ④ 有人动过 ⇒ 重算睡意计时
  if (g > SV_MOVE_G || dps > 30.0f || mag > 0.14f) svMoveAt = now;

  // ② 敲击/猛晃 ⇒ 惊跳：瞬间睁大 + 双眨 + 眼神甩一下 + 惊跳拖尾动效
  if (now - svShockCool > 1200 && (g > SV_SHOCK_G || dps > SV_SHOCK_DPS)) {
    svShockCool = now;
    svShockAt   = now;
    svMoveAt    = now;
    if (svState != 0) { svState = 0; Serial.println("[SAVER] state=0 (shock)"); }
    svBlinking  = true;
    svBlinkAt   = now;
    svNextBlink = now + 300;                    // 惊醒后连眨第二下
    svSpin += (svRand01() < 0.5f ? -0.07f : 0.07f);
    svMotion = 4; svMotionAt = now;            // ⑥ 惊跳 + 拖尾
    Serial.printf("[SAVER] shock g=%.2f dps=%.0f\n", g, dps);
  }
}

static void svDrawFrame(unsigned long now) {
  // 头转缓动：每帧靠近目标 22%，30fps 下约 120ms 到位，像"看过去"而不是滑过去
  svYaw   += (svYawT   - svYaw)   * 0.22f;
  svPitch += (svPitchT - svPitch) * 0.22f;

  // ① 弹簧形变：切换表情时 0→1，带轻微过冲；跨过 0.5 才换脸，形成"挤压 → 弹出"
  const float dt = 0.033f;
  float acc = 49.0f * (1.0f - svMorph) - 8.5f * svMorphV;
  svMorphV += acc * dt;
  svMorph  += svMorphV * dt;
  if (svMorph > 1.30f) { svMorph = 1.30f; svMorphV = 0.0f; }
  if (svMorph < 0.0f)  { svMorph = 0.0f;  svMorphV = 0.0f; }
  if (svMorph >= 0.5f) svExpr = svExprTo;
  float morphScale = 1.0f + 0.30f * (svMorph - 1.0f);

  // 睡意：呼吸频率与点头幅度（眼型本身由表情表决定，不再二次压扁）
  float breathW = 0.001131f;          // 0.18Hz
  float nodAmp  = 0.00f;
  switch (svState) {
    case 1: breathW = 0.000817f; break;                    // 犯困 0.13Hz
    case 2: breathW = 0.000566f; break;                    // 半睡 0.09Hz
    case 3: breathW = 0.000440f; nodAmp = 0.85f; break;    // 打盹 0.07Hz + 点头
  }
  float breath = sinf((float)now * breathW) * 0.016f;

  // ② 眨眼：95ms 闭合 / 30ms 保持 / 155ms 睁开 = 280ms（42% 闭 / 58% 开）
  float blinkK = 0.0f;
  if (svBlinking) {
    unsigned long e = now - svBlinkAt;
    const unsigned long CLOSE = 95, HOLD = 30, OPEN = 155;
    if (e < CLOSE) blinkK = (float)e / (float)CLOSE;
    else if (e < CLOSE + HOLD) blinkK = 1.0f;
    else if (e < CLOSE + HOLD + OPEN) blinkK = 1.0f - (float)(e - CLOSE - HOLD) / (float)OPEN;
    else {
      svBlinking = false; blinkK = 0.0f;
      // 越困眨眼越慢、间隔越长
      float lo = 3400, hi = 6200;
      if (svState == 1) { lo = 5200; hi = 8600; }
      else if (svState == 2) { lo = 6400; hi = 10000; }
      else if (svState == 3) { lo = 7600; hi = 12000; }
      svNextBlink = now + (unsigned long)svRandRange(lo, hi);
      if (svState == 0 && svRand01() < 0.12f) svNextBlink = now + 190;   // 清醒时偶尔连眨两下
    }
  }

  // ②a 单眼眨（只在清醒时，5% 概率，不打断正常眨眼）
  if (!svBlinking && !svWinking && svState == 0 && svRand01() < 0.0016f) {
    svWinking = true; svWinkAt = now;
  }
  float blinkR = blinkK, blinkL = blinkK;
  if (svWinking) {
    unsigned long e = now - svWinkAt;
    if (e < 300) {
      float k = (e < 110) ? (float)e / 110.0f
              : (e < 150) ? 1.0f
                          : 1.0f - (float)(e - 150) / 150.0f;
      if (k > blinkR) blinkR = k;
    } else svWinking = false;
  }

  // ⑥ 惊跳：0~700ms 内眼睛放大，之后回落
  float shockK = 0.0f;
  if (svShockAt && now - svShockAt < 700)
    shockK = 1.0f - (float)(now - svShockAt) / 700.0f;

  // 防烧屏漂移：4px 半径、180 秒一圈，脏矩形已按这个范围留好边距
  float ph = (float)(now % 180000UL) * 0.0000349f;
  float driftX = cosf(ph) * 4.0f, driftY = sinf(ph) * 4.0f;

  // ① 重力跟随与扫视按权重混合：倾斜越大，眼神越由"重力"决定
  float yaw = svYaw, pit = svPitch;
  if (svImuW > 0.01f) {
    float iy = constrain(svTiltX / SV_TILT_FULL, -1.0f, 1.0f) * 0.85f;
    float ip = constrain(svTiltY / SV_TILT_FULL, -1.0f, 1.0f) * 0.70f;
    yaw = yaw * (1.0f - svImuW) + iy * svImuW;
    pit = pit * (1.0f - svImuW) + ip * svImuW;
  }
  yaw += svSpin;                                   // ③ 惯性拖尾
  pit += nodAmp * sinf((float)now * 0.00042f);     // ⑦ 打盹点头（约 15 秒一次）

  // ③ 球面转头：cos 压缩眼距/眼宽，转到侧面时几乎隐藏，并叠头顶尾迹
  float turn = 0.0f;
  if (svMotion == 1) {
    float e = (float)(now - svMotionAt) / 1500.0f;
    if (e > 1.0f) e = 1.0f;
    turn = sinf(e * 3.14159f) * 1.35f;
  }
  float cosv = cosf(turn); if (cosv < 0.0f) cosv = 0.0f;
  float gapK = 0.35f + 0.65f * cosv;
  float wK   = 0.30f + 0.70f * cosv;

  const SvExpr &E = SV_EXPRS[svExpr];
  float sK = (float)E.scale / 100.0f;
  float gap   = SV_EYE_GAP * gapK * (1.0f - 0.085f * fabsf(yaw));
  float wFull = E.w * sK * (1.0f + breath) * morphScale * wK * (1.0f + 0.05f * shockK);
  float hFull = E.h * sK * (1.0f + breath) * morphScale * (1.0f + 0.08f * shockK);
  float ccx   = CX + yaw * 10.0f + sinf(turn) * 34.0f + driftX;
  float ccy   = SV_EYE_CY + pit * 8.0f + driftY;
  float kR = 1.0f + 0.045f * yaw;
  float kL = 1.0f - 0.045f * yaw;
  // 歪头：设计稿里的 5~9° 逐眼旋转折成两眼高低差
  float dyA = E.dyL + E.rot * 0.5f;
  float dyB = E.dyR - E.rot * 0.5f;

  float hL = hFull, hR = hFull;
  if (E.kind == SVK_CAPSULE || E.kind == SVK_LINE) {
    hL = hFull * (1.0f - 0.93f * blinkL);
    hR = hFull * (1.0f - 0.93f * blinkR);
  }

  gfx->fillRect(SV_BOX_X, SV_BOX_Y, SV_BOX_W, SV_BOX_H, C_BLACK);

  if (svMotion == 2) {
    // ④ 三点脉动：眼睛暂时退场，只留三点（思考 / 等待）
    svDeco(SVD_DOTS, (float)((now - svMotionAt) % 1400) / 1400.0f);
  } else {
    // 表情 3「眨眼」：左眼是横线、右眼仍是胶囊
    if (svExpr == SVE_WINK) {
      svDrawEye(ccx - gap * 0.5f, ccy + dyA, wFull * kL, 12.0f, 12.0f,
                SVK_LINE, 0, C_WHITE);
      svDrawEye(ccx + gap * 0.5f, ccy + dyB, wFull * kR, hR, hFull,
                SVK_CAPSULE, 0, C_WHITE);
    } else {
      svDrawEye(ccx - gap * 0.5f, ccy + dyA, wFull * kL, hL, hFull,
                E.kind, E.lid, C_WHITE);
      svDrawEye(ccx + gap * 0.5f, ccy + dyB, wFull * kR, hR, hFull,
                E.kind, E.lid, C_WHITE);
    }
    if (E.deco) svDeco(E.deco, (float)(now % 1400) / 1400.0f);
  }

  // ③/⑤/⑥ 动效笔触（画在眼睛之后，但都避开了眼球区域）
  if (svMotion == 1) svDeco(SVD_TRAIL, (float)((now - svMotionAt) % 1500) / 1500.0f);
  if (svMotion == 3) svDeco(SVD_ORBIT, (float)((now - svMotionAt) % 4000) / 4000.0f);
  if (svMotion == 4) {
    float e = (float)(now - svMotionAt) / 700.0f;
    if (e > 1.0f) e = 1.0f;
    if (e > 0.35f) svDeco(SVD_BANG, e);
    svDeco(SVD_TRAIL, e);
  }

  flushRect(SV_BOX_X, SV_BOX_Y, SV_BOX_W, SV_BOX_H);
  svFpsCnt++;
}

// ==================== 赛博鱼缸屏保（musicA.182）====================
// 参考 POWER-PILL/ASCII-Aquarium：不是帧序列，是实时渲染的 ASCII 鱼群——
// 鱼分层巡游、随机调头、摆尾，气泡上浮，水草摇摆，章鱼慢速漂游。
// 5×7 点阵自绘字符（只内置 13 个字形），暗水渐变 + 扫描线底，整圆快推。
// 防烧屏：沙底/水草随 60s 正弦缓慢漂移；触摸仍只做唤醒；不加喂食交互。

#define AQ_FRAME_MS   45             // 目标 ~22fps；整圆推送实际约 10~14fps，足够流畅
#define AQ_FISH_N     9              // 第 0 条是章鱼，其余 8 条鱼
#define AQ_BUB_N      12

enum { AQG_GT = 0, AQG_LT, AQG_LP, AQG_RP, AQG_EYE_LO, AQG_EYE_HI, AQG_O, AQG_OCAP,
       AQG_DOT, AQG_SL, AQG_BS, AQG_BAR, AQG_WAVE };
// 5×7 点阵，每行 5bit（MSB = 最左列）：> < ( ) º ° o O . / \ | ~
static const uint8_t AQ_GLYPH[13][7] = {
  {0x10,0x08,0x04,0x02,0x04,0x08,0x10},   // >
  {0x01,0x02,0x04,0x08,0x04,0x02,0x01},   // <
  {0x04,0x02,0x01,0x01,0x01,0x02,0x04},   // (
  {0x01,0x02,0x04,0x04,0x04,0x02,0x01},   // )
  {0x00,0x00,0x00,0x0E,0x11,0x11,0x0E},   // º 下置小圈（小鱼眼）
  {0x0E,0x11,0x11,0x0E,0x00,0x00,0x00},   // ° 上置小圈（气泡）
  {0x00,0x0E,0x11,0x11,0x11,0x0E,0x00},   // o 中鱼眼
  {0x1C,0x22,0x41,0x41,0x41,0x22,0x1C},   // O 大鱼眼
  {0x00,0x00,0x00,0x00,0x00,0x06,0x06},   // . 沙点
  {0x01,0x01,0x02,0x04,0x08,0x10,0x10},   // /
  {0x10,0x10,0x08,0x04,0x02,0x01,0x01},   // \ 
  {0x02,0x02,0x02,0x02,0x02,0x02,0x02},   // | 水草茎
  {0x00,0x00,0x00,0x11,0x0A,0x04,0x00},   // ~ 波浪（摆尾 / 章鱼触手）
};

struct AqFish {
  float x, y, v; int8_t dir;
  uint8_t sc, len, eye, col, kind, phase;
  unsigned long turnAt;
};
static AqFish        AQ_F[AQ_FISH_N];
static float         AQ_Bx[AQ_BUB_N], AQ_By[AQ_BUB_N], AQ_Bv[AQ_BUB_N];
static unsigned long aqFrameAt = 0;

static const uint16_t AQ_COLS[6] = { 0x07FF, 0x07E0, 0xF81F, 0xFBC3, 0xA125, 0xFFE0 };  // 青 绿 粉 橙 紫 黄

static inline float aqRand(float lo, float hi) { return lo + (hi - lo) * random(0, 10001) / 10000.0f; }

// 一个字形：按行合并连续亮段成 fillRect，减少调用次数
static void aqChar(int x, int y, uint8_t g, int sc, uint16_t col) {
  for (int r = 0; r < 7; r++) {
    uint8_t bits = AQ_GLYPH[g][r];
    if (!bits) continue;
    int seg0 = -1;
    for (int b = 0; b < 5; b++) {
      bool on = (bits & (0x10 >> b)) != 0;
      if (on && seg0 < 0) seg0 = b;
      if ((!on || b == 4) && seg0 >= 0) {
        int w = (on && b == 4) ? (b - seg0 + 1) : (b - seg0);
        gfx->fillRect(x + seg0 * sc, y + r * sc, w * sc, sc, col);
        seg0 = -1;
      }
    }
  }
}

// 把 <>() 互换（游动方向镜像用）
static inline uint8_t aqMirror(uint8_t g) {
  if (g == AQG_GT) return AQG_LT;
  if (g == AQG_LT) return AQG_GT;
  if (g == AQG_LP) return AQG_RP;
  if (g == AQG_RP) return AQG_LP;
  return g;
}

// 鱼：右向 "><(((º>"（尾 尾根 身×len 眼 嘴），尾尖 ~ / > 交替摆动
static void aqFishDraw(const AqFish &F, float y, unsigned long now) {
  int sc = F.sc, cw = 6 * sc;
  bool tail = ((now / 180 + F.phase) & 1) != 0;
  uint8_t seq[10]; int n = 0;
  seq[n++] = tail ? AQG_WAVE : AQG_GT;
  seq[n++] = AQG_LT;
  for (uint8_t i = 0; i < F.len; i++) seq[n++] = AQG_LP;
  seq[n++] = F.eye;
  seq[n++] = AQG_GT;
  if (F.dir < 0) {
    for (int i = 0; i < n / 2; i++) { uint8_t t = seq[i]; seq[i] = seq[n - 1 - i]; seq[n - 1 - i] = t; }
    for (int i = 0; i < n; i++) seq[i] = aqMirror(seq[i]);
  }
  uint16_t col = AQ_COLS[F.col];
  for (int i = 0; i < n; i++) aqChar((int)F.x + i * cw, (int)y, seq[i], sc, col);
}

// 章鱼："<°)))~" 头 ° ))) 触手，慢速漂游 + 触手摆动
static void aqOctoDraw(const AqFish &F, float y, unsigned long now) {
  int sc = F.sc, cw = 6 * sc;
  bool wig = ((now / 220 + F.phase) & 1) != 0;
  uint8_t seq[10]; int n = 0;
  seq[n++] = AQG_LT;
  seq[n++] = AQG_EYE_HI;
  for (uint8_t i = 0; i < F.len; i++) seq[n++] = AQG_RP;
  seq[n++] = wig ? AQG_WAVE : AQG_BAR;
  if (F.dir < 0) {
    for (int i = 0; i < n / 2; i++) { uint8_t t = seq[i]; seq[i] = seq[n - 1 - i]; seq[n - 1 - i] = t; }
    for (int i = 0; i < n; i++) seq[i] = aqMirror(seq[i]);
  }
  uint16_t col = AQ_COLS[F.col];
  for (int i = 0; i < n; i++) aqChar((int)F.x + i * cw, (int)y, seq[i], sc, col);
}

static void aqInit() {
  unsigned long now = millis();
  aqFrameAt = 0;
  for (int i = 0; i < AQ_FISH_N; i++) {
    AqFish &F = AQ_F[i];
    F.kind = (i == 0) ? 1 : 0;
    F.dir = (random(0, 2) & 1) ? 1 : -1;
    if (i == 0) { F.sc = 3; F.len = 3; F.v = aqRand(0.22f, 0.40f); F.y = 112; }
    else if (i <= 2) { F.sc = 3; F.len = 3; F.v = aqRand(0.55f, 1.0f); F.y = 200 + (i - 1) * 58 + random(0, 12); }
    else { F.sc = 2; F.len = 1 + random(0, 3); F.v = aqRand(0.9f, 2.1f); F.y = 92 + (i - 3) * 48 + random(0, 16); }
    F.eye = (F.sc == 3) ? AQG_OCAP : ((random(0, 2) & 1) ? AQG_O : AQG_EYE_LO);
    F.col = random(0, 6);
    F.phase = random(0, 8);
    F.x = aqRand(-40, 380);
    F.turnAt = now + (unsigned long)aqRand(3500, 9000);
  }
  for (int i = 0; i < AQ_BUB_N; i++) {
    AQ_Bx[i] = aqRand(60, 400); AQ_By[i] = aqRand(40, 430);
    AQ_Bv[i] = aqRand(0.4f, 1.2f);
  }
}

static void aqScreensaverTick() {
  unsigned long now = millis();
  svBrightRampTick();
  if (now - aqFrameAt < AQ_FRAME_MS) return;
  aqFrameAt = now;

  // --- 行为更新 ---
  for (int i = 0; i < AQ_FISH_N; i++) {
    AqFish &F = AQ_F[i];
    F.x += F.v * F.dir;
    int w = (F.len + 3) * 6 * F.sc;
    if (F.dir > 0 && F.x > 474) {            // 游出右侧 → 从左侧回来，换泳层/颜色/速度
      F.x = -w - 12; F.y = 92 + random(0, 300); F.v = aqRand(0.5f, 2.0f);
      F.col = random(0, 6); F.dir = (random(0, 2) & 1) ? 1 : -1;
      F.turnAt = now + (unsigned long)aqRand(3500, 9000);
    }
    if (F.dir < 0 && F.x < -w - 14) {
      F.x = 478; F.y = 92 + random(0, 300); F.v = aqRand(0.5f, 2.0f);
      F.col = random(0, 6); F.dir = (random(0, 2) & 1) ? 1 : -1;
      F.turnAt = now + (unsigned long)aqRand(3500, 9000);
    }
    if (F.kind == 0 && now >= F.turnAt && F.x > 0 && F.x < 474 - w) {   // 边界内随机调头
      F.dir = (int8_t)-F.dir;
      F.turnAt = now + (unsigned long)aqRand(4000, 9000);
    }
  }
  for (int i = 0; i < AQ_BUB_N; i++) {
    AQ_By[i] -= AQ_Bv[i];
    if (AQ_By[i] < 34) { AQ_By[i] = 430 + random(0, 30); AQ_Bx[i] = aqRand(60, 400); AQ_Bv[i] = aqRand(0.4f, 1.2f); }
  }

  // --- 绘制 ---
  for (int y = 0; y < 466; y++) {            // 暗水渐变 #010409 → #03101a + 每4行扫描线
    float t = y / 465.0f;
    int r = (int)(1 + 2 * t), g = (int)(4 + 12 * t), b = (int)(9 + 17 * t);
    uint16_t col = (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
    if ((y & 3) == 0) col = (uint16_t)((col >> 1) & 0xF7DE);
    gfx->fillRect(0, y, 466, 1, col);
  }
  float dx = sinf(now * 0.0001047f) * 6.0f;           // 防烧屏漂移（60s 周期）
  float dy = cosf(now * 0.0000872f) * 4.0f;
  int sy = 410 + (int)dy;
  gfx->fillRect(66, sy + 6, 334, 50, 0x2902);         // 暗沙块
  for (int x = 60; x < 420; x += 16) aqChar(x + (int)dx, sy, AQG_DOT, 2, 0x8B8A);
  static const int AQ_WEED[4] = { 88, 122, 344, 378 };
  for (int wq = 0; wq < 4; wq++) {                    // 水草 4 丛 × 4 节摇摆
    uint16_t gcol = (wq & 1) ? 0x05C0 : 0x03E0;
    int wx = AQ_WEED[wq] + (int)dx;
    for (int i = 0; i < 4; i++) {
      int ph = i + wq + (int)(now / 450);
      uint8_t g = (ph & 3) == 0 ? AQG_BAR : ((ph & 1) ? AQG_SL : AQG_BS);
      aqChar(wx + ((i & 1) ? 3 : -3), sy - 14 * (i + 1), g, 2, gcol);
    }
  }
  for (int i = 0; i < AQ_BUB_N; i++) {                // 气泡
    int by = (int)AQ_By[i];
    if (by > 30 && by < 424) aqChar((int)AQ_Bx[i], by, AQG_EYE_HI, 2, 0x12CE);
  }
  for (int i = 0; i < AQ_FISH_N; i++) {               // 鱼 + 章鱼（微浮动）
    const AqFish &F = AQ_F[i];
    float fy = F.y + ((F.kind == 1) ? sinf(now * 0.0005f + F.phase) * 20.0f
                                    : sinf(now * 0.0011f + F.phase) * 3.0f);
    if (F.kind == 1) aqOctoDraw(F, fy, now); else aqFishDraw(F, fy, now);
  }

  flushRect(0, 0, 466, 466);
  svFpsCnt++;
  if (svFpsReport < 3 && now - svFpsAt >= 5000) {
    Serial.printf("[AQ] fps=%.1f fish=%u\n", svFpsCnt * 1000.0f / (float)(now - svFpsAt), (unsigned)AQ_FISH_N);
    svFpsCnt = 0; svFpsAt = now; svFpsReport++;
  }
}


void screensaverTick() {
  if (saverStyle) { aqScreensaverTick(); return; }   // musicA.182：赛博鱼缸分流
  unsigned long now = millis();
  svBrightRampTick();                     // 亮度的 320ms 渐变在这里推进
  if (now - svFrameAt < SAVER_FRAME_MS) return;
  svFrameAt = now;

  // ④ 睡意演化：90s 犯困 / 3min 半睡 / 5min 打盹，任何 IMU 动作都会把计时拉回 0
  uint8_t ns = 0;
  unsigned long idle = now - svMoveAt;
  if (idle > 300000UL) ns = 3;
  else if (idle > 180000UL) ns = 2;
  else if (idle > 90000UL) ns = 1;
  if (ns != svState) { svState = ns; Serial.printf("[SAVER] state=%u\n", (unsigned)ns); }

  svImuTick(now);

  if (now >= svNextSaccade) {                  // 扫视：换一个观察方向
    int i = random(0, 5);
    svYawT = SV_DIRS[i][0];
    svPitchT = SV_DIRS[i][1];
    svNextSaccade = now + (unsigned long)svRandRange(2500, 5000);
  }
  if (now >= svNextMicro) {                    // 微扫视：避免完全静止像死机
    svMicroX = svRandRange(-0.055f, 0.055f);
    svMicroY = svRandRange(-0.045f, 0.045f);
    svNextMicro = now + (unsigned long)svRandRange(800, 1700);
  }
  if (!svBlinking && now >= svNextBlink) { svBlinking = true; svBlinkAt = now; }

  // ⑧ 表情决策：只用屏保里本来就能可靠读到的全局量，不新增协议、不加 App 开关。
  //    优先级：IMU 惊跳 > 连续甩动晕眩 > 睡意三档 > 无连接时加权「等待」> 表情池漂移
  uint8_t want;
  if (svShockAt && now - svShockAt < 700) want = SVE_SHOCK;
  else if (now - svDizzyAt < 1500) want = SVE_DIZZY;
  else if (svState == 1) want = SVE_DROWSY;
  else if (svState == 2) want = SVE_HALF;
  else if (svState == 3) want = SVE_SLEEP;
  else if (now >= svNextExpr) {
    if (!(bleConnected && bleAuthed && txSubscribed) && svRand01() < 0.45f)
      want = SVE_WAITING;
    else
      want = SV_POOL[random(0, 8)];
    svNextExpr = now + (unsigned long)svRandRange(9000, 16000);
  } else want = svExprTo;
  svSetExpr(want);

  // 动效调度：每 18~30s 随机抽一段（转头 / 三点脉动 / 轨道 / 惊跳拖尾），
  // 加上常驻的弹簧形变、眨眼、打盹点头、表情池漂移，共 8 组动作。
  if (svMotion == 0 && svState == 0 && now >= svNextMotion) {
    svMotion = 1 + (uint8_t)random(0, 4);
    svMotionAt = now;
    Serial.printf("[SAVER] motion=%u\n", (unsigned)svMotion);
  }
  if (svMotion) {
    unsigned long dur = (svMotion == 3) ? 4000UL : (svMotion == 4) ? 900UL : 1500UL;
    if (now - svMotionAt > dur) {
      svMotion = 0;
      svNextMotion = now + (unsigned long)svRandRange(18000, 30000);
    }
  }

  svDrawFrame(now);

  // 进入后前三次每 5 秒报一次实际帧率（验证局部推送是否真的生效，之后不再刷日志）
  if (svFpsReport < 3 && now - svFpsAt >= 5000) {
    Serial.printf("[SAVER] fps=%.1f state=%u expr=%u motion=%u tilt=(%.2f,%.2f) w=%.2f\n",
                  svFpsCnt * 1000.0f / (float)(now - svFpsAt), (unsigned)svState,
                  (unsigned)svExpr, (unsigned)svMotion,
                  svTiltX, svTiltY, svImuW);
    svFpsCnt = 0; svFpsAt = now; svFpsReport++;
  }
}

void saverEnter() {
  if (saverActive || wifi3dMode) return;   // Wi-Fi 模式屏保会挡住 wifi3dLoopTick 的超时回退/退出，禁用
  saverActive = true;
  unsigned long now = millis();
  svActAt = now;
  svYaw = svYawT = 0.0f; svPitch = svPitchT = 0.0f;
  svMicroX = svMicroY = 0.0f;
  svBlinking = false; svWinking = false;
  svNextBlink = now + 1600;
  svNextSaccade = now + 2300;
  svNextMicro = now + 900;
  svFrameAt = 0;
  svFpsAt = now; svFpsCnt = 0; svFpsReport = 0;

  // FO-221 复位：从「平静」起步，7s 后开始表情池漂移，12s 后抽第一段动效（鱼缸跳过）
  if (saverStyle) aqInit();
  else {
  svExpr = svExprFrom = svExprTo = SVE_CALM;
  svMorph = 1.0f; svMorphV = 0.0f;
  svNextExpr = now + 7000;
  svMotion = 0; svMotionAt = 0; svNextMotion = now + 12000;
  svDizzyAt = 0;
  }

  // musicA.24：亮度跟随用户设定（45%，夹在 40~120），并做 320ms 渐变
  int dim = (int)((long)lastBrightness * SAVER_DIM_PCT / 100);
  if (dim < SAVER_DIM_MIN) dim = SAVER_DIM_MIN;
  if (dim > SAVER_DIM_MAX) dim = SAVER_DIM_MAX;
  svBrightCur = screenOff ? 0 : lastBrightness;    // 若期间刚息屏过，按当前亮度起算
  svBrightBegin(screenOff ? 0 : dim);

  // IMU 状态复位：重力基准取当前姿态，睡意计时与惊跳清零
  svState = 0; svMoveAt = now; svImuAt = 0;
  svG0X = imuAX; svG0Y = imuAY;
  svTiltX = svTiltY = 0; svImuW = 0; svSpin = 0;
  svShockAt = 0; svShockCool = 0;

  gfx->fillScreen(C_BLACK);         // 整屏黑一次，让画布和实际屏幕对齐
  flushSync();
  Serial.printf("[SAVER] enter dim=%d (base %d) style=%d imu=%s expr=16 motion=8\n",
                dim, lastBrightness, (int)saverStyle, imuOK ? "on" : "off");
}

void saverExit(bool eatTouch) {
  if (!saverActive) return;
  saverActive = false;
  svActAt = millis();               // 重新开始空闲计时，避免退出后立刻又进屏保
  if (svFpsCnt && svFpsAt)          // 退出时报一次实际帧率，方便确认局部推送有没有生效
    Serial.printf("[SAVER] exit, avg %.1f fps (%u frames / %lu ms)\n",
                  svFpsCnt * 1000.0f / (float)(millis() - svFpsAt), (unsigned)svFpsCnt,
                  (unsigned long)(millis() - svFpsAt));
  else Serial.println("[SAVER] exit");
  // 亮度淡回用户设定（由主循环的 svBrightRampTick 推进，不阻塞 BLE）
  if (!screenOff) svBrightBegin(lastBrightness);
  else svBrightCur = svBrightTo = lastBrightness;
  svEatNext = eatTouch;
  drawWaiting(bleConnected && bleAuthed && txSubscribed && !appBye ? WAIT_READY : WAIT_NOLINK);
}

// 触摸唤醒：只退出屏保，不产生任何手势
void saverWake() { saverExit(true); }
