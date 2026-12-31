// MotoBridgeProbe.h — 巡航信号灯内存探针（高德 17.00.2 已定位）
//
// 定位过程（2026-12-31，只读分析）：David 提供桥接版高德整包，提取主程序
// AMapiPhone（17.00.2，UUID eacc4237-382f-3f0e-a904-017b4de2055a）。
// 第三方桥接库的 UUID+指令校验逻辑给出 4 个锚点偏移，在主程序上逐一
// 核对指令一致；读取链与结构布局由其读取函数的字段访问反推。本实现为
// 自有代码，不复制第三方代码。
//
// 读取链：全局对象(0x100a249528) → +0x2c0 → +0xc0 参数(+0x58 标志非零)
//   → getter(0x100f6f00c, sret 向量, 元素 80B)
//   元素: +0x10 lat(double) +0x18 lng(double) +0x28 linkID
//         +0x38/+0x40 内层向量(元素 48B: +0 type, +0x18/+0x20 状态向量)
//         状态元素 32B: +0 statusRaw(1/11/30) +8 stime +0x10 etime
//   → 析构(0x100637aa4) 释放向量
// 锚点: 0x10132e284 / 0x10132f7f8 / 0x100f6f00c / 0x100637aa4
// 状态码与方向码映射为推断，待实测校准（statusRaw 原样透传）。
// 高德升级后 UUID/锚点不匹配时探针自动关闭，其余桥接功能不受影响。

#import <Foundation/Foundation.h>

typedef struct {
    const char *amapVersion;
    const char *imageUUID;
    uint64_t anchorOffset;
    uint32_t anchorInsn;
    uint64_t lightStatesOffset;
    BOOL enabled;
} MotoBridgeProbeEntry;

// 校验主程序 UUID 与全部锚点指令；通过返回条目，否则 NULL（探针关闭）。
const MotoBridgeProbeEntry *MotoBridgeProbeValidate(void);

// 全路线灯表：
//   [{linkID, status(0红1绿2黄), statusRaw, countdown(秒),
//     dir(1左2直3右0未知), distance(-1未知), stime, etime, lat, lng}]
// 未启用/无数据返回 nil。
NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void);
