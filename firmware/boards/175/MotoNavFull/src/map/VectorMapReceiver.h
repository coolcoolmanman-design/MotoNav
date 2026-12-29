#pragma once
// 位置预测、地图缓冲初始化及矢量地图解析。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// v6.7 推算 t 时刻（再加 lead 秒）的位置和朝向：按当前车速和转弯速度沿弧线往前推（最多推 1.5 秒）
void predictPose(unsigned long t, float lead, float &x, float &y, float &h) {
  float tau = fminf((t - posAt) / 1000.0f + lead, 1.5f);
  if (tau < 0) tau = 0;
  float v = posKmh / 3.6f;
  float rate = (t - posAt) > 2500 ? 0 : hdgRate;        // 很久没新定位（停车等）：不再按转弯推
  float hEnd = posHdg + rate * tau;
  float hMid = (posHdg + hEnd) * 0.5f * PI / 180;      // 弧线用中间的朝向近似
  x = posX + sinf(hMid) * v * tau;
  y = posY + cosf(hMid) * v * tau;
  h = hEnd;
}
bool viewInit = false;
unsigned long lastMapDraw = 0;

// 画图用的临时数组（内部内存，速度快）
float *tmpX = nullptr, *tmpY = nullptr;

// PSRAM 预算（开机常驻，约数）：bulk 接收缓冲 type1 200K + type2 96K + type3 500K +
// type5 33K + type7 434K + type8 434K + type9 150K + type10 40K + type11 256K +
// type12 25K + type14 192K ≈ 2.36MB；M04 双帧 2×280.9K；栅格 rasterBuf ≈ 861K；
// mapShow 200K；矢量/路线/幽灵索引数组合计约 200K。type13 P3D 已禁用不再预分配
// （原 420,000B）。懒分配大图（coverHi/吧唧/壁纸/栅格 back 等）不在此列，
// 靠模式互斥释放回收（见 MusicThemes cfReleaseResident、RasterDecoder 封面流释放）。
// 新增常驻缓冲前先对这张表，运行期大块分配失败多半是总量+碎片，不是单点 bug。
void mapInit() {
  mapCircleRows.init(CX,212.0f);
  dnCircleRows.init(CX,DN_MAP_R);
  routeSegmentCache.clear();
  bulks[1].cap = MAP_MAX;   bulks[1].buf = (uint8_t *)ps_malloc(MAP_MAX);
  bulks[2].cap = ROUTE_MAX; bulks[2].buf = (uint8_t *)ps_malloc(ROUTE_MAX);
  bulks[3].cap = RASTER_MAX_BYTES; bulks[3].buf = (uint8_t *)ps_malloc(RASTER_MAX_BYTES);
  bulks[4].cap = GHOST_MAX; bulks[4].buf = (uint8_t *)ps_malloc(GHOST_MAX);          // v4.4
  bulks[5].cap = COVER_MAX; bulks[5].buf = (uint8_t *)ps_malloc(COVER_MAX);          // 音乐封面 type 5
  bulks[6].cap = 0; bulks[6].buf = nullptr;                                         // 预留上游 TYPE_COVER=6
  bulks[7].cap = BADGE_MAX; bulks[7].buf = (uint8_t *)ps_malloc(BADGE_MAX);          // 电子吧唧 type 7
  bulks[8].cap = BGR_MAX;   bulks[8].buf = (uint8_t *)ps_malloc(BGR_MAX);            // 开机背景 type 8（musicA.17）
  bulks[9].cap = CROSS_MAX; bulks[9].buf = (uint8_t *)ps_malloc(CROSS_MAX);          // 路口放大图 type 9（musicA.26）
  bulks[10].cap = CROSS_PREV_MAX; bulks[10].buf = (uint8_t *)ps_malloc(CROSS_PREV_MAX); // 路口图预览 type 10（musicA.30）
  bulks[11].cap = CSP_MAX; bulks[11].buf = (uint8_t *)ps_malloc(CSP_MAX);               // 中央自定义精灵 type 11（musicA.50）
  bulks[12].cap = CFQ_MAX; bulks[12].buf = (uint8_t *)ps_malloc(CFQ_MAX);               // 封面流队列 type 12（FO-225b）
  bulks[13].cap = 0; bulks[13].buf = nullptr;                                            // type 13 P3D 已禁用（p3dModeOn 恒 false）：不再预分配 420,000B，bulk 层按 cap=0 拒收；恢复 P3D 时改回按需分配
  bulks[14].cap = MAPFC_MAX; bulks[14].buf = (uint8_t *)ps_malloc(MAPFC_MAX);             // m04 语义帧 type 14（musicA.185）
  mfcInitBufs();                                                                         // musicA.193：开机预分配双帧 PSRAM，杜绝运行期 store fail
  ghostX = (int32_t *)ps_malloc(sizeof(int32_t) * GHOST_PTS);
  ghostY = (int32_t *)ps_malloc(sizeof(int32_t) * GHOST_PTS);
  gbBox  = (int32_t *)ps_malloc(sizeof(int32_t) * 4 * (GHOST_PTS / RB_STEP + 2));
  rasterBuf = (uint8_t *)ps_malloc(RASTER_BUF_BYTES);
  crossIdx = (uint8_t *)ps_malloc(CROSS_W * CROSS_H);                                // musicA.26 路口图索引缓冲
  crossPrev = (uint8_t *)ps_malloc(CROSS_PW * CROSS_PH);                             // musicA.30 预览索引缓冲
  for (int t = 1; t <= 14; t++) { bulks[t].id = -1; bulks[t].done = false; }   // musicA.188：补全 type 14(M04) 重连复位
  mapShow = (uint8_t *)ps_malloc(MAP_MAX);
  featOff = (uint32_t *)ps_malloc(sizeof(uint32_t) * FEAT_MAX);
  featNp  = (uint16_t *)ps_malloc(sizeof(uint16_t) * FEAT_MAX);
  featCls = (uint8_t *)ps_malloc(FEAT_MAX);
  featBox = (int16_t *)ps_malloc(sizeof(int16_t) * 4 * FEAT_MAX);
  routeX = (int32_t *)ps_malloc(sizeof(int32_t) * ROUTE_PTS);
  routeY = (int32_t *)ps_malloc(sizeof(int32_t) * ROUTE_PTS);
  rbBox  = (int32_t *)ps_malloc(sizeof(int32_t) * 4 * (ROUTE_PTS / RB_STEP + 2));
  routeCum = (float *)ps_malloc(sizeof(float) * ROUTE_PTS);                         // v5.0
  routeCurv = (uint8_t *)ps_malloc(ROUTE_PTS);                                        // v6.1
  lightX = (int32_t *)ps_malloc(sizeof(int32_t) * LIGHT_MAX);
  lightY = (int32_t *)ps_malloc(sizeof(int32_t) * LIGHT_MAX);
  lightU = (float *)ps_malloc(sizeof(float) * LIGHT_MAX);
  // musicA.114：改走 PSRAM（2×16KB），省内部 RAM 给 WiFi SoftAP init；PSRAM 不足再回退内部
  tmpX = (float *)ps_malloc(sizeof(float) * POLY_PTS);
  if (!tmpX) tmpX = (float *)malloc(sizeof(float) * POLY_PTS);
  tmpY = (float *)ps_malloc(sizeof(float) * POLY_PTS);
  if (!tmpY) tmpY = (float *)malloc(sizeof(float) * POLY_PTS);
  // 开机 PSRAM 余量留痕：后续 store fail / 分配失败先对这里看总量与最大连续块（碎片）。
  Serial.printf("[PSRAM] mapInit done free=%u largest=%u\n",
                (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM),
                (unsigned)heap_caps_get_largest_free_block(MALLOC_CAP_SPIRAM));
}

// 解析刚收齐的地图块，建立索引
void parseMap(const uint8_t *p, uint32_t len) {
  if (len >= 12 && p[0] == 'S' && p[1] == 'W' && p[2] == 'F' && p[3] == '1') {
    wfParseRoadGrid(p, len);
    return;
  }
  if (len >= 16 && p[0] == 'B' && p[1] == '3' && p[2] == 'D' && p[3] == '1') {
    parseBld3D(p, len);
    return;
  }
  mapValid = false;
  if (len < 12) return;
  int frame = rdu16(p);
  int32_t ox = rd32(p + 2), oy = rd32(p + 6);
  int n = rdu16(p + 10);
  uint32_t pos = 12;
  int cnt = 0;
  for (int i = 0; i < n && cnt < FEAT_MAX; i++) {
    if (pos + 3 > len) break;
    uint8_t cls = p[pos];
    uint16_t np = rdu16(p + pos + 1);
    pos += 3;
    if (pos + (uint32_t)np * 4 > len) break;
    int16_t x0 = 32767, y0 = 32767, x1 = -32768, y1 = -32768;
    for (int k = 0; k < np; k++) {
      int16_t x = rd16(p + pos + 4 * k), y = rd16(p + pos + 4 * k + 2);
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }
    featCls[cnt] = cls; featNp[cnt] = np; featOff[cnt] = pos;
    featBox[4 * cnt] = x0; featBox[4 * cnt + 1] = y0; featBox[4 * cnt + 2] = x1; featBox[4 * cnt + 3] = y1;
    cnt++;
    pos += (uint32_t)np * 4;
  }
  mapFeatN = cnt; mapOx = ox; mapOy = oy; mapFrame = frame;
  mapValid = cnt > 0;
  vectorAt = millis();
}
