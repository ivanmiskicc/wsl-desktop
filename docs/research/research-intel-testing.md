# Research: how to actually test Intel

Research date **2026-08-12**, live-verified against the upstream trackers and
vendor pages linked inline (listed in `docs/research/SOURCES.md`). Every link
is live with no local copy, so re-fetch before quoting a status: three of the issues below are open and can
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
(~€100, low-profile ASRock or Sparkle) dropped into the NVIDIA Windows machine
that already serves as the golden device is the cheapest way to reproduce a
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

---

## Addendum 2026-08-12 evening: the Hetzner rental route, verified

A second sweep the same day went back at §2.3's three unknowns — is the iGPU
exposed at all, does the Intel driver initialise headless, and what do you
actually land on — and cleared all three. **The rental route works, and §0's
"renting is not an alternative at any price" is wrong as written.** What
survives that sentence is narrower and is stated in §A.5: a rented Hetzner box
proves the Gen12 Xe-LP tier and says nothing about Arc, which is the tier the
matrix records as known-broken. §2.3's ranking of the option as last, and its
grounds for ranking it there, are superseded by everything below.

Live-verified 2026-08-12 unless a line says otherwise. Same warning as the top
of this page: these are live URLs and open issues, so re-fetch before quoting a
status.

### A.1 The iGPU is exposed — "disabled by default" is an OS image, not the firmware

First-hand and specific to the product being considered:
[r/hetzner `16cd0yt`](https://www.reddit.com/r/hetzner/comments/16cd0yt/)
(2023-09-07) is an EX44 owner with `/dev/dri` present and `i915` bound. Their
initial `vainfo` hang was a stale kernel and resolved the next day, so read the
thread to its end — the first post alone looks like a negative result.

The phrase that has been scaring people off — "the iGPU is disabled by default
in installimage" — is a **blacklist in Hetzner's Linux OS image, not a firmware
state**. Hetzner publish the un-blacklisting procedure themselves
([community.hetzner.com/tutorials/howto-enable-igpu/](https://community.hetzner.com/tutorials/howto-enable-igpu/)).
That makes it a Linux-only concern and **irrelevant to this project**, which
installs Windows on the metal and never boots their image at all.

Which silicon: `lspci` dumps posted at
[lowendspirit.com/discussion/6026](https://lowendspirit.com/discussion/6026)
show **EX44 reporting AlderLake-S GT1** and **EX101 reporting Raptor Lake-S GT1
(UHD 770)**. Both are the same Gen12 Xe-LP render generation, which is what the
coverage claim in §A.5 rests on; the naming difference is not a tier
difference.

BIOS is reachable when it needs to be: a **KVM console is free and requestable**
([r/hetzner `1k8fj0l`](https://www.reddit.com/r/hetzner/comments/1k8fj0l/),
2025-04-26), which is what makes §A.3's TPM question a coin-flip rather than a
blocker.

### A.2 Headless is not the blocker — Windows Session 0 is

The dummy-plug folklore is aimed at the wrong problem. What historically broke
Intel GPU work on a monitorless Windows box is **Session 0 isolation**, not the
absent display: Plex forum thread **462413** has hardware acceleration working
when the process runs in an interactive user session and failing when the same
work runs as a Windows service, and reports that **a dummy plug does not help**.
Jellyfin's Intel hardware-acceleration documentation states it directly — "QSV
and VA-API support headless server on both Windows and Linux… monitor not
required". The dummy-plug lore traces back to Intel AMT *display capture*, a
different feature from compute, per the winraid thread on it. On the
virtualisation side, Microsoft's GPU-PV documentation (updated 2025-07-18)
treats **render-only adapters as first-class**, which is exactly the shape a
headless server board presents.

**Operational rule that follows from this, and it is the one thing to get
right:** run WSL from inside an interactive RDP session. **Disconnecting the
RDP session preserves it; logging off kills it.** A test run left as a service
or started after a logoff is testing Session 0, not Intel.

**Unverified, and flagged as inference rather than evidence:** nobody was found
with a first-hand `/dev/dxg` + working-d3d12 report on a genuinely headless
Intel Windows box. The conclusion above is assembled from adjacent evidence
(QSV/VA-API headless, GPU-PV render-only, Session 0 as the real variable), not
read off a matching report. Also unknown: how the RDP GPU-preemption group
policy interacts with GPU-PV.

### A.3 Windows 11 client installs — and the NIC is what decides it

Current practice is documented and recent:
[r/hetzner `1rer7rg`](https://www.reddit.com/r/hetzner/comments/1rer7rg/)
(2026-02-25) covers installing Windows from the rescue system, including that
support will plug in a USB ISO if asked. Client Windows specifically is
**proven on an EX44** at
[lowendtalk.com/discussion/186001](https://lowendtalk.com/discussion/186001),
which also carries the fix for the failure mode everyone hits — with CSM fully
disabled, QEMU needs `-bios /usr/share/ovmf/OVMF.fd` to boot UEFI/GPT. **Secure
Boot is unsupported by Hetzner; leave it off.**

**The new gotcha, and it flips the default choice from Server to client:** EX
boxes ship the **Intel I219-V NIC, which Intel blocks on Windows Server** — the
driver refuses to install, which is why
[r/hetzner `1kicglz`](https://www.reddit.com/r/hetzner/comments/1kicglz/) is a
failed Server install and why
[loopback-kr/Intel-I219-V-for-Windows-Server](https://github.com/loopback-kr/Intel-I219-V-for-Windows-Server)
exists at all. Windows 11 **client** takes the stock driver and sidesteps the
whole thing. This is a second, independent reason to go client, on top of
§3's wslg#1253 — which was re-checked in this sweep and is **still unanswered,
still the practical no on Windows Server**.

**Order new, not auction.** The auction inventory does not let you pin the
board, and the NIC and iGPU facts above are EX-line facts.

**TPM is unresolved, and the sources conflict.** The IncusOS install guide says
to request the KVM console and enable the TPM device (fTPM/PTT) in BIOS; AXYZE
reports that newer Hetzner BIOSes are locked against exactly that. **Plan on the
LabConfig registry bypass** and treat a working fTPM as a bonus — the bypass is
on the critical path in §A.4 either way, so a locked BIOS costs nothing.

### A.4 The recommendation, and what it costs

**EX44** — i5-13500, UHD 770, 64 GB, 2× 512 GB NVMe — **EUR 44/month plus EUR 39
setup**, FSN1 or HEL1, **ordered new**.

> **[Correction 2026-08-12 late — these two figures are superseded.]** Both the
> monthly rate and the setup fee below are wrong as of the same evening they
> were written: Hetzner dedicated root servers bill **hourly with no setup
> fee**. The corrected numbers, and what they do to this section's cost
> arithmetic and to §A.5's ranking, are in **Addendum 3** at the end of this
> document. The text here is left as written per this project's convention that
> a research document records what was researched.

1. Boot the rescue system.
2. Run QEMU with the OVMF bios flag (§A.3), the Windows 11 ISO attached, and
   `-vnc :1` reached over an SSH tunnel.
3. At OOBE, `Shift+F10` → the LabConfig registry keys `BypassTPMCheck` and
   `BypassSecureBootCheck`.
4. Install the NIC driver and run Hetzner's static-IP script *before* rebooting.
5. Reboot onto bare metal, connect over RDP.
6. Install the Intel DCH driver, then `wsl --install`.

**Effort: 4-8 hours for a first install**, plus 1-3 more if the KVM console is
booked when you need it. **First month lands around EUR 83.** Activation note:
**phone activation ended 2025-12-03** — use the Product Activation Portal.

**Licensing residual, unresolved and stated plainly because it does not go
away:** Hetzner is **not a Microsoft Listed Provider**, so the Authorized
Outsourcer terms are what apply, and retail Windows 11 client on rented metal is
**unsettled**. Weighing on the permissive side: Hetzner's own documentation
permits bringing your own Windows license, and no report was found of Hetzner
objecting to a client install. Against it: one **unverified** LowEndTalk claim
that client Windows in datacenters is EULA-forbidden. This is a real residual,
not a formality — it is the reason this addendum does not simply promote renting
above buying.

### A.5 Coverage honesty — what a green EX44 run would *not* prove

An EX44 proves **Gen12 Xe-LP (UHD 770) on the current driver branch**:
`/dev/dxg` present, Mesa d3d12 live, WSLg up, and the headless/RDP question in
§A.2 answered first-hand. That is a real, currently-missing data point, and it
is the *modern-driver* counterpart to the legacy-branch UHD story in §1.2.

**It does not reproduce the failure this project actually documents.** The
most-reported live breakage is entirely the **Xe2 / Arc iGPU tier** —
[microsoft/WSL#12634](https://github.com/microsoft/WSL/issues/12634), opened
2025-02-25 and still active as of **2026-08-07**, spanning Meteor, Arrow, Lunar
and Panther Lake: black `glxgears`, `dxgkio_query_adapter_info Ioctl failed:
-22`, with the only known workarounds being llvmpipe or a hand-built Mesa `dzn`.
No rented Hetzner box reaches that silicon. A green EX44 run is "Gen12 Xe-LP is
fine", not "Intel is fine" — the same trap as §2.1's A310 caveat, arriving from
the other direction.

Two further limits: this route **cannot prove the hybrid-laptop class** of §1.3
(a server board has one GPU, which is a virtue for isolating variables and a
disqualification for that bug), and **QSV inside WSL is unavailable regardless**,
per Jellyfin — so do not plan any media-transcode check as part of the run.

So the ranking after this sweep: **§2.1's A310 still comes first**, because it is
the only affordable option aimed at the tier the matrix calls broken. The EX44
moves from "last, with the most unknowns" to a **verified second instrument that
answers a different question** — modern-branch Xe-LP and headless behaviour —
for a recurring fee and an unsettled license.

> **[Superseded in part — see Addendum 3.]** "For a recurring fee" is no longer
> the right frame: the billing is hourly and prorated, so the instrument costs
> single-digit euros to use and nothing to stop using. The unsettled license is
> unchanged.

---

## Addendum 3, 2026-08-12 late: the price was wrong, and the Arc tier may be rentable after all

Two corrections to Addendum 2, both **author-verified live on hetzner.com's
Server Finder the same evening** (screenshot taken). Neither changes any
technical finding above — the iGPU exposure, the Session 0 rule, the NIC
problem and the coverage honesty in §A.5 all stand exactly as written. What
changes is the *cost model*, and one conclusion that rested on it.

### A3.1 Hourly billing, no setup fee — §A.4's arithmetic is superseded

Hetzner dedicated root servers now bill **hourly, prorated, with a zero setup
fee**. For the box §A.4 recommends:

| | Addendum 2 said | Actually, 2026-08-12 |
|---|---|---|
| EX44 recurring | EUR 44/month | **EUR 0.0945/h**, capped at **EUR 59/month** |
| EX44 setup | EUR 39, one-off | **EUR 0.00** |
| First month | "around EUR 83" | the hours you actually use |

Stock caveat, because it is the one thing that can make this plan not work on
the day: the variant on offer is listed as **EX44-1-LTD** and marked
**"Limited"** — availability is not guaranteed, so check before planning around
it rather than after.

**What that does to the plan.** §A.4's install procedure is unchanged and is
still the critical path; what collapses is the commitment. An
order → install → test → delete cycle over a weekend is **roughly EUR 5
excluding VAT**, which makes it the cheapest option this whole document has
found — cheaper than the A310 it was ranked behind, and cheap enough that the
one genuinely open risk (the headless `/dev/dxg` question flagged as inference
rather than evidence in §A.2) becomes a ~EUR 2 order-check-delete experiment
instead of something to keep researching. A negative result is publishable as
the first datapoint either way.

Two consequences worth stating because they close open threads elsewhere in
this document: the **Server Auction detour of §2.3 is dead** — there is no
longer a setup fee to amortise, and ordering new pins the board, which the
auction cannot — and the **servers.com SBM comparison is moot**, so the "does
that Dell expose an iGPU" question never needs answering.

Plan of record: **EX44 hourly, order → test → delete.**

### A3.2 EX63 — an Arc-tier box, which §A.5 assumed did not exist

§A.5's central limitation is that **no rented Hetzner box reaches the Xe2/Arc
iGPU tier** that [WSL#12634](https://github.com/microsoft/WSL/issues/12634)
documents. That is now wrong as a blanket statement, and the correction is
worth more than the price one: Hetzner's **EX63 is a Core Ultra 7 265 —
Arrow Lake, with an Arc-class Xe-LPG iGPU**, which is precisely the bug tier.

Indicative pricing, and read the units carefully because they are **not on the
same basis as A3.1's**: approximately **EUR 92.50 setup** plus **EUR 0.2985/h
including VAT**. That is a setup fee where the EX44 has none, and a
VAT-inclusive hourly rate where the EX44's EUR 0.0945/h is quoted excluding it,
so do not compare the two numbers directly.

**This is the second experiment, not the first**, for one reason: the load-
bearing fact behind the EX44 plan — that the iGPU is exposed to the operating
system rather than blacklisted only in Hetzner's Linux image (§A.1) — rests on
a first-hand `/dev/dri` report from an EX44 owner. **No equivalent report for an
EX63 was found.** If EX63 exposes its iGPU the way EX44 demonstrably does, then
the tier this project's hardware matrix records as known-broken becomes
reproducible on demand for the first time. If it does not, the EX44 run has
already cost almost nothing and taught the method.

Sequence: **EX44 first** (proves the install path, the headless/RDP question
and Xe-LP), then **EX63** (attempts the Arc tier). §A.5's honesty about what a
green EX44 run does *not* prove is unaffected — it still only speaks for Gen12
Xe-LP.

### A3.3 Two environment knobs to record, not preconditions

From the same round, and filed here so they are not rediscovered on the box:

- The RDP group policy **"Use hardware graphics adapters for all Remote Desktop
  Services sessions"** affects how the *host's own RDP session* renders. It is
  **independent of `/dev/dxg`**, which reaches the GPU through GPU-PV, so it
  cannot change the go/no-go answer. Record its state with the run; do not
  treat setting it as a prerequisite.
- Likewise the Jellyfin-derived advice in §A.2 about disabling things: an
  environment variable to note in the writeup, not a step in the procedure.
- The **ASPEED-BMC-only** claim that appears in discussions of Hetzner boxes
  **does not apply to EX44**: it is a consumer board with an external bookable
  KVM, and the first-hand Linux `/dev/dri` proof in §A.1 is from that exact
  product line.
