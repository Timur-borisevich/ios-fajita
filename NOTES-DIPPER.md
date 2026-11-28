# ios-dipper — Xiaomi Mi 8 (dipper) port notes

Status: **bring-up**. Base is [`edi194/ios-fajita`](https://github.com/edi194/ios-fajita)
(OnePlus 6T, SDM845). The Mi 8 is the same SoC family, so the port is mostly a
board-data change.

Target: Xiaomi Mi 8 (`dipper`), Qualcomm SDM845, 4×Cortex-A55 + 4×Cortex-A75,
ARMv8.2-A, 6/8 GB RAM, 1080×2248 AMOLED, UFS 2.1, A/B slots.

> Experimental, security-off bring-up. The iOS root goes into `userdata`
> (Android data is erased). Keep `boot_a`/`boot_b` backups and never touch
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

## Open questions (must be answered on the phone)

1. **Upper RAM bank** — the live FDT print gives it; 6 GB units have ~2 GiB
   above 4 GiB, 8 GB units ~4 GiB.
2. **Board variant** — `dtb/dipper/dipper.dtb` is currently the "P0 v2.1"
   variant; the unit's own live tree (Halcyon `/proc/device-tree`) gives the
   exact one.
3. **Does the Mi 8 ABL keep the panel scanning the splash region after the
   hand-off?** If the screen goes black, a real DSI/MDP driver is needed.
4. **ST FTS driver** — the Mi 8 touch (I²C `0xa98000`, addr `0x49`) needs its
   own HID driver; the RMI4 one from fajita is useless here.
