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

`bsd/dev/sweet_fts.c` drives the Mi 8's ST FTS controller. It reuses the QUPv3
FIFO engine from `bsd/dev/sweet_touch.c` (patch 0215 makes the serial engine a
parameter, so one image serves several controllers) and the same HID path
(`sweet_hid_touch()` / `sweet_hid_key()`).

| Item | Value | Source |
|---|---|---|
| I²C engine | QUPv3 **SE14**, `i2c@a98000` | `boards/dipper/dipper.dtb` `/soc/i2c@a98000` |
| I²C address | `0x49` | `fts@49`, `compatible = "st,fts"` |
| I²C pins | gpio33/gpio34, function `qup14` (mux 2) | `qupv3_se14_i2c_pins` |
| IRQ | gpio31, level low (`0x2008`) | `fts,irq-gpio` |
| Reset | gpio32, active low | `fts,reset-gpio` |
| Keys | `0x9e` (home), `0x8b` (menu) | `fts,key-num`, `fts,key-codes` |
| avdd | PM8998 **ldoa28**, 3.3 V | `avdd-supply`, `regulator-init-voltage` |
| apps RPMh RSC | `0x179c0000`, TCS `+0xd00` | `/soc/rsc@179c0000` |

Enable with `sweetsfts=1`; **off by default**, so fajita's RMI4 path
(`sweetts=1`) is untouched. Bisect switches: `sweetsfts_nogpio`,
`sweetsfts_noclk`, `sweetsfts_norc`, `sweetsfts_norail`, plus
`sweetsfts_gccmask`/`sweetsfts_cbcr`/`sweetsfts_rcg` and
`sweetsfts_xraw`/`sweetsfts_yraw`/`sweetsftsdelay`.

Patch series: 0215 makes the QUPv3 engine in `sweet_touch.c` take the serial
engine as a parameter (the FTS driver reuses that transport instead of
copying it, and the TLMM helper is shared the same way); 0216 adds
`sweet_rpmh_vreg_enable_at()` so the driver can use the Mi 8 apps RSC
without changing fajita's defaults; 0217 adds `bsd/dev/sweet_fts.c`; 0218
wires it up (`bsd/conf/files`, `sweet_ufs.c`).

Still open (needs a device):

* the GCC branch vote for SE14 (bit 28 of `gcc 0x5200c`) and its CBCR/RCG
  addresses are interpolated from the two measured engines (SE9 → bit 23,
  SE12 → bit 26; SE9 CBCR `0x18144`, SE12 CBCR `0x184d4`, stride `0x130`);
* `st_fts_e1.ftb` is **not** uploaded — the driver assumes the firmware in the
  chip answers; the production limits (`stm_fts_production_limits.csv`) are
  not applied either;
* the raw touch space is 1080×2160 (the Android driver) and is scaled to the
  1080×2248 panel.

### Still open

* **PM8998 keys** — `sweetkeys=0` for the same reason.
* **GPU** — still the fajita stage-1 probe (read-only), no Metal yet.

