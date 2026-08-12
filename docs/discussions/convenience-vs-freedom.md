# Open discussion: convenience vs. freedom in what we ship

Status: PARTLY SETTLED — four positions below are decided by the author and not up for negotiation; the rest is still open, to be settled with Linux-community input before packaging (COPR/AUR/winget/rootfs). Until then, v0.1 documents what each component touches and how to remove it, and defaults nothing to resident.

## The tension

The project's whole pitch is convenience (one command, everything works), but the
target audience — tiling-WM Linux users — skews hard toward control, transparency,
and minimal resident machinery. The two trust-critical components:

- **super-router.ps1** — a global Windows keyboard hook (WH_KEYBOARD_LL), resident.
- **clipboard-watch.ps1 / clipboard-bridge** — resident watchers that see every
  clipboard change (passwords included), and rewrite the Windows clipboard for snips.

## Decided positions (author, 2026-08-11) — not open questions

These four are settled. They constrain the answers to everything in the
next section rather than being answered by it.

**1. The patch/package rung is first-class forever, and our packages never
change an existing WSL setup.** Building the stack yourself from this repo
is not a second-class path that exists until packaging lands — it stays
supported and documented at full quality permanently. Correspondingly, a
package (COPR, AUR, anything later) installs into its own prefix and
touches nothing that was already on the machine: no replacing a
distro-provided Hyprland, no rewriting an existing config, no enabling
anything. Everything opt-in stays opt-in when it arrives in package form.
Someone who already has a working WSL setup must be able to install ours
and have their setup behave exactly as before until they choose otherwise.

**2. The distribution plan must cover a "2-in-1" bootstrap for machines
with no WSL at all.** Today's install path assumes a working WSL2 distro
already exists. It should also be possible to go from a bare Windows
machine to a running desktop: enable the subsystem (`wsl --install`), then
install the prepared rootfs (`wsl --install --from-file`) — plausibly as
one `.ps1` doing both halves. This is a requirement on the distribution
research and design, not a v0.1 deliverable.

**3. Deliberate under-convenience at launch.** Automation is reserved for
load-bearing machinery — the things that are hard, that we learned the
hard way, or that the desktop cannot function without. Matters of taste
(cursor themes, scaling preferences, monitor overrides) ship as
instructions in this repo, not as scripts that make the choice for you.
Erring toward too little automation is the intended failure mode: it is
easy to add a convenience later once people ask for it, and very hard to
take one back from users who have come to depend on its side effects.

**4. The preinstalled rice is the compositor's OWN stock default, plus our
WSL wiring and nothing else.** For every compositor this project packages
or ships in a rootfs, what a user sees on first launch is that
compositor's own default configuration exactly as its upstream ships it —
Hyprland's default look, sway's default look — with our integration added
as a single sourced/included snippet: the keymap, the router binds, the
`winmode` binds, `xwayland disable` where it applies, and the launcher's
generated output rule. We never ship a rice of our own as the default. No
colors, fonts, bars, wallpapers, gaps or animations of ours are anyone's
starting point; a user who wants a rice brings or writes one, and ours
would only be one more thing to undo. This is position 3 applied to
appearance specifically: taste is not load-bearing machinery. All three config
packs already conform (`integration/config/hyprland-wsl.conf`,
`integration/config/sway-wsl.conf`, `integration/config/x11shim-wsl.conf` —
snippets that set no appearance whatsoever; the third has exactly one active
line in it, a window rule), the two compositor walkthroughs implement it
literally by starting from the compositor's own default config file
(`docs/install-wsl.md` step 8, `docs/install-wsl-sway.md` step 5) while the
third adds a second `source =` line beside the first rather than replacing
anything (`docs/install-wsl-x11.md` step 3), and the
rootfs plan inherits the rule rather than relitigating it.

## Questions to settle

1. What ships ENABLED by default at each rung of the ladder (source build / distro
   package / turnkey rootfs)? Is the rootfs allowed different defaults than packages?
2. Autostart: always a manual user step? An OOBE question? A package post-install
   option? (Current v0.1 behavior: manual step, documented, never bundled.)
3. Should the launcher ever self-install the Windows companion to /mnt/c, or is
   that always an explicit command the user runs?
4. Clipboard bridge: opt-in exec-once line the user adds, or shipped active in the
   default config snippet with a comment explaining how to remove it?
5. Is a "kiosk of conveniences" install command (install everything, I trust you)
   acceptable alongside granular installs, or does its existence pressure defaults?
6. Privacy stance wording for README (local-only mirror, no logging, no telemetry) —
   what commitments do we want to be held to publicly?

## Working proposals (not decisions)

- Layered opt-in; each convenience separately installable/removable; skipping one
  degrades nothing else.
- Nothing resident without an explicit user act; exactly one registry key ever
  (HKCU Run), user-added.
- Every component documents "what this touches" + uninstall (this part is already
  v0.1 engineering practice regardless of the discussion's outcome).
- Config ships as a `source =` snippet, never replaces the user's config.
