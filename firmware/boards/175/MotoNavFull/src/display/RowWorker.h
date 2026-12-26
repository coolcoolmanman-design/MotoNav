#pragma once
// 双核逐行渲染调度。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// ---- v5.7 第二个核心帮忙画：把逐行的计算分给两个核心（各画一半的行）----
TaskHandle_t helperTask = nullptr;
SemaphoreHandle_t helpGo = nullptr, helpDone = nullptr;
void (*volatile helpFn)(int y0, int y1, int step) = nullptr;
volatile int helpY0 = 0, helpY1 = 0;

void helperLoop(void *) {
  for (;;) {
    xSemaphoreTake(helpGo, portMAX_DELAY);
    if (helpFn) helpFn(helpY0, helpY1, 1);
    xSemaphoreGive(helpDone);
  }
}

void helperInit() {
  helpGo = xSemaphoreCreateBinary();
  helpDone = xSemaphoreCreateBinary();
  // musicA.228：优先级 3→2（低于核心 0 推屏任务优先级 4），禁止打断在途 QSPI 整帧推送，
  // 推屏约 14ms 内核 1 先画上半屏，推完立刻由核 0 并发补齐下半屏，消除旋转撕裂且不掉帧。
  if (xTaskCreatePinnedToCore(helperLoop, "help", 4096, nullptr, 2, &helperTask, 0) != pdPASS) helperTask = nullptr;
}

// 把 [y0, y1) 这些行分给两个核心：v6.0 主核心画上半，另一个核心画下半（圆形的东西上下对称，活一样多）
void parallelRows(void (*fn)(int, int, int), int y0, int y1) {
  if (!helperTask) { fn(y0, y1, 1); return; }
  int mid = (y0 + y1) / 2;
  helpFn = fn; helpY0 = mid; helpY1 = y1;
  xSemaphoreGive(helpGo);
  fn(y0, mid, 1);
  xSemaphoreTake(helpDone, portMAX_DELAY);
}

// musicA.143：自己指定分界行（3D 底图按开销分核；[y0,mid) 归调用的主核心，[mid,y1) 归核心 0 上的第二个任务）
void parallelRowsAt(void (*fn)(int, int, int), int y0, int y1, int mid) {
  if (!helperTask || mid <= y0 || mid >= y1) { fn(y0, y1, 1); return; }
  helpFn = fn; helpY0 = mid; helpY1 = y1;
  xSemaphoreGive(helpGo);
  fn(y0, mid, 1);
  xSemaphoreTake(helpDone, portMAX_DELAY);
}

// v2.5 画图片地图：屏幕上每个像素反算到地图图片上的位置，取颜色（只画圆环以内）
