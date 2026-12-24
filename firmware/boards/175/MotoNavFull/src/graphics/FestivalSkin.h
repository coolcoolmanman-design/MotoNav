#pragma once
// musicA.215 节日皮肤调色板（八节日元素联动）：车标底板 / HUD 胶囊 / 图标底板 /
// 车道 / 车速徽 / 指南针 / 倒计时环共用一套节日色，对照 skin-elements-preview-v2。
// 须在 MapHud/CameraOverlay/NavigationPage/Atmosphere 之前包含（.ino 已排好）。
// 交通语义色锁定：红绿灯、限速红环白盘、警告、超速、低电/充电色不参与联动。
#include <stdint.h>

static uint8_t atmoMarker = 0;   // 节日 id（0 标准 1春节 2元宵 3清明 4端午 5中秋 6国庆 7圣诞 8元旦）

static inline uint16_t fest565(int r, int g, int b) {
  return (uint16_t)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
}

struct FestPal {
  uint16_t plate;    // 胶囊/底板主色（深）
  uint16_t plate2;   // 渐变下端（更深）
  uint16_t accent;   // 描边/点缀（金/银/红等）
  uint16_t ink;      // 主文字（暖白/奶油）
  uint16_t sub;      // 次文字
};

// 与效果图逐节日对应：
//  春节 朱红底金描边 / 元宵 深红底金字 / 清明 柳绿底白字 / 端午 墨绿竹节描边
//  中秋 靛蓝银月点缀 / 国庆 正红底金描边 / 圣诞 深绿红描边+雪顶 / 元旦 朱红金+彩带
static const FestPal FEST_PAL[9] = {
  {0, 0, 0, 0, 0},
  {fest565(150, 26, 22),  fest565(104, 14, 14),  fest565(240, 196, 64),  fest565(255, 243, 214), fest565(248, 205, 140)}, // 春节
  {fest565(122, 20, 34),  fest565(84, 10, 26),   fest565(248, 205, 110), fest565(255, 240, 205), fest565(246, 196, 150)}, // 元宵
  {fest565(38, 102, 72),  fest565(24, 74, 54),   fest565(196, 232, 196), fest565(244, 252, 244), fest565(190, 226, 198)}, // 清明
  {fest565(16, 92, 66),   fest565(8, 62, 46),    fest565(150, 220, 170), fest565(240, 252, 240), fest565(170, 224, 190)}, // 端午
  {fest565(28, 44, 96),   fest565(16, 28, 68),   fest565(248, 220, 150), fest565(250, 246, 226), fest565(196, 210, 240)}, // 中秋
  {fest565(172, 24, 20),  fest565(122, 14, 14),  fest565(250, 210, 80),  fest565(255, 246, 220), fest565(250, 214, 150)}, // 国庆
  {fest565(18, 84, 52),   fest565(10, 58, 38),   fest565(226, 64, 52),   fest565(248, 252, 248), fest565(196, 232, 205)}, // 圣诞
  {fest565(158, 32, 28),  fest565(110, 18, 20),  fest565(250, 205, 80),  fest565(255, 246, 224), fest565(248, 212, 160)}, // 元旦
};

static inline bool festActive() { return atmoMarker >= 1 && atmoMarker <= 8; }
static inline const FestPal &festPal() { return FEST_PAL[festActive() ? atmoMarker : 1]; }
