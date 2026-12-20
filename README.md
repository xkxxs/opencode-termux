# opencode-termux

**Run official OpenCode natively on Android with Termux — one-command install, DNS repair, no root, no proot, auto update and rollback. English (default) is for global users and uses official sources only; 简体中文 is for mainland China users and uses the China mirror profile.**

**在 Android 上通过 Termux 原生运行官方 OpenCode：一键安装、DNS 探测修复、无 root / 无 proot、自动更新与回滚。English（默认）面向海外用户，仅使用官方源；简体中文面向国内用户，使用国内镜像 profile。**

[![release](https://img.shields.io/github/v/release/xkxxs/opencode-termux?label=release&color=blue)](https://github.com/xkxxs/opencode-termux/releases)
[![license](https://img.shields.io/badge/license-MIT-3fb950)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Termux%20aarch64-1f6feb)](#requirements)
[![language](https://img.shields.io/badge/language-English%20%7C%20%E4%B8%AD%E6%96%87-8957e5)](#language-and-source-profiles)

**English** | [简体中文](README.zh-CN.md)

This project installs the official OpenCode CLI **V2** (`@opencode/cli-linux-arm64-musl`) on Termux (Android ARM64) with a pure shell installer. It ships no npm package and uses a single native runtime mode: **no root, no proot**. It includes DNS probing/repair, source integrity checks, automatic rollback on failed updates, and an English/Chinese UI.

Language options map to regions and source profiles:

- **English (`en`, default) — global users (outside mainland China)**: official sources only — GitHub raw for installer/dns53/self-update, `registry.npmjs.org`, `opencode.ai`, GitHub Releases direct, `dl-cdn.alpinelinux.org`, global public DNS. No third-party mirrors are accessed.
- **简体中文 (`zh-CN`) — mainland China users**: China mirror profile — gh-proxy / jsDelivr / raw cross-checked mirrors, npm registry following your local config (e.g. npmmirror), Termux apt mirror testing, China Alpine mirrors, and China public DNS.

The English README targets global users; [README.zh-CN.md](README.zh-CN.md) targets mainland China users.

## Install in 30 seconds

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

On first interactive run the installer asks for the interface language:

```
Select language / 选择语言: [1] English  [2] 中文 [Enter=en]:
```

Press Enter to use the saved language or English. The choice is written to
`~/.config/opencode-termux/config` (respects `XDG_CONFIG_HOME`; format `lang=en` or `lang=zh-CN`).
Interactive installs also ask whether to keep a rollback backup, and in the Chinese profile ask
whether to switch Termux package mirrors automatically (default Yes; choose No to keep your
current apt sources). The English profile skips mirror switching.
After installation, `opencode` is immediately available in the current session.

Requirements: **Termux + aarch64 (ARM64)**. No root, no proot.
Default disk usage is about **530MB** (current version + one rollback copy, ~265MB each);
disabling rollback backups reduces it to about 265MB. An update needs about 900MB momentarily
(the download plus the freshly extracted binary sit next to the current version and the rollback copy).
See [Disk usage](#disk-usage).

<details>
<summary>In mainland China / can't reach GitHub? Use the China mirrors (中文 profile)</summary>

These commands pass `--lang zh-CN`, which selects the 中文 UI and the China mirror profile
(gh-proxy / jsDelivr / npmmirror and other China-accessible mirrors). You can also run the
official command above and choose `2` / 中文 at the first prompt.

```bash
# Recommended in mainland China: gh-proxy (cached for a few minutes)
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --lang zh-CN

# Alternative: jsDelivr CDN (~12h cache; new commits may be delayed)
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/install.sh) --lang zh-CN
```

See [README.zh-CN.md](README.zh-CN.md) for the Chinese-language guide.
</details>

## Screenshots

<p align="center">
  <img src="docs/assets/tablet-chat.webp" alt="OpenCode running on an Android tablet with DeepSeek and MCP" width="100%">
</p>

<p align="center">
  <img src="docs/assets/phone-welcome.webp" alt="OpenCode starting in Termux on an Android phone" width="23%">
  &nbsp;&nbsp;
  <img src="docs/assets/tablet-welcome.webp" alt="OpenCode TUI welcome screen and model selector" width="74%">
</p>

Phone portrait and tablet landscape, both running natively in Termux — no proot, no screen mirroring.

## Language and source profiles

Language priority:

`--lang` > `OPENCODE_LANG` > config file `~/.config/opencode-termux/config` > `LC_ALL` / `LC_MESSAGES` / `LANG` > English.

- Interactive installs prompt first; `--lang` and interactive choices are persisted.
- `OPENCODE_LANG` applies to the current run only (unless selected interactively or via `--lang`).
- Non-interactive installs (`--yes`) never prompt; they resolve the same order.
- The wrapper resolves the same language/config at startup and loads catalogs from `~/.local/opencode/locales/`.
- The selected language also determines the **source profile**:
  - **English (`en` → `official`)** is intended for global users outside mainland China.
  - **简体中文 (`zh-CN` → `china`)** is intended for mainland China users.

| Component | English (`en` → `official`, global) | 中文 (`zh-CN` → `china`, mainland China) |
|---|---|---|
| Installer script / dns53 / self-update | GitHub raw official URLs only | gh-proxy / jsDelivr / raw parallel mirrors + cross-check |
| OpenCode package | npm only from `registry.npmjs.org` → `opencode.ai` → GitHub Releases direct | npm follows local registry config (e.g. npmmirror) → `opencode.ai` → gh-proxy → GitHub Releases direct |
| Termux apt sources | Mirror switching skipped (keeps current/official config) | Interactive prompt (default Yes): freshness/speed probe + real `.deb` download test, then switch; choose No to keep current apt sources |
| Alpine musl runtime | `dl-cdn.alpinelinux.org` only | TUNA / Aliyun / USTC / official multiple mirrors |
| DNS probing (dns53 / check_dns) | `1.1.1.1` / `8.8.8.8` / `9.9.9.9` etc.; probes `example.com` / `www.wikipedia.org` | `223.5.5.5` / `119.29.29.29` / `114.114.114.114` etc.; probes `www.qq.com` / `www.taobao.com` |

The English profile **does not access any third-party mirror** (gh-proxy, jsDelivr, npmmirror, or China Alpine mirrors).

```bash
# Select a language and persist it in the config file
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --lang en
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --lang zh-CN

# Override for one run only
OPENCODE_LANG=en opencode
OPENCODE_LANG=zh-CN bash ~/.local/share/dns53/check_dns.sh
```

## What problems does this solve?

Running OpenCode on Android is rarely an OpenCode problem:

| Common issue | What this project does |
|---|---|
| Official installer misdetects Termux, installs glibc build, segfaults | Pins official `@opencode/cli-linux-arm64-musl`; `patchelf` only changes the interpreter |
| Android has no `/etc/resolv.conf`; musl falls back to `127.0.0.1:53` and API calls time out after 5s | Private musl loader + `/sdcard/.oc-resolv`; `dns-bootstrap` tests upstream DNS and writes working servers |
| Slow or blocked GitHub / npm / Alpine downloads (e.g. mainland China networks) | Language-driven source profiles: official-only for English (global users); multi-mirror fallback and cross-checking for Chinese (mainland China users) |
| Official auto-update replaces the patched binary with an unpatched one | Official auto-update disabled; wrapper takes over `update`: check → download → patchelf → verify → atomic swap |
| A failed update leaves a broken installation | Keeps last-good; verifies and auto-rolls back; manual `opencode --rollback` |
| Too slow to also use proot | Single native runtime mode only |
| Long tasks are killed after screen-off | Recommended keep-alive settings below; `OPENCODE_STANDALONE=1` when needed |

## Who is this for?

**Good fit:**

- You want **official** OpenCode on your phone, not third-party rebuilds
- You accept ~530MB disk usage (or ~265MB without rollback) for auto-update and rollback
- You already use Termux or can spend 5 minutes installing it
- You are in mainland China and direct GitHub/npm downloads are slow or unstable — select 中文 for the China mirror profile

**Not a fit:**

- You want the smallest possible footprint (60–70MB bionic rebuilds)
- You never want to touch a terminal and prefer a GUI app
- You need a fully reproducible supply chain — see [Security](docs/en/SECURITY.md)

## Installation

### Requirements

- Termux + aarch64 (ARM64)
- **Shared storage permission (hard requirement)** — the installer calls `termux-setup-storage`
  (two stages: Android permission dialog, then confirm `y` in Termux to create `~/storage`).
  Allow it when prompted. DNS config must live at `/sdcard/.oc-resolv`; installation/startup is
  refused without storage access.
- No root and no proot. This project keeps only the native runtime mode.

> If you deny storage permission during install, the installer exits. If you revoke it later,
> `opencode` reports missing storage permission and exits instead of running with broken DNS.

### One command

English profile uses official GitHub raw only:

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

For China mirror commands, see the China section under [Install in 30 seconds](#install-in-30-seconds) or [README.zh-CN.md](README.zh-CN.md).

> **Available immediately in the current session:** the installer creates `$PREFIX/bin/opencode`
> pointing to `~/.local/bin/opencode` (persistent symlink). If the command is still not found,
> run `exec $SHELL -l` or open a new session. Merely sending Termux to the background and
> reopening it is not a new session and does not reload `.bashrc`.

### Verify

```bash
opencode --version
bash ~/.local/share/dns53/check_dns.sh
```

The installer also reports private loader and DNS shim status at the end.

### Uninstall

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --uninstall
```

## Common commands

| Command | Purpose |
|---|---|
| `opencode` | Start; checks for updates once every 24h by default and auto-updates when newer |
| `opencode pair` | Print a one-time pairing link for browser/app connection; `--remote` exposes via OpenTunnel (note security) |
| `opencode models` | List available models |
| `opencode -c` | Continue the last session |
| `opencode -s <session-id>` | Continue a specific session |
| `opencode session list` | List sessions for the current project |
| `opencode run "..."` | Run one message non-interactively and exit |
| `opencode serve` | Start v2 API / Web service (`--service` delegates to background service) |
| `opencode-shared serve --service &` | Start a shared background service across terminals |
| `opencode --standalone` | Do not start the managed background service |
| `opencode update` | Check and update to the latest version immediately |
| `opencode update --force` | Force reinstall even if already latest |
| `opencode --rollback` | Roll back to previous version (last-good; unavailable if backups disabled / `OPENCODE_KEEP_LAST_GOOD=0`) |
| `opencode self-update` | Update the installer script itself |
| `bash ~/.local/share/dns53/check_dns.sh` | One-shot DNS diagnostics |
| `OPENCODE_LANG=en node ~/.local/share/dns53/dnsq.js example.com` | Single-host DNS resolution test |

## Download sources and verification

| Download | Strategy |
|---|---|
| Installer script, dns53 component | English profile: official GitHub raw only. Chinese profile: gh-proxy / jsDelivr / raw fetched in parallel (gh-proxy gets a timestamp to bypass cache; 25s total fetch limit), copies cross-checked: same version must have identical content |
| Termux apt sources | English profile: mirror switching skipped (keeps current/official config). Chinese profile (interactive): probes mirror freshness/speed and **verifies an actual `.deb` downloads**, tries candidates in order until one works, then runs `pkg upgrade`. Tsinghua Termux mirror removed (IPv4 403) |
| OpenCode package | **npm primary**; English profile uses `registry.npmjs.org` only; Chinese profile follows configured registry (e.g. npmmirror) and alternates npmmirror/npmjs. Falls back to **opencode.ai → gh-proxy (Chinese profile only) → GitHub Releases direct**. npm packages verified with `dist.integrity` (SHA-512); tar.gz verified with SHA-256 from opencode.ai API, then GitHub asset digest / `SHA256SUMS` |
| musl runtime libraries | English profile uses official `dl-cdn.alpinelinux.org` only; Chinese profile uses multiple Alpine mirrors, each providing a copy with at least two matching |

Every download category has integrity checks; details and limitations are in
[Architecture](docs/en/ARCHITECTURE.md#download-and-verification-strategy) and
[Security](docs/en/SECURITY.md#supply-chain-verification-boundaries).

Manual source override:

| Environment variable | Default | Effect |
|---|---|---|
| `OPENCODE_DOWNLOAD_SOURCE` | `auto` | `auto` / `npm` / `opencode` / `ghproxy` / `github`; `auto` tries npm → opencode.ai → gh-proxy (Chinese only) → GitHub |
| `OPENCODE_DOWNLOAD_MAX_TIME` | `0` | Total download time limit in seconds; `0` = unlimited, only 1KB/s × 120s stall detection applies |
| `OPENCODE_KEEP_LAST_GOOD` | `1` | Set to `0` to stop keeping the previous version (saves ~265MB and write cost; disables `--rollback`); always overrides the install-time choice |
| `OPENCODE_LANG` | unset | `en` or `zh-CN`; overrides config/per-run; wrapper and installer both honor it |

```bash
OPENCODE_DOWNLOAD_SOURCE=opencode opencode update --force
OPENCODE_DOWNLOAD_SOURCE=github opencode update --force
```

### Runtime DNS probing and repair

Android has no `/etc/resolv.conf`; musl programs fall back to `127.0.0.1:53`, where an unprivileged
app cannot listen, so DNS lookups hang until timeout (often ~5s per API call). Single approach:

1. `dns-bootstrap` probes working public DNS servers for the current network and writes `$PREFIX/etc/resolv.conf`;
2. A private copy of the musl loader rewrites the compiled-in `/etc/resolv.conf` path in place to `/sdcard/.oc-resolv`;
3. The wrapper syncs DNS config on every launch: if `$PREFIX/etc/resolv.conf` was written more than 5 minutes ago, `dns-bootstrap` re-probes the upstream DNS before the binary starts. A running session is not re-probed — restart `opencode` after switching networks.

Shared storage permission is mandatory: denying it stops installation; revoking it later makes `opencode` exit with an error.

```bash
bash ~/.local/share/dns53/check_dns.sh            # diagnostics
bash ~/.local/share/dns53/install.sh --status     # dns53 status
```

## Disk usage

`~/.local/opencode` keeps only required files:

| File | Purpose |
|---|---|
| `opencode` | Currently running version (patched, ~265MB) |
| `opencode.last-good` | Previous version for rollback (kept by default) |
| `ld-musl-aarch64.so.1` | Private musl loader (~707KB) |
| `locales/` | Language catalogs for wrapper messages (`en.sh`, `zh-CN.sh`) |

Default total is about 530MB; during an update the peak is about 900MB (the ~130MB download and the freshly
extracted ~265MB binary are held next to the current version and the rollback copy, then deleted).
Unpatched originals are not kept: patching only changes the interpreter and is idempotent; if broken,
the package is downloaded again (`opencode update --force`).

If you do not need rollback, disable the previous-version backup to save ~265MB and update I/O.
Interactive installs ask once whether to keep a rollback backup; the answer is stored in
`~/.local/opencode/.keep-last-good` and reused by future updates. Priority:

1. Environment variable `OPENCODE_KEEP_LAST_GOOD` (`0` / `false` / `no` / `off` disables)
2. `.keep-last-good` written during install
3. Default: keep

To re-enable after choosing not to keep:

```bash
rm -f ~/.local/opencode/.keep-last-good   # restore default: keep
# or rerun the installer and choose to keep
```

Temporary override:

```bash
OPENCODE_KEEP_LAST_GOOD=0 opencode update
```

When disabled, `opencode --rollback` is unavailable; smoke checks still run, and a failed update still restores the previous binary from that update's temporary directory — only the persistent previous-version copy for manual rollback is skipped.

## Keep-alive recommendations

Android may kill Termux processes after screen-off, interrupting long tasks. After installing, configure (names/paths vary by ROM):

1. **Developer options → Disable child process restrictions**: on (some devices call it "Background process limit" → "No restriction").
2. **Disable battery optimization for Termux**: Settings → Apps → Termux → Battery → Unrestricted.
3. **Allow unrestricted background activity**: App info → Battery → Unrestricted, and allow auto-start/background running.

On MIUI/HyperOS, ColorOS, OriginOS and similar ROMs, menu names differ; search for the keywords above.

## How it works (brief)

1. Fetch official `@opencode/cli-linux-arm64-musl` from npm (registry per profile); on failure fall back
   to the same version tar.gz from opencode.ai / GitHub Releases (and gh-proxy in Chinese profile).
   Every source is verified: npm uses `dist.integrity` (SHA-512); tar.gz uses SHA-256 from opencode.ai API.
2. Use `patchelf` to change **only the interpreter** to Alpine's `ld-musl-aarch64.so.1`; runtime
   libraries come from `LD_LIBRARY_PATH` (no rpath).
3. Copy the private loader and rewrite `/etc/resolv.conf` to `/sdcard/.oc-resolv`; the wrapper syncs DNS config at every launch.

Why the official installer cannot be used directly, how download verification works, and the full
update/rollback flow are in [Architecture](docs/en/ARCHITECTURE.md).

**V1 users:** V2 is an official rewrite. The V1 adaptation is archived at
[OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) (frozen).

## FAQ

| Symptom | Cause | Fix |
|---|---|---|
| `cannot execute: required file not found` | Binary interpreter missing | Rerun `bash install.sh` (repatch + rebuild private loader) |
| `Error relocating libtermux-exec-ld-preload.so: __register_atfork` | termux-exec's Bionic LD_PRELOAD hook loaded by musl | Wrapper already `unset LD_PRELOAD` |
| API requests hang ~5s / `getaddrinfo ETIMEOUT` | musl cannot read DNS config | Check `/sdcard/.oc-resolv` and storage permission; run `bash ~/.local/share/dns53/check_dns.sh` |
| `Storage permission not granted` on startup | Shared storage permission revoked; cannot write `/sdcard/.oc-resolv` | Run `termux-setup-storage` and allow; then retry (no runtime popup) |
| `-S: error while loading shared libraries` | Termux command quirk in a specific shell | Invoke by full path or re-login shell |
| glibc build segfault | Wrong non-musl build (official script misselects on Termux) | This project pins musl variant; do not run official install script directly |
| After update, `cannot execute: required file not found` | Official auto-update replaced binary with unpatched one | Wrapper disables official auto-update; rerun `opencode update --force` |
| npm down / truncated package | Single npm source unavailable | Automatically falls back to opencode.ai / gh-proxy (Chinese) / GitHub Releases; or force with `OPENCODE_DOWNLOAD_SOURCE=github opencode update` |
| Slow downloads — will it switch sources endlessly? | Slow ≠ broken | No. Only connection/HTTP/truncation/unpack/verify failures switch; 120s below 1KB/s counts as stalled. Total time unlimited by default (`OPENCODE_DOWNLOAD_MAX_TIME=seconds` to cap) |
| Wrong language chosen at install / want to switch | Language is persisted in config and drives source profile | Rerun installer and choose in step 1, or `bash install.sh --lang en` / `--lang zh-CN`, or edit `lang=` in `~/.config/opencode-termux/config`; temporary override `OPENCODE_LANG=en opencode` |
| Why doesn't English mode use China mirrors? | English profile is for global users and official-only by design | If you are in mainland China, use the Chinese profile (`--lang zh-CN`) for gh-proxy / jsDelivr / npmmirror / China Alpine mirrors |
| V1 session history | V2 migrates V1 data | Shares `~/.local/share/opencode`; history remains after upgrade |
| `opencode: command not found` after install | Current shell has not read new `.bashrc` | Normal install creates `$PREFIX/bin/opencode` symlink; otherwise `exec $SHELL -l` or new session, or rerun installer |
| Storage permission denied → install/startup fails | Storage permission is a hard prerequisite for `/sdcard/.oc-resolv` | Run `termux-setup-storage`, allow, then rerun installer/opencode |
| `pkg install` fails mentioning `resolv.conf` / `resolv-conf (--configure)` | Project writes `$PREFIX/etc/resolv.conf`; Termux's `resolv-conf` package also owns it. dpkg asks whose to use; non-tty stdin fails leaving packages unconfigured | Rerun installer (initial `repair_dpkg` step fixes it); or `dpkg --force-confdef --force-confold --configure -a`. Choose `N` (keep existing) if prompted manually |
| `pkg install` returns `403 Forbidden` / dependency install fails | Mirror index works but pool `.deb` inaccessible (e.g. Tsinghua Termux mirror IPv4 403 in Dec 2026) | Rerun installer: tests actual `.deb` and switches; Tsinghua mirror removed. Or `pkg change-repo` |
| `opencode service set hostname 0.0.0.0` hangs with `Managed service port 49374 on 0.0.0.0 is already in use` | Upstream bug: in `0.0.0.0` mode `/api/info` enumerates interfaces via `getifaddrs`, fails on Termux (HTTP 500), client thinks service not started and spawns a second process which fails to bind | Do not use `0.0.0.0`; set phone LAN IP: `opencode service stop && opencode service set hostname <IP>`; see [Architecture](docs/en/ARCHITECTURE.md#listening-on-0000-fails-to-start) |
| Terminal/console reports `failed to create terminal ENOENT ... open '.../pty/<id>/service.json'` | Built-in `opencode-pty` hardcodes Unix socket dir `/tmp/opencode-pty-<uid>`; Android `/tmp` not writable → daemon fails without `service.json` | Wrapper sets `OPENCODE_PTY_SOCKET_DIR` to writable Termux tmp; restart `opencode serve`/`opencode pair` service process after wrapper update |
| Web console "open folder" shows `native file dialogs are unsupported on web` (opencode v2.6.0 only) | v2.6.0 Web UI switched to Rune WASM and reused desktop logic treating loopback as local; browser has no native dialog. Fixed upstream in **v2.6.1** (PR #72138, issue #72134) | Upgrade: `opencode update` (or rerun installer), confirm `opencode --version` ≥ 2.6.1, restart old service process (`opencode service stop`). On 2.6.0 use non-loopback address; see [Architecture](docs/en/ARCHITECTURE.md#web-project-picker-native-file-dialogs-are-unsupported-on-web-v260-fixed-in-v261) |

## Documentation

- [Architecture](docs/en/ARCHITECTURE.md): internals, install flow, update/rollback, DNS, dns53, background service
- [Security](docs/en/SECURITY.md): threat model, supply-chain boundaries, shared storage risk, auto-update risk, reporting vulnerabilities
- 中文文档：[架构与实现细节](docs/zh-CN/ARCHITECTURE.md)、[安全说明](docs/zh-CN/SECURITY.md)

## Development and testing

Repository layout: `install.sh` is the installer (its locale and wrapper blocks are generated, see below);
`wrapper/opencode.sh` and `wrapper/opencode-shared.sh` are the wrapper sources, embedded into
`install.sh` by `tools/build-wrapper.sh`; `locales/en.sh` and `locales/zh-CN.sh` are locale catalogs
embedded into `install.sh` by `tools/build-locales.sh`; `dns53/` is the standalone DNS component;
`tests/` holds tests; English docs live in `docs/en/`, Chinese docs in `docs/zh-CN/`.

```bash
bash tools/build-locales.sh --check   # locale sync + placeholder consistency
bash tools/build-wrapper.sh --check   # wrapper sources vs embedded block
bash tests/lint.sh                    # syntax + ShellCheck (skips shellcheck if absent: pkg install shellcheck)
bash tests/unit.sh                    # unit tests in temp dirs; needs network (npm / Alpine metadata)
bash tests/integration.sh             # full install on a real device — modifies that device's real install
```

CI runs both sync checks, lint, and unit tests on every push/PR. After changing `locales/*.sh`,
run `bash tools/build-locales.sh`; after changing `wrapper/*.sh`, run `bash tools/build-wrapper.sh`
to re-embed them into `install.sh`. Never edit the generated blocks in `install.sh` by hand.

Integration test environment variables:

| Variable | Effect |
|---|---|
| `OC_TEST_STANDALONE=1` | Copy `install.sh` alone to an empty directory first (exercises fetching dns53 from mirror) |
| `OC_TEST_FULL=1` | Use interactive mode for the first step (mirror switching + `pkg upgrade`); default is `--yes` |

When changing `install.sh`, bump `SCRIPT_VERSION` at its top and `VERSION` at the repo root together.
When changing files under `dns53/`, bump `dns53/VERSION`.

## Security notes

- **Supply chain**: downloads have integrity checks, but cannot stop all mirrors serving the same tampered content or a mirror raising version + changing content; release signing is not yet implemented.
- **One-liner**: `bash <(curl …)` cannot be verified before the script arrives. If concerned, download it first, confirm the source, then run it.
- **Shared storage**: `/sdcard/.oc-resolv` can be modified by apps with "all files access". The wrapper overwrites it on every launch and API traffic uses HTTPS. Storage permission is mandatory; do not use this project if that shared-storage risk is unacceptable.
- **Automatic remote script execution**: `OPENCODE_AUTO_UPDATE_INSTALLER=1` executes remote scripts without confirmation; not recommended long-term.

Full analysis in [Security](docs/en/SECURITY.md).

## V1 → V2

| | V1 (archived) | V2 (this repo) |
|---|---|---|
| Installer acquisition | GitHub Releases | npm primary + GitHub Releases / opencode.ai fallback |
| Version lookup | GitHub API | `opencode.ai/update/api/latest/cli/npm` (npm / GitHub fallback) |
| Architecture service | none | background service (`serve --service`) / `--standalone` |
| Repository | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | this repository |

## License

MIT — see [LICENSE](LICENSE).
