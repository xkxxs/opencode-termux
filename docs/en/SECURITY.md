# Security notes

**English** | [简体中文](../zh-CN/SECURITY.md)

This document explains opencode-termux's threat model, known risks, and risk-reduction advice.
Implementation details are in [ARCHITECTURE.md](ARCHITECTURE.md).

## What this project changes

- Puts the OpenCode binary, musl loader, version files, and locale catalogs under `~/.local/opencode/`
- Generates `opencode` / `opencode-shared` wrappers in `~/.local/bin/`
- Installs the DNS component to `~/.local/share/dns53/`
- Puts musl runtime libraries in `$PREFIX/lib/musl`
- Writes `$PREFIX/etc/resolv.conf` (dns-bootstrap probe results)
- Writes `/sdcard/.oc-resolv` (the DNS config actually read by the musl loader)
- Idempotently appends PATH entries to `~/.bashrc` / `~/.zshrc`

The installer does not modify system partitions, requires no root, and installs no other software silently.
Language configuration is written to `~/.config/opencode-termux/config`; locale catalogs are written to
`~/.local/opencode/locales/`; `dns53/` and marker files go to `~/.local/opencode/`.

## Threat model

### Mitigated

| Risk | Mitigation |
|---|---|
| Truncated downloads, corrupted caches | npm verifies SHA-512 via `dist.integrity`; GitHub/opencode.ai tar.gz uses cross-source SHA-256; Alpine packages compared across mirrors; scripts compared across mirrors |
| Single mirror tampered | Requires at least two identical copies; different versions take the highest; tar.gz cross-checked with opencode.ai API SHA-256 |
| Installing without a verification value | npm without `dist.integrity` or tar.gz without SHA-256 is **not downloaded** |
| Updated binary left unpatched / unable to run | Runs `--version` before swapping in and `--version` + `run --help` after; auto-rolls back on failure (the previous binary is kept until the checks pass) |
| Process killed after screen-off | Docs give keep-alive settings; no privilege escalation involved |

### Not mitigated

| Risk | Notes |
|---|---|
| All mirrors serving the same tampered content at once | Cross-checking fails; requires release signing |
| A mirror changing content while raising the version | Same as above; signing not implemented |
| First execution of `bash <(curl …)` | Script has not arrived yet and cannot be verified; download it first instead |
| `/sdcard/.oc-resolv` rewritten by a privileged app | See below |
| Rooted device with root malware | No user-space approach can stop this |
| Upstream npm package itself poisoned | This project only does integrity checking; it does not audit upstream code |

## DNS config on shared storage

The default approach rewrites the compiled-in `/etc/resolv.conf` path in the musl loader to `/sdcard/.oc-resolv`.
This bypasses Android's read-only `/etc` and the inability of unprivileged apps to listen on port 53.

**Risk**: any app holding "all files access" (MANAGE_EXTERNAL_STORAGE) can rewrite this file and redirect
OpenCode's hostname resolution. Apps with only ordinary photo/video permissions cannot touch it.

**Scope and mitigation**:

- The wrapper overwrites the file from `$PREFIX/etc/resolv.conf` on every launch, so tampering only affects a
  launch where the file was rewritten after that sync.
- OpenCode talks to model APIs over HTTPS; even if redirected to a fake server, certificate mismatch makes it fail.
- There is no alternative runtime mode: without storage permission, installation/startup is refused. If this
  shared-storage risk is unacceptable, do not use this project.

```bash
termux-setup-storage          # grant / re-grant storage permission
bash ~/.local/share/dns53/check_dns.sh
```

## Automatic remote script execution

By default the installer script is **not** updated automatically; startup only prints a notice when a newer
version exists.

Setting `OPENCODE_AUTO_UPDATE_INSTALLER=1` executes remote scripts without confirmation. This amplifies the
"repository or mirror tampered" risk into unattended execution and is **not recommended long-term**.

```bash
# Not recommended: automatic remote script execution
OPENCODE_AUTO_UPDATE_INSTALLER=1 opencode
```

## Permission recommendations

- Install only from URLs given in this repository's README or Releases; the English profile fetches the installer
  from official GitHub raw only, while the Chinese profile may use gh-proxy / jsDelivr mirrors.
- If unsure, download `install.sh` first, inspect it, then run it (official direct example; Chinese mirrors can
  prefix with gh-proxy):

  ```bash
  curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh -o install.sh
  less install.sh
  bash install.sh
  ```

- If you do not need root, do not give Termux root.
- Storage permission is a hard prerequisite: without it the project cannot install or run.
- Run `opencode update` periodically; do not use official auto-update (it overwrites patchelf).

## Supply-chain verification boundaries

| Download | Verification | What it cannot stop |
|---|---|---|
| npm tarball | Registry `dist.integrity` (SHA-512) | Tampered registry metadata itself |
| GitHub / opencode.ai tar.gz | SHA-256 from opencode.ai API, cross-source; falls back to GitHub asset digest or `SHA256SUMS` | opencode.ai API and a mirror modified together (signing required) |
| Alpine `.apk` | Copies compared across mirrors whenever more than one is reachable (`official` profile has a single mirror; `china` has several); a single copy is accepted | All mirrors serving the same tampered content |
| Installer / dns53 | Chinese profile: gh-proxy, jsDelivr, raw cross-check; English profile: official GitHub raw single source (no cross-check) | All copies modified together, or content modified with a raised version; the English profile trusts the official GitHub source |
| One-line install command | None | Cannot verify the very first execution |

Fully solving "all mirrors tampered together" requires the maintainer to sign release files with a private key
and embed the public key in the installer. This project does not do that yet; it is a known limitation.

## Reporting security issues

Report through GitHub private vulnerability reporting; do not post exploit details in public issues:

<https://github.com/xkxxs/opencode-termux/security/advisories/new>

Please include as much as possible: device and Android version, Termux version, install method, reproduction
steps, and impact scope.
