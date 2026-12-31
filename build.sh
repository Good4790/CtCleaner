#!/bin/bash
#
# 编译 CtCleaner.dylib（arm64 + arm64e fat），ABI v1 / cfstring auth 补丁 / ldid2 签名。
# 流程与既往 tweak 一致：clang 出对象 -> fix_abi 补 arm64e ABI v1 -> ld64 链接
# -> patch cfstring auth -> lipo 合并 -> ldid2 签名。
#
set -e
cd "$(dirname "$0")"

SDK=/home/user/theos/sdks/iPhoneOS16.5.sdk
TB=/home/user/theos/toolchain/linux/iphone/bin
CLANG=$TB/clang
LD=$TB/ld
LIPO=$TB/lipo
LDID=$TB/ldid2
OBJDUMP=$TB/llvm-objdump
NM=$TB/llvm-nm

SRC=src/CtCleaner.m
OUT_DIR=dist/Library/MobileSubstrate/DynamicLibraries
FAT=$OUT_DIR/CtCleaner.dylib
TMP=o/ct
mkdir -p "$OUT_DIR" "$TMP"

for ARCH in arm64 arm64e; do
  echo "== compile $ARCH"
  $CLANG -target $ARCH-apple-ios15.0 -isysroot "$SDK" \
      -F"$SDK/System/Library/Frameworks" \
      -fobjc-arc -O2 -Wall -Wno-unused-function \
      -c "$SRC" -o "$TMP/$ARCH.o"

  if [ "$ARCH" = arm64e ]; then
    echo "== patch cpusubtype -> ABI v1"
    python3 fix_abi.py "$TMP/$ARCH.o" >/dev/null
  fi

  echo "== link $ARCH"
  $LD -dylib -arch $ARCH \
      -platform_version ios 15.0 16.5 \
      -install_name @loader_path/CtCleaner.dylib \
      -undefined dynamic_lookup \
      -F"$SDK/System/Library/Frameworks" \
      -framework UIKit -framework Foundation -framework CoreFoundation \
      -L"$SDK/usr/lib" -lSystem -lobjc -lc++ \
      -o "$TMP/$ARCH.dylib" "$TMP/$ARCH.o"
done

echo "== patch cfstring auth (arm64e)"
python3 patch_cfstring_auth.py "$TMP/arm64e.dylib"

echo "== lipo + 签名"
$LIPO -create "$TMP/arm64.dylib" "$TMP/arm64e.dylib" -output "$FAT"
$LDID -S "$FAT"

echo "== 架构确认"
$LIPO -info "$FAT"

echo "== 残留 dispatch/block 引用检查（应为空）"
$OBJDUMP --macho -p "$TMP/arm64e.dylib" | grep -E "_dispatch_|_Block_" || echo "无 dispatch/block 导入"

echo "== 自研未定义符号检查（应为空）"
MISSING=$("$NM" -u "$FAT" 2>/dev/null | grep -E "^_CT[A-Za-z]" | tr -d ' ')
if [ -n "$MISSING" ]; then
  echo "!!! 致命：存在未定义自研符号，装机将导致 bundle 载入失败："
  echo "$MISSING"
  exit 1
fi

ls -l "$FAT"
echo "== 编译完成：$FAT"
