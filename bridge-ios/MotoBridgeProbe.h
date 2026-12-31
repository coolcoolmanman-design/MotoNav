// MotoBridgeProbe.h — 巡航信号灯内存探针框架（默认关闭）
//
// 背景：巡航读秒不在 Horus 导航事件里，第三方桥接靠版本锁定的内存探针读
// 高德内部 lightStates 结构（元素含 stime/etime/linkID），启用前校验主程序
// UUID 与目标指令。探针偏移只能从对应版本的高德主可执行文件逆向定位，
// 本仓库没有该二进制，因此这里只有框架、没有偏移表——不要凭猜测填偏移。
//
// 拿到高德主可执行文件（Payload/高德.app/高德，可分卷）后：
//   1. 在二进制中定位 lightStates 容器与 stime/etime/linkID 字段布局；
//   2. 选一条稳定指令作锚点，记录其文件偏移与期望机器码；
//   3. 把 {UUID, 锚点偏移, 期望指令, 容器偏移...} 填入下方表并置 enabled=YES；
//   4. 真机验证 pts 数量与倒计时与高德界面一致后再发布。
// 校验不通过（UUID/指令不匹配）时探针保持关闭，桥接其余功能不受影响。

#import <Foundation/Foundation.h>

typedef struct {
    const char *amapVersion;   // 适用的高德版本，如 "17.x"
    const char *imageUUID;     // 高德主程序 LC_UUID（小写带连字符）
    uint64_t anchorOffset;     // 锚点指令相对主程序基址的偏移
    uint32_t anchorInsn;       // 锚点期望机器码
    uint64_t lightStatesOffset;// lightStates 容器相对基址的偏移（待定位）
    BOOL enabled;              // 定位并真机验证前保持 NO
} MotoBridgeProbeEntry;

// 空表：尚无任何已定位版本。填表前探针恒为关闭。
static const MotoBridgeProbeEntry kMotoBridgeProbes[] = {
    { NULL, NULL, 0, 0, 0, NO },
};

// 校验当前进程主程序 UUID 与锚点指令；全部通过才返回对应条目，否则 NULL。
// 实现见 MotoBridge.m（dyld 枚举主镜像 + 读 LC_UUID + 比对锚点指令）。
const MotoBridgeProbeEntry *MotoBridgeProbeValidate(void);

// 探针启用后由实现层填充全路线灯表：
//   [{linkID, status(0红1绿2黄), countdown(秒), dir(1左2直3右0未知),
//     distance(米,-1未知), stime, etime}]
// 未启用/无数据返回 nil。
NSArray<NSDictionary *> *MotoBridgeProbeLightNodes(void);
