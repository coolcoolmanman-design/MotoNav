#pragma once
// musicA.252 轻奢节日皮肤调色板（A1 圆弧光带微徽 + B1 高定宝石切面涂装箭头 + 玻璃 HUD 细镶边）：
// 须在 MapHud/CameraOverlay/NavigationPage/Atmosphere 之前包含（.ino 已排好）。
// 交通语义色锁定：红绿灯、限速红环白盘、警告、超速、低电/充电色不参与联动。
#include <stdint.h>

static uint8_t atmoMarker = 0;   // 节日 id（0 标准 1春节 2元宵 3清明 4端午 5中秋 6国庆 7圣诞 8元旦）

static inline uint16_t fest565(int r, int g, int b) {
  return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

struct FestPal {
  uint16_t plate;    // B1 箭头左亮面 / 节日主漆面
  uint16_t plate2;   // B1 箭头右暗面 / 节日深漆面
  uint16_t accent;   // 金属镶边 / 进度弧 / 玻璃胶囊细描边
  uint16_t glow;     // 柔光晕 / 顶部圆弧流光带
  uint16_t ink;      // 主文字（纯白/暖白）
  uint16_t sub;      // 次文字
};

// 全 8 节日高定涂装色板（与 A1+B1 确认稿 1:1 对应）：
//  1 春节 朱红鎏金 / 2 元宵 绯红琉璃 / 3 清明 汝窑青瓷 / 4 端午 翡翠墨绿
//  5 中秋 星夜靛蓝 / 6 国庆 曜红宝石 / 7 圣诞 松翠霜白 / 8 元旦 香槟铂金
static const FestPal FEST_PAL[9] = {
  {0, 0, 0, 0, 0, 0},
  {fest565(226, 46, 38),  fest565(164, 24, 22),  fest565(252, 208, 84),  fest565(255, 168, 56),  fest565(255, 248, 232), fest565(246, 214, 152)}, // 春节
  {fest565(212, 42, 68),  fest565(148, 22, 46),  fest565(255, 212, 118), fest565(255, 178, 72),  fest565(255, 246, 226), fest565(244, 206, 156)}, // 元宵
  {fest565(72, 174, 146), fest565(42, 124, 102), fest565(222, 248, 236), fest565(132, 232, 198), fest565(246, 254, 248), fest565(198, 234, 216)}, // 清明
  {fest565(36, 152, 108), fest565(18, 102, 74),  fest565(244, 210, 104), fest565(86, 224, 156),  fest565(244, 254, 246), fest565(186, 232, 204)}, // 端午
  {fest565(52, 86, 168),  fest565(28, 48, 108),  fest565(252, 226, 146), fest565(248, 216, 124), fest565(252, 248, 236), fest565(204, 218, 244)}, // 中秋
  {fest565(232, 44, 34),  fest565(170, 22, 20),  fest565(255, 216, 86),  fest565(255, 184, 60),  fest565(255, 248, 228), fest565(248, 216, 154)}, // 国庆
  {fest565(34, 138, 84),  fest565(18, 92, 56),   fest565(238, 248, 255), fest565(236, 74, 66),   fest565(248, 254, 250), fest565(202, 234, 216)}, // 圣诞
  {fest565(248, 206, 106),fest565(198, 148, 58), fest565(255, 248, 224), fest565(108, 212, 255), fest565(255, 250, 234), fest565(246, 224, 174)}, // 元旦
};

static inline bool festActive() { return atmoMarker >= 1 && atmoMarker <= 8; }
static inline const FestPal &festPal() { return FEST_PAL[festActive() ? atmoMarker : 1]; }
