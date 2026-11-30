#pragma once
// 鐗堟湰銆佽瘖鏂€夐」鍙婅矾鍙ｇ伅鐘舵€侊紝淇濇寔鍘熷厛浣嶄簬 Arduino.h 涔嬪墠鐨勯『搴忋€?#define FW_VERSION "v7.12.10-ui.2-zelda40.9-musicA.170"
// musicA.69: Infograph MotoNav BASE + grey hand outline + top battery (FO-215)
#include "../../TrafficLightLab.h"
TrafficLightLab trafficLightLab;
TrafficLightFrame trafficLightFrame;
uint32_t trafficLightPreviewUntil=0;
#define FPS_SELFTEST 0
#define FPS_SERIAL_DIAGNOSTICS 1

// 璋冭瘯鏃舵兂鍦ㄤ覆鍙ｇ洃瑙嗗櫒閲岀湅鍒版瘡鏉℃敹鍒扮殑鏂囧瓧鎸囦护锛屾妸 0 鏀规垚 1
#define DEBUG_SERIAL 0

// 瀵艰埅涓秴杩囪繖涔堜箙娌℃敹鍒颁换浣曟秷鎭紙鍚績璺筹級锛屽氨鎻愮ず鏁版嵁涓柇
#define STALE_MS 6000

// 涓夐樁娈电殑鍒嗙晫璺濈锛堢背锛夛紝鍙寜闇€瑕佽皟鏁?#define STAGE_FAR_M  500   // 瓒呰繃杩欎釜璺濈锛氳繙澶勯鍛婄敾闈?#define STAGE_NEAR_M 100   // 灏忎簬绛変簬杩欎釜璺濈锛氭鑹茶绀?