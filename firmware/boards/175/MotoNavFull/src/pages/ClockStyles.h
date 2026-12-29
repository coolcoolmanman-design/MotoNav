#pragma once
// ================= musicA.240：旧表盘代码已由 WatchfaceStudio.h 全面接管 =================
// 仅保留跨模块日期辅助函数与轻量兼容空桩，释放 ~22KB Flash 与 ~434KB PSRAM 缓存空间。

static const char *csWdName[7] = {"Sun","Mon","Tue","Wed","Thu","Fri","Sat"};
static const char *csMoName[12] = {"Jan","Feb","Mar","Apr","May","Jun",
                                   "Jul","Aug","Sep","Oct","Nov","Dec"};

static int csWeekday(int y, int m, int d) {
  if (m < 3) { m += 12; y--; }
  int h = (d + (13 * (m + 1)) / 5 + y + y / 4 - y / 100 + y / 400) % 7;
  if (h < 0) h += 7;
  static const int mp[7] = {6,0,1,2,3,4,5};
  return mp[h];
}

static void csDateText(char *out, size_t cap, int y, int m, int d) {
  if (m < 1 || m > 12) m = 1;
  snprintf(out, cap, "%s, %s %d", csWdName[csWeekday(y, m, d)], csMoName[m - 1], d);
}

void drawTopSlot() {}
void drawRingTicks() {}
void drawCenterClock() {}
void drawFullAnalog() {}
void tickFullFace() { faceDirty = true; }
void invalidateInfographCache() {}
