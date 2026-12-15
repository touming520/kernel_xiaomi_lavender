#!/usr/bin/env bash
# 在 WSL2 Ubuntu 里本地编译：Predator Stormbreaker 4.4.205 (commit 91e6e0f9) + SukiSU builtin-new
# 和 GitHub Actions 工作流做的事完全等价，但所有输出都落盘成日志，不会"连 log 都没有"。
#
# 用法（在 WSL 终端里）：
#   bash /mnt/e/chinese/lavender-kernel-build/local-build/build-in-wsl.sh
# 可选参数：stock.config 路径（默认用 Windows 这边的 stock.config）

set -euo pipefail

STOCK_CFG="${1:-/mnt/e/chinese/lavender-kernel-build/stock.config}"
WORK="$HOME/lavender-build"
SRC="$WORK/src"
LOGS="$WORK/logs"
DIST="$WORK/dist"
COMMIT="91e6e0f99925ff2f3e0ebb99783cf31b296a6040"

mkdir -p "$WORK" "$LOGS" "$DIST"

log() { echo "[$(date +%H:%M:%S)] $*"; }

# ---------- 1. 依赖 ----------
log "== 1/8 安装编译依赖（要 sudo 密码，期间可能提示） =="
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
    git curl ca-certificates bc bison flex libssl-dev libelf-dev \
    cpio zip unzip gcc make perl python3

# ---------- 2. 工具链：原厂 CI 同款 clang 12.0.6 ----------
log "== 2/8 拉工具链 sohamxda7/llvm-stable (clang 12.0.6 + gcc64 + gcc32) =="
if [ ! -x "$WORK/clang/bin/clang" ]; then
    git clone --depth=1 https://github.com/sohamxda7/llvm-stable "$WORK/clang"
fi
if [ ! -x "$WORK/gcc/bin/aarch64-linux-android-ld" ]; then
    git clone --depth=1 -b gcc64 https://github.com/sohamxda7/llvm-stable "$WORK/gcc"
fi
if [ ! -d "$WORK/gcc32/bin" ]; then
    git clone --depth=1 -b gcc32 https://github.com/sohamxda7/llvm-stable "$WORK/gcc32"
fi
"$WORK/clang/bin/clang" --version | head -1 | tee "$LOGS/toolchain.log"
if ! "$WORK/clang/bin/clang" --version >/dev/null 2>&1; then
    echo "clang 起不来，看上面报错（缺共享库的话：sudo apt-get install -y libtinfo5 libncurses5）" | tee -a "$LOGS/toolchain.log"
    exit 1
fi

# ---------- 3. 原厂内核源码（锁定 commit） ----------
log "== 3/8 拉原厂内核源码 @ $COMMIT =="
if [ ! -f "$SRC/Makefile" ]; then
    mkdir -p "$SRC"
    git -C "$SRC" init -q
    git -C "$SRC" remote add origin https://github.com/stormbreaker-project/kernel_xiaomi_lavender.git
    git -C "$SRC" fetch --depth=1 origin "$COMMIT" 2>&1 | tee "$LOGS/fetch-src.log"
    git -C "$SRC" checkout -q FETCH_HEAD
fi
git -C "$SRC" log -1 --format='SOURCE %H %ad %s' --date=short | tee "$LOGS/source.log"

# ---------- 4. AnyKernel3 + SukiSU ----------
log "== 4/8 拉 AnyKernel3 + SukiSU(builtin-new) =="
if [ ! -f "$WORK/AnyKernel/anykernel.sh" ]; then
    git clone --depth=1 -b lavender https://github.com/RooGhz720/AnyKernel3 "$WORK/AnyKernel"
fi
if [ ! -f "$WORK/KernelSU/kernel/Kconfig" ]; then
    git clone -b builtin-new https://github.com/SukiSU-Nova/SukiSU-Nova.git "$WORK/KernelSU"
fi
git -C "$WORK/KernelSU" log -1 --format='SUKISU %H %s' | tee "$LOGS/sukisu.log"

# ---------- 5. 改 anykernel.sh + 集成 SukiSU ----------
log "== 5/8 改 anykernel.sh、集成 SukiSU 到 drivers/kernelsu =="
python3 - "$WORK/AnyKernel/anykernel.sh" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s2 = re.sub(r"supported\.versions=[^;\n]*", "supported.versions=10 - 14", s)
assert s2 != s, "supported.versions not found"
s3 = re.sub(r"ramdisk_compression=[^;\s]*", "ramdisk_compression=none", s2)
assert s3 != s2, "ramdisk_compression not found"
open(p, "w", encoding="utf-8").write(s3)
for line in s3.splitlines():
    if "supported.versions" in line or "ramdisk_compression" in line:
        print("anykernel.sh:", line.strip())
PY

cd "$SRC"
ln -sfn ../KernelSU/kernel drivers/kernelsu
grep -q 'kernelsu' drivers/Makefile || echo 'obj-$(CONFIG_KSU) += kernelsu/' >> drivers/Makefile
grep -q 'drivers/kernelsu/Kconfig' drivers/Kconfig || sed -i '/^endmenu/i source "drivers/kernelsu/Kconfig"' drivers/Kconfig
tail -2 drivers/Makefile
grep -n kernelsu drivers/Kconfig

# ---------- 6. 配置：原厂 stock.config + KSU 两项 ----------
log "== 6/8 配置内核（stock.config + CONFIG_KSU + CONFIG_KSU_TAMPER_SYSCALL_TABLE） =="
cd "$SRC"
mkdir -p out
if [ -f "$STOCK_CFG" ]; then
    cp "$STOCK_CFG" out/.config
    echo "using stock.config: $STOCK_CFG"
else
    cp arch/arm64/configs/lavender-perf_defconfig out/.config
    echo "WARNING: $STOCK_CFG 不存在，退回 lavender-perf_defconfig"
fi

python3 - <<'PY'
import re
p = "out/.config"
t = open(p, encoding="utf-8", errors="replace").read()

def setv(t, k, v):
    if re.search(r"^" + k + r"=.*$", t, re.M):
        return re.sub(r"^" + k + r"=.*$", k + "=" + v, t, flags=re.M)
    if re.search(r"^# " + k + r" is not set$", t, re.M):
        return re.sub(r"^# " + k + r" is not set$", k + "=" + v, t, flags=re.M)
    return t + "\n" + k + "=" + v + "\n"

for k, v in [("CONFIG_KSU", "y"), ("CONFIG_KSU_TAMPER_SYSCALL_TABLE", "y")]:
    t = setv(t, k, v)
    print("set", k, "=", v)
open(p, "w", encoding="utf-8").write(t)
PY

make O=out ARCH=arm64 olddefconfig 2>&1 | tee "$LOGS/defconfig.log"
echo "=== 关键配置核对 ==="
grep -E "^CONFIG_(KSU|KSU_TAMPER_SYSCALL_TABLE|KSU_HACK_ARM64_BRANCH_LINK|SECURITY_SELINUX|SECCOMP|KALLSYMS|KALLSYMS_ALL|LOCALVERSION|SND_SOC_660|FINGERPRINT_FPC1020|FINGERPRINT_GF3208)=" out/.config || true

# ---------- 7. 编译 ----------
log "== 7/8 编译（日志写到 $LOGS/build.log，可以另开终端 tail -f 看进度） =="
export ARCH=arm64
export SUBARCH=arm64
export KBUILD_BUILD_USER=sohamsen
export KBUILD_BUILD_HOST=circleci
export PATH="$WORK/clang/bin:$WORK/gcc/bin:$WORK/gcc32/bin:$PATH"

set +e
make -j"$(nproc)" O=out \
    ARCH=arm64 \
    CC=clang \
    CLANG_TRIPLE=aarch64-linux-gnu- \
    CROSS_COMPILE=aarch64-linux-android- \
    CROSS_COMPILE_ARM32=arm-linux-androideabi- \
    V=0 2>&1 | tee "$LOGS/build.log"
RC=$?
set -e
if [ "$RC" -ne 0 ] || [ ! -s out/arch/arm64/boot/Image.gz-dtb ]; then
    echo "!!! 编译失败 (rc=$RC)，把 $LOGS/build.log 最后 60 行发我："
    tail -60 "$LOGS/build.log" || true
    exit 1
fi
ls -lh out/arch/arm64/boot/Image.gz-dtb

# ---------- 8. 打包 ----------
log "== 8/8 打包 AnyKernel3 zip =="
cd "$WORK/AnyKernel"
cp "$SRC/out/arch/arm64/boot/Image.gz-dtb" .
STAMP=$(date +%Y%m%d-%H%M%S)
ZIP="Predator-Stormbreaker-lavender-sukisu-${STAMP}.zip"
rm -f Predator-Stormbreaker-lavender-sukisu-*.zip
zip -r9 "$ZIP" * -x "$ZIP" >/dev/null
mv "$ZIP" "$DIST/"
ls -lh "$DIST/$ZIP"
log "完成！产物：$DIST/$ZIP"
log "复制到 Windows 桌面/任意目录后即可在 TWRP 或 Kernel Flasher 里刷入（先备份当前 boot）。"
