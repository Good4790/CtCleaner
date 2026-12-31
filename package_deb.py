#!/usr/bin/env python3
"""把 dist/ 下的 dylib + plist 与 control/ 打成 iOS 可安装 deb（ar + xz）。"""
import os, tarfile, subprocess, sys, shutil, re, io, plistlib

W = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(W, "dist")
DATA_SRC = os.path.join(DIST, "Library")
CTL = os.path.join(W, "control")
VERSION = "1.0.0"
OUT = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
    DIST, f"CtCleaner_{VERSION}_arm64e.deb")

# filter 目标 bundle id（与 Config.h 一致），生成二进制 bplist。
BUNDLES = ["CtClient", "com.chinatelecom.CtClient", "com.ct.client"]
FILTER_PLIST = plistlib.dumps({"Filter": {"Bundles": BUNDLES}},
                              fmt=plistlib.FMT_BINARY)

WORK = os.path.join(W, "pkgwork")
shutil.rmtree(WORK, ignore_errors=True)
os.makedirs(WORK)


# rootless：包内条目必须带 var/jb 前缀，文件才落到 /var/jb/Library/...，
# ElleKit 扫描 /var/jb/Library/MobileSubstrate/DynamicLibraries/ 才能找到。
PREFIX = "var/jb/Library"


def entries(root):
    out = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort(); filenames.sort()
        rel = os.path.relpath(dirpath, root)
        dname = PREFIX if rel == "." else PREFIX + "/" + rel.replace(os.sep, "/")
        out.append((dname, os.path.join(root, rel) if rel != "." else root, True))
        for f in sorted(filenames):
            r = os.path.relpath(os.path.join(dirpath, f), root).replace(os.sep, "/")
            out.append((PREFIX + "/" + r, os.path.join(root, r), False))
    return out


def _entry_meta(ti, name, isdir, mode, size):
    ti.uid = ti.gid = 0
    ti.uname = "root"; ti.gname = "wheel"
    ti.mtime = 0
    ti.type = tarfile.DIRTYPE if isdir else tarfile.REGTYPE
    ti.mode = mode
    ti.size = size


def add_tar(t, name, src, isdir, mode):
    ti = tarfile.TarInfo(name)
    if isdir:
        _entry_meta(ti, name, True, 0o755, 0)
        t.addfile(ti)
    else:
        st = os.lstat(src)
        _entry_meta(ti, name, False, mode, st.st_size)
        with open(src, "rb") as fh:
            t.addfile(ti, fh)


def add_bytes_tar(t, name, data, mode):
    ti = tarfile.TarInfo(name)
    _entry_meta(ti, name, False, mode, len(data))
    t.addfile(ti, io.BytesIO(data))


# data.tar
data_tar = os.path.join(WORK, "data.tar")
# 本轮暂不附带现成 ChinaTelecom.dylib：它依赖 CydiaSubstrate，ElleKit 下
# 可能加载失败，且空实现 telecomLogin 有副作用风险；开屏拦截已由主插件承担。
SKIP_PREFIX = ("ChinaTelecom",)
with tarfile.open(data_tar, "w", format=tarfile.GNU_FORMAT) as t:
    for name, src, isdir in entries(DATA_SRC):
        base = os.path.basename(name)
        if any(base.startswith(p) for p in SKIP_PREFIX):
            continue
        if src.endswith(".plist"):
            add_bytes_tar(t, name, FILTER_PLIST, 0o644)
        else:
            mode = 0o755 if (isdir or src.endswith(".dylib")) else 0o644
            add_tar(t, name, src, isdir, mode)

# control.tar
control_tar = os.path.join(WORK, "control.tar")
with tarfile.open(control_tar, "w", format=tarfile.GNU_FORMAT) as t:
    ti = tarfile.TarInfo("./")
    ti.type = tarfile.DIRTYPE; ti.mode = 0o755
    ti.uid = ti.gid = 0; ti.uname = ti.gname = "root"; ti.mtime = 0; ti.size = 0
    t.addfile(ti)
    ctl_path = os.path.join(CTL, "control")
    st = os.stat(ctl_path)
    ti = tarfile.TarInfo("./control")
    ti.type = tarfile.REGTYPE; ti.mode = 0o644
    ti.uid = ti.gid = 0; ti.uname = ti.gname = "root"
    ti.size = st.st_size; ti.mtime = int(st.st_mtime)
    with open(ctl_path, "rb") as fh:
        t.addfile(ti, fh)

for f in ("data", "control"):
    p = os.path.join(WORK, f + ".tar")
    subprocess.check_call(["xz", "-9e", "-f", "-k", p])

# debian-binary
with open(os.path.join(WORK, "debian-binary"), "w") as fh:
    fh.write("2.0\n")

if os.path.exists(OUT):
    os.remove(OUT)
subprocess.check_call(
    ["ar", "rc", OUT, "debian-binary", "control.tar.xz", "data.tar.xz"],
    cwd=WORK)
print("built", OUT, os.path.getsize(OUT), "bytes")
