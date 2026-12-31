#include "../boards/175/MotoNav/TrafficLightLab.h"
#include <cassert>
#include <cstdio>
// musicA.255: 徽外环形进度满环基准(totalMs)逻辑
int main() {
  TrafficLightLab lab;
  // 首次观测红灯 40s:满环
  assert(lab.receive("#TL,1,1,40000,4,0,1,3000", 1000));
  assert(lab.phases[1].ringPermille(1000) == 1000);
  // 10s 后(期间 1Hz 包刷新租约):剩 30/40 = 750
  for (int i = 1; i <= 10; ++i) {
    char buf[64];
    snprintf(buf, sizeof(buf), "#TL,1,1,%d,4,0,1,3000", 40000 - i * 1000);
    assert(lab.receive(buf, 1000 + i * 1000));
  }
  assert(lab.phases[1].ringPermille(11000) == 750);
  // 向下修正(跳到 10s):基准不重置,环 = 10/40 = 250
  assert(lab.receive("#TL,1,1,10000,4,0,1,3000", 12000));
  assert(lab.phases[1].ringPermille(12000) == 250);
  // 同方向变绿 25s:新相位,满环重置
  assert(lab.receive("#TL,1,4,25000,4,0,1,3000", 13000));
  assert(lab.phases[1].ringPermille(13000) == 1000);
  // 同相位读秒跳升(新周期 30s):满环重置
  assert(lab.receive("#TL,1,4,30000,4,0,1,3000", 14000));
  assert(lab.phases[1].ringPermille(14000) == 1000);
  for (int i = 1; i <= 15; ++i) {  // 1Hz 刷新租约,读秒 29..15
    char buf[64];
    snprintf(buf, sizeof(buf), "#TL,1,4,%d,4,0,1,3000", 30000 - i * 1000);
    assert(lab.receive(buf, 14000 + i * 1000));
  }
  assert(lab.phases[1].ringPermille(29000) == 500);
  // 清除后为 0
  assert(lab.receive("#TL,0", 30000));
  assert(lab.phases[1].ringPermille(30000) == 0);
  printf("TrafficLightLab ring baseline OK\n");
  return 0;
}
