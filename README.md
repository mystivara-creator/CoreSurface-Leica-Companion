# CoreSurface Leica Companion (Track 2 Builder & Guarded Framework)

Clean-room, **fail-closed Track 2 Companion Builder** for **[CoreSurface v1.4.0+](https://github.com/mystivara-creator/CoreSurface)** — part of the **[Mystivara Ecosystem](https://mystivara-creator.github.io)**.

## Why a Separate Guarded Companion Architecture?

Most third-party "Leica Camera ports" blindly overwrite `MiuiCamera.apk` across incompatible SoCs, Android SDKs, and lens arrays — causing black viewfinders, broken Video/Portrait modes, or boot-time camera crash loops.

**CoreSurface + CoreSurface Leica Companion** solves this cleanly in 2 layers:
1. **CoreSurface (`~90 KB`, Clean-Room):** Universal **Hardware-Verified Camera Pro Engine V2** + **Dual-Support Leica Bridge** + **0 KB Camera Crash Inspector** + **1-Tap Safe Rollback**.
2. **CoreSurface Leica Companion (This Repo):** A clean-room builder & runtime guard framework that packages a user-supplied flagship Leica `MiuiCamera.apk` (+ optional 3D LUTs & `arm64` `.so` libraries) with:
   - **Pre-Flight Compatibility Gate (`customize.sh`):** Strictly verifies **HyperOS Major**, **Android SDK**, **SoC ISP** (`Snapdragon` vs `MediaTek` vs `XRING`), **Camera2 HAL ≥ FULL**, and **Native Leica Passthrough** *before* installation completes — refusing mismatched flashes fail-closed!
   - **Dynamic Lens & Aux Guard (`post-fs-data.sh`):** Reads CoreSurface's `/data/adb/coresurface/camera_caps.prop` and applies strictly non-persistent (`resetprop -n`) lens guards so 4-lens Ultra APKs don't crash probing non-existent periscope sensors on 2-lens/3-lens Redmi & POCO phones. Zero global `ro.product.mod_device` spoofing, zero `/vendor/etc/camera/*` writes.
   - **CoreSurface 0 KB Crash Watchdog Integration:** Registers as `id=coresurface_leica_companion` (`Companion Active` in CoreSurface WebUI). If `com.android.camera` crashes ≥ 2×, CoreSurface automatically disables the companion module and restores Stock Camera + Camera Pro Engine cleanly.

> **Clean-Room Policy:** Zero copyrighted Xiaomi/Leica APKs, LUTs, or `.so` binaries are stored in this repository. Supply legitimately extracted firmware files from your target HyperOS flagship build when building locally.

---

## Step 1 — Check Your Device's Match Profile

Open **CoreSurface v1.4.0+ WebUI → Camera Hardware Inspector → Companion Match Profile**, for example:

```text
HOS3-SDK36-SNAPDRAGON-HAL_FULL-CAM_6.4.000430.0
```

Supported built-in target profiles (`sh scripts/build_companion.sh --list-profiles`):

| Profile ID | Target Platform | Recommended Source Firmware |
| :--- | :--- | :--- |
| `hos3-sdk36-snapdragon` | HyperOS 3 · Android 16 (SDK 36) · Snapdragon | Xiaomi 15 / 15 Pro / 15 Ultra HOS 3.0 (`MiuiCamera 6.4.x`) |
| `hos3-sdk36-mediatek` | HyperOS 3 · Android 16 (SDK 36) · MediaTek | Xiaomi 14T Pro / 15T Pro HOS 3.0 (`MiuiCamera 6.4.x`) |
| `hos2-sdk35-snapdragon` | HyperOS 2 · Android 15 (SDK 35) · Snapdragon | Xiaomi 14 / 14 Ultra / 15 HOS 2.0 (`MiuiCamera 5.3–6.0`) |
| `hos4-sdk37-snapdragon` | HyperOS 4 · Android 17 (SDK 37) · Snapdragon | Xiaomi 17 / 17 Ultra HOS 4.0 (`MiuiCamera 6.5+`) |

---

## Step 2 — Choose Your Build Path

### Path A (Recommended for HyperOS 3 Unified ROMs) — Self-Patch Your Own Stock `MiuiCamera.apk` (Patcher v3)
Many HyperOS 3 Snapdragon devices (e.g., `kunzite`, `MiuiCamera 6.4.x`) **already ship** all 9 Leica 3D LUTs in `/vendor/etc/camera`, 12 Leica watermark frames in `assets/watermarks/leica/*`, and 4 Leica shutter sound packs in `assets/sounds/*` inside their stock `MiuiCamera.apk` — only gated behind R8/Unicode-obfuscated `Common` & `DataItemFeature` checks.

**Surgical Smali Self-Patcher v3** (`scripts/patch_smali_leica.py` + `scripts/align_apk.py`) unlocks them dynamically with **zero hardcoded obfuscated names**:
- **Dynamic `resources.arsc` R&D Toast Suppressor:** Automatically resolves and suppresses the re-signed priv-app `"权限受限，请联系研发"` toast cleanly with `nop` (opt out via `--keep-rd-toast`).
- **Core Leica Suite (`--mode core`):** Leica Authentic & Vibrant color science + LUTs (`isSupportCvType`), Leica Master Gate (`NoMadrid` -> Leica Shutter Sounds, Leica Filters, Pro Presets & Guide), and Leica Theme CV UI (`isSupportThemeCV`).
- **Full Leica Suite (`--mode full`, default):** Everything in `core` + AI Watermark (`AIWaterModuleEntry`), Watermark V2 Settings (`WmReminderPreference`), Portrait Style Slider (`isPortraitStyleSlideNeeded`), and Video Master Filters (`isSupportVideoMasterFilter`).
- **Android 16 16 KB Page-Aligned APK Packaging:** Pure-Python `scripts/align_apk.py` aligns all `.so` entries uncompressed on 16 KB boundaries (`extractNativeLibs="false"` safe).

Self-patching your **own** stock APK guarantees **100% sensor & HAL match**:

```sh
# 1. Preview matched Leica gates & R&D toast target (dry-run, modifies nothing)
sh scripts/self_patch_leica.sh \
  --profile hos3-sdk36-snapdragon \
  --from-device \
  --dry-run

# 2. Build guarded Companion ZIP from your own stock MiuiCamera.apk
sh scripts/self_patch_leica.sh \
  --profile hos3-sdk36-snapdragon \
  --from-device \
  --mode full \
  --version v1.1.1
```

> **Honest Android 16 Note (Path A):** Because `classes*.dex` is modified, APK signature changes — Android 16 `PackageManager` requires signature verification bypass (e.g., CorePatch / patched `services.jar`) to load a self-patched system priv-app.
>
> **Honest ISP Note:** On mid-range Snapdragon HALs (e.g., `SM6475` / `kunzite`), Leica GPU Filters (*Leica VIV, NAT, BW NAT, BW HC, Sepia, Blue*), Leica Shutter Sounds, Leica Theme UI, Watermark V2 preferences, and Pro Mode work natively in `MiuiCamera`, while the top-right `LEICA AUTH` / `LEICA VIBR` ISP toggle depends on factory flagship CamX/MIVI ISP pipeline nodes (which are not modified or spoofed by this clean-room framework).

### Path B — Package an Unmodified Flagship Leica `MiuiCamera.apk` (Original Xiaomi Platform Signature)
```sh
sh scripts/build_companion.sh \
  --profile hos3-sdk36-snapdragon \
  --apk /path/to/extracted/MiuiCamera.apk \
  --lut-dir /path/to/extracted/leica_luts \
  --libs-dir /path/to/extracted/arm64_libs \
  --version v1.0.0
```

Flash the resulting `dist/CoreSurface-Leica-Companion-<profile>-v1.0.0.zip` in **KernelSU-Next** (with `meta-overlayfs`), **Magisk**, or **APatch**, then reboot once.

---

## Local Verification

```sh
shellcheck -s sh -x module-template/*.sh scripts/*.sh tests/run_tests.sh
python3 -m py_compile scripts/patch_smali_leica.py
sh tests/run_tests.sh
```
