#!/usr/bin/env bash
# ============================================================
# 烧录 STM32F103C8T6 到 ST-Link
#
# Android / Termux: 普通用户进程拿不到 /dev/bus/usb 的权限,
#   必须由 Termux:API 打开设备, 再把文件描述符交给子进程。
#   termux-usb -E 会把 fd 放进 TERMUX_USB_FD, Termux 版 libusb
#   会优先用它, 于是 openocd 就能访问调试器。
# Linux / macOS / Windows(MSYS2): 直接调用 openocd, 走系统 libusb。
#
# 用法:
#   make flash                               # 自动检测设备
#   make flash USBPATH=/dev/bus/usb/001/015  # 指定设备
#   make flash-list                          # 只列设备, 不烧录
#
# 常见失败 "Permission request timeout.":
#   = 手机上的 USB 授权弹窗超时了, 必须看屏幕点【允许】。
#   本脚本会在调用前提示, 超时后自动重试。
# ============================================================

set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
TARGET=${TARGET:-STM32F103C8T6}
ELF="$ROOT/build/$TARGET.elf"

# transport select swd 必须排在 target cfg 之前:
# 放后面时 openocd 已经自动探测成 dapdirect, 会打 DEPRECATED 警告。
OCD_ARGS=(
	-f interface/stlink.cfg
	-c "transport select swd"
	-f target/stm32f1x.cfg
	-c "adapter speed 1000"
	-c "program $ELF verify reset exit"
)

is_android() { [ "$(uname -o 2>/dev/null)" = "Android" ]; }

# ---------- 修复被清掉的 Android 运行时环境 ----------
# termux-usb 最终靠 /system/bin/app_process 起 Java 代码, 它需要
# BOOTCLASSPATH / DEX2OATBOOTCLASSPATH。缺了不会报错, 而是 SIGABRT,
# 调用方表现为永久挂住。从 ssh 或工具派生的 shell 里经常就缺这两个。
# 非回调(TERMUX_USB_FD 为空)时才需要重入, 回调进程已由 termux-usb 给好环境。
if is_android && [ -z "${TERMUX_USB_FD:-}" ] && [ -z "${_FLASH_ENV_FIXED:-}" ] \
   && [ -z "${BOOTCLASSPATH:-}" ] && [ -x "$HERE/termux-env.sh" ]; then
	export _FLASH_ENV_FIXED=1
	exec "$HERE/termux-env.sh" bash "$HERE/flash.sh" "$@"
fi

# ---------- 只列设备 ----------
if [ "${1:-}" = "--list" ]; then
	if ! command -v termux-usb >/dev/null 2>&1; then
		echo "缺少 termux-usb: pkg install termux-api" >&2
		exit 1
	fi
	termux-usb -l 2>/dev/null | grep -o '/dev/bus/usb/[0-9][0-9]*/[0-9][0-9]*' | sed 's/^/  /'
	exit 0
fi

if [ ! -f "$ELF" ]; then
	echo "找不到 $ELF, 先执行 make" >&2
	exit 1
fi

# ---------- fd 已就绪(termux-usb 回调里) 或非 Android: 直接烧 ----------
if [ -n "${TERMUX_USB_FD:-}" ] || ! is_android; then
	exec openocd "${OCD_ARGS[@]}"
fi

# ---------- 以下仅 Android / Termux ----------
if ! command -v termux-usb >/dev/null 2>&1; then
	echo "缺少 termux-usb:" >&2
	echo "  pkg install termux-api   (并在 F-Droid 安装 Termux:API 应用)" >&2
	exit 1
fi

paths=()
if [ -n "${USBPATH:-}" ]; then
	paths=("$USBPATH")
else
	while IFS= read -r p; do
		[ -n "$p" ] && paths+=("$p")
	done < <(termux-usb -l 2>/dev/null | grep -o '/dev/bus/usb/[0-9][0-9]*/[0-9][0-9]*')
fi

if [ ${#paths[@]} -eq 0 ]; then
	echo "没有检测到 USB 设备。检查:" >&2
	echo "  1. ST-Link 是否插好 (OTG 线要支持数据传输, 不能是纯充电线)" >&2
	echo "  2. 手机 OTG 是否可用" >&2
	exit 1
fi

echo "检测到 ${#paths[@]} 个 USB 设备: ${paths[*]}"

MAX_TRY=${FLASH_TRY:-3}
last_p=""
for p in "${paths[@]}"; do
	last_p="$p"
	attempt=1
	while [ "$attempt" -le "$MAX_TRY" ]; do
		echo
		echo "=========================================================="
		echo " 通过 $p 烧录 (第 $attempt/$MAX_TRY 次)"
		echo " >>> 现在看手机屏幕, 点【允许 / 确定】USB 授权弹窗 <<<"
		echo "=========================================================="
		out=$(termux-usb -r -E -e "bash $HERE/flash.sh" "$p" 2>&1)
		rc=$?
		[ -n "$out" ] && printf '%s\n' "$out"

		[ "$rc" -eq 0 ] && exit 0

		case "$out" in
		*"Permission request timeout"*)
			echo "→ 授权弹窗超时, 重试..." >&2
			attempt=$((attempt + 1))
			continue
			;;
		*"No permission"*|*"Permission denied"*|*rejected*)
			echo "→ 授权被拒绝。检查 设置 > 应用 > Termux > 权限, 或重新插拔 ST-Link。" >&2
			break
			;;
		*"No such device"*)
			echo "→ 设备已消失(可能被拔掉), 换下一个。" >&2
			break
			;;
		*)
			# openocd 已经实际运行并报错 (接线/供电/目标芯片问题)
			echo "→ 该设备烧录失败, 详细原因见上面 openocd 输出。" >&2
			break
			;;
		esac
	done
done

echo >&2
echo "未烧录成功。按顺序排查:" >&2
echo "  1. 接线: ST-Link 的 SWDIO / SWCLK / GND / 3V3 接到板子" >&2
echo "  2. 供电: Blue Pill 是否上电 (3V3 或 USB)" >&2
echo "  3. 授权: 弹窗是否点了【允许】 (make flash 会提示)" >&2
echo "  4. 设备: make flash-list 看还在不在" >&2
echo "  5. 手动: termux-usb -r ${last_p:-/dev/bus/usb/001/001}" >&2
exit 1
