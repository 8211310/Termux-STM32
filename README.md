# Termux编译原生工具链烧录STM32
## 前情
对，因为我没有轻薄本，又要适应学校的嵌入式课程，只能在这台联想小新平板上烧板子。但是termux对STM32烧录是要什么没什么的。所以自己摸索（AI提示）出了一套bionic libc原生开发工具链。以下是开发流程。
## 1. 源码
建议直接用HAL库+make，方便学习HAL使用+翻阅源码搞懂寄存器原理。当然按照个人习惯来（总之STMCubeIDE或者Keil肯定是没法在Android上跑的……）

不知道怎么做的，可以无脑用我用的，打包好的预制模板，链接贴上：
https://github.com/shadowzhz/STM32-Template.git
后续的开发都是围绕这个模板来的
## 2. 编译工具
Termux缺少arm-none-eabi工具套件，和烧录工具，极简解决是proot，但是我不想镜像，那就只能通过patchelf，解决glibc和bionic libc的差异，做一套完整的工具链。
```sh
# 在 Termux (非 proot) 下
pkg install glibc  # 或按你用的 termux-glibc 项目安装
# 下载官方工具链（aarch64 主机版）
curl -LO https://developer.arm.com/-/media/Files/downloads/gnu/13.3.rel1/binrel/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi.tar.xz
tar -xf arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi.tar.xz
export PATH=$PWD/arm-gnu-toolchain-13.3.rel1-aarch64-arm-none-eabi/bin:$PATH
```
首先在termux里准备glibc环境，然后下载官方工具，解压，然后patch。其中解压和patch都踩坑了，详细修补方案在TODO，大致流程是patch每一个bin文件，让其指向合理的glibc库。虽然最后能跑，但是还是会有很多问题，用起来不丝滑。之后就替换成了本地编译（见后文）。

比起编译，我现在更想知道能不能烧录到板子上，基本链路能不能通。

## 3. 烧录工具
参考预制模板，使用openocd烧录。openocd依旧没有Termux包，那就下载源码编译。
>这是AI参与最少的一环了（

从github下载源码，通过configure生成Makefile，再make，make install，基本流程走一遍
但毕竟是源码编译，走基本流程肯定会报错的。
```
checking whether to build Doxygen as PDF... no
checking for jimtcl >= 0.79... no
checking for jim.h... no
configure: error: jimtcl is required but not found via pkg-config and system includes

u0_a236@localhost:~/programming/projects/github/openocd [master] [1] ^26sec
❯ pkg install jimtcl                                                                                                                                            20:39:41
Checking availability of current mirror:
[*] https://mirrors.cernet.edu.cn/termux/apt/termux-main: ok
Reading package lists... Done
Building dependency tree... Done
Reading state information... Done
E: Unable to locate package jimtcl
```
首先是报缺少jimtcl，一个Termux依旧没有的库，那就下载jimtcl源码，编译。

```sh
git clone https://github.com/msteveb/jimtcl.git
cd jimtcl
./configure --minimal  # 使用 --minimal 可减少对 openssl/zlib 的依赖
make
make install
```
jimtcl编译的异常顺利，很快就安装了。
但很快踩了第二个坑：路径
Termux为了规避Android底层root不开放的原理，把所有的环境都通过$PREFIX变量打包到自己的包目录下。
但是jimtcl在configure的时候没指定$PREFIX，所以报错：
```
u0_a236@localhost:~/programming/projects/github/jimtcl [master] ^4699ms
❯ make install                                                                                                                                                  21:08:33
mkdir -p /usr/local/bin
mkdir: cannot create directory ‘/usr’: Read-only file system
make: *** [Makefile:89: install-exec] Error 1
```
最开始是怀疑Makefile没有主动采用$PREFIX，于是开始翻Makefile，尝试手工Patch，找到了一个`DESTDIR`的变量，但是没翻到定义在哪了。
问AI知道这个变量是约定俗成的，没定义就是空的，等于不存在。
同时AI给出的解决方法是`./configure --prefix=$HOME/.local`，加入prefix前缀指定位置。这里为了和pkg默认安装的包隔离，下载到了`~/.local`目录，同时别忘了将`~/.local/bin`加入到PATH里。
jimtcl解决，现在build openocd。
但openocd的configure还是找不到jimtcl
```
checking for jimtcl >= 0.79... no
checking for jim.h... no
configure: error: jimtcl is required but not found via pkg-config and system includes
```
通过AI了解需要
```sh
export PKG_CONFIG_PATH=$HOME/.local/lib/pkgconfig:$PKG_CONFIG_PATH
./configure
```
成功找到……
然后我就直接执行了，忘了给configure加prefix，make install报错目录不可写……
本着不想重编译，直接编辑DESTDIR：
```sh
make install DESTDIR＝$HOME/.local
```
本来以为`DESTDIR`和`$PREFIX`是一个东西，结果make把.local直接当成了根目录，又新建的usr目录……
已老实。
重新configure，重新make，make install
openocd跑通。
```sh
u0_a236@localhost:~/.local/bin ^2015ms
❯ openocd                                                                                                                                                        6:33:20
Open On-Chip Debugger 0.12.0+dev-02845-geda6152ee (2026-12-09-13:18)
Licensed under GNU GPL v2
For bug reports, read
        http://openocd.org/doc/doxygen/bugs.html
embedded:startup.tcl:88: Error: Can't find openocd.cfg
Traceback (most recent call last):
  File "embedded:startup.tcl", line 88, in script
    find openocd.cfg
Info : Listening on port 6666 for tcl connections
Info : Listening on port 4444 for telnet connections
Error: Debug Adapter has to be specified, see "adapter driver" command
```
如果是root之后的设备，直接su之后make flash就可以烧录了。
但大部分的设备没有root，就只能用termux-usb获取设备指针，然后传入openocd
（呃呃呃这里没有学会，给贴出来[AI改的文档](termux-android.md)和[代码](flash.sh)吧）
至此，烧录工具源码编译完成。

## 4. 编译编译工具
需要下载三个源码，分别是binutils，gcc和newlib。
binutils是最好编译的，一次成功
```sh
export TARGET=arm-none-eabi
export PREFIX=$HOME/arm-none-eabi-min
export PATH=$PREFIX/bin:$PATH

mkdir -p $SRC/build/binutils
cd $SRC/build/binutils
$SRC/binutils/configure \
  --target=$TARGET \
  --prefix=$PREFIX \
  --disable-nls \
  --disable-werror \
  --disable-gdb \
  --disable-gdbserver \
  --disable-sim
make -j$(nproc)
make install
```
然后是gcc，碰到了有关fgets和fgets_unlock的问题，没搞懂也深知自己功底不足，直接给AI，
以下是DeepSeek对话历史+报告
https://chat.deepseek.com/share/aw97wlsn4qcj5nvf95
[gcc-arm-none-eabi-build-guide.md](gcc-arm-none-eabi-build-guide.md)
至此，编译链路全完成。
