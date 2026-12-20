# Architecture and implementation details

**English** | [简体中文](../zh-CN/ARCHITECTURE.md)

This document explains how opencode-termux works: install flow, update/rollback, and DNS handling.
For readers who want to understand internals, troubleshoot, or contribute.
If you only want to install and use it, see the [README](../../README.md).

## Contents

- [Languages and source profiles](#languages-and-source-profiles)
- [Approach](#approach)
- [Components](#components)
- [Private loader and DNS path](#private-loader-and-dns-path)
- [Download and verification strategy](#download-and-verification-strategy)
- [Install flow](#install-flow)
- [Updates and rollback](#updates-and-rollback)
- [Storage permission (hard requirement)](#storage-permission-hard-requirement)
- [Updating the installer itself](#updating-the-installer-itself)
- [dns53 standalone component](#dns53-standalone-component)
- [Background service](#background-service)
- [Historical sessions](#historical-sessions)
- [V1 → V2](#v1--v2)
- [Known limitations](#known-limitations)

## Languages and source profiles

Language priority: `--lang` > `OPENCODE_LANG` > `~/.config/opencode-termux/config` (`lang=en|zh-CN`, respects `XDG_CONFIG_HOME`) > `LC_ALL`/`LC_MESSAGES`/`LANG` > English.
The first interactive install step asks English / 中文; `--lang` and the interactive choice are written to the config file.
Locale sources live in `locales/en.sh` and `locales/zh-CN.sh`, are embedded into `install.sh` by `tools/build-locales.sh`,
and written to `~/.local/opencode/locales/` during installation for the wrapper.
Wrapper sources live in `wrapper/opencode.sh` and `wrapper/opencode-shared.sh`, are embedded into `install.sh` by
`tools/build-wrapper.sh` (as `WRAPPER_BODY` / `SHARED_BODY`), and written to `~/.local/bin/` during installation.

**The language also selects the download source profile:**

| Component | English (`official`) | 中文 (`china`) |
|---|---|---|
| Installer / dns53 / self-update | GitHub raw official source only | gh-proxy / jsDelivr / raw in parallel + cross-check |
| OpenCode package | npm from `registry.npmjs.org` only; opencode.ai / GitHub Releases direct; no npmmirror / gh-proxy candidates | npm follows local registry config (e.g. npmmirror) + npmmirror/npmjs alternation; opencode.ai → gh-proxy → GitHub |
| Termux apt sources | Skipped `fix_mirror` (keeps current/official config) | Multi-mirror speed/freshness probe + real `.deb` download test, then switch |
| Alpine runtime libraries | `dl-cdn.alpinelinux.org` only | TUNA / Aliyun / USTC / official multiple mirrors cross-checked |
| DNS probing (dns53 / check_dns) | `1.1.1.1` / `8.8.8.8` / `9.9.9.9` etc.; probes `example.com` / `www.wikipedia.org` | `223.5.5.5` / `119.29.29.29` / `114.114.114.114` etc.; probes `www.qq.com` / `www.taobao.com` |

The English profile never accesses any third-party mirror (gh-proxy / jsDelivr / npmmirror / China Alpine mirrors).

## Approach

The official `@opencode/cli-linux-arm64-musl` is a **dynamically linked musl** (not static) binary.
Termux uses Bionic libc by default and has no musl runtime, so the official binary cannot run directly.

This project does not modify OpenCode source or recompile it. It only does three things:

1. Fetches the official musl package from npm (following your registry profile); if npm metadata/download/verification fails,
   falls back to the same version tar.gz from opencode.ai / gh-proxy (Chinese profile) / GitHub Releases.
   npm is convenient because it reuses registry mirrors, `dist.integrity` verification, and version metadata.
2. Uses `patchelf` to change **only the interpreter** to Alpine's `ld-musl-aarch64.so.1`; runtime libraries are provided via `LD_LIBRARY_PATH`, with **no rpath**.
3. Copies a private loader and rewrites the compiled-in `/etc/resolv.conf` path in place to `/sdcard/.oc-resolv`; the wrapper syncs DNS config on every launch.

This keeps following official releases without maintaining a build pipeline.

## Components

| Component | Source | Notes |
|---|---|---|
| `opencode` binary | npm `@opencode/cli-linux-arm64-musl` | Dynamically linked musl (not static); cannot run directly on Termux |
| `ld-musl-aarch64.so.1` | Alpine musl package | Installed to `$PREFIX/lib`; set as interpreter with patchelf |
| Private `ld-musl-aarch64.so.1` copy | Copied from the loader above to `~/.local/opencode/` | Only rewrites the compiled-in `"/etc/resolv.conf"` string to `/sdcard/.oc-resolv` (system loader untouched) |
| `libstdc++.so.6` + `libgcc_s.so.1` | Alpine latest-stable packages | Provided by the wrapper via `LD_LIBRARY_PATH=$PREFIX/lib/musl`, **no rpath** |
| DNS | `dns53/` standalone component + `/sdcard/.oc-resolv` | Android has no `/etc/resolv.conf`; musl falls back to `127.0.0.1:53` where nothing listens → timeout |

**Download source order**: Chinese profile defaults to `npm → opencode.ai → gh-proxy → GitHub Releases direct`;
English profile defaults to `npm (npmjs.org) → opencode.ai → GitHub Releases direct` (no gh-proxy).
Use `OPENCODE_DOWNLOAD_SOURCE=npm|opencode|ghproxy|github` to pin a single source (`ghproxy` has no usable source in the English profile and reports an error).
npm resolves the real tarball URL via `npm view ... dist.tarball` (**following your configured registry**, e.g. npmmirror);
on failure it falls back to the same version's tar.gz.

**Switch policy**: sources change only on connection/HTTP/truncation/unpack/verification failures. Slow downloads do not
cause endless source switching; only staying below 1KB/s for 120 consecutive seconds counts as stalled
(`curl --speed-limit 1024 --speed-time 120`). There is no total time limit by default; set
`OPENCODE_DOWNLOAD_MAX_TIME=seconds` to cap it. A same-source failure retries once with resume; the tar.gz from
opencode.ai / gh-proxy / GitHub has the same size and SHA-256, so switching among those three can resume too.

Note: **do not run the official `curl -fsSL https://opencode.ai/v2/install | bash` directly** — it detects musl via
`/etc/alpine-release` or `ldd --version | grep musl`; neither matches on Termux, so it installs the **glibc build**,
which cannot run. This installer pins the musl variant.

## Private loader and DNS path

Android has no `/etc/resolv.conf`; musl's resolver falls back to `127.0.0.1:53`. Unprivileged apps cannot listen
on port 53, so DNS queries hang until timeout (often an API request stalls for exactly 5 seconds).

This project's approach:

```text
$PREFIX/etc/resolv.conf  ──sync──▶  /sdcard/.oc-resolv  ◀──read──  private ld-musl loader
                                                                    │
                                                                    └──▶ opencode
```

- The compiled-in path in the loader is rewritten in place to `/sdcard/.oc-resolv` (the string fits exactly).
- The system `ld-musl-aarch64.so.1` is **not modified**; other programs are unaffected.
- **No rpath**: setting rpath with `patchelf --set-rpath` for musl on Android makes this 265MB Bun binary
  SIGSEGV immediately (exit 139). Runtime libraries are provided via `LD_LIBRARY_PATH` instead.
- Security analysis: [SECURITY.md](SECURITY.md).

## Download and verification strategy

Installation downloads from npm, Alpine mirrors, and GitHub mirrors. Any hop may truncate or modify bytes,
so every category has verification:

| Download | Verification |
|---|---|
| OpenCode package (npm tarball) | SHA-512 against registry metadata `dist.integrity`; switch source on mismatch; **refuse to download without an integrity value** |
| OpenCode package (GitHub / opencode.ai tar.gz) | SHA-256 from the opencode.ai API; if unavailable, fall back to GitHub asset digest or same-version `SHA256SUMS`; skip that source if none is available |
| musl runtime libraries (Alpine `.apk`) | Fetch one copy from each reachable Alpine mirror (the `official` profile has a single mirror); when two or more copies are fetched, require a majority to be identical and abandon if they all differ; a single copy is used as-is |
| Installer script and dns53 component (Chinese profile: gh-proxy / jsDelivr / raw; English profile: official GitHub raw) | Chinese profile fetches all three **in parallel** (25s total fetch limit; gh-proxy gets a timestamp to bypass cache), compares copies together: same version must have identical content or execution is refused; different versions (jsDelivr cache lag) take the highest version. English profile uses GitHub raw only, no mirror cross-check |

When only one copy is available (other mirrors unreachable or lagging), it prints "only one usable copy… skipping cross-check" and continues.

**Limitations**: these checks catch download corruption, cache errors, and a single tampered mirror; they cannot stop
all mirrors simultaneously serving the same tampered content, nor a mirror that raises the version while changing
content. Preventing the latter requires signing release files, which this project does not do yet.

The one-line install command `bash <(curl …)` itself cannot be verified (the script has not arrived yet). If that
matters, download it first, confirm the source is trustworthy, then run it.

## Install flow

| Step | Notes |
|---|---|
| Environment check | Termux + aarch64 only |
| Repair dpkg | Finishes configuring packages previously stuck in "unpacked but not configured"; no-op if none |
| Storage permission | Two-stage `termux-setup-storage` request (skipped if already writable); exits install if denied |
| Mirror switching and upgrade | Interactive mode only. Chinese profile asks whether to switch Termux package mirrors (default Yes; No keeps current apt sources). When enabled, probes mirror freshness/speed and tests that a `.deb` actually downloads (mirrors with working index but 403/404 pool are skipped; Tsinghua Termux mirror removed due to IPv4-wide 403), tries candidates in speed order until packages work. English profile skips mirror switching. Then `pkg upgrade` runs with dpkg options that keep existing config files (no prompts) |
| Dependencies | `pkg install patchelf nodejs-lts curl git` (no sudo, no proot); verifies `patchelf --version` / `node --version` actually run and auto-runs `pkg upgrade` once if old system libs prevent startup; `git` is used by the Web console to create git repos |
| musl runtime | Fetches ld-musl + libstdc++ + libgcc from Alpine (skipped if present) |
| Private loader | Copies `ld-musl-aarch64.so.1` to `~/.local/opencode/`, rewrites `/etc/resolv.conf` to `/sdcard/.oc-resolv` |
| DNS repair | Installs the standalone `dns53` component to `~/.local/share/dns53`; wrapper syncs `/sdcard/.oc-resolv` at launch |
| Install OpenCode | Latest version via opencode.ai API (npm view / GitHub fallback) → multi-source tar.gz download → **patch interpreter only** → native smoke run → swap in |
| Generate wrapper | `~/.local/bin/opencode`: native launch, throttled auto-update check (24h by default), `opencode update`, `--rollback`, `self-update`, `opencode-shared`, disables official auto-update, moves `opencode-pty` socket dir from unwritable `/tmp` to Termux tmp (`OPENCODE_PTY_SOCKET_DIR`), avoids the `~/.opencode/bin` PATH trap |
| Write PATH | Idempotently adds `~/.local/bin` to `~/.bashrc`; also `~/.zshrc` when default shell is zsh (or zsh installed / `~/.zshrc` exists); creates persistent symlink `$PREFIX/bin/opencode → ~/.local/bin/opencode` so the current session can use it immediately (backs up same-name files first) |
| Verify | `opencode --version`, and reports loader / DNS shim status |

## Updates and rollback

The startup check timestamp is stored in `~/.local/opencode/.last-update-check` (epoch seconds, **persisted on disk**).
By default it checks only once per **24 hours**. This is not an in-process timer: closing Termux or rebooting
does not reset it; only expiry (or manual `opencode update`) checks again. A successful check records the full 24
hours; failure (offline etc.) retries after 1 hour, so startup does not stall every time and one offline moment
does not waste a whole day. To check immediately: `OPENCODE_UPDATE_CHECK_INTERVAL=0 opencode` (or `opencode update`);
to disable entirely: `OPENCODE_NO_AUTO_UPDATE=1 opencode`.

Before every update, the current version is kept as `opencode.last-good` (with `.version.last-good`): the copy is
written to a temporary file and moved into place atomically, so an interrupted update never leaves a half-written
backup. After swapping in, the wrapper runs two offline checks (`--version` and `run --help`); any failure rolls back,
so a "installed but cannot run" version is never left behind. Until those checks pass, the old binary is also kept
in the update's temporary directory (a hard link when on the same filesystem, so it costs no extra space), so a
failed update restores the previous version even when the persistent backup is disabled.
Manual rollback (`opencode --rollback`) copies last-good to a temporary file, runs `--version` on it, and only then
swaps it in atomically; a broken backup is rejected and the current version is kept.
Updates are serialized by a lock (`~/.local/opencode/.update.lock`): a second concurrent `opencode` /
`opencode update` skips its update instead of downloading and swapping in parallel, and a lock left behind by a
killed process is taken over once its PID is no longer alive.
Only **one** previous version (N-1) is kept at a time; each update overwrites it, so disk use does not grow.

To skip keeping a rollback copy, the interactive installer asks once "Keep rollback backup?", storing the answer in
`~/.local/opencode/.keep-last-good`, which future updates reuse. Priority: `OPENCODE_KEEP_LAST_GOOD` env var >
`.keep-last-good` > default keep. When disabled, `backup_last_good` skips and removes any existing `.last-good`,
saving ~265MB and the 265MB copy write on each update; smoke checks still run and a failed update still restores the
previous binary from the update's temporary directory, but there is no persistent N-1 copy and `opencode --rollback`
clearly reports that it is disabled.

> ⚠️ Use `opencode update` (or `upgrade`); **do not** let official auto-update run:
> it only replaces files without re-running patchelf, reverting the interpreter to `/lib/ld-musl-aarch64.so.1`
> which cannot run. This wrapper exports `OPENCODE_DISABLE_AUTOUPDATE=1` to disable official auto-update and takes
> over the `update` / `upgrade` subcommands with the full flow (version lookup → download → patchelf → verify → atomic swap).

### Disk usage

`~/.local/opencode` keeps only runtime-required files:

| File | Purpose | When kept |
|---|---|---|
| `opencode` | Currently running version (patched) | Always |
| `opencode.last-good` | Previous version for rollback | Default; omitted if backup disabled at install or `OPENCODE_KEEP_LAST_GOOD=0` |
| `ld-musl-aarch64.so.1` | Private musl loader | Always |
| `locales/` | Language catalogs (`en.sh`, `zh-CN.sh`) | Always |

Default is about 530MB; with rollback backup disabled, about 265MB. During an update the peak is about 900MB
(the download and the freshly extracted binary are held next to the current version and the rollback copy).
Unpatched originals are no longer kept: patching only changes the interpreter and is idempotent; a broken
binary or failed patch is re-downloaded (`opencode update --force`).

## Storage permission (hard requirement)

The private musl loader reads `/sdcard/.oc-resolv` directly, which requires Termux shared storage permission.

- **At install**: two-stage `termux-setup-storage` request; if denied, the installer exits.
- **At runtime**: each launch only does a local writability probe, **no network, no popup**; if not writable it
  exits with an error instead of running with broken DNS.
- Android does not revoke storage permission on its own; only the user can disable it. Re-allowing restores
  operation without reinstalling.

There is no proot fallback or other runtime mode.

## Updating the installer itself

The repository root has `VERSION`, recorded at install time in `~/.local/opencode/.installer-version`.
The startup check reuses the same 24h throttle and also fetches this tiny file; when a newer version exists it
prints one line:

```
⚠ Installer script update available (2026.10.20.1 → 2026.10.26.1)
  Update: opencode self-update  (starting current version now)
```

`opencode self-update` fetches the installer from gh-proxy → jsDelivr → raw in the Chinese profile and
cross-checks copies (see [Download and verification strategy](#download-and-verification-strategy)); the English profile fetches from GitHub raw only.
It then runs with `--yes` non-interactively (skips `pkg upgrade`, mirror switching, and permission popups); restart to take effect.

By default remote scripts are **not** executed automatically. To enable full auto-update:

```bash
OPENCODE_AUTO_UPDATE_INSTALLER=1 opencode
```

Auto mode writes output to `~/.local/opencode/self-update.log`; failure does not block startup.
Note this allows executing remote scripts without confirmation, which is risky if the repository or a mirror is
tampered with; keep the default unless you accept that risk.

## dns53 standalone component

DNS fallback is no longer written into any agent directory (older versions put it in `~/.local/bin` / `~/.codex`);
it is a standalone component installed in `~/.local/share/dns53`, shared by codex, opencode, and all musl programs.
`dns53/` in this repo is the component source and installer; the main `install.sh` only fetches and invokes it.

```
~/.local/share/dns53/
├── dns-bootstrap.js    # probes DNS and writes resolv.conf
├── dnsq.js             # single-host resolution test
├── check_dns.sh        # one-shot diagnostics
├── install.sh          # installer/upgrader
├── VERSION             # component version
└── logs/               # dns-bootstrap.log
```

- Deleting `~/.codex`, `~/.config/opencode`, etc. **does not** affect DNS.
- Install/upgrade: `bash ~/.local/share/dns53/install.sh`
- Status: `bash ~/.local/share/dns53/install.sh --status`
- Uninstall (component only, leaves agent dirs): `bash ~/.local/share/dns53/install.sh --uninstall`
- Version guard: installer refuses to downgrade by default; `--force` forces it.
- Starting with 2.3.0 the root persistent forwarder was removed; upgrades clean up old `dns53.js` / `root.sh` /
  `dns53-aaaa` and the auto-start hooks in `.bashrc` / `.zshrc`.

## Background service

V2 starts a **background service** by default (`opencode serve --service`, listening on 127.0.0.1:49374, the fixed
port for the latest channel), reused across invocations for session/project state. It works on Termux
(unlike codex's app-server daemon which hangs), and the TUI works normally too.

To avoid a persistent process, add `--standalone` (in-process private service, exits when done):

```bash
opencode --standalone        # or OPENCODE_STANDALONE=1 for the wrapper to attach it automatically
```

### Shared service

To reuse one background service across terminals, use `opencode-shared` (equivalent to `OPENCODE_STANDALONE=0`):

```bash
opencode-shared serve --service &    # start persistent service
opencode-shared run "..."            # use shared service
opencode-shared                      # TUI connects to it too
```

It is a wrapper entry point and **does not start** the service automatically; when the service is not running,
behavior is the same as plain `opencode`. If Termux is killed by the system, the service exits and must be started again.

### Listening on 0.0.0.0 fails to start

This is an upstream opencode v2.4.6 bug. To let other LAN devices connect, one would naturally set:

```bash
opencode service set hostname 0.0.0.0
```

On **opencode v2.4.6 + Termux**, this makes `opencode` hang for ten-odd seconds at startup, then report:

```
Error: Server process exited with code 1
Error: Managed service port 49374 on 0.0.0.0 is already in use by another process.
Configure another port with `opencode service set port <port>` and start the service again.
    ...
    [cause]: Error: Failed to start server. Is port 49374 in use?
```

But nothing else is using 49374. The upstream cause:

1. With `hostname=0.0.0.0`, the service's `/api/info` calls `networkInterfaces()` to enumerate NICs for reachable address URLs.
2. On Termux/Android, Bun's `getifaddrs` implementation fails with
   `Error: A system error occurred: getifaddrs returned an error`, so `/api/info` returns 500.
3. The opencode client treats 500 as service state `failed`, thinks the background service did not start,
   and launches another `opencode serve --service`.
4. The first process already bound `0.0.0.0:49374`; the second fails to bind the same port with `EADDRINUSE`,
   producing the misleading "port in use" error above. The client keeps retrying, so it appears to hang.

Because `/api/info` fails, `opencode service status` also misreports `stopped` under 0.0.0.0; switching back to
`opencode service unset hostname` (127.0.0.1) avoids interface enumeration and immediately works. Confirm with:

```bash
opencode service status
grep -m3 getifaddrs ~/.local/share/opencode/log/opencode.log
```

**Workaround: use the phone's current LAN IP instead of `0.0.0.0`.** The service listens on that interface and LAN devices can still connect:

```bash
opencode service stop
opencode service set hostname 192.168.2.111   # replace with your phone's LAN IP
opencode
opencode service status                       # should show http://192.168.2.111:49374
```

Find the phone IP via `ip addr` or `ifconfig` (the `inet` other than `127.0.0.1`). Re-set it if the IP changes;
consider a DHCP reservation on your router.

Other workarounds:

```bash
# 1) Start a standalone service manually (Web UI works directly; /api/info still 500, don't rely on service probing)
opencode serve --hostname 0.0.0.0 --port 49380

# 2) Keep 127.0.0.1 and forward with socat
pkg install socat
socat TCP-LISTEN:49380,fork,reuseaddr TCP:127.0.0.1:49374
```

> This is an upstream implementation issue, unrelated to this installer's patching. If a future version fixes it,
> rely on the actual `opencode service status` output.

### Web project picker: native file dialogs are unsupported on web (v2.6.0, fixed in v2.6.1)

**Fixed in opencode v2.6.1**: upstream PR #72138 (issue #72134) adds `!cfg!(target_arch = "wasm32")` before the
"local" check in `pick_settling()`, so the Web UI always uses the in-app server directory picker for loopback
services too. On v2.6.1 and newer there is no need to change listen address or hostname; if you are still on the
affected version, rerun the installer or `opencode update`, then restart the old service process.

The following records the v2.6.0 cause:

The old Web UI in opencode v2.5.1 was written in SolidJS and opened an in-app server directory browser directly.
v2.6.0 replaced it with the Rune WebAssembly UI (compiled from Rust) shared with the desktop app, which reused the
desktop logic:

- `packages/desktop/features/projects/src/remote_picker/mod.rs`'s `pick_settling()` first checks whether the target
  is "local" or a "remote server";
- When the connection is `ServerConn::Sidecar` with a loopback address (`localhost` / `127.0.0.1` / `[::1]`),
  `ServerConn::is_local_builtin()` returns true, so `open_folder_dialog()` opens a local folder dialog;
- Browser WASM has no local path dialog; Rune's web platform returns
  `native file dialogs are unsupported on web`, and the UI pops up
  `无法打开文件夹选择器 × native file dialogs are unsupported on web`.

In short, v2.6.0 triggers whenever the page URL host is loopback. Accessing via the phone's LAN IP, or via SSH
port forwarding with a non-loopback hostname (e.g. `127.0.0.1 opencode.lan` in the computer's hosts file, or the
modern-browser `opencode.localhost`), makes `pick_settling()` use the in-app `DirectoryPickerDialog` instead
(path input, suggestions, directory tree, via `/api/fs/list`).

If you must stay on v2.6.0, temporary workarounds:

1. Run `opencode service set hostname <phone LAN IP>` and open `http://<IP>:49374`; do not use `0.0.0.0`
   (see the previous section).
2. If you insist on `ssh -L 49374:127.0.0.1:49374`, replace `127.0.0.1` in the pairing link with another hostname
   that resolves to `127.0.0.1` before opening (the auth token is stored per origin in the browser; switching
   hostnames requires pairing again once).
3. Alternatively, `cd` into the target directory in Termux and run `opencode` / `opencode run` once, so the server
   registers the project and it appears in the Web UI's recent projects list.

## Historical sessions

After upgrading from V1 you may think history is gone — **data is intact; V2's home screen simply does not list
sessions** (V1's home screen listed the last Session / Continue; V2's shows only logo + input).

Sessions live in `~/.local/share/opencode/opencode.db` (preserved in place during V1→V2 migration):

```bash
opencode -c                 # continue last session (most common)
opencode -s <session-id>    # continue a specific session
opencode api session.list   # list all session ids
opencode --continue         # same as -c
```

For peace of mind before upgrading: `cp ~/.local/share/opencode/opencode.db ~/opencode.db.bak`
(1.4GB in my case; mind the disk).

## V1 → V2

| | V1 (archived) | V2 (this repo) |
|---|---|---|
| Installer acquisition | GitHub Releases | npm primary + GitHub Releases / opencode.ai fallback |
| Version lookup | GitHub API | `opencode.ai/update/api/latest/cli/npm` (npm / GitHub fallback) |
| Architecture service | None | Background service (`serve --service`) / `--standalone` |
| Repository | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | This repository |

## Known limitations

- **Disk usage**: keeps the current version and previous version (~530MB total; ~265MB without rollback backup).
- **Shared storage dependency**: the DNS approach requires a writable `/sdcard`; storage permission is a hard
  prerequisite, and installation/startup is refused without it.
- **Listening on 0.0.0.0**: opencode v2.4.6 on Termux misreports a port conflict due to `getifaddrs` failure;
  use a LAN IP instead (see [Background service](#listening-on-0000-fails-to-start)).
- **Supply chain**: multi-mirror cross-checks catch single-mirror tampering, not all mirrors serving the same
  tampered content; release signing is not implemented.
- **Upstream changes**: if the official npm package layout, musl linking, or resolv path length changes, the
  installer needs to follow.
- **aarch64 only**: currently supports Android ARM64 only; no x86_64 or 32-bit ARM devices.

See [SECURITY.md](SECURITY.md) for the related security analysis.
