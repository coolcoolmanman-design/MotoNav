#pragma once
// 双核逐行渲染调度。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// ---- v5.7 / musicA.231 第二个核心帮忙画：静态分半 + 原子行块池动态抢活 ----
TaskHandle_t helperTask = nullptr;
SemaphoreHandle_t helpGo = nullptr, helpDone = nullptr;
void (*volatile helpFn)(int y0, int y1, int step) = nullptr;
volatile int helpY0 = 0, helpY1 = 0;
volatile bool helpSteal = false;
static volatile int rwNextY = 0;
static int rwEndY = 0;
static int rwBandH = 16;

static inline void rwDrainSteal() {
  void (*fn)(int, int, int) = helpFn;
  if (!fn) return;
  for (;;) {
    int y0 = __atomic_fetch_add(&rwNextY, rwBandH, __ATOMIC_RELAXED);
    if (y0 >= rwEndY) break;
    int y1 = y0 + rwBandH;
    if (y1 > rwEndY) y1 = rwEndY;
    fn(y0, y1, 1);
  }
}

void helperLoop(void *) {
  for (;;) {
    xSemaphoreTake(helpGo, portMAX_DELAY);
    if (helpSteal) rwDrainSteal();
    else if (helpFn) helpFn(helpY0, helpY1, 1);
    xSemaphoreGive(helpDone);
  }
}

void helperInit() {
  helpGo = xSemaphoreCreateBinary();
  helpDone = xSemaphoreCreateBinary();
  // musicA.228/231：优先级 2（低于核心 0 推屏任务优先级 4），绝不打断在途 QSPI 推送；
  // 配合 parallelRowsSteal 动态行块抢活：推屏期间核 1 零空等持续领块，推屏一结束核 0 立刻抢剩余行块。
  // 栈加到 6144B，充裕容纳 rasterRows3D/prismRows3D 栈上 SRAM 行缓冲（~1.6KB）与中断现场。
  if (xTaskCreatePinnedToCore(helperLoop, "help", 6144, nullptr, 2, &helperTask, 0) != pdPASS) helperTask = nullptr;
}

// musicA.231：无锁原子行块池动态负载均衡（推屏占用核 0 期间核 1 持续推进，彻底消除静态分核等待气泡）
void parallelRowsSteal(void (*fn)(int, int, int), int y0, int y1, int bandH = 16) {
  if (!helperTask || y1 - y0 <= bandH) { fn(y0, y1, 1); return; }
  helpFn = fn;
  rwEndY = y1;
  rwBandH = bandH;
  __atomic_store_n(&rwNextY, y0, __ATOMIC_RELEASE);
  helpSteal = true;
  xSemaphoreGive(helpGo);
  rwDrainSteal();
  xSemaphoreTake(helpDone, portMAX_DELAY);
  helpSteal = false;
}

// 把 [y0, y1) 这些行分给两个核心：v6.0 主核心画上半，另一个核心画下半（圆形的东西上下对称，活一样多）
void parallelRows(void (*fn)(int, int, int), int y0, int y1) {
  if (!helperTask) { fn(y0, y1, 1); return; }
  int mid = (y0 + y1) / 2;
  helpSteal = false;
  helpFn = fn; helpY0 = mid; helpY1 = y1;
  xSemaphoreGive(helpGo);
  fn(y0, mid, 1);
  xSemaphoreTake(helpDone, portMAX_DELAY);
}

// musicA.143：自己指定分界行（3D 底图按开销分核；[y0,mid) 归调用的主核心，[mid,y1) 归核心 0 上的第二个任务）
void parallelRowsAt(void (*fn)(int, int, int), int y0, int y1, int mid) {
  if (!helperTask || mid <= y0 || mid >= y1) { fn(y0, y1, 1); return; }
  helpSteal = false;
  helpFn = fn; helpY0 = mid; helpY1 = y1;
  xSemaphoreGive(helpGo);
  fn(y0, mid, 1);
  xSemaphoreTake(helpDone, portMAX_DELAY);
}

// v2.5 画图片地图：屏幕上每个像素反算到地图图片上的位置，取颜色（只画圆环以内）
