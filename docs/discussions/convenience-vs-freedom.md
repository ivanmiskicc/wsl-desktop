# Open discussion: convenience vs. freedom in what we ship

Status: OPEN — to be settled by the author with Linux-community input before packaging (COPR/AUR/winget/rootfs). Nothing here is decided; v0.1 development proceeds independently. Until settled, v0.1 simply documents what each component touches and how to remove it, and defaults nothing to resident.

## The tension

The project's whole pitch is convenience (one command, everything works), but the
target audience — tiling-WM Linux users — skews hard toward control, transparency,
and minimal resident machinery. The two trust-critical components:

- **super-router.ps1** — a global Windows keyboard hook (WH_KEYBOARD_LL), resident.
- **clipboard-watch.ps1 / clipboard-bridge** — resident watchers that see every
  clipboard change (passwords included), and rewrite the Windows clipboard for snips.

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
