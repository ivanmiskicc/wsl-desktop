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
| **Intel** (Arc/Xe iGPU) | **Known broken on Arc Xe (Meteor Lake)** — d3d12 renders a black/broken surface; llvmpipe fallback required | Yes | techneut92's installer detects Intel and forces llvmpipe by default (MIT, credited) | Not tested |
| **Qualcomm / ARM64** (Snapdragon X) | Unknown | Expected (llvmpipe builds on ARM64) | None yet | Not tested |
| **No GPU / headless** | N/A | Yes | Parity rig runs this configuration continuously | Parity rig, every run |

"Expected working" means the architecture supports it and someone credible has
reported it, not that we have run our stack on it. Nothing in this table is
promoted to "verified" without a log from the actual hardware.

## Known vendor quirks and their escapes

| Symptom | Vendor | Cause | Escape |
|---|---|---|---|
| Black screen with a visible cursor | Intel Arc Xe | d3d12 surface broken on that driver | `HYPRLAND_FORCE_SOFTWARE=1` (launcher then selects llvmpipe) |
| Skewed / diagonally-sheared image | Any, if the mapping pitch differs from the buffer pitch | Historical stride bug class | Fixed by construction; if it ever reappears, capture `AQ_CURSOR_DIAG=1` output and file it |
| Cursor invisible or a black square | Any | Cursor buffer without alpha, or wrong pool stride | Fixed (ARGB enforced end-to-end, pitch from the dumb buffer); `cursor { no_hardware_cursors = true }` as a config-level escape |
| Stale content dragged during resize | Any GPU-rendered path without a fence | Render not finished before the shm copy | `HYPRLAND_IMPLICIT_FINISH=1` |
| `/dev/dri/card0` missing after `modprobe vgem` | Any | The running WSL kernel may not ship a loadable vgem module | See "vgem availability" below |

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
   Linux machine for the parity rig.
2. **Virtualization** — a Windows 11 KVM guest with nested virtualization
   covers everything except the GPU path (launcher, vgem, key routing, RAIL
   windowing, resize, clipboard, restart survival, llvmpipe). This is the
   day-to-day test bed; it cannot substitute for vendor GPU testing, because
   `/dev/dxg` is a channel to the host's WDDM driver and cannot be emulated.
3. **Cloud instances** — hourly Windows VMs with real GPUs (e.g. Azure NV-series
   for NVIDIA, NGads for AMD) can close a vendor gap for the price of an
   afternoon.
4. **Community reports** — the intended long-term mechanism. A report is only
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
