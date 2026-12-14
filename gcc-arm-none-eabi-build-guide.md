# Building a Minimal `arm-none-eabi` GCC 14.4.0 on Android/Termux (aarch64 host)

A complete, reproducible guide for building and installing:

- **binutils 2.47** (`arm-none-eabi-as`, `ld`, `objdump`, ...),
- **GCC 14.4.0** (C front end only: `all-gcc` + `all-target-libgcc`), and
- **newlib 4.6.0.20260123** (`newlib` + `libgloss`: C library, math library, crt0 and syscall stubs)

on an **aarch64 Android host** (Termux), cross-compiling to **`arm-none-eabi`** (bare metal).

Everything in this document was actually run in this workspace; the trails, failures and fixes below are the real ones encountered.

---

## 1. Host environment

| Item | Value in this build |
|------|---------------------|
| Host / build triplet | `aarch64-linux-android` |
| Target triplet | `arm-none-eabi` |
| Host compiler | `clang` / `clang++` 21.1.8 (Termux) |
| Host binutils | `llvm-ar`, `llvm-ranlib`, `ld.lld` |
| Make | GNU Make 4.4.1 |
| Other tools | bison 3.8.2, flex 2.7.17, makeinfo (texinfo) 7.3, gawk 5.4.2, python3 |
| OS kernel | Linux 5.15 aarch64 Android 13 |
| CPU / RAM | 8 cores, ~6 GB RAM |
| Install prefix | `/data/data/com.termux/files/usr/arm-none-eabi-min` |

The prefix must be created/writable by the Termux user. The installed toolchain lands in `$PREFIX/bin` and `$PREFIX/lib/gcc/...`.

### Environment variables used

```sh
export PREFIX=/data/data/com.termux/files/usr/arm-none-eabi-min

export CC=/data/data/com.termux/files/usr/bin/clang
export CXX=/data/data/com.termux/files/usr/bin/clang++
export AR=/data/data/com.termux/files/usr/bin/llvm-ar
export RANLIB=/data/data/com.termux/files/usr/bin/llvm-ranlib
export CFLAGS="-I/data/data/com.termux/files/usr/include -D_GNU_SOURCE"
export CXXFLAGS="-D_GNU_SOURCE"
export LDFLAGS="-L/data/data/com.termux/files/usr/lib"
```

> **Why explicit `CC`/`CFLAGS`/`LDFLAGS`?** Termux's `gcc` is a symlink to `clang`, and headers/libs live under `$PREFIX/include`, `$PREFIX/lib`. The configure runs above pass `-I.../include` and `-L.../lib` explicitly so the build does not depend on the host compiler's default sysroot.

---

## 2. Source layout

Workspace root: `/data/data/com.termux/files/home/programming/projects/sourceCode`

```text
sourceCode/
├── binutils-2.47.tar.xz
├── binutils-2.47/            # extracted, configured and built IN-TREE
├── gcc-14.4.0.tar.xz
├── gcc-14.4.0/               # patched sources, in-tree dependency tarballs extracted
├── build-gcc/                # out-of-tree GCC build directory
├── newlib-4.6.0.20260123.tar.gz
├── newlib-4.6.0.20260123/    # unmodified newlib sources
├── build-newlib/             # out-of-tree newlib/libgloss build directory
├── build-newlib-nano/        # out-of-tree newlib/libgloss nano build directory
└── newlib-nano-stage/        # DESTDIR staging tree for the nano install
```

Extract and prepare:

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode

tar -xJf binutils-2.47.tar.xz
tar -xJf gcc-14.4.0.tar.xz

# GCC needs GMP, MPFR, MPC, ISL. Extract the in-tree dependency tarballs
# that ship with the GCC release and expose them under the expected names.
cd gcc-14.4.0
tar -xjf gmp-6.2.1.tar.bz2
tar -xjf mpfr-4.1.0.tar.bz2
tar -xjf mpc-1.2.1.tar.bz2
tar -xjf isl-0.24.tar.bz2
ln -s ./gmp-6.2.1   gmp
ln -s ./mpfr-4.1.0  mpfr
ln -s ./mpc-1.2.1   mpc
ln -s ./isl-0.24    isl
cd ..

# newlib (C library + libgloss); its build needs the GCC installed in Section 5
wget https://sourceware.org/pub/newlib/newlib-4.6.0.20260123.tar.gz
tar -xzf newlib-4.6.0.20260123.tar.gz
```

The symlinks must exist **before** running GCC's top-level `configure`; the build system detects `gcc-14.4.0/gmp`, `mpfr`, `mpc`, `isl` directories and configures/builds them automatically.

Build order: binutils (Section 4) → GCC (Section 5) → newlib/libgloss (Section 6). newlib's configure discovers the already-installed `arm-none-eabi-gcc` and its multilib list.

---

## 3. Patches required (apply before building)

There are exactly **4 patched source files**. Apply these before configuring/building so a fresh run never hits the failures described in Section 8.

### 3.1 GCC: `fputc_unlocked` is not declared by Android headers at API < 28

`clang` (Android) treats an implicit function declaration as an error. GCC's `system.h` files rewrite `fputc` to `fputc_unlocked` when `HAVE_FPUTC_UNLOCKED` is set (configure detects the symbol exists in libc), but only emit a prototype when `HAVE_DECL_FPUTC_UNLOCKED` says the header declares it; on this host the header hides it behind `__INTRODUCED_IN(28)`, so configure records `HAVE_DECL_FPUTC_UNLOCKED 0`, and no prototype is emitted. The other `*_unlocked` wrappers already have explicit prototypes, so we add the matching one for `fputc_unlocked`.

**`gcc-14.4.0/gcc/system.h`** (inside the existing `extern "C"` block, before `HAVE_CLEARERR_UNLOCKED`):

```c
# ifdef HAVE_FPUTC_UNLOCKED
#  if defined (HAVE_DECL_FPUTC_UNLOCKED) && !HAVE_DECL_FPUTC_UNLOCKED
extern int fputc_unlocked (int, FILE *);
#  endif
# endif
```

**`gcc-14.4.0/libcpp/system.h`** — same block added. Additionally the block guard was changed to avoid the whole unlocked-macro block on Android (the `putc/putchar/getc/getchar` macros are harmless on modern bionic, but the `!defined(__ANDROID__)` guard was part of the working tree):

```c
-#if defined HAVE_DECL_PUTC_UNLOCKED && HAVE_DECL_PUTC_UNLOCKED
+#if defined HAVE_DECL_PUTC_UNLOCKED && HAVE_DECL_PUTC_UNLOCKED && !defined(__ANDROID__)
```

and the same `fputc_unlocked` prototype inside its `extern "C"` block.

**`gcc-14.4.0/fixincludes/system.h`** — directly inside the `HAVE_FPUTC_UNLOCKED` block (this header has no `extern "C"` wrapper):

```c
# ifdef HAVE_FPUTC_UNLOCKED
#  undef fputc
#  define fputc(C, Stream) fputc_unlocked (C, Stream)
#  if defined (HAVE_DECL_FPUTC_UNLOCKED) && !HAVE_DECL_FPUTC_UNLOCKED
extern int fputc_unlocked (int, FILE *);
#  endif
# endif
```

Equivalent `patch` input:

```diff
--- a/gcc/system.h
+++ b/gcc/system.h
@@ -103,6 +103,12 @@
 extern "C" {
 #endif
 
+# ifdef HAVE_FPUTC_UNLOCKED
+#  if defined (HAVE_DECL_FPUTC_UNLOCKED) && !HAVE_DECL_FPUTC_UNLOCKED
+extern int fputc_unlocked (int, FILE *);
+#  endif
+# endif
+
 # ifdef HAVE_CLEARERR_UNLOCKED
```

```diff
--- a/libcpp/system.h
+++ b/libcpp/system.h
@@ -72,7 +72,7 @@
-#if defined HAVE_DECL_PUTC_UNLOCKED && HAVE_DECL_PUTC_UNLOCKED
+#if defined HAVE_DECL_PUTC_UNLOCKED && HAVE_DECL_PUTC_UNLOCKED && !defined(__ANDROID__)
@@ -99,6 +99,12 @@
 extern "C" {
 #endif
 
+# ifdef HAVE_FPUTC_UNLOCKED
+#  if defined (HAVE_DECL_FPUTC_UNLOCKED) && !HAVE_DECL_FPUTC_UNLOCKED
+extern int fputc_unlocked (int, FILE *);
+#  endif
+# endif
+
 # ifdef HAVE_CLEARERR_UNLOCKED
```

```diff
--- a/fixincludes/system.h
+++ b/fixincludes/system.h
@@ -76,6 +76,9 @@
 # ifdef HAVE_FPUTC_UNLOCKED
 #  undef fputc
 #  define fputc(C, Stream) fputc_unlocked (C, Stream)
+#  if defined (HAVE_DECL_FPUTC_UNLOCKED) && !HAVE_DECL_FPUTC_UNLOCKED
+extern int fputc_unlocked (int, FILE *);
+#  endif
 # endif
```

### 3.2 binutils/gas: bionic `ungetc` loses buffered input

`gas/input-file.c` peeks at the first characters of every input file to detect `#APP`, `#NO_APP` or a cpp line marker (`# 1 "file"`):

```c
c = getc (f_in);
...
c = getc (f_in);
...
ungetc (lead, f_in);   /* or ungetc(c, f_in) */
```

On Android bionic stdio, after reading with `getc`/`getc` the buffered stream state is corrupted by `ungetc`: the following `fread` returns only the pushed-back character, so **everything after the first character of the file is lost**. Because preprocessed `.s` files (from `gcc -x assembler-with-cpp`) begin with a cpp line marker, gas saw only `#` and emitted `end of file in comment; newline inserted`, producing empty objects. This broke `target-libgcc` Thumb assembly (`bad instruction do_it`, `ARM register expected ...\divisor`, etc., because macro definitions were lost too).

Fix: replace the `ungetc` calls in `gas/input-file.c` with a small internal pushback buffer that is saved/restored across includes.

```diff
--- a/gas/input-file.c
+++ b/gas/input-file.c
@@ -44,6 +44,21 @@
 static FILE *f_in;
 static const char *file_name;
 
+/* Pushback buffer used instead of ungetc, which is unreliable on some
+   C libraries (notably bionic) once buffered input has been read.  */
+#define PUSHBACK_SIZE 8
+static char pushback_buf[PUSHBACK_SIZE];
+static size_t pushback_len;
+
+static void
+pushback_char (int c)
+{
+  gas_assert (pushback_len < PUSHBACK_SIZE);
+  memmove (pushback_buf + 1, pushback_buf, pushback_len);
+  pushback_buf[0] = (char) c;
+  pushback_len++;
+}
+
 /* Struct for saving the state of this module for file includes.  */
 struct saved_file
   {
@@ -51,6 +66,8 @@
     const char * file_name;
     int    preprocess;
     char * app_save;
+    char   pushback_buf[PUSHBACK_SIZE];
+    size_t pushback_len;
   };
@@ -59,6 +76,7 @@
 input_file_begin (void)
 {
   f_in = NULL;
+  pushback_len = 0;
 }
@@ -86,6 +104,8 @@
   saved->f_in = f_in;
   saved->file_name = file_name;
   saved->preprocess = preprocess;
+  memcpy (saved->pushback_buf, pushback_buf, sizeof (pushback_buf));
+  saved->pushback_len = pushback_len;
   if (preprocess)
     saved->app_save = app_push ();
@@ -105,6 +125,8 @@
   f_in = saved->f_in;
   file_name = saved->file_name;
   preprocess = saved->preprocess;
+  memcpy (pushback_buf, saved->pushback_buf, sizeof (pushback_buf));
+  pushback_len = saved->pushback_len;
   if (preprocess)
     app_pop (saved->app_save);
@@ -178,9 +200,9 @@
 	  if (p && startswith (p, "O_APP") && is_end_of_line (p[5]))
 	    preprocess = 0;
 	  if (!p || !strchr (p, '\n'))
-	    ungetc (lead, f_in);
+	    pushback_char (lead);
 	  else
-	    ungetc ('\n', f_in);
+	    pushback_char ('\n');
 	}
       else if (c == 'A')
 	{
@@ -188,17 +210,17 @@
 	  if (p && startswith (p, "PP") && is_end_of_line (p[2]))
 	    preprocess = 1;
 	  if (!p || !strchr (p, '\n'))
-	    ungetc (lead, f_in);
+	    pushback_char (lead);
 	  else
-	    ungetc ('\n', f_in);
+	    pushback_char ('\n');
 	}
       else if (c == '\n')
-	ungetc ('\n', f_in);
+	pushback_char ('\n');
       else
-	ungetc (lead, f_in);
+	pushback_char (lead);
     }
   else
-    ungetc (c, f_in);
+    pushback_char (c);
 }
@@ -219,11 +241,23 @@
 input_file_get (char *buf, size_t buflen)
 {
   size_t size;
+  size_t n = 0;
+
+  if (pushback_len > 0)
+    {
+      n = pushback_len < buflen ? pushback_len : buflen;
+      memcpy (buf, pushback_buf, n);
+      memmove (pushback_buf, pushback_buf + n, pushback_len - n);
+      pushback_len -= n;
+      if (n == buflen)
+        return n;
+    }
 
   if (feof (f_in))
-    return 0;
+    return n;
 
-  size = fread (buf, sizeof (char), buflen, f_in);
+  size = fread (buf + n, sizeof (char), buflen - n, f_in);
+  size += n;
   if (ferror (f_in))
     as_bad (_("can't read from %s: %s"), file_name, xstrerror (errno));
   return size;
 }
```

### 3.3 Host PIE: configure/build flag (not a source patch)

Android's dynamic linker refuses `ET_EXEC` binaries: `Android only supports position-independent executables (-fPIE)`. GCC's `gcc/configure` probes whether `-no-pie` links successfully (clang accepts it at link time) and therefore sets `PICFLAG=-fno-PIE`, `LD_PICFLAG=-no-pie` for host GCC tools (`xgcc`, `cc1`, `collect2`). Those binaries are built but cannot execute during the build (`xgcc -dumpspecs` fails: `Android only supports position-independent executables (-fPIE)`), and would not run after install either.

**Fix:** configure with `--enable-host-pie`. `gcc/configure` then sets `PICFLAG=-fPIE` and `LD_PICFLAG=-pie`, and `libiberty` is configured to produce the PIC copy `libiberty/pic/libiberty.a`. The top-level GCC configure forwards `--enable-host-pie` in `HOST_CONFIGARGS` to `gcc/`, `libiberty`, and also passes `--with-pic` to in-tree `gmp`/`mpfr`/`mpc`/`isl`.

No source edit is needed for this — just pass `--enable-host-pie` to the top-level GCC configure (see Section 5).

> In the actual session this was discovered only after the first compile, so `build-gcc/gcc` and `build-gcc/libiberty` were reconfigured individually. For a clean reproduction, passing `--enable-host-pie` at the top level from the start is the intended and simpler route. (Verified: the generated top-level `Makefile` contains `--enable-host-pie` in `HOST_CONFIGARGS` and `--with-pic` on the gmp/mpfr/mpc/isl configure rules.)

---

## 4. Step 1 — Build and install binutils 2.47

Binutils was configured **in-tree** in `binutils-2.47/`.

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
export PREFIX=/data/data/com.termux/files/usr/arm-none-eabi-min
export CC=/data/data/com.termux/files/usr/bin/clang
export CXX=/data/data/com.termux/files/usr/bin/clang++
export AR=/data/data/com.termux/files/usr/bin/llvm-ar
export RANLIB=/data/data/com.termux/files/usr/bin/llvm-ranlib
export CFLAGS="-I/data/data/com.termux/files/usr/include -D_GNU_SOURCE"
export CXXFLAGS="-D_GNU_SOURCE"
export LDFLAGS="-L/data/data/com.termux/files/usr/lib"

cd binutils-2.47
./configure \
  --build=aarch64-linux-android \
  --host=aarch64-linux-android \
  --target=arm-none-eabi \
  --prefix="$PREFIX" \
  --disable-nls \
  --disable-werror \
  --disable-gdb \
  --disable-gdbserver \
  --disable-sim \
  --disable-shared

make -j8
make install
cd ..
```

> If you already built binutils before applying the gas patch (Section 3.2), you can rebuild just gas and reinstall it:
> `cd binutils-2.47 && make -C gas && make install-gas`.

This installs:

- `$PREFIX/bin/arm-none-eabi-{as,ld,ld.bfd,nm,objcopy,objdump,ranlib,readelf,strip,ar,addr2line,c++filt,elfedit,gprof,size,strings}`
- `$PREFIX/arm-none-eabi/bin/{as,ld,ld.bfd,nm,objcopy,objdump,ranlib,readelf,strip,ar}` (used by GCC as its `-B` search dir)
- `$PREFIX/arm-none-eabi/lib/ldscripts`

---

## 5. Step 2 — Configure, build and install minimal GCC 14.4.0

Out-of-tree build directory: `build-gcc/`.

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
mkdir -p build-gcc
cd build-gcc

../gcc-14.4.0/configure \
  --build=aarch64-linux-android \
  --host=aarch64-linux-android \
  --target=arm-none-eabi \
  --prefix="$PREFIX" \
  --enable-languages=c \
  --without-headers \
  --with-newlib \
  --disable-nls \
  --disable-werror \
  --disable-shared \
  --disable-threads \
  --disable-libssp \
  --disable-libgomp \
  --disable-libquadmath \
  --disable-libatomic \
  --disable-libstdc++-v3 \
  --disable-libcc1 \
  --disable-plugin \
  --disable-lto \
  --enable-host-pie
```

Notes on the options:

- `--enable-languages=c` — C front end only (minimal).
- `--without-headers --with-newlib` — bare-metal `arm-none-eabi`; no libc or newlib headers are required to build `all-gcc` and `all-target-libgcc`.
- `--disable-*` — skip unnecessary target libraries and host features.
- `--enable-host-pie` — **required on Android** so host binaries (`xgcc`, `cc1`, ...) are PIE and executable on Android.
- `--disable-fixincludes` was **not** used; `fixincludes` is built as part of `all-gcc` and installed (it needs the `fputc_unlocked` patch in Section 3.1).

Dependencies (`gmp`, `mpfr`, `mpc`, `isl`) are configured and built automatically from the in-tree directories symlinked in Section 2. `gettext`, `zlib`, `libbacktrace`, `libcpp`, `libcody`, `libdecnumber`, `libiberty` are built as required by the top-level rules.

### Build

```sh
make -j8 all-gcc all-target-libgcc
```

This builds:

- `all-gcc` — stage-1 host compiler: `gcc/xgcc`, `gcc/cc1`, `gcc/collect2`, `gcc/lto-wrapper`, include headers, `crt*.o`, fixincludes.
- `all-target-libgcc` — target `libgcc` for all enabled multilibs.

It does **not** build other target libraries (no libstdc++, no libgomp, etc.).

### Install

```sh
make -j8 install-gcc install-target-libgcc
```

> Only these two install targets are used. Other targets (e.g. `install-target-libstdc++-v3`) are not part of this minimal toolchain.

---

## 6. Step 3 — Configure, build and install newlib 4.6.0 + libgloss

newlib provides the C library (`libc.a`, `libm.a`, headers) and libgloss provides the ARM startup/runtime stubs (`crt0.o`, `libnosys.a`, `librdimon.a`, `*.specs`).

### Configure (out-of-tree)

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
mkdir -p build-newlib
cd build-newlib
export PATH=/data/data/com.termux/files/usr/arm-none-eabi-min/bin:$PATH

../newlib-4.6.0.20260123/configure \
  --target=arm-none-eabi \
  --prefix=/data/data/com.termux/files/usr/arm-none-eabi-min

# Configure + build the per-multilib subdirectories (newlib and libgloss).
# The configure loop takes several minutes on this device; do NOT put a short
# timeout around it (see Section 8.6).
make configure-target-newlib configure-target-libgloss
```

Notes:

- Run `configure` with `arm-none-eabi-gcc` on `PATH` — no extra `--host`/`--build` flags are needed, cross-compiling is inferred from `--target=arm-none-eabi`.
- newlib is multilib-aware and reads the compiler's multilib list via `arm-none-eabi-gcc --print-multi-lib`. That produces the same 4 configurations as GCC/libgcc: default, `thumb`, `arm/autofp/v5te/fpu`, `thumb/autofp/v7/fpu`.
- `make configure-target-newlib configure-target-libgloss` must finish completely (`EXIT=0`). It writes per-multilib `Makefile`s and `.deps/*.Po` files; an interrupted run leaves the tree half-configured and the build fails at the first `No rule to make target '...Po'` (Section 8.6).
- No newlib source patches are needed.

### Build

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode/build-newlib
export PATH=/data/data/com.termux/files/usr/arm-none-eabi-min/bin:$PATH
make -j8 all-target-newlib all-target-libgloss > build-newlib.log 2>&1
echo "EXIT=$?" >> build-newlib.log
```

### Install

```sh
make install-target-newlib install-target-libgloss > install_newlib.log 2>&1
echo "EXIT=$?" >> install_newlib.log
```

### Installed files

```text
$PREFIX/arm-none-eabi/include/           # 71 headers (stdio.h, stdlib.h, string.h, math.h, ...)
$PREFIX/arm-none-eabi/lib/
  libc.a libm.a libg.a libnosys.a librdimon.a librdpmon.a ...
  crt0.o rdimon-crt0.o rdimon-crt0-v2m.o rdpmon-crt0.o redboot-crt0.o ...
  *.specs (nosys.specs, rdimon.specs, nano.specs, ...)
  ldscripts/
  thumb/                              # same set
  arm/autofp/v5te/fpu/                # same set
  thumb/autofp/v7/fpu/                # same set
```

`arm-none-eabi-gcc` already searches `$PREFIX/arm-none-eabi/include` (headers) and `$PREFIX/arm-none-eabi/lib` (libs, with multilib subdirs), so no extra `-I`/`-L` flags are needed.

### Verification performed

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
mkdir -p .verify-newlib && cd .verify-newlib
export PATH=/data/data/com.termux/files/usr/arm-none-eabi-min/bin:$PATH

cat > hello.c <<'EOF'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
int main(void) {
  char *p = malloc(64);
  if (!p) return 1;
  snprintf(p, 64, "hello newlib %d", 42);
  printf("%s\n", p);
  double d = sin(0.5);
  printf("sin(0.5)=%f len=%zu\n", d, strlen(p));
  free(p);
  return 0;
}
EOF

# default multilib
arm-none-eabi-gcc -O2 hello.c -o hello.elf
# ELF 32-bit LSB executable, ARM, EABI5 version 1 (SYSV), statically linked
arm-none-eabi-readelf -h hello.elf | grep -E 'Entry|Type|Machine'
# Entry point address: 0x820c, Type: EXEC, Machine: ARM
arm-none-eabi-nm hello.elf | grep -E ' T (main|_start|printf|malloc)$'
# 0000820c T _start, 00008018 T main, 000083b0 T malloc, 00008f88 T printf

# thumb multilib
arm-none-eabi-gcc -O2 -mthumb hello.c -o hello_thumb.elf

# hard-float multilibs
arm-none-eabi-gcc -O2 -marm -mfpu=auto -march=armv5te+fp -mfloat-abi=hard hello.c -o hello_v5.elf
arm-none-eabi-gcc -O2 -mthumb -mfpu=auto -march=armv7+fp -mfloat-abi=hard hello.c -o hello_v7.elf

# multilib libc selection
arm-none-eabi-gcc -print-file-name=libc.a
#   $PREFIX/arm-none-eabi/lib/libc.a
arm-none-eabi-gcc -mthumb -print-file-name=libc.a
#   $PREFIX/arm-none-eabi/lib/thumb/libc.a
```

All four multilibs compile and link successfully. With newlib installed, normal `arm-none-eabi-gcc hello.c -o hello.elf` linking works — the `-nostartfiles -nodefaultlibs` workaround from Section 7 is no longer needed.

---

## 6b. Step 4 — newlib-nano variant and default sysroot

### Why a second build is needed

newlib 4.6.0 has **no built-in `libc_nano.a` target**. `nano.specs` installed by libgloss expects:

- libraries named `libc_nano.a`, `libg_nano.a`, `librdimon_nano.a`, `librdimon-v2m_nano.a` (created by renaming the libraries of a separately configured nano build)
- headers in `<sysroot>/include/newlib-nano` (`-isystem =/include/newlib-nano` in `nano.specs`)

The regular newlib install in `$PREFIX` must not be overwritten, so the nano build is installed to a **staging directory** (`DESTDIR`) and only the renamed libraries and headers are copied into `$PREFIX`.

### Configure and build (out-of-tree)

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
export PREFIX=/data/data/com.termux/files/usr/arm-none-eabi-min
export PATH=$PREFIX/bin:$PATH

mkdir -p build-newlib-nano
cd build-newlib-nano

../newlib-4.6.0.20260123/configure \
  --target=arm-none-eabi \
  --prefix="$PREFIX" \
  --enable-newlib-nano-formatted-io \
  --enable-newlib-nano-malloc \
  --enable-newlib-reent-small \
  --disable-newlib-fvwrite-in-streamio \
  --disable-newlib-fseek-optimization \
  --disable-newlib-wide-orient \
  --disable-newlib-unbuf-stream-opt \
  --enable-lite-exit \
  --enable-target-optspace

# Must finish completely (EXIT=0); takes ~10 min, no short timeout.
make configure-target-newlib configure-target-libgloss > configure-target.log 2>&1
echo "EXIT=$?" >> configure-target.log

make -j8 all-target-newlib all-target-libgloss > build-newlib-nano.log 2>&1
echo "EXIT=$?" >> build-newlib-nano.log
```

Notes:

- In the actual session the shell's default Termux `$PREFIX` (`/data/data/com.termux/files/usr`) was used as configure prefix, so staging landed under `newlib-nano-stage/data/data/com.termux/files/usr/arm-none-eabi/...`. The copy step below detects the staged prefix automatically, so either `--prefix` works as long as it is consistent.
- The nano build's generated `newlib.h` defines `_NANO_FORMATTED_IO 1`, `_NANO_MALLOC 1`, `_WANT_REENT_SMALL 1`, `_LITE_EXIT 1`, and omits `_FVWRITE_IN_STREAMIO`, `_FSEEK_OPTIMIZATION`, `_WIDE_ORIENT`, `_UNBUF_STREAM_OPT`.

### Install via staging, rename libraries, install headers

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode/build-newlib-nano
STAGE=/data/data/com.termux/files/home/programming/projects/sourceCode/newlib-nano-stage
rm -rf "$STAGE"

make install-target-newlib install-target-libgloss DESTDIR="$STAGE" > install-newlib-nano.log 2>&1
echo "EXIT=$?" >> install-newlib-nano.log

# Locate the staged arm-none-eabi directory regardless of configured prefix
SP=$(dirname "$(dirname "$(find "$STAGE" -type f -path '*/arm-none-eabi/lib/libc.a' | head -1)")")
# e.g. $STAGE/data/data/com.termux/files/usr/arm-none-eabi

for mldir in "" thumb arm/autofp/v5te/fpu thumb/autofp/v7/fpu; do
  sl="$SP/lib/$mldir"
  dl="$PREFIX/arm-none-eabi/lib/$mldir"
  cp -f "$sl/libc.a"          "$dl/libc_nano.a"
  cp -f "$sl/libg.a"          "$dl/libg_nano.a"
  cp -f "$sl/librdimon.a"     "$dl/librdimon_nano.a"
  cp -f "$sl/librdimon-v2m.a" "$dl/librdimon-v2m_nano.a"
done

rm -rf "$PREFIX/arm-none-eabi/include/newlib-nano"
mkdir -p "$PREFIX/arm-none-eabi/include/newlib-nano"
cp -R "$SP/include/." "$PREFIX/arm-none-eabi/include/newlib-nano/"
```

`nano.specs` uses `-isystem =/include/newlib-nano`. The `=` prefix expands to the **sysroot**; if GCC has no default sysroot, the path is ignored and nano code is compiled against regular newlib headers while linking nano libraries (a `struct _reent` layout mismatch risk).

### Default sysroot without `--sysroot` on every command

Install a default specs file at `$PREFIX/lib/gcc/arm-none-eabi/14.4.0/specs` (this is the driver's standard specs location; no GCC rebuild needed):

```sh
cat > "$PREFIX/lib/gcc/arm-none-eabi/14.4.0/specs" <<EOF
*self_spec:
%{!-sysroot=*:--sysroot=$PREFIX/arm-none-eabi}
EOF
```

Verified behavior:

- `arm-none-eabi-gcc -print-sysroot` → `$PREFIX/arm-none-eabi`
- `arm-none-eabi-gcc --sysroot=/tmp -print-sysroot` → `/tmp` (the command-line option still overrides; note `%{!-sysroot=*:...}` must include the leading `-` in the option name, `%{!sysroot=*:...}` does **not** match)
- `arm-none-eabi-gcc -specs=nano.specs -v -E -x c /dev/null` search list starts with `$PREFIX/arm-none-eabi/include/newlib-nano`
- Normal (non-nano) newlib builds still link unchanged with this specs file present.

### Verification performed (nano)

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode
export PATH=/data/data/com.termux/files/usr/arm-none-eabi-min/bin:$PATH
T=$(mktemp -d); cd "$T"
cat > hello.c <<'EOF'
#include <stdio.h>
#include <stdlib.h>
int main(void){char *p=malloc(32); snprintf(p,32,"hi %d",42); printf("%s\n",p); free(p); return 0;}
EOF

arm-none-eabi-gcc -Os hello.c -o regular.elf
arm-none-eabi-gcc -Os -specs=nano.specs hello.c -o nano.elf
arm-none-eabi-gcc -Os -specs=nosys.specs -specs=nano.specs hello.c -o nano_nosys.elf
arm-none-eabi-size regular.elf nano.elf nano_nosys.elf
# observed: regular 48424 text, nano 12136 text
arm-none-eabi-gcc -specs=nano.specs -print-file-name=libc_nano.a
#   .../arm-none-eabi/lib/libc_nano.a
arm-none-eabi-gcc -specs=nano.specs -v -E -x c /dev/null -o /dev/null 2>&1 | sed -n '/search starts here:/,/End of search list/p'
#   first entry: .../arm-none-eabi/include/newlib-nano
```

All four multilibs (`default`, `-mthumb`, `-marm -mfpu=auto -march=armv5te+fp -mfloat-abi=hard`, `-mthumb -mfpu=auto -march=armv7+fp -mfloat-abi=hard`) linked nano executables successfully without `--sysroot`.

Caveats: nano formatted I/O drops float formatting by default (pass `-u _printf_float` if needed); `-lm` still resolves to the regular `libm.a`.

---

## 7. Installed layout and verification (GCC-only toolchain)

### Installed files

```text
$PREFIX/bin/
  arm-none-eabi-gcc          (driver)
  arm-none-eabi-gcc-14.4.0   (symlink to arm-none-eabi-gcc)
  arm-none-eabi-cpp
  arm-none-eabi-gcc-ar, arm-none-eabi-gcc-nm, arm-none-eabi-gcc-ranlib

$PREFIX/libexec/gcc/arm-none-eabi/14.4.0/
  cc1, collect2, lto-wrapper
  install-tools/{fixincl,fixinc.sh,mkheaders,mkinstalldirs}

$PREFIX/lib/gcc/arm-none-eabi/14.4.0/
  crtbegin.o crtend.o crtfastmath.o crti.o crtn.o
  include/ include-fixed/
  libgcc.a libgcov.a
  sync-none.specs sync-dmb.specs sync-cp15dmb.specs
  thumb/libgcc.a
  arm/autofp/v5te/fpu/libgcc.a
  thumb/autofp/v7/fpu/libgcc.a
```

### Verification steps actually performed

```sh
export PATH="$PREFIX/bin:$PATH"

# 1. Driver reports version
arm-none-eabi-gcc --version
# arm-none-eabi-gcc (GCC) 14.4.0

# 2. Cross-compile a C file to an ARM ELF object
cat > hello.c <<'EOF'
int add(int a, int b) { return a + b; }
volatile int sink;
int main(void) { sink = add(1, 2); return sink; }
EOF
arm-none-eabi-gcc -O2 -c hello.c -o hello.o
file hello.o
# ELF 32-bit LSB relocatable, ARM, EABI5 version 1 (SYSV), not stripped
arm-none-eabi-objdump -d hello.o | head -20

# 3. Freestanding link against libgcc helpers (division routines)
cat > lib.c <<'EOF'
volatile int a = 1000, b = 7, c = -12345, d = 3;
volatile long long e = 1234567890123LL, f = 7;
int main(void) {
  volatile int q = a / b;
  volatile int r = c % d;
  volatile long long qq = e / f;
  return q + r + (int)qq;
}
EOF
arm-none-eabi-gcc -O0 lib.c -nostartfiles -nodefaultlibs -Ttext=0x0 -lgcc -o lib.elf
arm-none-eabi-gcc -O0 -mthumb lib.c -nostartfiles -nodefaultlibs -Ttext=0x0 -lgcc -o libt.elf
arm-none-eabi-objdump -d lib.elf | grep -E '<__aeabi_' | head
# __aeabi_idivmod, __aeabi_ldivmod, ...

# 4. Multilib selection resolves per -mthumb
arm-none-eabi-gcc -print-libgcc-file-name
#   $PREFIX/lib/gcc/arm-none-eabi/14.4.0/libgcc.a
arm-none-eabi-gcc -mthumb -print-libgcc-file-name
#   $PREFIX/lib/gcc/arm-none-eabi/14.4.0/thumb/libgcc.a

# 5. gas fix check (file starting with a cpp line marker)
printf '# 1 "f.S"\n.byte 0xAA\n' > m.s
arm-none-eabi-as -o m.o m.s
arm-none-eabi-objdump -s m.o | grep -A1 'Contents of section .text'
# 0000 aa
```

Because `--without-headers --with-newlib` is used when building GCC alone, standard libc functions and `-lc` are not available until newlib is installed (Section 6); link freestanding code with `-nostartfiles -nodefaultlibs -lgcc` (or `-nostdlib` plus explicit `libgcc.a`).

---

## 8. Detailed trail: failures encountered and root causes

This section records the actual debugging path (useful when something fails in a new environment).

### 8.1 `make all-gcc all-target-libgcc` failure #1 — `fixincludes`

Symptom (in `build.log`):

```text
../../gcc-14.4.0/fixincludes/fixincl.c:1255:8: error: call to undeclared function 'fputc_unlocked';
ISO C99 and later do not support implicit function declarations [-Wimplicit-function-declaration]
 1255 |        fputc ('\n', out_fp);
../../gcc-14.4.0/fixincludes/system.h:78:28: note: expanded from macro 'fputc'
   78 | #  define fputc(C, Stream) fputc_unlocked (C, Stream)
```

Root cause:

- `fixincludes/configure` detected `HAVE_FPUTC_UNLOCKED=1` (symbol present) but `HAVE_DECL_FPUTC_UNLOCKED=0` (Android `<stdio.h>` declares `fputc_unlocked` with `__INTRODUCED_IN(28)` and hides it for older API levels).
- `system.h` remaps `fputc` to `fputc_unlocked` unconditionally on `HAVE_FPUTC_UNLOCKED`, while the guard that adds a prototype (`!HAVE_DECL_FPUTC_UNLOCKED`) was only present for other `*_unlocked` wrappers, not `fputc_unlocked`.
- Clang 21 errors on implicit declarations.

Fix: add the guarded `extern int fputc_unlocked (int, FILE *);` in `fixincludes/system.h` (Section 3.1).

### 8.2 Failure #2 — same `fputc_unlocked` issue in `gcc/` and `libcpp/`

After the fixincludes fix, `gcc/errors.cc` failed identically (`use of undeclared identifier 'fputc_unlocked'`). The same pattern exists in `gcc/system.h` and `libcpp/system.h`. Added the same guarded declaration in both (Section 3.1).

### 8.3 Failure #3 — host GCC tools are non-PIE and Android refuses to run them

After all objects compiled, the build stopped at generating `specs`:

```text
/data/data/.../build-gcc/./gcc/xgcc -B.../gcc/ -dumpspecs > tmp-specs
error: /data/data/.../build-gcc/gcc/xgcc: Android only supports position-independent executables (-fPIE)
make[1]: *** [Makefile:2297: specs] Error 1
```

Diagnosis:

- `file gcc/xgcc` → `ELF 64-bit LSB executable ...` and `readelf -h` → `Type: EXEC (Executable file)`; running it failed with the Android linker error.
- `gcc/config.log`: configure's `-no-pie` link test returned `yes` (`gcc_cv_no_pie=yes`), so `gcc/Makefile` had:
  ```make
  PICFLAG = -fno-PIE
  LD_PICFLAG = -no-pie
  ```
- All host objects were compiled with `-fno-PIE` and linked with `-no-pie`. Android bionic's dynamic linker only executes PIE (`DYN`) binaries. (Other host libraries built by Clang defaults were already PIE; only `gcc/` explicitly forced non-PIE.)

Fix (starting from scratch: add `--enable-host-pie` to the top-level GCC configure in Section 5):

```sh
cd build-gcc/gcc
# Re-run configure with --enable-host-pie, preserving original args/env.
# Easiest: capture original args from config.status, re-run configure with the same
# arguments plus --enable-host-pie (and the same CC/CFLAGS/GMP* /ISL* env vars).
# Result in Makefile:
#   PICFLAG = -fPIE
#   LD_PICFLAG = -pie
#   enable_host_pie = yes
```

Then rebuild: delete old non-PIE objects/binaries in `build-gcc/gcc` (they were compiled with `-fno-PIE`):

```sh
find . -name '*.o' -delete
rm -f libbackend.a libcommon.a libcommon-target.a xgcc cpp cc1 gcc-cross collect2 \
      gcc-nm gcc-ar gcc-ranlib lto-wrapper lto1 gcov gcov-dump specs *.pod
```

Next issue after reconfigure:

```text
make[1]: *** No rule to make target '../libiberty/pic/libiberty.a', needed by 'cc1-checksum.cc'. Stop.
```

Because `--enable-host-pie` makes `gcc/Makefile` use the PIC libiberty (`LIBIBERTY = ../libiberty/pic/libiberty.a`), and `libiberty` had been configured without `--enable-host-pie` (`PICFLAG` empty, no `pic/` directory).

Fix: reconfigure and rebuild libiberty with `--enable-host-pie` (or start from scratch with top-level `--enable-host-pie`, which propagates into libiberty's configure):

```sh
cd build-gcc/libiberty
# Re-run ../../gcc-14.4.0/libiberty/configure with original args + --enable-host-pie
# (same CC/CFLAGS/LDFLAGS env), then:
rm -f *.o pic/*.o noasan/*.o pic/libiberty.a noasan/libiberty.a stamp-picdir stamp-noasandir
rm -rf pic noasan
make -j8
# produces libiberty.a and pic/libiberty.a
```

After this, `make -j8 all-gcc` built `gcc/xgcc`, `gcc/cc1`, `gcc/collect2`, etc., all as PIE, and `xgcc --version` worked.

### 8.4 Failure #4 — `target-libgcc` Thumb assembly errors (`bad instruction do_it` ...)

After GCC built, `all-target-libgcc` failed in the Thumb multilib:

```text
.../libgcc/config/arm/lib1funcs.S:2078: Error: bad instruction `thumb_func_start __gnu_thumb1_case_sqi'
.../libgcc/config/arm/ieee754-df.S:629: Error: bad instruction `weak muldf3'
.../libgcc/config/arm/ieee754-df.S:648: Error: bad instruction `do_it ne,tte'
.../libgcc/config/arm/ieee754-df.S:833: Error: bad instruction `orrsne r6,r2,r3,lsl#1'
.../libgcc/config/arm/lib1funcs.S:1535: Error: bad instruction `func_start speculation_barrier'
make[3]: *** [Makefile:498: _arm_muldf3_s.o] Error 1
```

Diagnosis trail:

1. The failing commands are `xgcc ... -xassembler-with-cpp -c lib1funcs.S` for the `-mthumb` multilib.
2. Running the failing command with `-save-temps` produced `test_muldf3.s` (preprocessed assembly). Assembling that file directly with `arm-none-eabi-as` reproduced the errors, while stripping cpp `#` line markers (`grep -v '^#'`) made it assemble fine.
3. Minimization showed the trigger: an assembly file whose **very first character is `#`** (e.g. `# 1 "file"` or `#x`) loses the rest of the file:
   ```sh
   printf '# 1 "f.S"\n.byte 0xAA\n' > m.s
   arm-none-eabi-as -o m.o m.s
   # Assembler messages:
   # m.s: Warning: end of file in comment; newline inserted
   # .text is empty (no 0xaa)
   ```
   A leading blank line or a space before `#` avoided it.
4. Instrumenting `gas` (`input-file.c` and `app.c`) showed `input_file_open` reads the first char (`#`), then the second char, and calls `ungetc` to push one back. The scrubber then sees only `#` and immediately hits EOF with "end of file in comment". `input_file_get`'s `fread` returned only 1 byte.
5. A standalone C test on this host confirmed bionic stdio behavior:
   ```c
   FILE *f = fopen("in.txt", "r");
   int a = getc(f), b = getc(f);
   ungetc(a, f);
   fread(buf, 1, sizeof buf, f);   /* returns only the pushed-back '#' (1 byte),
                                      the rest of the buffered file is lost */
   ```
   So `gas/input-file.c`'s `getc`+`ungetc` peek is broken on bionic.

Fix: replace `ungetc` in `gas/input-file.c` with the internal pushback buffer (Section 3.2), rebuild gas and reinstall:

```sh
cd binutils-2.47
make -C gas
make install-gas
```

Then `make -j8 all-target-libgcc` completed cleanly (`EXIT=0`, no errors), producing all four multilib `libgcc.a` files.

### 8.5 Interruption note (build reliability)

On this Android device, long foreground/background shell sessions were occasionally terminated externally (the build log ended mid-warning with no `EXIT=` line). Since `make` is incremental and all object files are kept, simply re-running `make -j8 all-gcc all-target-libgcc` in `build-gcc/` resumes where it left off. No state is corrupted by re-running.

### 8.6 newlib build failure — `No rule to make target 'libc/argz/.deps/libc_a-argz_add.Po'`

After configuring and starting the newlib build, it failed immediately after one line of output:

```text
Checking multilib configuration for newlib...
make[1]: Entering directory '.../build-newlib/arm-none-eabi/newlib'
Makefile:12732: libc/argz/.deps/libc_a-argz_add.Po: No such file or directory
make[1]: *** No rule to make target 'libc/argz/.deps/libc_a-argz_add.Po'.  Stop.
make: *** [Makefile:8492: all-target-newlib] Error 2
```

Diagnosis:

- This is not a compile error — the build never reached compilation. `build-newlib/arm-none-eabi/newlib/` had `Makefile`, `config.status`, `newlib.h` but **no `libc/` or `libm/` directories**, so the `.deps/*.Po` files listed in the Makefile did not exist.
- Root cause: the earlier `make configure-target-newlib configure-target-libgloss` run had been wrapped in an external `timeout 280` command and was **killed mid-way** while configuring the last multilib. Its log ended with `Terminated` / `Error 143`. The default multilib's `config.status` had completed `default-1` (Makefile) but was killed before `depfiles` ran; the next multilibs were not configured yet.
- A partial repair attempt (running `sh ./config.status depfiles` by hand) made things worse: without the target compiler on `PATH`, the regenerated `arm-none-eabi/newlib/Makefile` lost its multilib list (`MULTIDIRS = ` empty, `MULTIDO = true` instead of `$(MAKE)`), because `config-ml.in` re-derives the multilib directories by running `${CC-gcc} --print-multi-lib`.

Fix: do not patch the half-configured directory. Wipe the target build dir and rerun the full configure targets **without any short timeout**, with `arm-none-eabi-gcc` on `PATH`:

```sh
cd /data/data/com.termux/files/home/programming/projects/sourceCode/build-newlib
export PATH=/data/data/com.termux/files/usr/arm-none-eabi-min/bin:$PATH
rm -rf arm-none-eabi
make configure-target-newlib configure-target-libgloss > configure-target.log 2>&1
echo "EXIT=$?" >> configure-target.log
```

On this device the configure loop takes about 9–10 minutes (mostly `config.status ... depfiles` writing thousands of `.Po` files). Wait for `EXIT=0`.

Verification after the repair:

- `arm-none-eabi/newlib/Makefile` and `arm-none-eabi/libgloss/Makefile` both have `MULTIDIRS = thumb arm/autofp/v5te/fpu thumb/autofp/v7/fpu`
- All four newlib multilib dirs (`arm-none-eabi/newlib`, `thumb/newlib`, `arm/autofp/v5te/fpu/newlib`, `thumb/autofp/v7/fpu/newlib`) have `Makefile` and 2567 `.Po` files each; `arm-none-eabi/newlib/libc/argz/.deps/libc_a-argz_add.Po` exists
- All four libgloss multilib dirs have `Makefile`

Then `make -j8 all-target-newlib all-target-libgloss` finished with `EXIT=0` (4 newlib + 4 libgloss multilibs), and `make install-target-newlib install-target-libgloss` finished with `EXIT=0`.

---

## 9. Complete from-scratch command sequence

Putting everything together (run from the workspace root after extracting the tarballs as in Section 2):

```sh
SRC=/data/data/com.termux/files/home/programming/projects/sourceCode
export PREFIX=/data/data/com.termux/files/usr/arm-none-eabi-min
export CC=/data/data/com.termux/files/usr/bin/clang
export CXX=/data/data/com.termux/files/usr/bin/clang++
export AR=/data/data/com.termux/files/usr/bin/llvm-ar
export RANLIB=/data/data/com.termux/files/usr/bin/llvm-ranlib
export CFLAGS="-I/data/data/com.termux/files/usr/include -D_GNU_SOURCE"
export CXXFLAGS="-D_GNU_SOURCE"
export LDFLAGS="-L/data/data/com.termux/files/usr/lib"

# 0. Apply the 4 source patches from Section 3 (GCC 3 headers + binutils gas/input-file.c)

# 1. binutils (in-tree)
cd "$SRC/binutils-2.47"
./configure --build=aarch64-linux-android --host=aarch64-linux-android \
  --target=arm-none-eabi --prefix="$PREFIX" \
  --disable-nls --disable-werror --disable-gdb --disable-gdbserver \
  --disable-sim --disable-shared
make -j8
make install

# 2. GCC (out-of-tree)
cd "$SRC/gcc-14.4.0"
# ensure in-tree deps exist and are symlinked as gmp/ mpfr/ mpc/ isl/ (Section 2)
mkdir -p "$SRC/build-gcc"
cd "$SRC/build-gcc"
../gcc-14.4.0/configure \
  --build=aarch64-linux-android --host=aarch64-linux-android \
  --target=arm-none-eabi --prefix="$PREFIX" \
  --enable-languages=c --without-headers --with-newlib \
  --disable-nls --disable-werror --disable-shared --disable-threads \
  --disable-libssp --disable-libgomp --disable-libquadmath \
  --disable-libatomic --disable-libstdc++-v3 --disable-libcc1 \
  --disable-plugin --disable-lto \
  --enable-host-pie
make -j8 all-gcc all-target-libgcc
make -j8 install-gcc install-target-libgcc

# 3. newlib + libgloss (out-of-tree; needs the installed arm-none-eabi-gcc on PATH)
cd "$SRC"
mkdir -p build-newlib
cd build-newlib
export PATH="$PREFIX/bin:$PATH"
../newlib-4.6.0.20260123/configure \
  --target=arm-none-eabi \
  --prefix="$PREFIX"
# NOTE: let this finish completely (10+ minutes); do not wrap in a short timeout.
make configure-target-newlib configure-target-libgloss
make -j8 all-target-newlib all-target-libgloss > build-newlib.log 2>&1
echo "EXIT=$?" >> build-newlib.log
make install-target-newlib install-target-libgloss > install_newlib.log 2>&1
echo "EXIT=$?" >> install_newlib.log

# 4. newlib-nano variant (Section 6b)
cd "$SRC"
mkdir -p build-newlib-nano
cd build-newlib-nano
../newlib-4.6.0.20260123/configure --target=arm-none-eabi --prefix="$PREFIX" \
  --enable-newlib-nano-formatted-io --enable-newlib-nano-malloc \
  --enable-newlib-reent-small --disable-newlib-fvwrite-in-streamio \
  --disable-newlib-fseek-optimization --disable-newlib-wide-orient \
  --disable-newlib-unbuf-stream-opt --enable-lite-exit --enable-target-optspace
make configure-target-newlib configure-target-libgloss > configure-target.log 2>&1
make -j8 all-target-newlib all-target-libgloss > build-newlib-nano.log 2>&1
mkdir -p "$SRC/newlib-nano-stage"
make install-target-newlib install-target-libgloss DESTDIR="$SRC/newlib-nano-stage" > install-newlib-nano.log 2>&1
SP=$(dirname "$(dirname "$(find "$SRC/newlib-nano-stage" -type f -path '*/arm-none-eabi/lib/libc.a' | head -1)")")
for mldir in "" thumb arm/autofp/v5te/fpu thumb/autofp/v7/fpu; do
  cp -f "$SP/lib/$mldir/libc.a"          "$PREFIX/arm-none-eabi/lib/$mldir/libc_nano.a"
  cp -f "$SP/lib/$mldir/libg.a"          "$PREFIX/arm-none-eabi/lib/$mldir/libg_nano.a"
  cp -f "$SP/lib/$mldir/librdimon.a"     "$PREFIX/arm-none-eabi/lib/$mldir/librdimon_nano.a"
  cp -f "$SP/lib/$mldir/librdimon-v2m.a" "$PREFIX/arm-none-eabi/lib/$mldir/librdimon-v2m_nano.a"
done
rm -rf "$PREFIX/arm-none-eabi/include/newlib-nano"
mkdir -p "$PREFIX/arm-none-eabi/include/newlib-nano"
cp -R "$SP/include/." "$PREFIX/arm-none-eabi/include/newlib-nano/"

# 5. Default sysroot so nano.specs works without --sysroot (Section 6b)
cat > "$PREFIX/lib/gcc/arm-none-eabi/14.4.0/specs" <<EOF
*self_spec:
%{!-sysroot=*:--sysroot=$PREFIX/arm-none-eabi}
EOF

# 6. Verify (Sections 6, 6b and 7)
cd "$SRC"
export PATH="$PREFIX/bin:$PATH"
arm-none-eabi-gcc --version
arm-none-eabi-gcc -print-sysroot
# and compile/link a newlib program with printf/malloc/sin (Section 6) and with -specs=nano.specs (Section 6b)
```

Expected final artifacts: `$PREFIX/bin/arm-none-eabi-gcc`, `$PREFIX/libexec/gcc/arm-none-eabi/14.4.0/cc1`, multilib `libgcc.a` under `$PREFIX/lib/gcc/arm-none-eabi/14.4.0/{,thumb,arm/autofp/v5te/fpu,thumb/autofp/v7/fpu}/`, and newlib headers + multilib `libc.a`/`libm.a`/`crt0.o`/`*.specs` under `$PREFIX/arm-none-eabi/{include,lib}`.

---

## 10. Summary of issues and fixes

| # | Failure | Root cause | Fix |
|---|---------|------------|-----|
| 1 | `fixincludes`: `fputc_unlocked` undeclared | Android header hides it at API < 28 (`HAVE_DECL_FPUTC_UNLOCKED=0`), but GCC macro still uses it; clang errors on implicit decl | Add guarded `extern int fputc_unlocked (int, FILE *);` in `fixincludes/system.h` |
| 2 | `gcc/errors.cc`: `fputc_unlocked` undeclared | Same, in `gcc/system.h` and `libcpp/system.h` | Add guarded prototype there too |
| 3 | `xgcc` cannot execute: `Android only supports position-independent executables (-fPIE)` | Configure detected `-no-pie` as usable; host GCC built non-PIE (`ET_EXEC`) | Configure GCC with `--enable-host-pie` (`-fPIE`/`-pie`), rebuild libiberty with PIC (`pic/libiberty.a`) |
| 4 | `target-libgcc` Thumb asm: `bad instruction do_it`, `ARM register expected ...` | `gas/input-file.c` uses `getc`+`ungetc` to peek first line; bionic `ungetc` drops buffered data, so files starting with a cpp `#` line marker are truncated in gas | Replace `ungetc` in `gas/input-file.c` with an internal pushback buffer; rebuild/reinstall gas |
| 5 | Long build killed externally | Device/session limit | Re-run incremental `make -j8 all-gcc all-target-libgcc` |
| 6 | newlib build: `No rule to make target 'libc/argz/.deps/libc_a-argz_add.Po'` | `make configure-target-newlib` had been killed mid-way by a 280 s timeout; default multilib's `depfiles` step never ran and `MULTIDIRS` was later cleared by a manual `config.status depfiles` run without `PATH` | Wipe `build-newlib/arm-none-eabi`, rerun `make configure-target-newlib configure-target-libgloss` with `arm-none-eabi-gcc` on `PATH` and no short timeout (takes ~10 min); then build and install |
| 7 | `-specs=nano.specs` fails: `cannot find -lc_nano`, `ignoring nonexistent directory "=/include/newlib-nano"` | newlib 4.6.0 does not build `_nano` library names; `=` include paths only expand when GCC has a sysroot | Build a second newlib with the nano configure options, stage-install with `DESTDIR`, copy/rename libs to `*_nano.a` and headers to `include/newlib-nano/`; add default `specs` file with `*self_spec: %{!-sysroot=*:--sysroot=$PREFIX/arm-none-eabi}` (Section 6b) |

Modified source files (all other files in the trees are pristine):

- `gcc-14.4.0/fixincludes/system.h`
- `gcc-14.4.0/gcc/system.h`
- `gcc-14.4.0/libcpp/system.h`
- `binutils-2.47/gas/input-file.c`

Installed (generated, not source) configuration file:

- `$PREFIX/lib/gcc/arm-none-eabi/14.4.0/specs` — default sysroot for `arm-none-eabi-gcc` (Section 6b)
