#pragma once
// 地图和路线大块数据分包接收。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// 'M' 类型 编号 总片数(2) 片序号(2) 总字节(4) 偏移(4) + 数据
// type 7 = 电子吧唧；type 8 = 自定义开机背景（musicA.17）；type 11 = 中央自定义精灵（musicA.50）；type 6 拒收（上游安卓 TYPE_COVER）。
//
// 审核 #1 分片完整性：手机端（iOS/Android sendBulk）一律定长分片、仅末片可短，
// 故按首个非末片长度推导 chunk，逐片严格校验 off==seq*chunk、len 与位置相符，
// 并累计 covered 字节；got==parts 且 covered==total 才解析。队列丢片（Bluetooth
// bulkDropId）、off/len 不一致、长时间断流后中途续传 → 该代毒化：回 NACK
// "N,type,id"（旧手机不认识此行会忽略，但至少不再误 ACK），后续分片全部丢弃，
// 直到同 id 从 seq 0 整份重发或换新 id 才重新接收。seq 0 到达且已有进度/已完成
// 视为整份重发，先清 mask 防新旧混合（也让同 id 兜底重发能真正覆盖旧图）。
struct BulkRxState {
  uint32_t chunk = 0;        // 推导出的定长分片字节数，0 = 未知
  uint32_t covered = 0;      // 已收字节覆盖总数
  unsigned long lastAt = 0;  // 上一片到达时间（断流检测）
  bool poisoned = false;     // 本代已判定不完整/混合，丢弃直至 seq 0 重发
  bool nackSent = false;
};
static BulkRxState bulkRx[15];

static void bulkResetGen(int type) {
  Bulk &b = bulks[type];
  b.got = 0; b.done = false;
  memset(b.mask, 0, sizeof(b.mask));
  bulkRx[type] = BulkRxState();
}

static void bulkPoison(int type, int id, const char *why) {
  BulkRxState &s = bulkRx[type];
  if (!s.poisoned) Serial.printf("[BULK] type=%d id=%d 失效(%s) got=%d/%d covered=%u/%u\n",
                                 type, id, why, (int)bulks[type].got, (int)bulks[type].parts,
                                 (unsigned)s.covered, (unsigned)bulks[type].total);
  s.poisoned = true;
  if (!s.nackSent) { pendingAck = "N," + String(type) + "," + String(id); s.nackSent = true; }
}

void handleBulk(const uint8_t *d, int n) {
  if (n < 15) return;
  int type = d[1], id = d[2];
  int parts = d[3] | (d[4] << 8), seq = d[5] | (d[6] << 8);
  uint32_t total = (uint32_t)rd32(d + 7), off = (uint32_t)rd32(d + 11);
  if (type < 1 || type > 14 || type == 6) return;     // type 6 预留给上游安卓 TYPE_COVER；…；13=高德原生 3D 底图；14=m04 语义帧
  if (bulkResetPending) {                             // 断连后首片：清全部代次，防新旧混合
    bulkResetPending = false;
    cancelPendingRaster();
    for (int t = 1; t <= 14; t++) {
      bulks[t].id = -1; bulks[t].total = 0; bulks[t].parts = 0;
      bulkResetGen(t);
      bulkDropId[t] = -1;
    }
  }
  Bulk &b = bulks[type];
  BulkRxState &s = bulkRx[type];
  if (!b.buf || total == 0 || total > b.cap || parts == 0 || parts > 4096 || seq >= parts) {
    if (type == 9 || type == 10 || type == 14) Serial.printf("[BULK] 拒收 type=%d buf=%p total=%u cap=%u parts=%d seq=%d\n",
                                               type, (void*)b.buf, (unsigned)total, (unsigned)b.cap, parts, seq);
    return;
  }
  uint32_t len = (uint32_t)(n - 15);
  bool newGen = (id != b.id || total != b.total || (uint16_t)parts != b.parts);
  bool restart = !newGen && seq == 0 && (b.got > 0 || b.done || s.poisoned);
  if (newGen || restart) {                            // 新的一份 / 同 id 整份重发：从头开始收
    if (type == 3) cancelPendingRaster();
    if (type == 9 || type == 10 || type == 14) Serial.printf("[BULK] rx start type=%d id=%d total=%u parts=%d\n",
                                               type, id, (unsigned)total, parts);
    b.id = id; b.total = total; b.parts = (uint16_t)parts;
    bulkResetGen(type);
    if (seq == 0) bulkDropId[type] = -1;              // seq 0 实到：此前丢片标记属于旧尝试
  }
  if (bulkDropId[type] >= 0) {                        // 队列曾丢弃本代分片 → 不完整，毒化
    if (bulkDropId[type] == id) bulkPoison(type, id, "queue-drop");
    else bulkDropId[type] = -1;                       // 旧代的标记，与当前代无关
  }
  if (s.poisoned) return;                             // 等 seq 0 整份重发或新 id
  if (b.done) { pendingAck = "K," + String(type) + "," + String(id); return; }   // 重复的：再确认一次
  if (type == 3 && pendingRasterWork.active) return;  // A duplicate tail must not acknowledge unfinished work.
  // 长时间断流后从中途续传：无法确认与断流前是同一份数据，毒化等整份重发。
  if (b.got > 0 && seq != 0 && s.lastAt && millis() - s.lastAt > 60000UL) {
    bulkPoison(type, id, "stale-resume");
    return;
  }
  // 定长分片严格校验：off/len 必须与 seq 推导位置完全一致，否则区间覆盖不可信。
  bool fragOk = len > 0 && off < total && off + len <= total;
  if (fragOk && parts == 1) {
    fragOk = (seq == 0 && off == 0 && len == total);
  } else if (fragOk && seq < parts - 1) {
    if (s.chunk == 0) {
      // 首个非末片定义 chunk；同时须满足 off==seq*chunk 且末片长度在 1..chunk。
      fragOk = off == (uint32_t)seq * len &&
               (uint32_t)(parts - 1) * len < total && total <= (uint32_t)parts * len;
      if (fragOk) s.chunk = len;
    } else {
      fragOk = len == s.chunk && off == (uint32_t)seq * s.chunk;
    }
  } else if (fragOk) {                                // 末片
    if (s.chunk == 0) {
      uint32_t chunk = (parts > 1) ? off / (uint32_t)(parts - 1) : total;
      fragOk = chunk > 0 && off == (uint32_t)(parts - 1) * chunk &&
               len == total - off && len <= chunk;
      if (fragOk) s.chunk = chunk;
    } else {
      fragOk = off == (uint32_t)(parts - 1) * s.chunk && len == total - off;
    }
  }
  if (!fragOk) { bulkPoison(type, id, "off/len"); return; }
  s.lastAt = millis();
  if (!(b.mask[seq >> 3] & (1 << (seq & 7)))) {
    memcpy(b.buf + off, d + 15, len);
    b.mask[seq >> 3] |= (1 << (seq & 7));
    b.got++;
    s.covered += len;
  }
  if (b.got >= b.parts && s.covered == total) {
    b.done = true;
    if (type == 1) {
      // musicA.247：SWF1（表盘实时路网）与 B3D1（矢量 2D/3D 建筑）直接解析，不交换 mapShow，
      // 保证矢量底图（道路/绿地/水系）与矢量建筑在 PSRAM 中双轨并存、零互覆！
      if (total >= 12 && b.buf[0] == 'S' && b.buf[1] == 'W' && b.buf[2] == 'F' && b.buf[3] == '1') {
        wfParseRoadGrid(b.buf, total);
      } else if (total >= 16 && b.buf[0] == 'B' && b.buf[1] == '3' && b.buf[2] == 'D' && b.buf[3] == '1') {
        parseBld3D(b.buf, total);
      } else {
        uint8_t *t = mapShow; mapShow = b.buf; b.buf = t;   // 交换：新矢量底图显示，旧缓冲留着收下一块
        parseMap(mapShow, total);
      }
    } else if (type == 2) {
      parseRoute(b.buf, total);
    } else if (type == 4) {
      parseGhost(b.buf, total);                        // v4.4 原路线
    } else if (type == 5) {
      parseCover(b.buf, total);                        // 音乐封面（失败也确认，不重发）
    } else if (type == 7) {
      parseBadge(b.buf, total);                        // 电子吧唧（失败也确认）
    } else if (type == 8) {
      parseBg(b.buf, total);                           // 开机背景（失败也确认，App 侧兜底重发）
    } else if (type == 11) {
      parseCsp(b.buf, total);                          // 中央自定义精灵（失败也确认）
    } else if (type == 12) {
      parseCoverQueue(b.buf, total);                   // 封面流 3 张真封
      if (!cfqLastOk) {                                // 审核 #12：失败不 ACK，回 NACK 并清代次允许同 id 重发
        b.id = -1; b.total = 0; b.parts = 0;
        bulkResetGen(type);
        pendingAck = "N," + String(type) + "," + String(id);
        return;
      }
    } else if (type == 13) {
      parseP3D(b.buf, total);                          // 高德原生 3D 底图（失败也确认，App 侧兜底重发）
    } else if (type == 14) {
      parseMapfc(b.buf, total);                        // m04 语义帧（musicA.185，失败也确认，App 侧兜底重发）
    } else if (type == 9 || type == 10) {
      parseCross(b.buf, total, id);                    // 路口放大图（9 全图 / 10 预览，按包内 w/h 分流）
    } else if (type == 3) {
      Serial.printf("[RAS] rx id=%d len=%u\n", id, (unsigned)total);
      b.done = false;
      if (!queueRasterWork(b.buf, total, id)) {
        // 没有成功解码就不回“已确认”，并允许相同编号完整重发。
        b.done = false; b.got = 0; memset(b.mask, 0, sizeof(b.mask));
        s.covered = 0; s.chunk = 0;
        return;
      }
      if (pendingRasterWork.active) return;
      b.done = true;
    } else {
      return;
    }
    pendingAck = "K," + String(type) + "," + String(id);
    navDirty = true;
  }
}
