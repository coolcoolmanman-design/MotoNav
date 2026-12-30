#pragma once
// 地图主题、路线缓冲及位置状态。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// ---- 进度环动画 ----
float ringShown = 0, ringTarget = 0;
bool ringActive = false;
String ringDir = "";

// ================= v2.0 小地图 =================
#define MAP_MAX      (200 * 1024)   // 地图块最大字节数
#define ROUTE_MAX    (96 * 1024)    // 路线最大字节数
#define FEAT_MAX     7200           // 地图块最多要素数
#define ROUTE_PTS    24000          // 路线最多点数
#define MAP_NEAR_M   150            // 近路口转向提示放大；车道单独跟随转弯倒计时
#define MAP_PY       262            // 车头在屏幕上的 y 位置（偏下，多看前方）
#include "../../CircleRowBounds.h"
#include "../../RouteSegmentCache.h"
CircleRowBounds<LCD_WIDTH,LCD_HEIGHT> mapCircleRows;
CircleRowBounds<LCD_WIDTH,LCD_HEIGHT> dnCircleRows;   // musicA.150 样式16：半径 DN_MAP_R 的行边界
RouteSegmentCache<256> routeSegmentCache;
#define POLY_PTS     4096           // 单个要素最多点数（画图用的临时数组）
#define BADGE_X      130            // 左下角转向小圆牌
#define BADGE_Y      334
#define BADGE_R      60
// musicA.26 路口放大图：App 端缩成索引图，nibble RLE
// musicA.28 B 方案：不再整页接管，改成浮窗叠在小地图上方。
// musicA.32 参考竞品圆屏布局：上沿 72→96，给顶部车速/单位留出 20+px
//   （原来 size4 数字从 44 画到约 74，和窗口顶只差 2px，实机会压字）；下沿仍 246 让开 y=262 的车头。
//   高度随之 174→150，比例 272:150 ≈ 1.81:1，更接近竞品的 1.78:1，看着像「一条横窗」而不是贴纸。
//   圆角 18→6、去掉双层投影，卡片自身重量降下来，白天浅底时尤其不抢戏。
#define CROSS_W       272           // 协议全图尺寸（缓冲/解析用，勿改）
#define CROSS_H       150
// musicA.223 续作借鉴参考视频：显示改居中 inset 两段式（原固定 272x150 占屏宽 58%）。
// 图到先以 216x119 小窗居中（46% 屏宽，不遮中央导航信息）；临近路口（navDist<=150m，
// MAP_NEAR_M）接管放大到 248x137（约屏宽一半）。上沿固定 96 让开顶部车速，
// 下沿 215/233 让开 y=262 车头；读秒大徽本就让位 crossReady，车道胶囊压 inset 下沿。
// 实际矩形由 CrossImage.h crossDispRect() 按接管状态算（带锁存防边界抖动）。
// musicA.232：放大路口放大图显示尺寸（原 180×99 / 208×115 偏小且缩小掉像素）
// 远距 256×141（近 1:1 源图清晰度），临近 150m 放大接管 304×168（65% 屏宽，上沿 y=82 避开顶速，下沿 250 避开 y=304 车头）
#define CROSS_DW_FAR  256
#define CROSS_DH_FAR  141
#define CROSS_DW_NEAR 304
#define CROSS_DH_NEAR 168
#define CROSS_DY      82
#define CROSS_CORNER  10
#define CROSS_HDR     38            // 2(magic+ver) + 2(w) + 2(h) + 32(调色板)
#define CROSS_MAX     (150 * 1024)  // 压缩包上限
#define CROSS_HOLD_MS 60000UL       // App 没发 hide 时的兜底失效时间（红灯久等也不该中途消失）
// musicA.29：App 发 #CXH 时，队列里往往还有几个分包没到（浮窗会先消失、包到齐后又冒出来）。
// 隐藏后这段时间内到达的整包直接丢弃，避免「过了路口又闪回来」。
#define CROSS_MUTE_MS 2000UL
// musicA.30 两段式：手机锁屏时 BLE 连接间隔被 iOS 拉到 ~90ms，一片一个连接事件，
// 272×150 全图十五六片就要 1.4~2.1 秒。所以先发一张 1/4 像素的预览（约 1/4 的片数，
// 0.4~0.6 秒上屏，2 倍放大显示、略糙但能立刻看清路口形状），全图随后替换。
// 同时调色板从 16 色降到 5 色（4 级灰 + 1 个彩色槽）：深色化后本就接近无彩，
// 合并中间调后同色游程变长，包体再降三成左右。
#define CROSS_PW      136           // 预览宽 = CROSS_W / 2
#define CROSS_PH      75            // 预览高 = CROSS_H / 2（musicA.32：174→150）
#define CROSS_VER     2             // 2 = 5 色；1 = 旧的 16 色（兼容老 App）
#define CROSS_PAL_N   6
#define CROSS_PREV_MAX (40 * 1024)  // 预览压缩包上限（136*75 索引最多 10200B）
// musicA.33 起：路口图浮窗出现时，车道胶囊压在卡片下沿、车头尖之上（竞品三段式布局）。
// 浮窗下沿 246 到车头 262 只有 16px，常规 H=30 的车道条放不下，所以缩到 H=24、宽度限 140。
// musicA.34：33 版压进卡片 12px 时胶囊底衬正好压到 MAP_PY=262，车头三角（244~276）
// 只剩 262~276 一截梯形底、尖端没了，看着不像箭头。上移 10px（压入 22px）后底衬到 252，
// 箭头露出约 24px、前方引导线也露出一点点；胶囊半透明（keep=70），多压的图仍隐约可见。
// drawCrossLanes() 与 addHudObstacles() 共用 crossLaneY()，改一处即可。
#define CROSS_LANE_H     24
#define CROSS_LANE_MAXW  140
// 车道胶囊 y 随 inset 下沿走：CrossImage.h crossLaneY()（musicA.223 续作两段式尺寸）
uint8_t  *crossIdx = nullptr;      // CROSS_W * CROSS_H 个索引（PSRAM，VectorMapReceiver 里分配）
uint8_t  *crossPrev = nullptr;     // CROSS_PW * CROSS_PH 预览索引
uint16_t  crossPal[16];            // 全图调色板（0..CROSS_PAL_N-1 有效）
uint16_t  crossPrevPal[16];        // 预览自带调色板，避免和全图打架
bool      crossOn = false;         // 当前有全图可画
bool      crossPrevOn = false;     // 当前有预览可画（全图优先）
bool      crossEnabled = true;     // App 开关（NVS "cross"），默认开
unsigned long crossAt = 0;
unsigned long crossPrevAt = 0;
unsigned long crossHideAt = 0;     // 最近一次 #CXH 的时刻（0 = 本次上电还没 hide 过）
// musicA.35 连续近路口：静默窗不再按时间「无差别丢 2 秒」，改成按代丢。
// bulk 头里的 id 每发一张路口图 +1，预览(10)和全图(9)共用同一个 id，正好当作「代」。
int lastCrossGen = -1;             // 最近一次成功上屏的路口图代（parseCross 成功时记）
int crossHiddenGen = -1;           // #CXH 时被隐藏的那一代；<0 = 退回旧行为（静默期内全丢）

// v2.9 地图配色主题；v3.0 加上“走过的路线”颜色（done 内芯、done2 描边）和夜间配色
struct MapTheme { uint16_t block, road, park, water, route, route2, hud, blip, done, done2; };
#define THEME_N 21                                 // musicA.185：18「晨昏双景」；musicA.226：19「立体城市3D」；musicA.242：20「极简线稿 Beeline」
const MapTheme THEMES[THEME_N] = {
  {0xDEFB, 0x3186, 0x5DEB, 0x4C9B, 0x249F, 0xFFFF, 0xFFFF, 0xFE80, 0x94B3, 0x5AEC},   // 0 原版
  {0xE6D9, 0x3187, 0x760D, 0x4E3B, 0xF258, 0x78EC, 0x6F5F, 0xF258, 0xA4B4, 0x62CC},   // 1 罪恶都市：暖沙色街区、青绿水面、粉紫路线
  {0x3A08, 0x9D15, 0x4327, 0x2A8F, 0xA2DF, 0x38EC, 0xFFFF, 0xFE87, 0x738F, 0x18E4},   // 2 GTA5：深色地面、浅色道路、紫色路线
  {0x0021, 0x04B6, 0x0103, 0x1847, 0xF815, 0x5007, 0xB7FF, 0xFF20, 0x39EA, 0x10A3},   // 3 赛博霓虹
  {0xEF18, 0xF5CD, 0xC6B3, 0x9E3A, 0xB0A3, 0x5841, 0xFFFF, 0x298F, 0xA490, 0x6B0A},   // 4 复古纸地图
  {0x0000, 0x8410, 0x0000, 0x0000, 0xFFFF, 0x39E7, 0xFFFF, 0xFFFF, 0x528A, 0x2104},   // 5 极简黑白
  {0x094B, 0xDF5F, 0x1A50, 0x2B35, 0xFE87, 0x08E8, 0xFFFF, 0xFE87, 0x6C76, 0x116B},   // 6 蓝图
  {0x8E0E, 0xE7DA, 0x334A, 0x08C4, 0x08C4, 0xE7DA, 0xE7DA, 0x08C4, 0x334A, 0x8E0E},   // 7 掌机像素
  {0x00C1, 0x0B46, 0x0183, 0x0084, 0x57F0, 0x01C2, 0x97F5, 0xCFF9, 0x1AC6, 0x0101},   // 8 雷达
  {0x0863, 0x29AA, 0x08C4, 0x08A6, 0xFD80, 0x3940, 0xFF35, 0xFD80, 0x6AC7, 0x18A1},   // 9 寻宝罗盘
  {0x5B08, 0x8C50, 0x3285, 0x29E8, 0x073F, 0x0188, 0xFFFF, 0xF9E7, 0xA514, 0x3186},   // 10 卫星图（照片没到时的替代色）
  {DragonRadar::DayBackground, 0, 0, 0, 0xFFF0, 0x0941, 0xFFFF, 0xFDC4, 0x7D69, 0x1283}, // 11 龙珠雷达（无底图）
  {0xCF1F, 0x0000, 0x0000, 0x0000, 0x135F, 0xFFFF, 0x0884, 0x135F, 0x0000, 0x0000},   // 12 大字转向·昼：浅蓝底 / 蓝主色 / 深墨字
  {0xEF5E, 0x9D15, 0x4C8F, 0x1599, 0xF991, 0x36DC, 0xFFFF, 0xF991, 0x94D4, 0x634E},   // 13 矢量简图·昼：Leonida 陆地/青水/粉路线
  {0xEF5E, 0xFFFF, 0x4C8F, 0x1599, 0xF991, 0x36DC, 0xFFFF, 0xF991, 0x94D4, 0x634E},   // 14 GTA6·昼：同 Vice 管线，Leonida 色板（白路）
  {0xFFFF, 0xF79E, 0xCE79, 0xDEFB, 0x233C, 0xFFFF, 0xFFFF, 0x233C, 0xB5B6, 0x7BEF},   // 15 矢量3D鸟瞰·昼：白地 / 浅灰路 / 导航蓝 / 白 HUD（musicA.135）
  {0xADF9, 0xF7BF, 0x9DD4, 0x8DB9, 0xFECD, 0xAC06, 0xFFFF, 0xFEA0, 0x94B3, 0x5AEC},   // 16 昼夜通透·昼 (musicA.219 对齐参照图采样)：浅灰蓝通透底 / 雾白路 / 灰绿地 / 灰蓝水 / 金黄路线
  {0xF4B1, 0xFF59, 0xFDED, 0xE539, 0xE8EC, 0xB0A8, 0xFF36, 0x6FD9, 0x8A2B, 0xFD57},   // 17 GTA 通透·昼 (musicA.179)：暖粉底 / 奶油路 / 橙金点缀 / 藕粉 / 玫红线 / 薄荷
  {0xCE79, 0xFFFF, 0x9E73, 0x7D9E, 0x4651, 0x2379, 0xFFFF, 0xFEA0, 0x6B6F, 0x39E7},   // 18 晨昏双景·昼 (musicA.190)：中浅灰底/纯白2D路（高对比度）/薄荷绿/晴空蓝/翠绿路线
  {0xCEFC, 0xFFFF, 0x5EE1, 0x1D1F, 0xF9D3, 0x88EB, 0xFFFF, 0xFE66, 0xB5B6, 0x7BEF},   // 19 立体城市3D·昼 (musicA.227)：冷蓝灰地/高对比纯白路/薄荷绿/晴空蓝/粉红路线深梅描边
  {0x0000, 0x6B6F, 0x0000, 0x0000, 0xFFFF, 0x2104, 0xFFFF, 0xFFFF, 0x39E7, 0x1082},   // 20 极简线稿 Beeline (musicA.242)：纯黑OLED + 径向淡出银灰路网 + 粗白路线
};
// v3.0 夜间配色：地面压暗、道路变成浅色线条，路线保持鲜艳（晚上一眼就能看到）
const MapTheme THEMES_NIGHT[THEME_N] = {
  {0xDEFB, 0x3186, 0x5DEB, 0x4C9B, 0x249F, 0xFFFF, 0xFFFF, 0xFE80, 0x4A8B, 0x0862},   // 0 原版·夜：深蓝灰
  {0x20C7, 0x6271, 0x1207, 0x0A2B, 0xF258, 0x5047, 0x6F5F, 0xF258, 0x7370, 0x1063},   // 1 罪恶都市·夜：深紫街区、霓虹粉路线
  {0x10C3, 0x5AED, 0x1163, 0x1107, 0xAB3F, 0x30AB, 0xEF5D, 0xFE87, 0x4229, 0x0841},   // 2 GTA5·夜：更深的地面
  {0x0021, 0x04B6, 0x0103, 0x1847, 0xF815, 0x5007, 0xB7FF, 0xFF20, 0x39EA, 0x10A3},   // 3 赛博霓虹·夜
  {0x0021, 0x04B6, 0x0103, 0x1847, 0xF815, 0x5007, 0xB7FF, 0xFF20, 0x39EA, 0x10A3},   // 4 复古纸地图·夜 = 霓虹
  {0x0000, 0x8410, 0x0000, 0x0000, 0xFFFF, 0x39E7, 0xFFFF, 0xFFFF, 0x528A, 0x2104},   // 5 极简黑白·夜
  {0x00C7, 0xAE3D, 0x118B, 0x1A50, 0xFE87, 0x00A5, 0xFFFF, 0xFE87, 0x4B52, 0x08E7},   // 6 蓝图·夜
  {0x334A, 0x8E0E, 0x08C4, 0x08C4, 0xE7DA, 0x08C4, 0xE7DA, 0xE7DA, 0x334A, 0x08C4},   // 7 掌机像素·夜
  {0x00C1, 0x0B46, 0x0183, 0x0084, 0x57F0, 0x01C2, 0x97F5, 0xCFF9, 0x1AC6, 0x0101},   // 8 雷达·夜
  {0x0863, 0x29AA, 0x08C4, 0x08A6, 0xFD80, 0x3940, 0xFF35, 0xFD80, 0x6AC7, 0x18A1},   // 9 寻宝罗盘·夜
  {0x5B08, 0x8C50, 0x3285, 0x29E8, 0x073F, 0x0188, 0xFFFF, 0xF9E7, 0xA514, 0x3186},   // 10 卫星图·夜（照片压暗）
  {DragonRadar::NightBackground, 0, 0, 0, 0xFFF0, 0x0941, 0xFFFF, 0xFDC4, 0x7D69, 0x1283}, // 11 龙珠雷达（无底图）
  {0x1127, 0x0000, 0x0000, 0x0000, 0xFDA0, 0x0941, 0xFFFF, 0xFDA0, 0x0000, 0x0000},   // 12 大字转向·夜：深蓝底 / 琥珀黄主色 / 白字
  {0x1905, 0x7413, 0x09C5, 0x1C54, 0xF991, 0x46FD, 0xFFFF, 0xF991, 0x6B6F, 0x3186},   // 13 矢量简图·夜：Leonida
  {0x1905, 0xA557, 0x09C5, 0x1C54, 0xF991, 0x46FD, 0xFFFF, 0xF991, 0x6B6F, 0x3186},   // 14 GTA6·夜
  {0x1905, 0x7413, 0x3186, 0x1C54, 0x233C, 0x5B9F, 0xFFFF, 0x233C, 0x6B6F, 0x3186},   // 15 矢量3D鸟瞰·夜：导航蓝
  {0x0906, 0x326C, 0x0964, 0x0948, 0xFECD, 0x4106, 0xFFFF, 0xFEA0, 0x6B6F, 0x3186},   // 16 昼夜通透·夜 (musicA.218 提亮一档向实拍靠)：深蓝底 / 钢蓝路 / 深林绿 / 午夜蓝水 / 金黄路线
  {0x2885, 0xCC94, 0x92C7, 0x69EF, 0xF98F, 0xC8EB, 0xFF9B, 0x6FD9, 0x5147, 0xB330},   // 17 GTA 通透·夜 (musicA.179)：深紫底 / 藕粉路 / 橙金 / 玫红线 / 薄荷
  {0x29A8, 0x4ACD, 0x2A27, 0x19AA, 0x5651, 0x2B79, 0xFFFF, 0xFEA0, 0x5B2D, 0x2965},   // 18 晨昏双景·夜 (musicA.188)：S3-Gate M04 深蓝灰底/灰蓝路/深绿/深蓝水/翠绿路线
  {0x00A4, 0x3B14, 0x028A, 0x022B, 0xFA54, 0xF79F, 0xFFFF, 0xFFE8, 0x4A8B, 0x1926},   // 19 立体城市3D·夜 (musicA.226)：深海军蓝地/钢蓝路/暗青绿/暗青水/霓虹粉线白描边
  {0x0000, 0x6B6F, 0x0000, 0x0000, 0xFFFF, 0x2104, 0xFFFF, 0xFFFF, 0x39E7, 0x1082},   // 20 极简线稿 Beeline (musicA.242)：全天候纯黑OLED极简线稿
};
int themeIdx = 1;                                  // 默认罪恶都市
bool curveOn = false;                              // v6.1 弯道急缓上色
#define ST_NEON 3
#define ST_PAPER 4
#define ST_MINIMAL 5
#define ST_BLUEPRINT 6
#define ST_PIXEL 7
#define ST_RADAR 8
#define ST_COMPASS 9
#define ST_SAT 10
#define ST_DRAGON 11
#define ST_BIGTURN 12                             // ui.6 无底图大字转向（参考图样式）
#define ST_VECTOR  13                             // ui.7 矢量简图 + 大字（第 7 种，路口图/车道条隐藏）
#define ST_GTA6    14                             // musicA.131：Leonida 色板，行为同罪恶都市
#define ST_VECTOR_3D_BIRDSEYE 15                  // musicA.134：Tilt3D 栅格透视 + 楼块拉伸（非 GTA chrome）
#define ST_DAYNIGHT_GLASS 16
#define ST_VICE_GLASS     17                      // GTA6 VICE palette, same behaviour as style 16                      // musicA.145：参考图「昼夜通透」地图HUD
#define ST_MAPFC          18                      // musicA.185：「晨昏双景」m04 16 类语义帧（type14）
#define ST_PRISM3D        19                      // musicA.226：「立体城市3D」Tilt3D 楼块棱柱 + 三面明暗 + 单指缩放
#define ST_BEELINE        20                      // musicA.242：「极简线稿 Beeline」纯黑OLED径向淡出银灰路网 + 两档可切（纯净/轻增强）
uint8_t beelineMode = 0;                          // 0 = 模式A 纯净极简；1 = 模式B 路名/读秒/车速轻增强
unsigned long beelineToastUntil = 0;              // 双击切档反馈胶囊显示截止时间
String pendingBeeAck = "";
bool nightOn = false;                              // v3.0 夜间配色（手机按日出日落发 "#n,1/0"）
int trailMode = 1;                                 // v3.0 走过的路线：1 变灰，2 擦除（"#r,1/2"）
// musicA.246：精简合并至 7 款高辨识度核心样式（0 原版 / 1 罪恶都市 / 10 卫星图 / 11 龙珠雷达 / 18 晨昏双景 / 19 立体城市3D / 20 极简线稿 Beeline）
// 下线/合并样式自动平滑迁移：5/12/13 → 20 Beeline；14/17/其余 → 1 罪恶都市；15/16 → 19 立体城市3D。
static inline int normalizeThemeIdx(int t) {
  switch (t) {
    case 0: case 1: case 10: case 11: case 18: case 19: case 20: return t;
    case 5: case 12: case 13: return ST_BEELINE;
    case 15: case 16: return ST_PRISM3D;
    default: return 1;
  }
}
static inline int styleIdx() { return themeIdx; }
static inline bool isGlassStyle() { return false; }
static inline bool isBeelineStyle() { return themeIdx == ST_BEELINE; }
static inline bool isMapfcStyle() { return themeIdx == ST_MAPFC; }
static inline bool isViceLikeTheme() { return themeIdx == 1; }
static inline bool isRoofCarryTheme() { return themeIdx == 1 || themeIdx == ST_PRISM3D; }
static inline bool isViceLikeStyle() { return themeIdx == 1; }
static inline bool isPrismStyle() { return themeIdx == ST_PRISM3D; }
static inline bool isGtaHudStyle() { return false; }
static inline bool isVectorHeroTheme() { return false; }
#define TH       ((nightOn ? THEMES_NIGHT : THEMES)[themeIdx])
#define C_BLOCK  (TH.block)
#define C_ROADM  (TH.road)
#define C_PARK   (TH.park)
#define C_WATER  (TH.water)
#define C_ROUTE  (TH.route)
#define C_ROUTE2 (TH.route2)

// Option B 昼夜通透 3D 楼块 & 扩展索引配色（musicA.218：昼压暗雾白 + 夜提亮深蓝 + 双面光影墙 + 路缘描边 + 建筑投影）
#define DN_D_ROOF      0xFFFF   // 日间雾白楼顶 (musicA.218 压暗防过曝)
#define DN_D_ROOF_T    0xFFFF   // 日间高层雾白楼顶
#define DN_D_ROOF_E    0x324B   // 日间深灰蓝屋顶棱边（musicA.223 续作描边加深，原 0x4B4F）
#define DN_D_WALL      0xBE5B   // 日间受光墙面（冰灰白）
#define DN_D_WALL_LIT  0xBE5B
#define DN_D_WALL_SHD  0x5370   // 日间背光侧墙（冷蓝灰，.223 续作压暗拉开屋顶-侧墙对比）
#define DN_D_ROAD_CAS  0x23B1   // 日间道路外描边（抗锯齿）
#define DN_D_ROAD_ART  0xE75D   // 日间主干道雾白
#define DN_D_SHADOW    0x2412   // 日间建筑地面投影
#define DN_N_ROOF      0x2A6D   // 夜间钢蓝楼顶 (musicA.218 提亮)
#define DN_N_ROOF_T    0x4330   // 夜间高层楼顶（略亮）
#define DN_N_ROOF_E    0x64B6   // 夜间青灰玻璃棱边（.223 续作提亮，深蓝底上轮廓更清）
#define DN_N_WALL      0x19CA   // 夜间受光侧墙
#define DN_N_WALL_LIT  0x19CA
#define DN_N_WALL_SHD  0x1147   // 夜间背光深蓝墙
#define DN_N_ROAD_CAS  0x430F   // 夜间道路微光青蓝描边
#define DN_N_ROAD_ART  0x4B71   // 夜间主干道高亮
#define DN_N_SHADOW    0x0906   // 夜间投影（同地面深蓝）
// musicA.185：样式18「晨昏双景」m04 语义帧查色源色（RGB888，喂 mapfc_cls_pal；与预览图 565 色值一致）
// musicA.186 样式18 方案 A（S3-Gate M04 精调沙盘：晨曦暖白 / 午夜极光）
#define MFC_D_COL0   0xD9D6CE   // 地面 温润浅米灰
#define MFC_D_COL1   0xFFFFFF   // 道路 纯白主路
#define MFC_D_COL2   0xB2D8B2   // 绿地 清新薄荷
#define MFC_D_COL3   0x84C0E8   // 水面 晴空蓝
#define MFC_D_ROUTE  0xFFD43B   // 路线 金黄
#define MFC_D_EDGE   0xB88B14   // 路线描边
#define MFC_D_PASSED 0x969DA6
#define MFC_D_ROOF   0xFAF9F5   // 楼顶 雪白
#define MFC_D_SIDE   0x8A8880   // 楼侧 深石板暗墙
#define MFC_N_COL0   0x060A10   // 地面 OLED 深黑
#define MFC_N_COL1   0x1F364D   // 道路 钢蓝主路
#define MFC_N_COL2   0x091D19   // 绿地 深林
#define MFC_N_COL3   0x091C30   // 水面 午夜蓝
#define MFC_N_ROUTE  0xFFD866
#define MFC_N_EDGE   0x2A3F52   // 路线描边 暗钢蓝
#define MFC_N_PASSED 0x4A5560
#define MFC_N_ROOF   0x243B50   // 楼顶 深青灰
#define MFC_N_SIDE   0x0B141E   // 楼侧 深暗墙
// musicA.150：样式16 的地图铺满整块圆屏（参考图地面一直画到表圈，没有暗环）
#define DN_MAP_R     232.0f

// musicA.227：样式19「立体城市3D」三面明暗矢量棱柱、高对比双档道路与天际雾色（日间蓝紫棱柱 / 夜间皇家蓝棱柱）
#define PRISM_D_GROUND    0xCEFC   // #CFD9EA 冷蓝灰街区（实机 AMOLED 拉开与纯白道路对比度）
#define PRISM_D_PAD       0xC69C   // #C6D2E6 建筑基底垫色
#define PRISM_D_ROAD      0xFFFF   // #FFFFFF 纯白街道
#define PRISM_D_ROAD_CAS  0x9D58   // #9BAAC6 清晰石板蓝灰路边
#define PRISM_D_ROAD_ART  0xFF97   // #FFF0BE 主干/高架暖白
#define PRISM_D_PARK      0x8ED5   // #8CDAA8 清雅薄荷绿地（对齐实拍日间草坪）
#define PRISM_D_WATER     0x1D1F   // #1CA0FF 晴空湖蓝
#define PRISM_D_SHADOW    0xBE5B   // #BDC9DC 建筑地面投影
#define PRISM_D_ROOF      0x9D9F   // #9BB2F8 常规蓝紫楼顶
#define PRISM_D_ROOF_T    0xADFF   // #A9BEFF 高层亮蓝紫楼顶
#define PRISM_D_ROOF_E    0x6C3A   // #6C84D6 屋顶与棱角细描边
#define PRISM_D_WALL_LIT  0x84FD   // #829CEB 左侧受光墙
#define PRISM_D_WALL_MID  0x6C1A   // #6982D6 正面墙
#define PRISM_D_WALL_SHD  0x4B37   // #4F67B8 右侧背光暗墙
#define PRISM_D_HAZE      0xDF1E   // #DAE3F2 地平线雾色
#define PRISM_D_SKY       0xB67F   // #B8CEFA 顶部天空蓝

#define PRISM_N_GROUND    0x00A4   // #061526 深海军蓝地面
#define PRISM_N_PAD       0x08E6   // #0A1D32 夜间建筑基底
#define PRISM_N_ROAD      0x3B55   // #3E68AC 钢蓝街道
#define PRISM_N_ROAD_CAS  0x198B   // #1A3158 深靛路边
#define PRISM_N_ROAD_ART  0x649D   // #6090EA 高亮主干道
#define PRISM_N_PARK      0x028A   // #045054 深翡翠绿地
#define PRISM_N_WATER     0x022B   // #044458 深海青水面
#define PRISM_N_SHADOW    0x0062   // #030B16 地面投影
#define PRISM_N_ROOF      0x229B   // #2452DE 常规皇家蓝楼顶
#define PRISM_N_ROOF_T    0x333E   // #3064F6 高层亮蓝楼顶
#define PRISM_N_ROOF_E    0x4C1F   // #4D80FF 夜间亮蓝屋顶棱边
#define PRISM_N_WALL_LIT  0x19F6   // #1B3FB5 左侧受光蓝墙
#define PRISM_N_WALL_MID  0x1171   // #122C88 正面深蓝墙
#define PRISM_N_WALL_SHD  0x08CB   // #0A1A58 右侧暗蓝背光墙
#define PRISM_N_HAZE      0x0927   // #08243A 夜间地平线雾
#define PRISM_N_SKY       0x0062   // #030C16 夜间深空

// musicA.247：样式18「晨昏双景」海外自研矢量 3D 棱柱与地面色板（晨曦暖白沙盘 / 午夜极光沙盘）
#define MFC3D_D_GROUND    0xDF19   // #DDD8CE 温润浅米灰沙盘地
#define MFC3D_D_PAD       0xD6B8   // #D4CFC4 建筑基底垫色
#define MFC3D_D_ROAD      0xFFFF   // #FFFFFF 纯白街道
#define MFC3D_D_ROAD_CAS  0xAD55   // #AAA8A2 暖灰路缘
#define MFC3D_D_ROAD_ART  0xFFF6   // #FFF8D8 晨曦暖白主干道
#define MFC3D_D_PARK      0xB6D6   // #B2D8B2 清新薄荷绿地
#define MFC3D_D_WATER     0x861D   // #84C0E8 晴空蓝水系
#define MFC3D_D_SHADOW    0xC636   // #C2BEB4 地面柔影
#define MFC3D_D_ROOF      0xFFDF   // #FAF9F5 雪白楼顶
#define MFC3D_D_ROOF_T    0xFFFF   // #FFFFFF 高层雪白顶
#define MFC3D_D_ROOF_E    0x8C50   // #8A8880 石板棱线
#define MFC3D_D_WALL_LIT  0xE71C   // #E6E3DC 晨光受光墙
#define MFC3D_D_WALL_MID  0xBDF6   // #BCB9B0 石板中墙
#define MFC3D_D_WALL_SHD  0x7BCE   // #7A7870 深石板暗墙
#define MFC3D_D_HAZE      0xE73B   // #E8E4DA 晨雾地平线
#define MFC3D_D_SKY       0xC69F   // #C6D2F8 晨空微蓝

#define MFC3D_N_GROUND    0x0842   // #060A10 OLED 午夜深黑地
#define MFC3D_N_PAD       0x0883   // #09121B 夜间建筑基底
#define MFC3D_N_ROAD      0x21CA   // #1F3850 钢蓝街道
#define MFC3D_N_ROAD_CAS  0x10C5   // #111A28 深青路缘
#define MFC3D_N_ROAD_ART  0x3B10   // #3A6284 极光钢蓝主干道
#define MFC3D_N_PARK      0x08E3   // #091D19 深林绿地
#define MFC3D_N_WATER     0x08E6   // #091C30 午夜深蓝水
#define MFC3D_N_SHADOW    0x0021   // #020508 地面投影
#define MFC3D_N_ROOF      0x2A6E   // #264B6E 深青灰楼顶
#define MFC3D_N_ROOF_T    0x3B53   // #3B6A96 高层微光青顶
#define MFC3D_N_ROOF_E    0x6C97   // #6C92B8 极光冰青棱边
#define MFC3D_N_WALL_LIT  0x21C9   // #1E384C 受光青灰墙
#define MFC3D_N_WALL_MID  0x1147   // #12283A 中调午夜墙
#define MFC3D_N_WALL_SHD  0x08A4   // #0A141E 深暗背光墙
#define MFC3D_N_HAZE      0x08C5   // #0A1A28 午夜地平线雾
#define MFC3D_N_SKY       0x0041   // #02080E 午夜深空

// musicA.226：导航页单指上下滑动缩放（250m–1100m，25m 步进显示，双击恢复车速自适应）
#define PRISM_ZOOM_MIN_M  250.0f
#define PRISM_ZOOM_MAX_M  1100.0f
#define PRISM_ZOOM_REF_PX 480.0f
bool mapZoomGesture = false;
bool mapZoomManual = false;
bool mapZoomAutoFlash = false;
float mapZoomRangeM = 550.0f;
float mapZoomStartM = 550.0f;
unsigned long mapZoomHudUntil = 0;
unsigned long mapZoomLastTapAt = 0;

static inline int16_t rd16(const uint8_t *p) { return (int16_t)(p[0] | (p[1] << 8)); }
static inline uint16_t rdu16(const uint8_t *p) { return (uint16_t)(p[0] | (p[1] << 8)); }
static inline int32_t rd32(const uint8_t *p) { return (int32_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24)); }

// ---- 大块数据接收（'M'）----
struct Bulk {
  uint8_t *buf; uint32_t cap;
  int id; uint32_t total; uint16_t parts; uint16_t got; bool done;
  uint8_t mask[512];        // 每片一位，最多 4096 片
};
Bulk bulks[15];            // 1=地图 2=路线 3=栅格 4=原路线；5=音乐封面；6 预留上游 TYPE_COVER；7=电子吧唧；8=开机背景(musicA.17)；9=路口放大图全图(musicA.26)；10=路口图预览(musicA.30)；11=中央自定义精灵(musicA.50)；12=封面流队列(FO-225b)；13=高德原生 3D 底图 P3D(musicA.163)；14=m04 语义帧(musicA.185)
#define P3D_MAX 420000     // P3D 一帧的压缩上限（1024² 4bit 游程压缩，实测远小于此）
#define MAPFC_MAX 192000   // musicA.185：mapfc 一帧载荷上限（协议 MAPFC_MAX_BYTES=192KB）

// ---- v4.4 原路线（导入的高德分享路线）：导航时画成一条淡色细线，走错路时能看到原来该走哪 ----
#define GHOST_PTS 6000
#define GHOST_MAX (12 + 4 * GHOST_PTS + 64)
int32_t *ghostX = nullptr, *ghostY = nullptr, *gbBox = nullptr;
int ghostN = 0, ghostFrame = -1;

// ---- v2.5 图片地图（天地图）----
#include "../../RasterContinuity.h"
#define RASTER_MAX_BYTES (500 * 1024)   // 压缩后最大字节数
#define RASTER_MAX_PX    (1300 * 1300)  // 最多像素数
#define RASTER_BUF_BYTES (((1300 + 15) / 16) * ((1300 + 15) / 16) * 128)   // v2.6 按 16×16 小块存放
int rasBW = 0;                          // 每行多少个小块
uint8_t *rasterBuf = nullptr;           // 每像素 4 位颜色编号
bool rasterValid = false;
// musicA.157：瓦片落地计数（诊断「瓦片突然消失」：是装上了空白块，还是手机停了）
uint32_t rasInstallCnt = 0;   // 成功安装的块数
uint32_t rasRejectCnt  = 0;   // 被门闸拒收的块数
uint32_t rasBlankCnt   = 0;   // 其中「几乎全空白」被挡下的块数
uint8_t *rasterBackBuf = nullptr;
RasterHeader rasterBackHeader = {};
bool rasterBackValid = false;

int rasterFrame = -1;
int32_t rasX0 = 0, rasY0 = 0;           // 左上角（米）
int rasW = 0, rasH = 0;
float rasMpp = 2.0f;                    // 每像素多少米
unsigned long rasterAt = 0, vectorAt = 0;
bool pendingBuildingCapability = false;
int  pendingBuildingCapabilityN = 0;    // musicA.29：还要再发几条 CAP,BLD,1
String pendingAck = "";     // 待发给手机的确认

// ---- 地图块（正在显示的）----
uint8_t *mapShow = nullptr;
bool mapValid = false;
int mapFrame = -1;
int32_t mapOx = 0, mapOy = 0;     // 地图块原点（米，手机坐标系）
int mapFeatN = 0;
uint32_t *featOff = nullptr;      // 每个要素的点数据在 mapShow 里的位置
uint16_t *featNp = nullptr;       // 点数
uint8_t *featCls = nullptr;       // 类别（最高位 = 面）
int16_t *featBox = nullptr;       // 外框 minx,miny,maxx,maxy（相对原点，米）

// ---- 路线 ----
int32_t *routeX = nullptr, *routeY = nullptr;
int routeN = 0, routeFrame = -1;
int32_t *rbBox = nullptr;         // 每 32 个点一组的外框
#define RB_STEP 32
#define LIGHT_MAX 600
int32_t *lightX = nullptr, *lightY = nullptr;   // v3.2 路线上的红绿灯（米）
float *lightU = nullptr;                        // v3.2 红绿灯在路线上的位置（段号 + 段内比例）
int lightN = 0;
float routeProg = -1;             // v3.0 车在路线上走到哪了：段号 + 段内比例（-1 = 还没对上）
float *routeCum = nullptr;        // v5.0 每个路线点离起点的路程（米），给路况颜色用
uint8_t *routeCurv = nullptr;     // v6.1 每个路线点的弯急程度：0 直/缓，1 中弯，2 急弯
// v5.0 路况：缓行/拥堵的路段（离起点的米数），"#u,起,止,状态,..."；状态 2 缓行 3 拥堵 4 严重拥堵
#define TRAF_MAX 40
int trafN = 0;
int32_t trafA[TRAF_MAX], trafB[TRAF_MAX];
uint8_t trafS[TRAF_MAX];
// v5.0 提示条：重新规划中（"#y,1/0"）、更快路线（"#h,省几分钟" / "#h"）、GPS 信号弱（"#x,1/0"）
unsigned long rerouteAt = 0, fasterAt = 0;
int fasterMin = 0;
bool gpsWeak = false;
unsigned long routeSearchAt = 0;  // v3.0 上次全路线搜索的时间

// ---- 当前位置 ----
bool mapOn = true;
int posFrame = -1;
float posX = 0, posY = 0, posHdg = 0, posKmh = 0;
unsigned long posAt = 0;
float viewHdg = 0, viewScale = 0.7f;
float corrX = 0, corrY = 0;          // v2.6 位置偏差（米），逐渐减小到 0
unsigned long corrAt = 0;
float hdgRate = 0;                   // v6.7 正在转弯的速度（度/秒，顺时针为正）
int leadMs = 300;                    // v6.7 预判提前量（毫秒）
float viewTargetHdg = 0;             // v6.7 地图朝向要追的目标（预判后的朝向）
