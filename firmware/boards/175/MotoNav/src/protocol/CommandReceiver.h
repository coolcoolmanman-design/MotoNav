#pragma once
// 导航状态重置、文字命令和总消息入口。由 MotoNav.ino 按依赖顺序包含，仅编译一次。
#include <time.h>
#include <string.h>
void resetNavState() {
  cancelPendingRaster();
  // 审核 #7：断连/导航结束清 M04 与栅格有效标志，防重连后画上一趟导航的旧地图；
  // 路口图同理清掉，防下一趟导航开头闪出上个路口的图。
  mfcCur.have = false; mfcOld.have = false; mfcBg = false;
  rasterValid = false; rasterBackValid = false; rasterViceValid = false;
  bld3dClear();
  crossOn = false; crossPrevOn = false;
  trafficLightFrame.clear();trafficLightLab.clear();
  if (idlePowerOffNavigationActive(true, inNav, cruiseOn, navDir == "A"))
    idlePowerOffReset(&idlePowerOffTimer, millis());
  inNav = false;
  mapZoomGesture = false; mapZoomManual = false; mapZoomAutoFlash = false; mapZoomHudUntil = 0;
  // ui.5：方向 / 距离 / 行程信息一起清。原来只清 inNav，任何一次 navDirty 重绘
  // 都会把上一趟的 "A,0"（剩余 0）重新画回导航页。navDir 清空后新导航首帧
  // 不再触发 progReset()，这里补一次，避免进度条延续上一趟。
  progReset();
  navDir = ""; navDist = 0; navAngle = NAN;
  tripRemainM = 0; tripEta = 0; tripLights = 0;
  navDirty = false;
  tripOn = false; lightDist = -1;                       // v3.1
  mapCamN = 0;                                          // v3.5
  ghostN = 0;                                           // v4.4
  cruiseOn = false;                                     // v4.8
  trafN = 0; rerouteAt = 0; fasterAt = 0; gpsWeak = false;   // v5.0
  speedKmh = -1;
  hasCam = false;
  laneN = 0;
  ringActive = false; ringDir = "";
  for (int i = 0; i < 3; i++) { imgs[i].showW = 0; imgs[i].showH = 0; imgs[i].recvId = -1; }   // v5.3 天气栏 3、4 留着
}

int hexVal(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return 0xF;
}

// 处理文字类消息
void handleText(const String &m) {
  if (m.startsWith("#CYC,")) { cycHandleCycCmd(m); return; }        // musicA.232 自行车健身码表遥测
  if (m.startsWith("#HLT,")) { cycHandleHltCmd(m); return; }        // musicA.232 Watch 心率/热量/功率
  if (m.startsWith("#CYC_PG,")) { cycHandlePageCmd(m); return; }    // musicA.232 远程切换圆屏骑行页
  if (m.startsWith("#WF,")) { wfHandleCmd(m); return; }             // musicA.238 12+1 款暗夜表盘双向配置
  if (m.startsWith("#TODAY,")) { wfHandleTodayCmd(m); return; }     // musicA.238 今日骑行三环/指南针/日出日落
  if (m.startsWith("#CAL,")) { wfHandleCalCmd(m); return; }         // musicA.241 今日系统日程同步
  if (m.startsWith("#BEE,")) { beelineHandleCmd(m); return; }       // musicA.242 Beeline 极简导航两档切换(0纯净/1轻增强)
  if (m == "#mfc,0") {
    // musicA.221：iOS 切后台不再清帧——保留缓存 M04 继续画建筑（年龄放宽 600s、驶出帧范围停用，
    // 见 mfcUsableAt），帧外由后台 2D 底图接续；断连/导航结束 resetNavState 仍清帧防串趟。
    mfcBg = true;
    navDirty = true;
    return;
  }
  if (m == "#mfc,1") { mfcBg = false; navDirty = true; return; }   // musicA.221：回前台（新帧到达也会自动清 bg）
  if (m == "#mfc,2") { mfcCur.have = false; mfcOld.have = false; mfcBg = false; navDirty = true; return; }   // musicA.235：强制清空 M04（海外样式 16/17 改走 2D+B3D1，防止残留国内 M04 帧遮挡/抢占底图）
  if(m.startsWith("#TLA,")) {
    const int previous=trafficLightFrame.key;
    const bool accepted=trafficLightFrame.receive(m.c_str(),millis());
    if(!accepted || !trafficLightFrame.valid(millis()) || previous!=trafficLightFrame.key)trafficLightLab.clear();
    return;
  }
  if(m=="#TLP,1") {
    trafficLightPreviewUntil=millis()+5000;
    Serial.println("TL LAYOUT PREVIEW placeholders-only duration=5000");
    return;
  }
  if (m.startsWith("#TLD,")) {
    trafficLightLab.receiveDistance(m.c_str(), millis());
    return;
  }
  if (m.startsWith("#TL,") || m.startsWith("#TLS,")) {
#if FPS_SERIAL_DIAGNOSTICS
    Serial.printf("TL WIRE at=%lu %s\n",millis(),m.c_str());
#endif
    bool accepted=trafficLightLab.receive(m.c_str(), millis());
#if FPS_SERIAL_DIAGNOSTICS
    Serial.printf("TL JUNCTION RX accepted=%d source=%d count=%u left=%d straight=%d right=%d other=%d\n",
      accepted,trafficLightLab.source,trafficLightLab.count(millis()),trafficLightLab.phases[0].valid(millis()),
      trafficLightLab.phases[1].valid(millis()),trafficLightLab.phases[2].valid(millis()),trafficLightLab.phases[3].valid(millis()));
#endif
    return;
  }
  if (m.startsWith("#LY,")) {
    unsigned long gen = 0; unsigned title = 0, artist = 0;
    if (sscanf(m.c_str(), "#LY,%lu,%u,%u", &gen, &title, &artist) == 3 && gen == appleMedia.generation &&
        title == appleMedia.values[0].revision && artist == appleMedia.values[1].revision) {
      lyricImageGeneration = gen; lyricImageTitleRevision = title; lyricImageArtistRevision = artist;
    } else { lyricImageGeneration = 0; clearLyricSlots(); }
    return;
  }
  if (m == "#ML,0" || m == "#ML,1") {
    bool wasEnabled = musicLyrics;
    musicLyrics = m == "#ML,1";
    if (!musicLyrics) {
      lyricImageGeneration = 0; clearLyricSlots();
      // Older companion renderers may have put lyrics in the artist bitmap.
      // Ask for a fresh title/artist once per connection or on an actual OFF transition.
      static uint32_t refreshedEpoch = 0xffffffff;
      if (wasEnabled || refreshedEpoch != mediaConnectionEpoch) {
        refreshedEpoch = mediaConnectionEpoch;
        imgs[6].showW = 0; imgs[6].showH = 0; imgs[6].recvId = -1; pendingEvt = "T,M,Q";
      }
    }
    pendingLyricsStatus = String("ML,") + (musicLyrics ? 1 : 0);
    Serial.printf("LYRICS %d\n", musicLyrics);
    musicDirty = true; return;
  }
  if (m == "#HM,0" || m == "#HM,1") {
    bool enabled = m == "#HM,1";
    if (enabled != hidMusicMode) {
      hidMusicMode = enabled; hidPulses.cancelQueued();
      Preferences pr; pr.begin("motonav", false); pr.putBool("mediahid", enabled); pr.end();
    }
    if (!hidMusicMode) { musicLyrics = false; clearLyricSlots(); }
    musicAck = 0; musicAckUntil = 0; musicDirty = true;
    pendingHidStatus = String("HID,") + (hidMusicMode ? 1 : 0) + "," + (hidMediaReady() ? 1 : 0);
    return;
  }
  // A dedicated command: no navigation state or screen invalidation.
  if (m.startsWith("#BOOT,")) {
    int id = BootAnimation::parse(m.c_str() + 6);
    if (id < 0) return;
    bool saved = true;
    if (id != bootBrand) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) {
        saved = pr.putInt("bootbrand", id) == sizeof(int32_t);
        pr.end();
      }
      if (saved) bootBrand = id;
    }
    pendingBootAck = "BOOT," + String(saved ? bootBrand : -1);
    return;
  }
  // musicA.19：表盘选择功能下线——#FACE 仍回 ACK 兼容旧 App，但恒定默认表盘（透明黑背景）。
  if (m.startsWith("#FACE,")) {
    pendingFaceAck = "FACE,0";
    return;
  }
  // 二期C 组件槽配置（musicA.8）：#FC,<时间色>,<电量色>,<连接态色>,<气压色>,<槽掩码>
  // 颜色 RGB565 十进制（0 = 自动默认）；掩码 bit0时间 bit1电量 bit2连接态 bit3气压。存 NVS，回 echo ACK。
  if (m.startsWith("#FC,")) {
    int tc = 0, bc = 0, cc = 0, pc = 0, mk = 0;
    if (sscanf(m.c_str(), "#FC,%d,%d,%d,%d,%d", &tc, &bc, &cc, &pc, &mk) != 5) return;
    tc = constrain(tc, 0, 65535); bc = constrain(bc, 0, 65535);
    cc = constrain(cc, 0, 65535); pc = constrain(pc, 0, 65535);
    mk &= 0x0F;
    bool saved = true;
    if (tc != slotTimeColor || bc != slotBattColor || cc != slotConnColor ||
        pc != slotTpmsColor || mk != slotMask) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) {
        saved = pr.putUShort("fc_tc", (uint16_t)tc) == 2
             && pr.putUShort("fc_bc", (uint16_t)bc) == 2
             && pr.putUShort("fc_cc", (uint16_t)cc) == 2
             && pr.putUShort("fc_pc", (uint16_t)pc) == 2
             && pr.putUChar("fc_mk", (uint8_t)mk) == 1;
        pr.end();
      }
      if (saved) {
        slotTimeColor = tc; slotBattColor = bc; slotConnColor = cc; slotTpmsColor = pc;
        slotMask = mk;
        faceDirty = true;       // 秒切：待机页整页重绘，槽颜色/显隐即刻生效
      }
    }
    pendingFaceCfgAck = "FC," + String(saved ? tc : -1) + "," + String(saved ? bc : -1) +
                       "," + String(saved ? cc : -1) + "," + String(saved ? pc : -1) +
                       "," + String(saved ? mk : -1);
    return;
  }
  // musicA.17 六槽表盘配置：#FC2,<时间色>,<电量色>,<连接态色>,<槽掩码>,<左上功能>,<右上功能>,<下方功能>,<左上色>,<右上色>,<下方色>,<载具色>
  // 掩码 bit0时间 bit1电量 bit2连接态 bit3中央；musicA.40 起 bit1 不再强制。功能 0速度 1G值 2胎压 3天气 4隐藏。
  // 全部存 NVS，回 echo ACK（首字段 tc，-1 = 保存失败）。
  if (m.startsWith("#FC2,")) {
    int tc=0,bc=0,cc=0,mk=0,f0=0,f1=0,f2=0,c0=0,c1=0,c2=0,cv=0;
    if (sscanf(m.c_str(), "#FC2,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d,%d",
               &tc,&bc,&cc,&mk,&f0,&f1,&f2,&c0,&c1,&c2,&cv) != 11) return;
    tc=constrain(tc,0,65535); bc=constrain(bc,0,65535); cc=constrain(cc,0,65535);
    f0=constrain(f0,0,4); f1=constrain(f1,0,4); f2=constrain(f2,0,4);
    c0=constrain(c0,0,65535); c1=constrain(c1,0,65535); c2=constrain(c2,0,65535);
    cv=constrain(cv,0,65535);
    mk = mk & 0x0F;                                          // musicA.40：四位均可由 App 控制
    bool saved = true;
    if (tc != slotTimeColor || bc != slotBattColor || cc != slotConnColor || mk != slotMask ||
        f0 != faceSlotFunc[0] || f1 != faceSlotFunc[1] || f2 != faceSlotFunc[2] ||
        c0 != slotTLColor || c1 != slotTRColor || c2 != slotBTColor || cv != slotVehColor) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) {
        saved = pr.putUShort("fc_tc", (uint16_t)tc) == 2
             && pr.putUShort("fc_bc", (uint16_t)bc) == 2
             && pr.putUShort("fc_cc", (uint16_t)cc) == 2
             && pr.putUChar("fc2_mk", (uint8_t)mk) == 1
             && pr.putUChar("fc2_f0", (uint8_t)f0) == 1
             && pr.putUChar("fc2_f1", (uint8_t)f1) == 1
             && pr.putUChar("fc2_f2", (uint8_t)f2) == 1
             && pr.putUShort("fc2_c0", (uint16_t)c0) == 2
             && pr.putUShort("fc2_c1", (uint16_t)c1) == 2
             && pr.putUShort("fc2_c2", (uint16_t)c2) == 2
             && pr.putUShort("fc2_cv", (uint16_t)cv) == 2;
        pr.end();
      }
      if (saved) {
        slotTimeColor = tc; slotBattColor = bc; slotConnColor = cc;
        faceSlotFunc[0] = f0; faceSlotFunc[1] = f1; faceSlotFunc[2] = f2;
        slotTLColor = c0; slotTRColor = c1; slotBTColor = c2; slotVehColor = cv;
        slotMask = mk;
        faceDirty = true;
      }
    }
    pendingFaceCfgAck = "FC2," + String(saved ? tc : -1) + "," + String(saved ? bc : -1) +
                        "," + String(saved ? cc : -1) + "," + String(saved ? mk : -1) +
                        "," + String(saved ? f0 : -1) + "," + String(saved ? f1 : -1) +
                        "," + String(saved ? f2 : -1) + "," + String(saved ? c0 : -1) +
                        "," + String(saved ? c1 : -1) + "," + String(saved ? c2 : -1) +
                        "," + String(saved ? cv : -1);
    return;
  }
  // musicA.17/46/52/80 中央动画载具：#FV,<0塞尔达 | 1像素摩托 | 2自行车(App 已隐藏) | 3 GTA VI | 4 组合 | 5 申花>（存 NVS，回 ACK）
  if (m.startsWith("#FV,")) {
    int id = constrain(m.substring(4).toInt(), 0, 5);
    bool saved = true;
    if (id != vehId) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putUChar("fc2_veh", (uint8_t)id) == 1; pr.end(); }
      if (saved) { vehId = (uint8_t)id; wfSyncVehFromLegacy(vehId); faceDirty = true; }
    }
    pendingVehAck = "FV," + String(saved ? id : -1);
    return;
  }
  // musicA.55：组合精灵改为固件内置，App 只发 2 字节索引，选择即生效（零 BLE bulk）。
  //   #CS,<g 0..1>,<v 0..7>  选内置组合
  //   #CS,-1,-1              切回旧 CSP 自定义通路（兼容 0.16.2.52 及更早 App 推送的帧）
  if (m.startsWith("#CS,")) {
    int comma = m.indexOf(',', 4);
    int g = (comma < 0) ? m.substring(4).toInt() : m.substring(4, comma).toInt();
    int v = (comma < 0) ? -1 : m.substring(comma + 1).toInt();
    bool bi = (g >= 0 && v >= 0);
    if (bi) { g = constrain(g, 0, 1); v = constrain(v, 0, COMBO_VEHICLES - 1); }
    bool saved = true;
    Preferences pr;
    saved = pr.begin("motonav", false);
    if (saved) {
      if (bi) {
        saved = pr.putUChar("cs_gen", (uint8_t)g) == 1
             && pr.putUChar("cs_veh", (uint8_t)v) == 1
             && pr.putBool("cs_bi", true);
      } else {
        saved = pr.putBool("cs_bi", false);
      }
      pr.end();
    }
    if (saved) {
      if (bi) { comboGender = (uint8_t)g; comboVehicle = (uint8_t)v; }
      comboUseBuiltin = bi;
      faceDirty = true;
    }
    int rg = saved ? (bi ? g : -1) : -2;
    int rv = saved ? (bi ? v : -1) : -2;
    pendingVehAck = "CS," + String(rg) + "," + String(rv);
    return;
  }
  // musicA.50 省电模式：#LP,<0|1>；插电自动退由固件 batPoll 执行；中央冻帧+降亮+关 dynBg
  if (m.startsWith("#LP,")) {
    int on = m.substring(4).toInt() != 0 ? 1 : 0;
    bool saved = true;
    if ((bool)on != lpModeOn) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("lp_on", on != 0) == 1; pr.end(); }
      if (saved) {
        if (on) {
          if (lpBrightSaved < 0) lpBrightSaved = lastBrightness;
          int b = constrain(lpBrightSaved > 0 ? min(lpBrightSaved, (int)LP_BRIGHT_CAP) : LP_BRIGHT_CAP, 5, 255);
          noteBrightnessForWake(b);
        } else if (lpBrightSaved >= 0) {
          noteBrightnessForWake(lpBrightSaved);
          lpBrightSaved = -1;
        }
        lpModeOn = on != 0;
        faceDirty = true;
      }
    }
    pendingLpAck = String("LP,") + String(saved ? (lpModeOn ? 1 : 0) : -1);
    return;
  }
  // musicA.50 ≤10% 自动开省电：#LPA,<0|1>（默认开）
  if (m.startsWith("#LPA,")) {
    int on = m.substring(5).toInt() != 0 ? 1 : 0;
    bool saved = true;
    if ((bool)on != lpAutoOn) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("lp_auto", on != 0) == 1; pr.end(); }
      if (saved) lpAutoOn = on != 0;
    }
    pendingLpAck = String("LPA,") + String(saved ? (lpAutoOn ? 1 : 0) : -1);
    return;
  }
  // musicA.50 电池供电短按息屏：#PBO,<0|1>（默认关；USB 短按始终可用）
  if (m.startsWith("#PBO,")) {
    int on = m.substring(5).toInt() != 0 ? 1 : 0;
    bool saved = true;
    if ((bool)on != pwrBatOffAllow) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("pwr_bat_off", on != 0) == 1; pr.end(); }
      if (saved) pwrBatOffAllow = on != 0;
    }
    pendingLpAck = String("PBO,") + String(saved ? (pwrBatOffAllow ? 1 : 0) : -1);
    return;
  }
  // musicA.106 未插电闲置 5 分钟关机开关：#IDLEOFF,<0|1>（默认开，存 NVS "idle_off"，回 ACK IDLEOFF,<on>）
  if (m.startsWith("#IDLEOFF,")) {
    int on = m.substring(9).toInt() != 0 ? 1 : 0;
    bool saved = true;
    if ((bool)on != idleAutoOffOn) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("idle_off", on != 0) == 1; pr.end(); }
      if (saved) {
        idleAutoOffOn = on != 0;
        idlePowerOffReset(&idlePowerOffTimer, millis());
      }
    }
    pendingLpAck = String("IDLEOFF,") + String(saved ? (idleAutoOffOn ? 1 : 0) : -1);
    return;
  }
  // musicA.40 六槽改造：#FC3,<上方 0..5>,<中央 0..3>,<时间样式 0..8>,<指针A/B/C 0..2>
  // musicA.58：ab=2 → C Infograph。上方 5=隐藏；中央 3=隐藏。旧 #FC2 一字不改。存 NVS，回 ACK FC3,<...>。
  if (m.startsWith("#FC3,")) {
    int tp=0, ct=0, st=0, ab=0;
    if (sscanf(m.c_str(), "#FC3,%d,%d,%d,%d", &tp,&ct,&st,&ab) != 4) return;
    tp=constrain(tp,0,5); ct=constrain(ct,0,3); st=constrain(st,0,8); ab=constrain(ab,0,2);
    bool saved = true;
    if (tp!=topFunc || ct!=centerFunc || st!=clockStyle || ab!=fullFaceAB) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) {
        saved = pr.putUChar("fc3_top",(uint8_t)tp)==1
             && pr.putUChar("fc3_ctr",(uint8_t)ct)==1
             && pr.putUChar("fc3_sty",(uint8_t)st)==1
             && pr.putUChar("fc3_ab", (uint8_t)ab)==1;
        pr.end();
      }
      if (saved) {
        // FO-203 / musicA.61：离开 Infograph（中央≠全屏指针 或 ab≠C）清 type8 烘焙底图，防残影叠动画/时间
        const bool wasInfograph = (centerFunc == 2 && fullFaceAB == 2);
        const bool nowInfograph = (ct == 2 && ab == 2);
        topFunc=(uint8_t)tp; centerFunc=(uint8_t)ct;
        clockStyle=(uint8_t)st; fullFaceAB=(uint8_t)ab;
        // bit0←上方=时间；bit3←中央≠隐藏
        slotMask = (uint8_t)((slotMask & ~0x01) | (topFunc == 0 ? 0x01 : 0));
        slotMask = (uint8_t)((slotMask & ~0x08) | (centerFunc != 3 ? 0x08 : 0));
        faceDirty = true;
        if (wasInfograph && !nowInfograph) {
          invalidateInfographCache();   // FO-209：离开 C 丢色轨缓存
          if (bgCustomOn || bgFlashCached) {
            bgCustomOn = false; bgFlashCached = false; bgClearReq = true;
            MediaFlash::clearBg();
            Serial.println("[FC3] leave Infograph → clear type8 BASE");
          }
        }
        Serial.printf("[FC3] top=%d center=%d style=%d ab=%d\n", tp, ct, st, ab);
      }
    }
    // fix4：末尾追加 schema=2（6 数字 / 3 指针新语义），App 收到才做一次性样式重置；
    // 旧固件无此字段、旧 App 忽略多余字段，双向兼容。
    pendingVehAck = "FC3," + String(saved ? topFunc : -1) + "," + String(centerFunc) +
                    "," + String(clockStyle) + "," + String(fullFaceAB) + ",2";
    return;
  }
  // musicA.37 / FO-217 / FO-220 / musicA.90 预设动态背景：#BG,<on>,<style 0..8>,<speed 10..26>,<autoDayNight>
  // style 0 = 现有静态（零开销）；6 = 像素夜景；7 = 像素白天；8 = 申花体育场白天（baked）。
  // 6/7 共用同一构图与相位，由 style 选主题，不跟系统昼夜自动切换。
  // 上传自定义壁纸时 dynBgActive() 自动为假，不需要 App 额外下发暂停命令。
  if (m.startsWith("#BG,")) {
    int on=0, sty=0, spd=18, aut=1;
    if (sscanf(m.c_str(), "#BG,%d,%d,%d,%d", &on,&sty,&spd,&aut) != 4) return;
    sty=constrain(sty,0,8); spd=constrain(spd,10,26);
    bool en=on!=0, au=aut!=0;
    bool saved = true;
    if (en!=dynBgOn || sty!=dynBgStyle || spd!=dynBgSpeed || au!=dynBgAuto) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) {
        saved = pr.putBool("bg_on", en)==1
             && pr.putUChar("bg_sty",(uint8_t)sty)==1
             && pr.putUChar("bg_spd",(uint8_t)spd)==1
             && pr.putBool("bg_auto", au)==1;
        pr.end();
      }
      if (saved) {
        dynBgOn=en; dynBgStyle=(uint8_t)sty; dynBgSpeed=(uint8_t)spd; dynBgAuto=au;
        faceDirty = true;
      }
    }
    // FO-219：每次 #BG 都打印生效门控，实机出现黑背景时一眼定位（不再只在值变化时打）
    Serial.printf("[BG] on=%d style=%d speed=%d auto=%d active=%d custom=%d lp=%d center=%d buf=%d page=%d wait=%d\n",
                  (int)dynBgOn, (int)dynBgStyle, (int)dynBgSpeed, (int)dynBgAuto,
                  (int)dynBgActive(), (int)bgCustomOn, (int)lpModeOn, (int)centerFunc,
                  (int)(dynBgBuf != nullptr), (int)page, (int)onWaitScreen);
    pendingVehAck = "BG," + String(saved ? (dynBgOn?1:0) : -1) + "," + String(dynBgStyle) +
                    "," + String(dynBgSpeed) + "," + String(dynBgAuto?1:0);
    return;
  }
  // musicA.25 屏保开关：#SV,<0 关 | 1 开>（存 NVS "saver"，回 ACK SV,<on>）
  // 关掉时如果正在显示屏保，立刻退回当前页面（不走渐变，避免停在黑屏半亮的状态）。
  if (m.startsWith("#SV,")) {
    bool on = m.substring(4).toInt() != 0;
    bool saved = true;
    if (on != saverEnabled) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("saver", on) == 1; pr.end(); }
      if (saved) {
        saverEnabled = on;
        if (!on && saverActive) saverExit(false);   // App 关开关时没有触摸，别把下一次点击吃掉
        Serial.printf("[SAVER] enabled=%d\n", (int)on);
      }
    }
    pendingVehAck = "SV," + String(saved ? (on ? 1 : 0) : -1);
    return;
  }
  // musicA.182 屏保样式：#SVS,<0 机器人表情 | 1 赛博鱼缸>（存 NVS "saverStyle"，回 ACK SVS,<n>）
  if (m.startsWith("#SVS,")) {
    int n = m.substring(5).toInt();
    bool ok = (n == 0 || n == 1);
    bool saved = ok;
    if (ok && saverStyle != (n != 0)) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("saverStyle", n != 0) == 1; pr.end(); }
      if (saved) {
        saverStyle = (n != 0);
        if (saverActive) { saverExit(false); saverEnter(); }   // 屏保中立即切场景
        Serial.printf("[SAVER] style=%d\n", n);
      }
    }
    pendingVehAck = "SVS," + String(saved ? n : -1);
    return;
  }
  // musicA.26 路口放大图开关：#CX,<0 关 | 1 开>（存 NVS "cross"，回 ACK CX,<on>）
  if (m.startsWith("#CX,")) {
    bool on = m.substring(4).toInt() != 0;
    bool saved = true;
    if (on != crossEnabled) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("cross", on) == 1; pr.end(); }
      if (saved) {
        crossEnabled = on;
        if (!on) { crossOn = false; crossPrevOn = false; }  // 关掉就立刻退回小地图，不清缓冲（下次还能复用）
        Serial.printf("[CROSS] enabled=%d\n", (int)on);
      }
    }
    pendingVehAck = "CX," + String(saved ? (on ? 1 : 0) : -1);
    return;
  }
  // musicA.26 高德隐藏路口图（通过路口）：只清当前图，不动开关
  if (m == "#CXH") {
    crossHiddenGen = lastCrossGen;                 // musicA.35：只静默「当前显示这一代」的迟到残包
    crossHideAt = millis();                        // 新 gen 到达会提前解禁（见 parseCross）
    if (crossOn || crossPrevOn) {
      crossOn = false;
      crossPrevOn = false;
      navDirty = true;
      Serial.println("[CROSS] hide");
    }
    pendingVehAck = "CXH,1";
    return;
  }
  // musicA.18 吧唧显示模式：#BT,<0 图片 | 1 文字横向滚动>（存 NVS，回 ACK BT,<mode>）
  if (m.startsWith("#BT,")) {
    int mode = constrain(m.substring(4).toInt(), 0, 1);
    if (mode != badgeMode) {
      Preferences pr;
      bool saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putUChar("bt_mode", (uint8_t)mode) == 1; pr.end(); }
      if (saved) { badgeMode = mode; if (page == 1) badgeDirty = true; }
      pendingVehAck = "BT," + String(saved ? mode : -1);
    } else {
      pendingVehAck = "BT," + String(mode);
    }
    return;
  }
  // musicA.17 恢复默认开机背景：#BGD（清掉自定义背景，回 faceId 表盘背景）
  if (m == "#BGD") {
    if (bgCustomOn || bgFlashCached) {
      bgCustomOn = false; bgFlashCached = false; bgClearReq = true; faceDirty = true;
      MediaFlash::clearBg();
    }
    pendingBgCfgAck = "BGD,1";
    return;
  }
  // v7.12.10 音乐封面旋转开关：#RC,1/0（持久化 NVS，回 ACK）
  if (m.startsWith("#RC,")) {
    int on = m.substring(4).toInt();
    bool en = on != 0;
    Preferences pr;
    bool saved = pr.begin("motonav", false);
    if (saved) { saved = pr.putBool("cvrspin", en) == 1; pr.end(); }
    if (saved) coverSpinEnabled = en;
    pendingCoverSpinAck = "RC," + String(saved ? (en ? 1 : 0) : -1);
    return;
  }
  // musicA.242：4 档封面背景（0 纯净深黑 / 1 氛围流光 / 2 封面柔焦 / 3 复古双色）
  // 无论是否与旧值相同或 NVS 写入状态，始终立即生效并强制重建重绘（同步更新骑行音乐页）
  if (m.startsWith("#MBG,")) {
    int mode = constrain(m.substring(5).toInt(), 0, MBG_MODE_MAX);
    bool saved = true;
    Preferences pr;
    if (pr.begin("motonav", false)) {
      saved = (pr.putUChar("mbg", (uint8_t)mode) == 1);
      pr.end();
    } else {
      saved = false;
    }
    musicBgMode = (uint8_t)mode;
    musicBgDirty = true;
    musicChromeReady = false;
    musicDirty = true;
    if (cycActive() && cycPage == 3) cycDirty = true;
    Serial.printf("[MBG] mode=%d saved=%d\n", mode, (int)saved);
    pendingMbgAck = "MBG," + String((int)musicBgMode);
    return;
  }
  // musicA.237：4 套旗舰音乐风格：#MS,<0..3>（0 经典黑胶 / 1 悬浮唱片 / 2 封面流 / 3 沉浸歌词；兼容旧 0..7 迁移）
  if (m.startsWith("#MS,")) {
    int rawId = constrain(m.substring(4).toInt(), 0, 7);
    int id = (rawId <= 3) ? rawId : (int)normalizeMusicStyle((uint8_t)rawId);
    bool saved = true;
    if ((uint8_t)id != musicStyle) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putUChar("mstyle", (uint8_t)id) == 1; pr.end(); }
      if (saved) {
        musicStyle = (uint8_t)id;
        musicLyricOverlay = false;
        musicBgDirty = true;
        musicChromeReady = false;
        musicDirty = true;
        cfSnap = false; cfGesture = false; cfAdvanceAuto = false;
        cfPendingReady = false;
        cfPendingSlotOk[0] = cfPendingSlotOk[1] = cfPendingSlotOk[2] = false;
        cfPhase = 0.0f; cfShift = 0; cfSwallowTap = false;
        if (musicStyle != 2) { releaseCoverQueueExtras(); cfReleaseResident(); }   // 离开封面流释放 slot 0/2 + 常驻缓冲
        Serial.printf("[MS] style=%d (raw=%d)\n", id, rawId);
      }
    }
    pendingMsAck = "MS," + String(saved ? (int)musicStyle : -1);
    return;
  }
  // 手机自动跳下一首时先发 #CFN，让封面流（样式 2）卡组播放一次前进吸附
  if (m == "#CFN") {
    bool inSelfWindow = cfSelfAdvance && (millis() - cfSelfAdvanceAt < 2000UL);
    if (musicStyle == 2 && !cfSnap && !cfGesture && !inSelfWindow) {
      cfPendingReady = false;
      cfPendingSlotOk[0] = cfPendingSlotOk[1] = cfPendingSlotOk[2] = false;
      cfAdvanceAuto = true;
      cfStartSnap(1);                      // 起一次前进吸附（与手动点 next 共用 cfSnapTick 收尾）
      Serial.printf("[CFQ] #CFN auto-advance\n");
    } else {
      Serial.printf("[CFQ] #CFN ignored style=%d snap=%d self=%d\n",
                    (int)musicStyle, (int)cfSnap, (int)inSelfWindow);
    }
    return;
  }
  if (m == "#AMS?") { appleMedia.resend(); return; }
  if (m == "#BC,1" || m == "#BC,0") {
    setRasterBuildingCarry(m == "#BC,1");
    Serial.printf("[BLD] carry=%d\n", (int)rasterBuildingCarryOn);   // musicA.29 排查建筑层用
    return;
  }
  if (m == "#GB?") {
    pendingBuildingCapability = true;
    pendingBuildingCapabilityN = 3;              // musicA.29 连发 3 次，抵掉单条通知丢失
    Serial.println("[BLD] #GB? → CAP,BLD,1");
    return;
  }
  if (m.startsWith("#ZACK,")) {
    if (hidMusicMode) return;
    musicAck = constrain(m.substring(6).toInt(), 0, 5);
    musicAckUntil = millis() + 2500; musicDirty = true; return;
  }
  if (m.startsWith("#Z,")) {
    int have = 0, play = 0, actions = 0;
    long durMs = 0, elapsedMs = 0;
    int n = sscanf(m.c_str(), "#Z,%d,%d,%d,%ld,%ld", &have, &play, &actions, &durMs, &elapsedMs);
    if (n >= 3) {
      if (!hidMusicMode) {
        musicHave = have != 0; musicPlaying = play != 0; musicActions = actions & 7;
        if (n >= 5 && durMs > 0) {
          musicDurMs = (uint32_t)durMs;
          musicElapsedMs = (uint32_t)(elapsedMs > durMs ? durMs : elapsedMs);
          musicProgAt = millis();
        } else if (n == 3) {
          // 旧三字段：保留已有进度；无额外时长字段时不强制清零
        } else {
          musicDurMs = 0; musicElapsedMs = 0; musicProgAt = 0;
        }
      }
      musicDirty = true;
    }
    return;
  }
  if (m.startsWith("#TIME,")) {
    // musicA.3：0.16.2.1+ 发 "#TIME,<utcSec>,<tzOffsetSec>"；旧 App 仍发 "yyyy-MM-dd HH:mm:ss"。
    // musicA.1/.2 只认旧格式 → clkSyncMs 永为 0 → 时间空白 + 秒环不画（现场根因）。
    int y = 0, mo = 0, d = 0, h = 0, mi = 0, s = 0;
    bool ok = false;
    long utc = 0; int off = 0;
    if (sscanf(m.c_str(), "#TIME,%ld,%d", &utc, &off) == 2 &&
        utc >= 1577836800L && utc < 4102444800L && abs(off) <= 50400) {
      time_t local = (time_t)(utc + off);
      struct tm t; memset(&t, 0, sizeof(t));
#if defined(ESP_PLATFORM)
      gmtime_r(&local, &t);
#else
      struct tm *p = gmtime(&local); if (p) t = *p;
#endif
      y = t.tm_year + 1900; mo = t.tm_mon + 1; d = t.tm_mday;
      h = t.tm_hour; mi = t.tm_min; s = t.tm_sec;
      ok = (y >= 2020 && mo >= 1 && mo <= 12 && d >= 1 && d <= 31);
    } else if (sscanf(m.c_str(), "#TIME,%d-%d-%d %d:%d:%d", &y, &mo, &d, &h, &mi, &s) == 6) {
      ok = true;
    }
    if (ok) {
      clkY = y; clkMo = mo; clkD = d;
      clkDaySec = h * 3600 + mi * 60 + s;
      clkSyncMs = millis() + 1;
      if (!saverActive && onWaitScreen && !sliding) { faceDirty = true; catForce = true; }
      Serial.printf("TIME %04d%02d%02d %02d%02d%02d\n", y, mo, d, h, mi, s);
    }
    return;
  }
  if (m == "P") return;                                 // 心跳
  if (m == "#OFF") { appBye = true; return; }          // zelda40.2 App 主动断开的告别指令：强制离线（挡系统级 HID 重连）
  // musicA.13：恢复「C」清屏（0.16.2.13+ 到达不再自动发 C）。手机点 OK / 退出仍发 C 关庆祝。
  // musicA.86：C 勿强行 WAIT_READY——断链后清屏应回 no-link / idle。
  if (m == "C") {
    stopArriveFx(); progReset(); resetNavState();
    if (!saverActive && !cycActive()) drawWaiting(shownConn ? WAIT_READY : WAIT_NOLINK);
    return;
  }

  if (m.startsWith("#v,")) { speedKmh = m.substring(3).toInt(); navDirty = true; return; }
  if (m.startsWith("#G,")) {                           // v7.12.9-ui.7 手机传感器 G 值 "#G,<总G>,<转速°/s>"
    float gv = 0, rv = 0;
    if (sscanf(m.c_str(), "#G,%f,%f", &gv, &rv) >= 1) {
      gCur = constrain(gv, 0.0f, 8.0f);
      gRot = constrain(rv, 0.0f, 2000.0f);
      gRxAt = millis();
      if (gCur > gPeak) gPeak = gCur;                  // 峰值在这里跟踪，页面不在前台也不漏
    }
    return;
  }
  if (m.startsWith("#TP,")) {                          // v7.12.10 手机透传蓝牙胎压气嘴：#TP,<前kPa>,<前°C>,<后kPa>,<后°C>[,<前电量%>,<后电量%>]
    int fk = 0, ft = 0, rk = 0, rt = 0, fb = -1, rb = -1;
    int n = sscanf(m.c_str(), "#TP,%d,%d,%d,%d,%d,%d", &fk, &ft, &rk, &rt, &fb, &rb);
    if (n >= 4) {
      if (fk == 0 && ft == 0 && rk == 0 && rt == 0) {   // App 侧数据过期清零帧：立即归零、熄 LIVE
        tpValid = false;
        tpFrontKpa = 0; tpFrontTemp = 0; tpRearKpa = 0; tpRearTemp = 0;
        tpFrontBatt = -1; tpRearBatt = -1;
        Serial.println("TPMS #TP clear");
        return;
      }
      tpFrontKpa  = constrain(fk, 0, 999);
      tpFrontTemp = constrain(ft, -40, 125);
      tpRearKpa   = constrain(rk, 0, 999);
      tpRearTemp  = constrain(rt, -40, 125);
      tpFrontBatt = (n >= 6) ? constrain(fb, -1, 100) : -1;   // -1 = 未知（不画电量）
      tpRearBatt  = (n >= 6) ? constrain(rb, -1, 100) : -1;
      tpValid = true; tpRxAt = millis();
      Serial.printf("TPMS %d %d %d %d %d %d\n", fk, ft, tpFrontBatt, rk, rt, tpRearBatt);
    }
    return;
  }
  if (m.startsWith("#k")) {
    int c1 = m.indexOf(','), c2 = m.indexOf(',', c1 + 1);
    if (c1 > 0 && c2 > c1) {
      hasCam = true;
      camLimit = m.substring(c1 + 1, c2).toInt();
      camDist = m.substring(c2 + 1).toInt();
    } else {
      hasCam = false;
    }
    navDirty = true;
    return;
  }
  if (m.startsWith("#j")) {
    laneN = 0;
    if (m.length() > 3) {
      String s = m.substring(3);
      int n = s.length() / 2;
      if (n > 8) n = 8;
      for (int i = 0; i < n; i++) { laneBg[i] = hexVal(s[2 * i]); laneFr[i] = hexVal(s[2 * i + 1]); }
      laneN = n;
    }
    navDirty = true;
    return;
  }
  if (m.startsWith("#p,")) {                             // v2.0 位置
    int fr = 0, hd = 0, kmh = 0; long xd = 0, yd = 0;
    if (sscanf(m.c_str(), "#p,%d,%ld,%ld,%d,%d", &fr, &xd, &yd, &hd, &kmh) == 5) {
      // v2.6 记下“按旧数据推算的当前位置”和新位置的偏差，画面在 0.4 秒内平滑修正过去
      unsigned long nowMs = millis();
      // v6.7 转弯速度：和上一次定位的朝向差 / 时间（太慢、隔太久、变化太离谱就当没在转）
      float newRate = 0;
      if (fr == posFrame && posAt) {
        float fdt = (nowMs - posAt) / 1000.0f;
        float dhd = hd - posHdg;
        while (dhd > 180) dhd -= 360;
        while (dhd < -180) dhd += 360;
        if (fdt > 0.3f && fdt < 2.5f && kmh >= 6 && fabsf(dhd) < 120) newRate = constrain(dhd / fdt, -45.0f, 45.0f);
      }
      if (fr == posFrame && posAt) {
        float px, py, ph;
        predictPose(nowMs, 0, px, py, ph);              // v6.7 按旧数据（含转弯）推算的现在位置
        float ex = px - xd / 10.0f, ey = py - yd / 10.0f;
        float rem = corrAt ? fmaxf(0, 1 - (nowMs - corrAt) / 400.0f) : 0;   // 上一次还没修正完的部分
        ex += corrX * rem; ey += corrY * rem;
        if (ex * ex + ey * ey < 60 * 60) { corrX = ex; corrY = ey; corrAt = nowMs; }
        else { corrX = corrY = 0; corrAt = 0; }
      }
      posFrame = fr; posX = xd / 10.0f; posY = yd / 10.0f; posHdg = hd; posKmh = kmh; posAt = nowMs;
      hdgRate = hdgRate * 0.3f + newRate * 0.7f;          // v6.7 稍微平滑一下，GPS 朝向偶尔抖一下不至于乱转
      if (inNav) navDirty = true;
    }
    return;
  }
  if (m.startsWith("#q,")) {                             // v2.3 屏幕数据线速度：保存并重启
    int q = m.substring(3).toInt();
    if ((q == 40 || q == 60 || q == 80) && q != qspiMHz) {
      Preferences pr;
      pr.begin("motonav", false);
      pr.putInt("qspi", q);
      pr.end();
      delay(100);
      crumbWhoSet(CRUMB_WHO_QSPI);
      ESP.restart();
    }
    return;
  }
  if (m.startsWith("#f,")) {                             // v2.6 快速刷屏开关：保存并重启
    bool on = m.substring(3).toInt() != 0;
    if (on != fastFlushOn) {
      Preferences pr;
      pr.begin("motonav", false);
      pr.putBool("fastf", on);
      pr.end();
      delay(100);
      crumbWhoSet(CRUMB_WHO_FASTFLUSH);
      ESP.restart();
    }
    return;
  }
  if (m.startsWith("#t,")) {                             // v2.9 地图配色主题
    int t = normalizeThemeIdx(m.substring(3).toInt());
    if (t >= 0 && t < THEME_N) {
      // App 8.3.23 adds a third field: each style now owns its map data.
      // Old Android/iOS #t,t commands keep their legacy recoloring behavior.
      if (t != themeIdx && m.indexOf(',',3)>=0) {
        cancelPendingRaster();
        rasterValid=false; rasterBackValid=false; mapValid=false;
        bld3dClear();
        for(int kind : {1,3}) {
          Bulk &b=bulks[kind];b.id=-1;b.total=0;b.got=0;b.done=false;
          memset(b.mask,0,sizeof(b.mask));
        }
      }
      if (t != themeIdx) {
        mapZoomGesture = false; mapZoomManual = false; mapZoomAutoFlash = false; mapZoomHudUntil = 0;
      }
      themeIdx = t; navDirty = true;
    }   // v7.8.11 0~11
    return;
  }
  if (m.startsWith("#Q,")) { curveOn = m.substring(3).toInt() != 0; navDirty = true; return; }   // v6.2 弯道上色
  if (m.startsWith("#R,") || m.startsWith("#D")) {
    // iOS sends #R,nearestQuarter,exactDegrees; Android sends #R then #Ddegrees.
    // Preserve legacy #R,quarter while applying the exact angle when supplied.
    int d;
    if (ScreenRotationCommand::parse(m.c_str(), d) && d != screenDeg) {
      // FO-260：手动调方向时关掉自适应，固化手动角度
      if (autoRotateOn) autoRotateSet(false);
      setScreenDeg(d, true); navDirty = true; needFlush = true;
    }
    return;
  }
  if (m.startsWith("#AR,")) {                            // musicA.110 / FO-260 自适应旋转
    autoRotateSet(m.substring(4).toInt() != 0);
    return;
  }
  if (m.startsWith("#L")) {                              // v6.7 预判提前量："#L300"
    leadMs = constrain(m.substring(2).toInt(), 0, 800);
    return;
  }
  if (m == "#UNPAIR") {                                  // v6.5 忘掉配对过的手机；v6.6 只忘“别的”手机，正在用的这台保留
#if defined(CONFIG_NIMBLE_ENABLED)
    ble_addr_t keep;
    bool haveKeep = false;
    ble_gap_conn_desc d;
    if (bleConnHandle != 0xFFFF && ble_gap_conn_find(bleConnHandle, &d) == 0) { keep = d.peer_id_addr; haveKeep = true; }
    ble_addr_t peers[8];
    int n = 0;
    if (ble_store_util_bonded_peers(peers, &n, 8) == 0) {
      for (int i = 0; i < n; i++) {
        if (haveKeep && ble_addr_cmp(&peers[i], &keep) == 0) continue;
        ble_gap_unpair(&peers[i]);
      }
    }
#endif
    return;
  }
  if (m.startsWith("#e")) {                              // v3.1 行程信息：剩余米,到达时间HHMM,红绿灯数
    int rm = 0, eta = 0, lt = 0;
    if (sscanf(m.c_str(), "#e,%d,%d,%d", &rm, &eta, &lt) == 3) {
      // v7.3 路程进度：剩余变少就算走掉了（一次少太多的当成重新规划，不算）
      unsigned long nowMs = millis();
      if (progLastRm >= 0) {
        long d = (long)progLastRm - rm;
        long cap = 200 + (long)((nowMs - progLastAt) / 1000) * 60;     // 最快按 60 米/秒算
        if (d > 0 && d <= cap) progDone += d;
      }
      progLastRm = rm; progLastAt = nowMs;
      tripRemainM = rm; tripEta = eta; tripLights = lt; tripOn = true;
      long total=progDone+tripRemainM;
      if(total>0)tripProgress.sample(progDone/(float)total,nowMs);
    }
    else tripOn = false;
    navDirty = true;
    return;
  }
  if (m.startsWith("#c")) {                              // v3.5 小地图上的电子眼位置；只有 #c 表示清空
    int oldN = mapCamN;
    int32_t oldX[MCAM_MAX], oldY[MCAM_MAX]; int oldT[MCAM_MAX]; int8_t oldP[MCAM_MAX], oldK[MCAM_MAX]; float oldH[MCAM_MAX], oldA[MCAM_MAX];
    for (int k = 0; k < oldN; k++) { oldX[k] = mapCamX[k]; oldY[k] = mapCamY[k]; oldT[k] = mapCamTyp[k]; oldP[k] = mapCamPref[k]; oldH[k] = mapCamLockH[k]; oldA[k] = mapCamPrefA[k]; oldK[k] = mapCamPrefK[k]; }
    mapCamN = 0;
    const char *q = m.c_str() + 2;
    if (*q == ',') {
      char *e;
      mapCamFrame = strtol(q + 1, &e, 10); q = e;
      while (*q == ',' && mapCamN < MCAM_MAX) {
        long v[4]; bool ok = true;
        for (int k = 0; k < 4; k++) {
          if (*q != ',') { ok = false; break; }
          v[k] = strtol(q + 1, &e, 10); q = e;
        }
        if (!ok) break;
        mapCamX[mapCamN] = v[0]; mapCamY[mapCamN] = v[1]; mapCamSpd[mapCamN] = v[2]; mapCamTyp[mapCamN] = v[3];
        // v3.8 同一个电子眼（坐标一样）沿用上次的图标位置和锁定朝向（v4.0）
        int8_t pref = -1;
        float lockH = 0, prefA = 0; int8_t prefK = 0;
        for (int k = 0; k < oldN; k++)
          if (oldX[k] == v[0] && oldY[k] == v[1] && oldT[k] == v[3]) { pref = oldP[k]; lockH = oldH[k]; prefA = oldA[k]; prefK = oldK[k]; break; }
        mapCamPref[mapCamN] = pref; mapCamLockH[mapCamN] = lockH; mapCamPrefA[mapCamN] = prefA; mapCamPrefK[mapCamN] = prefK;
        mapCamN++;
      }
    }
    navDirty = true;
    return;
  }
  if (m.startsWith("#g")) {                              // v3.1 前方红绿灯距离；只有 #g 表示隐藏
    int d = -1;
    lightDist = (sscanf(m.c_str(), "#g,%d", &d) == 1) ? d : -1;
    navDirty = true;
    return;
  }
  if (m.startsWith("#n,")) { nightOn = m.substring(3).toInt() != 0; navDirty = true; faceDirty = true; return; }   // v3.0 夜间配色（musicA.37：动态背景/时间样式也跟着换配色）
  if (m == "#o") { ghostN = 0; navDirty = true; return; }   // v4.4 不显示原路线
  if (m == "#WXRESET") { wxHave = false; wxExtra = false; wxDetail = 0; wxDirty = true; return; }
  if (m.startsWith("#WX,")) { parseWeatherExtra(m); return; }
  if (m.startsWith("#ATMO,")) {                        // musicA.252 氛围：#ATMO,<粒子>,<密度0-100>,<挂件>,<节日车标>[,<待机叠加0/1>]
    int p = 0, d = 50, h = 0, mk = 0, sb = -1;
    sscanf(m.c_str(), "#ATMO,%d,%d,%d,%d,%d", &p, &d, &h, &mk, &sb);
    atmoApply((uint8_t)p, (uint8_t)d, (uint8_t)h, true, (uint8_t)mk, sb);
    pendingAtmoAck = "ATMO," + String(atmoParticle) + "," + String(atmoDensity) + "," +
                     String(atmoHang) + "," + String(atmoMarker) + "," + String(atmoStandby ? 1 : 0);
    navDirty = true;
    faceDirty = true;
    return;
  }
  if (m.startsWith("#W,")) { parseWeather(m); return; }   // v5.3 天气
  if (m.startsWith("#i,")) {                             // v5.1 来电："#i,1,号码" / "#i,0"
    bool on = m.charAt(3) == '1';
    if (on) {
      if (!callOn) { callAt = millis(); callAnswerSent = false; touchHoldAt = millis(); touchHold = 0; }
      callSeenAt = millis();
      int c2 = m.indexOf(',', 4);
      callNum = c2 > 0 ? m.substring(c2 + 1) : "";
      if (callNum.length() > 16) callNum = callNum.substring(0, 16);
    }
    callOn = on;
    if (!on) navDirty = true;
    return;
  }
  if (m.startsWith("#y,")) {                             // v5.0 重新规划中
    rerouteAt = m.substring(3).toInt() ? max(1UL, millis()) : 0;
    if (rerouteAt) fasterAt = 0;
    navDirty = true; return;
  }
  if (m.startsWith("#h")) {                              // v5.0 更快路线：省几分钟；只有 #h 表示收起
    if (m.length() > 3) { fasterMin = m.substring(3).toInt(); fasterAt = max(1UL, millis()); } else fasterAt = 0;
    navDirty = true; return;
  }
  if (m.startsWith("#x,")) { gpsWeak = m.substring(3).toInt() != 0; navDirty = true; return; }   // v5.0 GPS 信号弱
  if (m.startsWith("#u")) {                              // v5.0 路况：起,止,状态,...；只有 #u 表示清空
    trafN = 0;
    const char *q = m.c_str() + 2;
    while (*q == ',' && trafN < TRAF_MAX) {
      char *e; long a = strtol(q + 1, &e, 10); q = e; if (*q != ',') break;
      long b = strtol(q + 1, &e, 10); q = e; if (*q != ',') break;
      long st = strtol(q + 1, &e, 10); q = e;
      trafA[trafN] = a; trafB[trafN] = b; trafS[trafN] = (uint8_t)st; trafN++;
    }
    navDirty = true; return;
  }
  if (m.startsWith("#w,")) { cleanOn = m.substring(3).toInt() != 0; navDirty = true; return; }   // v4.9 清爽模式
  if (m == "#RR?") { pendingVehAck = crumbQueryReply(); return; }                                // musicA.143 上次重启现场："RR,原因,阶段,地图帧数,内部堆最低,ms"
  if (m.startsWith("#3D,")) { t3dOn = m.substring(4).toInt() != 0; navDirty = true; return; }
  if (m.startsWith("#WIFI3D,")) { wifi3dRequestSwitch(m.substring(8).toInt() != 0); return; }
  if (m.startsWith("#P3D,")) { p3dEnabled = m.substring(5).toInt() != 0; navDirty = true; Serial.printf("[P3D] enabled=%d\n", (int)p3dEnabled); return; }   // musicA.168：原生 3D 底图开关（与瓦片 #m 独立）      // musicA.134 3D 鸟瞰（"#3D,1/0"）
  // musicA.142：高架/桥梁悬浮——App 按当前 link 路名判断，0 地面 / 1 高架·立交·大桥 / 2 匝道·中桥
  if (m.startsWith("#ELV,")) {                                                              // musicA.142 高架悬浮
    int lv = m.substring(5).toInt(); elevLevel = lv < 0 ? 0 : (lv > 2 ? 2 : lv);
    navDirty = true; return;
  }
  // musicA.136：画质 UI 已取消；#TQ 一律强制均衡(1)并回写 NVS（兼容旧 App 误发 0）
  if (m.startsWith("#TQ,")) {
    bool saved = true;
    if (t3dQuality != T3D_QUALITY_DEFAULT) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putInt("t3dq", T3D_QUALITY_DEFAULT) == sizeof(int32_t); pr.end(); }
      if (saved) t3dQuality = T3D_QUALITY_DEFAULT;
    } else {
      Preferences pr;
      if (pr.begin("motonav", false)) { pr.putInt("t3dq", T3D_QUALITY_DEFAULT); pr.end(); }
    }
    pendingVehAck = "TQ," + String(saved ? T3D_QUALITY_DEFAULT : -1);
    navDirty = true;
    return;
  }
  // musicA.80：等红灯自动缩放开关（存 NVS；仅导航/巡航会话由 MapFrame 生效）
  if (m.startsWith("#RZ,")) {
    bool on = m.substring(4).toInt() != 0;
    bool saved = true;
    if (on != rlZoomOn) {
      Preferences pr;
      saved = pr.begin("motonav", false);
      if (saved) { saved = pr.putBool("rl_zoom", on); pr.end(); }
      if (saved) rlZoomOn = on;
    }
    pendingVehAck = "RZ," + String(saved ? (rlZoomOn ? 1 : 0) : -1);
    navDirty = true;
    return;
  }
  if (m.startsWith("#z,")) {                             // v4.8 巡航模式开关
    cruiseOn = m.substring(3).toInt() != 0;
    if (cruiseOn) { inNav = true; navDir = "S"; navDist = 0; ringActive = false; tripOn = false; laneN = 0; forceExitBadge(true); }
    navDirty = true;
    return;
  }
  if (m.startsWith("#BM,")) {                            // 电子吧唧模式 0/1（bulk type 7；右滑进页）
    int on = m.substring(4).toInt();
    if (on) enterBadgeMode(); else forceExitBadge(true);
    return;
  }
  if (m.startsWith("#r,")) {                             // v3.0 走过的路线：1 变灰，2 擦除
    int r = m.substring(3).toInt();
    if (r == 1 || r == 2) { trailMode = r; navDirty = true; }
    return;
  }
  if (m.startsWith("#m,")) { mapOn = m.substring(3).toInt() != 0; navDirty = true; return; }
  if (m.startsWith("#b,")) {
    int b = constrain(m.substring(3).toInt(), 5, 255);
    if (flushDone) {                                    // v2.2 刷屏任务在用总线时先等它推完
      xSemaphoreTake(flushDone, portMAX_DELAY);
      noteBrightnessForWake(b);                         // v7.12.9-ui.3 记录亮度供 PWR 亮屏恢复；息屏中保持黑屏
      xSemaphoreGive(flushDone);
    } else {
      noteBrightnessForWake(b);
    }
    return;
  }

  if (m.startsWith("#O")) {                              // v7.1 行程统计 "#O米/分钟/最高车速"
    long a = -1; int b = -1, c = -1;
    if (sscanf(m.c_str() + 2, "%ld/%d/%d", &a, &b, &c) >= 2) { tripM = a; tripMin = b; tripMaxKmh = c; tripAt = millis(); }
    return;
  }
  if (m == "#M1" || m == "#M0") { progOn = m[2] == '1'; navDirty = true; return; }   // v7.3 路程进度开关
  if (m == "#J") { if (page == 0) startArriveFx(true); return; }   // v7.1 到达途经点
  if (m.startsWith("#")) return;                        // v6.7 不认识的 "#..." 指令：忽略（别当成导航方向）
  int comma = m.indexOf(',');                           // 导航：方向,距离
  if (comma > 0) {
    String prevDir = navDir;
    String newDir = m.substring(0, comma);
    // ui.5：清屏 / 断连之后收到的孤立 "A,0" 是 App 重连补发或队列尾帧，不是新一次到达，
    // 直接丢弃，别把圆屏拉回「剩余 0」的导航页。真正到达时 prevDir 必是 L/R/S/... 方向；
    // 导航途中圆屏重启补发的是方向帧（newDir != "A"），两种情况都不受影响。
    if (newDir == "A" && !inNav && !prevDir.length()) return;
    navDir = newDir;
    // v7.1 导航中 → 到达：放特效（重连补发的 "A,0"、圆屏刚开机收到的都不放）
    if (navDir == "A" && prevDir.length() && prevDir != "A" && page == 0) startArriveFx(false);
    if (prevDir == "A" && navDir != "A") progReset();       // v7.3 到达后又开始新的导航：进度从头算
    else if (navDir != "A" && fxOn && !fxManual) stopArriveFx();  // zelda40.6：目的地到达(#A 触发)只点 OK 关，新导航不抢占
    int comma2 = m.indexOf(',', comma + 1);
    if (comma2 > 0) {
      navDist = m.substring(comma + 1, comma2).toInt();
      navAngle = m.substring(comma2 + 1).toFloat();
    } else {
      navDist = m.substring(comma + 1).toInt();
      navAngle = NAN;
    }
    inNav = true;
    forceExitBadge(true);                                // 导航开始强制退出吧唧
    if (navDir != "A") idlePowerOffReset(&idlePowerOffTimer, millis());
    updateRingTarget();
    navDirty = true;
  }
}

void handleMessage(const uint8_t *d, int n) {
  lastRxMs = millis();
  // musicA.86：#OFF 先于 appBye 清除处理；断连后队列里尾随的 P/#TIME 不得解除离线。
  if (n >= 4 && d[0] == '#' && d[1] == 'O' && d[2] == 'F' && d[3] == 'F' &&
      (n == 4 || d[4] == 0 || d[4] == '\r' || d[4] == '\n' || d[4] == ' ')) {
    appBye = true;
    return;
  }
  if (appBye) {
    if (n == 1 && d[0] == 'P') return;                 // 心跳
    if (n >= 5 && d[0] == '#' && d[1] == 'T' && d[2] == 'I' && d[3] == 'M' && d[4] == 'E') return;
  }
  appBye = false;                                      // zelda40.2 非保活流量 = App 真回来了，解除 #OFF 离线
  if (staleShown) { staleShown = false; navDirty = true; }   // 收到任何消息，清掉数据中断提示
  if (d[0] == 'B') { handleBitmap(d, n); return; }
  if (d[0] == 'M') { handleBulk(d, n); return; }     // v2.0 地图块 / 路线
  char buf[512];                                      // v4.8 64 → 512：电子眼列表长了会被截断
  int len = n < 511 ? n : 511;
  memcpy(buf, d, len);
  buf[len] = 0;
  String m = String(buf);
  m.trim();
#if DEBUG_SERIAL
  Serial.println("recv: " + m);
#endif
  handleText(m);
}
