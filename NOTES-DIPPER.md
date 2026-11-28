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

