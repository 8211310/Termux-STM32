#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# 环境自检 —— 新环境配好后跑一次, 快速定位缺什么
#
#   make doctor
#
# 每条检查独立, 不会因为前面失败就中断。最后汇总失败项。
# ============================================================

set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TC=${TOOLCHAIN_DIR:-$HOME/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi}
PRIVLIB=$HOME/.local/lib/arm-none-eabi-host
GLIBC=/data/data/com.termux/files/usr/glibc
LOADER=$GLIBC/lib/ld-linux-aarch64.so.1

fails=0
warns=0

ok()   { printf '  \033[32m✓\033[0m %s\n' "$*"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$*"; fails=$((fails+1)); }
warn() { printf '  \033[33m!\033[0m %s\n' "$*"; warns=$((warns+1)); }
sec()  { printf '\n%s\n' "$*"; }

is_android() { [ "$(uname -o 2>/dev/null)" = "Android" ]; }

sec "1) 交叉编译器"
for t in gcc g++ objcopy size nm ar as ld strip objdump; do
	if ! command -v "arm-none-eabi-$t" >/dev/null 2>&1; then
		bad "arm-none-eabi-$t 不在 PATH"
		continue
	fi
	if v=$("arm-none-eabi-$t" --version 2>&1 | head -1); then
		ok "arm-none-eabi-$t — ${v:0:60}"
	else
		bad "arm-none-eabi-$t 无法运行: $v"
	fi
done

sec "2) 工具链 ELF 补丁状态"
GCCBIN=$(command -v arm-none-eabi-gcc 2>/dev/null || true)
if [ -z "$GCCBIN" ]; then
	warn "找不到 arm-none-eabi-gcc, 跳过此项"
elif ! command -v patchelf >/dev/null 2>&1; then
	warn "未安装 patchelf, 无法检查"
else
	interp=$(patchelf --print-interpreter "$GCCBIN" 2>/dev/null || echo "")
	rpath=$(patchelf --print-rpath "$GCCBIN" 2>/dev/null || echo "")
	needed=$(patchelf --print-needed "$GCCBIN" 2>/dev/null || echo "")

	if is_android; then
		if [ "$interp" = "$LOADER" ]; then
			ok "interpreter 指向 Termux glibc loader"
		else
			bad "interpreter 是 '$interp', 不是 $LOADER (跑 tools/fix-host-toolchain.sh)"
		fi
	fi
	case "$rpath" in
	"$PRIVLIB"*) ok "rpath 优先私有库目录" ;;
	*) warn "rpath 未优先私有库目录: $rpath" ;;
	esac
	if printf '%s\n' "$needed" | grep -qx 'libc\.so'; then
		bad "DT_NEEDED 里有裸名 libc.so —— 会撞上 Termux 的 ld script (跑 tools/fix-host-toolchain.sh)"
	else
		ok "DT_NEEDED 无裸名库"
	fi
fi

sec "3) Termux glibc 私有库目录"
if [ -d "$PRIVLIB" ]; then
	ok "存在 $PRIVLIB"
	if [ -L "$PRIVLIB/libc.so" ]; then
		ok "libc.so 是软链(指向真 ELF, 非 ld script)"
	elif [ -e "$PRIVLIB/libc.so" ]; then
		# 存在但不是软链: 必须本身是 ELF, 不能是 ld script
		if head -c 4 "$PRIVLIB/libc.so" 2>/dev/null | grep -q ELF; then
			ok "libc.so 是真实 ELF"
		else
			bad "$PRIVLIB/libc.so 是 ld script 而非共享库 (跑 tools/fix-host-toolchain.sh)"
		fi
	else
		bad "$PRIVLIB/libc.so 不存在 (跑 tools/fix-host-toolchain.sh)"
	fi
else
	bad "缺少 $PRIVLIB (跑 tools/fix-host-toolchain.sh)"
fi

sec "4) 构建产物"
if [ -f "$ROOT/build/STM32F103C8T6.elf" ] && [ -f "$ROOT/build/STM32F103C8T6.hex" ]; then
	ok "build/STM32F103C8T6.{elf,hex} 存在"
else
	warn "还没有构建产物, 跑 make"
fi

sec "5) 烧录环境"
if ! command -v openocd >/dev/null 2>&1; then
	bad "找不到 openocd"
else
	ok "openocd $(openocd --version 2>&1 | head -1 | awk '{print $4}')"
fi

if is_android; then
	if ! command -v termux-usb >/dev/null 2>&1; then
		bad "缺少 termux-usb (pkg install termux-api + F-Droid 装 Termux:API)"
	else
		ok "termux-usb 存在"
		if [ -n "${BOOTCLASSPATH:-}" ]; then
			ok "BOOTCLASSPATH 已就绪"
		else
			warn "BOOTCLASSPATH 缺失 —— termux-api 会静默 SIGABRT; flash.sh 会自动用 termux-env.sh 修复"
		fi
		# 设备枚举(只在环境可用时尝试, 避免挂住)
		if [ -x "$ROOT/tools/termux-env.sh" ]; then
			devs=$(timeout 25 "$ROOT/tools/termux-env.sh" termux-usb -l 2>/dev/null \
				| grep -o '/dev/bus/usb/[0-9][0-9]*/[0-9][0-9]*' || true)
			if [ -n "$devs" ]; then
				ok "USB 设备: $(echo $devs)"
			else
				warn "未枚举到 USB 设备 —— 检查 ST-Link 是否插好 / OTG 线是否支持数据"
			fi
		fi
	fi
else
	ok "非 Android 平台, 直接用系统 libusb"
fi

sec "结果"
if [ "$fails" -eq 0 ] && [ "$warns" -eq 0 ]; then
	printf '  \033[32m全部通过\033[0m\n'
elif [ "$fails" -eq 0 ]; then
	printf '  \033[33m%d 项提醒, 0 项失败\033[0m\n' "$warns"
else
	printf '  \033[31m%d 项失败\033[0m, %d 项提醒\n' "$fails" "$warns"
fi
echo
echo "完整排错文档: docs/termux-android.md"
[ "$fails" -eq 0 ]
