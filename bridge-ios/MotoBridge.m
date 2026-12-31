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

// MARK: - 探针框架（默认关闭，见 MotoBridgeProbe.h）

const MotoBridgeProbeEntry *MotoBridgeProbeValidate(void) {
    // 主镜像（高德主程序）UUID
    const struct mach_header_64 *header =
        (const struct mach_header_64 *)_dyld_get_image_header(0);
    if (!header || header->magic != MH_MAGIC_64) return NULL;
    NSString *uuid = nil;
    const uint8_t *cmds = (const uint8_t *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        const struct load_command *lc = (const struct load_command *)cmds;
        if (lc->cmd == LC_UUID) {
            const uint8_t *u = cmds + sizeof(struct load_command);
            uuid = [[NSUUID alloc] initWithUUIDBytes:u].UUIDString.lowercaseString;
            break;
        }
        cmds += lc->cmdsize;
    }
    if (!uuid) return NULL;
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    for (NSUInteger i = 0; kMotoBridgeProbes[i].imageUUID; i++) {
        const MotoBridgeProbeEntry *e = &kMotoBridgeProbes[i];
        if (!e->enabled) continue;
        if (![uuid isEqualToString:@(e->imageUUID)]) continue;
        const uint32_t *anchor =
            (const uint32_t *)((uintptr_t)header + e->anchorOffset);
        (void)slide; // header 已是加载后地址，偏移相对基址
        if (*anchor != e->anchorInsn) continue; // 指令不匹配：保持关闭
        return e;
    }
    return NULL;
}

NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void) {
    // 尚无已定位版本：恒返回 nil。定位 lightStates 布局后在此读取容器，
    // 按规格组 [{linkID,status,countdown,dir,distance,stime,etime}]。
    if (!MotoBridgeProbeValidate()) return nil;
    return nil;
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
