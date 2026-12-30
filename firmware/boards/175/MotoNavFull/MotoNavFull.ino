// MotoNav 1.75：程序入口与运行调度。
// v7.12.9-junction.10：保留独立卡片框架；缺少右转数据改为灰色箭头和灰色实心圆。
// 文件职责、依赖和验证结果见工程目录的“源码结构说明.txt”。
// 实现头文件只由此入口包含，保持原编译顺序和内联优化。
#include "src/core/FirmwareConfig.h"
#include <Arduino.h>
#include <MotoNavIpcStackGuard.h>   // v7.12.10-ui.2 IPC 任务栈守卫（蓝牙初始化栈越界防开机重启，上游 pages.4 同款）
#include "src/core/DeviceContext.h"
#include "src/core/CrashCrumb.h"            // musicA.143：重启现场面包屑（须早于 DisplayPipeline / MapFrame）
#include "src/core/FunctionDeclarations.h"
#include "src/connectivity/Bluetooth.h"
#include "src/display/DisplayPipeline.h"
#include "src/graphics/VectorDrawing.h"
#include "src/graphics/ProgressRings.h"
#include "src/power/Battery.h"
#include "src/imu/Imu.h"           // v7.12.9-ui.9 板载 IMU（探测 QMI8658/LSM6DSL/SC7A20，依赖 Wire+Battery.h）
#include "src/imu/AutoRotate.h"     // musicA.110 / FO-260：自适应旋转（重力 → 四分向 setScreenDeg）
#include "src/graphics/StatusWidgets.h"
#include "src/graphics/LaneDrawing.h"
#include "src/graphics/TextBitmaps.h"
#include "src/graphics/GlyphText.h"              // musicA.147 字形图集拼字（自带 GlyphAtlas147.h，须晚于 DisplayPipeline）
#include "src/protocol/TextBitmapReceiver.h"
#include "src/graphics/DynamicBg.h"              // musicA.37 预设动态背景（必须早于 HomePage 的 bgSrc）
#include "src/pages/HomePage.h"
#include "src/pages/ClockStyles.h"               // musicA.37 上方槽 / 9 时间样式 / 全屏指针表盘（必须晚于 HomePage）
#include "src/power/PowerKey.h"   // ui.15 PWR 短按息屏 / 长按电源菜单（要用到 HomePage.h 的 page、WAIT_*）
#include "src/pages/Screensaver.h"   // musicA.23 待机屏保（要用 PowerKey.h 的 lastBrightness / screenOff）
#include "src/pages/PairingPage.h"
#include "src/pages/ArrivalAnimation.h"
#include "src/pages/IncomingCall.h"
#include "src/pages/WeatherPage.h"
#include "src/pages/GForcePage.h"   // v7.12.9-ui.6 上划 G 值速度页（G 值模拟）
#include "src/pages/TpmsPage.h"     // v7.12.9-ui.6 下划胎压页（模拟数据，待 BLE 气嘴）
#include "src/pages/BadgePage.h"                       // 须先于 PageNavigation（badgeStep / 右滑吧唧）
#include "src/pages/MusicBg.h"                         // ui.6 须早于 PageNavigation（drawMusicAmbient 调用它）
#include "src/pages/PageNavigation.h"
#include "src/map/MapState.h"
#include "src/map/VectorMapReceiver.h"
#include "src/storage/MediaFlash.h"              // musicA.46 壁纸/吧唧 ffat（须早于 RasterDecoder 写盘钩子）
#include "src/map/RasterDecoder.h"
#include "src/map/RasterWorkQueue.h"                   // phone.8 分步换图：处理中保留旧图，完成后才 ACK K,3
#include "src/display/RowWorker.h"
#include "src/map/Tilt3D.h"                          // musicA.134 3D 鸟瞰（须早于 RasterRenderer / RouteRenderer）
#include "src/map/Persp3D.h"                         // musicA.163 高德原生 3D 底图（须晚于 Tilt3D、早于 RasterRenderer）
#include "src/map/MapfcRender.h"                     // musicA.185 样式18「晨昏双景」m04 语义帧（须早于 RasterRenderer）
#include "src/map/RasterRenderer.h"
#include "src/map/Bld3D.h"                        // musicA.227 样式19 矢量 3D 建筑棱柱引擎
#include "src/map/RouteRenderer.h"
#include "src/protocol/BulkReceiver.h"
#include "src/power/BatteryPolling.h"
#include "src/connectivity/Notifications.h"
#include "src/map/MapPrimitives.h"
#include "src/graphics/FestivalSkin.h"    // musicA.215 节日调色板（须早于 MapHud/CameraOverlay/HUD/Atmosphere）
#include "src/map/MapHud.h"
#include "src/map/CameraOverlay.h"
#include "src/map/NavigationMarkers.h"
#include "src/map/RadarEffects.h"
#include "src/map/CrossImage.h"                 // musicA.26 路口放大图（bulk type 9），须在 MapHud/NavigationMarkers/RadarEffects 之后
#include "src/graphics/Atmosphere.h"            // musicA.214 氛围粒子/挂件（须早于 MapFrame/CommandReceiver）
#include "src/pages/CyclingPage.h"              // musicA.232 自行车健身三页码表（须早于 MapFrame/CommandReceiver）
#include "src/pages/WatchfaceStudio.h"          // musicA.238 12 款纯黑 AMOLED 表盘工坊与长按表盘廊
#include "src/map/MapFrame.h"
#include "src/pages/NavigationPage.h"
#include "src/connectivity/Wifi3DStream.h"
#include "src/protocol/CommandReceiver.h"
#include "src/connectivity/DeviceName.h"
#include "src/diagnostics/RenderBenchmarks.h"

// 初始化：硬件、画布、持久化设置及蓝牙服务。
void setup() {
  makeBleName();                                       // v7.0 先算好蓝牙名（首页要显示）
  Serial.begin(115200);
  Serial.setTxTimeoutMs(0);   // 没打开串口监视器时打印不等待（v1.2 的修复）
  // musicA.117：把三个大缓存放进 PSRAM，给 WiFi 驱动腾出内部连续 RAM
  rxqAlloc(); dynamicBgAlloc(); musicBgAlloc();
  Serial.printf("[MEM] psram-globals int_free=%u largest=%u\n",
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
  Serial.printf("Reset reason=%d, sleep wake=%d\n", (int)esp_reset_reason(),
                (int)esp_sleep_get_wakeup_cause());
  crumbBootReport();                                   // musicA.143：打印并存档上一次重启的现场
  Wire.begin(IIC_SDA, IIC_SCL);
  touchInit();                                         // v5.2 触摸屏
  batInit();                                           // v6.8 电源芯片（电量）
  imuInit();                                           // v7.12.9-ui.9 板载 IMU 探测（G 页真实数据）
  pwrKeyInit();                                        // v7.12.9-ui.3 PWR 短按息屏（PEKEY 中断使能）

  // v2.3 读取保存的屏幕数据线速度（默认 40MHz，和官方示例一样）
  {
    Preferences pr;
    pr.begin("motonav", true);
    qspiMHz = pr.getInt("qspi", 40);
    // musicA.144：一次性把屏幕数据线拉到 80MHz（本板实测稳定，推屏 70ms → 50ms）。
    // 只用一次，之后 App 发 "#q,40" 仍可改回去，不会被这里覆盖。
    if (!pr.getBool("qspi80_v144", false)) {
      qspiMHz = 80;
      pr.putInt("qspi", 80);
      pr.putBool("qspi80_v144", true);
    }
    atmoLoad(pr);                              // musicA.214 氛围状态 NVS 恢复
    screenRot = pr.getInt("rot", 0) & 3;                            // v6.2 圆屏方向
    setScreenDeg(pr.getInt("rotd", screenRot * 90), false);         // v6.4 任意角度
    autoRotateLoad();                                      // musicA.110 / FO-260 自适应旋转 NVS
    bootBrand = BootAnimation::valid(pr.getInt("bootbrand", BootAnimation::Zelda40Id));   // 塞尔达40周年特别版：默认新开机动画（用户改过则沿用其设置）
    faceId = 0;                                                        // musicA.19 表盘选择下线，恒默认
    // 二期C 组件槽配置（musicA.8）：颜色 RGB565（0 = 自动）、槽掩码
    slotTimeColor = pr.getUShort("fc_tc", 0);
    slotBattColor = pr.getUShort("fc_bc", 0);
    slotConnColor = pr.getUShort("fc_cc", 0);
    slotTpmsColor = pr.getUShort("fc_pc", 0);
    slotMask = pr.getUChar("fc_mk", 0x0F);
    // musicA.17 六槽表盘：三槽功能/颜色 + 载具形态
    faceSlotFunc[0] = pr.getUChar("fc2_f0", 0) & 7;
    faceSlotFunc[1] = pr.getUChar("fc2_f1", 2) & 7;
    faceSlotFunc[2] = pr.getUChar("fc2_f2", 3) & 7;
    slotTLColor = pr.getUShort("fc2_c0", 0);
    slotTRColor = pr.getUShort("fc2_c1", 0);
    slotBTColor = pr.getUShort("fc2_c2", 0);
    slotVehColor = pr.getUShort("fc2_cv", 0);
    vehId = pr.getUChar("fc2_veh", 0) % 6;           // musicA.80：+ 申花 = 5
    const bool needBootShMigrate = !pr.getBool("boot_sh_v80", false);
    rlZoomOn = pr.getBool("rl_zoom", false);         // musicA.80：等红灯微远推（默认关）
    // musicA.136：强制「均衡」密楼；清掉 musicA.135 可能写入的 0(流畅无挤出)
    t3dQuality = T3D_QUALITY_DEFAULT;
    if (pr.getInt("t3dq", T3D_QUALITY_DEFAULT) != T3D_QUALITY_DEFAULT) {
      pr.putInt("t3dq", T3D_QUALITY_DEFAULT);
    }
    comboGender = pr.getUChar("cs_gen", 0) & 1;      // musicA.55 组合索引
    comboVehicle = pr.getUChar("cs_veh", 3) % 8;
    comboUseBuiltin = pr.getBool("cs_bi", true);
    badgeMode = pr.getUChar("bt_mode", 0) & 1;               // musicA.18 吧唧显示模式
    coverSpinEnabled = pr.getBool("cvrspin", true);          // v7.12.10 音乐封面旋转开关
    saverEnabled = pr.getBool("saver", true);                // musicA.25 屏保开关（App「屏幕保护」，默认开）
    saverStyle = pr.getBool("saverStyle", false);            // musicA.182 屏保样式（App「屏保样式」，默认表情）
    crossEnabled = pr.getBool("cross", true);                // musicA.26 路口放大图开关（App「路口放大图」，默认开）
    hidMusicMode = pr.getBool("mediahid", false);
    // musicA.144：一次性修回快速刷屏。.143 之前 flushWait 把「偶发卡顿」误判成「快刷不可用」，
    // 自动 saveAndRestart("fastf",0) 把开关永久写死成 false；.143 已不再误关，但已经写进去的
    // 旧值会一直生效（实测推屏 117ms、帧率 8fps 就是这个原因）。这里做一次性迁移强制打开。
    fastFlushOn = pr.getBool("fastf", true);
    if (!pr.getBool("fastf_fix144", false)) {
      fastFlushOn = true;
      pr.putBool("fastf", true);
      pr.putBool("fastf_fix144", true);
    }
    lpModeOn = pr.getBool("lp_on", false);                   // musicA.50 省电
    lpAutoOn = pr.getBool("lp_auto", true);                  // ≤10% 自动开（默认开）
    pwrBatOffAllow = pr.getBool("pwr_bat_off", false);       // 电池短按息屏（默认关）
    idleAutoOffOn = pr.getBool("idle_off", true);            // musicA.106：闲置 5 分钟自动关机（默认开）
    // musicA.37：六槽改造 + 预设动态背景（开机保持旧观感，等 App 连上同步）
    topFunc    = pr.getUChar("fc3_top", 0) % 6;           // musicA.40：0..5（5=隐藏）
    centerFunc = pr.getUChar("fc3_ctr", 0) % 4;           // musicA.40：0..3（3=隐藏）
    clockStyle = pr.getUChar("fc3_sty", 0) % 9;
    fullFaceAB = pr.getUChar("fc3_ab", 0) % 3;            // musicA.58：0 A / 1 B / 2 C Infograph
    dynBgOn    = pr.getBool("bg_on", false);
    dynBgStyle = pr.getUChar("bg_sty", 0) % 9;       // musicA.90：style 8 申花体育场白天
    dynBgSpeed = pr.getUChar("bg_spd", 18);
    dynBgAuto  = false;                                  // musicA.40：始终深色，忽略旧 bg_auto
    musicStyle = normalizeMusicStyle(pr.getUChar("mstyle", 0));  // musicA.237：0..3（旧 6→0, 7→2）
    musicBgMode = pr.getUChar("mbg", 1) % (MBG_MODE_MAX + 1);  // 0 深黑 / 1 氛围流光(默认) / 2 封面柔焦 / 3 复古双色
    beelineMode = pr.getUChar("bee_mode", 0) & 1;              // musicA.242：Beeline 极简导航两档（0纯净/1轻增强）
    pr.end();
    // musicA.80：开机品牌插入申花(=19)，旧「关闭」(=19) 迁到 20（只写块）
    if (needBootShMigrate) {
      Preferences pw;
      if (pw.begin("motonav", false)) {
        if (bootBrand == 19) {
          bootBrand = BootAnimation::Off;
          pw.putInt("bootbrand", bootBrand);
        }
        pw.putBool("boot_sh_v80", true);
        pw.end();
      }
    }
    if (dynBgSpeed < 10 || dynBgSpeed > 26) dynBgSpeed = 18;
    // bit0←上方=时间；bit3←中央≠隐藏
    slotMask = (uint8_t)((slotMask & ~0x01) | (topFunc == 0 ? 0x01 : 0));
    slotMask = (uint8_t)((slotMask & ~0x08) | (centerFunc != 3 ? 0x08 : 0));
    if (qspiMHz != 40 && qspiMHz != 60 && qspiMHz != 80) qspiMHz = 40;
  }
  if (!gfx->begin(qspiMHz * 1000000)) Serial.println("gfx->begin() failed!");
  panel->setBrightness(200);

  iconBuf = (uint16_t *)ps_malloc(ICON_BUF_W * ICON_BUF_H * 2);   // v1.8.1 图标缓存
  buildRingLut();                                                   // v1.8.3 抗锯齿圆环查找表
  mapInit();                                                        // v2.0 小地图缓冲
  for (int i = 0; i < IMG_SLOTS; i++) {
    imgs[i].show = (uint8_t *)ps_malloc(IMG_MAX);
    imgs[i].recv = (uint8_t *)ps_malloc(IMG_MAX);
    imgs[i].showW = 0; imgs[i].showH = 0; imgs[i].recvId = -1;
  }

  // Begin with black instead of briefly displaying the waiting page before the intro.
  gfx->fillScreen(0);
  gfx->flush();
  initRotSpan();                                                    // v6.4 任意角度用
  initDoubleBuffer();                                               // v2.2 双缓冲 + 核心 0 刷屏
  wifi3dBootCheck();                                                // Dual-mode: BLE (default) or Wi-Fi 3D Stream

  if (!wifi3dMode && bootBrand != BootAnimation::Off && gfx->getFramebuffer()) {
    flushSync();                                          // zelda40.5：预热刷屏管线，吸收一次性 SPI 建立开销，避免淡入首帧被拖慢
    uint32_t bootAt = millis();
    while (millis() - bootAt < BootAnimation::duration(bootBrand)) {   // 塞尔达40周年特别版 3s，其余 1.9s
      uint32_t frameAt = millis();
      BootAnimation::render(gfx->getFramebuffer(), frameAt - bootAt, bootBrand);
      flushSync();
      uint32_t spent = millis() - frameAt;
      delay(spent < 33 ? 33 - spent : 1);
    }
    BootAnimation::release();                             // musicA.251：释放开机动画临时 PSRAM（塞尔达 652KB / 申花 434KB）
  }
  // musicA.46：开机动画后、进待机前从 ffat 装回壁纸/吧唧（不依赖 BLE）
  mediaFlashLoading = true;
  if (MediaFlash::loadBgIntoParse(parseBg)) {
    bgFlashCached = true;
    Serial.println("[FS] wallpaper restored");
  }
  int nBadge = MediaFlash::loadBadgesIntoParse(parseBadge);
  if (nBadge) Serial.printf("[FS] badges restored=%d\n", nBadge);
  int nCsp = MediaFlash::loadCspIntoParse(parseCsp);
  if (nCsp) {
    cspFlashCached = cspReady();
    Serial.printf("[FS] center sprites restored=%d\n", nCsp);
  }
  mediaFlashLoading = false;
  if (wifi3dMode && wifi3dStart()) {
    idlePowerOffReset(&idlePowerOffTimer, millis());
    Serial.println(String("MotoNav Wi-Fi 3D Stream ready, firmware ") + FW_VERSION);
    return;
  }
  if (wifi3dMode) {   // critical alloc / AP / task failure: fall back to BLE, don't half-enter Wi-Fi
    wifi3dMode = false;
    Serial.println("[WIFI3D] start failed, continuing in BLE mode");
  }
  applyFace(faceId);                                   // v7.12.10 待机页可换表盘：按保存的 faceId 选背景
  wfPreallocBufs();                                    // musicA.245：开机早期预分配表盘底图缓存与独立 JPEG 解码器，永不因运行期内存碎片丢图
  wfLoadNvs();                                         // musicA.238 恢复 13 款暗夜 OLED 表盘 NVS 配置
  drawWaiting(WAIT_NOLINK);
  flushSync();
  needFlush = false;
  helperInit();                                                     // v5.7 另一个核心帮忙画底图（zelda40.5：开机动画期间不占用核心0，避免饿死刷屏任务导致淡入掉帧）

#if FPS_SELFTEST
  runFpsSelfTest();
#endif
  Serial.printf("[MEM] before BLE int_free=%u largest=%u\n",
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
  BLEDevice::init(bleName);                    // v7.0 名字带地址后 4 位；名字放不进广播包时库会自动放到扫描应答里
  Serial.printf("[MEM] after BLE init int_free=%u largest=%u\n",
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
  BLEDevice::setMTU(517);     // 允许手机协商大数据包，用来传文字图片
#if defined(CONFIG_NIMBLE_ENABLED)
  // v4.5 允许蓝牙 2M 模式（速度翻倍，手机请求时直接同意）和最长空中数据包（251 字节）
  ble_gap_set_prefered_default_le_phy(BLE_GAP_LE_PHY_1M_MASK | BLE_GAP_LE_PHY_2M_MASK,
                                      BLE_GAP_LE_PHY_1M_MASK | BLE_GAP_LE_PHY_2M_MASK);
  ble_gap_write_sugg_def_data_len(251, 2120);
#endif
  // v6.5 配对验证：圆屏显示 6 位随机配对码（每次配对都换），手机输入；要绑定 + 防中间人 + 安全连接
  {
    BLESecurity *sec = new BLESecurity();                 // 构造时设好“交换加密密钥和身份密钥”（手机换地址也认得出）
    sec->setCapability(ESP_IO_CAP_OUT);                   // 圆屏只能显示，不能输入
    sec->setAuthenticationMode(true, true, true);         // 绑定、防中间人、安全连接
    sec->setPassKey(false);                               // 随机配对码
    sec->regenPassKeyOnConnect(true);                     // 每次配对重新随机
    BLEDevice::setSecurityCallbacks(new SecCB());
  }
  BLEServer *server = BLEDevice::createServer();
  server->setCallbacks(new ServerCB());
  BLEService *svc = server->createService(SERVICE_UUID);
  BLECharacteristic *rx = svc->createCharacteristic(
    RX_UUID, BLECharacteristic::PROPERTY_WRITE | BLECharacteristic::PROPERTY_WRITE_NR
#if defined(CONFIG_NIMBLE_ENABLED)
             | BLECharacteristic::PROPERTY_WRITE_ENC | BLECharacteristic::PROPERTY_WRITE_AUTHEN   // v6.5 必须配对过才能写
#endif
  );
  rx->setCallbacks(new RxCB());
  txChar = svc->createCharacteristic(TX_UUID, BLECharacteristic::PROPERTY_NOTIFY);   // v2.0
  txChar->addDescriptor(new BLE2902());
  txChar->setCallbacks(new TxNotifyCB());     // ui.8 跟踪 App 是否订阅通知（=App 在场）
  svc->start();
  initMediaHid(server);
  appleMedia.begin();
  BLEAdvertising *adv = BLEDevice::getAdvertising();
  adv->addServiceUUID(SERVICE_UUID);
  adv->addServiceUUID(BLEUUID((uint16_t)0x1812));
  adv->setAppearance(GENERIC_HID);
  adv->setScanResponse(true);
  BLEDevice::startAdvertising();
  idlePowerOffReset(&idlePowerOffTimer, millis());
  { MotoNavIpcStackStatus ipc = motoNavIpcStackStatus();   // ui.2 栈守卫生效自检：应为 4096B
    Serial.printf("IPC stacks: ipc0=%uB freeMin=%uB ipc1=%uB freeMin=%uB\n",
                  (unsigned)ipc.bytes[0], (unsigned)ipc.freeMinimum[0],
                  (unsigned)ipc.bytes[1], (unsigned)ipc.freeMinimum[1]); }
  Serial.printf("[MEM] ready int_free=%u largest=%u\n",
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_INTERNAL),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL));
  Serial.println(String("MotoNav ready, firmware ") + FW_VERSION);
}

#include "src/power/Shutdown.h"
#include "src/graphics/JunctionOverlay.h"

// musicA.31 闲置关机判定（不插电 5 分钟无导航 → 关机）。
// 原来这段只写在 loop() 末尾，而屏保分支里是 `return` 提前退出的，于是屏保一开
// （待机 60 秒就进）这个判定永远跑不到，不插电放着再也不会自动关机、电池白耗到底。
// 抽成函数后屏保循环里也要调，两条路径共用同一套计时。
// 返回 true = 已经关机（调用方不必再继续这一圈）。
bool idlePowerOffTick() {
  if (!idleAutoOffOn) {                    // musicA.106：用户关闭后不关机，但持续续表，重新开启时从满 5 分钟计
    idlePowerOffReset(&idlePowerOffTimer, millis());
    return false;
  }
  idlePowerPollSupply();
  // Idle phone traffic does not count as navigation; external power inhibits off.
  // In pure Wi-Fi 3D mode, BLE is off so treat active Wi-Fi stream client as connected!
  const bool navConn = (bleConnected && bleAuthed) || (wifi3dMode && wifi3dClientConnected);
  const bool navigating = idlePowerOffNavigationActive(
      navConn, inNav, cruiseOn, navDir == "A");
  const bool interacting = pairOn || pairReq || callOn || touchDown || dragging || sliding || powerMenuOn;
  if (!idlePowerOffDueOnBattery(&idlePowerOffTimer, millis(), navigating, interacting, &idlePowerSupply))
    return false;
  bool queued;
  portENTER_CRITICAL(&mux);
  queued = rxTail != rxHead;
  portEXIT_CRITICAL(&mux);
  if (queued) return false;                            // 还有消息没处理完，下一圈再说
  // Never decide from the 5-second battery UI cache. Re-read at the deadline.
  idlePowerPollSupply(true);
  if (!idlePowerOffDueOnBattery(&idlePowerOffTimer, millis(), navigating, interacting, &idlePowerSupply))
    return false;
  idlePowerOffShutdown();
  return true;
}

// 主循环：接收消息、处理输入、调度页面、绘图和推屏。
void loop() {
  if (rasterBuildingCarryEpoch != mediaConnectionEpoch) {
    rasterBuildingCarryOn = false;
    rasterBuildingCarryEpoch = mediaConnectionEpoch;
  }
  pollRasterWork();                                    // 分步解码/楼块继承；完成后才切图并发地图 K
  // musicA.22：G 页倾角 20Hz 采样（页面绘制只有 2Hz，用绘制节奏做陀螺积分会严重失真）
  if (page == 3 && !sliding && millis() - leanSampleAt >= 50) { leanSampleAt = millis(); leanSample(); }
  hidMediaTick();                                      // press/release without blocking navigation
  static uint32_t lyricConnectionEpoch = 0;
  if (lyricConnectionEpoch != mediaConnectionEpoch) {
    lyricConnectionEpoch = mediaConnectionEpoch; musicLyrics = false; lyricImageGeneration = 0;
    clearLyricSlots(); musicDirty = true;
  }
  appleMedia.tick(bleConnected && bleAuthed && hidMusicMode, bleConnHandle, mediaConnectionEpoch, millis());
  static int lastControlMask = -1;
  int controlMask = appleMedia.controlMask();
  if (lastControlMask != controlMask) { lastControlMask = controlMask; pendingMediaStatus = String("AMC,") + controlMask; musicDirty = true; Serial.printf("MEDIA AMS controls=%d\n", controlMask); }
  if (appleMedia.controlAck) { musicAck = appleMedia.controlAck > 0 ? 9 : 10; appleMedia.controlAck = 0; musicAckUntil = millis() + 2500; musicDirty = true; }
  if (appleMedia.changed) {
    appleMedia.changed = false; musicDirty = true;
    static uint32_t lyricGeneration = 0; static uint16_t lyricTitleRevision = 0, lyricArtistRevision = 0;
    if (lyricGeneration != appleMedia.generation || lyricTitleRevision != appleMedia.values[0].revision || lyricArtistRevision != appleMedia.values[1].revision) {
      lyricImageGeneration = 0;
      lyricGeneration = appleMedia.generation; lyricTitleRevision = appleMedia.values[0].revision; lyricArtistRevision = appleMedia.values[1].revision;
      clearLyricSlots();
    }
    if (hidMusicMode) { musicHave = appleMedia.available && appleMedia.values[0].text.length(); musicPlaying = appleMedia.playback.known && appleMedia.playback.state == 1; }
  }
  static unsigned long mediaDrawAt = 0;
  if (hidMusicMode && appleMedia.available && millis() - mediaDrawAt >= 1000) {
    mediaDrawAt = millis();
    if ((musicStyle == 0 || musicStyle == 1) && !musicLyricOverlay) musicTimeDirty = true;
    else musicDirty = true;
  }
  saveRotIfDue();                                      // v6.4
  imuPollGravity();                                     // musicA.110：持续刷新重力（自适应旋转）
  autoRotatePoll();                                     // FO-260：重力 → 0/90/180/270
  // v6.5 连上 60 秒还没通过验证（不是自己的手机）：断开，让自己的手机能连
#if defined(CONFIG_NIMBLE_ENABLED)
  if (bleConnected && !bleAuthed && bleConnHandle != 0xFFFF && millis() - bleConnAt > AUTH_TIMEOUT_MS) {
    ble_gap_terminate(bleConnHandle, BLE_ERR_REM_USER_CONN_TERM);
    bleConnAt = millis();                              // 别每圈都断
  }
#endif
  // 1. 连接状态变化（先处理）；v6.5 通过验证才算连上；
  //    ui.8 还要求 App 订阅了 TX 通知——iOS 会在 App 断开后系统级自动重连绑定过的
  //    HID 设备（链路通、已认证），不区分的话圆屏会永远显示 ready
  bool conn = bleConnected && bleAuthed && txSubscribed && !appBye;   // zelda40.2 appBye：App 点断开先发 #OFF
  if (conn != shownConn) {
    shownConn = conn;
    if (conn) {
      lastRxMs = millis();
      drawWaiting(WAIT_READY);
    } else {
      trafficLightFrame.clear();
      trafficLightLab.clear();
      bool wasNav = inNav;
      resetNavState();
      staleShown = false;
      drawWaiting(wasNav ? WAIT_LOST : WAIT_NOLINK);   // 导航途中断开 → 红色 LINK LOST
    }
  }

  // 2. 取出队列里的所有消息逐条处理（最多 30 条，避免卡住画面）
  static RxMsg local;
  if (!rxq) return;                          // musicA.117：PSRAM 队列未分配（不应发生）
  for (int i = 0; i < 30; i++) {
    bool got = false;
    int claim = -1;
    portENTER_CRITICAL(&mux);
    if (rxTail != rxHead) {
      int occ = (rxHead - rxTail + RXQ_SLOTS) % RXQ_SLOTS;
      if (occ <= RXQ_SLOTS / 2) {
        // Claim by index only and copy outside: with the queue at most half
        // full, a producer would need >24 arrivals during the ~us copy to
        // wrap onto the claimed slot. Near-full bursts keep the bounded
        // in-critical copy below.
        claim = rxTail;
        rxTail = (rxTail + 1) % RXQ_SLOTS;
      } else {
        local.len = rxq[rxTail].len;
        if (local.len > RXQ_MAX) local.len = RXQ_MAX;
        memcpy(local.data, rxq[rxTail].data, local.len);
        rxTail = (rxTail + 1) % RXQ_SLOTS;
        got = true;
      }
    }
    portEXIT_CRITICAL(&mux);
    if (claim >= 0) {
      local.len = rxq[claim].len;
      if (local.len > RXQ_MAX) local.len = RXQ_MAX;
      memcpy(local.data, rxq[claim].data, local.len);
      got = true;
    }
    if (!got) break;
    if (local.len == 0) continue;
    // Defensive bulk-header validation at the call site: drop only the
    // structurally impossible fragments BulkReceiver itself silently rejects
    // (bad type/parts/seq/zero total). Coverage, off/len consistency and
    // ACK/NACK ("K,type,id" / "N,type,id" via pendingAck) stay owned by
    // BulkReceiver -- e.g. an off>=total fragment must reach it so the
    // generation is poisoned and NACKed, not silently swallowed here.
    if (local.data[0] == 'M') {
      bool bulkOk = false;
      if (local.len >= 15) {
        int type = local.data[1];
        int parts = local.data[3] | (local.data[4] << 8);
        int seq = local.data[5] | (local.data[6] << 8);
        uint32_t total = (uint32_t)local.data[7] | ((uint32_t)local.data[8] << 8) |
                         ((uint32_t)local.data[9] << 16) | ((uint32_t)local.data[10] << 24);
        bulkOk = type >= 1 && type <= 14 && parts >= 1 && parts <= 4096 &&
                 seq < parts && total > 0;
      }
      if (!bulkOk) continue;
    }
    handleMessage(local.data, local.len);
  }

  updateStats();
  if (pendingStat.length()) { pendingStat2 = pendingStat; pendingStat = ""; }
  sendPendingAck();                                    // v2.0 地图收齐的确认 / v2.2 帧率

  // ===== musicA.23 待机屏保 =====
  // 放在消息处理之后：BLE 不能被阻塞，同时要能立刻感知导航帧把屏保踢掉。
  // 屏保期间只保留触摸唤醒和 PWR 键，其余绘制全部跳过，帧率全给眼睛动画。
  {
    // Wi-Fi mode disables the screensaver outright: its branch returns early
    // and would starve wifi3dLoopTick() (idle fallback / exit / frames).
    const bool svBusy = wifi3dMode || sliding || dragging || powerMenuOn || callOn || pairOn ||
                        fxOn || inNav || cycActive() || wfUiActive() || page != 0 || screenOff || touchDown;
    if (svBusy) svActAt = millis();
    if (saverActive) {
      if (svBusy) {
        saverExit(true);                               // 有操作 / 来电 / 导航 / 息屏：立刻回页面
      } else {
        touchPoll();                                   // 屏保里触摸只唤醒
        pwrKeyPoll();                                  // PWR 仍可息屏 / 亮屏
        batPoll();                                     // musicA.31：屏保里也要报电量，否则 App 一直显示「—」
        // musicA.31：屏保是本循环里唯一会提前 return 的分支，闲置关机判定要在这里补一次，
        // 否则待机进屏保后就再也不会自动关机了。
        if (saverActive && idlePowerOffTick()) return;
        if (saverActive) { screensaverTick(); delay(1); return; }
      }
    } else if (saverEnabled && !svBusy && millis() - svActAt >= SAVER_IDLE_MS) {
      saverEnter();
      screensaverTick();
      delay(1);
      return;
    }
  }

  // musicA.24：屏保退出后的亮度淡回（320ms）。屏保期间由 screensaverTick 内部推进，
  // 这里负责退出后的那段，避免从 45% 直接跳回用户亮度造成闪白。
  svBrightRampTick();

  // 3. 进度环动画；小地图模式下连续刷新（v2.2 不再限制帧间隔）
  animateRing();
  // 地图帧原本连续刷新；大箭头画面也按现有帧节奏推进行程环。
  static unsigned long tripDrawAt=0;
  static float tripDrawValue=-1;
  float tripValue=tripFrac();
  if(inNav && progOn && tripOn && !cruiseOn && !ringActive && !staleShown &&
     tripValue>=0 && tripValue!=tripDrawValue && millis()-tripDrawAt>=33) {
    tripDrawAt=millis();tripDrawValue=tripValue;navDirty=true;
  }
  if(tripValue<0)tripDrawValue=-1;
  static bool wasMap = false;
  bool mapNow = inNav && mapModeActive();
  if (mapNow != wasMap) { wasMap = mapNow; navDirty = true; }   // 进出地图模式时整帧重画
  if (mapNow || (inNav && isVectorHeroTheme())) navDirty = true;   // musicA.57：矢量简图按龙珠雷达节奏连续刷新

  touchPoll();                                         // v5.2 按住接听 / v5.3 滑动换页
  batPoll();                                           // v6.8 电量
  pwrKeyPoll();                                        // v7.12.9-ui.3 PWR 短按息屏轮询
  // 4. 需要时重画导航画面
  // v6.5 配对：整屏显示配对码，配好 / 失败 / 60 秒 / 断开后回到原来的画面
  if (pairReq) {
    pairReq = false;
    if (sliding) dragAbort();
    pairOn = true; pairShowAt = millis();
    drawPairScreen();
  }
  if (pairOn && (pairDone || millis() - pairShowAt > AUTH_TIMEOUT_MS || !bleConnected)) {
    pairOn = false; pairDone = false;
    if (page == 2) musicDirty = true;
    else if (page == 1) badgeDirty = true;
    else if (inNav) navDirty = true;
    else drawWaiting(conn ? WAIT_READY : WAIT_NOLINK);
  }
  // v5.1 来电：整屏显示（约 12 帧/秒的动画），结束后回到原来的画面
  static bool wasCall = false;
  if (callOn && (millis() - callSeenAt > 120000 || !conn)) callOn = false;      // 2 分钟没消息 / 断开：收起
  if (callOn && sliding) dragAbort();                  // v5.5 拖到一半来电：放弃换页
  if (callOn) {
    static unsigned long lastCallDraw = 0;
    if (millis() - lastCallDraw > 80) { lastCallDraw = millis(); drawCallScreen(); }
    wasCall = true;
  } else if (wasCall) {
    wasCall = false;
    if (page == 2) musicDirty = true;
    else if (page == 1) badgeDirty = true;
    else if (inNav) navDirty = true;
    else drawWaiting(conn ? WAIT_READY : WAIT_NOLINK);
  }

  // v7.1 到达特效：来电、配对优先；放完 / 被点掉后回到原来的画面
  // zelda40.6：目的地到达（fxManual）只在点 OK 时关闭——断连 / 新导航都不自动抢关
  //            （保留 60s 安全兜底，防止极端情况下画面卡死）；途经点（!fxManual）维持原行为。
  // musicA.13：OK 命中走 touchVectorToCanvas；App「C」恢复清屏（配对无自动 C 的 IPA）。
  static bool wasFx = false;
  if (fxOn && ((!fxManual && (millis() - fxAt > fxDur || !conn)) ||
               (fxManual && millis() - fxAt > 60000))) fxOn = false;
  if (fxOn) {
    static unsigned long lastFxDraw = 0;
    if (!callOn && !pairOn && page == 0 && !sliding && millis() - lastFxDraw >= 33) {
      lastFxDraw = millis();
      drawArriveFx(millis() - fxAt);
    }
    wasFx = true;
  } else if (wasFx) {
    wasFx = false;
    if (!callOn && !pairOn) {
      // ui.5：到达特效结束（点 OK，或 60s 兜底自动关）后回待机页，
      // 不要因为 inNav 还留着就回画「剩余 0」的到达导航帧。
      // 途经点特效（navDir 不是 "A"）仍照常回导航页。
      if (navDir == "A") { inNav = false; navDirty = false; }
      if (page == 2) musicDirty = true;
      else if (page == 1) badgeDirty = true;
      else if (inNav) navDirty = true;
      else drawWaiting(conn ? WAIT_READY : WAIT_NOLINK);
    }
  }

  musicTick();
  weatherTick();                                       // 首页天气仍请求/刷新；右滑页已改为吧唧
  badgeTick();                                         // 电子吧唧页（右滑进入）
  gTpmsTick();                                         // v7.12.9-ui.6 G 值 / 胎压页动画节拍
  cycTick();                                           // musicA.232 自行车健身码表主节拍
  // FO-209：Infograph 全屏指针触摸中勿整页重画（色轨极重，会卡死划页）
  if (onWaitScreen && wxDirty && page == 0 && !inNav && !sliding && !fxOn && !callOn && !pairOn
      && !(centerFunc == 2 && (touchDown || dragging))) {
    wxDirty = false;                                   // v7.13.1 待机时天气数据/中文位图才到：重画待机屏补上天气
    drawWaiting(waitSt);
  }
  if (wifi3dMode) {
    wifi3dLoopTick();
    if (powerMenuOn) { drawPowerMenu(); frameIsMap = false; needFlush = true; }
    if (needFlush && !sliding) {
      if (frameIsMap) flushAsync(); else flushSync();
      needFlush = false;
      frameIsMap = false;
    }
    idlePowerOffTick();
    delay(1);
    return;
  }
  if (inNav && tlOverlayDirty()) navDirty = true;   // musicA.217 读秒秒变先整帧重绘防大数字残影
  if (inNav || callOn || pairOn || powerMenuOn || cycActive()) wfAbortUi();
  if (inNav && !cycActive() && navDirty && !fxOn && !callOn && !pairOn && page == 0 && !sliding) {
    drawNavFrame();
    navDirty = false;
  }

  // 5. 导航中长时间收不到任何消息 → 数据中断提示
  if (inNav && conn && !fxOn && !callOn && !pairOn && page == 0 && !sliding && !staleShown && millis() - lastRxMs > STALE_MS) {
    staleShown = true;
    drawStaleOverlay();
  }

  // Compose over navigation, never replace the screen or alter route/arrival state.
  const uint32_t lightNow=millis();
  if (!conn || !trafficLightLab.valid(lightNow)) trafficLightLab.clear();
  const bool lightPreview=trafficLightPreviewUntil && (int32_t)(trafficLightPreviewUntil-lightNow)>0;
  if(!lightPreview)trafficLightPreviewUntil=0;
  const bool showLight=(trafficLightLab.valid(lightNow) || trafficLightFrame.valid(lightNow) || lightPreview) && conn && page==0 && !sliding && !pairOn && !callOn && !fxOn && !staleShown;
  static bool lightShown=false;
  static uint32_t lightDrawAt=0;
  if (bgClearReq) { bgClearReq = false; applyFace(faceId); invalidateInfographCache(); }  // musicA.17 #BGD
  // FO-209：手指按住/拖页时推迟 faceDirty 整页重绘，避免 Infograph 阻塞 touchPoll
  if (faceDirty && !(touchDown || dragging || sliding)) {
    faceDirty = false;
    if (onWaitScreen) drawWaiting(waitSt);
  }
  animateCat();
  if(showLight) {
    if(!lightShown || needFlush || lightNow-lightDrawAt>=200) {
      drawTrafficLightLab(lightNow);lightDrawAt=lightNow;
    }
  } else if(lightShown && !pairOn && !callOn && !fxOn && !sliding) {
    if(page==2)musicDirty=true;
    else if(page==1)badgeDirty=true;
    else if(inNav)navDirty=true;
    else drawWaiting(conn ? WAIT_READY : WAIT_NOLINK);
  }
  if(lightShown!=showLight)Serial.printf("TL OVERLAY visible=%d inNav=%d at=%lu valid=%d conn=%d page=%d sliding=%d pair=%d call=%d fx=%d stale=%d\n",
    showLight,inNav,lightNow,trafficLightLab.valid(lightNow),conn,page,sliding,pairOn,callOn,fxOn,staleShown);
  lightShown=showLight;

  // ui.15 长按 PWR 电源菜单：画在所有页面之上（面板不透明，每圈重画也不会越压越暗）
  if (powerMenuOn) { drawPowerMenu(); frameIsMap = false; needFlush = true; }

  // 6. 有变化才把画布推到屏幕（小地图帧异步推送，其他画面同步推送）
  if (needFlush && !sliding) {
    if (frameIsMap) flushAsync(); else flushSync();
    needFlush = false;
    frameIsMap = false;
  }
  idlePowerOffTick();
  delay((mapNow || wfNeedsFastLoop()) ? 1 : 10);
}
