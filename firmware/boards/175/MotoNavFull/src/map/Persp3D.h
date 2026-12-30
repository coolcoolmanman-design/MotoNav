#pragma once
// musicA.168：高德原生 3D 底图（P3D），屏幕直出，与瓦片互不影响。
//
// 两个开关相互独立：
//   瓦片（小地图）= "#m,1/0"
//   P3D（原生 3D）= "#P3D,1/0"    开启后，3D 鸟瞰只画 P3D，绝不回退到瓦片
//
// 帧：iOS 已按固件几何（CX / 地平线 PY / 透视常数 D / 缩放 sc）把高德透视图反推成 233×233 屏幕图，
//     固件只做 2× 最近邻放大。帧格式见 docs/persp-3d-protocol.md 第 7 节。
// 解码：两个槽位交替写入，整帧解完才切换显示；解码失败保留上一帧。

#define P3D_SCREEN_SIDE 233
#define P3D_PACK_MAX    (200 * 1024)
#define P3D_SLOT_BYTES  28672                 // 233 × 117 字节（4bit）= 27261，取 28K
#define P3D_DEC_MAX     (2 * P3D_SLOT_BYTES)

bool p3dEnabled = false;                      // "#P3D,1/0"：原生 3D 底图开关（与瓦片独立）
uint8_t *p3dSlot[2] = {nullptr, nullptr};     // 解码槽位（4bit 索引，行优先）
uint16_t p3dSlotPal[2][16];                   // 每个槽位自己的调色板
int p3dCur = -1;                              // 当前显示的槽位，-1 = 还没有帧
float p3dSc = 0.6f;                           // 当前帧的缩放（px/m）；导航期间冻结 viewScale 到它
int32_t p3dAnchorX = 0, p3dAnchorY = 0;       // 帧渲染时车的位置（米）
float p3dBearing = 0;                         // 帧渲染时的朝向（度）
uint16_t p3dFrame = 0;
uint32_t p3dAt = 0, p3dCnt = 0, p3dRejCnt = 0;

// 原生 3D 底图开着 && 当前是 3D 鸟瞰：瓦片不参与绘制（即使还没收到 P3D 帧，也只铺底色）。
static inline bool p3dModeOn() { return false; }   // P3D removed: always raster/building path
static inline bool p3dHasFrame() { return p3dCur >= 0; }

// musicA.248：P3D 已下线，保留极简桩函数释放 ~4KB Flash
bool parseP3D(const uint8_t *p, uint32_t len) {
  (void)p; (void)len;
  p3dRejCnt++;
  return false;
}

void p3dDrawScreen(uint16_t *fb) { (void)fb; }

