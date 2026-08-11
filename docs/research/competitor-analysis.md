# Competitor analysis

Research date: 2026-08-11. Scope: every project attempting some version of
"a real desktop/compositor experience on WSL/WSLg," graded on the same axes
we'd want applied to ourselves. Builds on, and does not repeat the legwork
of, `docs/research/research-prior-art-survey.md` (the six-compositor-family
survey) and `docs/research/archive/DISCOVERED.md` (the 65-source discovery
sweep) — this document's job is to turn that research into a head-to-head
comparison and a set of "steal this" / "we already win here" calls. Deep
new research for this pass went into `wsland` specifically (primary target,
see §3); everyone else is graded from already-archived evidence plus a
handful of targeted follow-ups.

Sources for claims about our own project: `README.md`, `docs/verification.md`
§6 (what's rig-verified vs. what needs the pending golden-device
pass), `docs/roadmap.md`. We are graded exactly as honestly as everyone
else — where a competitor beats us or ties us, this says so.

## 1. Executive summary

**Nobody surveyed has a compositor that presents through `wl_shm` while
still rendering on a real GPU under WSLg.** That claim from the prior-art
survey holds after this pass. But three competitors are close enough, or
strong enough on axes we're weak on, that "nobody has even tried" would be
dishonest:

- **`wsland`** (deep dive, §3) is the one project with almost the exact same
  thesis — swap WSLg's Weston for a real wlroots-based compositor, keep
  RAIL/RemoteApp integration — and it *did* have six and a half months of
  real, buildable C source (confirmed via git history and a preserved fork)
  before the author closed distribution down to a VHD-only release today.
  Its GPU story is architecturally plausible (it reuses the same
  `gfxredir`/RDP-graphics-redirection channel WSLg's own Weston uses,
  rather than reinventing dmabuf/d3d12 on the Linux side) — a materially
  different, and less impressive if true, claim than "no GPU accel," and
  one we can't fully verify without running it. It ships genuine features
  we don't: a working RDP clipboard channel, and INI-configurable window
  borders/keybindings/scaling — all shipped, not deferred.
- **`techneut92/wsl-gnome-rdp-installer`** (§4.6) is the closest thing to a
  finished product in this entire survey on setup polish: one script,
  interactive component picker, self-update shim, idempotent re-runs,
  automatic multi-distro UID-collision handling, and a genuinely
  hardware-accelerated GNOME compositor (`GALLIUM_DRIVER=d3d12`, GL 4.6
  verified) — while being honest in its own docs about exactly which piece
  (RDP video *encode*) stays CPU-bound and why. It's also, not coincidentally,
  implementing almost exactly the architecture our own roadmap already
  commits to for the Mutter/GNOME adapter (headless native backend +
  `gnome-remote-desktop`, bypassing WSLg's Weston). If we ship that adapter
  slower or worse than this, we lose that specific race to a project that
  already exists today.
- **`phil-gg/configure-wsl2` ("Plow")** is the only other project besides us
  pursuing real GPU acceleration on purpose rather than falling back to it —
  354 commits of sustained effort — but it's double-nested (Weston-in-Weston-in-WSLg)
  and hardware-pinned to one laptop GPU.

Where we clearly lead: fullscreen-over-taskbar (a real compositor owning
the RDP session directly, not nested), a rig-verified, numbers-backed
GPU-accel claim (2.05x measured speedup) rather than an assumed or
undocumented one, and full public source with 21 committed compositor
patches anyone can read today. Where we tie or lose: wsland ships a working
clipboard bridge today; we've explicitly deferred ours. wsland and
`wslg_title_bar_beautify` both ship configurable window chrome (border
color/radius, keybindings via INI); we don't expose anything like that yet.
techneut92's installer is more polished as an *installer experience* than
ours currently is — interactive, self-updating, idempotent — even though
our underlying compositor work is deeper. And on GPU acceleration
specifically, wsland's approach (reuse WSLg's own RDP-GPU-redirection
channel) is arguably *more* conservative and *more* likely to "just work"
across hardware than our d3d12-Mesa-on-vgem approach, precisely because it
doesn't try to do anything WSLg doesn't already do — the tradeoff is that
theirs can't plausibly outperform stock WSLg the way ours measurably does.

**Positioning refinement**: the discovery sweep's suggested shift — from
"nobody had the idea" to "nobody has a working, inspectable implementation"
— holds, but wsland complicates even that. It's not that nobody has an
inspectable implementation: for six months, wsland *was* one, and its
source is still recoverable today by anyone who knows to look at its git
history or its fork. The sharper, defensible claim is in §6.

## 2. Grading table

Scale: ✅ yes/strong · 🟡 partial/caveated · ❌ no/unattempted · ❓ unverifiable
(closed source or untested).

| Project | Runs at all | Fullscreen over taskbar | GPU accel | Super/mod key | Clipboard (bidir/images) | Audio | Survives reboots/updates | Setup complexity | Source + license | Maintenance | Who it's for |
|---|---|---|---|---|---|---|---|---|---|---|---|
| **wsl-desktop (us)** | ✅ rig-verified 15/16 checks, real WSLg pass pending | ✅ real compositor, no nesting | ✅ measured 2.05x, GPU-verified on rig; real-WSLg pass pending | 🟡 PowerToys-based router shipped, not yet default-on | ❌ deferred by design | 🟡 not yet built (v0.1 scope) | 🟡 restart-survival tested on rig only | 🟡 multi-step (documented, not one-command) | ✅ full source, 21 committed patches, MIT | ✅ active | Tiling-WM Linux power users wanting control |
| **wsland** | 🟡 1 confirmed external user, else unverified | ✅ (own RDP session, RAIL) | ❓ plausible via gfxredir reuse, unbenchmarked | 🟡 Alt-based bindings (INI-configurable), not Super | ✅ RDP clipboard channel implemented in source | ❓ unknown, not found in source read | ❓ untested | ✅ VHD swap, ~5 steps, no compile | ❓ closed *today*; was open Jan–Jul 2026, recoverable via git history/fork; no license file | 🟡 solo, bursty (today's push after 3-week gap) | Author's own daily use; now: closed-VHD end users |
| **techneut92/wsl-gnome-rdp-installer** | ✅ tested Fedora 44 + Ubuntu 26.04 | ✅ headless+RDP, real desktop, multi-monitor | ✅ `GALLIUM_DRIVER=d3d12`, GL 4.6 verified (Intel iGPU auto-falls-back) | ❌ not addressed (GNOME/mstsc session, not compositor-level) | ❓ not documented in README | ❌ not covered | ✅ handles multi-distro UID collision, systemd 259 bug, kernel-bump re-fetch | ✅ one script, interactive, idempotent, self-update shim | ✅ full source, MIT, Shell | ✅ active (pushed 2026-08-03) | GNOME users wanting a real, accelerated headless desktop over RDP |
| **phil-gg/configure-wsl2 ("Plow")** | ✅ | 🟡 nested (2nd Weston inside WSLg's) | ✅ deliberate Mesa d3d12+dxgkrnl, hardware-pinned | ❌ not documented | ❌ not documented | ❓ unknown | 🟡 unclear | 🟡 moderate, hardware-specific tuning | ✅ full source, 354 commits | ✅ active | KDE users on the exact tested hardware (RTX 4050 laptop) |
| **jordankoehn/sway-wsl2** | ✅ | ❌ nested window | ❌ unaddressed, crashes suggest unaccelerated | 🟡 PowerToys remap, incomplete (Win+D etc. fail) | 🟡 bidirectional text (mid-2025 update), no images | ❓ unknown | 🟡 crashes on sleep/network-change/taskbar-autohide | ✅ simple config+scripts | ✅ full source, MIT-style | 🟡 low-activity (5 commits) | Sway users wanting the lightest-weight nested option |
| **tdcosta100 XWayland-as-Xorg** | ✅ widest DE coverage (7 DEs) | ❌ nested/windowed | 🟡 Mesa downgrade + d3d12 "helps but causes instability"; software fallback recommended | ❌ not addressed | 🟡 bidirectional within nested desktop; Win↔WSL explicitly unsolved | 🟡 fragile PulseAudio symlink workaround | ❌ re-breaks every Ubuntu/WSLg point release | 🟡 moderate-advanced (~1GB installs, systemd units, GDM edits) | ✅ pure userspace script, no license stated | ✅ actively fielding comments through today | Anyone wanting *a* full DE now, tolerant of breakage |
| **GWSL/VcXsrv/X410 lineage** (4+ independent guides) | ✅ | ❌ nested single-window | ❌ software-only (GWSL has no GPU path; VcXsrv/X410 need explicit native-GL flags not used in surveyed guides) | ❌ not addressed | 🟡 whatever the X server provides, no Windows-specific bridge | 🟡 PulseAudio failures reported repeatedly | ❌ breaks on resolv.conf regen, DNS changes | 🟡 external Windows install + manual chown/env dance | 🟡 GWSL source open (1,199★), VcXsrv/X410 mixed (X410 commercial) | 🟡 mixed (GWSL last push 2024-07) | Users on WSL1-era tutorials / pre-WSLg muscle memory |
| **SamuelH98/Orange** | ✅ nested, tested WSLg compat mode | ❌ nested | ❌ `WLR_RENDERER=pixman` (software); Vulkan path explicitly fails, no DRM FD | ❓ unknown | ❓ unknown | ❓ unknown | ❓ untested | 🟡 requires building a full wlroots-0.20 compositor | ✅ full source | 🟡 low activity, 0★ | wlroots hobbyists wanting a macOS-style desktop, WSLg incidental |
| **martin5211/wdroid** | ✅ narrow scope (one Waydroid window) | N/A (single-app, not a desktop) | 🟡 documents correct `GALLIUM_DRIVER`/adapter env vars; scope is one Android window, not a desktop | ❌ N/A | ✅ 3-way bridge (Windows↔WSLg↔nested compositor) via `wlr-data-control` | ❓ unknown | ❓ unknown | 🟡 real Smithay compositor build | ✅ full source | ✅ active (pushed today) | Waydroid-on-WSL users specifically, not general desktop |
| **hertz-ai/HARTOS** | 🟡 test harness only, not a desktop product | N/A | ❌ `LIBGL_ALWAYS_SOFTWARE=1` workaround after nested-EGL crash | N/A | N/A | N/A | N/A | N/A (dev harness, not an install path) | ✅ full source | ✅ active | Not a competitor — WSLg is a CI/test target for an unrelated AI-OS compositor |
| **wslg_title_bar_beautify** (same author as wsland) | ✅ patches stock WSLg Weston | N/A (theming only, inherits WSLg's own windowing) | N/A (doesn't touch rendering) | N/A | N/A | N/A | ❓ unknown | 🟡 VHD swap, private-system-distro process | ❌ no source in repo, binary releases only | 🟡 last push 2026-04-25 | Users who just want WSLg's existing windows to look native |

**Adjacent, not competitors** (graded one line each per the brief):
NixOS-WSL and ArchWSL solve rootfs/distro packaging, not display — zero
GUI/desktop content in either README; **distrod** solves systemd-as-PID-1,
explicitly documented as compatible with WSLg's *existing* app-remoting,
never combined with a replacement compositor by anyone found. All three are
**potential distribution/packaging allies** (a wsl-desktop rootfs could
ship *on* NixOS-WSL or ArchWSL's launcher pattern), not rivals for the
compositor-replacement thesis itself.

## 3. Deep dive: wsland — the primary target

**What it is.** A from-scratch Wayland compositor, `qq1038765585/wsland`,
built on wlroots (0.19.3, later 0.20+) with a FreeRDP2 server backend
implementing the RAIL (RemoteApp), RDPGFX, GFXREDIR, DRDYNVC, RDP-clipboard,
and Microsoft's own `rdpapplist` virtual channels — i.e., a genuine
reimplementation of WSLg's Weston+FreeRDP+RAIL stack on a different
compositor toolkit, not a wrapper or nested layer on top of WSLg. Full
technical detail, source excerpts, and provenance in
`docs/research/archive/competitors/wsland-deep-dive.md`; the headline facts:

**Architecture, in words.** Windows RDP client (the same `mstsc`-family
client WSLg drives) connects over RDP to wsland's own FreeRDP *server*
running as the WSL distro's PID-1-adjacent process. wsland's wlroots-based
compositor owns the Wayland/XWayland session directly — there is no nested
Weston, no intermediate compositor — and pushes frames to the RDP client
via the `gfxredir`/`rdpgfx` channels, the same graphics-redirection
mechanism WSLg's stock Weston-RDP backend uses to reach the host GPU. RAIL
messages (window activate, move, sysparam, snap-arrange, IME/langbar) are
handled server-side to integrate individual app windows into the Windows
desktop, exactly like WSLg's RemoteApp mode. Distribution is a **replacement
custom system distro VHD** (WSL's "Developer → Custom system distro"
setting), not a patch applied to Microsoft's own system-distro image.

**Verified achievements vs. claims.**
- *Verified (read the actual source):* real wlroots-0.20 compositor;
  genuine FreeRDP RAIL/gfxredir/clipboard channel implementations, not
  stubs (confirmed by reading `rail.c`, `gfxredir.c`, `output.c` in full);
  one external user (issue #1) confirms it runs and produces a usable
  session on their machine, QWERTZ-keyboard concerns aside.
- *Claimed, not independently verified by this survey:* "satisfies my
  personal daily usage requirements" (README); any performance/GPU-accel
  number (none published — contrast with our own measured 2.05x); stability
  under real workloads (no crash reports beyond the one closed issue, but
  also nearly no user base to generate them).
- *Structurally unverifiable:* whether the gfxredir-channel GPU path is
  actually accelerated in practice (architecturally plausible since it's
  the same channel WSLg itself uses, but never benchmarked by this survey
  or, as far as public evidence shows, by the author).

**Weaknesses.**
1. **Distribution now actively regresses discoverability.** As of today
   (2026-08-11), the repo ships zero source in its working tree and a
   384MB binary VHD instead — a strictly worse position for third-party
   trust/review than the 20 commits of real C source that existed from
   January through July. This is a self-inflicted wound worth naming
   plainly: for six-plus months this was better prior art than DISCOVERED.md
   characterized it as, and it just made itself worse days before this
   analysis, not because the code stopped working.
2. **No license file anywhere** (origin or fork) — legally ambiguous reuse
   status, unlike every other competitor graded above except X410 (commercial,
   deliberately closed) and GWSL (has its own license).
3. **Essentially zero real-world validation.** 2 stars, 1 external issue,
   1 external contributor (via the fork, not upstream). Contrast with
   jordankoehn/sway-wsl2's 60 stars or techneut92's active issue-driven
   iteration.
4. **No Super/mod key story** — bindings are Alt-based by design (dodging
   Windows' Super interception the same way iamcheyan/TWM does), not solved.
5. **Zero external coverage in any language** — confirmed via English and
   Chinese web search plus one Apify RAG sweep explicitly excluding GitHub;
   nothing on Zhihu, CSDN, V2EX, Juejin, Reddit, or any blog. This project
   is currently invisible outside its own GitHub page.

**What to learn or steal.**
- **The `rdpapplist`/RAIL/gfxredir channel implementation pattern is worth
  studying directly**, even though our own architecture (real DRM-backed
  rendering presented via `wl_shm`) is a different and, per our measured
  numbers, faster approach — wsland's source is a second, independent,
  from-scratch reading of the same Microsoft protocols our own patches
  work around, and cross-checking our RAIL-adjacent assumptions against
  a different implementation is cheap due diligence now that the source
  is identifiable (via the fork or git history) even though the origin
  repo no longer surfaces it directly.
- **INI-configurable window chrome and keybindings, shipped, not deferred**
  (border width/radius/color, Alt+key window actions) — a concretely
  smaller, shippable version of configurability we could offer sooner
  than a full clipboard bridge.
- **A working RDP clipboard channel exists in wsland's source today.** We
  have deliberately deferred ours pending the convenience-vs-freedom
  question — that's a considered decision, not an oversight, but it's
  worth knowing a direct competitor doesn't share our hesitation here.

**Threat assessment: not currently a threat, worth continued watching.**
Two-star, single-maintainer, no license, closed distribution as of today,
zero external validation beyond one issue, zero press coverage in any
language. It is not competing with us for users right now. It *is* the
single most conceptually aligned independent project found anywhere in
this research — same instinct (swap Weston for a real compositor, keep
RDP/RAIL), reached independently, six months before we'd have found it if
we hadn't looked. If the author reopens source and the "reuse
Hyprland/niri" future-direction note in the README ever materializes, that
changes the calculus; nothing in evidence today suggests it's imminent
(three-week silences between commits, "development progress may be slow"
in the author's own words).

## 4. Other competitor deep dives (shorter, per the brief)

### 4.1 `phil-gg/configure-wsl2` ("Plow")

KDE Plasma nested inside a second Weston instance, itself nested inside
WSLg's Weston — `{wslg > weston > kde-plasma}`. The only other project
besides us pursuing genuine GPU acceleration by design (Mesa d3d12 +
dxgkrnl) rather than falling back to it under duress. 354 commits, actively
maintained, but hardware-pinned to one tested device (Surface Laptop Studio
2, RTX 4050), no clipboard integration documented, cursor ghosting, missing
window-manager buttons on the nested Weston window. **Learn/steal:** their
sustained GPU-tuning iteration count (354 commits) is a useful reality
check on how much hardware-specific tuning a "just works" GPU story
actually costs — worth budgeting for as we generalize past our own rig.
**Threat: low** — different compositor family (KDE), different mechanism
(nested-in-nested), and self-admittedly hardware-pinned.

### 4.2 `jordankoehn/sway-wsl2`

Already the README's own named prior art and this project's direct wlroots-family
predecessor. Nested (nested window, not fullscreen-over-taskbar), no GPU
story addressed, incomplete Super-key remap (Win+D and others don't remap
even with the PowerToys workaround), low commit velocity (5 commits) but a
real mid-2025 clipboard improvement. **Learn/steal:** nothing new beyond
what the README already credits it for — it remains the right prior-art
citation for the wlroots adapter's three concrete deltas (fullscreen,
GPU accel, full Super capture). **Threat: low, but the closest legitimate
"why are you better than the thing already on GitHub with 60 stars"
question we'll get** — worth having the fullscreen/GPU/Super answer ready
by name, which the README already does.

### 4.3 `tdcosta100`'s XWayland-as-Xorg wrapper family

Still the survey's single most mature artifact by breadth (7 desktop
environments, zero external Windows software, actively fielding comments
today against fresh Ubuntu 26.04/WSLg 1.0.73.2+ breakage). Never solves GPU
acceleration (Mesa downgrade + unstable d3d12, software fallback
recommended) or Windows clipboard (explicitly unsolved by the author).
**Learn/steal:** the "no external Windows-side software required" design
constraint is worth holding onto explicitly in our own docs as a stated
non-goal-we-share, since it's the one thing this lineage and ours agree on
against the GWSL/VcXsrv/X410 lineage. **Threat: low as a direct
competitor** (X11, not Wayland-compositor-level; explicitly forgoes GPU
accel) but **high as a "what people actually find first"** — its breadth
and current-today activity make it the most likely thing a WSL user
searching for "full desktop on WSL" finds before finding us.

### 4.4 The external-Windows-X-server lineage (GWSL / VcXsrv / X410)

Already graded D across every entry in the prior-art survey; nothing in
this pass changes that. Structurally incapable of real GPU acceleration in
every surveyed configuration (GWSL has no GPU path in its own codebase;
VcXsrv/X410 have one but it's unused in every guide found). **Threat:
none** — different transport family entirely, and the survey's own
"GPU Accelerated" title-doesn't-hold-up finding (GWSL/XFCE guide) is a
standing example of exactly the kind of unearned claim our own
rig-verified numbers are built to avoid making.

### 4.5 `SamuelH98/Orange`, `martin5211/wdroid`, `hertz-ai/HARTOS`

All three are real, running wlroots/Smithay code touching WSLg, all three
fall back to software rendering or are out of scope for GPU accel entirely,
and all three are narrower in ambition than a full desktop (a themed
compositor, a single embedded Android window, a CI test target
respectively). **Threat: none to low** — useful as engineering reference
points (Orange's precise Vulkan-fails-without-DRM-FD error message,
wdroid's three-way clipboard bridge and GALLIUM_DRIVER env-var handling
worth cross-checking against our own), not as competing products.

### 4.6 `techneut92/wsl-gnome-rdp-installer`

**The most credible "beats us on X" case in this whole survey, and worth
taking seriously precisely because it's not trying to be a general
compositor competitor — it's already building the specific thing our own
roadmap commits to for the Mutter/GNOME adapter** (headless native backend
+ `gnome-remote-desktop` over RDP, bypassing WSLg's Weston, per
`docs/roadmap.md`'s own wording). Genuinely hardware-accelerated
(`GALLIUM_DRIVER=d3d12`, GL 4.6 verified against real hardware, with an
honest documented Intel-iGPU fallback and a clear-eyed explanation of
exactly which piece stays software — RDP video *encode*, not compositing).
Setup is the best-engineered in this entire survey: single script,
interactive component checklist, self-update shim
(`wsl-rdp-gnome-renew`), idempotent re-runs, automatic multi-distro
UID-collision detection and fix, systemd-259 cgroup bug workaround, a
companion CI-built kernel-module repo (`wsl-renderd-modules`) that
auto-refreshes when Microsoft bumps the WSL kernel. **Learn/steal, ranked:**
(1) the self-update shim + idempotent-rerun pattern is directly applicable
to our own launcher and Windows companion scripts; (2) the "component
checklist, defaults sane, everything overridable via env var" installer UX
is a concrete bar our own `install-wsl.md` walkthrough should be measured
against; (3) the companion CI-built kernel-module repo pattern (prebuilt
artifact matched to `uname -r`, falls back to local build) is a clean
answer to "what happens when Microsoft bumps the kernel" that we don't
currently have an equivalent for. **Threat: real, but scoped** — it's a
GNOME-specific, RDP-second-session product, not a fullscreen-over-taskbar
Wayland-native replacement the way ours is; it doesn't compete with our
Hyprland adapter today, but it is a live, better-polished head start on
the exact adapter our own roadmap has queued third.

## 5. What we can do better

Prioritized, drawn directly from the gaps this analysis surfaced:

1. **Installer polish** (from techneut92): self-update shim, idempotent
   re-runs, an interactive component picker with sane env-var overrides,
   and a `verify.sh`-style post-install sanity check with PASS/FAIL output.
   Our `docs/install-wsl.md` walkthrough is currently a linear multi-step
   doc; none of these patterns exist yet.
2. **A minimal, shippable slice of window-chrome configurability** (from
   wsland): border color/width/radius and a small keybinding table via a
   simple config file is a much smaller lift than the full clipboard
   bridge we've deferred, and it's a real, requested feature (wsland's own
   one external issue asked for exactly this).
3. **A companion "what happens when Microsoft bumps the kernel" story**
   (from techneut92's `wsl-renderd-modules`): our vgem/d3d12 dependency is
   exactly the kind of thing a WSL kernel bump can silently break; a
   CI-built, `uname -r`-matched artifact with local-build fallback is a
   proven pattern we don't currently have an equivalent for.
4. **Publish our own head-to-head GPU numbers against a stock/software
   baseline more prominently** (from the absence of this everywhere else):
   we're the only project in this entire survey with a measured,
   rig-verified GPU speedup number (2.05x). Nobody else — not wsland, not
   Plow, not techneut92's d3d12 GNOME path — publishes a number like this.
   That's a real, current differentiator worth leading with, not burying
   in `docs/verification.md`.
5. **Consider an explicit "why not RDP-second-session" doc section**: both
   wsland and techneut92's installer route through a second RDP hop
   (wsland's own FreeRDP server; techneut92's `gnome-remote-desktop`) rather
   than our approach of presenting directly into WSLg's existing RDP
   session via `wl_shm`. That's a real architectural fork in this space
   worth naming and defending explicitly, since two independent competitors
   made the opposite choice.

## 6. Positioning statement

The discovery sweep's suggested reframe — "nobody else has a working,
inspectable implementation" — needs one more turn of the screw after this
pass, because wsland *did* have a working, inspectable implementation for
six-plus months, and still has one if you know to look at its git history
or its fork. The defensible claim isn't about inspectability in the
abstract; it's about what's true *today, in the open, with evidence
attached*:

> **Nobody else is shipping a full, fullscreen-over-taskbar, real-compositor
> WSL desktop with committed, publicly reviewable source and a measured
> GPU-acceleration number.** The one project that shared this project's
> exact instinct (wsland) shipped real source for six months and closed it
> back to a binary VHD the same week this analysis was written; the
> best-engineered competing installer (techneut92's) is GNOME-only and
> RDP-second-session, not a native compositor replacement; the most
> GPU-serious competitor (Plow) is double-nested and hardware-pinned. This
> project is the only one in the field, as of today, that is simultaneously
> (a) a real compositor owning the session directly, no nesting, (b) fully
> open with every patch committed, and (c) backed by a reproducible,
> numbers-attached GPU-acceleration claim rather than an assumed or
> unpublished one.

## Sources

New archive for this pass: `docs/research/archive/competitors/wsland-deep-dive.md`
(full README, commit history, source excerpts, issue thread, sibling-repo
and upstream-discussion cross-references, negative-finding search receipts).
Everyone else graded from already-archived material:
`docs/research/archive/github/techneut92-wsl-gnome-rdp-installer-README.md`,
`docs/research/archive/github/phil-gg-configure-wsl2-README.md`,
`docs/research/archive/github/jordankoehn-sway-wsl2-README.md` (+ issues
1–3), `docs/research/archive/github/tdcosta100-*.md` (4 files),
`docs/research/archive/reddit/bashonubuntuonwindows-1ak67qg-xfce-gwsl-gpu-guide.md`,
plus `docs/research/archive/DISCOVERED.md` §1 for Orange/wdroid/HARTOS and
the NixOS-WSL/ArchWSL/distrod adjacent-ecosystem entries.
