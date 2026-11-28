# ios-dipper — Xiaomi Mi 8 (dipper) port notes

Status: **bring-up**. Base is [`edi194/ios-fajita`](https://github.com/edi194/ios-fajita)
(OnePlus 6T, SDM845). The Mi 8 is the same SoC family, so the port is mostly a
board-data change.

Target: Xiaomi Mi 8 (`dipper`), Qualcomm SDM845, 4×Cortex-A55 + 4×Cortex-A75,
ARMv8.2-A, 6/8 GB RAM, 1080×2248 AMOLED, UFS 2.1. **No A/B slots**: the ABL
reports a single 64 MiB `boot` partition (`partition-type:boot:raw`), so the
shim replaces the running boot image. Rollback is
`fastboot flash boot backup/halcyon-gms-boot.img`.

> Experimental, security-off bring-up. The iOS root goes into `userdata`
> (Android data is erased). Keep a `boot` backup and never touch
> `persist`, `modemst*`, `fsg`, `xbl`, `abl`, `tz`.

## What the Mi 8 shares with fajita

Verified against the Mi 8 downstream device tree (the DTBs appended to the
stock/Halcyon kernel) — see `dtb/dipper/dipper.dtb`:

| Item | fajita | Mi 8 (dipper) | source in the Mi 8 DT |
|---|---|---|---|
| SoC | SDM845 | SDM845 | `qcom,msm-id = 0x141 0x20001` (v2.1) |
| Splash framebuffer | `0x9d400000` (36 MiB) | **same** | `/reserved-memory/cont_splash_region@9d400000`, `reg = 0x9d400000 0x2400000` |
| UFS host | `0x1d84000` | **same** | `/soc/ufshc@1d84000`, `reg = 0x1d84000 0x2500` |
| GIC | `0x17a00000` / `0x17a60000` | same (SDM845) | — |
| IMEM restart reason | `0x146bf65c` | **same** | `/soc/qcom,msm-imem@146bf000/restart_reason@65c` |
| Boot image layout | header v1, gzip kernel + DTB appended | **same** | the Mi 8 stock kernel is `gzip` + 20 DTBs appended after the gzip stream |
| CPU map | A55 `0x000–0x300`, A75 `0x400–0x700` | same | — |

Consequences:

* The shim needs **no functional change** for the Mi 8: `fdt_locate()` already
  scans for the FDT magic when the bootloader does not hand over a tree in x0,
  and the `Image.gz-dtb` (header v1) layout is the Mi 8 stock layout.
* The XNU kernel needs **no patch change** for the first bring-up: the early
  console keeps the upstream `EARLY_HEIGHT 2340` (it only affects the debug
  text layout), while the real panel size comes from the ADT `sweet-fbcon`
  node, which `tools/mkadt.py --board=dipper` fills with 1080×2248.

## What differs

| Item | fajita | Mi 8 (dipper) |
|---|---|---|
| Panel | 1080×2340 | **1080×2248** |
| Upper RAM bank | 5.946 GiB | depends on the 6/8 GB variant — read it from the live FDT |
| Touch | Synaptics RMI4, i2c12 `0xa90000`, addr `0x20` | **ST FTS**, `compatible = "st,fts"`, `/soc/i2c@a98000/fts@49`, addr `0x49`, firmware `st_fts_e1.ftb`, IRQ gpio 31 / reset gpio 32 of `soc/pinctrl@03400000` |
| Boot slots | A/B | A/B |

The RMI4 touch driver (patches 0090/0098) does not apply to the Mi 8. Until a
ST FTS driver is ported, the boot args keep `sweettouch=0 sweetkeys=0`.

## Board files

- `tools/dipper.env` — the board constants (panel geometry, UFS, IMEM, touch).
- `tools/build-dipper.sh` — ADT + payload + shim image, the Mi 8 twin of
  `tools/build-fajita.sh`.
- `tools/mkadt.py --board=dipper` — 1080×2248 fbcon node, `xiaomi,dipper` in
  the compatible string, the Mi 8 upper RAM bank size.
- `shim/console.h`, `shim/mmu.h` — the framebuffer geometry is now a
  `-D` override filled from the board env file.
- `dtb/dipper/dipper.dtb` — the Mi 8 downstream board DTB (434 KiB). The
  bootloader patches the `/memory` node in the tree it hands over, so this file
  only has to be the right board variant; the variants differ in the model
  string, `qcom,board-id` and the SoC revision only.

## First hardware test (no XNU, no root)

The shim without a payload prints the live FDT memory nodes (the real RAM map
of this unit) and runs the read-only UFS probe on the splash screen:

```sh
SHIM_HDR=1 BOARD=dipper shim/build.sh          # CI: workflow "shim"
fastboot flash boot_a shim/out/shim-boot.img
fastboot set_active a
```

If the screen shows the shim text with the memory map and the UFS probe
result, the port has a live hardware foundation; the RAM numbers then go into
`tools/dipper.env` (`RAM_HIGH_SIZE`) and `tools/mkadt.py`.

## Bring-up log (2026-11-28) — iOS 16.7.16 boots on the Mi 8

**MILESTONE: the iOS userspace runs on the Mi 8.** Apple `launchd` starts from
the iPhone X (D22AP) root on the UFS `userdata` partition, and the kernel
brings up all eight cores with the Mi 8 panel geometry.

| Step | Result |
|---|---|
| Shim (diagnostics) | booted, printed the live FDT memory map and the read-only UFS probe on the splash framebuffer |
| RAM map of this unit | `/memory` = `0x80000000+0xc0000000` and `0x140000000+0xbd4a0000` → the clean range above 4 GiB is `0x100000000..0x1fd4a0000` = `0xfd4a0000` (3.945 GiB). It is the **6 GB** variant. `RAM_HIGH_SIZE=0xfd4a0000` in `tools/dipper.env`, `BOARDS['dipper']['HIGH_MEM_SIZE']` likewise |
| XNU kernel | boots; `cpu=0..7 came alive: SG11 OK`, `MAC Framework successfully initialized`, `AppleCLCD 1080x2248 stride 4320 at 0x9d400000` (presented as 1125×2436) |
| iOS root | built by `tools/mkiosroot-macos.sh` (179 359 files + the OS/App cryptexes, `sweet-root-tweaks.py` applied), flashed as a sparse image into `userdata` |
| Userspace | `launchd` → `andemond mode` → `lo0` up → boot tasks. The `not in trust cache` lines for the dyld shared cache are expected: the root is unsealed, `launchd_unsecure_cache=1` maps it anyway |

### The two traps that cost the most time

1. **Boot image layout.** The ABL takes the kernel from file offset
   `page_size` (0x1000), *not* from `kernel_addr` (0x8000) — the stock Mi 8
   boot.img has its gzipped kernel at 0x1000. Our `tools/mkbootimg.py` wrote
   the sections at the load addresses, so the ABL loaded a hole of zeroes and
   the phone dropped straight back into fastboot. Sections are now placed at
   page-aligned file offsets; the addresses stay in the header only.
2. **`userdata` flash.** The sparse image is ~12 GiB, so it only goes over as
   a sparse image with `fastboot -S 512M flash userdata` (a raw 16 GiB image
   kills the fastboot client at ~2.6 GB RSS). The sparse conversion takes
   minutes, so the file must be written under a temporary name and renamed at
   the end — a watcher that only looks for the file name flashes a
   half-written image.

### ST FTS touch driver (patches 0215–0218)

`bsd/dev/sweet_fts.c` drives the Mi 8's ST FTS controller (FTS521) and posts
the touches through the same HID path as the other boards
(`sweet_hid_touch()`).

The second version of this driver (2026-11-28) was written against two
sources that were checked against each other:

* the working driver of <https://github.com/youzjuzi/dipper-xnu> (and the
  HakiOS port <https://github.com/manysuq/hakios-xnu-kernel-dipper>), which
  runs iOS 16.5 on the same phone; its patch is `xnu-mi8.patch`, the FTS part
  is `bsd/dev/mi8_fts.c`;
* Xiaomi's own driver for this phone:
  `MiCode/Xiaomi_Kernel_OpenSource`, branch `dipper-q-oss`,
  `drivers/input/touchscreen/fts_521` (`CONFIG_TOUCHSCREEN_ST_FTS_V521`,
  version 5.2.4) — the protocol and the register layouts below come from it.

| Item | Value | Source |
|---|---|---|
| I²C engine | QUPv3 **SE14** (`qupv3_id_1`, engine 6), `i2c@a98000`, 16 KiB | `/soc/i2c@a98000` |
| I²C address | `0x49` | `fts@49`, `compatible = "st,fts"` |
| I²C pins | gpio33/gpio34, function `qup14` (mux 2) | `qupv3_se14_i2c_pins` |
| IRQ | gpio31, level low (`0x2008`), pull-up, 16 mA, low while the FIFO is not empty | `fts,irq-gpio` |
| Reset | gpio32, active low | `fts,reset-gpio` |
| Keys | `0x9e` (home), `0x8b` (menu) — the stock driver has `PHONE_KEY` **off** | `fts,key-num`, `fts,key-codes` |
| vddio | `disp_vddio_vreg` 1.8 V, **gpio23** (south tile), enable high, 4 ms startup delay | `vdd-supply` |
| avdd | PM8998 **ldoa28**, 3.3 V, through the RPMh | `avdd-supply` |
| apps RPMh | **DRV 2 at `0x179e0000`**, TCS `0x179e0d00` | mainline `sdm845.dtsi`: the `apps_rsc` *node* is at `0x179c0000` but holds drv-0/1/2 at +0/+0x10000/+0x20000 and asks for `qcom,drv-id = <2>`; the fajita log shows this pair voting `ldoa28` for real |
| GCC votes | `0x5200c` bits **20** (wrapper 1 m-ahb), **21** (wrapper 1 s-ahb), **28** (SE14) | `sdm845.dtsi` (`qupv3_id_1`), the fajita SE12 uses the same 20/21 with bit 26 |
| SE14 clock | branch `0x18734` (CBCR), root clock `0x18738` (RCG), XO/1 | the SE9/SE12 stride `0x130` |
| chip space | 1079×2247 | `X_AXIS_MAX` / `Y_AXIS_MAX` of the stock driver |

**The protocol is FTM5, not FTM4.** The I²C variant of the stock driver uses
`FIFO_CMD_READONE 0x86`, `FLASH_CMD_READ_REGISTER 0xfa` and
`FTS_CMD_FRAMEBUFFER_R 0xa6` with **no** dummy byte before what is read; the
event is eight bytes: byte 0 the event id (`0x03` controller ready, `0x13`
enter, `0x23` motion, `0x33` leave, `0x43` status, `0x53` user report, `0xf3`
error), byte 1 `[7:4]` the finger and `[3:0]` the touch type, and
`x = ((event[3] & 0x0f) << 8) | event[2]`,
`y = (event[4] << 4) | ((event[3] & 0xf0) >> 4)`.

> A hardware sheet written from the phone (`/tmp/TOUCH_SPEC-dipper.md`) lists
> `0x85` and the FTM4 event layout instead. That is the SPI-era FTM4
> description; the stock **I²C** driver of this very phone uses the FTM5
> commands above, and the reference driver reads the chip with them on real
> hardware. The FTM4 path is still in the driver (`sweetsfts_proto=ftm4`) but
> it is not the default.

**The bus is driven by hand on gpio33/34.** The boot firmware leaves the
serial engine's FIFO interface switched off (`GENI_IF_DISABLE_RO = 1` at
`0x64`), so words written to the engine's TX FIFO vanish and only
address-only commands work: the QUPv3 engine is useless for this controller
although it is clocked and reachable. The bit-banged bus is open drain (low =
drive, high = let go, the board has the pull-ups) and the chip stretches the
clock for tens of milliseconds, which the reader waits for.

**Three rules that keep the kernel alive.** The first version of this driver
broke two of them:

1. *Nothing at `0xa98000` is read or written before the clocks and the
   supplies are on.* An unclocked access to the QUP is a bus fault and an
   immediate panic. The order is: GCC vote and clock source → read the
   branches back as "on" → vddio (gpio23) and avdd (RPMh) → reset → first I²C
   access. The SE is mapped early (mapping alone touches no device) but only
   read in the transport step, after the clocks.
2. *Every transfer is bounded.* A slave that does not answer must not hang the
   thread: the bit-bang waits at most 100 ms for the clock and recovers the
   bus, the engine path cancels and aborts its command.
3. *A failed probe is a log line and a sleep.* No panic, no panic-visible
   assert, the driver keeps running.

**What was wrong in the first version** (patch 0217 before 2026-11-28):

* it voted the GCC bits **18/19** (the SE9 recipe) instead of **20/21**, so
  the QUPv3 wrapper of SE14 stayed unclocked — an unclocked engine access is
  exactly the panic of rule 1;
* it spoke **FTM4** (`0x85`, `0xb6`, `0x93`) to a chip that runs **FTM5**, and
  it took the finger id from the wrong nibble;
* it used the raw space 1080×2160 instead of 1079×2247;
* it drove the bus only through the QUPv3 engine, which the boot firmware
  disables;
* it pointed the RPMh at `0x179c0000` (the apps RSC *node*, i.e. drv-0) instead
  of the apps processor's driver region drv-2 at `0x179e0000`;
* it released the reset before the rail was voted and waited 300 ms instead of
  the stock driver's 20 ms low / 100 ms settle.

**Boot args** (all optional, `sweetsfts=1` enables the driver):

| Arg | Meaning |
|---|---|
| `sweetsfts=1` | enable the driver (off by default) |
| `sweetsftsdelay=N` | wait N seconds before touching the hardware (default 45) |
| `sweetsfts_geni=1` | try the QUPv3 engine instead of the bit-bang (only if its FIFO interface is on) |
| `sweetsfts_proto=ftm4` | speak the legacy FTM4 protocol instead of FTM5 |
| `sweetsfts_orient=B` | bit 0 mirror x, bit 1 mirror y, bit 2 swap them |
| `sweetsfts_xraw=N`, `sweetsfts_yraw=N` | the chip's coordinate space (default 1079×2247) |
| `sweetsfts_hidmax=N` | the vertical size of the HID space (default 2400; the HID service divides by 1080×2400, the panel is 2248 high) |

Recommended cmdline for the Mi 8:

```
sweetsfts=1 sweetsftsdelay=30
```

**What a good log looks like** (in this order):

```
SWEET FTS: dipper ST FTS, starting in 30 s (raw 1079x2247 -> 1080 x 2400, FTM5)
SWEET FTS: maps gcc=0x... gpio=0x.../0x...
SWEET FTS: gcc vote 0x... -> 0x... (mask 0x30c00000)
SWEET FTS: clock QUPv3 wrapper 1 m-ahb  0x1800c = 0x...: on
SWEET FTS: clock QUPv3 wrapper 1 s-ahb  0x18010 = 0x...: on
SWEET FTS: clock QUPv3 wrapper 1 SE14   0x18734 = 0x...: on
SWEET FTS: gpio23 vddio high, gpio31 irq input, gpio32 reset low
SWEET RPMH: ... ldoa28 addr=0x... → TCS0 ACTIVE 3300 mV ... done=1
SWEET FTS: ldoa28 vote -> 0 (rsc 0x179e0000 tcs 0x179e0d00)
SWEET FTS: se14 fw=0x300 proto=3 if_disable_ro=0x1
SWEET FTS: the engine's FIFO interface is off; the bus is driven by hand
SWEET FTS: the lines at rest: SDA high SCL high
SWEET FTS: reset released
SWEET FTS: controller ready after 40 ms
SWEET FTS: chip id 36 39 ...
SWEET FTS: system info ... api 3.x, chip0 id 0x36, firmware ...
SWEET FTS: scanning on (the command is echoed)
SWEET FTS: running, 1079 raw x 2247 raw -> 1080 x 2400, poll 2 ms
```

A failed run says which step failed instead of hanging: `the engine's clocks
stay off`, `no controller ready within 2000 ms`, `the controller did not
answer`, `SCL stays low for 100 ms`.

Patch series: 0215 makes the QUPv3 engine in `sweet_touch.c` take the serial
engine as a parameter (the FTS driver reuses that transport and the TLMM
helper); 0216 adds `sweet_rpmh_vreg_enable_at()` so the driver can name the
apps RSC region without changing fajita's defaults; 0217 adds
`bsd/dev/sweet_fts.c`; 0218 wires it up (`bsd/conf/files`, `sweet_ufs.c`).

Still open (needs a device):

* `st_fts_e1.ftb` is **not** uploaded — the driver assumes the firmware in the
  chip answers. The reference driver reads a working FTM5 chip right after the
  reset, so the boot loader has already put the firmware into the controller;
  if the chip does not answer at all, the firmware must be pushed over I²C
  with ST's upgrade protocol (the `0xfa` write path plus the FTB blob), which
  is not implemented;
* the production limits (`stm_fts_production_limits.csv`) are not applied, so
  the edges of the panel may be off by a few pixels;
* the orientation of the chip's axes is assumed to be the panel's (the
  reference driver does the same); `sweetsfts_orient` can correct it.

### Still open

* **PM8998 keys** — `sweetkeys=0` for the same reason.
* **GPU** — still the fajita stage-1 probe (read-only), no Metal yet.


## 2026-11-28: the GUI hunt on the Mi 8 — what is *not* the cause, and the RPMh base

### The RPMh base: 0x179e0000 (fajita's value is right for the Mi 8 too)

`build-boot.sh` carried fajita's `rpmhrsc=0x179e0000 rpmhtcs=0x179e0d00` over
to the Mi 8 unchanged. The Mi 8 downstream DT says:

```
/soc/rsc@179c0000
    compatible = 'qcom,rpmh-rsc'
    label = 'apps_rsc'
    reg = 0x179c0000 0x10000 0x179d0000 0x10000 0x179e0000 0x10000
    reg-names = 'drv-0\0drv-1\0drv-2'
    qcom,tcs-offset = 0xd00
    qcom,drv-id = 0x2
```

`0x179c0000` is the **node**; it carries *three* driver regions, and
`qcom,drv-id = 0x2` selects `drv-2` = **`0x179e0000`**, with the TCS at
`0x179e0000 + 0xd00 = 0x179e0d00`. So fajita's values were right for the Mi 8
as well, and `0x179c0000` is `drv-0` — a mailbox the apps processor does not
own.

That mistake was made here first and cost a boot: pointing the driver at
`0x179c0000` makes the **TCS write land in a foreign mailbox**, which the
driver's own comment predicts ("a TCS write at the wrong base hangs the bus
and freezes the SoC"). The boot with `rpmhrsc=0x179c0000` died after about
**25 seconds** (see "how long the boot lived" below) with the screen stuck on
the apple; the same kernel with `rpmhrsc=0x179e0000` kept running for 600 s
and more. Patch 0216 (`sweet-rpmh-board-bases`) already says all of this — read
its comment before touching the RPMh base again.

The FTS touch driver votes for `ldoa28` (the panel's bias rail) through RPMh,
so with the right base that vote should finally take effect; `dipper-xnu`'s
touch driver (see below) does exactly the same thing and works on the Mi 8.

### The "deadlocked threads in UIKitCore" was a false lead

The sampler output (`SMP <proc> tN pc ... bt ...`) was read as "SpringBoard,
backboardd and lsd are stuck in UIKitCore". Both halves of that are wrong:

* the addresses are **not** in UIKitCore. `0x1c2611ad0`, `0x1c2611030`,
  `0x1c26114f0` and the iconservicesagent abort `0x1c261b198` are all in
  **libsystem_kernel** (image base `0x1c2610000`);
* disassembling them (`dyld-disasm.py`) shows ordinary libc wrappers — a
  `ret`, a `b.lo`/`ret` pair and syscall stubs (`mov x16,#N; svc #0x80`), plus
  the errno setter (`adrp/str/mrs tpidrro_el0`). **Nothing blocks.**

The wrong library name came from a mis-parsed symbol table (see below).
fajita's notes already said it: *"`backboardd[56]` and `SpringBoard[261]`
show in the sampler on their mach_msg wait loops"* — that is the normal state
of a working system, not a stall. **Do not spend time on the sampler stacks
again.**

### Reading the dyld cache symbols (the format, so nobody repeats the archaeology)

`dyld_shared_cache_arm64.symbols` (592 MiB) is 16-byte records:

```
{u32 str_off, u32 type|sect, u32 value_lo32, u32 desc}
```

* `value_lo32` is the low half of the symbol address — the full address is
  `0x100000000 + value_lo32`. Verified on a symbol whose address was checked
  by disassembly: `0x1819b1780` is exactly the
  `adrp/ldr/adrp/ldr/br/brk` stub of
  `_objc_msgSend$observeMoveToURL:withSubitemURL:byWriterWithPurposeID:`.
* `str_off` is the name's offset **inside the image's own string block**; the
  blocks of the images lie one after another in the file, so the base of a
  block has to be found by walking the images in order. The string table of
  the cache itself (`.42.dyldlinkedit`, offset `0x10f5c460`) is sorted by name
  and is *not* parallel to the nlist, so zipping them gives nonsense names
  (that is where the "NXHashTable in libsystem_kernel" story came from).
* The nlist inside the cache (per image, `LC_SYMTAB` of the image's Mach-O)
  is 16 bytes as well: `{u32 desc, u32 type|sect, u32 value_lo32, u32 ?}`.

Tools written for this: `dyld-images.py` (image list from the cache header
mappings), `dyld-disasm.py` (capstone over the raw cache), `dyld-lib.py`
(which library owns an address), `ios-symbols.py` / `ios-symbol.py`.

### Where the Mi 8 GUI actually stands

* The **display path works**: the Apple logo on the panel is iOS's own boot
  screen, drawn by backboardd through the kernel's display path (fajita's
  notes describe the same screen taking ~60 min on sweet).
* **CoreAnimation never composites**: no `matr1x` lines, only 2-4 swaps
  (the kernel logs the first 16), and SpringBoard never creates a surface —
  on fajita's working boot there is `SWEET SURF: SpringBoard create id 4..11
  (272x184 'BGRA', 'LA08' icons), 16 swaps`.
* Everything on the userland side checks out: the D22 identity in the ADT, the
  `purplebuddy`/`managedconfiguration`/`data_ark`/`MediaToolbox` tweaks, the
  keybag, the HID services (the FTS driver delivers real touch events), the
  data volume with the `systemgroup.com.apple.mobilegestaltcache` tree.

### The documented wall (from the fajita notes) and the next moves

fajita hit exactly this symptom and wrote the cause down: **with
`IOAcceleratorES` present during `lsd`'s first-boot LaunchServices seeding,
`lsd` stalls in `libMobileGestalt` and SpringBoard never reaches its run
loop.** The two ways out they used:

* `sweetaccel=0` — the service is never published (QuartzCore then polls for
  it 300 × 100 ms and falls back to the CPU renderer). This is what fajita's
  `console129-noaccel.img` used, and it brought the UI up **there**;
* `metalplugindelay=N` — publish the service N seconds after boot, so the
  seeding window is clean (patch 0177).

Both are boot arguments, no kernel rebuild needed. On the Mi 8 neither helped
*yet*, and the remaining documented suspect is the sandbox container lookup:
patch 0178/0179/0182 still **return `ENOENT`** for the container operation
(`0x43`) that `libMobileGestalt` uses to find the system-group container of
`com.apple.mobilegestaltcache` — with `ENOENT` it reports "Failed to look up
system group" and waits for a helper this port cannot start. Those patches
only *log* the argument block (`sweetsboxlog=1`), and the log is flooded by
~21 000 op-4 calls from cfprefsd, so a targeted patch that logs only `0x43`
is the next kernel change.

Also still open: `metalplugin=1` needs `/System/Library/Extensions/SweetBGMTL.bundle`
in the root image — `tools/mkiosroot-macos.sh` does not install it, so the
Metal plugin path cannot work on the Mi 8 as it stands.

### 2026-11-28, 23:30 — the boot with the wrong RPMh base died after ~25 s, and how to measure that

Boot `rpmhrsc=0x179c0000` (the wrong base, see above) came up, printed 1366
lines of console and then stopped: the apple stayed on the screen for the
seven minutes it was left alone. Three measurements say the machine died at
about **25 seconds**, not that it hung at the desktop:

* the console **flush** header (`SWEETLOG`/`SWEETSH1`/`SWEETST1`) carries a
  flush counter: this boot reached **flush #2**, the `adreno=1` boot before it
  reached #60. fajita's log shows one flush per ~10 s, so #2 ≈ 20 s;
* the console grows at ~3.5 kB/s (fajita: 29 065 bytes at flush 6, 221 772 at
  flush 60), and this boot's last area held 85 992 bytes ≈ 25 s of output;
* the sampler prints its **first** stack at 90 s, and this boot produced **no
  stacks at all** — while the `adreno=1` boot produced 186 of them.

Reading the two logs side by side: the new boot's last lines are *verbatim*
the `adreno=1` boot's lines 1360..1366. The RPMh change is invisible in the
first 208 lines (identical), so the machine did not fail early in the kernel —
it died in the middle of the first boot's daemon startup.

### Where the GUI actually stands (measured, not assumed)

* `backboardd` **does** create surfaces and swap them: `SWEET SURF: backboardd
  create id 2 1125x2436 fmt 0x42475241 (BGRA) planes 0` and `SWEET FB: swap 3`,
  `swap 4`. BGRA with 0 planes is the **CPU** renderer, i.e. QuartzCore has no
  GPU and composites in software — that is the expected `sweetaccel=0` path.
* `SpringBoard` creates **no** surface at all, in any boot. So the window
  server is alive and compositing, and SpringBoard itself never reaches the
  point where it makes a layer. fajita's working boot shows `SWEET SURF:
  SpringBoard create id 4..11 (272x184 'BGRA', 'LA08' icons), 16 swaps` — we
  never get there.
* `iconservicesagent` aborts (`sig 6`, `pc = libsystem_kernel+0xb198`) — 180
  times in the `adreno=1` boot, 4 times in the short one, then it stops
  restarting. IconServices is what SpringBoard asks for the home screen's
  icons, so a crash loop there is a plausible reason for "no SpringBoard
  surface".

### The one boot-arg difference against fajita's working UI configuration

fajita's `console129-noaccel.img` — the configuration that brought the UI up
there — is `adreno=9` + `sweetaccel=0`. **We were running `adreno=1`**, which
per patch 0099 only *probes* the GPU (it writes no register). `adreno=9` is
the full level: 2a power, 2b/2c clocks, 3a GMU firmware, 3d GMU boot, 3e
SMMU stream-table test. `out/boot-a9-dipper.img` is built with `adreno=9`,
the correct RPMh base and `sweetsample=SpringBoard,lsd`.

### What `dipper-xnu` (youzjuzi) does that we do not — and what we take from it

Their project reaches the SpringBoard desktop on the same Mi 8, on a different
stack (EDK2 UEFI -> xnuloader -> XNU, APFS `darwin` partition, HackiOS
userland, Mesa/freedreno GPU). What is worth taking:

1. **`adreno=9` as the baseline** (their `pe_bootargs.c` drives the GPU to
   full level on `dipper` too) — the same conclusion as above.
2. **Their FTS touch driver** (`bsd/dev/mi8_fts.c` inside
   `patches/xnu-mi8.patch`, ~11084-12973): ST FTS at 0x49 on `i2c@a98000`,
   reset/irq on gpio 31/32, `fw st_fts_e1.ftb`, the I/O supply switch on
   **GPIO23**, and the panel bias rail **`ldoa28` asked for over RPMh**. That
   last point is the same one our driver votes for, and it is why our vote
   returned 0 while the RPMh base was wrong.
3. **`/private/var` as a ramfs with a skeleton** (their `userland/src/init.c`:
   `mount("ramfs", "/private/var")`, then the directories from `/etc/var.skel`,
   whose template their `ios165/mkvarskel.py` derives from iOS itself). Ours is
   an 8 GiB HFS+ volume and it *does* mount (`hfs: mounted iOSData on device
   ufsvar0`, `/dev/ufsvar0 on /private/var (hfs, ... journaled)`), iOS even
   garbage-collects orphans there — so the data volume is not the blocker and
   the ramfs route is the fallback, not the first move.
4. **Mesa/freedreno for the A630** instead of our own driver: their
   "A630 GMEM desktop rendering" with `fb_native=2` WC zero-copy scanout at
   59 FPS is the only *working* A630 GPU path on this phone we know of. Ours
   wedges in the CP on an SMMU translation fault (fajita's notes, patches
   0207-0214). Large job, but it is the route to GPU compositing.

What we keep: ABL -> shim -> XNU (their EDK2 path is weeks of work and buys
no GUI), and our data volume.

Also fixed in the tooling: `dyld-images.py` read the cache header's
`mappingOffset`/`mappingCount` from the wrong offsets for a split cache. The
header is `magic[16] = "dyld_v1   arm64"`, then mappingOffset at **0x10** and
mappingCount at **0x14** (each sub-cache file has its own header and its own
single mapping). `dyld-own.py` resolves an address to the image that owns it
by the image's real extent, not by "nearest previous header" — the latter is
what produced the earlier nonsense ("NXHashTable in libsystem_kernel").

### 2026-11-29 00:00 — the wall, located exactly: SpringBoard waits on a LaunchServices lock, lsd waits on a MobileGestalt semaphore

Two boots were compared: `adreno=1` (the one that hung the SoC is excluded, this
is the old fajita RPMh base) and `adreno=9` with the correct RPMh base. The
`adreno=9` boot lives **7 minutes** (flush #43) and produces 35 sampler stacks.

**`adreno=9` did not change the GUI**: `backboardd` still creates two BGRA
surfaces (planes 0 = CPU renderer) and swaps them, and `SpringBoard` still
creates **none**. So the accelerator level is not what holds the desktop back.

The stacks (slide subtracted, `tools/stack-report.py` in the project directory
prints them with function names):

```
lsd  t0   lr libsystem_platform+0x7140
           pc libsystem_kernel+0x1538                (mach_msg wait)
           bt CoreServices+0x13cea8 / +0x136654 / +0x118b44 = __LSServerMain+0x7d8
lsd  t1   pc libsystem_kernel+0xfac                 = _semaphore_wait_trap
           bt libdispatch+0x34360
              libMobileGestalt+0x274bc ... +0xfb28   (11 frames)
              InstalledContentLibrary+0x6f10 ... +0x1fc34

SpringBoard t0
           pc libsystem_kernel+0x1ad0                = ___ulock_wait
           bt CoreServices+0xb57b8 / +0x1cbc0 / +0xe2238 / +0xbbb8
              ControlCenterServices+0x9c64 ... +0x8af4
              BaseBoard+0xf0f4
```

So the chain is:

1. `lsd`'s worker thread is inside **libMobileGestalt** and blocks on a
   **dispatch semaphore** (`_semaphore_wait_trap`).
2. `lsd`'s main thread (`__LSServerMain`) therefore never finishes its
   first-boot LaunchServices seeding and keeps the **LaunchServices context
   lock**.
3. `SpringBoard`'s main thread blocks on that lock (`___ulock_wait` in
   CoreServices/ControlCenterServices) and never reaches its run loop - hence
   no `SWEET SURF: SpringBoard create`, hence the apple.

This is the same wall the fajita notes describe, and it is **not** the GPU.

**Where MobileGestalt waits** - the strings of `/usr/lib/libMobileGestalt.dylib`
in the cache give the whole story:

```
/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist
systemgroup.com.apple.mobilegestaltcache
Failed to look up system group container path: %llu
System group container path: %s should match expected gestalt cache path: %s
```

`libMobileGestalt` asks **containermanagerd** for the path of the system-group
container `systemgroup.com.apple.mobilegestaltcache`. On this port there is no
container database, so the lookup fails ("Failed to look up system group
container path") and MobileGestalt waits for a helper that never answers. The
helper itself is alive and answering (`exec MobileGestaltHelper`, `SWEET FB:
MobileGestaltHelper sel 8 -> 2 bytes`, `sel 28 -> 1 byte` - the same two
answers in both boots).

**Next experiment**: the data volume may be the reason the container lookup
fails. The container directory exists in our volume but is empty, and
`containermanagerd` has to build its database on a writable `/private/var`.
fajita's working configuration (`console129-noaccel.img`) had a **read-only
root** and no data volume at all, so the closest replica of it is
`out/boot-a9-novar-dipper.img` = `adreno=9`, correct RPMh, **no `sweetvar`**.

### 2026-11-29 00:15 — the cause: no process on this port has entitlements

The strings of the two libraries involved give the whole chain:

```
/usr/lib/system/libsystem_containermanager.dylib
    com.apple.security.system-group-containers          <- the entitlement key
    %@ not entitled for system group container %@
    System group container with identifier %@ not found: %@
    wellknownSystemGroupContainers                        <- includes
    systemgroup.com.apple.mobilegestaltcache

/usr/lib/libMobileGestalt.dylib
    /private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist
    Failed to look up system group container path: %llu
    System group container path: %s should match expected gestalt cache path: %s
    _MGServerCopyAnswer(%@) called outside of server
    server_access_check denied access to question %@ for pid %d
    CacheVersion / CacheData / CacheExtra / CacheUUID
```

`lsd` asks **containermanagerd** for the path of the system-group container
`systemgroup.com.apple.mobilegestaltcache`. containermanagerd hands out that
path only to a process that is **entitled** to it, and on this port **no
process has entitlements at all**: the binaries in the restore image are
ad-hoc signed (258 of 265 in /usr/libexec carry LC_CODE_SIGNATURE) but not
one of them has a `__TEXT,__entitlements` section, and our AMFI (patch 0035)
takes entitlements only from the signature. So the lookup fails, MobileGestalt
reports "Failed to look up system group container path" and waits on a
semaphore, lsd never finishes its first-boot seeding, keeps the LaunchServices
context lock, and SpringBoard waits on that lock forever.

The same missing entitlement explains the `iconservicesagent` crash loop: that
daemon needs `systemgroup.com.apple.lsd.iconscache` (it is in the same
wellknown list).

**Patch 0219** (`xnu/patches/0219-sweet-amfi-command-line-entitlements.patch`)
gives the entitlements from the command line instead:

```
sweetent=lsd=mgestalt,lsdicons;MobileGestaltHelper=mgestalt;iconservicesagent=lsdicons
```

The key is always `com.apple.security.system-group-containers` (the one
libsystem_containermanager looks up); the binary is matched by the path of
the file being exec'd, and a binary that is not named gets nothing.

### 2026-11-29 00:40 — the first 0219 never applied, and could not have compiled

The CI run of the first version of 0219 failed in 8 minutes on "one or more
ios-fajita patches were not applied". Four separate defects, all of them in
the patch rather than in the idea:

* **The patch file ended without a newline.** The last line of the file was a
  context line (` `) with no terminating `\n`, so `git apply` stopped reading
  there and reported the whole file as corrupt (`error: corrupt patch at
  ...:194`). A unified diff whose last line lacks a newline needs the
  `\ No newline at end of file` marker.
* **Hunk 2 carried two blank context lines** (` `) between the end of the
  previous comment and `static void` - the file has no blank lines there, so
  the search for the function failed. They were an artefact of editing the
  patch by hand: a context line must be a line that really is in the file.
* **`vnode_getpath()` does not exist in xnu.** The vnode path API is
  `vn_getpath(struct vnode *, char *, int *)` (`bsd/sys/vnode.h`), and unlike
  the older `vnode_getpath()` it does not enter the filesystem - which is what
  a MAC hook wants. `PE_parse_boot_argn()` needs `<pexpert/pexpert.h>`, the
  string functions need `<string.h>`, `MAXPATHLEN` needs `<sys/param.h>`.
* **The full container identifiers did not fit in the command line.** The
  boot-args field of the payload is 608 bytes (`char cmdline[608]` in
  `tools/mkpayload.py`), the whole command line has to fit in it, and with the
  full identifiers the line came to 618 bytes - `mkpayload.py` truncates
  silently, so the tail of `sweetent=` would have been cut off. Groups are now
  named by short aliases (`mgestalt`, `lsdicons`) that the kernel expands
  through `sweet_system_groups[]`; a name that is not an alias is used as a
  full identifier. The current command line is 517 bytes.

**Rule for the next patches:** generate them from the real file. The tree the
CI patches is `0025 + 0035 + 0036 + 0050 + 0064 + 0178 + 0179 + 0182`
(applied in that order to `bsd/kern/sweet_amfi.c`), and `git apply` is strict
about the hunk headers. `tools/check-hunk-counts.py` only checks the counts
against the body, not the context against the tree - the context still has to
be right.

**Also learned:** `/private/var` is **not** optional on this port - without a
data volume iOS's `mount-phase-2` boot task exits 1 and the kernel panics
("userspace panic: boot task failure: mount-phase-2 - exited due to exit(1)"),
because the port panics when a boot task exits non-zero. The closest replica
of fajita's working configuration (read-only root) is therefore not
reachable without making that panic non-fatal first.

### 2026-11-29 01:00 — 0219 compiles and works, but the boot now dies EARLIER

CI run 46197617255 is green: all 219 patches apply (including 0219) and the
kernel builds. The image was flashed and iOS started (the Apple logo, then the
console over it). But the boot **stopped earlier than the working a9 run**:

| | working a9 | this run |
|---|---|---|
| console ring | 191 777 B, flush #43, 7 min alive | 29 264 B, flush #1 |
| last boot task | `mount-phase-2` → lsd → SpringBoard | `data-protection` |
| last line | `exec mobileactivationd` | `exec seputil` |

`a9` ran `data-protection` → `init_data_protection: No SEP present on this
device` → `finish-obliteration` → … → `mount-phase-2`. This run stops dead
right after `exec seputil`: no panic, no `CRASH` line, the kernel simply stops
producing console output (a hang, not a crash).

**The AMFI mechanism itself works.** With `sweet_amfi_debug=1` the hook prints
for every exec: `com.apple.xpc.launchd: 22 entitlements` (from the
signature), `com.apple.mount: 4`, `com.apple.seputil: 3` - unchanged - and
for the binaries without a signature: `no entitlements (none in the signature,
none on the command line)`. So the new fallback branch is entered, `PE_parse_boot_argn()`
is reached and returns without trouble. `sweetent=` itself **cannot** be the
cause of this hang: lsd, iconservicesagent and MobileGestaltHelper never even
started.

**What else differs from the working run** - and this is the thing to check
next:

* the kernel has 0219 (the AMFI hook now calls `vn_getpath()` for every
  signed binary, and prints for every signed binary);
* the command line **lost `sweetfb_noconsole=1`**. In the working a9 run the
  framebuffer console was muted (only the ring got the text); in this run the
  console writes to the panel, which is what the user saw covering the Apple
  logo;
* the command line gained `sweet_amfi_debug=1` (≈50 extra `printf`s in the
  MAC hook, each of which now also goes to the panel).

**Next experiment** (no CI needed - only the boot image changes): same kernel
`ios-fajita/xnu/out-ent/kernel.development.sweet`, command line = the working
a9 line + `sweetent=` (so `sweetfb_noconsole=1` stays, `sweet_amfi_debug=1`
goes away). 518 bytes. If that reaches lsd and SpringBoard, the culprit is the
framebuffer console or the debug printing, not the entitlement mechanism.

**`mkpayload.py` now refuses to truncate the command line.** It used to cut it
at 607 bytes silently - that is exactly how the tail of `sweetent=` would have
been lost.

### 2026-11-29 01:05 — rolling the Mi 8 back to Halcyon

`fastboot flash boot backup/halcyon-gms-boot.img` puts the original boot
image back (its SHA256 is the same as `halcyon-dipper/gms_boot.img`), and the
phone boots Android again. But it then **reboots in a loop**: `userdata` holds
the iOS root, so Android has no `/data`. A full OTA install is needed
(`adb sideload ota-halcyon_dipper-17.0-20261031-1643-Beta-GMS-signed.zip`),
which rebuilds `/data`. The GMS build is the right one - the boot image that
was on the phone is the GMS one.

Note: `restore-dipper.sh` assumes A/B slots (`set_active`), and this phone has
none ("Device does not support slots") - on the Mi 8 the rollback is always
`fastboot flash boot <halcyon boot image>`.
