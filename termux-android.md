# 在 Android / Termux 上用这个模板编译并烧录 STM32

这份文档记录把一个 **为 Linux/Windows 设计的 STM32 Makefile 工程**移植到
**Termux（Android）** 的完整过程：遇到过的每一个坑、根因证据、修法、以及如何验证。

新环境按「快速开始」照做即可；出问题时看「五个坑的复盘」定位。

> 所有结论都在一台 Lenovo TB335FC（Android 15 / SDK 35 / arm64）上实测过。
> **编译与烧录已在真机上端到端跑通**（`STLINK V2J46S7` + STM32F103C8T6，
> openocd 输出 `** Verified OK **`，完整日志见第 5 章）。
> 仍未覆盖的部分（GDB 调试等）在第 5.2 节列明。

---

## 0. 目标环境

| 项 | 实测值 |
| --- | --- |
| 设备 | Lenovo TB335FC，Android 15（SDK 35），arm64 |
| Termux | 0.118.3，`TERMUX_MAIN_PACKAGE_FORMAT=debian` |
| 交叉编译器 | Arm GNU Toolchain 13.3.Rel1（gcc 13.3.1 / binutils 2.42.0） |
| openocd | 0.12.0+dev-02845-geda6152ee（自行编译） |
| make | GNU Make 4.4.1 |
| patchelf | 0.19.3 |
| 调试器 | ST-Link（VID:PID `0483:3748` 系列） |

---

## 1. 快速开始（新环境复现）

```bash
# 1) 依赖
pkg install make openocd patchelf binutils python3
pkg install termux-api          # 另需从 F-Droid 安装 Termux:API 应用

# 2) 官方 Arm GNU Toolchain（aarch64 宿主编译器的 Linux 版）
#    从 https://developer.arm.com/downloads/-/arm-gnu-toolchain-downloads 下载
#    arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi.tar.xz 到 ~/ 下
cd ~ && tar -xf arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi.tar.xz

# 3) 一键修复宿主机工具链（补硬链接 + 改加载器 + 建私有库目录）
cd <这个工程目录>
bash tools/fix-host-toolchain.sh

# 4) 把编译器加入 PATH（写入 ~/.zshrc / ~/.bashrc 常驻）
export PATH="$HOME/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi/bin:$PATH"

# 5) 自检
make doctor          # 逐项检查工具链、USB、环境
make                 # 编译

# 6) 烧录（执行后立刻看手机屏幕点【允许】）
make flash-list
make flash
```

`tools/fix-host-toolchain.sh` 是幂等的，怀疑环境坏了就重跑一次。

---

## 2. 五个坑的复盘

五个坑按**遇到顺序**排列。每个都给出：症状 → 证据 → 根因 → 修法 → 验证方式。

### 坑 1：`arm-none-eabi-gcc: No such file or directory`

**症状**

```
make: arm-none-eabi-gcc: No such file or directory
make: *** [Makefile:135: build/obj/User/main.o] Error 127
```

**先要澄清的一点**：openocd 只是**烧录器**，它不参与编译。装好 openocd 跟能不能
编译毫无关系。真正缺的是交叉编译器。

**证据**：工具链目录存在，但 `bin/` 里少了 `objcopy`、`ld`、`nm`、`as`、`strip`。
对比归档清单能看出丢了什么：

```bash
tar -tvf arm-gnu-toolchain-*.tar.xz | grep ' link to ' | wc -l   # → 52
```

**根因**：**Android 不允许在 app 数据目录创建硬链接。** 官方 tarball 里有 52 个
条目是硬链接（binutils 的各工具互为链接）。`tar` 遇到硬链接失败时只报警告、
退出码仍可能是 0，于是解压「看起来成功」，实际缺文件。

自己验证一下这个限制还在：

```bash
touch ~/.hl_a && ln ~/.hl_a ~/.hl_b
# ln: failed to create hard link '.hl_b' => '.hl_a': Permission denied
```

**修法**：按归档清单把硬链接条目补成**真实文件副本**（多占约 50 MB 磁盘）。
`tools/fix-host-toolchain.sh` 的第 1 步做这件事。

**验证**

```bash
ls ~/arm-gnu-toolchain-*/bin/ | wc -l     # 应为 33 个左右
ls ~/arm-gnu-toolchain-*/bin/arm-none-eabi-{objcopy,ld,nm,as,strip}
```

---

### 坑 2：`cc1: execv: No such file or directory`

**症状**

```
arm-none-eabi-gcc: fatal error: cannot execute
'.../libexec/gcc/arm-none-eabi/13.3.1/cc1': execv: No such file or directory
```

**证据**：文件是存在的，但它是 glibc 程序：

```bash
readelf -l .../bin/arm-none-eabi-gcc | grep interpreter
#   [Requesting program interpreter: /lib/ld-linux-aarch64.so.1]
```

Android 上没有 `/lib/ld-linux-aarch64.so.1`。

**根因**：官方工具链是**面向 glibc Linux 的二进制**，加载器路径写死在 ELF 头里。
Android 的 bionic 加载器不认这个路径。

**为什么只套 `grun` 不行**：`gcc` 是**自己 `execv`** 出 `cc1` / `as` / `ld` 的。
你用 `grun` 包住最外层 `gcc` 只能让 `gcc` 本身跑起来，它再去 exec 子进程时照样失败。
所以必须**给每个子进程的 ELF 都改加载器**。

**修法**：对 `bin/`、`libexec/`、`arm-none-eabi/bin/` 三个目录下所有 ELF 执行

```bash
patchelf --set-interpreter /data/data/com.termux/files/usr/glibc/lib/ld-linux-aarch64.so.1 \
         --set-rpath <私有库目录>:/data/data/com.termux/files/usr/glibc/lib <elf>
```

**验证**

```bash
arm-none-eabi-gcc --version      # 直接调用，不要套 grun
```

> 附带结论：**不要再用 `grun arm-none-eabi-gcc ...`**。打过补丁之后直接调用即可；
> 套 `grun` 反而会失败（`grun` 会再叠一层 `ld.so`，报
> `incorrect flag or binary to run`）。

---

### 坑 3：`libc.so: invalid ELF header`

**症状**

```
arm-none-eabi-gcc: error while loading shared libraries:
/data/data/com.termux/files/usr/glibc/lib/libc.so: invalid ELF header
```

**证据**：报错里那个文件根本不是共享库：

```bash
file /data/data/com.termux/files/usr/glibc/lib/libc.so
#   ASCII text            （362 字节）
head -4 /data/data/com.termux/files/usr/glibc/lib/libc.so
#   /* GNU ld script
#      Use the shared library, but some functions are only in the static library ... */
#   GROUP ( .../libc.so.6 .../libc_nonshared.a )
```

**根因**：Termux 的 glibc 目录里，`libc.so` 是**给链接器 `ld` 用的文本链接脚本**，
真正的共享库叫 `libc.so.6`。如果某个二进制的 `DT_NEEDED` 写的是**裸名 `libc.so`**
（没有版本号），动态加载器就会照着 rpath 找到这个脚本，读出来不是 ELF → 报错。

**这是个「自己挖的坑」**：修坑 2 时如果偷懒把 rpath 直接设成 `/usr/glibc/lib`，
就等于把裸名解析引到了脚本上。一旦任何工具/脚本（例如对某个二进制单独跑过
`glibc-runner -c`，它会 `patchelf --set-rpath <glibc>/lib`）把 `DT_NEEDED` 改成裸名，
立刻炸。

**修法**：建一个**私有库目录**，里面只放真 ELF，并给裸名建软链指到带版本号的库：

```
~/.local/lib/arm-none-eabi-host/
    libc.so      -> /usr/glibc/lib/libc.so.6      ← 软链，不是脚本
    libc.so.6    -> /usr/glibc/lib/libc.so.6
    libm.so      -> .../libm.so.6
    libm.so.6, libdl.so(2), libpthread.so(0), librt.so(1), libutil.so(1),
    libstdc++.so.6, libgcc_s.so.1, libz.so.1, libtinfo.so.6
```

然后 rpath 顺序为 **`私有目录:glibc/lib`** —— 私有目录优先，裸名就再也碰不到脚本。

**验证**（这条是对照实验，结论很硬）

```bash
# 造一个 NEEDED 是裸名 libc.so 的二进制
cp .../bin/arm-none-eabi-gcc ./old
patchelf --set-rpath /data/data/com.termux/files/usr/glibc/lib \
         --replace-needed libc.so.6 libc.so ./old
./old --version
# → .../glibc/lib/libc.so: invalid ELF header          ← 复现

cp .../bin/arm-none-eabi-gcc ./new
patchelf --set-rpath ~/.local/lib/arm-none-eabi-host:/data/data/.../glibc/lib \
         --replace-needed libc.so.6 libc.so ./new
./new --version
# → Arm GNU Toolchain 13.3.Rel1 ... 13.3.1               ← 修好了
```

检查自己环境里有没有裸名依赖：

```bash
patchelf --print-needed .../bin/arm-none-eabi-gcc
# 应该是 libc.so.6 / ld-linux-aarch64.so.1，不该出现裸 libc.so
```

---

### 坑 4：`make flash` → `Permission request timeout.`

**症状**

```
→ 尝试通过 /dev/bus/usb/001/015 烧录 ...
Permission request timeout.
  /dev/bus/usb/001/015 无法用于烧录, 换下一个设备
```

**根因**：`termux-usb -r` 的 `-r` 会让 Termux:API 在**手机屏幕上**弹一个
「允许 Termux 访问该 USB 设备？」对话框。不点，它等到超时返回这句话。
这既不是代码问题也不是接线问题。

**Android 权限模型**：普通 App 进程（uid 10236）**没有** `/dev/bus/usb` 的读权限：

```bash
ls /dev/bus/usb        # ls: Permission denied
```

必须由 Termux:API 应用（它持有 USB host 权限）打开设备，再把 **文件描述符**交给
子进程。Termux 版 libusb 认这个约定的环境变量 `TERMUX_USB_FD`。

**这条链路的证据**（自己可以复现）：

```bash
# 伪造一个不存在的 fd，看 libusb 是否走 Termux 分支
TERMUX_USB_FD=999 LIBUSB_DEBUG=4 openocd -f interface/stlink.cfg -c "init; shutdown" 2>&1 | grep termux
# → libusb: error [linux_termux_scan_devices] unable to get device info from fd 999
```

这说明 Termux 的 libusb 里编译进了 `linux_termux_scan_devices`，只要
`TERMUX_USB_FD` 有值就优先用它，而不是去扫 `/dev/bus/usb`。

**修法**：`tools/flash.sh` 封装完整链路

```
make flash
  └─ termux-usb -l                 列出设备（JSON 数组）
  └─ 对每个设备: termux-usb -r -E -e "bash tools/flash.sh" <path>
        ├─ -r  需要时弹授权
        ├─ -E  把 fd 放进 TERMUX_USB_FD（而不是当命令行参数传）
        └─ 回调里 TERMUX_USB_FD 已就绪 → exec openocd
```

`-E` 是关键：没有它，fd 会作为参数传给回调命令，openocd 不认识。
回调里传 `bash tools/flash.sh` 而不是 `$0`，因为 Termux 上**没有 `/usr/bin/env`**，
靠 `#!/usr/bin/env bash` 这个 shebang 会启动失败。

**两个 openocd 细节**（都实测过）

```bash
# 1) transport 必须在 target cfg 之前，否则 openocd 已自动探测成 dapdirect
openocd -f interface/stlink.cfg -c "transport select swd" -f target/stm32f1x.cfg ...
#   放后面仍会打: Warn : DEPRECATED: auto-selecting transport "swd (dapdirect)"

# 2) Blue Pill 在 1 MHz 以下跑不稳，显式设速
-c "adapter speed 1000"
```

**排查顺序**：弹窗超时 → 立刻看手机点【允许】；弹窗不出现 → 检查
设置 > 应用 > Termux > 权限；`termux-usb -l` 为空 → 线/OTG/供电。

---

### 坑 5：调用 `termux-usb` / `termux-battery-status` 永久挂住

这是最难查的一个，因为**没有任何报错**。

**症状**：命令不返回，不输出，`timeout` 只能 124 退出。

```
$ timeout 20 termux-usb -l
（20 秒无输出，被 timeout 杀掉）
```

但同一个命令在另一个终端里**秒回**：

```
❯ termux-usb -l
[
  "/dev/bus/usb/001/015"
]
```

**证据**：翻 logcat 才看到真相 —— 不是挂起，是**崩溃后没人收尸**：

```
F libc  : Fatal signal 6 (SIGABRT) in tid 15767 (app_process)
F DEBUG : Cmdline: /system/bin/app_process -Xnoimage-dex2oat /
          com.termux.termuxam.Am broadcast --user 0
          -n com.termux.api/.TermuxApiReceiver --es api_method BatteryStatus
F DEBUG : Abort message: 'Check failed: !location.empty()
          BOOTCLASSPATH and DEX2OATBOOTCLASSPATH must not be empty'
```

**根因**：`termux-usb` / `termux-battery-status` 最终都靠 `/system/bin/app_process`
启动 Java 代码。`app_process` 需要 Android 运行时变量
`BOOTCLASSPATH`、`DEX2OATBOOTCLASSPATH` 等。缺了它**不报错，直接 SIGABRT**；
调用方在等一个永远不会回的 socket → 表现为永久挂住。

**定位方法**（这是这次排查最有用的一招）：对比每一层进程的环境。

```bash
python3 - <<'PY'
for pid in (7059, 29182, 29183):
    raw = open(f"/proc/{pid}/environ","rb").read()
    env = dict(kv.split(b"=",1) for kv in raw.split(b"\0") if b"=" in kv)
    print(pid, len(env), b"BOOTCLASSPATH" in env)
PY
```

实测结果（**逐层对比是决定性证据**）：

| 进程 | 变量数 | 有 BOOTCLASSPATH |
| --- | --- | --- |
| `com.termux` 主进程 (7059) | 18 | 有 |
| `sshd-session` (29182) | 50 | 有 |
| `zsh -l` 祖父进程 (29183) | 37 | 有 |
| 我的 shell | **15** | **没有** |

祖先进程全都有，到最内层被清空了 —— 工具在 spawn 子 shell 时没继承这些变量。

**同时排除掉的假设**（都实测过，避免后人重复踩）：

- ~~网络命名空间隔离~~：两者都是 `net:[4026531840]`，一致
- ~~SELinux 域不同~~：两者都是 `u:r:untrusted_app_27:s0:c236,c256,c512,c768`
- ~~SSH 会话不能访问~~：**错的**。祖先进程就在 sshd 下，照样有完整环境
- ~~只补 4 个变量就够~~：不够，实测仍超时（仅补 `BOOTCLASSPATH`、
  `DEX2OATBOOTCLASSPATH`、`ANDROID_ROOT`、`ANDROID_DATA` 仍然挂）

**修法**：`tools/termux-env.sh` —— 沿父进程链向上找到第一个带
`BOOTCLASSPATH` 的进程，借它的 `/proc/<pid>/environ` 来跑命令。
只补缺失变量，不覆盖当前 `PATH`（否则工具链设置会被冲掉）。

```bash
./tools/termux-env.sh termux-usb -l
./tools/termux-env.sh termux-battery-status
```

**验证**（修前 vs 修后）

```bash
timeout 8 termux-battery-status      # 修前: exit 124, 0 字节输出
./tools/termux-env.sh termux-battery-status
# 修后: exit 0
# {"present": true, "technology": "Li-ion", "percentage": 93, ...}
```

`tools/flash.sh` 已自动接入：检测到 Android 且缺 `BOOTCLASSPATH` 时自动重入
wrapper，用 `_FLASH_ENV_FIXED` 防递归。

---

## 3. 编译环节顺手修的问题

移植过程中还修了两个**与 Android 无关**的普通代码问题，新环境也可能碰上。

### 3.1 `User/main.c` 引脚宏改名后未同步

`MX_GPIO_Init()` 里还在用旧的 `LED_Pin` / `LED_GPIO_Port`，而宏已经改名为
`RED_LED_*` / `GREEN_LED_*` / `BLUE_LED_*`，编译报 undeclared。

修法：初始化改成三个 LED 各自的 Pin/Port，并同时使能 GPIOA + GPIOB 时钟。

### 3.2 旧的 `flash` 目标在 Android 上不可能成功

原 Makefile 直接 `openocd ...`，Android 上必然 `open can't open /dev/bus/usb`。
已改为调用 `tools/flash.sh`，由脚本按平台分流（非 Android 仍直接透传给 openocd）。

---

## 4. 验证清单

一个新环境配好后，按顺序跑，全部通过才算就绪。

```bash
# ① 工具链九件套都能执行
for t in gcc g++ objcopy size nm ar as ld strip objdump; do
  printf '%-8s ' $t; arm-none-eabi-$t --version 2>&1 | head -1
done

# ② 加载器/rpath 正确
patchelf --print-interpreter "$(which arm-none-eabi-gcc)"
#   → /data/data/com.termux/files/usr/glibc/lib/ld-linux-aarch64.so.1
patchelf --print-rpath "$(which arm-none-eabi-gcc)"
#   → ~/.local/lib/arm-none-eabi-host:/data/data/.../glibc/lib
patchelf --print-needed  "$(which arm-none-eabi-gcc)"
#   → libc.so.6 / ld-linux-aarch64.so.1   （不能有裸 libc.so）

# ③ 全量编译
make clean && make
#   期望: Flash 4568 / 65536 (6.97%), RAM 1040 / 20480 (5.08%), exit 0

# ④ termux-api 通路
./tools/termux-env.sh termux-battery-status | head -3    # 能出 JSON

# ⑤ USB 枚举
./tools/termux-env.sh termux-usb -l                      # 应列出 /dev/bus/usb/...

# ⑥ 烧录
make flash                                               # 看屏幕点【允许】
```

也可以直接 `make doctor`（本仓库提供的一键自检）。它会逐项检查工具链九件套、
ELF 补丁状态、私有库目录、构建产物、烧录通路，最后汇总失败/提醒项。

本机实测结果（一次完整走通）:

| 项 | 结果 |
| --- | --- |
| 工具链 10 个可执行文件 | ✓ 全部可运行 |
| interpreter / rpath / DT_NEEDED | ✓ 三项均正确 |
| 私有库目录 `libc.so` | ✓ 软链指向真 ELF |
| `make` 全量构建 | ✓ Flash 4568 B (6.97%) / RAM 1040 B (5.08%) |
| `make bin` | ✓ 生成 4568 B `.bin` |
| `make compdb` | ✓ 生成 `compile_commands.json` |
| `make doctor` | ✓ 0 失败 |
| `make flash` | ✓ `** Verified OK **` |

---

## 5. 端到端实测记录

### 5.1 真实烧录（已通过）

`STLINK V2J46S7 (API v2) VID:PID 0483:3748` + STM32F103C8T6（Blue Pill）实测：

```
$ make flash
检测到 1 个 USB 设备: /dev/bus/usb/001/015

==========================================================
 通过 /dev/bus/usb/001/015 烧录 (第 1/3 次)
 >>> 现在看手机屏幕, 点【允许 / 确定】USB 授权弹窗 <<<
==========================================================
Open On-Chip Debugger 0.12.0+dev-02845-geda6152ee
adapter speed: 1000 kHz
Info : STLINK V2J46S7 (API v2) VID:PID 0483:3748
Info : Target voltage: 3.199473
Info : Unable to match requested speed 1000 kHz, using 950 kHz
Info : clock speed 950 kHz
Info : SWD DPIDR 0x1ba01477
Info : [stm32f1x.cpu] Cortex-M3 r1p1 processor detected
Info : [stm32f1x.cpu] Examination succeed
[stm32f1x.cpu] halted due to debug-request, current mode: Thread
** Programming Started **
Info : device id = 0x20036410
Info : flash size = 64 KiB
Warn : Adding extra erase range, 0x080011d8 .. 0x080013ff
** Programming Finished **
** Verify Started **
** Verified OK **
** Resetting Target **
shutdown command invoked
```

关键行解读：

- `STLINK V2J46S7 ... VID:PID 0483:3748` — fd 传递成功，openocd 真的握到了调试器
- `Target voltage: 3.199473` — 目标板供电正常（3.3V）
- `Cortex-M3 r1p1 processor detected` / `Examination succeed` — SWD 链路通
- `flash size = 64 KiB` — 芯片识别正确（C8T6 = 64KB Flash）
- `** Verified OK **` — **写入并回读校验全部通过**，这是端到端成功的硬标志
- `Warn : Adding extra erase range` — 正常行为：最后的擦除块（1KB 对齐）超出
  镜像末尾，openocd 顺手把整个块擦掉，不影响功能
- `Unable to match requested speed 1000 kHz, using 950 kHz` — ST-Link 时钟
  分频做不到正好 1 MHz，退到 950 kHz。**无害**，需要精确值时改成
  `adapter speed 950`

因此**授权弹窗这一环是必经步骤**：`make flash` 会打印提示，看到后立刻在
手机上点【允许】。点慢了就是坑 4 里的 `Permission request timeout.`。

### 5.2 仍未覆盖的部分

- **`arm-none-eabi-gdb`**：需 `libncurses.so.5`，Termux 提供 `.so.6`，
  当前不可用。编译与烧录不需要它，未处理。若要用 GDB 调试，可考虑
  `pkg install ncurses` 后自行建 `.so.5` 软链，或在 proot 的 glibc 环境里跑。
- **不同 Android 版本 / 厂商 ROM** 对 `termux-usb` 的行为可能有差异，
  本文结论基于 Android 15（SDK 35）实测。权限弹窗的具体样式各 ROM 不同。
- **调试（debug）流程**：本文只覆盖「编译 + 烧录 + 校验」，没有验证
  `openocd` + `gdb` 断点调试。

---

## 6. 附录：关键路径与环境变量

| 项 | 路径 |
| --- | --- |
| 工具链 | `~/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi` |
| 私有库目录 | `~/.local/lib/arm-none-eabi-host` |
| glibc 加载器 | `/data/data/com.termux/files/usr/glibc/lib/ld-linux-aarch64.so.1` |
| glibc 库目录 | `/data/data/com.termux/files/usr/glibc/lib` |
| openocd 脚本 | `/data/data/com.termux/files/usr/local/share/openocd/scripts` |
| 构建产物 | `build/STM32F103C8T6.{elf,hex,bin,map}` |

| 环境变量 | 作用 |
| --- | --- |
| `TERMUX_USB_FD` | Termux 版 libusb 优先使用的设备 fd（由 `termux-usb -E` 设置） |
| `BOOTCLASSPATH` / `DEX2OATBOOTCLASSPATH` | `app_process` 必需；缺则 SIGABRT |
| `USBPATH` | 指定烧录设备，如 `make flash USBPATH=/dev/bus/usb/001/015` |
| `FLASH_TRY` | 授权弹窗超时的重试次数，默认 3 |
| `TARGET` | 目标名，默认 `STM32F103C8T6` |

---

## 7. 相关脚本

| 脚本 | 职责 |
| --- | --- |
| `tools/fix-host-toolchain.sh` | 补硬链接、改加载器与 rpath、建私有库目录（幂等） |
| `tools/termux-env.sh` | 修复被清掉的 Android 运行时环境后执行命令 |
| `tools/flash.sh` | 跨平台烧录；Android 上走 termux-usb fd 传递 + 授权重试 |
