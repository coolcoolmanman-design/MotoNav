// MotoBridge.m — 自研高德桥接库（干净重写）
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
#import "MotoBridgeProbe.h"

static const uint16_t kMotoBridgeUdpPort = 19876;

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
@end
@implementation MotoBridgeState
@end

static MotoBridgeState *MotoBridgeSharedState(void) {
    static MotoBridgeState *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MotoBridgeState new]; s.speedKmh = -1; });
    return s;
}

// 组包并发送。lightsData 取灯表中距离最近（或第一个）灯，兼容 60073。
static void MotoBridgeEmit(NSString *type) {
    MotoBridgeState *st = MotoBridgeSharedState();
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"schema"] = @"MotoBridge-1";
    payload[@"source"] = @"motonav-bridge";
    payload[@"type"] = type ?: @"cruise_navi_event";
    payload[@"cruise"] = @(st.cruise);
    if (st.speedKmh >= 0) payload[@"speedKmh"] = @(st.speedKmh);

    NSArray<NSDictionary *> *nodes = MotoBridgeProbeLightNodes();
    if (nodes.count) {
        payload[@"lightNodes"] = nodes;
        NSDictionary *nearest = nil;
        NSInteger best = NSIntegerMax;
        for (NSDictionary *n in nodes) {
            NSInteger d = [n[@"distance"] integerValue];
            if (d >= 0 && d < best) { best = d; nearest = n; }
        }
        NSDictionary *cur = nearest ?: nodes.firstObject;
        NSMutableDictionary *light = [NSMutableDictionary dictionary];
        light[@"status"] = cur[@"status"] ?: @0;
        light[@"countdown"] = cur[@"countdown"] ?: @0;
        light[@"dir"] = cur[@"dir"] ?: @0;
        if (cur[@"distance"]) light[@"distance"] = cur[@"distance"];
        payload[@"lightsData"] = @[light];
    }
    // 仅退出巡航事件清灯；keepalive 不带 clearLights，避免接收端反复清屏。
    if (!st.cruise && [type isEqualToString:@"cruise_state"]) payload[@"clearLights"] = @YES;
    MotoBridgeSendJSON(payload);
}

// MARK: - 事件字段提取（容错：事件可能是 JSON 串 / 字典 / 带属性的对象）

static NSDictionary *MotoBridgeDictFromEvent(id event) {
    if ([event isKindOfClass:[NSDictionary class]]) return event;
    if ([event isKindOfClass:[NSString class]] || [event isKindOfClass:[NSData class]]) {
        NSData *d = [event isKindOfClass:[NSData class]]
            ? event : [(NSString *)event dataUsingEncoding:NSUTF8StringEncoding];
        id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
        return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
    }
    // 对象型事件：按规格字段名 KVC 提取，取不到的跳过。
    NSMutableDictionary *dict = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"eventType", @"type", @"sceneCode", @"sceneId",
                            @"data", @"speed", @"naviState", @"isOnline",
                            @"routeRemainDist", @"laneCount", @"backLane"]) {
        @try {
            id v = [event valueForKey:key];
            if (v && v != [NSNull null]) dict[key] = v;
        } @catch (NSException *e) {}
    }
    return dict.count ? dict : nil;
}

static void MotoBridgeHandleEventDict(NSDictionary *dict) {
    if (!dict) return;
    NSDictionary *data = [dict[@"data"] isKindOfClass:[NSDictionary class]]
        ? dict[@"data"] : dict;
    MotoBridgeState *st = MotoBridgeSharedState();

    id active = data[@"active"] ?: data[@"isInCruise"] ?: dict[@"active"];
    if ([active respondsToSelector:@selector(boolValue)])
        st.cruise = [active boolValue];
    id speed = data[@"speed"] ?: data[@"currentSpeed"];
    if ([speed respondsToSelector:@selector(doubleValue)])
        st.speedKmh = [speed doubleValue];

    NSString *type = dict[@"type"] ?: dict[@"eventType"];
    if ([type isEqualToString:@"cruise_state"]) {
        MotoBridgeEmit(@"cruise_state");
    } else {
        // 导航事件本身即表明处于导航/巡航中（除非 active 明确为假）。
        if (!active) st.cruise = YES;
        MotoBridgeEmit(@"cruise_navi_event");
    }
}

// MARK: - Horus 事件代理

@interface MotoBridgeDelegate : NSObject
- (void)onNaviSerialEvent:(id)event;
- (void)onNaviNonSerialEvent:(id)event;
@end

@implementation MotoBridgeDelegate
- (void)onNaviSerialEvent:(id)event {
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
}
- (void)onNaviNonSerialEvent:(id)event {
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
}
@end

static void MotoBridgeRegisterHorusDelegate(void) {
    Class mgrClass = objc_getClass("HorusNaviManager");
    if (!mgrClass) return;
    id mgr = nil;
    if ([mgrClass respondsToSelector:@selector(sharedInstance)])
        mgr = [mgrClass performSelector:@selector(sharedInstance)];
    if (![mgr respondsToSelector:@selector(addEventDelegate:)]) return;

    static MotoBridgeDelegate *delegate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        delegate = [MotoBridgeDelegate new];
        // 若高德侧以协议校验代理，补挂 HorusNaviEventDelegate 协议。
        Protocol *proto = objc_getProtocol("HorusNaviEventDelegate");
        if (proto) class_addProtocol([MotoBridgeDelegate class], proto);
    });
    [mgr performSelector:@selector(addEventDelegate:) withObject:delegate];
}

// MARK: - 巡航 JSON Hook（WCPCruiseWrapper / WCPCruiseBaseModel）

static void MotoBridgeSwizzle(Class cls, SEL sel, IMP replacement, IMP *original) {
    if (!cls) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    *original = method_getImplementation(m);
    method_setImplementation(m, replacement);
}

static IMP gOrigCruiseEvent = NULL;
static void MotoBridgeCruiseEvent(id self, SEL _cmd, id event) {
    MotoBridgeHandleEventDict(MotoBridgeDictFromEvent(event));
    if (gOrigCruiseEvent)
        ((void (*)(id, SEL, id))gOrigCruiseEvent)(self, _cmd, event);
}

static IMP gOrigCruiseJSON = NULL;
static void MotoBridgeCruiseJSON(id self, SEL _cmd, id json) {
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
static const uint64_t kGlobalObjVA = 0x100a249528ULL;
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
    if (!header || header->magic != MH_MAGIC_64) return NULL;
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
    if (![uuid isEqualToString:@(kMotoBridgeAMapUUID)]) return NULL;
    intptr_t slide = MotoBridgeSlide();
    for (NSUInteger i = 0; i < sizeof(kMotoBridgeAnchors) / sizeof(kMotoBridgeAnchors[0]); i++) {
        const uint32_t *p = (const uint32_t *)(uintptr_t)(slide + kMotoBridgeAnchors[i].preferredVA);
        if (memcmp(p, kMotoBridgeAnchors[i].insns, sizeof(kMotoBridgeAnchors[i].insns)) != 0)
            return NULL; // 指令不匹配：保持关闭
    }
    validated = 1;
    return &entry;
}

// 方向码（内层 type 1..6,8）→ 协议 dir（1左/2直/3右/0未知），推断待实测
static int MotoBridgeMapDir(int32_t type) {
    switch (type) {
        case 1: case 7: return 1;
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

NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void) {
    if (!MotoBridgeProbeValidate()) return nil;
    intptr_t slide = MotoBridgeSlide();
    // 读取链：全局对象 → +0x2c0 子对象 → +0xc0 参数对象（+0x58 标志须非零）
    void *obj = *(void **)(uintptr_t)(slide + kGlobalObjVA);
    if (!MotoBridgePtrOK(obj)) return nil;
    void *sub = *(void **)((uint8_t *)obj + 0x2c0);
    if (!MotoBridgePtrOK(sub)) return nil;
    void *arg = *(void **)((uint8_t *)sub + 0xc0);
    if (!MotoBridgePtrOK(arg)) return nil;
    if (*(uint8_t *)((uint8_t *)arg + 0x58) == 0) return nil;

    // getter 以 sret 返回向量 {begin,end,cap}，元素 80 字节
    struct { void *begin; void *end; void *cap; } vec = {0};
    typedef void (*GetterFn)(void *sret, void *arg);
    ((GetterFn)(uintptr_t)(slide + kLightGetterVA))(&vec, arg);
    NSMutableArray *nodes = [NSMutableArray array];
    int64_t nowSec = (int64_t)[[NSDate date] timeIntervalSince1970];
    if (MotoBridgePtrOK(vec.begin) && (uint8_t *)vec.end > (uint8_t *)vec.begin) {
        size_t bytes = (size_t)((uint8_t *)vec.end - (uint8_t *)vec.begin);
        if (bytes % 80 == 0 && bytes / 80 <= 64) {
            for (size_t i = 0; i < bytes / 80 && nodes.count < 32; i++) {
                const uint8_t *el = (const uint8_t *)vec.begin + i * 80;
                double lat, lng;
                memcpy(&lat, el + 0x10, 8);
                memcpy(&lng, el + 0x18, 8);
                int64_t linkID;
                memcpy(&linkID, el + 0x28, 8);
                const uint8_t *innerBegin, *innerEnd;
                memcpy(&innerBegin, el + 0x38, 8);
                memcpy(&innerEnd, el + 0x40, 8);
                if (!MotoBridgePtrOK(innerBegin) || innerEnd <= innerBegin) continue;
                size_t innerBytes = (size_t)(innerEnd - innerBegin);
                if (innerBytes % 48 != 0 || innerBytes / 48 > 16) continue;
                for (size_t j = 0; j < innerBytes / 48; j++) {
                    const uint8_t *in = innerBegin + j * 48;
                    int32_t type;
                    memcpy(&type, in, 4);
                    const uint8_t *stBegin, *stEnd;
                    memcpy(&stBegin, in + 0x18, 8);
                    memcpy(&stEnd, in + 0x20, 8);
                    if (!MotoBridgePtrOK(stBegin) || stEnd <= stBegin) continue;
                    size_t stBytes = (size_t)(stEnd - stBegin);
                    if (stBytes % 32 != 0 || stBytes / 32 > 32) continue;
                    for (size_t k = 0; k < stBytes / 32; k++) {
                        const uint8_t *st = stBegin + k * 32;
                        int32_t rawStatus;
                        int64_t stime, etime;
                        memcpy(&rawStatus, st, 4);
                        memcpy(&stime, st + 8, 8);
                        memcpy(&etime, st + 0x10, 8);
                        int status = MotoBridgeMapStatus(rawStatus);
                        if (status < 0 || etime <= stime || etime - stime > 999) continue;
                        int64_t countdown = etime - nowSec;
                        if (countdown <= 0 || countdown > 999) continue;
                        [nodes addObject:@{
                            @"linkID": @(linkID),
                            @"status": @(status),
                            @"statusRaw": @(rawStatus),
                            @"countdown": @(countdown),
                            @"dir": @(MotoBridgeMapDir(type)),
                            @"distance": @(-1),
                            @"stime": @(stime),
                            @"etime": @(etime),
                            @"lat": @(lat),
                            @"lng": @(lng),
                        }];
                    }
                }
            }
        }
    }
    // 向量析构（释放 getter 返回的容器）
    typedef void (*DtorFn)(void *vec);
    ((DtorFn)(uintptr_t)(slide + kVectorDtorVA))(&vec);
    return nodes.count ? nodes : nil;
}

// MARK: - 入口

__attribute__((constructor))
static void MotoBridgeInit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        MotoBridgeRegisterHorusDelegate();
        MotoBridgeSwizzle(objc_getClass("WCPCruiseWrapper"),
                          @selector(onNaviEvent:),
                          (IMP)MotoBridgeCruiseEvent, &gOrigCruiseEvent);
        MotoBridgeSwizzle(objc_getClass("WCPCruiseBaseModel"),
                          @selector(onNaviEventWithJsonString:),
                          (IMP)MotoBridgeCruiseJSON, &gOrigCruiseJSON);

        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserverForName:@"CARPLAY_NOTIFICATION_ENTER_CRUISE"
                        object:nil queue:nil
                    usingBlock:^(NSNotification *n) {
            MotoBridgeSharedState().cruise = YES;
            MotoBridgeEmit(@"cruise_state");
        }];
        [nc addObserverForName:@"CARPLAY_NOTIFICATION_EXIT_CRUISE"
                        object:nil queue:nil
                    usingBlock:^(NSNotification *n) {
            MotoBridgeSharedState().cruise = NO;
            MotoBridgeEmit(@"cruise_state"); // 带 clearLights
        }];

        // 1Hz 心跳：让 MotoNav 诊断页能确认桥接在线；探针启用后同频发灯表。
        static dispatch_source_t timer;
        timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                       dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                                  NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(timer, ^{
            MotoBridgeEmit(MotoBridgeProbeLightNodes().count
                               ? @"cruise_navi_event" : @"keepalive");
        });
        dispatch_resume(timer);
    });
}
