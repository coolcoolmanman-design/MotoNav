#!/bin/sh
# 编译自研高德桥接库（macOS + Xcode 命令行工具）
# 产物名与 install_name 对齐桥接版高德主程序已有的
# LC_LOAD_DYLIB @executable_path/Frameworks/libMotoHorusBridge.dylib，
# 注入时同名替换 Frameworks/ 下文件即可，不改主程序二进制。
set -eu
cd "$(dirname "$0")"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc -O2 \
  -install_name @executable_path/Frameworks/libMotoHorusBridge.dylib \
  -framework Foundation -framework UIKit \
  MotoBridge.m -o libMotoHorusBridge.dylib
echo "built: $(pwd)/libMotoHorusBridge.dylib"
