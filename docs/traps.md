# Traps — laws, not suggestions

1. Hyprland's install step writes a lowercase `bin/hyprland` symlink next to the real `bin/Hyprland` (a `create_symlink` in an `install(CODE ...)` rule, so it lands on any `cmake --install`, into `CMAKE_INSTALL_FULL_BINDIR` — never sbin) — and `cp` ONTO a symlink overwrites its TARGET (once replaced the compositor binary with the launcher). `rm` the symlink first. Launcher lives in `~/.local/bin`.
2. Host sleep was killing the WSL VM (37/40 crashes within ~21s of wake): `powercfg /change standby-timeout-ac 0` (+ optional keep-awake script).
3. hyprlang SILENTLY ignores one-line `block { key = val }` — no config error, the option just stays unset. Multi-line always. Debug logs are OFF by default; enable `debug:disable_logs=false` before trusting an empty log.
4. Hyprland auto-reloads on config write; `hyprctl keyword` does NOT run the full reload path (e.g. xwayland:enabled reconstruction only happens on a real reload).
5. `pgrep -f` / CommandLine LIKE-matching finds the QUERYING process itself (pattern is in its own cmdline). Anchor patterns, exclude own PID. Bit five separate times.
6. `find -newermt` through /mnt/c (9p) misses fresh files — list directories instead.
7. WSL DNS proxy (10.255.255.254) intermittently dies; prepend `nameserver 1.1.1.1` for the session.
8. xdg-open on WSL detects DE=wsl and opens the WINDOWS browser; a PATH-front xdg-open shim that strips /mnt/* when a Linux display exists fixes it without breaking bare-shell behavior.
9. Fedora lacks /usr/local/lib64 in the runtime linker path: add an ld.so.conf.d entry or the built compositor "can't find" its own libs.
10. Fontconfig: rgba unset = greyscale AA vs Windows ClearType; set rgba=rgb, lcdfilter, hintslight. XML comments containing `--` make fontconfig reject the whole file SILENTLY (only fc-conflist shows it).
11. `git -C X format-patch -o <relative>` resolves `<relative>` against `X`, not the caller's cwd — bit two separate implementers of this project.
12. `timeout CMD` forks `CMD` as a child rather than exec-replacing itself with it: `$!` after backgrounding `timeout CMD &` is `timeout`'s pid, not `CMD`'s. Sending a signal meant for `CMD` to that pid only kills the wrapper and orphans the child, still running, invisibly.
13. An ambient `HYPRLAND_INSTANCE_SIGNATURE` (e.g. a live desktop session's own, already exported in your shell) silently redirects any `hyprctl` call that omits `-i` to THAT compositor instead of failing — no error, just a wrong-instance answer.
14. PowerShell double-quoted here-strings (`@"..."@`) are live: backticks and `$` inside embedded code (e.g. C# handed to `Add-Type`) are interpreted by the PowerShell parser itself, not passed through literally, and `System.Management.Automation.Language.Parser::ParseFile` cannot see problems inside a here-string body at all. Compile embedded code separately (e.g. Roslyn via `Add-Type -TypeDefinition` against stub types) to actually verify it; single-quoted here-strings (`@'...'@`) are immune to the interpolation half of this by construction.
