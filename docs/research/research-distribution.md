# Research: distribution pipeline (COPR/AUR/winget → rootfs endgame)

Status: research only, no repo changes made. Written for the roadmap step after
v0.1's golden-device pass: `GitHub → COPR + AUR → winget → prebuilt WSL rootfs
(.wsl, wsl --install --from-file)` (`docs/roadmap.md`).

Every claim below is either sourced (linked) or explicitly marked as this
document's own reasoning/recommendation. Where a repo file already answers
part of a question (traps.md, the launcher, the parity rig), that's cited by
path instead of re-derived.

---

## 1. The `.wsl` format, precisely

**Source of truth:** [Build a Custom Linux Distro for WSL](https://learn.microsoft.com/en-us/windows/wsl/build-custom-distro) (Microsoft Learn / `MicrosoftDocs/WSL`), cross-checked against a real third-party example ([`srl-labs/wsl-containerlab`](https://github.com/srl-labs/wsl-containerlab/blob/main/wsl-distribution.conf)) and a community deep-dive ([`dwalleck/cachyos-wsl` research notes](https://github.com/dwalleck/cachyos-wsl/blob/main/docs/wsl-distribution-conf-research.md)).

**Minimum version:** WSL **2.4.4+** supports `.wsl`/`--from-file` and the
`wsl-distribution.conf` mechanism. Older WSL needs the legacy Appx-packaging
route instead — worth a version check in install docs since Windows 10
21H2-with-manual-WSLg users (the machine class `docs/install-wsl.md` already
targets) may be on an older WSL build.

**Tar layout:** the `.wsl` file is a renamed tar (gzip recommended,
`--best`). The tar root must *be* the filesystem root, not a wrapping
directory — `tar --numeric-owner --absolute-names -c * | gzip --best >
install.tar.gz`. This is exactly what `podman export` / `dnf --installroot`
naturally produce (see §2), so no repacking step is needed beyond the rename.

**`/etc/wsl-distribution.conf` schema** (INI, root:root, `0644`):

```ini
[oobe]
command = /etc/oobe.sh   # executable, 0755; non-zero exit blocks shell access
defaultUid = 1000        # should match the uid oobe.command actually creates
defaultName = my-distro  # required for double-click .wsl install (not just CLI)

[shortcut]
enabled = true            # default true
icon = /usr/lib/wsl/my-icon.ico   # rootfs-absolute path, .ico, ≤10MB

[windowsterminal]
enabled = true             # default true
profileTemplate = /usr/lib/wsl/terminal-profile.json  # omit name/commandLine, WSL fills those
```

`/usr/lib/wsl/` is the de facto convention for these assets (not enforced,
just what every real example uses). One documented inconsistency: Microsoft's
own docs show both `profileTemplate` and `ProfileTemplate` in different
places — the schema notes lowercase as canonical; test both if it doesn't
take effect the first way.

**What `oobe.command` can and can't do:** it's a plain script run attached to
the user's first interactive shell — full network access (it's ordinary WSL
userspace), full ability to prompt interactively (read from the TTY), and
full ability to write anywhere the invoking user can, including `/mnt/c/...`
and shelling out to `powershell.exe` (nothing WSL-specific blocks a WSL
process from reaching the Windows side — that's a `wslpath`/`powershell.exe`
call away, same mechanism `integration/windows/winmode.ps1` already uses from
the launcher). Its own official use case is narrower — the sample script
Microsoft ships just prompts for a username and runs `adduser`. See §6 for
why this project should not stretch it further than that, even though the
capability exists.

**Distribution channels**, per the docs: (a) direct file (`--from-file` or
double-click, what we want first), (b) the public
`wsl --install <name>` registry — requires a PR to `MicrosoftDocs/WSL`'s (or
actually `microsoft/WSL`'s) `DistributionInfo.json` with a name, friendly
name, and a SHA-256-pinned download URL per architecture, (c) enterprise
override via `HKLM\...\Lxss\DistributionListUrl[Append]` registry keys
pointing at a private manifest (also supports `file://`, useful for internal
testing before ever going public). None of these are needed for v0.1 of the
distribution pipeline; (a) is the whole ask.

**Prior art:** `srl-labs/wsl-containerlab` (networking lab distro) and
`nix-community/NixOS-WSL` are both real, maintained `.wsl`-shipping projects.
NixOS-WSL is the closer precedent architecturally: it builds a rootfs tarball
via its own build tool (`nix build .../config.system.build.tarball`) and
publishes it as a GitHub Release artifact users import directly — same shape
this project's endgame wants, just with `dnf`/COPR standing in for `nix`. See
[NixOS-WSL building docs](https://nix-community.github.io/NixOS-WSL/building.html) and its [releases](https://github.com/nix-community/NixOS-WSL/releases).

---

## 2. Rootfs build tooling

Compared: `dnf --installroot`, `mkosi`, `kiwi`, Containerfile → `podman
build`/`export`.

| Approach | CI fit | Reproducibility | Size control | Notes |
|---|---|---|---|---|
| `dnf --installroot` | Good — any host with `dnf`/`dnf5` | Medium (needs explicit `--releasever`, repo pins) | Manual (`--setopt=install_weak_deps=False`, `tsflags=nodocs`) | Most "standard," closest to what `docs/install-wsl.md` already teaches users |
| Containerfile → `podman build`/`export` | **Best** — `podman`/`buildah` are **preinstalled on GitHub-hosted Ubuntu runners** ([confirmed](https://oneuptime.com/blog/post/2026-03-18-use-podman-github-actions/view), [runner-images repo](https://github.com/actions/runner-images)) | High (pinned base image digest + Containerfile in git) | Good by default — Fedora's own container base images already exclude weak-deps/docs | `podman export` naturally satisfies `.wsl`'s "tar root = fs root" requirement |
| `mkosi` | Good, has a GH Action (`setup-mkosi`), used by systemd upstream | High (declarative `mkosi.conf`) | Good, purpose-built | **No established WSL-tar recipe** — an open ["how do I make a WSL rootfs.tar with mkosi" issue](https://github.com/systemd/mkosi/issues/349) on `systemd/mkosi` is still unresolved; would be pioneering, not reusing |
| `kiwi` (SUSE) | Weaker — heavier XML config, oriented to SLES/openSUSE image pipelines | High | Good | No Fedora/WSL precedent found; likely more tooling weight than this project needs |

**Recommendation: Containerfile → `podman build` → `podman export`.**
Reasoning: it needs zero extra CI setup (podman ships on the runner already),
the Containerfile is a natural place to `RUN dnf copr enable <us>/wsl-desktop
&& dnf install -y hyprland-wsl aquamarine-wsl wsl-desktop-integration ...`
against a pinned Fedora base image digest, and `podman export <ctr> |
gzip --best > wsl-desktop.wsl` is a one-liner that already produces the
correct tar shape. `dnf --installroot` is the right fallback if podman is
ever unavailable in some future build environment — it's barely more code,
just needs `--releasever` set explicitly since `$releasever` isn't populated
before the target root exists ([dnf5 installroot docs](https://dnf5.readthedocs.io/en/stable/misc/installroot.7.html)). `mkosi` is worth
revisiting only if the project later wants systemd-managed services inside
the distro (see below) — right now it'd mean solving a problem ("WSL tar
output from mkosi") nobody's published a working recipe for yet.

**systemd inside the distro:** WSL2 *can* run systemd as PID 1 via
`[boot] systemd=true` in `/etc/wsl.conf` (supported since WSL ~0.67.6), but
this project's whole model is "nothing resident without an explicit act" —
the launcher is user-invoked, not a systemd unit, and `docs/install-wsl.md`
never asks for `sudo systemctl enable` anything. **Recommend the rootfs ships
with systemd off by default**, matching current source-build behavior
exactly; revisit only if a future opt-in (e.g. an optional autostart-via-
systemd-user-service path) gets decided in `docs/discussions/convenience-vs-freedom.md`.

**Size target (<1.5GB compressed):** no measured number exists yet (nothing
built), but the shape is favorable — Fedora's own container base image is
~180MB, the Hyprland stack RPMs (aquamarine/Hyprland + the 7 small
hypr-libraries + Lua) are modest, and the runtime app list in
`docs/upstream-versions.md` (waybar, wofi, kitty, grim, slurp, wl-clipboard,
xclip, Xwayland) is the only place real weight could sneak in via
transitive deps — `--setopt=install_weak_deps=False` and `tsflags=nodocs`
matter most there. This is a number to *measure* once a first rootfs build
exists, not one to promise blind; flagging as an open verification item for
whoever picks up the rootfs task.

---

## 3. COPR mechanics — THE conflict-strategy decision

**Recommendation: parallel-installable, vendored/RPATH-isolated — never
`Conflicts:`/`Obsoletes:` Fedora's own `hyprland`/`aquamarine`.**

### Why

This project's own README design stance is explicit: *"every component is
independently installable and removable — skipping one degrades nothing
else."* A packaging strategy that replaces or conflicts with Fedora's stock
`hyprland` package (which a user might have installed for entirely unrelated
reasons, or might want to compare against) directly violates that stance —
and it isn't necessary, because there's real, working precedent for the
alternative.

### The precedent: `ashbuk/Hyprland-Fedora`

Found via COPR search — a maintained, actively-updated Hyprland COPR
([`AshBuk/Hyprland-Fedora`](https://github.com/AshBuk/Hyprland-Fedora), also
covered on [Hacker News](https://news.ycombinator.com/item?id=46374775) and
[DEV.to](https://dev.to/ashbuk/hyprland-0522-for-fedora-clean-copr-build-24hm)) — builds Hyprland's whole dependency
stack (`libaquamarine`, `libhyprlang`, `libhyprutils`, `libhyprcursor`,
`libhyprgraphics`, `libhyprwire`, `hyprwayland-scanner`,
`hyprland-protocols`, plus vendored `udis86`/`glaze`) into a **private
prefix**, `/usr/libexec/hyprland/vendor/`, with **RPATH set at CMake
build time** (explicitly not `patchelf`, which the maintainer calls out as
ELF-corruption-risky). Their own claimed result: *"Zero ABI conflicts — no
version collisions with system or other COPR packages"* and a *"clean `dnf
repoquery --duplicates`."* This is a direct, working answer to exactly the
question asked — and it's the *opposite* of the older `solopasha/hyprland`
COPR, which (per Fedora Discussion threads and a few personal blog posts
found in search — [burkert.me](https://blog.burkert.me/posts/fedora_43_hyprland/), [verona.se](https://www.verona.se/post/hyprland-after-f44-upgrade/)) has had recurring Qt6-private-API
breakage and maintenance lag, likely *because* of tighter coupling to
system libraries. I could not pull `solopasha`'s actual spec file (COPR's
web UI sits behind Anubis bot-protection, blocking `WebFetch`) to confirm
its exact `Conflicts:`/`Obsoletes:` lines — flagging that gap rather than
guessing — but the vendored-RPATH pattern from AshBuk is independently
well-documented and is what I'm recommending regardless of what solopasha
does.

### How this maps onto wsl-desktop specifically

Two extra reasons this fits *this* project even better than it fits a
plain "newer Hyprland for Fedora" COPR:

1. **It isn't just a version bump — it's a different binary.** This
   project's Hyprland/aquamarine carry 21 committed patches
   (`adapters/hyprland/patches/`) that change fundamental behavior (wl_shm
   presentation instead of dmabuf, vgem+d3d12 renderer pairing). Shipping it
   as a `Conflicts: hyprland` "upgrade" would be actively misleading — this
   isn't a superset of stock Hyprland, it's a WSLg-specific fork-by-patch
   that would behave *worse* than stock Hyprland on bare-metal Linux. It
   should never be positioned as something dnf would prefer over the
   distro package.
2. **`docs/traps.md` #1 replays at the packaging layer.** Hyprland's own
   `ninja install` writes a lowercase `hyprland -> Hyprland` symlink next to
   the real binary — this project's own install docs dedicate a whole trap
   entry to never letting anything overwrite that target. Fedora's stock
   `hyprland` RPM almost certainly installs the same symlink at
   `/usr/bin/hyprland`. **A packaged `hyprland-wsl` RPM must not install
   anything at `/usr/bin/hyprland` or `/usr/bin/Hyprland`** — not just to
   avoid a dnf file conflict, but because it's the exact same silent-binary-
   replacement hazard this project already burned time discovering once.

### Concrete recommendation

- **Packages:** `aquamarine-wsl`, `hyprland-wsl` (Requires:
  `aquamarine-wsl` built at matching pin), `wsl-desktop-integration`
  (noarch — launcher, keymap, config snippet, recipes). Split, not bundled,
  so "independently installable" holds at the package-manager level too.
- **Prefix:** `/usr/libexec/wsl-desktop/` for all 9 pinned libraries +
  aquamarine + Hyprland + Lua (mirrors this project's own `build/prefix`
  convention, just system-rooted). RPATH set via CMake at build time, same
  as AshBuk's approach.
- **Exposed binary:** a distinctly-named entry point —
  `/usr/bin/hyprland-wsl` (or similar), wired to
  `/usr/libexec/wsl-desktop/bin/Hyprland` — never `/usr/bin/hyprland` or
  `/usr/bin/Hyprland`.
- **No `Provides:`, `Conflicts:`, or `Obsoletes:` naming Fedora's own
  `hyprland`/`aquamarine` at all.** Per ArchWiki's own conflict guidance
  (§4 below) — don't even use `Provides:` for the overlap; these are
  deliberately unrelated packages from dnf's perspective, coexistence is
  the point.
- **`%prep`/sources — a build-model gap to flag:** `mock` (COPR's build
  sandbox) has **no network access during `%build`**. `fetch-sources.sh`'s
  live `git clone` of the 9 pinned repos can't run inside a COPR build as-
  is; the spec needs `SourceN:` entries pointing at pinned release
  tarballs (`https://github.com/hyprwm/aquamarine/archive/refs/tags/v0.14.0.tar.gz`,
  one per `docs/upstream-versions.md` row) plus the committed patch files
  as further `SourceN:` entries, applied via `%autopatch`/`%patch -P N -p1`
  in `%prep`. This is mechanical but non-trivial — effectively translating
  `fetch-sources.sh` + `build-stack.sh`'s ordering into RPM `%build` steps
  once per package.
- **Chroots:** `fedora-42-x86_64` first (matches
  `docs/install-wsl.md`'s `FedoraLinux-42` target), add
  `fedora-rawhide-x86_64` as an early-warning matrix, not a shipping target.

### COPR mechanics reference

Custom-source and SCM (git+spec) build methods, webhook URL shape
(`https://copr.fedorainfracloud.org/webhooks/github/<ID>/<UUID>/`), and
`copr-cli` usage are documented at [docs.copr.fedorainfracloud.org](https://docs.copr.fedorainfracloud.org/user_documentation.html). A working GitHub-Actions-triggers-COPR example exists in
[`pgjdbc`'s PR #2428](https://github.com/pgjdbc/pgjdbc/pull/2428) (praiskup's `copr-cli-action`) and is discussed by the same author at
[pavel.raiskup.cz](https://pavel.raiskup.cz/blog/github-push-actions-and-copr.html) — but note COPR's *native* GitHub webhook (point-and-click in
project settings, no Action needed) covers simple push/tag triggers without
any extra CI code; prefer that first, reach for `copr-cli` in Actions only
if per-branch/per-tag build selection needs logic the webhook can't express.

---

## 4. AUR

**Policy fit:** patched-compositor packages are an entirely normal AUR
category — nothing here runs against AUR policy as long as sources/patches
are declared honestly with checksums. The mechanics
([ArchWiki: Patching packages](https://wiki.archlinux.org/title/Patching_packages)):
patch files go in the `source=()` array (local files committed alongside
the `PKGBUILD`, or a GitHub `.../commit/<sha>.patch` URL), applied inside
`prepare()` via `patch -Np1 <` or `git apply`, each with a matching
`sha256sums=()` entry.

**Conflicts/provides:** same reasoning as §3 — Arch's official repos now
carry `hyprland`/`aquamarine` too, so the same vendored-prefix,
distinctly-named-binary approach applies, and per
[the ArchWiki guidance surfaced in search](https://bbs.archlinux.org/viewtopic.php?id=204851): *"packagers should always ignore the content of
`provides` in deciding whether to declare `conflicts`"* — i.e., don't add a
`Conflicts=` just because functionality overlaps; only declare it if the
packages truly cannot coexist on disk. With a private prefix, ours can
coexist, so no `Conflicts=`, no `Provides=hyprland`.

**Naming and versioning — a specific pitfall to avoid:** search turned up
real, current pain in the `hyprland-git`/`aquamarine-git`/`hyprutils-git`
AUR trio — users hitting version-sync breakage between them because `-git`
packages track upstream HEAD independently and drift out of lockstep (Arch
forum threads: [#309426](https://bbs.archlinux.org/viewtopic.php?id=309426), [#302024](https://bbs.archlinux.org/viewtopic.php?id=302024)). **This project should not use the `-git`
suffix or track HEAD at all** — it already pins exact tags
(`docs/upstream-versions.md`), so `aquamarine-wsl`/`hyprland-wsl` PKGBUILDs
should pin `pkgver` to those same tags and bump only when the pins move,
sidestepping that whole failure mode by construction.

**Maintainer burden:** real but bounded — every `docs/upstream-versions.md`
pin bump needs a matching `pkgver`/`sha256sums` bump and a check that all 21
patches still apply cleanly (patches are the same files committed in
`adapters/hyprland/patches/`, so the practical move is a small script that
copies/symlinks them into the AUR packaging checkout rather than
maintaining two copies by hand — drift between the two patch sets would be
a nasty bug class). Regenerate `.SRCINFO` via `makepkg --printsrcinfo >
.SRCINFO` before every push to the AUR git remote (AUR rejects out-of-sync
`.SRCINFO`).

---

## 5. winget — probably not the right vehicle for v1

`docs/roadmap.md` names winget explicitly for the Windows companion; this
research pushes back on that with a concrete reason, and offers what I'd do
instead.

**What winget actually requires:** manifests declare an `InstallerType`
from a fixed set — `msix, msi, appx, exe, zip, inno, nullsoft, wix, burn,
pwa, portable, font` ([winget-cli manifest schema](https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/package/manifest.md), [winget-pkgs installer.md](https://github.com/microsoft/winget-pkgs/blob/master/doc/manifest/schema/1.12.0/installer.md)). A raw `.ps1`/`.vbs` pair is not one of
these — it would need wrapping in a `zip`/`portable`/`exe` shell at minimum.
Submission to the community repo also requires the installer support a
**silent install mode** ([winget-pkgs discussion #3388](https://github.com/microsoft/winget-pkgs/discussions/3388)) and passes an
automated sandboxed install/uninstall test as part of PR review
([winget-pkgs-submission-test](https://github.com/microsoft/winget-pkgs-submission-test/blob/master/Troubleshoot.md)).

**Why that's a bad trade here:** the actual payload is two small scripts
and, only on explicit user opt-in, one `HKCU` registry value — see
`integration/windows/README.md`'s own inventory table. Wrapping that in a
real installer format purely to satisfy winget's `InstallerType` set is a
lot of new packaging surface (plus likely SmartScreen/code-signing friction
for an unsigned `.exe`/`.msix` from a new publisher) for something that's
currently a two-line `copy` command. It also sits awkwardly against this
project's consent stance: winget's required silent-install path has to be
non-interactive by default, which is *fine* (silent = just copy files, no
autostart — consistent with current behavior) but the manifest review
process adds a slow, external gate for very little payload.

**Recommendation, in order:**

1. **v1: a single self-contained `install-windows-companion.ps1`** in
   `integration/windows/`, run manually by the user (mirrors
   `fetch-sources.sh`/`bootstrap-deps.sh`'s idempotent-script pattern
   already established for the Linux side) — copies `super-router.ps1` +
   `autostart-super-router.vbs` to `%LOCALAPPDATA%\wsl-desktop`, prints the
   manual `reg add` line for autostart rather than running it. No package
   manager relationship, no review process, no signing requirement. This is
   just formalizing `install-wsl.md` step 7's manual `copy` commands into
   one script.
2. **Stretch goal: a Scoop bucket.** Scoop manifests are plain JSON in a
   git repo we fully control (no external review gate), and natively
   support "portable" file-drop packages with `post_install` hooks — a much
   closer shape match than winget's installer-type list. `scoop install
   wsl-desktop-companion` / `scoop update` becomes the update path for
   users who already have scoop. ([Scoop](https://github.com/ScoopInstaller/scoop) vs winget comparison context: [devalice.jaceclub.com](https://devalice.jaceclub.com/windows/scoop-vs-winget).)
3. **winget only if the companion ever becomes a real signed installer**
   (single `.exe`/MSIX with an actual install UI) — worth revisiting post-
   v1 if user demand justifies the code-signing and submission overhead,
   not before.

Recommend the team revisit the roadmap.md line accordingly — the endgame
(prebuilt rootfs) doesn't depend on this choice either way.

---

## 6. OOBE consent flow

Cross-referencing §1's OOBE mechanics against
`docs/discussions/convenience-vs-freedom.md`'s open questions #2 and #3.

**What OOBE is designed for, per Microsoft's own sample:** prompting for a
Linux username and running `adduser`/group-assignment — i.e., strictly
Linux-side WSL account setup. Low-controversy, matches the project's
existing account-creation-free build-from-source flow closely enough to be
a clean addition (currently `docs/install-wsl.md` never creates a non-root
user explicitly; a rootfs image would need to, since there's no `dnf
install` step for the user to have already been sitting at).

**What it's technically *capable* of, beyond that design intent:** per §1,
`oobe.command` is just a bash script with full network access and full
filesystem access including `/mnt/c/...` — so it *could* copy
`super-router.ps1` to `%LOCALAPPDATA%` and *could* shell out to
`powershell.exe` to run `reg add` for the autostart key, entirely
unattended. **This is exactly the boundary
`convenience-vs-freedom.md` question #3 is asking about** ("Should the
launcher ever self-install the Windows companion to /mnt/c, or is that
always an explicit command the user runs?") — the research finding is that
the mechanism doesn't force an answer either way, it just means the
question is real and not foreclosed by any technical limitation. This
document isn't the place to settle it (explicitly out of scope per the
discussion doc's own framing), but two structural points are worth
surfacing for whoever does:

- **OOBE is a poor place for anything touching Windows autostart even if
  the policy question were answered "yes."** `oobe.command`'s own contract
  is exit-code-gated — a non-zero exit blocks all shell access to the new
  distro. A script that shells out to `powershell.exe` mid-OOBE, in an
  environment where nothing has confirmed WSLg/RDP plumbing is even up yet,
  is a bad thing to make shell-access-blocking. Practically, this confirms
  the "needs the launcher's first-run instead" side of the original
  question, independent of the consent-policy answer: cross-boundary
  actions belong in the **already-explicit, already-idempotent** launcher
  first-run path (`integration/launcher/hyprland`) or the standalone
  installer script from §5, not inside the one-shot, blocking OOBE script.
- **Autostart specifically should never be something any automated
  script sets**, OOBE included — this is already this project's stated law
  (`docs/discussions/convenience-vs-freedom.md`'s working proposal: "exactly
  one registry key ever, user-added") and nothing in the rootfs/OOBE
  mechanism changes the reasoning for it.

**What's clearly fine for OOBE regardless of how the open questions
resolve:** Linux-side user creation, and a printed "next step" message
pointing at the companion installer / launcher — informational only, no
action taken on the user's behalf.

---

## 7. Update story

**Rootfs users, Linux side:** once installed, this is an ordinary Fedora
WSL distro with the COPR repo baked into `/etc/yum.repos.d/` at rootfs-build
time — `sudo dnf update` pulls both normal Fedora security updates and
future `wsl-desktop` package builds through the same COPR channel used for
direct package installs (§3). No WSL-specific gotcha for **point** updates.
For **major Fedora version** upgrades (e.g. 42→43), the general community
guidance ([Steve Hindmarch's WSL Fedora-upgrade writeup](https://hindmasj.github.io/wsl/upgrade-fedora.html)) applies unchanged: `dnf system-upgrade` needs
`DNF_SYSTEM_UPGRADE_NO_REBOOT=1` since a WSL instance can't reboot itself
the way bare metal does, and recent Fedora versions want `dnf -E
system-upgrade offline _execute` instead of the older reboot-triggered flow
— worth linking from a future update doc, not something this project needs
to solve itself.

**`wsl --import`/`--from-file` re-registration is not the update
mechanism** — it's the onboarding mechanism. WSL distro names are unique;
re-installing a same-named `.wsl` either fails or collides rather than
merging with an already-registered instance. **Recommendation:** document
this distinction explicitly if/when a "fresh rootfs snapshot" release is
ever offered alongside in-place `dnf` updates — version the distro name per
release (e.g. `WslDesktop-2026.08`) so a fresh-snapshot install can coexist
with an existing instance during a transition, rather than surprising users
who expect `--from-file` to be an upgrade path.

**Windows-side script updates:** follows directly from §5's recommendation
— no winget, so no `winget upgrade` path. The installer script itself
should be idempotent (safe to re-run, overwrites in place) and re-running it
*is* the update mechanism, exactly like the Linux-side
`fetch-sources.sh`/`bootstrap-deps.sh`/`build-stack.sh` pattern already
documented. If the Scoop-bucket stretch goal ships, `scoop update` covers
that channel specifically — low burden, just a version+hash bump on our own
git-hosted bucket manifest per release.

---

## 8. CI

**The headless-Weston question is already answered by this repo's own
tooling — yes, it's CI-viable, no GPU needed.** `tools/parity-rig/rig.sh`
already runs `weston --socket=... --renderer=pixman --backend=headless`
(confirmed by reading the script directly) — pure software rendering, no
`/dev/dri`, no dmabuf, nothing GPU-shaped required. `tools/parity-rig/e2e.sh`
drives a full 16-check battery against it. This is directly runnable inside
a plain `container: fedora:42` GitHub Actions job: `dnf install -y weston
freerdp` (rig.sh's own prereq check names exactly these), then run the
existing scripts unmodified — no new test infrastructure to design, just a
workflow wrapper around what already exists.

**Recommended workflows (three, matching the three CI asks):**

1. **`patch-verify.yml`** — every push/PR. `container: fedora:42` (matches
   `docs/install-wsl.md`'s target exactly, so package names never drift
   from the docs). Steps: install the `dnf` package list from
   `docs/install-wsl.md` §1 + `weston`/`freerdp`, run
   `fetch-sources.sh` → `bootstrap-deps.sh` → `build-stack.sh` →
   `tools/parity-rig/e2e.sh`, unmodified. Add a `fedora-rawhide` matrix leg
   as an early-warning (non-blocking) signal for upstream Fedora API drift,
   not a shipping requirement.
2. **`copr-build.yml`** — on tag push. Prefer COPR's **native GitHub
   webhook** (configured once in COPR project settings — zero workflow
   code) over a custom Action for the common case; fall back to
   `copr-cli`-in-Actions (precedent: [`pgjdbc` PR #2428](https://github.com/pgjdbc/pgjdbc/pull/2428)) only if
   per-tag build selection needs logic the webhook's built-in
   branch/tag-name matching can't express.
3. **`rootfs-release.yml`** — on tag push or manual dispatch, gated on
   the COPR build being published. Runs the §2-recommended
   Containerfile → `podman build` → `podman export | gzip --best` pipeline
   (podman/buildah preinstalled on the runner, no extra setup step), renames
   to `.wsl`, uploads as a GitHub Release asset.

No existing `.github/workflows/` directory exists in this repo yet (checked)
— this is greenfield, not a modification of anything already there.

---

## Recommended architecture (summary)

```
GitHub (source of truth: patches, specs, scripts)
  │
  ├─ patch-verify.yml (every push) ── fedora:42 container ── e2e.sh (headless weston, no GPU)
  │
  ├─ COPR project "wsl-desktop" (native webhook on tag push)
  │     ├─ aquamarine-wsl      (vendored /usr/libexec/wsl-desktop/, RPATH, no Conflicts/Obsoletes)
  │     ├─ hyprland-wsl        (same prefix, binary at /usr/bin/hyprland-wsl — never /usr/bin/[Hh]yprland)
  │     └─ wsl-desktop-integration (noarch: launcher, keymap, config snippet, recipes)
  │
  ├─ AUR (mirrors the COPR split: aquamarine-wsl, hyprland-wsl, wsl-desktop-integration;
  │        pinned tags, never -git; patches synced from adapters/hyprland/patches/)
  │
  ├─ Windows companion: install-windows-companion.ps1 (manual, idempotent) — winget deferred,
  │        Scoop bucket as a stretch goal
  │
  └─ rootfs-release.yml (on tag) ── Containerfile (fedora base + COPR repo enabled)
        ── podman build → podman export → gzip → WslDesktop-<ver>.wsl ── GitHub Release
              (wsl-distribution.conf: OOBE = Linux user creation only, no cross-boundary writes)
```

## Task breakdown for "distribution v0.1"

1. **RPM spec skeleton** — `aquamarine-wsl`, `hyprland-wsl` specs: vendored
   `/usr/libexec/wsl-desktop/` prefix, CMake-RPATH, pinned-tarball `Source0..N`
   + the 21 patches as further `SourceN:`/`%patch` entries (translates
   `fetch-sources.sh` + `build-stack.sh` into RPM `%prep`/`%build`, offline-
   safe for mock). No `Conflicts:`/`Obsoletes:`/`Provides:` naming Fedora's
   own packages. Binary at `/usr/bin/hyprland-wsl`, never
   `/usr/bin/[Hh]yprland`.
2. **`wsl-desktop-integration` noarch spec** — launcher, keymap, config
   snippet, recipes as plain files under `/usr/share/wsl-desktop/`; `%post`
   does nothing beyond a pointer message (no auto-install into `~/.local`,
   no touching user config — matches project consent stance).
3. **COPR project setup** — `fedora-42-x86_64` + `fedora-rawhide-x86_64`
   (advisory) chroots, native GitHub webhook wired to tag pushes.
4. **AUR packaging dir** — `PKGBUILD`s for the same three-package split,
   pinned (not `-git`) versioning, a small sync script pulling patches from
   `adapters/hyprland/patches/` rather than duplicating them, `.SRCINFO`
   regeneration wired into a pre-push step.
5. **`install-windows-companion.ps1`** — idempotent copy of
   `super-router.ps1`/`autostart-super-router.vbs` to
   `%LOCALAPPDATA%\wsl-desktop`, printing (not running) the autostart
   `reg add` line. Formalizes `integration/windows/README.md` step 2's
   manual `copy` commands.
6. **`patch-verify.yml`** GitHub Actions workflow — `fedora:42` container,
   existing scripts unmodified, rawhide matrix leg advisory-only.
7. **`copr-build.yml`** — native webhook config (documented, likely no
   YAML needed) + fallback `copr-cli` Action if branch/tag selection needs
   it.
8. **Containerfile + `rootfs-release.yml`** — Fedora base image, COPR repo
   enabled, package list installed, `podman export` → `.wsl`, GitHub
   Release upload. First run should **measure** actual compressed size
   against the <1.5GB target rather than assume it.
9. **`/etc/wsl-distribution.conf` + `oobe.sh`** for the rootfs — OOBE does
   Linux user creation only (per §6); no autostart, no `/mnt/c` writes, no
   `powershell.exe` calls from OOBE.
10. **Update docs** — point future rootfs users at the standard
    `dnf system-upgrade` + `DNF_SYSTEM_UPGRADE_NO_REBOOT=1` flow for major
    version bumps; document that `--from-file` re-install is onboarding,
    not update, with versioned distro names if fresh-snapshot installs are
    ever offered.

## Open items this research could not fully resolve

- Could not read `solopasha/hyprland`'s actual spec file (COPR web UI
  blocked by bot-protection) to confirm exactly what conflict strategy it
  uses — the recommendation above is independently grounded in AshBuk's
  documented approach and doesn't depend on knowing solopasha's, but it's a
  known gap.
- No `mkosi`-produces-WSL-tar recipe exists anywhere found in this
  research (open upstream issue, unresolved) — noted as a reason to prefer
  the podman path now, not as a permanent verdict against mkosi.
- Actual compressed rootfs size is unmeasured — no rootfs has been built
  yet; the <1.5GB target is plausible from component sizing but not
  verified.
