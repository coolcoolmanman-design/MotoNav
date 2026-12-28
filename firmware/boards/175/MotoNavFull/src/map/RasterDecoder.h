#pragma once
#include "../../RasterBuildingCarry.h"
bool rasterBuildingCarryOn=false; // Explicit App opt-in; old clients keep prior behaviour.
bool rasterCarriesBuildings=false;
uint32_t rasterBuildingCarryEpoch=0;
// 位图地图及罪恶都市轮廓解码。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
// v2.5 解析图片地图：u16 坐标系, i32 左上角 x, i32 左上角 y, u16 宽, u16 高, u16 每像素毫米, 然后是压缩的颜色编号
static inline uint16_t blendF(uint16_t a, uint16_t b, uint32_t t);   // v6.1 后面定义
bool rasHasPal = false;                    // v6.1 卫星图自带调色板
uint16_t rasPal[16];
// ui.4：卫星图换块时保留上一块的调色板，旧块补边的索引必须用旧调色板解码，
// 否则会用新图的 16 色去解释旧图的索引，颜色串成一团。
uint16_t rasBackPal[16];
bool rasBackHasPal = false;

// 罪恶都市局部边界几何；其它风格仍读取原来的 4 位材质图。
uint16_t *rasterVice = nullptr;
size_t rasterAllocatedBytes = RASTER_BUF_BYTES;
bool rasterViceValid = false;
tinfl_decompressor *viceInflater = nullptr;
uint16_t viceEdgePal[7][257];
uint16_t vicePalKey[4] = {0xffff, 0xffff, 0xffff, 0xffff};
// 覆盖率按像素方形与半平面的相交面积计算。利用镜像对称，只需保存九个角度的表。
int8_t viceNX[64], viceNY[64];
int32_t viceOffsets[2][32];
uint16_t viceCoverage[9][257];
bool rasterViceFine = false;
bool rasterLegacyOk = false;   // parseRasterLegacy 本次是否成功提交（失败保留旧图时 rasterValid 仍为 true）
static bool viceDecodedNew = false;      // 本包 Vice 几何已解码并换入 rasterBuf
static bool viceBufferClobbered = false; // 原地解码失败已覆盖旧缓冲，旧图不可恢复
uint8_t viceBaseShift = 13;
uint8_t rasterViceVersion = 0;
const uint16_t *vicePatchData = nullptr;
uint16_t vicePatchCount = 0;

void initViceSampling() {
  static bool ready = false;
  if (ready) return;
  for (int i = 0; i < 64; i++) {
    float a = i * (2.0f * PI / 64.0f);
    viceNX[i] = (int8_t)lroundf(cosf(a) * 127);
    viceNY[i] = (int8_t)lroundf(sinf(a) * 127);
  }
  const float offsets[16] = {0.0f, 0.0625f, 0.125f, 0.1875f,
    0.25f, 0.3125f, 0.375f, 0.4375f, 0.5f, 0.5625f,
    0.625f, 0.6875f, 0.8125f, 1.0f, 1.25f, 1.625f};
  for (int i = 0; i < 32; i++) {
    viceOffsets[0][i] = (i < 16 ? i : i - 32) * 4064;
    viceOffsets[1][i] = (int32_t)lroundf(offsets[i & 15] * (i & 16 ? -32512.0f : 32512.0f));
  }
  for (int angle = 0; angle <= 8; angle++) {
    float a = angle * (PI / 32.0f);
    float major = cosf(a), minor = sinf(a);
    for (int i = 0; i <= 256; i++) {
      float distance = (i - 128) * (1.5f / 256.0f);
      float t = distance + (major + minor) * 0.5f;
      float coverage;
      if (t <= 0) coverage = 0;
      else if (t >= major + minor) coverage = 1;
      else if (minor < 0.00001f) coverage = t / major;
      else if (t < minor) coverage = t * t / (2 * major * minor);
      else if (t <= major) coverage = (t - minor * 0.5f) / major;
      else { float tail = major + minor - t; coverage = 1 - tail * tail / (2 * major * minor); }
      viceCoverage[angle][i] = (uint16_t)max(0, min(256, (int)lroundf(coverage * 256.0f)));
    }
  }
  ready = true;
}

static inline uint8_t viceCoverageAngle(float nx, float ny) {
  int angle = (int)lroundf(atan2f(fabsf(ny), fabsf(nx)) * (32.0f / PI));
  if (angle > 8) angle = 16 - angle;
  return (uint8_t)max(0, min(8, angle));
}


// 审核 #13：先申请新缓冲并完整解码/校验，成功才释放正在显示的旧缓冲并换上；
// 申请或解码失败保留旧地图（调用方随后走 4 位旧格式解同一包，仍失败也不动旧图）。
// 仅当新缓冲申请不到且旧缓冲尺寸恰好够时才原地解码（旧 Vice 图会被覆盖，
// 但同包的 4 位回退仍可生成可用底图）。
void parseViceGeometry(const uint8_t *p, uint32_t len, uint32_t pos, int bw, int bh) {
  viceDecodedNew = false; viceBufferClobbered = false;
  if (pos > len || len - pos < 8 || p[pos] != 'V' || p[pos + 1] != 'C' || p[pos + 2] != 'E' ||
      p[pos + 3] < 1 || p[pos + 3] > 3) {
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr; rasterVice = nullptr;
    return;
  }
  uint8_t version = p[pos + 3];
  uint32_t packed = (uint32_t)rd32(p + pos + 4);
  uint32_t header = version == 3 ? 12 : 8;
  uint16_t patchCount = 0;
  bool headerOk = len - pos >= header;
  if (headerOk && version == 3) {
    patchCount = rdu16(p + pos + 8);
    if (patchCount > 2047 || rdu16(p + pos + 10) != 0) headerOk = false;
  }
  size_t cellsBytes = (size_t)bw * bh * 512;
  size_t needed = cellsBytes + (size_t)patchCount * 8;
  if (!headerOk || packed != len - pos - header || needed > RASTER_BUF_BYTES * 4 + 2047 * 8) {
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr; rasterVice = nullptr;
    return;
  }
  if (!viceInflater) viceInflater = motonavSharedInflater();   // musicA.114 共享解压器
  if (!viceInflater) {
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr; rasterVice = nullptr;
    return;
  }
  uint8_t *newBuf = (uint8_t *)ps_malloc(needed);
  bool inPlace = false;
  if (!newBuf && rasterBuf && rasterAllocatedBytes == needed) { newBuf = rasterBuf; inPlace = true; }
  if (!newBuf) {                       // 申请不到：旧地图原样保留，调用方走 4 位回退
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr; rasterVice = nullptr;
    return;
  }
  tinfl_init(viceInflater);
  size_t inBytes = packed, outBytes = needed;
  tinfl_status result = tinfl_decompress(viceInflater, p + pos + header, &inBytes,
      newBuf, newBuf, &outBytes,
      TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
  bool ok = result == TINFL_STATUS_DONE && inBytes == packed && outBytes == needed;
  const uint16_t *vertices = (const uint16_t *)(newBuf + cellsBytes);
  if (ok) {
    for (uint32_t i = 0; i < (uint32_t)patchCount * 4; i++) {
      uint16_t v = vertices[i];
      if ((v & 15) + ((v >> 4) & 15) + ((v >> 8) & 15) + (v >> 12) != 15) { ok = false; break; }
    }
  }
  if (!ok) {
    if (!inPlace) free(newBuf);        // 旧缓冲未动，旧地图继续显示
    else { rasterValid = false; viceBufferClobbered = true; }  // 原地解码已覆盖旧图，靠调用方 4 位回退重建
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr; rasterVice = nullptr;
    return;
  }
  if (!inPlace) {                      // 新图确认可用后才释放旧缓冲
    free(rasterBuf);
    rasterBuf = newBuf;
    rasterAllocatedBytes = needed;
  }
  rasterVice = (uint16_t *)rasterBuf;
  rasterViceValid = true;
  viceDecodedNew = true;
  rasterViceVersion = version;
  rasterViceFine = version >= 2;
  viceBaseShift = rasterViceFine ? 14 : 13;
  vicePatchCount = patchCount;
  vicePatchData = patchCount ? (const uint16_t *)(rasterBuf + cellsBytes) : nullptr;
}

void prepareVicePalette(const uint16_t *pal) {
  static bool initialized = false;
  initViceSampling();
  bool changed = !initialized;
  for (int i = 0; i < 4; i++) if (vicePalKey[i] != pal[i]) changed = true;
  if (!changed) return;
  const uint8_t pairA[7] = {0, 0, 0, 0, 1, 1, 2};
  const uint8_t pairB[7] = {0, 1, 2, 3, 2, 3, 3};
  for (int p = 1; p <= 6; p++) for (int a = 0; a <= 256; a++)
    viceEdgePal[p][a] = blendF(pal[pairA[p]], pal[pairB[p]], a);
  memcpy(vicePalKey, pal, sizeof(vicePalKey));
  initialized = true;
}

void parseRasterLegacy(const uint8_t *p, uint32_t len) {
  // 审核 #13：校验/申请全部通过、真正覆盖缓冲前不清有效标志，坏包/申请失败保留旧地图。
  rasterLegacyOk = false;
  if (len < 16) return;
  int frame = rdu16(p);
  int32_t x0 = rd32(p + 2), y0 = rd32(p + 6);
  int w = rdu16(p + 10), h = rdu16(p + 12), mm = rdu16(p + 14);
  bool hasPal = (mm & 0x8000) != 0;
  mm &= 0x7FFF;
  uint16_t palNew[16];
  if (hasPal) {
    if (len < 48) return;
    for (int i = 0; i < 16; i++) palNew[i] = rdu16(p + 16 + 2 * i);
  }
  uint32_t n = (uint32_t)w * h;
  if (w == 0 || h == 0 || n > RASTER_MAX_PX || mm == 0) return;
  int bw = (w + 15) >> 4, bh = (h + 15) >> 4;
  size_t legacyBytes = (size_t)bw * bh * 128;
  if (legacyBytes > RASTER_BUF_BYTES) return;
  uint32_t dataStart = hasPal ? 48 : 16;
  // 先检查普通图的游程长度，找到扩展的位置；不另存一份解压后的普通图。
  uint32_t pos = dataStart, i = 0;
  while (pos < len && i < n) {
    uint8_t b = p[pos++], r = b >> 4;
    uint32_t run = r + 1;
    if (r == 15) { if (pos >= len) return; run = 16 + p[pos++]; }
    if (run > n - i) return;
    i += run;
  }
  if (i != n) return;
  // 保存旧 Vice 状态：新包 Vice 与 4 位回退都失败且旧缓冲未被动过时恢复旧图。
  const bool oldViceValid = rasterViceValid;
  uint16_t *oldVice = rasterVice;
  const uint16_t *oldPatchData = vicePatchData;
  const uint16_t oldPatchCount = vicePatchCount;
  const uint8_t oldViceVersion = rasterViceVersion;
  const bool oldViceFine = rasterViceFine;
  const uint8_t oldViceShift = viceBaseShift;
  viceDecodedNew = false; viceBufferClobbered = false;
  if (!hasPal) parseViceGeometry(p, len, pos, bw, bh);
  if (!viceDecodedNew) {
    // 不带扩展的地图、卫星图或扩展解码失败，回到原来的 4 位格式。
    // 审核 #13：先申请成功再释放旧缓冲；申请不到但旧缓冲够大则复用，
    // 旧缓冲太小则放弃本包并恢复旧图状态，不先 free 正在显示的缓冲。
    if (!rasterBuf || rasterAllocatedBytes != RASTER_BUF_BYTES) {
      uint8_t *newBuf = (uint8_t *)ps_malloc(RASTER_BUF_BYTES);
      if (newBuf) {
        free(rasterBuf);
        rasterBuf = newBuf;
        rasterAllocatedBytes = RASTER_BUF_BYTES;
      } else if (!rasterBuf || rasterAllocatedBytes < RASTER_BUF_BYTES) {
        if (!viceBufferClobbered) {
          rasterViceValid = oldViceValid; rasterVice = oldVice;
          vicePatchData = oldPatchData; vicePatchCount = oldPatchCount;
          rasterViceVersion = oldViceVersion; rasterViceFine = oldViceFine;
          viceBaseShift = oldViceShift;
        }
        return;
      }
    }
    rasterValid = false;               // 即将覆盖缓冲，先清标志防半成品被画
    rasterViceValid = false;
    vicePatchCount = 0; vicePatchData = nullptr;
    rasterVice = nullptr;
    memset(rasterBuf, 0, legacyBytes);
    pos = dataStart; i = 0;
    int x = 0, y = 0;
    while (i < n) {
      uint8_t b = p[pos++], c = b & 15, r = b >> 4;
      uint32_t run = r + 1;
      if (r == 15) run = 16 + p[pos++];
      if (c) {
        for (uint32_t k = 0; k < run; k++) {
          uint32_t a = ((uint32_t)((y >> 4) * bw + (x >> 4)) << 8) | ((y & 15) << 4) | (x & 15);
          rasterBuf[a >> 1] |= (a & 1) ? (c << 4) : c;
          if (++x == w) { x = 0; y++; }
        }
      } else {
        x += run;
        while (x >= w) { x -= w; y++; }
      }
      i += run;
    }
  }
  rasBW = bw;
  rasX0 = x0; rasY0 = y0; rasW = w; rasH = h; rasMpp = mm / 1000.0f; rasterFrame = frame;
  rasHasPal = hasPal;
  if (hasPal) memcpy(rasPal, palNew, sizeof(rasPal));
  rasterValid = true;
  rasterLegacyOk = true;
  rasterAt = millis();
  rasInstallCnt++;                       // musicA.210：原地解码（无双缓冲）也计数，RAST ins 不再恒为 0
}

static inline RasterHeader currentRasterHeader() {
  RasterHeader old = {};
  old.frame=rasterFrame; old.x0=rasX0; old.y0=rasY0; old.width=rasW; old.height=rasH;
  old.mm=(uint16_t)lroundf(rasMpp*1000); old.blocksWide=rasBW;
  old.palette=rasHasPal;old.buildings=rasterCarriesBuildings;
  old.bytes=(size_t)old.blocksWide*((old.height+15)/16)*128;
  return old;
}
static inline bool canKeepRaster(const RasterHeader &old,const RasterHeader &next) {
  if (!rasterValid || rasterViceValid || rasterFrame != next.frame ||
      old.mm != next.mm || rasterAllocatedBytes != RASTER_BUF_BYTES) return false;
  // 调色板类型必须一致：普通 4 类材质图与卫星 16 色照片图的索引语义不同，混用会串色。
  // 卫星图（两边都自带调色板）此前被完全排除，导致换块时新旧图之间直接露出黑块。
  return old.palette == next.palette;
}

// Gate empty material planes before swap. Does not clear rasterValid on reject
// (musicA.10: restore opt.4 near-empty NACK into phone.8 stepped install path).
static bool rasterAcceptDecoded(const RasterHeader &next, const uint8_t *decoded) {
  // musicA.152：样式16 的天地图 vec_w 在郊区/高速本来就是稀疏要素，
  // 老门闸会把这类合法新块判成「空图」拒收 → 旧块一直留着、驶出边界后整屏雾色 = 瓦片时有时无。
  // musicA.157：但 .152 直接全放行也有副作用——手机偶尔会下发「几乎空白」的块（天地图抓图失败、
  // 或只拿到纯地色），固件照样装上 → 本来正常的瓦片被顶掉、整屏空白几秒，就是用户反馈的
  // 「瓦片正常显示会突然消失」。这里只挡真正空白（非地面像素 ≤ 面积/20000），稀疏但仍合法的块照收。
  if (isGlassStyle() || isMapfcStyle() || isPrismStyle()) {
    if (rasterValid && rasterBuf) {
      const size_t floorN = ((size_t)next.width * (size_t)next.height) / 20000;
      if (rasterNonZeroNibbles(decoded, next.bytes) <= floorN) { rasRejectCnt++; rasBlankCnt++; return false; }
    }
    return true;
  }
  if (next.palette) return true;   // satellite / custom palette always has content intent
  size_t neu = rasterNonZeroNibbles(decoded, next.bytes);
  size_t oldBytes = rasterValid && rasterBuf && rasBW > 0 && rasH > 0
      ? (size_t)rasBW * ((size_t)(rasH + 15) / 16) * 128 : 0;
  size_t old = oldBytes ? rasterNonZeroNibbles(rasterBuf, oldBytes) : 0;
  if (rasterTooEmptyToReplace(neu, next.width, next.height, old, rasterValid && !rasterViceValid && !rasHasPal))
    return false;
  return true;
}

static inline void installDecodedRaster(const uint8_t *p,const RasterHeader &next,const RasterHeader &old,bool keep) {
  // 交换缓冲前先把当前（即将成为旧块）的调色板留档，供卫星图旧块补边取色。
  if (keep && old.palette) { memcpy(rasBackPal,rasPal,sizeof(rasPal)); rasBackHasPal=true; }
  else rasBackHasPal=false;
  uint8_t *oldPixels=rasterBuf;
  rasterBuf=rasterBackBuf;
  rasterBackBuf=oldPixels;
  if (rasterAllocatedBytes!=RASTER_BUF_BYTES) { free(rasterBackBuf); rasterBackBuf=nullptr; keep=false; }
  rasterAllocatedBytes=RASTER_BUF_BYTES;
  rasterBackHeader=old; rasterBackValid=keep;
  rasterVice=nullptr; rasterViceValid=false; vicePatchData=nullptr; vicePatchCount=0;
  rasBW=next.blocksWide; rasX0=next.x0; rasY0=next.y0; rasW=next.width; rasH=next.height;
  rasMpp=next.mm/1000.0f; rasterFrame=next.frame; rasHasPal=next.palette;
  if (next.palette) for (int i=0;i<16;i++) rasPal[i]=rasterU16(p+16+2*i);
  rasterValid=true; rasterAt=millis();
  rasInstallCnt++;
  rasterCarriesBuildings=next.buildings;
  Serial.printf("[BLD] raster b=%d frame=%u\n", (int)rasterCarriesBuildings, (unsigned)rasterFrame);
}
// 普通地图先在备用缓冲解码，成功后交换；上一块保留，用来补齐新块的覆盖边缘。
bool parseRaster(const uint8_t *p, uint32_t len) {
  RasterHeader next;
  if (!rasterCheck(p,len,next,RASTER_MAX_PX,RASTER_BUF_BYTES)) return false;
  if (next.dataEnd != len) {
    // 保留既有轮廓扩展的兼容路径；新 App 只发送无扩展的普通底图。
    if (len-next.dataEnd<8 || p[next.dataEnd]!='V' || p[next.dataEnd+1]!='C' || p[next.dataEnd+2]!='E') return false;
    rasterBackValid=false;
    parseRasterLegacy(p,len);
    return rasterLegacyOk;   // 失败保留旧图时 rasterValid 仍 true，不能据此 ACK
  }
  if (!rasterBackBuf) rasterBackBuf=(uint8_t *)ps_malloc(RASTER_BUF_BYTES);
  if (!rasterBackBuf) {
    rasterBackValid=false;
    parseRasterLegacy(p,len);
    return rasterLegacyOk;   // 失败保留旧图时 rasterValid 仍 true，不能据此 ACK
  }
  RasterHeader old=currentRasterHeader();
  const bool keep=canKeepRaster(old,next);
  rasterBackValid=false;
  rasterDecode(p,next,rasterBackBuf);
  if (!rasterAcceptDecoded(next, rasterBackBuf)) return false;
  if(keep && rasterBuildingCarryOn && isRoofCarryTheme()) rasterCarryRoofs(rasterBuf,old,rasterBackBuf,next);
  installDecodedRaster(p,next,old,keep);
  return true;
}

void setRasterBuildingCarry(bool on) {
  if(on!=rasterBuildingCarryOn)cancelPendingRaster();
  rasterBuildingCarryEpoch=mediaConnectionEpoch;
  rasterBuildingCarryOn=on;
  if(on) return;
  if(rasterValid && !rasHasPal && !rasterViceValid) {
    RasterHeader h={};h.bytes=(size_t)rasBW*((rasH+15)/16)*128;
    if(h.bytes<=RASTER_BUF_BYTES) rasterClearRoofs(rasterBuf,h);
    rasterCarriesBuildings=false;
  }
  if(rasterBackValid) rasterClearRoofs(rasterBackBuf,rasterBackHeader);
  navDirty=true;
}

// ===== 电子吧唧多图（bulk type 7）=====
// ver=1：头 8B → slot 0。ver=2：头 10B slot+count。ACK：K,7,id。type 6 不用。
tinfl_decompressor *badgeInflater = nullptr;

static void badgeClearAll() {
  for (int i = 0; i < BADGE_SLOTS; i++) {
    badgeSlotOk[i] = false; badgeSlotW[i] = 0; badgeSlotH[i] = 0;
  }
  badgeCount = 0; badgeIndex = 0;
}

static void badgeRecomputeCount(int reported) {
  int contiguous = 0;
  for (int i = 0; i < BADGE_SLOTS; i++) {
    if (!badgeSlotOk[i]) break;
    contiguous++;
  }
  badgeCount = contiguous;
  if (reported > 0 && reported <= contiguous) badgeCount = reported;
  if (badgeCount <= 0) { badgeIndex = 0; return; }
  if (badgeIndex >= badgeCount) badgeIndex = badgeCount - 1;
  if (!badgeSlotOk[badgeIndex]) badgeIndex = 0;
}

// ===== v7.12.10-cover 音乐封面（bulk type 5）=====
// 载荷：'C''V''R' 版本(1)=1 宽(1) 高(1) + zlib 压缩的 RGB565（小端）。宽高 0 表示清除封面。
tinfl_decompressor *coverInflater = nullptr;

// musicA.5：128→COVER_HI 双线性一次 + 轻 unsharp；旋帧只最近邻采样此缓存。
// musicA.10：顺带采样封面平均色作氛围底（加深后填圆屏）。
// musicA.103：COVER_HI 452；若旧尺寸缓冲仍在则释放重分配。
static void coverBuildHi() {
  coverHiReady = false;
  if (!coverValid || !coverImg || coverW <= 0 || coverH <= 0) return;
  const size_t need = (size_t)COVER_HI * COVER_HI * 2;
  static size_t coverHiCap = 0;
  if (coverHi && coverHiCap != need) { free(coverHi); coverHi = nullptr; coverHiCap = 0; }
  if (!coverHi) {
    coverHi = (uint16_t *)ps_malloc(need);
    if (coverHi) coverHiCap = need;
  }
  if (!coverHi) return;
  // 稀疏采样原图均值 → 压暗作氛围
  {
    uint32_t rs = 0, gs = 0, bs = 0, n = 0;
    const int step = coverW > 16 ? coverW / 16 : 1;
    for (int y = 0; y < coverH; y += step) {
      const uint16_t *row = coverImg + (size_t)y * coverW;
      for (int x = 0; x < coverW; x += step) {
        uint16_t c = row[x];
        rs += (c >> 11) & 31; gs += (c >> 5) & 63; bs += c & 31;
        n++;
      }
    }
    if (n) {
      int r = (int)((rs / n) * 5 / 12);   // ~40% 亮度
      int g = (int)((gs / n) * 5 / 12);
      int b = (int)((bs / n) * 5 / 12);
      if (r > 31) r = 31; if (g > 63) g = 63; if (b > 31) b = 31;
      coverAmbient = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
  const int dw = COVER_HI, dh = COVER_HI;
  for (int y = 0; y < dh; y++) {
    float v = ((float)y + 0.5f) * coverH / (float)dh - 0.5f;
    int v0 = (int)floorf(v), v1 = v0 + 1;
    float fv = v - (float)v0;
    if (v0 < 0) { v0 = 0; fv = 0; }
    if (v1 >= coverH) { v1 = coverH - 1; fv = 0; }
    const uint16_t *row0 = coverImg + (size_t)v0 * coverW;
    const uint16_t *row1 = coverImg + (size_t)v1 * coverW;
    uint16_t *dst = coverHi + (size_t)y * dw;
    for (int x = 0; x < dw; x++) {
      float u = ((float)x + 0.5f) * coverW / (float)dw - 0.5f;
      int u0 = (int)floorf(u), u1 = u0 + 1;
      float fu = u - (float)u0;
      if (u0 < 0) { u0 = 0; fu = 0; }
      if (u1 >= coverW) { u1 = coverW - 1; fu = 0; }
      uint16_t c00 = row0[u0], c10 = row0[u1], c01 = row1[u0], c11 = row1[u1];
      int r0 = (c00 >> 11) & 31, r1 = (c10 >> 11) & 31, r2 = (c01 >> 11) & 31, r3 = (c11 >> 11) & 31;
      int g0 = (c00 >> 5) & 63, g1 = (c10 >> 5) & 63, g2 = (c01 >> 5) & 63, g3 = (c11 >> 5) & 63;
      int b0 = c00 & 31, b1 = c10 & 31, b2 = c01 & 31, b3 = c11 & 31;
      int r = (int)((1 - fv) * ((1 - fu) * r0 + fu * r1) + fv * ((1 - fu) * r2 + fu * r3) + 0.5f);
      int g = (int)((1 - fv) * ((1 - fu) * g0 + fu * g1) + fv * ((1 - fu) * g2 + fu * g3) + 0.5f);
      int b = (int)((1 - fv) * ((1 - fu) * b0 + fu * b1) + fv * ((1 - fu) * b2 + fu * b3) + 0.5f);
      if (r > 31) r = 31; if (g > 63) g = 63; if (b > 31) b = 31;
      dst[x] = (uint16_t)((r << 11) | (g << 5) | b);
    }
  }
  // 轻 unsharp（载入一次，临时缓冲随即释放）：center + (center - 4邻域均值) * 3/8。
  {
    const size_t bytes = (size_t)dw * dh * 2;
    uint16_t *sharpTmp = (uint16_t *)ps_malloc(bytes);
    if (sharpTmp) {
      memcpy(sharpTmp, coverHi, bytes);
      for (int y = 0; y < dh; y++) {
        int yu = y > 0 ? y - 1 : y, yd = y < dh - 1 ? y + 1 : y;
        const uint16_t *row = sharpTmp + (size_t)y * dw;
        const uint16_t *rup = sharpTmp + (size_t)yu * dw;
        const uint16_t *rdn = sharpTmp + (size_t)yd * dw;
        uint16_t *dst = coverHi + (size_t)y * dw;
        for (int x = 0; x < dw; x++) {
          int xl = x > 0 ? x - 1 : x, xr = x < dw - 1 ? x + 1 : x;
          uint16_t c = row[x], cu = rup[x], cd = rdn[x], cl = row[xl], cr = row[xr];
          int rc = (c >> 11) & 31, gc = (c >> 5) & 63, bc = c & 31;
          int rb = (((cu >> 11) & 31) + ((cd >> 11) & 31) + ((cl >> 11) & 31) + ((cr >> 11) & 31) + 2) >> 2;
          int gb = (((cu >> 5) & 63) + ((cd >> 5) & 63) + ((cl >> 5) & 63) + ((cr >> 5) & 63) + 2) >> 2;
          int bb = ((cu & 31) + (cd & 31) + (cl & 31) + (cr & 31) + 2) >> 2;
          int r = rc + ((rc - rb) * 3) / 8;
          int g = gc + ((gc - gb) * 3) / 8;
          int b = bc + ((bc - bb) * 3) / 8;
          if (r < 0) r = 0; else if (r > 31) r = 31;
          if (g < 0) g = 0; else if (g > 63) g = 63;
          if (b < 0) b = 0; else if (b > 31) b = 31;
          dst[x] = (uint16_t)((r << 11) | (g << 5) | b);
        }
      }
      free(sharpTmp);
    }
  }
  coverHiReady = true;
  musicChromeReady = false;
}

void parseCover(const uint8_t *p, uint32_t len) {
  // musicA.39：换封面前进历史，给「封面轮播」左邻用上一首真图（若有）
  bool had = coverValid && coverImg && coverW > 0 && coverH > 0;
  int oldW = coverW, oldH = coverH;
  coverValid = false;
  coverHiReady = false;
  musicChromeReady = false;
  musicDirty = true;                                    // 无论成败都让音乐页刷新一次
  musicBgDirty = true;                                  // ui.6：换封面时重建风格化背景
  if (len < 6 || p[0] != 'C' || p[1] != 'V' || p[2] != 'R' || p[3] != 1) return;
  int w = p[4], h = p[5];
  if (w == 0 || h == 0) { coverW = 0; coverH = 0; return; }   // 清封面
  if (w > COVER_PX || h > COVER_PX) return;
  size_t need = (size_t)w * h * 2;
  // 固件门闸：压缩流不得短于原始长度（iOS CoverPacket 用 store zlib 满足）
  if (len < 6 + need) return;
  if (!coverImg) coverImg = (uint16_t *)ps_malloc(COVER_PX * COVER_PX * 2);
  if (!coverInflater) coverInflater = motonavSharedInflater();   // musicA.114 共享解压器
  if (!coverImg || !coverInflater) return;
  // 先把旧封面拷到 prev（尺寸可能不同，按 COVER_PX 缓冲拷）
  if (had) {
    if (!coverPrevImg) coverPrevImg = (uint16_t *)ps_malloc(COVER_PX * COVER_PX * 2);
    if (coverPrevImg) {
      memcpy(coverPrevImg, coverImg, (size_t)oldW * oldH * 2);
      coverPrevW = oldW; coverPrevH = oldH; coverPrevValid = true;
    }
  }
  tinfl_init(coverInflater);
  size_t inBytes = len - 6, outBytes = need;
  tinfl_status st = tinfl_decompress(coverInflater, p + 6, &inBytes,
      (uint8_t *)coverImg, (uint8_t *)coverImg, &outBytes,
      TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
  if (st != TINFL_STATUS_DONE || inBytes != len - 6 || outBytes != need) return;
  coverW = w; coverH = h;
  coverValid = true;
  coverSpinAt = millis();
  coverBuildHi();
}

void parseBadge(const uint8_t *p, uint32_t len) {
  badgeDirty = true;
  if (len < BADGE_HDR_V1 || p[0] != 'B' || p[1] != 'D' || p[2] != 'G') return;
  int ver = p[3];
  int slot = 0, count = 1, hdr = BADGE_HDR_V1, w = 0, h = 0;
  if (ver == 1) {
    w = (int)(p[4] | (p[5] << 8));
    h = (int)(p[6] | (p[7] << 8));
    slot = 0; count = (w == 0 || h == 0) ? 0 : 1;
  } else if (ver == 2) {
    if (len < BADGE_HDR_V2) return;
    hdr = BADGE_HDR_V2;
    slot = (int)p[4];
    count = (int)p[5];
    w = (int)(p[6] | (p[7] << 8));
    h = (int)(p[8] | (p[9] << 8));
  } else return;

  if (w == 0 || h == 0) {
    if (ver == 2 && slot == 0xFF) {
      badgeClearAll();
      if (!mediaFlashLoading) MediaFlash::clearAllBadges();
      return;
    }
    if (slot >= 0 && slot < BADGE_SLOTS) {
      badgeSlotOk[slot] = false; badgeSlotW[slot] = 0; badgeSlotH[slot] = 0;
      if (!mediaFlashLoading) MediaFlash::clearBadgeSlot(slot);
    }
    badgeRecomputeCount(count);
    return;
  }
  if (slot < 0 || slot >= BADGE_SLOTS) return;
  // musicA.18：文字滚动位图允许 w≤2048（h≤466），但总面积不得超过单槽缓冲（466²）
  if (w <= 0 || h <= 0 || h > BADGE_PX || w > 2048 || (size_t)w * (size_t)h > (size_t)BADGE_PX * BADGE_PX) return;
  size_t need = (size_t)w * (size_t)h * 2;
  if (len < (uint32_t)hdr + 8) return;
  if (!badgeSlots[slot]) badgeSlots[slot] = (uint16_t *)ps_malloc((size_t)BADGE_PX * BADGE_PX * 2);
  if (!badgeInflater) badgeInflater = motonavSharedInflater();   // musicA.114 共享解压器
  if (!badgeSlots[slot] || !badgeInflater) return;
  // 审核 #6：先解备用缓冲，全部成功才提交，失败保留旧图；备用申请不到时
  // 覆盖前先清有效标志，失败至少不显示新旧拼接图。
  uint16_t *scratch = (uint16_t *)ps_malloc(need);
  uint16_t *dst = scratch ? scratch : badgeSlots[slot];
  if (!scratch) { badgeSlotOk[slot] = false; badgeRecomputeCount(count); }
  tinfl_init(badgeInflater);
  size_t inBytes = len - (uint32_t)hdr, outBytes = need;
  tinfl_status st = tinfl_decompress(badgeInflater, p + hdr, &inBytes,
      (uint8_t *)dst, (uint8_t *)dst, &outBytes,
      TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
  if (st != TINFL_STATUS_DONE || inBytes != len - (uint32_t)hdr || outBytes != need) {
    if (scratch) free(scratch);
    return;
  }
  if (scratch) { memcpy(badgeSlots[slot], scratch, need); free(scratch); }
  badgeSlotW[slot] = w; badgeSlotH[slot] = h; badgeSlotOk[slot] = true;
  if (ver == 1) badgeIndex = 0;
  else if (badgeCount == 0) badgeIndex = slot;
  badgeRecomputeCount(count > 0 ? count : slot + 1);
  badgeCarouselAt = millis();
  if (!mediaFlashLoading) MediaFlash::saveBadgeWire(slot, p, len);
}

// ================= musicA.17 自定义开机背景（bulk type 8） =================
// 'BGR' 1 w_le16 h_le16 + zlib(RGB565 LE)。w=h=0 = 清除（恢复 faceId 背景）。
// musicA.46：成功后写 ffat；开机 MediaFlash::loadBgIntoParse 装回，不必每次 App 重推。
void parseBg(const uint8_t *p, uint32_t len) {
  if (len < BGR_HDR || p[0] != 'B' || p[1] != 'G' || p[2] != 'R' || p[3] != 1) return;
  int w = (int)(p[4] | (p[5] << 8)), h = (int)(p[6] | (p[7] << 8));
  if (w == 0 || h == 0) {                                  // 清除：回默认表盘背景
    bgCustomOn = false;
    bgFlashCached = false;
    if (!mediaFlashLoading) MediaFlash::clearBg();
    applyFace(faceId);
    faceDirty = true;
    return;
  }
  if (w != 466 || h != 466) return;                        // 只收全屏图（App 端负责裁切）
  size_t need = (size_t)466 * 466 * 2;
  if (len < (uint32_t)BGR_HDR + 8) return;
  if (!bgCustom) bgCustom = (uint16_t *)ps_malloc(need);
  static tinfl_decompressor *bgInflater = nullptr;
  if (!bgInflater) bgInflater = motonavSharedInflater();   // musicA.114 共享解压器
  if (!bgCustom || !bgInflater) return;
  // 审核 #6：先解备用缓冲，全部成功才提交，失败保留旧壁纸；备用申请不到时
  // 覆盖前先清有效标志，失败至少不显示新旧拼接图。
  uint16_t *scratch = (uint16_t *)ps_malloc(need);
  uint16_t *dst = scratch ? scratch : bgCustom;
  if (!scratch) bgCustomOn = false;
  tinfl_init(bgInflater);
  size_t inBytes = len - (uint32_t)BGR_HDR, outBytes = need;
  tinfl_status st = tinfl_decompress(bgInflater, p + BGR_HDR, &inBytes,
      (uint8_t *)dst, (uint8_t *)dst, &outBytes,
      TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
  // musicA.18 修复：App zlibForFirmware 末尾手动补 4 字节 adler32，tinfl 不消费尾巴，
  // 因此允许恰好剩 4 字节（旧条件 inBytes == 全长 恒不成立 → 背景永远被丢弃）。
  uint32_t left = (uint32_t)(len - (uint32_t)BGR_HDR - inBytes);
  if (st != TINFL_STATUS_DONE || outBytes != need || (left != 0 && left != 4)) {
    if (scratch) free(scratch);
    return;                                                // left: 0=无 adler；4=App 的 zlib 尾
  }
  if (scratch) { memcpy(bgCustom, scratch, need); free(scratch); }
  bgCustomOn = true;
  invalidateInfographCache();   // FO-209：新 type8（含 Infograph BASE）使色轨缓存失效
  bgFlashCached = true;
  faceDirty = true;                                        // 待机页整页重绘（zbgRect 会切到 bgCustom）
  if (!mediaFlashLoading) MediaFlash::saveBgWire(p, len);
}

// ================= musicA.50 中央自定义精灵（bulk type 11） =================
// 'CSP' ver=2 role frameCount w_le16 h_le16 + 每帧 u32 zlen + zlib(RGB565 LE 466²)。
// role 1=sleep 2=chase；w=h=0 清除该 role（role=0 清两套）。堆上 tinfl 仅用于装载校验可选；
// 运行时渲染走 BootAnimation::inflateZlibRgb565（heap tinfl，勿上 loop 栈）。
static void cspClearPack(CspPack &pack) {
  if (pack.wire) { free(pack.wire); pack.wire = nullptr; }
  pack.wireLen = 0; pack.frameCount = 0; pack.ok = false;
  memset(pack.zoff, 0, sizeof(pack.zoff));
  memset(pack.zlen, 0, sizeof(pack.zlen));
}

static bool cspInstallWire(CspPack &pack, const uint8_t *p, uint32_t len, uint8_t frames) {
  cspClearPack(pack);
  uint8_t *copy = (uint8_t *)ps_malloc(len);
  if (!copy) return false;
  memcpy(copy, p, len);
  pack.wire = copy;
  pack.wireLen = len;
  pack.frameCount = frames;
  uint32_t off = CSP_HDR;
  for (uint8_t i = 0; i < frames; i++) {
    if (off + 4 > len) { cspClearPack(pack); return false; }
    uint32_t zlen = (uint32_t)rd32(copy + off);
    off += 4;
    if (zlen < 8 || off + zlen > len) { cspClearPack(pack); return false; }
    pack.zoff[i] = off;
    pack.zlen[i] = zlen;
    off += zlen;
  }
  pack.ok = true;
  return true;
}

void parseCsp(const uint8_t *p, uint32_t len) {
  if (len < CSP_HDR || p[0] != 'C' || p[1] != 'S' || p[2] != 'P' || p[3] != 2) return;
  int role = (int)p[4];
  int frames = (int)p[5];
  int w = (int)(p[6] | (p[7] << 8));
  int h = (int)(p[8] | (p[9] << 8));
  if (w == 0 || h == 0) {
    if (role == 0) {
      cspClearPack(cspSleep); cspClearPack(cspChase);
      if (!mediaFlashLoading) MediaFlash::clearCspRole(0);
    } else if (role == CSP_ROLE_SLEEP) {
      cspClearPack(cspSleep);
      if (!mediaFlashLoading) MediaFlash::clearCspRole(CSP_ROLE_SLEEP);
    } else if (role == CSP_ROLE_CHASE) {
      cspClearPack(cspChase);
      if (!mediaFlashLoading) MediaFlash::clearCspRole(CSP_ROLE_CHASE);
    } else return;
    cspFlashCached = cspReady();
    faceDirty = true;
    return;
  }
  if (w != 466 || h != 466) return;
  if (role != CSP_ROLE_SLEEP && role != CSP_ROLE_CHASE) return;
  if (frames < 1 || frames > CSP_MAX_FRAMES) return;
  if (len < (uint32_t)CSP_HDR + (uint32_t)frames * 4 + 8) return;
  CspPack &dst = (role == CSP_ROLE_CHASE) ? cspChase : cspSleep;
  if (!cspInstallWire(dst, p, len, (uint8_t)frames)) return;
  cspFlashCached = true;
  faceDirty = true;
  if (!mediaFlashLoading) MediaFlash::saveCspWire(role, p, len);
}

// ===== FO-225b / musicA.75：封面流队列 bulk type 12 =====
// 'C''F''Q' ver=1 count + count×{ slot(u8), zlen(u16 LE), zlib(RGB565 LE 64²) }
// 允许只发 1~2 个 slot（切歌后增量刷新，省 BLE）。
// 审核 #12：先完整校验全部条目、逐槽解备用缓冲，全部成功才原子提交；
// 任一槽失败不改任何显示状态，cfqLastOk=false，BulkReceiver 据此回 NACK 不 ACK。
bool cfqLastOk = false;
void parseCoverQueue(const uint8_t *p, uint32_t len) {
  cfqLastOk = false;
  if (len < CFQ_HDR || p[0] != 'C' || p[1] != 'F' || p[2] != 'Q' || p[3] != 1) {
    Serial.printf("[CFQ] bad header len=%u\n", (unsigned)len);
    return;
  }
  int count = (int)p[4];
  Serial.printf("[CFQ] rx len=%u count=%d\n", (unsigned)len, count);
  if (count < 1 || count > CFQ_SLOTS) return;
  // FO-225g：手机自动切歌（#CFN 已起前进吸附）时解进 cfPending 缓冲、保持现状继续滑动；
  // 普通队列（含手动切歌后手机重发）解进 cfCovers 并做硬归位（原有行为）。
  // 审核 #11：autoMode 必须仍在样式 7，离开样式后残留的吸附状态不得再缓冲/提交。
  bool autoMode = cfAdvanceAuto && cfSnap && musicStyle == 7;
  uint16_t **dstCov = autoMode ? cfPending : cfCovers;
  bool *dstOk = autoMode ? cfPendingSlotOk : cfSlotOk;
  static tinfl_decompressor *cfqInflater = nullptr;
  if (!cfqInflater) cfqInflater = motonavSharedInflater();   // musicA.114 共享解压器
  if (!cfqInflater) return;
  // 第一遍：完整校验条目边界与槽位，不动任何显示状态。
  struct CfqEntry { int slot; uint32_t off; uint32_t zlen; bool skip; };
  CfqEntry entries[CFQ_SLOTS];
  uint32_t off = CFQ_HDR;
  for (int i = 0; i < count; i++) {
    if (off + CFQ_ENTRY > len) { Serial.printf("[CFQ] short entry i=%d\n", i); return; }
    int slot = (int)p[off];
    uint32_t zlen = (uint32_t)(p[off + 1] | (p[off + 2] << 8));
    off += CFQ_ENTRY;
    if (slot < 0 || slot >= CFQ_SLOTS) { Serial.printf("[CFQ] bad slot=%d\n", slot); return; }
    // FO-225c：不再限制 zlen <= CFQ_RAW+64（真 zlib 对复杂封面会膨胀）；
    // 只校验不越过整包边界，输出缓冲固定 CFQ_RAW 兜住越界。
    if (zlen == 0 || off + zlen > len) {
      Serial.printf("[CFQ] bad zlen slot=%d zlen=%u off=%u len=%u\n",
                    slot, (unsigned)zlen, (unsigned)off, (unsigned)len);
      return;
    }
    // musicA.210：只有封面流（样式 7）用 slot 0/2 的「上一首/下一张」；其它样式只用 slot 1 的当前封。
    // 每张 64×64 RGB565 = 8 KB，三张 24 KB；PSRAM 只剩 ~11 KB 时会把 M04 帧解码的余量吃光。
    // 切回样式 7 时手机端 Settings 会主动重发整包（CoverQueueBridge.resend），不会丢封面。
    entries[i] = {slot, off, zlen, (musicStyle != 7 && slot != 1)};
    off += zlen;
  }
  // 第二遍：逐槽解备用缓冲；任一失败整包放弃，旧封面与槽位标志原样保留。
  uint16_t *scratch[CFQ_SLOTS] = {nullptr, nullptr, nullptr};
  bool present[CFQ_SLOTS] = {false, false, false};
  bool ok = true;
  for (int i = 0; i < count && ok; i++) {
    if (entries[i].skip) continue;
    int slot = entries[i].slot;
    if (!scratch[slot]) scratch[slot] = (uint16_t *)ps_malloc(CFQ_RAW);
    if (!scratch[slot]) { ok = false; break; }
    if (!dstCov[slot]) dstCov[slot] = (uint16_t *)ps_malloc(CFQ_RAW);
    if (!dstCov[slot]) { ok = false; break; }
    tinfl_init(cfqInflater);
    size_t inBytes = entries[i].zlen, outBytes = CFQ_RAW;
    uint8_t *dst = (uint8_t *)scratch[slot];
    tinfl_status st = tinfl_decompress(cfqInflater, p + entries[i].off, &inBytes,
        dst, dst, &outBytes,
        TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
    // FO-225c：inBytes 不再要求等于 zlen（tinfl 可能在读完 adler32 前就 DONE），
    // 只认 DONE + 恰好 8192B，避免真 zlib 流被误判失败而整包静默丢弃。
    if (st != TINFL_STATUS_DONE || outBytes != CFQ_RAW) {
      Serial.printf("[CFQ] slot=%d FAIL zlen=%u st=%d in=%u out=%u\n",
                    slot, (unsigned)entries[i].zlen, (int)st, (unsigned)inBytes, (unsigned)outBytes);
      ok = false;
      break;
    }
    present[slot] = true;
    Serial.printf("[CFQ] slot=%d ok zlen=%u\n", slot, (unsigned)entries[i].zlen);
  }
  if (!ok) {
    for (int s2 = 0; s2 < CFQ_SLOTS; s2++) if (scratch[s2]) free(scratch[s2]);
    return;
  }
  // 全部成功：原子提交（主循环内顺序执行，渲染不会看到半提交状态）。
  bool changed = false;
  for (int s2 = 0; s2 < CFQ_SLOTS; s2++) {
    if (!present[s2]) continue;
    memcpy(dstCov[s2], scratch[s2], CFQ_RAW);
    dstOk[s2] = true;
    changed = true;
  }
  for (int s2 = 0; s2 < CFQ_SLOTS; s2++) if (scratch[s2]) free(scratch[s2]);
  cfqLastOk = true;
  if (!changed) return;                 // 全部槽位被样式门控跳过：算成功，无需重绘
  if (autoMode) {                       // FO-225g：缓冲进 pending，等吸附收尾整体提交
    cfPendingReady = true;
    Serial.printf("[CFQ] buffered auto-advance slots ok=%d%d%d\n",
                  (int)cfPendingSlotOk[0], (int)cfPendingSlotOk[1], (int)cfPendingSlotOk[2]);
    return;                             // 不重置 phase/shift，让滑动动画继续
  }
  cfShift = 0;                          // 手机队列到位，本地滚动归位
  cfPhase = 0.0f;
  musicBgDirty = true;                 // FO-225c：队列当前封也参与风格化背景
  musicDirty = true;
  Serial.printf("[CFQ] slots=%d ok=%d%d%d shift=0\n", count,
                (int)cfSlotOk[0], (int)cfSlotOk[1], (int)cfSlotOk[2]);
}

// musicA.210：离开封面流样式时，把 slot 0/2 的 8 KB 槽（含 pending 备份）还给 PSRAM。
// slot 1（当前封）保留——音乐页背景（MusicBg）和车机封面都用它。
void releaseCoverQueueExtras() {
  // 审核 #11：离开封面流统一取消手势/吸附/自动前进，防吸附在新样式上继续画或误发切歌。
  cfSnap = false; cfGesture = false; cfAdvanceAuto = false;
  cfPendingReady = false; cfPhase = 0.0f; cfShift = 0; cfSwallowTap = false;
  bool freed = false;
  for (int s = 0; s < CFQ_SLOTS; s++) {
    if (s == 1) continue;
    if (cfCovers[s]) { free(cfCovers[s]); cfCovers[s] = nullptr; freed = true; }
    if (cfPending[s]) { free(cfPending[s]); cfPending[s] = nullptr; freed = true; }
    cfSlotOk[s] = false;
    cfPendingSlotOk[s] = false;
  }
  if (freed) Serial.printf("[CFQ] release extras psram=%u\n",
                           (unsigned)heap_caps_get_free_size(MALLOC_CAP_SPIRAM));
}
