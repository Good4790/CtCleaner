#!/usr/bin/env python3
"""把探针 dylib + filter plist + control 打成 rootless arm64e deb（ar + xz）。"""
import os, tarfile, subprocess, io, plistlib, shutil

W = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(W, "dist")
DATA_SRC = os.path.join(DIST, "Library")
OUT = os.path.join(DIST, "CtProbe_1.0.0_arm64e.deb")

# v2 验证阶段：先指向确定会注入的 springboard，确认 dylib 结构能被加载；
# 结构通过后再收窄回中国电信。
BUNDLES = ["com.apple.springboard"]
# 对齐本机生效第三方 App 插件（QQMsgListTopAd）：用 XML 文本 plist，
# 不用 bplist00，排除解析器对二进制 plist 兼容不佳的可能。
FILTER_PLIST = plistlib.dumps({"Filter": {"Bundles": BUNDLES}},
                              fmt=plistlib.FMT_XML)

CONTROL = (
    "Package: com.ct.probe\n"
    "Name: CtProbe\n"
    "Version: 1.0.0\n"
    "Architecture: iphoneos-arm64e\n"
    "Section: Tweaks\n"
    "Depends: mobilesubstrate\n"
    "Maintainer: SaandanYan\n"
    "Author: SaandanYan\n"
    "Description: Minimal loader probe for CtClient injection diagnosis.\n"
)

PREFIX = "var/jb/Library/MobileSubstrate/DynamicLibraries"
WORK = os.path.join(W, "pkgwork")
shutil.rmtree(WORK, ignore_errors=True)
os.makedirs(WORK)


def meta(ti, mode, isdir, size=0):
    ti.uid = ti.gid = 0
    ti.uname = "root"; ti.gname = "wheel"
    ti.mtime = 0
    ti.type = tarfile.DIRTYPE if isdir else tarfile.REGTYPE
    ti.mode = mode
    ti.size = size


# data.tar：目录条目 + dylib（来自磁盘）+ filter plist（字节生成，不依赖落盘）
data_tar = os.path.join(WORK, "data.tar")
with tarfile.open(data_tar, "w", format=tarfile.GNU_FORMAT) as t:
    dnames = ["var/jb", "var/jb/Library", "var/jb/Library/MobileSubstrate",
              "var/jb/Library/MobileSubstrate/DynamicLibraries"]
    for d in dnames:
        ti = tarfile.TarInfo(d); meta(ti, 0o755, True)
        t.addfile(ti)

    for dirpath, _, filenames in os.walk(DATA_SRC):
        for f in sorted(filenames):
            if not f.endswith(".dylib"):
                continue
            full = os.path.join(dirpath, f)
            st = os.lstat(full)
            ti = tarfile.TarInfo(PREFIX + "/" + f)
            meta(ti, 0o755, False, st.st_size)
            with open(full, "rb") as fh:
                t.addfile(ti, fh)

    ti = tarfile.TarInfo(PREFIX + "/CtProbe.plist")
    meta(ti, 0o644, False, len(FILTER_PLIST))
    t.addfile(ti, io.BytesIO(FILTER_PLIST))

# control.tar
control_tar = os.path.join(WORK, "control.tar")
with tarfile.open(control_tar, "w", format=tarfile.GNU_FORMAT) as t:
    ti = tarfile.TarInfo("./"); meta(ti, 0o755, True)
    t.addfile(ti)
    cb = CONTROL.encode("utf-8")
    ti = tarfile.TarInfo("./control"); meta(ti, 0o644, False, len(cb))
    t.addfile(ti, io.BytesIO(cb))

for f in ("data", "control"):
    subprocess.check_call(["xz", "-9e", "-f", "-k", os.path.join(WORK, f + ".tar")])

with open(os.path.join(WORK, "debian-binary"), "w") as fh:
    fh.write("2.0\n")

if os.path.exists(OUT):
    os.remove(OUT)
subprocess.check_call(
    ["ar", "rc", OUT, "debian-binary", "control.tar.xz", "data.tar.xz"],
    cwd=WORK)
print("built", OUT, os.path.getsize(OUT), "bytes")
