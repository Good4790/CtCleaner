#!/bin/bash
#
# 探针 v2：对齐本机生效样本 QQMsgListTopAd（arm64 thin / install name 带 .jbroot /
# 链 libobjc+Foundation+CoreFoundation+libSystem）。先编 arm64 thin，绕开手工 ld 的
# arm64e PAC 风险；filter 暂指向 springboard，验证 dylib 结构能否被系统进程加载。
#
set -e
cd "$(dirname "$0")"

SDK=/home/user/theos/sdks/iPhoneOS16.5.sdk
TB=/home/user/theos/toolchain/linux/iphone/bin
CLANG=$TB/clang
LD=$TB/ld
LIPO=$TB/lipo
LDID=$TB/ldid2

OUT=dist/Library/MobileSubstrate/DynamicLibraries
mkdir -p "$OUT" o

ARCH=arm64
echo "== compile $ARCH"
$CLANG -target $ARCH-apple-ios15.0 -isysroot "$SDK" \
    -fno-objc-arc -O2 -Wall \
    -c probe.m -o o/$ARCH.o

echo "== link $ARCH"
$LD -dylib -arch $ARCH \
    -platform_version ios 15.0 16.5 \
    -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/CtProbe.dylib" \
    -undefined dynamic_lookup \
    -F"$SDK/System/Library/Frameworks" \
    -framework Foundation -framework CoreFoundation \
    -L"$SDK/usr/lib" -lobjc -lSystem \
    -o "$OUT/CtProbe.dylib" o/$ARCH.o

echo "== 签名"
$LDID -S "$OUT/CtProbe.dylib"

$LIPO -info "$OUT/CtProbe.dylib"

echo "== 依赖"
$TB/otool -L "$OUT/CtProbe.dylib"

echo "== 未定义符号"
$TB/nm -u "$OUT/CtProbe.dylib" || true

python3 package_probe.py

ls -l dist/*.deb
echo "== 探针 v2 打包完成"
