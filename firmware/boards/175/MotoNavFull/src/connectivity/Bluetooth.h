#pragma once
// 配对、媒体 HID 和蓝牙接收队列。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
int bondCount() {
  int n = 0;
#if defined(CONFIG_NIMBLE_ENABLED)
  ble_store_util_count(BLE_STORE_OBJ_TYPE_OUR_SEC, &n);
#endif
  return n;
}
bool pairingAllowed() { return millis() < PAIR_WINDOW_MS || bondCount() == 0; }

// 审核 #1：接收队列丢弃 bulk 分片时在此标记（type -> 被丢分片的 id，-1 = 无），
// BulkReceiver 见到同 type/id 即判定该代数据不完整、回 NACK 且不解析，防残缺帧被 ACK。
// 断连同样置 bulkResetPending，下一片 bulk 到达时先清全部代次状态，防新旧混合。
volatile int bulkDropId[15] = {-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1};
volatile bool bulkResetPending = false;
// 审核 #19：生产者先在临界区内认领队尾槽位（只交换索引），memcpy 在临界区外做，
// 最后临界区内推进 rxHead 发布。认领期间另一生产者直接丢弃并标记（见 RxCB）。
// 注意：Wifi3DStream 的 w3dEnqueueCmd 须同样先查/置 rxClaimed，否则两生产者仍可能撞槽。
volatile bool rxClaimed = false;
static inline void bulkMarkDropped(const uint8_t *d, size_t n) {
  if (n >= 15 && d[0] == 'M' && d[1] >= 1 && d[1] <= 14) bulkDropId[d[1]] = d[2];
}

class SecCB : public BLESecurityCallbacks {
  uint32_t onPassKeyRequest() { return 0; }
  // 圆屏要显示配对码（每次配对随机生成）：只在允许配对的时间里真的显示出来
  void onPassKeyNotify(uint32_t k) { pairCode = k; pairLocked = !pairingAllowed(); pairDone = false; pairReq = true; }
  bool onSecurityRequest() { return true; }
  bool onConfirmPIN(uint32_t pin) { return false; }
  bool onAuthorizationRequest(uint16_t connHandle, uint16_t attrHandle, bool isRead) { return true; }
#if defined(CONFIG_NIMBLE_ENABLED)
  void onAuthenticationComplete(ble_gap_conn_desc *d) {
    bool ok = d && d->sec_state.encrypted && d->sec_state.authenticated;
    if (ok) { bleAuthed = true; bleAuthAt = millis(); authNotifies = 0; }
    pairOk = ok;
    pairDone = true;
  }
#endif
};

class HidInputCB : public BLECharacteristicCallbacks {
public:
#if defined(CONFIG_NIMBLE_ENABLED)
  void onSubscribe(BLECharacteristic *, ble_gap_conn_desc *desc, uint16_t value) override {
    hidSubscriber = desc ? desc->conn_handle : 0xFFFF;
    hidSubscribed = (value & 1) != 0; ++hidSessionEpoch;
  }
#endif
  void onStatus(BLECharacteristic *, Status status, uint32_t) override {
    hidNotifyAccepted = status == SUCCESS_NOTIFY;
  }
};
class HidControlCB : public BLECharacteristicCallbacks {
public:
  void onWrite(BLECharacteristic *c) override {
    if (c->getLength() == 1 && c->getData()[0] <= 1) { hidSuspended = c->getData()[0] == 0; ++hidSessionEpoch; }
  }
};
// ui.8 TX 通知订阅跟踪：App 连上会 setNotifyValue；iOS 系统 HID 自动重连不会。
class TxNotifyCB : public BLECharacteristicCallbacks {
public:
#if defined(CONFIG_NIMBLE_ENABLED)
  void onSubscribe(BLECharacteristic *, ble_gap_conn_desc *desc, uint16_t value) override {
    txSubscribed = (value & 1) != 0;
  }
#endif
};
class HidProtocolCB : public BLECharacteristicCallbacks {
public:
  void onWrite(BLECharacteristic *c) override {
    if (c->getLength() == 1 && c->getData()[0] <= 1) { hidReportMode = c->getData()[0] == 1; ++hidSessionEpoch; }
  }
};
// Gate every report on this connection's pairing, host subscription and report mode.
bool hidMediaLinkReady() {
  return mediaInput && bleConnected && bleAuthed && hidSubscribed &&
         hidSubscriber == bleConnHandle && !hidSuspended && hidReportMode;
}
bool hidMediaReady() { return hidMediaLinkReady() && !hidReleaseOnReady && hidSeenEpoch == hidSessionEpoch; }
bool hidMediaNotify(uint16_t usage) {
  if (!hidMediaLinkReady()) return false;
  uint8_t report[2]; HidMediaKeys::encode(usage, report);
  hidNotifyAccepted = false;
  mediaInput->setValue(report, sizeof(report)); mediaInput->notify();
  return hidNotifyAccepted; // queued by BLE stack; does not confirm player state
}
void hidMediaTick() {
  static bool resetWritten = false;
  uint32_t epoch = hidSessionEpoch;
  if (hidSeenEpoch != epoch) {
    hidPulses.reset(); hidReleaseOnReady = true; resetWritten = false; hidSeenEpoch = epoch;
  }
  bool linkReady = hidMediaLinkReady();
  if (!linkReady) {
    if (!resetWritten) {
      hidPulses.reset(); hidReleaseOnReady = true;
      if (mediaInput) { const uint8_t zero[2] = {0, 0}; mediaInput->setValue(zero, sizeof(zero)); }
      resetWritten = true;
    }
  } else if (hidReleaseOnReady) {
    resetWritten = false;
    if (!hidInitialReleaseAt || millis() - hidInitialReleaseAt >= 50) {
      hidInitialReleaseAt = millis();
      if (hidMediaNotify(0)) hidReleaseOnReady = false;
    }
  } else {
    if (!hidMusicMode) hidPulses.cancelQueued();
    HidMediaKeys::Pulses::Report report;
    if (hidPulses.poll(millis(), report)) {
      bool sent = hidMediaNotify(report.usage);
      hidPulses.submitted(report, millis(), sent);
      if (!report.release || !sent) {
        musicAck = sent ? 6 : 8; musicAckUntil = millis() + 2500; musicDirty = true;
      }
    }
  }
  bool ready = hidMediaReady();
  static int lastMode = -1;
  if (ready != hidReadyShown || lastMode != (int)hidMusicMode) {
    hidReadyShown = ready; lastMode = hidMusicMode;
    pendingHidStatus = String("HID,") + (hidMusicMode ? 1 : 0) + "," + (ready ? 1 : 0);
    Serial.printf("MEDIA HID %d %d %d %d %d %d\n", ready, (bool)bleAuthed, (bool)hidSubscribed, (bool)hidSuspended, (bool)hidReportMode, hidReleaseOnReady);
    musicDirty = true;
  }
}
void initMediaHid(BLEServer *server) {
  mediaHid = new BLEHIDDevice(server);
  mediaHid->manufacturer()->setValue("MotoNav");
  // DIY/private device identity, not a borrowed keyboard vendor/product ID.
  const uint8_t identity[7] = {0x01, 0xFF, 0xFF, 0x01, 0x00, 0x00, 0x01};
  mediaHid->deviceInfo()->getCharacteristic(BLEUUID((uint16_t)0x2A50))->setValue(identity, sizeof(identity));
  mediaHid->hidInfo(0, 0x02); // Normally Connectable, no remote wake claim
  mediaHid->reportMap(const_cast<uint8_t *>(HidMediaKeys::REPORT_MAP), sizeof(HidMediaKeys::REPORT_MAP));
  mediaInput = mediaHid->inputReport(HidMediaKeys::REPORT_ID);
  mediaInput->setCallbacks(new HidInputCB());
  const uint8_t zero[2] = {0, 0}; mediaInput->setValue(zero, sizeof(zero));
  mediaHid->hidControl()->setCallbacks(new HidControlCB());
  mediaHid->protocolMode()->setCallbacks(new HidProtocolCB());
  mediaHid->setBatteryLevel(100); // updated from the existing fuel gauge in the loop
  mediaHid->startServices();
}

class ServerCB : public BLEServerCallbacks {
  void onConnect(BLEServer *s) {
    bleConnected = true; ++mediaConnectionEpoch;
    bleAuthed = false; txSubscribed = false;
    hidSubscribed = false; hidSubscriber = 0xFFFF; hidSuspended = false; hidReportMode = true; ++hidSessionEpoch;
    bleConnAt = millis();
    authNotifies = 0;
  }
#if defined(CONFIG_NIMBLE_ENABLED)
  void onConnect(BLEServer *s, ble_gap_conn_desc *desc) { if (desc) bleConnHandle = desc->conn_handle; }
#endif
  void onDisconnect(BLEServer *s) {
    bleConnected = false; ++mediaConnectionEpoch;
    bleAuthed = false; txSubscribed = false;
    bleConnHandle = 0xFFFF;
    hidSubscribed = false; hidSubscriber = 0xFFFF; ++hidSessionEpoch;
    // musicA.36：回调层兜底清车速。主循环在 conn 由 true 变 false 时会 resetNavState() 清一次，
    // 但 #OFF 先把 appBye 置真、conn 已变 false，之后链路才真正断开时不再有状态变化沿，
    // 这期间写入的 #v 就会残留成旧车速。这里直接清零，覆盖这段时序。
    speedKmh = -1;
    bulkResetPending = true;   // 审核 #1：断连后旧代 bulk 分片不得与重连后的新数据混合
    if (!powerOffPending) BLEDevice::startAdvertising();
  }
};

// v2.6 保险：屏幕相关设置在蓝牙线程里直接处理（即使主循环被卡住也能改回来）
void saveAndRestart(const char *key, int val, bool isBool) {
  Preferences pr;
  pr.begin("motonav", false);
  if (isBool) pr.putBool(key, val != 0); else pr.putInt(key, val);
  pr.end();
  delay(100);
  ESP.restart();
}

class RxCB : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) {
    if (powerOffPending) return;
    size_t n = c->getLength();
    if (n == 0) return;
    const uint8_t *d0 = c->getData();
    if (n >= 4 && n < 12 && d0[0] == '#' && d0[2] == ',' && (d0[1] == 'f' || d0[1] == 'q')) {
      char num[12];
      size_t ln = n - 3;
      memcpy(num, d0 + 3, ln);
      num[ln] = 0;
      int v = atoi(num);
      if (d0[1] == 'f' && (v != 0) != fastFlushOn) { crumbWhoSet(CRUMB_WHO_FASTFLUSH); saveAndRestart("fastf", v, true); }
      if (d0[1] == 'q' && (v == 40 || v == 60 || v == 80) && v != qspiMHz) { crumbWhoSet(CRUMB_WHO_QSPI); saveAndRestart("qspi", v, false); }
      return;
    }
    if (n > RXQ_MAX) n = RXQ_MAX;
    if (!rxq) return;                       // musicA.117：PSRAM 队列未分配（不应发生）
    const uint8_t *src = c->getData();
    // 审核 #19：临界区只认领槽位/推进索引，512B memcpy 移到临界区外；
    // 槽位在 rxHead 推进前对消费者不可见，不会读到半成品。
    portENTER_CRITICAL(&mux);
    if (rxClaimed) {                        // 另一生产者正在填槽：丢弃本条，bulk 则标记失效
      portEXIT_CRITICAL(&mux);
      bulkMarkDropped(src, n);
      return;
    }
    rxClaimed = true;
    int slot = rxHead;
    int next = (rxHead + 1) % RXQ_SLOTS;
    if (next == rxTail) {                   // 队列满：丢掉最旧的一条，并标记其 bulk 代失效
      bulkMarkDropped(rxq[rxTail].data, rxq[rxTail].len);
      rxTail = (rxTail + 1) % RXQ_SLOTS;
    }
    portEXIT_CRITICAL(&mux);
    memcpy(rxq[slot].data, src, n);
    rxq[slot].len = n;
    portENTER_CRITICAL(&mux);
    rxHead = next;                          // 发布：消费者此后才看得到这一槽
    rxClaimed = false;
    portEXIT_CRITICAL(&mux);
  }
};
