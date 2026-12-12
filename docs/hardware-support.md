# Hardware support policy and matrix

**Goal: every machine that can run WSLg runs this desktop.** Accelerated where
the GPU stack allows it, gracefully software-rendered where it does not, and
never a silent failure in either case.

This is a support *policy* first and a test matrix second: we cannot own every
GPU, so the code must be written so that vendor differences degrade instead of
break, and the diagnostics must make a stranger's bug report actionable.

## The three guarantees

1. **Universal floor.** llvmpipe (CPU rendering) works on every vendor, every
   driver, every WSL kernel. If GPU detection fails for any reason, the
   launcher falls back to it and says so. Measured on the parity rig: the full
   desktop is usable this way (v1 measured 28.4 FPS in es2gears vs 57.9 with
   d3d12 — half speed, not unusable).
2. **No vendor-specific assumptions in code.** Every place a driver could
   differ is handled by construction, not by knowing the vendor:
   - Stride comes from the mapping `gbm_bo_map` returns, divided by the
     buffer's own height — never from attributes, never assumed to match
     (aquamarine patch 0007/0010; hardened after the v0.1 final review).
   - `DRM_FORMAT_MOD_INVALID`, never LINEAR — d3d12 refuses LINEAR allocation.
   - `GBM_BO_USE_SCANOUT` gated on the backend actually being DRM.
   - Cursor uploads go through a coherent dumb buffer, not a GPU-mapped bo.
   - A failed frame degrades to a bufferless commit; the render loop survives.
3. **Documented quirks + one-flag escape.** Every known vendor problem is
   listed below with the environment variable that works around it. No user
   should have to read source to get a working desktop.

## Vendor matrix

| Vendor / stack | Accelerated (d3d12) | Software floor | Evidence | Tested on |
|---|---|---|---|---|
| **NVIDIA** (discrete) | Expected working | Yes | An earlier private build of this stack ran the full desktop accelerated on NVIDIA; Hyprland upstream also carries NVIDIA-specific paths worth watching | NVIDIA discrete GPU on real WSLg — pass pending for this repository |
| **AMD** (iGPU/discrete) | Expected working; unverified | Yes | Competitor (techneut92) reports d3d12 hardware-accelerated on AMD | Parity rig only, on Linux with an AMD Radeon 780M; real WSLg needs Windows on bare metal or a cloud AMD instance — a KVM guest cannot test it |
| **Intel** (Arc / Xe iGPU) | **Known broken** — d3d12 renders black *at a full frame rate*; llvmpipe fallback required | Yes | Upstream [microsoft/wslg#1330](https://github.com/microsoft/wslg/issues/1330) (opened 2025-05-10, open): Arc 140T, `glxgears` black at 228-278 FPS, `GL_RENDERER` "D3D12 (Intel(R) Arc(TM) Graphics)", Windows 10.0.26100, WSL 2.4.13.0, Mesa 24.2.8. Corroborated across the whole Xe2/Arc iGPU tier by [microsoft/WSL#12634](https://github.com/microsoft/WSL/issues/12634) (opened 2025-02-25, still active 2026-08-07): Meteor/Arrow/Lunar/Panther Lake, black `glxgears`, `dxgkio_query_adapter_info Ioctl failed: -22`, workaround llvmpipe or a hand-built Mesa `dzn`. Same symptom techneut92 reported on Arc Xe (Meteor Lake); his installer detects Intel and forces llvmpipe by default (MIT, credited) | Not tested — a discrete Arc A310 next to another GPU is the cheapest reproduction (see coverage below) |
| **Intel** (pre-Arc UHD 6xx) | **Split per SKU** — UHD 620 never reaches d3d12 at all (driver ioctl refused, automatic llvmpipe); UHD 630 reported working | Yes | [microsoft/wslg#1394](https://github.com/microsoft/wslg/issues/1394) (opened 2025-11-23, open): UHD 620, driver 31.0.101.2135, WDDM 3.1, `/dev/dxg` present but `dxgkio_is_feature_enabled: Ioctl failed: -22`. Against it, a working report on the same generation — `D3D12 (Intel(R) UHD Graphics 630)`, Mesa 22.3.3 | Not tested — a UHD 6xx machine running Windows off an external drive is planned |
| **Qualcomm / ARM64** (Snapdragon X) | Unknown | Expected (llvmpipe builds on ARM64) | None yet | Not tested |
| **No GPU / headless** | N/A | Yes | Parity rig runs this configuration continuously | Parity rig, every run |

"Expected working" means the architecture supports it and someone credible has
reported it, not that we have run our stack on it. Nothing in this table is
promoted to "verified" without a log from the actual hardware.

## Known vendor quirks and their escapes

| Symptom | Vendor | Cause | Escape |
|---|---|---|---|
| Black screen with a visible cursor | Intel Arc / Xe | d3d12 surface broken on that driver — it presents black while the frame rate looks healthy, so nothing in-guest reads as an error ([wslg#1330](https://github.com/microsoft/wslg/issues/1330)) | `HYPRLAND_FORCE_SOFTWARE=1` (launcher then selects llvmpipe) |
| Session silently on llvmpipe though `/dev/dxg` exists; log carries `dxgkio_is_feature_enabled: Ioctl failed: -22` | Intel UHD 620 | The Windows driver refuses WSL's feature query, so Mesa falls back on its own before we get a say ([wslg#1394](https://github.com/microsoft/wslg/issues/1394)) | None needed — this is the floor working. Do report the driver version: this generation is split per SKU, and UHD 630 works |
| No GPU detected at all, on a laptop with two of them | Intel iGPU + NVIDIA dGPU | WSLg enumerates neither adapter ([wslg#1396](https://github.com/microsoft/wslg/issues/1396) / [#1399](https://github.com/microsoft/wslg/issues/1399), 2025 Lenovo Yoga Pro 16 with an RTX 5060; [WSL#13295](https://github.com/microsoft/WSL/issues/13295), Core Ultra 7 155H). Broken-OpenGL-on-the-Arc-iGPU variants of the same class: [WSL#11208](https://github.com/microsoft/WSL/issues/11208), [#12634](https://github.com/microsoft/WSL/issues/12634) | None known; the llvmpipe floor carries the session |
| The **Windows host** display blacks out, or bugchecks in `dxgkrnl.sys` | Intel | `GALLIUM_DRIVER=d3d12` driving Intel through `/dev/dxg` has taken the host down from inside the guest ([WSL#14033](https://github.com/microsoft/WSL/issues/14033)) | Do not force d3d12 on Intel; leave it on the software floor |
| Skewed / diagonally-sheared image | Any, if the mapping pitch differs from the buffer pitch | Historical stride bug class | Fixed by construction; if it ever reappears, capture `AQ_CURSOR_DIAG=1` output and file it |
| Cursor invisible or a black square | Any | Cursor buffer without alpha, or wrong pool stride | Fixed (ARGB enforced end-to-end, pitch from the dumb buffer); `cursor { no_hardware_cursors = true }` as a config-level escape |
| GL apps inside a nested session (x11shim, or KWin) are black, or `LIBGL_ALWAYS_SOFTWARE=1` fails to fix them | Any, but Intel Arc / Xe is where it bites | Apps in a nested session inherit the session's `GALLIUM_DRIVER`, so they take the same d3d12 path — and the escape does not *compose* with a pin: it selects the software screen while the pin still names the pipe driver, so the pair either works (software pin) or breaks GL outright (`docs/traps.md` #21). Measured inside an x11shim session; structurally identical for KWin, whose launcher likewise exports no GPU variable of its own and whose *compositor* is CPU-side regardless, but not separately measured there | `env -u GALLIUM_DRIVER -u MESA_LOADER_DRIVER_OVERRIDE LIBGL_ALWAYS_SOFTWARE=1 <app>` — strip the pins, don't just add the escape. Set it in the environment the launcher starts from, or in your WM's / session command's startup, to cover the whole nested session |
| Stale content dragged during resize | Any GPU-rendered path without a fence | Render not finished before the shm copy | `HYPRLAND_IMPLICIT_FINISH=1` |
| `/dev/dri/card0` missing after `modprobe vgem` | Any | The running WSL kernel may not ship a loadable vgem module | See "vgem availability" below |

**Why Intel's software default is a host-safety position, not a picture-quality
one.** Everywhere else in this table a broken accelerated path costs you the
session. On Intel it has cost people the machine: forcing d3d12 through
`/dev/dxg` on Intel hardware has produced Windows-side display blackouts and
`dxgkrnl.sys` bugchecks, from inside the guest ([microsoft/WSL#14033](https://github.com/microsoft/WSL/issues/14033)).
That is the reason the standing advice for Intel is llvmpipe unless you have a
specific reason otherwise — the same default techneut92's installer applies —
and it is worth stating plainly because the guest-side symptom (a black window)
looks far cheaper than the risk actually is. Per guarantee 2 it stays *advice*
rather than vendor sniffing in our own code; per guarantee 3 it is one flag to
apply.

## vgem availability (open question, checked first on every new machine)

Our launcher assumes `modprobe vgem` succeeds because Microsoft's WSL kernel
ships `CONFIG_DRM_VGEM=m`. A competitor project builds `vgem.ko` out-of-tree
against Microsoft's kernel source instead, which implies that on some current
kernels it is not available as a module. Until we have data from several
machines, the first check on any new hardware is:

```bash
sudo modprobe vgem && ls -l /dev/dri
```

If that fails, the fallback (documented, not yet implemented) is building the
module out-of-tree against the matching `linux-msft-wsl-*` source, installing
it under `/lib/modules/$(uname -r)/extra/`, and persisting it via
`/etc/modules-load.d/` — with a rebuild triggered when `uname -r` changes.

## How coverage actually gets filled

1. **Real hardware** — an NVIDIA Windows PC for the real-WSLg pass and an AMD
   Linux machine for the parity rig. An Intel UHD 6xx machine running Windows
   off an external drive is a planned, unverified way to cover one SKU of the
   split UHD class; `docs/research/research-intel-testing.md` §2.3 has the
   procedure and the three risks.
2. **Virtualization** — a Windows 11 KVM guest with nested virtualization
   covers everything except the GPU path (launcher, vgem, key routing, RAIL
   windowing, resize, clipboard, restart survival, llvmpipe). This is the
   day-to-day test bed; it cannot substitute for vendor GPU testing, because
   `/dev/dxg` is a channel to the host's WDDM driver and cannot be emulated.
3. **Cloud instances** — hourly Windows VMs with real GPUs (e.g. Azure NV-series
   for NVIDIA, NGads for AMD) can close a vendor gap for the price of an
   afternoon. **No hourly VM reaches Intel.** Windows Server is not a WSLg path
   — [wslg#1253](https://github.com/microsoft/wslg/issues/1253) asked and has
   gone unanswered since 2024-06-03 — and Microsoft's own
   [GPU-partitioning support list](https://learn.microsoft.com/windows-server/virtualization/hyper-v/gpu-partitioning)
   (updated 2026-05-05) names no Intel GPU at all; Intel's own Tiber cloud is
   Linux-only. What *is* rentable is bare metal: a Hetzner **EX44-class**
   dedicated server (UHD 770) with **Windows 11 client** self-installed from the
   rescue system — a verified route as of 2026-08-12, **billed hourly at EUR
   0.0945/h with a EUR 0.00 setup fee** (capped at EUR 59/month), so an
   order-test-delete weekend is a single-digit-euro experiment rather than a
   subscription. There is still a residual licensing question and a hard
   operational rule (run WSL inside an interactive RDP session; a logoff kills
   it). See the addenda to
   `docs/research/research-intel-testing.md`. It covers the **Xe-LP /
   modern-driver tier only**. The Arc iGPU tier
   ([WSL#12634](https://github.com/microsoft/WSL/issues/12634)) was written off
   as unrentable anywhere, and that is now **an open question rather than a
   closed one**: Hetzner's **EX63** is a Core Ultra 7 265 (Arrow Lake), which is
   exactly that tier, on the same hourly billing. Whether its iGPU is exposed
   the way EX44's demonstrably is has not been established — no first-hand
   Linux `/dev/dri` report for an EX63 was found — so it is the *second*
   experiment, after an EX44 run proves the method.
4. **Cheap dedicated hardware** — for a vendor with no cloud path, the smallest
   part that reproduces the failure beats renting nothing. A discrete Arc A310
   (~€100, low-profile ASRock/Sparkle) alongside an NVIDIA card is
   the cheapest Arc reproduction; multi-GPU coexistence is documented workable
   on the WSLg wiki's GPU-selection page, worst case a BIOS primary-adapter
   change. Ranked against the alternatives in
   `docs/research/research-intel-testing.md`.
5. **Community reports** — the intended long-term mechanism. A report is only
   useful if it carries the diagnostics, so the issue template asks for:
   GPU vendor + model, Windows GPU driver version, `wsl --version`,
   `uname -r`, `ls /dev/dri`, the launcher's `WSLDESK_DRY_RUN=1` output, and
   the compositor log with `AQ_CURSOR_DIAG=1` set.

## Non-goals

- We do not require a GPU. The software path is a supported configuration, not
  a failure mode.
- We do not ship vendor-specific rendering hacks in the compositor patches. A
  vendor workaround belongs in the launcher's detection logic (where a user can
  see and override it), not buried in a patch.
