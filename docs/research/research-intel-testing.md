# Research: how to actually test Intel

Research date **2026-08-12**, live-verified against the upstream trackers and
vendor pages linked inline. Every link is live with no local copy (sources in `docs/research/SOURCES.md`), so
re-fetch before quoting a status: three of the issues below are open and can
change, and one cited listing already read "deleted" when it was fetched.

This answers one question left hanging by `docs/hardware-support.md`'s coverage
plan: Intel is the only vendor in the matrix with a *known* failure and no
owner, and the coverage plan's third mechanism (hourly cloud GPU VMs) is the
one that was assumed to close it. It does not. So what is the cheapest honest
way to own Intel?

---

## 0. Headline answer

**Buy the hardware. There is no cloud path to Intel + WSLg, and the ranking is
Arc A310 first, everything else a distant second.** A discrete Arc A310
(~€100, low-profile ASRock or Sparkle) dropped into the machine that is already
this project's NVIDIA golden device is the cheapest way to reproduce a
citable Intel failure on hardware we control. Renting is not an alternative at
any price: Windows Server is not a WSLg host, Microsoft's GPU-partitioning
support list contains no Intel GPU at all, and Intel's own Tiber cloud is
Linux-only (§3).

Two corrections to how the project has been talking about this:

1. **"Intel" is not one target.** There are two distinct, separately-citable
   failure modes — Arc/Xe renders black at a full frame rate, pre-Arc UHD
   fails a driver ioctl and silently lands on llvmpipe — and a passing result
   on one says nothing about the other (§1). The UHD class is further split
   *per SKU*: UHD 620 fails, UHD 630 works.
2. **The stakes are host-side.** Forcing d3d12 on Intel has blacked out the
   Windows host and bugchecked `dxgkrnl.sys` from inside the guest
   ([microsoft/WSL#14033](https://github.com/microsoft/WSL/issues/14033)).
   Whatever hardware gets bought, the machine doing the testing should be one
   whose host taking a hard fault is an inconvenience rather than a disaster —
   which is a second, independent argument for testing on a desktop rather
   than a laptop.

---

## 1. What has to be reproduced

### 1.1 Arc / Xe: black at a full frame rate

[microsoft/wslg#1330](https://github.com/microsoft/wslg/issues/1330) (opened
2025-05-10, open as of this sweep). Arc 140T, `glxgears` rendering black while
reporting **228-278 FPS**, `GL_RENDERER` reading
`D3D12 (Intel(R) Arc(TM) Graphics)`, on Windows 10.0.26100, WSL 2.4.13.0, Mesa
24.2.8.

This replaces the competitor report that has been carrying the Intel row in
`docs/hardware-support.md` since it was written. It is the same symptom
techneut92 reported on Arc Xe (Meteor Lake) — the difference is that it is now
upstream-citable, with a version stamp and a `GL_RENDERER` string, instead of a
third party's changelog. The competitor report stays as corroboration; it is no
longer the only evidence.

The detail that matters for test design: **the frame rate is healthy.** Nothing
in-guest reports an error. A test that checks "did the compositor survive and
keep presenting" passes on a machine showing the user a black rectangle. Any
Intel result has to include an eyeball or a pixel check, not just a liveness
count.

### 1.2 Pre-Arc UHD 6xx: the ioctl is refused, and the class is split

[microsoft/wslg#1394](https://github.com/microsoft/wslg/issues/1394) (opened
2025-11-23, open). UHD 620, Windows driver 31.0.101.2135, WDDM 3.1:
`/dev/dxg` exists, but `dxgkio_is_feature_enabled: Ioctl failed: -22`, and Mesa
falls back to llvmpipe on its own before anything in our stack gets a say.

Against it, on the same generation, a **working** report: `D3D12 (Intel(R) UHD
Graphics 630)` under Mesa 22.3.3. So "pre-Arc UHD" cannot be written as a
verdict — it is per-SKU, and the two data points we have disagree. This is
the strongest argument for owning a UHD device rather than reasoning about the
class: one more real data point either splits it further or starts to explain
the split (driver branch? WDDM level? Gen9 vs Gen9.5?), and nothing in the two
existing reports settles that.

Note the failure is *safe* — it degrades exactly the way guarantee 1 says it
should, into the llvmpipe floor. It is a diagnosis problem, not a breakage
problem: without the log line, the user sees a slow desktop and no explanation.

### 1.3 Hybrid laptops: WSLg sometimes sees no GPU at all

A separate class, worth knowing about so a bad test rig isn't mistaken for a
finding: on some Intel+NVIDIA laptops WSLg enumerates **neither** adapter and
everything lands on llvmpipe.
[wslg#1396](https://github.com/microsoft/wslg/issues/1396) /
[#1399](https://github.com/microsoft/wslg/issues/1399) (2025 Lenovo Yoga Pro 16,
Intel iGPU plus an RTX 5060) and
[WSL#13295](https://github.com/microsoft/WSL/issues/13295) (Core Ultra 7 155H,
GPU absent) are the detection failures;
[WSL#11208](https://github.com/microsoft/WSL/issues/11208) and
[#12634](https://github.com/microsoft/WSL/issues/12634) are the same Ultra 7
155H with broken OpenGL on the Arc iGPU.

Consequence for §2: a *laptop* is a worse Intel test platform than a desktop,
independent of price. If the candidate machine has two GPUs, a null result may
be this bug rather than anything about Intel's driver, and there is no
documented way to tell the two apart from inside the guest.

---

## 2. The options, ranked

### 2.1 Discrete Arc A310 beside an NVIDIA card — **recommended**

~€100 for a low-profile ASRock or Sparkle board. Goes into the machine that
already serves as the project's Windows golden device, so it costs a card and
an afternoon rather than a second computer, a second Windows license, and a
second WSL install to keep current.

Coexistence with the NVIDIA card is documented workable — the WSLg wiki's
GPU-selection page covers multi-adapter systems and how a WSL session picks
among them; the worst realistic case is changing the BIOS primary-adapter
setting to pick which one drives the desktop. That page is also what a test
procedure should follow rather than guessing, since "which GPU did WSLg
actually hand the guest" is precisely the thing being measured.

**Caveat, and it is this document's own reasoning rather than anything
reported:** an A310 is discrete Alchemist silicon, while wslg#1330's Arc 140T is
a Meteor Lake *integrated* Xe-LPG part. They share the Arc brand and the Mesa
d3d12 path, not the silicon or the display topology. So a *reproduction* on the
A310 is a strong result (it confirms the failure is not one machine's driver
install), but a *clean run* on the A310 is weak evidence — it would not clear
the iGPU that #1330 actually reports. Buy it to reproduce, and treat a green
result as "not reproduced on this part", not as "Intel Arc works".

### 2.2 A used Intel mini-PC

The structurally right answer for the §1.2 UHD class: a small desktop with a
pre-Arc UHD iGPU, no second GPU to confuse detection (§1.3), and a host that
can be crashed without consequence (§0).

The SKU class is 8th/9th-gen corporate tiny/SFF refurbs — HP EliteDesk 800
G4/G5 Mini, Lenovo ThinkCentre M720q/M920q, Dell OptiPlex 3060/5060/7060 Micro,
typically an i5-8500T or i7-8700T, i.e. **UHD 630**; or an Intel NUC8.
Laptop-class 8th gen (i5-8250U, i5-8265U) is **UHD 620** instead. Both sit on
Intel's legacy driver branch (31.0.101.2141).

Which one to buy depends on what you want: a UHD 620 box reproduces the known
*failure* (wslg#1394), a UHD 630 box reproduces the known *success* — the
second is only the more interesting purchase if you are trying to explain the
split rather than confirm it.

**Not established in this sweep:** the price band and the marketplace. No
citable EU listing was found; eBay.de, Back Market and refurbed are candidate
sources that were never price-checked. An "€80-150" figure was floated during
the sweep as an unverified estimate and is deliberately not carried here as
though it were sourced.

**Why it ranks below the A310**, both reasons worth stating because neither
is about price: it needs an entire additional machine plus a Windows
license, where the A310 slots into a Windows host already in the test loop;
and it does not touch Arc/Xe at all, which is the one case the matrix records
as known-broken.

### 2.3 A rented dedicated server (Hetzner Server Auction)

The one rental shape §3 does not disqualify, because a dedicated root server is
bare metal rather than a hypervisor slice — an Intel iGPU on the board could in
principle reach a Windows install, where a cloud VM's paravirtualised display
never can.

The relevant product is Hetzner's [Server Auction](https://www.hetzner.com/sb/)
("Serverbörse"), refurbished dedicated machines whose inventory rotates every
few minutes. **Price band indicator, not a live offer:** a
[listing](https://www.serverhunter.com/offer/hetzner-server-auction-2781700/)
for an i7-8700 (6 cores, 3.2 GHz), 128 GB DDR4, 2× NVMe totalling 2 TB, at
**€36.70/month with a €0.00 setup fee** — which already read "deleted / out of
stock" when fetched on 2026-08-12, so treat it as the shape of the band rather
than something you can buy.

Windows is officially supported to a point: Hetzner supplies
[Windows Server ISOs](https://docs.hetzner.com/robot/dedicated-server/windows-server/windows-server-2025/)
(2016/2019/2022/2025) under SPLA, and will not host unlicensed install media.
Client Windows 11 means bringing your own license and installing through the
KVM console.

**Not established, and this is why it ranks last:**

- **Whether the iGPU is exposed at all.** The i7-8700 has UHD 630 on-die, but no
  Hetzner source confirms the iGPU is enabled on their boards or visible to
  Windows. The only claim found is a
  [LowEndTalk thread](https://lowendtalk.com/discussion/189073/dedicated-server-with-igpu-630-or-newer)
  asserting that Hetzner uses consumer/workstation boards with the iGPU enabled
  on all servers, and quoting Xeon E3-1275v6 / HD P630 boxes around €50 and
  iGPU-bearing auction servers from ~€33/month. Forum claims, unverified; they
  are recorded here as leads, not facts.
- **Whether the Intel driver initialises headless**, on a server board with no
  display attached.
- **What you land on.** The default path is Windows Server, where WSLg's GUI
  story is itself unconfirmed (§3, wslg#1253) — so the cheap version of this
  option runs straight into the dead end, and the version that avoids it costs
  a Windows license plus KVM-console work.

Nobody was found who has run WSLg with GPU access on one. Plausible, not
confirmed, recurring cost, and the most unknowns of any entry here.

---

## 3. Dead ends, with the evidence that closed them

**Windows Server is not a WSLg path.**
[wslg#1253](https://github.com/microsoft/wslg/issues/1253) asks the question
directly and has gone **unanswered since 2024-06-03**. That is not a "no" in
words, but two years of silence on a repo that answers other issues is the
practical answer, and there is no positive report anywhere to weigh against it.
This is not an abstract exclusion: Windows Server is exactly what a rented
dedicated server gives you by default (§2.3), so the cheap version of the one
surviving rental option lands on it.

**Hyper-V GPU partitioning does not reach Intel.** Microsoft's own
[GPU partitioning support list](https://learn.microsoft.com/windows-server/virtualization/hyper-v/gpu-partitioning)
(updated 2026-05-05) names **zero Intel GPUs**. So even the version of the plan
where you rent a bare-metal Windows Server host and partition its GPU into a
guest is closed from the vendor-support side, before WSLg is even reached.

**Intel Tiber (Intel's own developer cloud) is Linux-only.** No Windows image,
so no WSL, so no WSLg. The one cloud with guaranteed Intel GPUs is the one
that cannot run the product under test.

Taken together: the coverage plan's "hourly cloud VM closes a vendor gap for
the price of an afternoon" mechanism is true for NVIDIA and AMD and false for
Intel. `docs/hardware-support.md` now says so in place.

---

## 4. What a result has to capture to count

The two modes need different evidence, and the community-report list in
`docs/hardware-support.md` covers neither completely:

- **Arc/Xe (§1.1):** `GL_RENDERER` *plus* a frame rate *plus* a statement about
  what was visible on screen. A liveness or FPS number alone reproduces the
  exact trap in #1330 — the numbers look fine while the screen is black.
- **UHD (§1.2):** the WSL dmesg/log line either carrying or not carrying
  `dxgkio_is_feature_enabled: Ioctl failed: -22`, the exact Windows driver
  version (the two conflicting reports differ by SKU *and* by Mesa version,
  so the driver string is the tiebreaker), and the WDDM level.
- **Both:** which adapter WSLg actually selected, on any machine with more than
  one — otherwise §1.3's detection bug is indistinguishable from a vendor
  result.

---

## 5. Confidence

- **High:** the two failure modes, their citations, and the version strings
  quoted in §1 — all read from the upstream issues today.
- **High:** the three dead ends in §3 — a documentation page that lists no
  Intel part and an issue with a two-year silence are both directly checkable.
- **Medium:** the A310 recommendation. The price, the form factor and the
  coexistence story are sourced; the judgement that it is the *best* option is
  a ranking in which one rival (§2.2) has no verified price and the other
  (§2.3) may not have a usable GPU at all.
- **Explicitly unverified, flagged in place:** the mini-PC price band and
  marketplace (§2.2 — the SKU classes *are* established, the prices are not);
  and, in §2.3,
  whether Hetzner exposes the iGPU, whether it initialises headless, and the
  forum-sourced price claims. The €36.70/month figure is real but came from a
  listing already marked deleted.
- **This document's own reasoning, not reported by anyone:** the A310's
  discrete-vs-integrated caveat (§2.1), the "a laptop is a worse test rig"
  conclusion (§1.3), and the evidence requirements in §4.
