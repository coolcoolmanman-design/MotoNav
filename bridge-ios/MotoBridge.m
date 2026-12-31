// MotoBridge.m — 自研高德桥接库（干净重写，v9：精准解析 Horus lightStates[{type,stime,etime}] + 多方向 lightsData）
//
// 注入高德进程后：
//   1. 注册高德内部 HorusNaviManager 事件代理，接收导航/巡航事件；
//   2. 监听 CarPlay 巡航进出通知 + WCPCruiseWrapper 巡航 JSON；
//   3. 把巡航状态、速度、（探针启用后的）信号灯读秒与全路线灯表，
//      以 MotoBridge-1 JSON 经 UDP 发到 127.0.0.1:19876，
//      兼容 MotoNav 现有 60073 接收端（lightsData:[{status,countdown,dir}]）。
//
// 字段依据见 docs/AMAP-BRIDGE-FIELDS.md。本文件不含任何第三方桥接库代码，
// 不实现其加密/租约协议；巡航读秒内存探针见 MotoBridgeProbe.h（默认关闭）。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <string.h>
#import <mach/mach.h>
// iOS SDK 的 mach/mach_vm.h 直接 #error，手动声明（符号在 libSystem 中存在）。
typedef uint64_t mach_vm_address_t;
typedef uint64_t mach_vm_size_t;
extern kern_return_t mach_vm_read_overwrite(vm_map_t target_task,
    mach_vm_address_t address, mach_vm_size_t size,
    mach_vm_address_t data, mach_vm_size_t *outsize);
#import <mach/vm_map.h>
#import "MotoBridgeProbe.h"

static const uint16_t kMotoBridgeUdpPort = 19876;

// MARK: - 诊断日志（Documents/motonav_bridge.log，只记关键事件，限大小）

static void MotoBridgeLog(NSString *msg) {
    @try {
        static NSString *path;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            NSString *docs = NSSearchPathForDirectoriesInDomains(
                NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
            path = [docs stringByAppendingPathComponent:@"motonav_bridge.log"];
        });
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        if ([attrs fileSize] > 256 * 1024) [fm removeItemAtPath:path error:nil];
        NSString *line = [NSString stringWithFormat:@"[%lld] %@\n",
            (long long)[[NSDate date] timeIntervalSince1970], msg];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:path];
        if (!fh) {
            [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
        [fh seekToEndOfFile];
        [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [fh closeFile];
    } @catch (NSException *e) {}
}

// MARK: - 安全内存读（禁止直接解引用未验证指针）

static BOOL MotoBridgeSafeRead(uint64_t addr, void *buf, size_t size) {
    if (!addr || !buf || !size) return NO;
    mach_vm_size_t out = 0;
    kern_return_t kr = mach_vm_read_overwrite(mach_task_self(),
        (mach_vm_address_t)addr, (mach_vm_size_t)size,
        (mach_vm_address_t)buf, &out);
    return kr == KERN_SUCCESS && out == size;
}

static BOOL MotoBridgeSafeReadPtr(uint64_t addr, uint64_t *outPtr) {
    return MotoBridgeSafeRead(addr, outPtr, sizeof(*outPtr));
}

static BOOL MotoBridgeAddrExecutable(uint64_t addr) {
    if (!addr) return NO;
    vm_address_t regionAddr = (vm_address_t)addr;
    vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t kr = vm_region_64(mach_task_self(), &regionAddr, &regionSize,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &objectName);
    if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
    if (kr != KERN_SUCCESS) return NO;
    return addr >= regionAddr && addr < regionAddr + regionSize &&
           (info.protection & VM_PROT_EXECUTE) != 0 &&
           (info.protection & VM_PROT_READ) != 0;
}

// MARK: - UDP 发送

static int gUdpSocket = -1;

static void MotoBridgeSendJSON(NSDictionary *payload) {
    if (![NSJSONSerialization isValidJSONObject:payload]) return;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
    if (!data.length) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gUdpSocket = socket(AF_INET, SOCK_DGRAM, 0);
    });
    if (gUdpSocket < 0) return;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(kMotoBridgeUdpPort);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK); // 127.0.0.1，同机 MotoNav
    sendto(gUdpSocket, data.bytes, data.length, 0,
           (struct sockaddr *)&addr, sizeof(addr));
}

// MARK: - 状态与组包

@interface MotoBridgeState : NSObject
@property (nonatomic) BOOL cruise;
@property (nonatomic) double speedKmh;
@property (nonatomic, copy) NSString *cruiseSrc; // cruise 置位来源（诊断）
@end

// 探针诊断（v4）：最近一次校验/读取结果，随心跳 payload 透传到 MotoNav 诊断行，
// 定位「心跳通但无灯表」卡在哪一步。probe=skipped-not-cruise 表示探针根本没读。
static NSString *gProbeDiag = @"not-run";
static NSString *gValidateDiag = @"not-run";
static long gEvtHorus = 0;      // HorusNaviManager 代理事件数
static long gEvtCruiseHook = 0; // WCPCruiseWrapper/BaseModel Hook 事件数
static NSString *gLastEvtType = @"-";
static NSString *gRegDiag = @"pending-init"; // Horus 代理注册状态（诊断）
static BOOL gRegDone = NO;
static double gInitUptime = 0; // constructor 时刻（探针 warmup 门闸）
// v8: Horus 导航事件读秒提取与结构自省（巡航探针 0x100f6f00c 在导航态可能返回 vec-empty，
// 导航态读秒走 Horus 事件流；以下变量受 MotoBridgeDiagLock / MotoBridgeQ 保护）
static NSString *gHorusClsDiag = nil;
static NSString *gHorusLightDiag = nil;
static NSMutableOrderedSet<NSString *> *gHorusSeenETs = nil;
static NSArray<NSDictionary *> *gHorusNodes = nil;
static double gHorusNodesAt = 0;

static int MotoBridgeMapDir(int32_t type);
static int MotoBridgeMapStatus(int32_t raw);

// v7: 探针/组包/发送全部串行化到同一队列，禁止高德 getter 被多线程并发调用；
// 跨线程写的诊断字符串（ARC 全局指针）用锁保护。
static dispatch_queue_t MotoBridgeQ(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("motonav.bridge.probe", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}
static NSObject *MotoBridgeDiagLock(void) {
    static NSObject *l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = [NSObject new]; });
    return l;
}
static void MotoBridgeSetReg(NSString *v) {
    @synchronized (MotoBridgeDiagLock()) { gRegDiag = v; }
}
static NSString *MotoBridgeGetReg(void) {
    @synchronized (MotoBridgeDiagLock()) { return gRegDiag; }
}
static void MotoBridgeSetLastEvt(NSString *v) {
    @synchronized (MotoBridgeDiagLock()) { gLastEvtType = v; }
}
static NSString *MotoBridgeGetLastEvt(void) {
    @synchronized (MotoBridgeDiagLock()) { return gLastEvtType; }
}
static NSString *MotoBridgeHorusSummary(void) {
    @synchronized (MotoBridgeDiagLock()) {
        NSMutableArray *parts = [NSMutableArray array];
        if (gHorusClsDiag.length) [parts addObject:gHorusClsDiag];
        if (gHorusSeenETs.count) {
            NSArray *arr = gHorusSeenETs.array;
            if (arr.count > 12) arr = [arr subarrayWithRange:NSMakeRange(0, 12)];
            [parts addObject:[NSString stringWithFormat:@"et=[%@]", [arr componentsJoinedByString:@","]]];
        }
        if (gHorusLightDiag.length) [parts addObject:gHorusLightDiag];
        return parts.count ? [parts componentsJoinedByString:@" "] : @"";
    }
}
static void MotoBridgeStoreHorusNodes(NSArray<NSDictionary *> *nodes) {
    @synchronized (MotoBridgeDiagLock()) {
        gHorusNodes = [nodes copy];
        gHorusNodesAt = NSProcessInfo.processInfo.systemUptime;
    }
}
static NSArray<NSDictionary *> *MotoBridgeFreshHorusNodes(void) {
    @synchronized (MotoBridgeDiagLock()) {
        if (!gHorusNodes.count) return nil;
        if (NSProcessInfo.processInfo.systemUptime - gHorusNodesAt > 5.0) return nil;
        return gHorusNodes;
    }
}
@implementation MotoBridgeState
@end

static MotoBridgeState *MotoBridgeSharedState(void) {
    static MotoBridgeState *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MotoBridgeState new]; s.speedKmh = -1; });
    return s;
}

NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void);

// 组包并发送。lightsData 取灯表中距离最近（或第一个）灯，兼容 60073。
// nodes 由调用方传入（探针只在巡航中读，keepalive 传 nil，禁止重复调用探针）。
static void MotoBridgeEmit(NSString *type, NSArray<NSDictionary *> *nodes) {
    MotoBridgeState *st = MotoBridgeSharedState();
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"schema"] = @"MotoBridge-1";
    payload[@"source"] = @"motonav-bridge";
    payload[@"type"] = type ?: @"cruise_navi_event";
    payload[@"cruise"] = @(st.cruise);
    // v8: 巡航探针为空时回退 Horus 导航事件解析出的读秒节点；有灯时把 keepalive 升级为事件包
    NSArray<NSDictionary *> *effNodes = nodes.count ? nodes : MotoBridgeFreshHorusNodes();
    if (effNodes.count && [payload[@"type"] isEqualToString:@"keepalive"]) {
        payload[@"type"] = @"cruise_navi_event";
    }
    NSString *pDiag = gProbeDiag ?: @"not-run";
    NSString *hSum = MotoBridgeHorusSummary();
    if (hSum.length) pDiag = [NSString stringWithFormat:@"%@ | %@", pDiag, hSum];
    payload[@"probe"] = pDiag;
    payload[@"cruiseSrc"] = st.cruiseSrc ?: @"none";
    payload[@"evt"] = [NSString stringWithFormat:@"h%ld c%ld last=%@",
                       gEvtHorus, gEvtCruiseHook, MotoBridgeGetLastEvt() ?: @"-"];
    payload[@"reg"] = MotoBridgeGetReg() ?: @"pending-init";
    if (st.speedKmh >= 0) payload[@"speedKmh"] = @(st.speedKmh);

    if (effNodes.count) {
        // v9: 仅当节点含有效经纬度时才带 lightNodes（避免 .264 的 selectNearestAhead 把无坐标节点误判为 >800m）；
        // 同时 lightsData 按方向去重下发最多 4 路，支持圆屏多方向并排读秒。
        BOOL hasGeo = NO;
        NSMutableArray *lightsArr = [NSMutableArray array];
        NSMutableSet *usedDirs = [NSMutableSet set];
        for (NSDictionary *n in effNodes) {
            double nlat = [n[@"lat"] doubleValue], nlng = [n[@"lng"] doubleValue];
            if (fabs(nlat) > 0.001 && fabs(nlng) > 0.001) hasGeo = YES;
            NSNumber *dKey = n[@"dir"] ?: @0;
            if (![usedDirs containsObject:dKey] && lightsArr.count < 4) {
                [usedDirs addObject:dKey];
                NSMutableDictionary *light = [NSMutableDictionary dictionary];
                light[@"status"] = n[@"status"] ?: @0;
                light[@"countdown"] = n[@"countdown"] ?: @0;
                light[@"dir"] = dKey;
                if (n[@"distance"]) light[@"distance"] = n[@"distance"];
                [lightsArr addObject:light];
            }
        }
        if (hasGeo) payload[@"lightNodes"] = effNodes;
        if (lightsArr.count) payload[@"lightsData"] = lightsArr;
    }
    // 仅退出巡航事件清灯；keepalive 不带 clearLights，避免接收端反复清屏。
    if (!st.cruise && [type isEqualToString:@"cruise_state"]) payload[@"clearLights"] = @YES;
    MotoBridgeSendJSON(payload);
}

// v5: 探针常读（安全读 + flag 校验兜底，flag=0 返回空不崩），不再依赖
// cruise 标志——v4 实测 cruise 被 CARPLAY exit 清掉后探针根本没读。
// 仅启动后 5s warmup 内不读，避免高德初始化期碰读取链。
static NSArray<NSDictionary *> *MotoBridgeProbeGated(void) {
    if (gInitUptime > 0 && NSProcessInfo.processInfo.systemUptime - gInitUptime < 5) {
        gProbeDiag = @"skipped-warmup";
        return nil;
    }
    return MotoBridgeProbeLightNodes();
}

static void MotoBridgeEmitAuto(NSString *type) {
    // v7: 事件线程只投递，探针在串行队列执行；非状态类事件 0.5s 节流（1Hz 心跳另行保底）。
    BOOL force = [type isEqualToString:@"cruise_state"];
    dispatch_async(MotoBridgeQ(), ^{
        @try {
            static double lastEmit = 0;
            double now = NSProcessInfo.processInfo.systemUptime;
            if (!force && now - lastEmit < 0.5) return;
            lastEmit = now;
            NSArray<NSDictionary *> *nodes = MotoBridgeProbeGated();
            MotoBridgeEmit(type, nodes);
        } @catch (NSException *e) {
            MotoBridgeLog([NSString stringWithFormat:@"emit exception: %@", e.reason]);
        }
    });
}

// MARK: - v8 Horus 导航事件自省与读秒提取

static BOOL MotoBridgeStrHasLightHint(NSString *s) {
    if (!s || s.length < 8) return NO;
    return [s rangeOfString:@"light" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [s rangeOfString:@"signal" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [s rangeOfString:@"countdown" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [s rangeOfString:@"etime" options:NSCaseInsensitiveSearch].location != NSNotFound
        || [s rangeOfString:@"waitRound" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static int MotoBridgeMapAnyStatus(int32_t raw) {
    int s = MotoBridgeMapStatus(raw);
    if (s >= 0) return s;
    // 兼容 0红/1绿/2黄 或 1红/2绿/3黄/4绿
    if (raw == 0) return 0;
    if (raw == 2 || raw == 4) return 1;
    if (raw == 3) return 2;
    return -1;
}

static NSInteger MotoBridgeIntObj(id v, NSInteger fallback) {
    if ([v respondsToSelector:@selector(integerValue)]) return [v integerValue];
    return fallback;
}

static double MotoBridgeDblObj(id v, double fallback) {
    if ([v respondsToSelector:@selector(doubleValue)]) return [v doubleValue];
    return fallback;
}

static void MotoBridgeReadCoord(NSDictionary *d, double *ioLat, double *ioLng) {
    double lat = MotoBridgeDblObj(d[@"lat"] ?: d[@"latitude"], 0);
    double lng = MotoBridgeDblObj(d[@"lng"] ?: d[@"lon"] ?: d[@"longitude"], 0);
    if (fabs(lat) > 0.001 && fabs(lng) > 0.001) { *ioLat = lat; *ioLng = lng; return; }
    for (NSString *ck in @[@"coord", @"pos", @"position", @"location", @"point"]) {
        id sub = d[ck];
        if ([sub isKindOfClass:[NSDictionary class]]) {
            NSDictionary *sd = (NSDictionary *)sub;
            double slat = MotoBridgeDblObj(sd[@"lat"] ?: sd[@"latitude"], 0);
            double slng = MotoBridgeDblObj(sd[@"lng"] ?: sd[@"lon"] ?: sd[@"longitude"], 0);
            if (fabs(slat) > 0.001 && fabs(slng) > 0.001) { *ioLat = slat; *ioLng = slng; return; }
        }
    }
}

static void MotoBridgeExtractLightsFromObj(id obj, int depth,
                                           NSMutableArray<NSDictionary *> *out,
                                           int64_t nowSec,
                                           double parentLat, double parentLng,
                                           int64_t parentLink, NSInteger parentDist,
                                           int parentDir) {
    if (!obj || depth > 6 || out.count >= 32) return;
    if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) {
            MotoBridgeExtractLightsFromObj(item, depth + 1, out, nowSec,
                                           parentLat, parentLng, parentLink, parentDist, parentDir);
            if (out.count >= 32) break;
        }
        return;
    }
    if (![obj isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *d = (NSDictionary *)obj;

    double lat = parentLat, lng = parentLng;
    MotoBridgeReadCoord(d, &lat, &lng);
    int64_t linkID = (int64_t)MotoBridgeIntObj(d[@"linkID"] ?: d[@"linkId"], (NSInteger)parentLink);
    NSInteger dist = MotoBridgeIntObj(d[@"distance"] ?: d[@"dist"] ?: d[@"remainDistance"] ?: d[@"distanceM"], parentDist);
    id dirObj = d[@"dir"] ?: d[@"direction"] ?: d[@"lightDir"];
    int32_t rawDir = dirObj ? (int32_t)MotoBridgeIntObj(dirObj, 0) : 0;
    int dir = dirObj ? MotoBridgeMapDir(rawDir) : parentDir;

    // v9 实测主路径：Horus 导航事件结构 {"dir":7, "lightStates":[{"type":11,"stime":...,"etime":...}, ...]}
    id lsObj = d[@"lightStates"];
    if ([lsObj isKindOfClass:[NSArray class]]) {
        NSArray *ls = (NSArray *)lsObj;
        NSDictionary *bestItem = nil;
        BOOL bestCur = NO;
        int64_t bestKey = INT64_MAX;
        for (id el in ls) {
            if (![el isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *sd = (NSDictionary *)el;
            id etObj = sd[@"etime"] ?: sd[@"endTime"];
            id stObj = sd[@"type"] ?: sd[@"status"] ?: sd[@"lightStatus"] ?: sd[@"state"];
            if (!etObj || !stObj) continue;
            int64_t etime = [etObj longLongValue];
            int64_t stime = sd[@"stime"] ? [sd[@"stime"] longLongValue] : 0;
            int32_t rawSt = (int32_t)[stObj integerValue];
            int st = MotoBridgeMapAnyStatus(rawSt);
            if (st < 0 || etime <= nowSec) continue;
            if (stime > 0 && (etime <= stime || etime - stime > 999)) continue;
            BOOL cur = (stime == 0 || stime <= nowSec);
            if (cur) {
                if (!bestCur || etime < bestKey) { bestItem = sd; bestCur = YES; bestKey = etime; }
            } else if (!bestCur && stime < bestKey) {
                bestItem = sd; bestKey = stime;
            }
        }
        if (bestItem) {
            int64_t etime = [(bestItem[@"etime"] ?: bestItem[@"endTime"]) longLongValue];
            int64_t stime = bestItem[@"stime"] ? [bestItem[@"stime"] longLongValue] : 0;
            int32_t rawSt = (int32_t)[(bestItem[@"type"] ?: bestItem[@"status"] ?: bestItem[@"lightStatus"] ?: bestItem[@"state"]) integerValue];
            int64_t cd = etime - nowSec;
            if (cd > 0 && cd <= 999) {
                [out addObject:@{
                    @"linkID": @(linkID), @"status": @(MotoBridgeMapAnyStatus(rawSt)), @"statusRaw": @(rawSt),
                    @"countdown": @(cd), @"phaseCur": @(bestCur), @"dir": @(dir), @"dirRaw": @(rawDir),
                    @"distance": @(dist), @"stime": @(stime), @"etime": @(etime),
                    @"lat": @(lat), @"lng": @(lng),
                }];
            }
        }
        return; // 已处理该灯节点的 lightStates，不再把其子节点当独立节点递归
    }

    // 形式 2：直接含 countdown / redLightCountDownSeconds / remainSecond / second / sec
    id stObj = d[@"status"] ?: d[@"lightStatus"] ?: d[@"trafficLightStatus"] ?: d[@"state"] ?: d[@"color"];
    id cdObj = d[@"countdown"] ?: d[@"countDown"] ?: d[@"redLightCountDownSeconds"]
        ?: d[@"lightCountDown"] ?: d[@"remainSecond"] ?: d[@"second"] ?: d[@"sec"];
    if (cdObj && stObj) {
        NSInteger cd = [cdObj integerValue];
        int32_t rawSt = (int32_t)[stObj integerValue];
        int st = MotoBridgeMapAnyStatus(rawSt);
        if (st >= 0 && cd > 0 && cd <= 999) {
            [out addObject:@{
                @"linkID": @(linkID), @"status": @(st), @"statusRaw": @(rawSt),
                @"countdown": @(cd), @"dir": @(dir), @"dirRaw": @(rawDir), @"distance": @(dist),
                @"lat": @(lat), @"lng": @(lng),
            }];
        }
    }

    for (id k in d) {
        id v = d[k];
        if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
            MotoBridgeExtractLightsFromObj(v, depth + 1, out, nowSec, lat, lng, linkID, dist, dir);
        }
    }
}

static void MotoBridgeInspectJSONText(NSString *text, NSString *etTag) {
    if (!text.length || !MotoBridgeStrHasLightHint(text)) return;
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    id obj = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
    if (obj) {
        int64_t nowSec = (int64_t)[[NSDate date] timeIntervalSince1970];
        MotoBridgeExtractLightsFromObj(obj, 0, found, nowSec, 0, 0, 0, -1, 0);
    }
    if (found.count) {
        MotoBridgeStoreHorusNodes(found);
        NSDictionary *f0 = found.firstObject;
        int hasLL = (fabs([f0[@"lat"] doubleValue]) > 0.001 && fabs([f0[@"lng"] doubleValue]) > 0.001) ? 1 : 0;
        @synchronized (MotoBridgeDiagLock()) {
            gHorusLightDiag = [NSString stringWithFormat:@"tl-ok(n=%lu raw=%@ cd=%@s d=%@/%@ dist=%@ ll=%d)",
                               (unsigned long)found.count, f0[@"statusRaw"], f0[@"countdown"],
                               f0[@"dir"], f0[@"dirRaw"] ?: @0, f0[@"distance"], hasLL];
        }
        return;
    }
    // 未命中时截一段上下文便于核对字段名
    NSRange r = [text rangeOfString:@"light" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) r = [text rangeOfString:@"countdown" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) r = [text rangeOfString:@"signal" options:NSCaseInsensitiveSearch];
    if (r.location == NSNotFound) r = [text rangeOfString:@"etime" options:NSCaseInsensitiveSearch];
    NSUInteger start = (r.location != NSNotFound && r.location > 8) ? (r.location - 8) : 0;
    NSUInteger len = MIN((NSUInteger)88, text.length - start);
    NSString *snip = [[text substringWithRange:NSMakeRange(start, len)]
                      stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    @synchronized (MotoBridgeDiagLock()) {
        gHorusLightDiag = [NSString stringWithFormat:@"tl(%@ n=0):%@",
                           etTag ?: @"?", snip];
    }
}

// 缓存每个事件类的安全可读属性名（仅对象与整型标量，绝不碰 C++ 结构体/裸指针）
static NSArray<NSString *> *MotoBridgeSafePropsForClass(Class cls) {
    static NSMutableDictionary<NSString *, NSArray<NSString *> *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });
    NSString *name = NSStringFromClass(cls);
    if (!name) return @[];
    @synchronized (cache) {
        NSArray *hit = cache[name];
        if (hit) return hit;
        NSMutableArray<NSString *> *props = [NSMutableArray array];
        unsigned int cnt = 0;
        objc_property_t *list = class_copyPropertyList(cls, &cnt);
        for (unsigned int i = 0; i < cnt && i < 32; i++) {
            const char *pname = property_getName(list[i]);
            const char *attrs = property_getAttributes(list[i]);
            if (!pname || !attrs || attrs[0] != 'T') continue;
            char t = attrs[1];
            if (t == '@' || t == 'i' || t == 'q' || t == 'I' || t == 'Q' ||
                t == 'l' || t == 'L' || t == 's' || t == 'c' || t == 'B') {
                [props addObject:@(pname)];
            }
        }
        if (list) free(list);
        cache[name] = props;
        @synchronized (MotoBridgeDiagLock()) {
            if (!gHorusClsDiag) {
                NSArray *head = props.count > 8 ? [props subarrayWithRange:NSMakeRange(0, 8)] : props;
                gHorusClsDiag = [NSString stringWithFormat:@"cls=%@(%@)",
                                 name, [head componentsJoinedByString:@","]];
            }
        }
        return props;
    }
}

// MARK: - 事件字段提取（容错：事件可能是 JSON 串 / 字典 / 带属性的对象）

static NSDictionary *MotoBridgeDictFromEvent(id event) {
    if (!event) return nil;
    if ([event isKindOfClass:[NSDictionary class]]) return event;
    if ([event isKindOfClass:[NSString class]] || [event isKindOfClass:[NSData class]]) {
        NSData *d = [event isKindOfClass:[NSData class]]
            ? event : [(NSString *)event dataUsingEncoding:NSUTF8StringEncoding];
        if ([event isKindOfClass:[NSString class]]) MotoBridgeInspectJSONText((NSString *)event, @"str");
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
    }
    // 对象型事件：先自省安全属性列表，再提取并检查字符串/JSON 里的红绿灯字段
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    NSArray<NSString *> *props = MotoBridgeSafePropsForClass([event class]);
    NSArray<NSString *> *keys = props.count ? props : @[
        @"eventType", @"type", @"sceneCode", @"sceneId",
        @"data", @"json", @"jsonString", @"speed", @"naviState",
        @"isOnline", @"routeRemainDist", @"laneCount", @"backLane"
    ];
    for (NSString *key in keys) {
        @try {
            id v = [event valueForKey:key];
            if (v && v != [NSNull null]) dict[key] = v;
        } @catch (NSException *e) {}
    }
    // 记录 eventType（无论整数还是字符串）
    id etVal = dict[@"eventType"] ?: dict[@"type"];
    NSString *etTag = nil;
    if ([etVal isKindOfClass:[NSString class]]) {
        etTag = (NSString *)etVal;
    } else if ([etVal respondsToSelector:@selector(longLongValue)]) {
        etTag = [NSString stringWithFormat:@"%lld", [etVal longLongValue]];
    }
    if (etTag.length) {
        MotoBridgeSetLastEvt(etTag);
        @synchronized (MotoBridgeDiagLock()) {
            if (!gHorusSeenETs) gHorusSeenETs = [NSMutableOrderedSet orderedSet];
            if (gHorusSeenETs.count < 24) [gHorusSeenETs addObject:etTag];
        }
    }
    // 扫描所有字符串/Data/字典/数组属性里的红绿灯数据
    for (NSString *k in dict) {
        id v = dict[k];
        if ([v isKindOfClass:[NSString class]]) {
            MotoBridgeInspectJSONText((NSString *)v, etTag);
        } else if ([v isKindOfClass:[NSData class]]) {
            NSString *s = [[NSString alloc] initWithData:(NSData *)v encoding:NSUTF8StringEncoding];
            if (s.length) MotoBridgeInspectJSONText(s, etTag);
        } else if ([v isKindOfClass:[NSDictionary class]] || [v isKindOfClass:[NSArray class]]) {
            NSMutableArray<NSDictionary *> *found = [NSMutableArray array];
            int64_t nowSec = (int64_t)[[NSDate date] timeIntervalSince1970];
            MotoBridgeExtractLightsFromObj(v, 0, found, nowSec, 0, 0, 0, -1, 0);
            if (found.count) {
                MotoBridgeStoreHorusNodes(found);
                @synchronized (MotoBridgeDiagLock()) {
                    gHorusLightDiag = [NSString stringWithFormat:@"tl(%@.%@ n=%lu)",
                                       etTag ?: @"?", k, (unsigned long)found.count];
                }
            }
        }
    }
    return dict.count ? dict : nil;
}

static void MotoBridgeHandleEventDict(NSDictionary *dict) {
    if (!dict) return;
    id rawData = dict[@"data"];
    NSDictionary *data = [rawData isKindOfClass:[NSDictionary class]] ? rawData : nil;
    if (!data && ([rawData isKindOfClass:[NSString class]] || [rawData isKindOfClass:[NSData class]])) {
        NSData *d = [rawData isKindOfClass:[NSData class]]
            ? rawData : [(NSString *)rawData dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if ([parsed isKindOfClass:[NSDictionary class]]) data = parsed;
    }
    if (!data) data = dict;
    MotoBridgeState *st = MotoBridgeSharedState();

    id active = data[@"active"] ?: data[@"isInCruise"] ?: dict[@"active"];
    if ([active respondsToSelector:@selector(boolValue)]) {
        BOOL c = [active boolValue];
        if (c != st.cruise) MotoBridgeLog(c ? @"cruise -> YES (event)" : @"cruise -> NO (event)");
        st.cruise = c;
        st.cruiseSrc = c ? @"event-active" : @"event-inactive";
    }
    id speed = data[@"speed"] ?: data[@"currentSpeed"];
    if ([speed respondsToSelector:@selector(doubleValue)])
        st.speedKmh = [speed doubleValue];

    id rawType = dict[@"type"] ?: dict[@"eventType"];
    NSString *type = [rawType isKindOfClass:[NSString class]]
        ? (NSString *)rawType
        : ([rawType respondsToSelector:@selector(stringValue)] ? [rawType stringValue] : nil);
    if (type.length) MotoBridgeSetLastEvt(type);
    if ([type isEqualToString:@"cruise_state"]) {
        MotoBridgeEmitAuto(@"cruise_state");
    } else {
        // 导航事件本身即表明处于导航/巡航中（除非 active 明确为假）。
        if (!active && !st.cruise) {
            st.cruise = YES;
            st.cruiseSrc = @"navi-event";
            MotoBridgeLog(@"cruise -> YES (navi event)");
        }
        MotoBridgeEmitAuto(@"cruise_navi_event");
    }
}

// MARK: - Horus 事件代理

@interface MotoBridgeDelegate : NSObject
- (void)onNaviSerialEvent:(id)event;
- (void)onNaviNonSerialEvent:(id)event;
@end

@implementation MotoBridgeDelegate
- (void)onNaviSerialEvent:(id)event {
    gEvtHorus++;
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
}
- (void)onNaviNonSerialEvent:(id)event {
    gEvtHorus++;
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
}
@end

// 前向声明（定义在下方巡航 Hook 一节）
static BOOL MotoBridgeSwizzle(Class cls, SEL sel, IMP replacement, IMP *original);
static void MotoBridgeCruiseEvent(id self, SEL _cmd, id event);
static void MotoBridgeCruiseJSON(id self, SEL _cmd, id json);
static IMP gOrigCruiseEvent;
static IMP gOrigCruiseJSON;

// 注册 Horus 代理。崩溃日志实证（v2，2026-12-31 09:14 .ips）：constructor
// 主队列 block 里过早调用 sharedInstance/addEventDelegate，高德内部未初始化完
// 调到空函数指针（blr x8, EXC_BAD_ACCESS at 0x0）。故注册必须延迟到
// DidFinishLaunching 后数秒重试（见 MotoBridgeScheduleRegister），且全程
// @try 兜底 + 返回值校验，失败只记诊断不崩宿主。返回 YES=注册成功。
static BOOL MotoBridgeRegisterHorusDelegate(void) {
    @try {
        Class mgrClass = objc_getClass("HorusNaviManager");
        if (!mgrClass) { MotoBridgeSetReg(@"no-class"); return NO; }
        if (![mgrClass respondsToSelector:@selector(sharedInstance)]) {
            MotoBridgeSetReg(@"no-shared-sel"); return NO;
        }
        id mgr = [mgrClass performSelector:@selector(sharedInstance)];
        if (!mgr) { MotoBridgeSetReg(@"shared-nil"); return NO; }
        if (![mgr respondsToSelector:@selector(addEventDelegate:)]) {
            MotoBridgeSetReg([NSString stringWithFormat:@"no-add-sel:%@",
                        NSStringFromClass([mgr class])]);
            return NO;
        }
        static MotoBridgeDelegate *delegate;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            delegate = [MotoBridgeDelegate new];
            // 若高德侧以协议校验代理，补挂 HorusNaviEventDelegate 协议。
            Protocol *proto = objc_getProtocol("HorusNaviEventDelegate");
            if (proto) class_addProtocol([MotoBridgeDelegate class], proto);
        });
        [mgr performSelector:@selector(addEventDelegate:) withObject:delegate];
        gRegDone = YES;
        MotoBridgeSetReg([NSString stringWithFormat:@"ok:%@ proto=%d",
                    NSStringFromClass([mgr class]),
                    objc_getProtocol("HorusNaviEventDelegate") ? 1 : 0]);
        MotoBridgeLog(@"horus delegate registered");
        return YES;
    } @catch (NSException *e) {
        MotoBridgeSetReg([NSString stringWithFormat:@"exception:%@", e.reason ?: @"?"]);
        MotoBridgeLog([NSString stringWithFormat:@"register exception: %@", e.reason]);
        return NO;
    }
}

// 延迟注册：等 DidFinishLaunching 后再等数秒，高德内部初始化完成后再碰
// HorusNaviManager；失败按 2/5/10/20/40s 退避重试，成功即停。
// 巡航 Hook 的 swizzle 与注册同批延迟（类方法表替换本身安全，但统一时序）。
static void MotoBridgeScheduleRegister(void) {
    // v5 根因修复：v4 把排程挂在 DidFinishLaunching 通知上，但 constructor 的
    // dispatch_async(main) 执行时通知可能已发出、applicationState 又是
    // Inactive 不是 Active，观察者永远等不到 -> reg 一直 pending、零事件。
    // 改为 constructor 直接 dispatch_after 退避重试，不依赖通知；
    // 通知仅作额外触发，sChainActive 防重复链。
    static int attempt = 0;
    static BOOL sChainActive = NO;
    static BOOL sSwizzledA = NO, sSwizzledB = NO;
    static const double delays[] = {2, 5, 10, 20, 40};
    if ((gRegDone && sSwizzledA && sSwizzledB) || sChainActive) return;
    if (attempt >= (int)(sizeof(delays) / sizeof(delays[0]))) {
        MotoBridgeSetReg([NSString stringWithFormat:@"gave-up:%@", MotoBridgeGetReg()]);
        return;
    }
    sChainActive = YES;
    double delay = delays[attempt++];
    MotoBridgeSetReg([NSString stringWithFormat:@"pending-%ds", (int)delay]);
    // 在全局队列计时，到点再切主队列注册，避免主队列忙时计时也被拖住；
    // 若主队列长期堵死，reg 会停在 pending-Ns 可诊断。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                // v7: 类尚未加载时不置位，下一轮退避重试再 hook
                if (!sSwizzledA) {
                    sSwizzledA = MotoBridgeSwizzle(objc_getClass("WCPCruiseWrapper"),
                                      @selector(onNaviEvent:),
                                      (IMP)MotoBridgeCruiseEvent, &gOrigCruiseEvent);
                }
                if (!sSwizzledB) {
                    sSwizzledB = MotoBridgeSwizzle(objc_getClass("WCPCruiseBaseModel"),
                                      @selector(onNaviEventWithJsonString:),
                                      (IMP)MotoBridgeCruiseJSON, &gOrigCruiseJSON);
                }
            } @catch (NSException *e) {
                MotoBridgeLog([NSString stringWithFormat:@"swizzle exception: %@", e.reason]);
            }
            BOOL ok = (gRegDone || MotoBridgeRegisterHorusDelegate()) && sSwizzledA && sSwizzledB;
            sChainActive = NO;
            if (!ok) MotoBridgeScheduleRegister();
        });
    });
}

// MARK: - 巡航 JSON Hook（WCPCruiseWrapper / WCPCruiseBaseModel）

static BOOL MotoBridgeSwizzle(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    IMP cur = method_getImplementation(m);
    if (cur == replacement) return YES; // 已 hook，避免 orig 指向自己递归
    *original = cur;
    method_setImplementation(m, replacement);
    return YES;
}


static void MotoBridgeCruiseEvent(id self, SEL _cmd, id event) {
    gEvtCruiseHook++;
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
    if (gOrigCruiseEvent)
        ((void (*)(id, SEL, id))gOrigCruiseEvent)(self, _cmd, event);
}


static void MotoBridgeCruiseJSON(id self, SEL _cmd, id json) {
    gEvtCruiseHook++;
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(json));
    if (gOrigCruiseJSON)
        ((void (*)(id, SEL, id))gOrigCruiseJSON)(self, _cmd, json);
}

// MARK: - 巡航读秒探针（高德 17.00.2 已定位，见 MotoBridgeProbe.h）
//
// 定位方法（只读分析）：桥接库的 UUID+指令校验逻辑给出锚点偏移，
// 在高德 17.00.2 主程序（UUID eacc4237-382f-3f0e-a904-017b4de2055a）
// 上逐一核对指令一致；读取链与结构布局由其读取函数的字段访问反推。
// 本实现为自有代码，带完整指针/边界校验，校验不过即关闭。
// 状态码 1/11/30 与方向码映射为推断，待实测校准（statusRaw 原样透传）。

typedef struct {
    uint64_t preferredVA;   // 锚点首选虚拟地址（slide 叠加后为运行时地址）
    uint32_t insns[4];      // 期望机器码
} MotoBridgeAnchor;

static const MotoBridgeAnchor kMotoBridgeAnchors[] = {
    { 0x10132e284ULL, { 0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xf00478d4 } },
    { 0x10132f7f8ULL, { 0xf9416000, 0xd65f03c0, 0xf9416400, 0xd65f03c0 } },
    { 0x100f6f00cULL, { 0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3 } },
    { 0x100637aa4ULL, { 0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd } },
};
static const char *kMotoBridgeAMapUUID = "eacc4237-382f-3f0e-a904-017b4de2055a";
// 全局对象指针 / 灯表 getter / 向量析构（首选 VA）
// v6 修正：全局对象在 __DATA,__bss 0x10a249528（旧值 0x100a249528 多一个 0，
// 落在 __TEXT 与 __DATA_CONST 之间的未映射空洞，safe-read 必失败）。
// 锚点1 0x10132e284 即该全局的单例 getter：adrp 0x10a249000 + ldr [x20,#0x528]，
// 空时分配 0x380 对象存回。+0x2c0 由锚点2 0x10132f7f8 ldr [x0,#0x2c0] 佐证。
static const uint64_t kGlobalObjVA = 0x10a249528ULL;
static const uint64_t kLightGetterVA = 0x100f6f00cULL;
static const uint64_t kVectorDtorVA = 0x100637aa4ULL;

static intptr_t MotoBridgeSlide(void) {
    return _dyld_get_image_vmaddr_slide(0);
}

static BOOL MotoBridgePtrOK(const void *p) {
    uintptr_t v = (uintptr_t)p;
    return v && (v & 7) == 0 && v > 0x100000000ULL && v < 0x800100000000ULL;
}

const MotoBridgeProbeEntry *MotoBridgeProbeValidate(void) {
    static const MotoBridgeProbeEntry entry = {
        "17.00.2", "eacc4237-382f-3f0e-a904-017b4de2055a", 0, 0, 0, YES
    };
    static int validated = -1;
    if (validated >= 0) return validated ? &entry : NULL;
    validated = 0;
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!header || header->magic != MH_MAGIC_64) { gValidateDiag = @"no-header"; return NULL; }
    NSString *uuid = nil;
    const uint8_t *cmds = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmds;
        if (lc->cmd == LC_UUID) {
            uuid = [[NSUUID alloc] initWithUUIDBytes:cmds + sizeof(struct load_command)]
                       .UUIDString.lowercaseString;
            break;
        }
        cmds += lc->cmdsize;
    }
    if (![uuid isEqualToString:@(kMotoBridgeAMapUUID)]) {
        gValidateDiag = [NSString stringWithFormat:@"uuid-mismatch(%@)", uuid ?: @"nil"];
        MotoBridgeLog([NSString stringWithFormat:@"probe validate FAIL uuid=%@", uuid]);
        return NULL;
    }
    intptr_t slide = MotoBridgeSlide();
    for (NSUInteger i = 0; i < sizeof(kMotoBridgeAnchors) / sizeof(kMotoBridgeAnchors[0]); i++) {
        uint32_t buf[4] = {0};
        uint64_t addr = (uint64_t)(slide + kMotoBridgeAnchors[i].preferredVA);
        if (!MotoBridgeSafeRead(addr, buf, sizeof(buf)) ||
            memcmp(buf, kMotoBridgeAnchors[i].insns, sizeof(buf)) != 0) {
            gValidateDiag = [NSString stringWithFormat:@"anchor%lu-mismatch", (unsigned long)i];
            MotoBridgeLog([NSString stringWithFormat:@"probe validate FAIL anchor %lu",
                           (unsigned long)i]);
            return NULL; // 指令不匹配：保持关闭
        }
    }
    validated = 1;
    gValidateDiag = @"ok";
    MotoBridgeLog(@"probe validate OK (uuid+anchors)");
    return &entry;
}

// 方向码 → 协议 dir（1左/2直/3右/4掉头/0未知）；7=掉头已实机校准(2026-12-31)，其余推断待校准
static int MotoBridgeMapDir(int32_t type) {
    switch (type) {
        case 1: return 1;
        case 7: return 4; // 掉头(实测 dirRaw=7)
        case 2: return 3;
        case 3: case 4: case 5: case 6: case 8: return 2;
        default: return 0;
    }
}
// 状态码（1/11/30）→ 协议 status（0红/1绿/2黄），推断待实测
static int MotoBridgeMapStatus(int32_t raw) {
    switch (raw) {
        case 1: return 0;
        case 11: return 1;
        case 30: return 2;
        default: return -1;
    }
}

// 探针失败只记首次（按步号去重），避免 1Hz 刷爆日志。
static void MotoBridgeProbeFailOnce(int step, NSString *why) {
    static uint32_t loggedMask = 0;
    if (step >= 0 && step < 32 && !(loggedMask & (1u << step))) {
        loggedMask |= (1u << step);
        MotoBridgeLog([NSString stringWithFormat:@"probe step %d FAIL: %@", step, why]);
    }
}

// 安全拷贝一个向量（begin/end/cap 校验 + 大小上限 + mach_vm_read_overwrite 拷贝），
// 成功返回 malloc 缓冲（调用方 free），失败返回 NULL。禁止直接解引用向量内存。
static uint8_t *MotoBridgeSafeCopyVector(uint64_t begin, uint64_t end, uint64_t cap,
                                         size_t elemSize, size_t maxElems,
                                         size_t *outCount) {
    *outCount = 0;
    if (!begin || end < begin || cap < end) return NULL;
    uint64_t bytes = end - begin;
    uint64_t capBytes = cap - begin;
    if (bytes == 0 || bytes % elemSize != 0) return NULL;
    if (capBytes > (64ULL << 20)) return NULL; // cap 异常大(>64MB)视为野指针
    // v7: 超过上限时截断到前 maxElems 个，而不是整体失败（长路线灯表）。
    if (bytes / elemSize > maxElems) bytes = (uint64_t)maxElems * elemSize;
    uint8_t *buf = malloc((size_t)bytes);
    if (!buf) return NULL;
    if (!MotoBridgeSafeRead(begin, buf, (size_t)bytes)) { free(buf); return NULL; }
    *outCount = (size_t)(bytes / elemSize);
    return buf;
}

NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void) {
    @try {
        if (!MotoBridgeProbeValidate()) {
            gProbeDiag = [NSString stringWithFormat:@"validate-fail:%@", gValidateDiag];
            return nil;
        }
        intptr_t slide = MotoBridgeSlide();
        // 读取链逐级安全读：全局对象 → +0x2c0 子对象 → +0xc0 参数对象（+0x58 标志须非零）
        // 巡航未启动时这些指针可能未初始化，任何一级失败即返回，绝不解引用野指针。
        uint64_t obj = 0, sub = 0, arg = 0;
        BOOL objRead = MotoBridgeSafeReadPtr((uint64_t)(slide + kGlobalObjVA), &obj);
        if (!objRead || !MotoBridgePtrOK((void *)(uintptr_t)obj)) {
            // 原始值诊断：区分读失败(r0)/空指针(0x0，单例未创建)/野值
            gProbeDiag = [NSString stringWithFormat:
                @"fail-global-obj:0x%llx:r%d:sl0x%llx",
                obj, objRead ? 1 : 0, (uint64_t)slide];
            MotoBridgeProbeFailOnce(1, gProbeDiag);
            return nil;
        }
        BOOL subRead = MotoBridgeSafeReadPtr(obj + 0x2c0, &sub);
        if (!subRead || !MotoBridgePtrOK((void *)(uintptr_t)sub)) {
            gProbeDiag = [NSString stringWithFormat:
                @"fail-sub+0x2c0:0x%llx:r%d:obj0x%llx", sub, subRead ? 1 : 0, obj];
            MotoBridgeProbeFailOnce(2, gProbeDiag);
            return nil;
        }
        BOOL argRead = MotoBridgeSafeReadPtr(sub + 0xc0, &arg);
        if (!argRead || !MotoBridgePtrOK((void *)(uintptr_t)arg)) {
            gProbeDiag = [NSString stringWithFormat:
                @"fail-arg+0xc0:0x%llx:r%d:sub0x%llx", arg, argRead ? 1 : 0, sub];
            MotoBridgeProbeFailOnce(3, gProbeDiag);
            return nil;
        }
        uint8_t flag = 0;
        BOOL flagRead = MotoBridgeSafeRead(arg + 0x58, &flag, 1);
        if (!flagRead || flag == 0) {
            gProbeDiag = [NSString stringWithFormat:
                @"fail-flag%@:arg0x%llx", flagRead ? @"0" : @"-read", arg];
            MotoBridgeProbeFailOnce(4, @"arg flag +0x58");
            return nil;
        }
        uint64_t getterAddr = (uint64_t)(slide + kLightGetterVA);
        uint64_t dtorAddr = (uint64_t)(slide + kVectorDtorVA);
        if (!MotoBridgeAddrExecutable(getterAddr) || !MotoBridgeAddrExecutable(dtorAddr)) {
            gProbeDiag = @"fail-getter-not-exec";
            MotoBridgeProbeFailOnce(5, @"getter/dtor not executable");
            return nil;
        }

        // getter 是 C++ 方法：this=arg 在 x0，24B 向量 sret 在 x8。
        // v6 修正：旧写法把 &vec 放 x0、arg 放 x1，约定反了。
        // 用结构体返回值声明让编译器按 AAPCS 把 sret 放入 x8。
        typedef struct { uint64_t begin; uint64_t end; uint64_t cap; } MotoBridgeVec;
        typedef MotoBridgeVec (*GetterFn)(void *arg);
        MotoBridgeVec vec = ((GetterFn)(uintptr_t)getterAddr)((void *)(uintptr_t)arg);

        NSMutableArray *nodes = [NSMutableArray array];
        int64_t nowSec = (int64_t)[[NSDate date] timeIntervalSince1970];
        size_t count = 0;
        uint8_t *els = MotoBridgeSafeCopyVector(vec.begin, vec.end, vec.cap, 80, 256, &count);
        if (!els) {
            // 区分空向量（begin=0 或 end<=begin，巡航灯表未填充）与拷贝校验失败
            gProbeDiag = [NSString stringWithFormat:@"%@:b0x%llx:e0x%llx:c0x%llx",
                (!vec.begin || vec.end <= vec.begin) ? @"vec-empty" : @"vec-copy-fail",
                vec.begin, vec.end, vec.cap];
            MotoBridgeProbeFailOnce(6, @"outer vector copy");
        }
        long innerTotal = 0, stateTotal = 0, filtered = 0;
        int32_t firstRaw = 0; int64_t firstDt = 0; BOOL haveFirst = NO;
        for (size_t i = 0; els && i < count && nodes.count < 96; i++) {
            const uint8_t *el = els + i * 80;
            double lat, lng;
            memcpy(&lat, el + 0x10, 8);
            memcpy(&lng, el + 0x18, 8);
            int64_t linkID;
            memcpy(&linkID, el + 0x28, 8);
            uint64_t innerBegin, innerEnd, innerCap;
            memcpy(&innerBegin, el + 0x38, 8);
            memcpy(&innerEnd, el + 0x40, 8);
            memcpy(&innerCap, el + 0x48, 8);
            size_t innerCount = 0;
            uint8_t *inners = MotoBridgeSafeCopyVector(innerBegin, innerEnd, innerCap,
                                                       48, 16, &innerCount);
            if (!inners) continue;
            innerTotal += (long)innerCount;
            for (size_t j = 0; j < innerCount; j++) {
                const uint8_t *in = inners + j * 48;
                int32_t type;
                memcpy(&type, in, 4);
                uint64_t stBegin, stEnd, stCap;
                memcpy(&stBegin, in + 0x18, 8);
                memcpy(&stEnd, in + 0x20, 8);
                memcpy(&stCap, in + 0x28, 8);
                size_t stCount = 0;
                uint8_t *states = MotoBridgeSafeCopyVector(stBegin, stEnd, stCap,
                                                           32, 32, &stCount);
                if (!states) continue;
                stateTotal += (long)stCount;
                // v7: 每个内层(方向)只取「当前相位」(stime<=now<etime)，
                // 无当前相位则取最近的未来相位(phaseCur=NO)，不再把整张未来周期表当节点发。
                int bestK = -1; BOOL bestCur = NO; int64_t bestKey = INT64_MAX;
                for (size_t k = 0; k < stCount; k++) {
                    const uint8_t *st = states + k * 32;
                    int32_t rawStatus;
                    int64_t stime, etime;
                    memcpy(&rawStatus, st, 4);
                    memcpy(&stime, st + 8, 8);
                    memcpy(&etime, st + 0x10, 8);
                    int status = MotoBridgeMapStatus(rawStatus);
                    if (!haveFirst) { haveFirst = YES; firstRaw = rawStatus; firstDt = etime - nowSec; }
                    if (status < 0 || etime <= stime || etime - stime > 999) { filtered++; continue; }
                    if (etime <= nowSec) { filtered++; continue; }
                    BOOL cur = (stime <= nowSec);
                    if (cur) {
                        if (!bestCur || etime < bestKey) { bestK = (int)k; bestCur = YES; bestKey = etime; }
                    } else if (!bestCur && stime < bestKey) {
                        bestK = (int)k; bestKey = stime;
                    }
                }
                if (bestK >= 0) {
                    const uint8_t *st = states + (size_t)bestK * 32;
                    int32_t rawStatus; int64_t stime, etime;
                    memcpy(&rawStatus, st, 4);
                    memcpy(&stime, st + 8, 8);
                    memcpy(&etime, st + 0x10, 8);
                    int64_t countdown = etime - nowSec;
                    if (countdown > 0 && countdown <= 999) {
                        [nodes addObject:@{
                            @"linkID": @(linkID),
                            @"status": @(MotoBridgeMapStatus(rawStatus)),
                            @"statusRaw": @(rawStatus),
                            @"countdown": @(countdown),
                            @"phaseCur": @(bestCur),
                            @"dir": @(MotoBridgeMapDir(type)),
                            @"distance": @(-1),
                            @"stime": @(stime),
                            @"etime": @(etime),
                            @"lat": @(lat),
                            @"lng": @(lng),
                        }];
                    } else { filtered++; }
                }
                free(states);
            }
            free(inners);
        }
        free(els);
        // 向量析构（释放 getter 返回的容器）；空向量不调用，避免无谓风险。
        if (vec.begin) {
            typedef void (*DtorFn)(void *vec);
            ((DtorFn)(uintptr_t)dtorAddr)(&vec);
        }
        if (els) {
            gProbeDiag = [NSString stringWithFormat:
                @"ok e%lu i%ld s%ld n%lu f%ld raw%d dt%lld",
                (unsigned long)count, innerTotal, stateTotal,
                (unsigned long)nodes.count, filtered, firstRaw, (long long)firstDt];
        }
        static BOOL loggedFirstNodes = NO;
        if (nodes.count && !loggedFirstNodes) {
            loggedFirstNodes = YES;
            MotoBridgeLog([NSString stringWithFormat:@"probe first nodes=%lu",
                           (unsigned long)nodes.count]);
        }
        return nodes.count ? nodes : nil;
    } @catch (NSException *e) {
        gProbeDiag = [NSString stringWithFormat:@"exception:%@", e.reason ?: @"?"];
        MotoBridgeLog([NSString stringWithFormat:@"probe exception: %@", e.reason]);
        return nil;
    }
}

// MARK: - 入口

__attribute__((constructor))
static void MotoBridgeInit(void) {
    gInitUptime = NSProcessInfo.processInfo.systemUptime;
    MotoBridgeScheduleRegister(); // v5: constructor 直接排程，不等通知
    dispatch_async(dispatch_get_main_queue(), ^{
      @try {
        MotoBridgeLog(@"bridge init");
        dispatch_async(MotoBridgeQ(), ^{ (void)MotoBridgeProbeValidate(); });
        // 注册延迟到启动完成之后（见 MotoBridgeRegisterHorusDelegate 注释：
        // constructor 期过早注册曾空指针闪退）。constructor 时 App 尚未
        // DidFinishLaunching，先挂通知；若已启动完成则直接排程。
        // 通知仅作额外触发（防重复链在 ScheduleRegister 内）；主排程已在
        // constructor 直接启动，不再依赖通知是否已错过。
        [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidFinishLaunchingNotification
                        object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            MotoBridgeScheduleRegister();
        }];

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:@"CARPLAY_NOTIFICATION_ENTER_CRUISE"
                        object:nil queue:nil
                    usingBlock:^(NSNotification *n) {
            MotoBridgeSharedState().cruise = YES;
            MotoBridgeSharedState().cruiseSrc = @"carplay-enter";
            MotoBridgeLog(@"cruise -> YES (carplay notif)");
            MotoBridgeEmitAuto(@"cruise_state");
        }];
        [nc addObserverForName:@"CARPLAY_NOTIFICATION_EXIT_CRUISE"
                        object:nil queue:nil
                    usingBlock:^(NSNotification *n) {
            MotoBridgeSharedState().cruise = NO;
            MotoBridgeSharedState().cruiseSrc = @"carplay-exit";
            MotoBridgeLog(@"cruise -> NO (carplay notif)");
            MotoBridgeEmitAuto(@"cruise_state"); // 带 clearLights
        }];

        // 1Hz 心跳：让 MotoNav 诊断页能确认桥接在线；探针启用后同频发灯表。
        static dispatch_source_t timer;
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       MotoBridgeQ());
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                                  NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{
            // 非巡航只发 keepalive，绝不读探针（旧版此处无条件读探针，
            // 巡航未启动时读取链野指针导致启动约 1 秒闪退）。
            NSArray<NSDictionary *> *nodes = MotoBridgeProbeGated();
            MotoBridgeEmit(nodes.count ? @"cruise_navi_event" : @"keepalive", nodes);
        });
        dispatch_resume(timer);
      } @catch (NSException *e) {
        MotoBridgeLog([NSString stringWithFormat:@"init exception: %@", e.reason]);
      }
    });
}
