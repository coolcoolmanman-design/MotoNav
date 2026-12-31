#!/bin/sh
# 编译自研高德桥接库（macOS + Xcode 命令行工具）
set -eu
cd "$(dirname "$0")"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -arch arm64 -isysroot "$SDK" -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc -O2 \
  -install_name @rpath/libMotoBridge.dylib \
  -framework Foundation -framework UIKit \
  MotoBridge.m -o libMotoBridge.dylib
echo "built: $(pwd)/libMotoBridge.dylib"
