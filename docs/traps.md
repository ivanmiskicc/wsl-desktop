# Traps — laws, not suggestions

1. Hyprland's `ninja install` writes an sbin `hyprland` symlink — and `cp` ONTO a symlink overwrites its TARGET (once replaced the compositor binary with the launcher). `rm` the symlink first. Launcher lives in `~/.local/bin`.
2. Host sleep was killing the WSL VM (37/40 crashes within ~21s of wake): `powercfg /change standby-timeout-ac 0` (+ optional keep-awake script).
3. hyprlang SILENTLY ignores one-line `block { key = val }` — no config error, the option just stays unset. Multi-line always. Debug logs are OFF by default; enable `debug:disable_logs=false` before trusting an empty log.
4. Hyprland auto-reloads on config write; `hyprctl keyword` does NOT run the full reload path (e.g. xwayland:enabled reconstruction only happens on a real reload).
5. `pgrep -f` / CommandLine LIKE-matching finds the QUERYING process itself (pattern is in its own cmdline). Anchor patterns, exclude own PID. Bit five separate times.
6. `find -newermt` through /mnt/c (9p) misses fresh files — list directories instead.
7. WSL DNS proxy (10.255.255.254) intermittently dies; prepend `nameserver 1.1.1.1` for the session.
8. xdg-open on WSL detects DE=wsl and opens the WINDOWS browser; a PATH-front xdg-open shim that strips /mnt/* when a Linux display exists fixes it without breaking bare-shell behavior.
9. Fedora lacks /usr/local/lib64 in the runtime linker path: add an ld.so.conf.d entry or the built compositor "can't find" its own libs.
10. Fontconfig: rgba unset = greyscale AA vs Windows ClearType; set rgba=rgb, lcdfilter, hintslight. XML comments containing `--` make fontconfig reject the whole file SILENTLY (only fc-conflist shows it).
