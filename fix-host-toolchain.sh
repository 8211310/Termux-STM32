#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# 让官方 Arm GNU Toolchain 在 Termux/Android 上跑起来
#
# 三个坑，逐个修：
#  1. Android 不允许在 app 数据目录建硬链接, tar 解压时会静默跳过
#     那 52 个硬链接条目(objcopy/ld/nm/as/strip 都在里面)。
#  2. 官方工具链是 glibc 程序,加载器路径 /lib/ld-linux-aarch64.so.1
#     在 Android 上不存在,必须 patchelf 指向 Termux 的 glibc loader;
#     gcc 会 execv cc1/as/ld,所以这些子进程也必须一起打补丁。
#  3. 不能把 rpath 直接指到 /usr/glibc/lib —— 那个目录里的
#     libc.so / libm.so 是给链接器用的 ASCII 链接脚本,不是 ELF。
#     一旦某个二进制把 DT_NEEDED 写成裸名 libc.so,加载器就会读到
#     脚本并报 "invalid ELF header"。所以单独建一个私有库目录,
#     里面只放真正的 .so 和裸名软链。
#
# 用法: bash tools/fix-host-toolchain.sh [工具链目录]
# ============================================================

set -euo pipefail

GLIBC=/data/data/com.termux/files/usr/glibc
LOADER=$GLIBC/lib/ld-linux-aarch64.so.1
TC=${1:-$HOME/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi}
# 私有库目录: 只含真 ELF,不含 ld script
PRIVLIB=$HOME/.local/lib/arm-none-eabi-host

if [ ! -d "$TC" ]; then
	echo "找不到工具链目录: $TC" >&2
	exit 1
fi
if [ ! -x "$LOADER" ]; then
	echo "找不到 Termux glibc 加载器: $LOADER" >&2
	echo "先执行: pkg install glibc-runner patchelf" >&2
	exit 1
fi
for c in patchelf readelf; do
	command -v "$c" >/dev/null 2>&1 || { echo "缺少 $c, 先 pkg install $c" >&2; exit 1; }
done

echo "==> 1/4 补回被 tar 跳过的硬链接条目"
TARBALL=$(ls "$TC".tar.xz "$HOME/$(basename "$TC").tar.xz" 2>/dev/null | head -1 || true)
if [ -n "$TARBALL" ] && [ -f "$TARBALL" ]; then
	python3 - "$TARBALL" "$(dirname "$TC")" <<'PY'
import os, subprocess, sys
tarball, outdir = sys.argv[1], sys.argv[2]
out = subprocess.run(["tar","-tvf",tarball], capture_output=True, text=True).stdout
made = 0
for line in out.splitlines():
    if " link to " not in line:
        continue
    left, target = line.split(" link to ", 1)
    path = os.path.join(outdir, left.split()[-1])
    target = os.path.join(outdir, target)
    if os.path.exists(path):
        continue
    if not os.path.exists(target):
        print("  跳过(目标缺失):", target)
        continue
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(target, "rb") as fh:
        data = fh.read()
    with open(path, "wb") as fh:
        fh.write(data)
    os.chmod(path, os.stat(target).st_mode)
    made += 1
print(f"  补回 {made} 个文件")
PY
else
	echo "  没找到 $(basename "$TC").tar.xz, 跳过 (若 objcopy 缺失请手动重解压)"
fi

echo "==> 2/4 建私有库目录 $PRIVLIB"
mkdir -p "$PRIVLIB"
# 带版本号的真库
for n in libc.so.6 libm.so.6 libdl.so.2 libpthread.so.0 librt.so.1 \
         libutil.so.1 libz.so.1 libstdc++.so.6 libgcc_s.so.1 libncurses.so.6 \
         libtinfo.so.6 libexpat.so.1; do
	[ -e "$GLIBC/lib/$n" ] && ln -sf "$GLIBC/lib/$n" "$PRIVLIB/$n"
done
# 裸名 -> 带版本号, 这样即使 DT_NEEDED 是裸名也不会落到 ld script 上
ln -sf libc.so.6       "$PRIVLIB/libc.so"
ln -sf libm.so.6       "$PRIVLIB/libm.so"
ln -sf libdl.so.2      "$PRIVLIB/libdl.so"
ln -sf libpthread.so.0 "$PRIVLIB/libpthread.so"
ln -sf librt.so.1      "$PRIVLIB/librt.so"
ln -sf libutil.so.1    "$PRIVLIB/libutil.so"
ls -1 "$PRIVLIB" | sed 's/^/  /'

echo "==> 3/4 给所有 ELF 打补丁 (interp + rpath)"
patched_exe=0
patched_lib=0
while IFS= read -r -d '' f; do
	[ -f "$f" ] || continue
	# 只处理真 ELF 文件, 跳过软链
	[ -L "$f" ] && continue
	magic=$(head -c 4 "$f" 2>/dev/null | od -An -tx1 | tr -d ' \n' || true)
	[ "$magic" = "7f454c46" ] || continue
	if patchelf --print-interpreter "$f" >/dev/null 2>&1; then
		patchelf --set-interpreter "$LOADER" \
		         --set-rpath "$PRIVLIB:$GLIBC/lib" "$f"
		patched_exe=$((patched_exe+1))
	else
		patchelf --set-rpath "$PRIVLIB:$GLIBC/lib" "$f"
		patched_lib=$((patched_lib+1))
	fi
done < <(find "$TC/bin" "$TC/libexec" "$TC/arm-none-eabi/bin" -type f -print0 2>/dev/null)
echo "  可执行文件 $patched_exe 个, 共享库 $patched_lib 个"

echo "==> 4/4 验证"
fail=0
for t in gcc g++ objcopy size nm ar as ld strip objdump; do
	p=$TC/bin/arm-none-eabi-$t
	[ -x "$p" ] || { echo "  ✗ 缺少 $p"; fail=1; continue; }
	if "$p" --version >/dev/null 2>&1; then
		echo "  ✓ $t"
	else
		echo "  ✗ $t: $("$p" --version 2>&1 | head -1)"
		fail=1
	fi
done

echo
echo "把编译器加入 PATH (已写入 ~/.zshrc 可忽略):"
echo "  export PATH=\"$TC/bin:\$PATH\""
if [ "$fail" -ne 0 ]; then
	echo "有组件未能运行, 见上面 ✗ 行" >&2
	exit 1
fi
echo "全部通过。"
