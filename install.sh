#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# opencode-termux — 在 Termux (Android aarch64) 上一键安装官方 OpenCode CLI V2
# 方案: 官方 musl 动态链接版 + patchelf 只改 interpreter, 原生直跑 (无需 proot)
#
# 用法:
#   bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
#   bash <(curl -fsSL …/install.sh) --uninstall
#   bash <(curl -fsSL …/install.sh) --yes    # 非交互更新 (跳过 pkg upgrade 等)
#
# 安装脚本自身也有版本号 (见下方 SCRIPT_VERSION, 需与仓库根目录 VERSION 同步),
# wrapper 启动时会按 24 小时节流检查脚本更新并提示 opencode self-update。
#
# V1 vs V2:
#   官方同时通过 GitHub Releases 和 npm 发布; 本仓库 V2 以 npm 为主源,
#   GitHub Releases / opencode.ai 作为下载失败时的备选。
#   V1 版本已归档到 xkxxs/OpenCodeV1-Termux (冻结)。
#
# 原理:
#   官方 @opencode/cli-linux-arm64-musl 是动态链接 musl (非静态!),
#   Android 没有 musl 运行环境, 需从 Alpine 获取 ld-musl-aarch64.so.1
#   + libstdc++.so.6 + libgcc_s.so.1, 再用 patchelf 只改二进制的一项:
#     interpreter → ~/.local/opencode/ld-musl-aarch64.so.1 (私有 loader 副本)
#   运行库不走 rpath, 由 wrapper 用 LD_LIBRARY_PATH=$PREFIX/lib/musl 提供。
#   改 rpath 会让二进制在无 root 的 Termux 上 SIGSEGV (exit 139), 所以不做。
#
#   DNS: musl 把 "/etc/resolv.conf" 编译死在 loader 里, 而 Android 的 /etc
#   是只读的 /system/etc (没有该文件) → 回退 127.0.0.1:53 无人监听 → 超时。
#   无 root 又不能监听 53 端口。解法: 私有 loader 副本里把该字符串原地改成
#   /sdcard/.oc-resolv (够短且 App 可写), wrapper 每次启动同步真实 DNS 配置。
#   因此安装时必须拿到共享存储权限 (termux-setup-storage 两阶段, 见下)。
#   proot 只作为极端情况的兜底, 正常路径完全不使用。
# ============================================================
set -euo pipefail

# ---------- 常量 ----------
PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="${HOME:-/data/data/com.termux/files/home}"
# 安装脚本自身版本: 每次改本脚本时递增, 并同步仓库根目录的 VERSION 文件。
# wrapper 用它判断"脚本是否有更新" (只提示, 不自动执行, 见下)。
SCRIPT_VERSION="2026.12.06.1"
# 本次安装选定的 DNS 模式: sdcard (默认) / proot (无存储权限)
DNS_MODE_DEFAULT="sdcard"
OPENCODE_DIR="$HOME_DIR/.local/opencode"
REAL_BIN="$OPENCODE_DIR/opencode"
VERSION_FILE="$OPENCODE_DIR/.version"
MODE_FILE="$OPENCODE_DIR/.mode"   # native (patchelf) / proot-bind
WRAPPER_PATH="$HOME_DIR/.local/bin/opencode"
# 本脚本所在目录: 有本地仓库时优先使用仓库里的 dns53/ 组件
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd || true)"
INTERP="$PREFIX/lib/ld-musl-aarch64.so.1"
RPATH="$PREFIX/lib/musl"
# 临时目录的根: 优先 $TMPDIR (Termux 总会设置), 否则 $PREFIX/tmp —— 后者不一定存在,
# 得先建出来, 否则下面所有 mktemp 都会失败
TMP_BASE="${TMPDIR:-$PREFIX/tmp}"
mkdir -p "$TMP_BASE" 2>/dev/null || true
# 私有 loader 副本: 唯一目的是把编译死的 "/etc/resolv.conf" 原地改成
# /sdcard/.oc-resolv (Android 上无 root 唯一够短的可写路径)。系统 loader 不动。
MUSL_LOADER="$OPENCODE_DIR/ld-musl-aarch64.so.1"
RESOLV_SRC="$PREFIX/etc/resolv.conf"
RESOLV_SHIM="/sdcard/.oc-resolv"
CERT_FILE="$PREFIX/etc/tls/cert.pem"
# 官方同时通过 npm 和 GitHub Releases 分发; 本脚本以 npm 为主源
# (musl ARM64 平台包), GitHub Releases / opencode.ai 作为备选:
NPM_PKG="${NPM_PKG:-@opencode/cli-linux-arm64-musl}"
# 注意: 官方 install 脚本判定 musl 靠 /etc/alpine-release 或 ldd|grep musl,
# Termux 两个都不满足 → 它会误选 glibc 包。这里直接写死 musl 变体。
UPDATE_API="https://opencode.ai/update/api/latest/cli/npm"

# ---------- 颜色 ----------
RED='\033[0;31m'; GRN='\033[0;32m'; YEL='\033[1;33m'; BLU='\033[1;36m'; NC='\033[0m'
ok()   { echo -e "${GRN}✓${NC} $*"; }
info() { echo -e "${BLU}▸${NC} $*"; }
warn() { echo -e "${YEL}⚠${NC} $*"; }
fail() { echo -e "${RED}✗${NC} $*"; exit 1; }

# ---------- proot 兜底 (含 Bun 的 epoll_pwait2 段错误规避) ----------
# V2 是 Bun 编译的单文件二进制。Bun 在"报告的内核 >= 5.11"时会走
# epoll_pwait2, 而该 syscall 在部分内核返回 ENOSYS 时 Bun 没有兜底 →
# 空指针 → SIGSEGV (signal 11, 见 bun#32489)。表现为:
#   proot info: vpid 1: terminated with signal 11
# 解法: 用 proot -k 5.10.0 把进程看到的内核版本降到 5.10, Bun 就会退回
# epoll_pwait。副作用只是 proot 内 uname 显示 5.10。
kernel_needs_proot() {
    local maj min
    maj="$(uname -r | cut -d. -f1 | tr -dc '0-9')"
    min="$(uname -r | cut -d. -f2 | tr -dc '0-9')"
    [ -z "$maj" ] && return 1
    [ "$maj" -gt 5 ] && return 0
    if [ "$maj" -eq 5 ] && [ -n "$min" ] && [ "$min" -ge 11 ]; then return 0; fi
    return 1
}

# Bun 判断内核版本的两个来源都要伪造:
#   proot -k 5.10.0          只改 uname 系统调用
#   -b 假 osrelease 文件      改 /proc/sys/kernel/osrelease (proot -k 不管这个!)
# 只做前者没用 —— Bun 读的是 /proc 那份, 于是仍然走 epoll_pwait2 崩溃。
fake_osrelease() {
    local f="$OPENCODE_DIR/.fake-osrelease"
    mkdir -p "$OPENCODE_DIR" 2>/dev/null || return 0
    printf '5.10.0\n' >"$f" 2>/dev/null || return 0
    printf '%s' "$f"
}

# 不用 patchelf 的备选方案: 二进制保持原样, 由 proot 把 musl 运行库绑定
# 到二进制原本要找的标准路径上。只在原生直跑验证失败时兜底
# (那时的问题多半是 patchelf 把这个大二进制改坏了, 见 patch_and_verify)。
proot_bind_run() {
    local bin="$1"; shift
    local opts=() fake=""
    if kernel_needs_proot; then
        opts+=(-k 5.10.0)
        fake="$(fake_osrelease)"
        if [ -n "$fake" ] && [ -f "$fake" ]; then
            opts+=(-b "$fake:/proc/sys/kernel/osrelease")
        fi
    fi
    opts+=(-b "${INTERP}:/lib/ld-musl-aarch64.so.1")
    if [ -f "${RPATH}/libstdc++.so.6" ]; then
        opts+=(-b "${RPATH}/libstdc++.so.6:/usr/lib/libstdc++.so.6")
    fi
    if [ -f "${RPATH}/libgcc_s.so.1" ]; then
        opts+=(-b "${RPATH}/libgcc_s.so.1:/usr/lib/libgcc_s.so.1")
    fi
    if [ -f "${PREFIX}/etc/resolv.conf" ]; then
        opts+=(-b "${PREFIX}/etc/resolv.conf:/etc/resolv.conf")
    fi
    proot "${opts[@]}" env -u LD_PRELOAD "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" "$bin" "$@"
}

# ---------- 私有 musl loader + DNS shim ----------
# musl 的解析器把 "/etc/resolv.conf" 编译死在 loader 里, 而 Android 的 /etc
# 是只读的 /system/etc, 没有该文件 → 回退 127.0.0.1:53 并超时。无 root 又不能
# 监听 53 端口, 所以只改路径: 在 app 私有目录放一份 loader 副本, 把字符串
# 原地替换成 /sdcard/.oc-resolv (字符串后有 6 个 NUL 填充字节, 最长 22 字符;
# app 私有目录的路径都超过这个长度, 所以只能选 /sdcard)。系统 loader 不动。
sync_resolv_shim() {
    [ -f "$RESOLV_SRC" ] || return 0
    cmp -s "$RESOLV_SRC" "$RESOLV_SHIM" 2>/dev/null && return 0
    cp -f "$RESOLV_SRC" "$RESOLV_SHIM" 2>/dev/null || return 1
}

ensure_musl_loader() {
    local src="$INTERP" off
    [ -f "$src" ] || { warn "找不到 musl loader: $src"; return 1; }
    mkdir -p "$OPENCODE_DIR"

    # 每次安装都从系统 loader 重建私有副本: 系统的 musl 可能被重装成新版本, 旧副本会跟着过期
    # (重建只是拷 700KB 再改一处字符串, 不值得为此记版本号)。
    rm -f "$MUSL_LOADER"
    cp -f "$src" "$MUSL_LOADER" || return 1
    chmod 755 "$MUSL_LOADER"
    off=$(grep -aboF '/etc/resolv.conf' "$MUSL_LOADER" | head -1 | cut -d: -f1)
    [ -n "$off" ] || { rm -f "$MUSL_LOADER"; warn "loader 里找不到 /etc/resolv.conf 字符串"; return 1; }
    printf '%s\0' "$RESOLV_SHIM" | dd of="$MUSL_LOADER" bs=1 seek="$off" conv=notrunc 2>/dev/null || return 1
    grep -qaF "$RESOLV_SHIM" "$MUSL_LOADER" || { rm -f "$MUSL_LOADER"; return 1; }
    sync_resolv_shim || warn "写不进 $RESOLV_SHIM (存储权限?), DNS 可能不可用"
    return 0
}

# ---------- patchelf 补丁 ----------
# 只改 interpreter, 绝对不要 --set-rpath:
#   rpath + musl + Android 的组合会让这个 265MB 的 Bun 二进制一跑就 SIGSEGV
#   (exit 139; patchelf 0.19.2 / 0.19.1 都一样)。运行库改由 wrapper 用
#   LD_LIBRARY_PATH=$RPATH 提供。
# $1=二进制 $2=未打补丁的原始副本
patch_and_verify() {
    local bin="$1" orig="$2"
    cp -f "$orig" "$bin" || return 1
    patchelf --set-interpreter "$MUSL_LOADER" "$bin" 2>/dev/null || return 1
    env -u LD_PRELOAD "LD_LIBRARY_PATH=$RPATH" \
        "SSL_CERT_FILE=${SSL_CERT_FILE:-$CERT_FILE}" \
        "$bin" --version >/dev/null 2>&1 || return 1
    return 0
}

# ---------- 下载 ----------
# 官方有多个下载渠道; 本脚本按以下顺序尝试 (可用 OPENCODE_DOWNLOAD_SOURCE 覆盖):
#   auto     npm → opencode.ai → gh-proxy → GitHub 直连 (默认)
#   npm      只用 npm registry (跟随你的配置)
#   opencode 只用 opencode.ai/files/bin
#   ghproxy  只用 gh-proxy 转发的 GitHub Release
#   github   只用 GitHub Release 直连
# 慢不等于坏: 只有连接/HTTP/截断/校验失败才换源。连续 120 秒低于 1KB/s
# 视为卡死 (curl --speed-limit/--speed-time), 避免慢网被误判。
# 默认不设总时长上限; 需要可用 OPENCODE_DOWNLOAD_MAX_TIME 指定秒数。
UPDATE_API_ALL="https://opencode.ai/update/api/latest/cli"
OPENCODE_GH_PROXY="${OPENCODE_GH_PROXY:-https://gh-proxy.com}"
OPENCODE_FILES_BASE="${OPENCODE_FILES_BASE:-https://opencode.ai/files/bin}"
OPENCODE_GITHUB_RELEASES="${OPENCODE_GITHUB_RELEASES:-https://github.com/anomalyco/opencode/releases/download}"
OPENCODE_DOWNLOAD_SOURCE="${OPENCODE_DOWNLOAD_SOURCE:-auto}"
OPENCODE_DOWNLOAD_MAX_TIME="${OPENCODE_DOWNLOAD_MAX_TIME:-0}"
OPENCODE_DOWNLOAD_CONNECT_TIMEOUT="${OPENCODE_DOWNLOAD_CONNECT_TIMEOUT:-15}"
OPENCODE_DOWNLOAD_SPEED_LIMIT="${OPENCODE_DOWNLOAD_SPEED_LIMIT:-1024}"
OPENCODE_DOWNLOAD_SPEED_TIME="${OPENCODE_DOWNLOAD_SPEED_TIME:-120}"
case "$OPENCODE_DOWNLOAD_MAX_TIME" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_MAX_TIME=0 ;; esac
case "$OPENCODE_DOWNLOAD_CONNECT_TIMEOUT" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_CONNECT_TIMEOUT=15 ;; esac
case "$OPENCODE_DOWNLOAD_SPEED_LIMIT" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_SPEED_LIMIT=1024 ;; esac
case "$OPENCODE_DOWNLOAD_SPEED_TIME" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_SPEED_TIME=120 ;; esac

# 官方 API: {"channel":"latest",...,"version":"2.0.32",...}; 失败再依次用
# npm view / GitHub Release tag / update API 的 artifacts 兜底。
# 参数: $1 = 超时秒数 (默认 20)
oc_latest_version() {
    local timeout="${1:-20}" v=""
    v="$(curl -fsSL --max-time "$timeout" "$UPDATE_API" 2>/dev/null \
        | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)" || v=""
    if [ -z "$v" ]; then
        v="$(npm view @opencode/cli version --fetch-timeout=10000 --fetch-retries=0 2>/dev/null | tail -1)" || v=""
    fi
    if [ -z "$v" ]; then
        v="$(github_latest_version)" || v=""
    fi
    if [ -z "$v" ]; then
        v="$(api_artifacts_query version)" || v=""
    fi
    printf '%s' "$v"
}

# $1=版本 → 输出两个候选直连 URL (npm view 不可用时的兜底)
fallback_tarball_urls() {
    local name="${NPM_PKG##*/}" scope="${NPM_PKG%/*}"
    printf 'https://registry.npmmirror.com/%s/%s/-/%s-%s.tgz\n' "$scope" "$name" "$name" "$1"
    printf 'https://registry.npmjs.org/%s/%s/-/%s-%s.tgz\n' "$scope" "$name" "$name" "$1"
}

# $1=文件 → 输出 SHA-512 digest 的 base64, 即 npm dist.integrity 去掉 "sha512-" 后的部分。
# (hex → 二进制 → base64, 不依赖 openssl / xxd)
sha512_b64() {
    local hex
    hex="$(sha512sum "$1")" || return 1
    # shellcheck disable=SC2059  # 格式串就是数据: 把十六进制转成 \xHH 转义交给 printf
        printf "$(printf '%s' "${hex%% *}" | sed 's/../\\x&/g')" | base64 | tr -d '\n'
}

# $1=文件 $2=期望值 (sha512-<base64>, 来自 registry 的 dist.integrity) → 一致返回 0。
# 只认 sha512: 出现别的算法说明 registry 的格式变了, 宁可失败也不要放行。
verify_integrity() {
    case "$2" in sha512-*) [ "$(sha512_b64 "$1")" = "${2#sha512-}" ] ;; *) return 1 ;; esac
}

# $1=文件 → 输出 SHA-256 (hex)
sha256_of() {
    sha256sum "$1" | cut -d' ' -f1
}

# $1=文件 $2=期望的 SHA-256 (hex) → 一致返回 0
verify_sha256() {
    [ -n "$2" ] || return 1
    [ "$(sha256_of "$1")" = "$2" ]
}

# update API 的 artifacts 响应 (含各分发渠道的版本/文件/校验值), 进程内缓存一份。
_api_artifacts_cache=""
api_artifacts_json() {
    [ -n "$_api_artifacts_cache" ] && { printf '%s' "$_api_artifacts_cache"; return 0; }
    _api_artifacts_cache="$(curl -fsSL --connect-timeout 8 --max-time 20 "$UPDATE_API_ALL" 2>/dev/null)" || return 1
    [ -n "$_api_artifacts_cache" ] || return 1
    printf '%s' "$_api_artifacts_cache"
}

# 从 artifacts 响应里取 distribution=opencode 的信息。
# $1=version → 打印它的版本号; $1=asset $2=版本 → 打印 "url<TAB>sha256"。
api_artifacts_query() {
    local json mode="$1" ver="${2:-}"
    json="$(api_artifacts_json)" || return 1
    if command -v node >/dev/null 2>&1; then
        printf '%s' "$json" | node -e '
let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
  try{
    const mode=process.argv[1],ver=process.argv[2]||"";
    const j=JSON.parse(s);
    const list=(j.artifacts||[]).filter(a=>a.distribution==="opencode");
    const a=ver?list.find(x=>x.version===ver):list[0];
    if(!a)process.exit(1);
    if(mode==="version"){if(!a.version)process.exit(1);process.stdout.write(a.version);return;}
    const f=a.metadata&&a.metadata.files&&a.metadata.files["opencode-linux-arm64-musl.tar.gz"];
    if(!f||!f.url||!f.sha256)process.exit(1);
    process.stdout.write(f.url+"\t"+f.sha256);
  }catch(e){process.exit(1);}
});' "$mode" "$ver"
        return $?
    fi
    if [ "$mode" = "version" ]; then
        printf '%s' "$json" | sed -n 's/.*"distribution":"opencode"[^}]*"version":"\([^"]*\)".*/\1/p' | head -1
    else
        printf '%s' "$json" | sed -n 's/.*"opencode-linux-arm64-musl\.tar\.gz":{"url":"\([^"]*\)","sha256":"\([^"]*\)".*/\1\t\2/p' | head -1
    fi
}

# GitHub Release 的最新版本 (tag 去掉前缀 v)
github_latest_version() {
    curl -fsSL --connect-timeout 8 --max-time 20 \
        -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/anomalyco/opencode/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name":[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -1
}

# $1=版本 → GitHub Release 里 arm64-musl 资产的 SHA-256。
# 优先 opencode.ai API (跨源校验), 其次 GitHub asset digest, 最后同源 SHA256SUMS。
github_asset_sha256() {
    local ver="$1" out="" sha=""
    out="$(api_artifacts_query asset "$ver" 2>/dev/null)" || out=""
    IFS=$'\t' read -r _ sha <<< "$out"
    if [ -z "$sha" ]; then
        out="$(curl -fsSL --connect-timeout 8 --max-time 20 \
            -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/anomalyco/opencode/releases/tags/v$ver" 2>/dev/null)" || out=""
        if [ -n "$out" ]; then
            if command -v node >/dev/null 2>&1; then
                sha="$(printf '%s' "$out" | node -e '
let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
  try{const j=JSON.parse(s);const a=(j.assets||[]).find(x=>x.name==="opencode-linux-arm64-musl.tar.gz");
  if(!a)process.exit(1);const d=(a.digest||"").replace(/^sha256:/,"");
  if(!d)process.exit(1);process.stdout.write(d);}catch(e){process.exit(1);}
});' 2>/dev/null)" || sha=""
            else
                sha="$(printf '%s' "$out" | tr -d '\n' \
                    | sed -n 's/.*"name":"opencode-linux-arm64-musl\.tar\.gz"[^}]*"digest":"sha256:\([0-9a-f]*\)".*/\1/p' | head -1)"
            fi
        fi
    fi
    if [ -z "$sha" ]; then
        for out in \
            "$OPENCODE_GH_PROXY/https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS" \
            "https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS"; do
            out="$(curl -fsSL --connect-timeout 8 --max-time 20 "$out" 2>/dev/null)" || continue
            sha="$(printf '%s\n' "$out" | awk '$2=="opencode-linux-arm64-musl.tar.gz"{print $1; exit}')"
            [ -n "$sha" ] && break
        done
    fi
    [ -n "$sha" ] || return 1
    printf '%s' "$sha"
}

# $1=版本 → 输出 "tarball URL<TAB>integrity" 两项。
# 先问 npm (跟随你配置的 registry); npm 不可用时直接问 registry 的版本元数据。
# 取不到 integrity 返回 1: 没有校验值就不下载。
npm_dist_meta() {
    local ver="$1" out="" tarball="" integ="" reg="" scope="" name=""
    out="$(npm view "$NPM_PKG@$ver" dist.tarball dist.integrity 2>/dev/null)" || out=""
    tarball="$(printf '%s\n' "$out" | sed -n "s/^dist\.tarball = '\(.*\)'$/\1/p" | head -1)"
    integ="$(printf '%s\n' "$out" | sed -n "s/^dist\.integrity = '\(.*\)'$/\1/p" | head -1)"
    if [ -z "$integ" ]; then
        # scoped 包名在 URL 里要转义: @opencode/cli-… → @opencode%2fcli-…
        scope="${NPM_PKG%%/*}"; name="${NPM_PKG#*/}"
        for reg in "$(npm config get registry 2>/dev/null)" https://registry.npmmirror.com https://registry.npmjs.org; do
            case "$reg" in http://*|https://*) ;; *) continue ;; esac
            reg="${reg%/}"
            out="$(curl -fsSL --connect-timeout 8 --max-time 20 "$reg/$scope%2f$name/$ver" 2>/dev/null)" || continue
            tarball="$(printf '%s' "$out" | sed -n 's/.*"tarball":"\([^"]*\)".*/\1/p' | head -1)"
            integ="$(printf '%s' "$out" | sed -n 's/.*"integrity":"\([^"]*\)".*/\1/p' | head -1)"
            [ -n "$integ" ] && break
        done
    fi
    [ -n "$integ" ] || return 1
    printf '%s\t%s\n' "$tarball" "$integ"
}

# 一次 curl; $1=URL $2=输出文件 $3=1 时断点续传。
# 不设总超时 (OPENCODE_DOWNLOAD_MAX_TIME=0); 1KB/s 连续 120 秒才中止。
curl_fetch() {
    local url="$1" out="$2" resume="${3:-0}"
    local -a args=(-fSL --progress-bar
        --connect-timeout "$OPENCODE_DOWNLOAD_CONNECT_TIMEOUT"
        --speed-limit "$OPENCODE_DOWNLOAD_SPEED_LIMIT"
        --speed-time "$OPENCODE_DOWNLOAD_SPEED_TIME")
    [ "$OPENCODE_DOWNLOAD_MAX_TIME" != "0" ] && args+=(--max-time "$OPENCODE_DOWNLOAD_MAX_TIME")
    [ "$resume" = "1" ] && args+=(-C -)
    curl "${args[@]}" "$url" -o "$out"
}

# 单个源: 同源最多试 2 次 (第二次续传), 再校验。
# 返回 0=成功; 1=网络/HTTP 失败 (保留已下载部分); 2=校验失败 (文件已删)。
# $1=URL $2=输出文件 $3=npm|tar $4=期望值 $5=是否续传
download_one() {
    local url="$1" out="$2" kind="$3" want="$4" resume="${5:-0}" i rc=0
    for i in 1 2; do
        curl_fetch "$url" "$out" "$resume"
        rc=$?
        if [ "$rc" -eq 0 ]; then
            if [ "$kind" = "npm" ]; then
                verify_integrity "$out" "$want" || rc=2
            else
                verify_sha256 "$out" "$want" || rc=2
            fi
            if [ "$rc" -eq 0 ]; then
                # 校验值对得上也可能不是能解开的 tar.gz (源站返回了别的东西),
                # 先列一遍目录, 免得装到一半才发现解压失败
                if tar tzf "$out" >/dev/null 2>&1; then return 0; fi
                echo "!! 解包失败, 丢弃并换源: $url" >&2
                rm -f "$out"
                return 2
            fi
            echo "!! 校验失败 ($kind), 丢弃并换源: $url" >&2
            rm -f "$out"
            return 2
        fi
        echo "!! 下载失败 (第 $i 次): $url" >&2
        if [ -s "$out" ]; then resume=1; else resume=0; fi
        [ "$i" -lt 2 ] && sleep 1
    done
    return 1
}

# $1=版本 $2=输出文件: 按源顺序下载并校验; 成功返回 0。
# npm 用 dist.integrity (SHA-512); tar.gz 用 SHA-256 (优先跨源 API 值)。
download_opencode_pkg() {
    local ver="$1" out="$2" src="$OPENCODE_DOWNLOAD_SOURCE"
    local meta="" url="" alt="" integ="" sha="" x="" kind="" u="" want="" rc=0
    local prev_kind="" resume=0
    local -a npm_urls=() tar_urls=() plan=()

    if [ "$src" = "auto" ] || [ "$src" = "npm" ]; then
        if meta="$(npm_dist_meta "$ver")"; then
            IFS=$'\t' read -r url integ <<< "$meta"
            if [ -n "$url" ]; then
                case "$url" in
                    *registry.npmjs.org*)     alt="${url/registry.npmjs.org/registry.npmmirror.com}"
                                              npm_urls+=("$alt" "$url") ;;
                    *registry.npmmirror.com*) alt="${url/registry.npmmirror.com/registry.npmjs.org}"
                                              npm_urls+=("$url" "$alt") ;;
                    *) npm_urls+=("$url") ;;
                esac
            fi
            while read -r x; do npm_urls+=("$x"); done < <(fallback_tarball_urls "$ver")
        fi
    fi

    if [ "$src" != "npm" ]; then
        if sha="$(github_asset_sha256 "$ver")" && [ -n "$sha" ]; then
            local oc_url="$OPENCODE_FILES_BASE/$ver/opencode-linux-arm64-musl.tar.gz"
            local gh_url="$OPENCODE_GITHUB_RELEASES/v$ver/opencode-linux-arm64-musl.tar.gz"
            local px_url="$OPENCODE_GH_PROXY/$gh_url"
            case "$src" in
                opencode) tar_urls+=("$oc_url") ;;
                ghproxy)  tar_urls+=("$px_url") ;;
                github)   tar_urls+=("$gh_url") ;;
                *)        tar_urls+=("$oc_url" "$px_url" "$gh_url") ;;
            esac
        fi
    fi

    for u in "${npm_urls[@]}"; do plan+=("npm"$'\t'"$u"$'\t'"$integ"); done
    for u in "${tar_urls[@]}"; do plan+=("tar"$'\t'"$u"$'\t'"$sha"); done

    if [ "${#plan[@]}" -eq 0 ]; then
        echo "!! 没有可用的下载源 (版本 $ver): npm 元数据与 GitHub 资产都取不到" >&2
        echo "   请切换网络（Wi-Fi / 移动数据）后重试" >&2
        return 1
    fi

    for x in "${plan[@]}"; do
        IFS=$'\t' read -r kind u want <<< "$x"
        if [ "$kind" != "$prev_kind" ]; then
            rm -f "$out"
            resume=0
        fi
        prev_kind="$kind"
        download_one "$u" "$out" "$kind" "$want" "$resume"
        rc=$?
        [ "$rc" -eq 0 ] && return 0
        if [ "$rc" -eq 1 ] && [ -s "$out" ]; then resume=1; else resume=0; fi
    done

    rm -f "$out" 2>/dev/null || true
    echo "!! 所有下载源均不可用或连续 ${OPENCODE_DOWNLOAD_SPEED_TIME} 秒低于 $((OPENCODE_DOWNLOAD_SPEED_LIMIT / 1024))KB/s" >&2
    echo "   请切换网络（Wi-Fi / 移动数据）后重试" >&2
    return 1
}

# ---------- dpkg / apt ----------
# 本项目的 dns-bootstrap 会写 $PREFIX/etc/resolv.conf, 而 Termux 的 resolv-conf 包也管这个路径
# (glib / c-ares 等升级时会把它顺带装上)。于是升级到带这个包的版本时, dpkg 会停下来问
# "resolv.conf 用谁的":
#   - 设了 DEBIAN_FRONTEND=noninteractive 也照样问 (Termux 的 dpkg 实测如此);
#   - stdin 不是终端 (ssh / 自动化) 时直接报错退出, 把 resolv-conf 留在"已解包未配置",
#     之后每次 pkg install 都会再卡在这里。
# 所以本脚本里凡是会跑 dpkg 的命令都带上这两个选项: 静默保留现有文件。
DPKG_KEEP=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
pkg_install() { pkg install -y "${DPKG_KEEP[@]}" "$@"; }

# 把之前被卡住的包补配置完 (没有则什么都不做)。旧版安装器留下的正是这种状态。
repair_dpkg() {
    local out
    out="$(dpkg --force-confdef --force-confold --configure -a 2>&1)" || true
    if [ -n "$out" ]; then
        info "有软件包之前没配置完 (多半是 resolv.conf 的归属问题), 已补上并保留了现有文件:"
        printf '%s\n' "$out" | sed 's/^/    /'
    fi
}

# ---------- 环境检查 ----------
check_environment() {
    if [ "$(uname -o 2>/dev/null || true)" != "Android" ] && [ ! -x "$PREFIX/bin/pkg" ]; then
        fail "此脚本仅支持 Termux (Android)。普通 Linux 请直接: curl -fsSL https://opencode.ai/install | bash"
    fi
    [ "$(uname -m)" = "aarch64" ] || fail "仅支持 aarch64 (ARM64) 架构, 当前: $(uname -m)"
    command -v curl >/dev/null || { info "安装 curl…"; pkg_install curl; }
    info "环境检查通过 (Termux aarch64)"
}

# ---------- 镜像源适配 ----------
# 刚装的 Termux 默认官方源, 国内经常慢/不可达。本函数对候选源逐个探测 + 测速,
# 再按"新鲜度优先、速度兜底"选一个自动切换 (幂等; 切换后 apt update 失败会回滚)。
#
# 排序规则 —— 每一条都是实测踩出来的:
#   1) 可用性: HTTP 200 **且 Release 里能解析出 Date: 字段**
#      华为云是反例: /termux/... 路径下 Release 与 Packages 都返回 200, 内容却是
#      一个 12KB 的 HTML 页面。只校验状态码的话它会被算进候选。
#   2) 绝对陈旧: Release 日期距今超过 MIRROR_MAX_AGE 的直接判废。
#      腾讯云实测停留在 4 个月前 (2831 包 vs 官方 3009 包, python 3.13 vs 3.14)。
#   3) 新鲜度优先: Release 日期落后"最新的那个候选"超过 MIRROR_FRESH_GRACE 就不要。
#      实测 2026-10-19 —— 快慢和新鲜度并不一致:
#        官方/清华      python 3.14.8   nodejs 26.4.0-1   patchelf 0.19.2
#        中科大/阿里云  python 3.14.6-1 (其余同上)
#        腾讯云         python 3.13.13  nodejs 26.3.1    patchelf 0.19.0
#      只看速度很容易切到一个包版本偏旧的源。
#   4) 落在宽限窗口内的多个候选 → 选最快的。
MIRROR_FRESH_GRACE="${MIRROR_FRESH_GRACE:-43200}"   # 12 小时
MIRROR_MAX_AGE="${MIRROR_MAX_AGE:-2592000}"         # 30 天

# $1=Release 文件路径 → 输出 Unix 时间戳; 解析不出返回非零
release_ts() {
    local d
    d=$(awk -F': ' '/^Date: /{print $2; exit}' "$1" 2>/dev/null) || d=""
    [ -n "$d" ] || return 1
    date -d "$d" +%s 2>/dev/null || return 1
}

fix_mirror() {
    local sources_file="$PREFIX/etc/apt/sources.list"
    [ -f "$sources_file" ] || { warn "未找到 apt 源文件, 跳过镜像适配"; return; }

    # 候选: "显示名 base URL" (路径各不相同, 已逐个实测 HTTP 200)
    local candidates=(
        "官方 https://packages.termux.dev/apt/termux-main"
        "清华 https://mirrors.tuna.tsinghua.edu.cn/termux/apt/termux-main"
        "中科大 https://mirrors.ustc.edu.cn/termux/apt/termux-main"
        "阿里云 https://mirrors.aliyun.com/termux/termux-main"
        "北大 https://mirrors.pku.edu.cn/termux/termux-main"
        "南科大 https://mirrors.sustech.edu.cn/termux/apt/termux-main"
        "南阳理工 https://mirror.nyist.edu.cn/termux/apt/termux-main"
    )

    local work entry name url code ts age t1 t2 t i cut
    work=$(mktemp -d "$TMP_BASE/mirror.XXXXXX")
    # shellcheck disable=SC2064
    trap "rm -rf '$work'" RETURN

    local now n=0 newest=0
    local -a NAMES=() URLS=() TIMES=() STAMPS=()
    now=$(date +%s)

    for entry in "${candidates[@]}"; do
        name="${entry%% *}"
        url="${entry##* }"
        code=$(curl -s -o "$work/rel" -w '%{http_code}' \
            --connect-timeout 5 --max-time 15 "$url/dists/stable/Release" 2>/dev/null) || code=000
        if [ "$code" != "200" ]; then
            info "跳过 $name (Release HTTP $code)"
            continue
        fi
        # 关键在于必须解析得出 Date —— 挡掉返回 HTML 却给 200 的假源
        ts=$(release_ts "$work/rel") || {
            info "跳过 $name (Release 里没有 Date 字段 —— 多半是个返回网页的假源)"
            continue
        }
        age=$(( now - ts ))
        if [ "$age" -gt "$MIRROR_MAX_AGE" ]; then
            info "跳过 $name (同步于 $(( age / 86400 )) 天前, 太陈旧)"
            continue
        fi
        t1=$(curl -s -o /dev/null -w '%{time_total}' \
            --connect-timeout 5 --max-time 15 "$url/dists/stable/Release" 2>/dev/null) || t1=999
        t2=$(curl -s -o /dev/null -w '%{time_total}' \
            --connect-timeout 5 --max-time 15 "$url/dists/stable/Release" 2>/dev/null) || t2=999
        t=$(printf '%s\n%s\n' "$t1" "$t2" | sort -n | head -1)
        info "候选 $name: ${t}s, 同步于 $(( age / 3600 )) 小时前"
        [ "$ts" -gt "$newest" ] && newest=$ts
        NAMES+=("$name"); URLS+=("$url"); TIMES+=("$t"); STAMPS+=("$ts")
        n=$(( n + 1 ))
    done

    if [ "$n" -eq 0 ]; then
        warn "所有候选源都不可用, 保持当前配置 (可手动: pkg change-repo)"
        return
    fi

    # 只保留"新鲜度落在宽限窗口内"的, 再从中选最快的
    local best_name="" best_url="" best_t=999999 best_ts=0
    cut=$(( newest - MIRROR_FRESH_GRACE ))
    i=0
    while [ "$i" -lt "$n" ]; do
        if [ "${STAMPS[$i]}" -ge "$cut" ]; then
            t="${TIMES[$i]}"
            if [ -z "$best_url" ] || awk "BEGIN{exit !($t < $best_t)}"; then
                best_name="${NAMES[$i]}"; best_url="${URLS[$i]}"; best_t="$t"; best_ts="${STAMPS[$i]}"
            fi
        fi
        i=$(( i + 1 ))
    done

    if [ -z "$best_url" ]; then
        warn "候选源的同步时间都超出宽限窗口, 保持当前配置"
        return
    fi
    ok "选定源: $best_name (${best_t}s, 同步于 $(( (now - best_ts) / 3600 )) 小时前)"

    # 当前已是选定源 → 不动
    if grep -qF "$best_url" "$sources_file" 2>/dev/null; then
        ok "当前源已是选定源, 无需切换"
        return
    fi

    # 备份用固定文件名: 每次切换都覆盖同一份, 不会越攒越多 (以前带时间戳, 装一次多一个)
    local backup="$sources_file.opencode-termux.bak"
    cp "$sources_file" "$backup"
    warn "切换源: $(grep -oE 'https://[^ ]+' "$sources_file" | head -1) → $best_name"
    {
        echo "# 由 install.sh 自动切换 (选定: $best_name ${best_t}s, Release $(( (now - best_ts) / 3600 )) 小时前)"
        echo "deb $best_url stable main"
    } > "$sources_file"

    if DEBIAN_FRONTEND=noninteractive apt update -y >/dev/null 2>&1; then
        ok "apt update 成功 ($best_name), 原配置备份: $(basename "$backup")"
    else
        warn "apt update 失败, 已自动回滚到原配置"
        cp "$backup" "$sources_file"
        DEBIAN_FRONTEND=noninteractive apt update -y >/dev/null 2>&1 || true
    fi
}

upgrade_packages() {
    info "更新软件包索引并升级全部软件包…"
    info "提示: 全新 Termux 首次升级可能耗时数分钟 (下载量大), 请耐心等待, 不要打断"
    if DEBIAN_FRONTEND=noninteractive pkg upgrade -y "${DPKG_KEEP[@]}"; then
        ok "软件包已是最新"
    else
        warn "pkg upgrade 未完全成功, 请稍后重试 (pkg upgrade -y)"
    fi
}


# ---------- 依赖 ----------
# 原生方案只需要 patchelf (改 interpreter) + nodejs (dns-bootstrap 探测 DNS)。
# 不需要 root, 也不需要 proot —— proot 只在极端情况下自动兜底。
install_dependencies() {
    local need=()
    command -v patchelf >/dev/null || need+=(patchelf)
    command -v node >/dev/null || need+=(nodejs-lts)
    command -v npm >/dev/null || need+=(nodejs-lts)
    command -v curl >/dev/null || need+=(curl)
    if [ ${#need[@]} -gt 0 ]; then
        info "安装依赖: ${need[*]}"
        pkg_install "${need[@]}" || fail "依赖安装失败, 请先手动执行 pkg update && pkg upgrade"
    else
        ok "依赖已就绪 (patchelf $(patchelf --version 2>/dev/null | grep -oE '[0-9.]+'), node $(node --version))"
    fi
}

# 仅在没有存储权限、需要 DNS 降级时安装 (默认安装不引入 proot)。
ensure_proot() {
    command -v proot >/dev/null 2>&1 && return 0
    info "无存储权限 → 安装 proot 作为 DNS 降级路径…"
    if pkg_install proot >/dev/null 2>&1; then
        ok "proot 已安装"
        return 0
    fi
    warn "proot 安装失败, 无法启用 DNS 降级 (可稍后手动 pkg install proot)"
    return 1
}

# ---------- musl 运行库 (Alpine) ----------
# ---------- Alpine 源: 动态版本 + 多镜像回退 ----------
# 不能硬编码 apk 版本号: Alpine 的 edge 是滚动分支, 旧版本会被直接轮掉
# (musl-1.2.6-r2 在 edge 已经 404 了), 所以固定用 latest-stable 分支,
# 并从 APKINDEX.tar.gz (解压出来是纯文本索引) 取当前版本号。
ALPINE_MIRRORS=(
    "https://mirrors.tuna.tsinghua.edu.cn/alpine/latest-stable/main/aarch64"
    "https://mirrors.aliyun.com/alpine/latest-stable/main/aarch64"
    "https://mirrors.ustc.edu.cn/alpine/latest-stable/main/aarch64"
    "https://dl-cdn.alpinelinux.org/alpine/latest-stable/main/aarch64"
)

apk_mirror_host() { local h="${1#https://}"; printf '%s' "${h%%/*}"; }

# $1=索引保存路径; 成功后把选中的镜像放进 ALPINE_BASE
alpine_select_mirror() {
    local m
    for m in "${ALPINE_MIRRORS[@]}"; do
        if curl -fsSL --connect-timeout 8 --max-time 30 "$m/APKINDEX.tar.gz" -o "$1"; then
            ALPINE_BASE="$m"
            ok "Alpine 镜像: $(apk_mirror_host "$m")"
            return 0
        fi
        warn "镜像不可用: $(apk_mirror_host "$m")"
    done
    fail "所有 Alpine 镜像都取不到 APKINDEX (网络问题?)"
}

# 输出 APKINDEX 文本 (纯文本索引)。两种解压方式都试: 某些 tar 不认 apk 的
# 扩展头会报错退出, 那就先用 gzip 解开再喂给 tar。
# 注意: 不能让 set -e 因为 pipeline 非零而"静默"退出 —— 曾出现过
# "没有任何报错、脚本直接结束" 的情况。awk 打完就 exit, tar 会收到
# SIGPIPE(141), 在 pipefail 下整条 pipeline 非零, 所以一律用 `|| true`:
# 已经捕获的输出不会丢, 只吃掉非零退出码。
apk_index_text() {
    local idx="$1" out=""
    out="$( { tar -xzOf "$idx" APKINDEX 2>/dev/null || true; } )" || true
    [ -n "$out" ] || out="$( { gzip -dc "$idx" 2>/dev/null || true; } | tar -xOf - APKINDEX 2>/dev/null || true)" || true
    printf '%s\n' "$out"
}

# $1=索引路径 $2=包名 → 当前版本号; 解析失败则输出空串。
alpine_version() {
    apk_index_text "$1" | awk -F: -v p="$2" '$1=="P" && $2==p {on=1; next} on && $1=="V" {print $2; exit}' || true
}

# $1=索引路径 $2=包名 $3=输出文件
# 每个镜像各取一份再比对 (与 pick_consistent_copy 同一思路): 镜像出错或被改动时,
# 它给的副本会与别的镜像不同。做法:
#   全部一致 → 采用; 出现不一致 → 取"至少两份相同"的那一份;
#   没有任何两份相同 → 无法判断, 放弃。
# 局限: 所有镜像都返回同一份被改过的包时发现不了, 那需要校验 Alpine 的签名, 暂未做。
# (索引里的 C: 校验值是 apk 工具自己的算法, 不是包文件的普通摘要, 这里算不出来)
alpine_fetch_apk() {
    local idx="$1" pkg="$2" out="$3" ver="" m i j n best_n=0 best_i=-1
    local -a SUMS=()
    ver="$(alpine_version "$idx" "$pkg")" || true
    if [ -z "$ver" ]; then
        warn "解析 $pkg 版本号失败, 下面是 tar 的真实输出:"
        tar -xzOf "$idx" APKINDEX >/dev/null || true
        fail "无法从 APKINDEX 解析 $pkg 的版本号"
    fi
    # 版本号来自 alpine_select_mirror 选中的镜像, 优先从同一镜像取, 保证索引与包一致
    local mirrors=()
    [ -n "${ALPINE_BASE:-}" ] && mirrors+=("$ALPINE_BASE")
    for m in "${ALPINE_MIRRORS[@]}"; do
        [ "$m" = "${ALPINE_BASE:-}" ] && continue
        mirrors+=("$m")
    done
    # 最多取 3 份: 够分出"多数派"了, 不必把每个镜像都问一遍
    i=0
    for m in "${mirrors[@]}"; do
        if curl -fsSL --connect-timeout 10 --max-time 60 "$m/$pkg-$ver.apk" -o "$out.$i"; then
            SUMS+=("$(sha256sum "$out.$i" | cut -d' ' -f1)")
            i=$((i + 1))
        else
            warn "$pkg-$ver.apk 下载失败: $(apk_mirror_host "$m")"
        fi
        [ "$i" -ge 3 ] && break
    done
    [ "$i" -gt 0 ] || fail "$pkg.apk 下载失败 (已试 ${#mirrors[@]} 个镜像)"
    for ((i = 0; i < ${#SUMS[@]}; i++)); do
        n=0
        for ((j = 0; j < ${#SUMS[@]}; j++)); do
            [ "${SUMS[$j]}" = "${SUMS[$i]}" ] && n=$((n + 1))
        done
        if [ "$n" -gt "$best_n" ]; then best_n="$n"; best_i="$i"; fi
    done
    if [ "$best_n" -lt "${#SUMS[@]}" ]; then
        warn "$pkg-$ver.apk 各镜像内容不一致 (${#SUMS[@]} 份里 ${best_n} 份相同)"
        if [ "$best_n" -lt 2 ]; then
            rm -f "$out".[0-9]*
            fail "无法判断哪一份 $pkg-$ver.apk 是对的, 已放弃"
        fi
    fi
    info "$pkg-$ver.apk (取到 ${#SUMS[@]} 份, ${best_n} 份一致)"
    mv -f "$out.$best_i" "$out"
    rm -f "$out".[0-9]*
}

# 需要: ld-musl-aarch64.so.1 + libstdc++.so.6 + libgcc_s.so.1
# 已存在则跳过 (幂等)
install_musl_libs() {
    if [ -x "$INTERP" ] && [ -f "$RPATH/libstdc++.so.6" ] && [ -f "$RPATH/libgcc_s.so.1" ]; then
        ok "musl 运行库已就绪 (ld-musl + libstdc++ + libgcc)"
        return
    fi

    local work idx
    work=$(mktemp -d "$TMP_BASE/musl.XXXXXX")
    idx="$work/APKINDEX.tar.gz"
    alpine_select_mirror "$idx"

    info "获取 musl 动态链接器 (Alpine musl 包)…"
    alpine_fetch_apk "$idx" musl "$work/musl.apk"
    (cd "$work" && tar xzf musl.apk) || fail "musl.apk 解压失败"
    [ -f "$work/lib/ld-musl-aarch64.so.1" ] || fail "musl.apk 内容异常"
    cp "$work/lib/ld-musl-aarch64.so.1" "$PREFIX/lib/"
    chmod +x "$PREFIX/lib/ld-musl-aarch64.so.1"
    ok "ld-musl-aarch64.so.1 已安装"

    info "获取 C++ 运行库 (Alpine libgcc + libstdc++)…"
    mkdir -p "$RPATH"
    alpine_fetch_apk "$idx" libgcc "$work/libgcc.apk"
    alpine_fetch_apk "$idx" "libstdc++" "$work/libstdcxx.apk"
    (cd "$work" && tar xzf libgcc.apk && tar xzf libstdcxx.apk) || fail "C++ 库解压失败"
    cp "$work/usr/lib/libgcc_s.so.1" "$RPATH/"
    # Alpine 的 libstdc++ 版本号会变 (6.0.32 / 6.0.34 …), 不能硬编码:
    # 取目录里匹配 libstdc++.so.6.* 的真实文件, 再按惯用名 libstdc++.so.6 安装一份
    local so_real=""
    for so_real in "$work/usr/lib/libstdc++.so.6".*; do :; done
    [ -f "$so_real" ] || so_real="$work/usr/lib/libstdc++.so.6"
    [ -f "$so_real" ] || fail "libstdc++.apk 内容异常 (找不到 libstdc++.so.6)"
    cp "$so_real" "$RPATH/libstdc++.so.6"
    cp "$so_real" "$RPATH/$(basename "$so_real")"
    chmod +x "$RPATH/libstdc++.so.6" "$RPATH/$(basename "$so_real")" "$RPATH/libgcc_s.so.1"
    rm -rf "$work"
    ok "C++ 运行库已安装到 $RPATH"
}

# ---------- dns53 独立组件 ----------
# dns53 (musl 程序的 DNS 兜底) 不再内嵌在本脚本、也不再写入任何 agent 目录,
# 而是作为独立组件安装到 ~/.local/share/dns53, 源码与安装器见仓库 dns53/。
# 其他 agent 可复用同一目录, 也可直接运行:
#   bash ~/.local/share/dns53/install.sh
DNS53_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/dns53"
DNS53_RAW_BASES=(
    # gh-proxy 缓存约几分钟; jsDelivr 约 12 小时; raw 实时但国内网络不稳定
    "https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/dns53"
    "https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/dns53"
    "https://raw.githubusercontent.com/xkxxs/opencode-termux/main/dns53"
)
DNS53_FILES=(install.sh VERSION root.sh dns53.js dns-bootstrap.js dnsq.js check_dns.sh dns53-aaaa)

# ---------- 多镜像交叉比对 ----------
# 安装脚本和 dns53 组件都经第三方镜像分发 (gh-proxy / jsDelivr), 任何一个镜像都能改内容。
# 低成本的防护: 把各镜像给的副本放在一起比 ——
#   版本号相同的副本, 内容哈希必须一致, 否则拒绝 (镜像被篡改, 或缓存出了半截文件);
#   版本号不同是常态 (jsDelivr 缓存约 12 小时, 新提交后它还是旧版), 取版本最高的那份。
# 局限: 挡不住"改内容的同时把版本号也抬高"的镜像, 只防缓存损坏和不动版本号的篡改;
# 真正的防线是签名校验, 本项目暂未做。
# stdin: 每行 "版本 哈希 路径" (每个可达镜像一份副本) → 标准输出打印应采用的路径。
# 返回: 0 = 已交叉比对通过; 1 = 内容不一致 (拒绝); 2 = 只有一份副本, 无从比对。
pick_consistent_copy() {
    local -a V=() S=() P=()
    local ver sha path top="" chosen="" want="" i n=0
    while read -r ver sha path; do V+=("$ver"); S+=("$sha"); P+=("$path"); done
    [ "${#V[@]}" -gt 0 ] || return 1
    top="$(printf '%s\n' "${V[@]}" | sort -V | tail -1)"
    for i in "${!V[@]}"; do
        [ "${V[$i]}" = "$top" ] || continue
        n=$((n + 1))
        if [ -z "$chosen" ]; then
            chosen="${P[$i]}"; want="${S[$i]}"
        elif [ "${S[$i]}" != "$want" ]; then
            echo "!! 版本 $top 在不同镜像上内容不一致, 已拒绝 (镜像被篡改或缓存损坏)" >&2
            return 1
        fi
    done
    printf '%s' "$chosen"
    [ "$n" -ge 2 ] || return 2
}

# $1=目标目录: 逐个镜像各取一份完整副本, 交叉比对后把选中的那份放进去。
# 全部镜像都取不到返回 1。会多花一两个小请求, 换来不被单个镜像牵着走。
fetch_dns53_payload() {
    local dst="$1" base f d i all
    local work choice="" rc=0 k
    local -a VERS=() SHAS=() DIRS=()
    work="$(mktemp -d "$TMP_BASE/dns53-src.XXXXXX")" || return 1
    i=0
    for base in "${DNS53_RAW_BASES[@]}"; do
        d="$work/$i"; i=$((i + 1)); all=1
        mkdir -p "$d"
        for f in "${DNS53_FILES[@]}"; do
            curl -fsSL --connect-timeout 5 --max-time 60 "$base/$f" -o "$d/$f" 2>/dev/null || { all=0; break; }
        done
        if [ "$all" = 1 ] && [ -n "$(tr -d '[:space:]' <"$d/VERSION")" ]; then
            VERS+=("$(tr -d '[:space:]' <"$d/VERSION")")
            SHAS+=("$(cat "$d"/* | sha256sum | cut -d' ' -f1)")
            DIRS+=("$d")
        else
            rm -rf "$d"
        fi
    done
    if [ "${#DIRS[@]}" -eq 0 ]; then rm -rf "$work"; return 1; fi
    choice="$(for ((k = 0; k < ${#DIRS[@]}; k++)); do
                 printf '%s %s %s\n' "${VERS[$k]}" "${SHAS[$k]}" "${DIRS[$k]}"
             done | pick_consistent_copy)" || rc=$?
    case "$rc" in
        1) warn "dns53 组件在各镜像上内容不一致, 拒绝安装"; rm -rf "$work"; return 1 ;;
        2) info "dns53 组件: 只有一个镜像提供了该版本, 未能交叉比对" ;;
    esac
    mkdir -p "$dst"
    cp "$choice"/* "$dst"/
    rm -rf "$work"
}

install_dns53() {
    local src="" tmp=""
    if [ -n "${SCRIPT_DIR:-}" ] && [ -f "$SCRIPT_DIR/dns53/install.sh" ]; then
        src="$SCRIPT_DIR/dns53"
        info "dns53 组件: 使用本地仓库 dns53/"
    else
        tmp="$(mktemp -d "$TMP_BASE/dns53.XXXXXX")" || tmp=""
        if [ -n "$tmp" ] && fetch_dns53_payload "$tmp"; then
            src="$tmp"
            info "dns53 组件: 已从仓库下载"
        else
            if [ -n "$tmp" ]; then rm -rf "$tmp"; fi
            tmp=""
            if [ -f "$DNS53_DIR/install.sh" ]; then
                src="$DNS53_DIR"
                warn "dns53 组件下载失败, 沿用已安装版本"
            else
                warn "dns53 组件获取失败, 跳过 DNS 配置 (可稍后重跑本脚本)"
                return 0
            fi
        fi
    fi
    if ! bash "$src/install.sh"; then
        warn "dns53 组件安装异常 (详见上方输出)"
    fi
    if [ -n "$tmp" ]; then rm -rf "$tmp"; fi
}

# 换入新版本之前, 把当前的二进制 / 版本号 / 运行模式存成 last-good (供回滚)。
# $1 = 当前的 DNS 模式 (sdcard|proot): 未打补丁的 .orig 只在 proot DNS 模式下运行,
# 那时回滚才需要把上一版的 .orig 一起还原 (否则降级路径仍跑被回滚掉的新版)。
# sdcard 模式下这份副本只写不读, 不留 —— 二进制 265MB, 以前留下的也顺手清掉。
backup_last_good() {
    [ -f "$REAL_BIN" ] || return 0
    cp -f "$REAL_BIN" "$REAL_BIN.last-good" 2>/dev/null || true
    chmod +x "$REAL_BIN.last-good" 2>/dev/null || true
    if [ "$1" = "proot" ] && [ -f "$REAL_BIN.orig" ]; then
        cp -f "$REAL_BIN.orig" "$REAL_BIN.orig.last-good" 2>/dev/null || true
    else
        rm -f "$REAL_BIN.orig.last-good"
    fi
    if [ -f "$VERSION_FILE" ]; then
        cp -f "$VERSION_FILE" "$VERSION_FILE.last-good" 2>/dev/null || true
    fi
    if [ -f "$MODE_FILE" ]; then
        cp -f "$MODE_FILE" "$MODE_FILE.last-good" 2>/dev/null || true
    fi
}

# ---------- 安装官方 OpenCode ----------
install_opencode() {
    info "查询最新版本 (opencode.ai API, npm 兜底)…"
    local version=""
    version=$(oc_latest_version) || true
    [ -n "$version" ] || fail "无法获取最新版本 (网络问题?)"
    info "最新版本: $version"

    # sdcard 模式用不到 .orig.last-good (见 backup_last_good); 即使已是最新版、跳过下载,
    # 也把旧版安装器留下的那份清掉
    [ "$DNS_MODE_DEFAULT" = "proot" ] || rm -f "$REAL_BIN.orig.last-good"

    # 私有 loader + DNS shim 每次安装都确认一遍 (自愈: 文件被删/系统升级后可恢复)。
    # 无存储权限走 proot 降级时不需要私有 loader (proot 直接绑定 resolv.conf)。
    if [ "$DNS_MODE_DEFAULT" = "sdcard" ]; then
        ensure_musl_loader || warn "私有 loader 未就绪, 退回系统 loader (DNS 可能不可用)"
    fi

    local installed="" cur_mode=""
    [ -f "$VERSION_FILE" ] && installed=$(cat "$VERSION_FILE" 2>/dev/null || true)
    [ -f "$MODE_FILE" ] && cur_mode=$(cat "$MODE_FILE" 2>/dev/null || true)
    if [ -x "$REAL_BIN" ] && [ "$installed" = "$version" ] && [ "$cur_mode" = "native" ]; then
        # 已是 native: 顺手确认 interpreter 仍指向私有 loader (老版本装的可能指向系统 loader)
        if [ -f "$REAL_BIN.orig" ] && \
           ! patchelf --print-interpreter "$REAL_BIN" 2>/dev/null | grep -qx "$MUSL_LOADER"; then
            info "二进制 interpreter 不是私有 loader, 重新打补丁…"
            if patch_and_verify "$REAL_BIN" "$REAL_BIN.orig"; then
                ok "已重新打补丁 (native)"
            else
                warn "重新打补丁失败, 保留现状"
            fi
        fi
        ok "已是最新版本 $version, 跳过下载"
        return
    fi

    local work
    work=$(mktemp -d "$TMP_BASE/opencode.XXXXXX")
    # 双引号: 路径在设置时立即展开成字面量。
    # 单引号版本会在函数返回时才求值, 而 RETURN trap 会泄漏到调用方
    # (调用方返回时再次触发), 那时 $work 已出作用域 → set -u 报 unbound variable。
    # shellcheck disable=SC2064  # 必须双引号: 路径要现在就展开 (原因见上方注释)
    trap "rm -rf '$work'" RETURN
    info "下载官方 OpenCode v$version (npm 主源, GitHub Releases / opencode.ai 备选)…"
    if ! download_opencode_pkg "$version" "$work/cli.tgz"; then
        # API 有时先于 npm 发布版本号 (例如 2.1.2 尚未上传), 此时保留现有版本
        if [ -x "$REAL_BIN" ] && [ -n "$installed" ]; then
            warn "v$version 下载失败, 保留已安装的 v$installed"
            return 0
        fi
        fail "下载失败: 所有下载源均不可用或网络过慢, 请切换网络后重试"
    fi

    tar xzf "$work/cli.tgz" -C "$work" || fail "解压失败"
    # npm 包内路径是 package/bin/opencode; GitHub/opencode.ai 的 tar.gz
    # 根目录直接是 opencode。两种布局都认。
    local new_bin="" p
    for p in "$work/package/bin/opencode" "$work/opencode"; do
        [ -f "$p" ] && { new_bin="$p"; break; }
    done
    [ -n "$new_bin" ] || fail "tarball 内未找到 opencode 二进制 (package/bin/opencode 或 opencode)"
    chmod +x "$new_bin"

    # 留一份未打补丁的原始二进制 (之后的 update/自愈都从它重新打)
    cp "$new_bin" "$work/opencode.orig"

    # 打补丁必须验证: patchelf 的退出码为 0 也可能产出坏二进制 (历史上 0.19.2
    # 加 rpath 就会 SIGSEGV), 所以补丁后直接跑 --version。正常路径是原生直跑。
    local mode=native verify_log="$work/verify.log"
    if patch_and_verify "$new_bin" "$work/opencode.orig"; then
        ok "补丁验证通过: 原生直跑, 无需 proot"
    else
        warn "原生直跑失败, 退回 proot 绑定运行库模式"
        info "二进制保持官方原样 (只把 interpreter 指回系统 loader), 由 proot 绑定运行库"
        if ! command -v proot >/dev/null 2>&1; then
            info "安装 proot…"
            pkg_install proot || true
        fi
        command -v proot >/dev/null 2>&1 \
            || fail "该兜底模式需要 proot, 但安装失败。请手动: pkg install proot"
        cp -f "$work/opencode.orig" "$work/opencode.proot"
        patchelf --set-interpreter "$INTERP" "$work/opencode.proot" 2>/dev/null || true
        chmod +x "$work/opencode.proot"
        new_bin="$work/opencode.proot"
        mode=proot-bind
        local verify_ok=0
        proot_bind_run "$new_bin" --version >"$verify_log" 2>&1 && verify_ok=1
        if [ "$verify_ok" -ne 1 ]; then
            warn "proot 绑定模式下也无法运行, 最后一次输出:"
            sed 's/^/    /' "$verify_log" 2>/dev/null | head -20
            fail "新二进制验证失败, 已放弃替换"
        fi
        ok "proot 绑定模式验证通过"
    fi

    mkdir -p "$OPENCODE_DIR"
    # 重装/升级时把当前版本存成 last-good, 供 opencode --rollback 使用
    backup_last_good "$DNS_MODE_DEFAULT"
    mv -f "$new_bin" "$REAL_BIN"
    chmod +x "$REAL_BIN"
    # 保留未打补丁的原件: 自愈 / 后续 update 需要
    cp -f "$work/opencode.orig" "$REAL_BIN.orig"
    chmod +x "$REAL_BIN.orig" 2>/dev/null || true
    echo "$version" > "$VERSION_FILE"
    echo "$mode" > "$MODE_FILE"
    ok "OpenCode $version 已安装 (运行模式: $mode)"
}

# ---------- PATH ----------
# 默认 shell 是 zsh 时不会读 ~/.bashrc, 只写 .bashrc 等于没装进 PATH。
# 按 $SHELL / 已安装的 zsh / 已有的 .zshrc 判断, 两个 rc 文件都幂等写入。
ensure_path_rc() {
    local rc
    local -a rcs=("$HOME_DIR/.bashrc")
    if [ "$(basename "${SHELL:-bash}")" = "zsh" ] \
       || [ -f "$HOME_DIR/.zshrc" ] \
       || command -v zsh >/dev/null 2>&1; then
        rcs+=("$HOME_DIR/.zshrc")
    fi
    for rc in "${rcs[@]}"; do
        [ -e "$rc" ] || : > "$rc"
        if ! grep -q '\.local/bin' "$rc" 2>/dev/null; then
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> "$rc"
            # shellcheck disable=SC2088  # 这里的 ~ 是给用户看的字面文本
            info "~/.local/bin 已加入 PATH ($rc)"
        fi
    done
}

# $PREFIX/bin 默认就在 PATH 里, 且不受"当前 shell 是否重读 rc"影响。
# 在这里放一个指向 wrapper 的软链, 首次安装后**已开着的会话**也能直接
# 运行 opencode, 不必退出 Termux 重开。
#
# 链接本身是持久文件: 重启 Termux / 重启手机都还在, 只有卸载、手动删除、
# 清除 Termux 数据才会消失。$PREFIX/bin 若被别的同名文件占用, 先备份再替换。
link_prefix_bin() {
    local link="$PREFIX/bin/opencode" backup="$PREFIX/bin/opencode.pre-opencode-termux.bak"
    local target=""

    [ -d "$PREFIX/bin" ] || return 0

    if [ -L "$link" ]; then
        target="$(readlink -f "$link" 2>/dev/null || true)"
        if [ "$target" = "$(readlink -f "$WRAPPER_PATH" 2>/dev/null || echo "$WRAPPER_PATH")" ]; then
            ok "$PREFIX/bin/opencode → ~/.local/bin/opencode"
            return 0
        fi
        warn "$PREFIX/bin/opencode 已指向 $target, 备份为 $(basename "$backup")"
        mv -f "$link" "$backup" || { warn "备份失败, 跳过 $PREFIX/bin 链接"; return 1; }
    elif [ -e "$link" ]; then
        if head -3 "$link" 2>/dev/null | grep -q 'opencode wrapper'; then
            :   # 旧版 wrapper 副本, 直接替换
        else
            warn "$PREFIX/bin/opencode 已被其他程序占用, 备份为 $(basename "$backup")"
            mv -f "$link" "$backup" || { warn "备份失败, 跳过 $PREFIX/bin 链接"; return 1; }
        fi
    fi

    if ln -sfn "$WRAPPER_PATH" "$link" 2>/dev/null; then
        ok "$PREFIX/bin/opencode → ~/.local/bin/opencode (当前会话立即可用)"
    else
        warn "无法创建 $PREFIX/bin/opencode 链接, 新会话中仍可用 (~/.bashrc 已写入 PATH)"
        return 1
    fi
}

# ---------- 启动 wrapper ----------
write_wrapper() {
    mkdir -p "$HOME_DIR/.local/bin" "$OPENCODE_DIR"
    # 记录安装脚本版本, wrapper 用它和远程 VERSION 比对
    printf '%s\n' "$SCRIPT_VERSION" > "$OPENCODE_DIR/.installer-version"
    # 本次安装的 DNS 模式 (运行时仍会自动探测, 权限恢复后切回 sdcard)
    printf '%s\n' "${DNS_MODE_DEFAULT:-sdcard}" > "$OPENCODE_DIR/.dns-mode"
    if [ "${DNS_MODE_DEFAULT:-sdcard}" = "proot" ]; then
        : > "$OPENCODE_DIR/.dns-fallback" 2>/dev/null || true
    else
        rm -f "$OPENCODE_DIR/.dns-fallback" 2>/dev/null || true
    fi
    cat > "$WRAPPER_PATH" << 'WRAPPER_EOF'
#!/data/data/com.termux/files/usr/bin/bash
# ============================================================
# opencode wrapper for Termux (OpenCode V2)
# ~/.local/bin/opencode
#
# Official OpenCode V2 musl build (npm: @opencode/cli-linux-arm64-musl), patched:
#   interpreter → Termux musl loader (ld-musl-aarch64.so.1)
#   运行库       → LD_LIBRARY_PATH=$PREFIX/lib/musl (libstdc++, libgcc_s)
#
# 注意: **不要**用 patchelf --set-rpath。bionic patchelf 0.19.2 打 rpath 会
# 产出退出码 0 但运行时 SIGSEGV 的坏二进制 (实测 exit 139)。只打 interpreter +
# 设 LD_LIBRARY_PATH 即可, 无需 proot, 也无需 glibc 版 patchelf。
#
# Usage:
#   opencode [args...]          run opencode (patched); 启动前自动
#                               检查最新版本, 非最新则自动更新再启动
#   opencode update [--force]   重新下载官方包 → patchelf → 验证 → 原子换入
#   opencode upgrade            同 update (这两个子命令由本 wrapper 接管,
#                               否则官方会用它自己的二进制覆盖我们打过补丁
#                               的那份, 导致再次无法运行)
#   opencode self-update        检查并更新安装脚本自身 (非交互)
#   opencode --rollback         回滚到上一版 (last-good)
#
# Env:
#   OPENCODE_NO_AUTO_UPDATE=1   启动时不检查更新 (含安装脚本更新提示)
#   OPENCODE_UPDATE_CHECK_INTERVAL
#                               启动检查的最小间隔 (秒, 默认 86400 = 24 小时;
#                               0 = 每次启动都检查)
#   OPENCODE_AUTO_UPDATE_INSTALLER=1
#                               发现安装脚本更新时自动执行 (默认只提示;
#                               自动执行意味着无需确认就跑远程脚本, 风险自担)
#   OPENCODE_DNS_MODE=auto      自动 (默认) / sdcard / proot
#                               没有存储权限时 auto 会切到 proot 模式,
#                               权限恢复后自动切回 sdcard
#   OPENCODE_DOWNLOAD_SOURCE=auto
#                               下载源: auto / npm / opencode / ghproxy / github
#                               auto = npm → opencode.ai → gh-proxy → GitHub
#   OPENCODE_DOWNLOAD_MAX_TIME=0
#                               下载总时长上限 (秒); 0 = 不限 (默认)
#                               连续 120 秒低于 1KB/s 会自动换源
# ============================================================
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="$HOME"
BIN_DIR="$HOME_DIR/.local/opencode"
REAL_BIN="$BIN_DIR/opencode"
VERSION_FILE="$BIN_DIR/.version"
MODE_FILE="$BIN_DIR/.mode"      # native (patchelf) / proot-bind
# DNS 模式: sdcard = 私有 loader 读 /sdcard/.oc-resolv (默认, 需要存储权限)
#           proot  = 无存储权限时, 用未打补丁的 .orig + proot 绑定
#                    $PREFIX/etc/resolv.conf
# 文件只记录"上次实际生效的模式", 每次启动仍会探测, 权限恢复后自动切回。
DNS_MODE_FILE="$BIN_DIR/.dns-mode"
# 仅记录"自动降级到 proot"这个事实, 用来在权限恢复时提示一次。
DNS_FALLBACK_MARK="$BIN_DIR/.dns-fallback"
DNS_MODE="sdcard"
# 启动检查的节流时间戳。持久化在磁盘上, 不是进程内计时器:
# 杀掉 Termux / 重开 App 都不会重置它, 只有到点才会再查一次。
UPDATE_CHECK_STAMP="$BIN_DIR/.last-update-check"
UPDATE_CHECK_INTERVAL="${OPENCODE_UPDATE_CHECK_INTERVAL:-86400}"
case "$UPDATE_CHECK_INTERVAL" in
    ''|*[!0-9]*) UPDATE_CHECK_INTERVAL=86400 ;;
esac
INTERP="$PREFIX/lib/ld-musl-aarch64.so.1"
RPATH="$PREFIX/lib/musl"
MUSL_LIBS="$PREFIX/lib/musl"     # native 模式的 LD_LIBRARY_PATH
# 临时目录的根: 优先 $TMPDIR (Termux 总会设置), 否则 $PREFIX/tmp —— 后者不一定存在,
# 得先建出来, 否则下面的 mktemp 会失败
TMP_BASE="${TMPDIR:-$PREFIX/tmp}"
mkdir -p "$TMP_BASE" 2>/dev/null || true
# DNS: musl 硬编码读 /etc/resolv.conf, Android 上该文件不存在 → 解析回退
# 127.0.0.1:53 并超时。无 root 造不出 /etc/resolv.conf, 于是用一份私有
# loader 副本, 把内部硬编码的路径就地改写成 $RESOLV_SHIM (详见 ensure_musl_loader)。
MUSL_LOADER="$BIN_DIR/ld-musl-aarch64.so.1"   # 私有 loader 副本 (仅 opencode 使用)
RESOLV_SRC="$PREFIX/etc/resolv.conf"
RESOLV_SHIM="/sdcard/.oc-resolv"
# 官方同时通过 npm 和 GitHub Releases 分发; 本 wrapper 以 npm 为主源,
# GitHub Releases / opencode.ai 作为备选。
NPM_PKG="${NPM_PKG:-@opencode/cli-linux-arm64-musl}"
UPDATE_API="https://opencode.ai/update/api/latest/cli/npm"
# 安装脚本自身的版本检查: 只拉十几字节的 VERSION, 复用同一个 24 小时节流。
SCRIPT_VERSION_FILE="$BIN_DIR/.installer-version"
SCRIPT_VERSION_URLS=(
    # gh-proxy 的固定 URL 有几分钟缓存, 加时间戳绕过, 保证新版本立即可见
    "https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/VERSION?t=__TS__"
    "https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/VERSION"
    "https://raw.githubusercontent.com/xkxxs/opencode-termux/main/VERSION"
)
INSTALLER_URLS=(
    "https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh?t=__TS__"
    "https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/install.sh"
    "https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh"
)
# dns53 独立组件 (与 agent 目录解耦)
DNS53_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/dns53"
DNS_BOOT="$DNS53_DIR/dns-bootstrap.js"

# root 判定: 有 root 不等于装了 Termux 的 sudo 包 (Magisk/KernelSU 只提供 su)。
# dns53 安装器探测后会把模式 (direct|sudo|su|none) 缓存到 $DNS53_DIR/.root_mode,
# 这里优先读缓存, 避免每次启动都探测 su 而触发授权弹窗; 缓存缺失时才退回 sudo -n。
root_available() {
    local mode
    mode="$(cat "$DNS53_DIR/.root_mode" 2>/dev/null || true)"
    if [ -n "$mode" ]; then
        [ "$mode" != "none" ]
        return
    fi
    [ "$(id -u 2>/dev/null)" = "0" ] && return 0
    command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null && return 0
    return 1
}

# dns53 是否真在跑: 看它 90s 内有没有写心跳文件 (普通用户可读, 不需要 su)
# 只看 root_available 会误判: 有 root 但 dns53 没起来时, 跳过了无 root 兜底 → DNS 全挂
dns53_alive() {
    local f="$DNS53_DIR/.alive" now mt
    [ -f "$f" ] || return 1
    now=$(date +%s)
    mt=$(stat -c %Y "$f" 2>/dev/null || echo 0)
    [ $((now - mt)) -lt 90 ]
}

export SSL_CERT_FILE="${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}"
# V2 自带自动更新: 它会下载官方原始二进制直接替换, 而那份没有经过
# patchelf (interpreter 还是 /lib/ld-musl-aarch64.so.1) → 在 Termux 上又跑不起来。
# 所以关掉官方的, 统一由本 wrapper 接管: opencode update
export OPENCODE_DISABLE_AUTOUPDATE=1

# termux-exec's LD_PRELOAD hook lib is Bionic-compiled; the musl
# dynamic linker can't relocate it. opencode doesn't need it.
unset LD_PRELOAD

# ---------- 下载 ----------
# 官方有多个下载渠道; 本脚本按以下顺序尝试 (可用 OPENCODE_DOWNLOAD_SOURCE 覆盖):
#   auto     npm → opencode.ai → gh-proxy → GitHub 直连 (默认)
#   npm      只用 npm registry (跟随你的配置)
#   opencode 只用 opencode.ai/files/bin
#   ghproxy  只用 gh-proxy 转发的 GitHub Release
#   github   只用 GitHub Release 直连
# 慢不等于坏: 只有连接/HTTP/截断/校验失败才换源。连续 120 秒低于 1KB/s
# 视为卡死 (curl --speed-limit/--speed-time), 避免慢网被误判。
# 默认不设总时长上限; 需要可用 OPENCODE_DOWNLOAD_MAX_TIME 指定秒数。
UPDATE_API_ALL="https://opencode.ai/update/api/latest/cli"
OPENCODE_GH_PROXY="${OPENCODE_GH_PROXY:-https://gh-proxy.com}"
OPENCODE_FILES_BASE="${OPENCODE_FILES_BASE:-https://opencode.ai/files/bin}"
OPENCODE_GITHUB_RELEASES="${OPENCODE_GITHUB_RELEASES:-https://github.com/anomalyco/opencode/releases/download}"
OPENCODE_DOWNLOAD_SOURCE="${OPENCODE_DOWNLOAD_SOURCE:-auto}"
OPENCODE_DOWNLOAD_MAX_TIME="${OPENCODE_DOWNLOAD_MAX_TIME:-0}"
OPENCODE_DOWNLOAD_CONNECT_TIMEOUT="${OPENCODE_DOWNLOAD_CONNECT_TIMEOUT:-15}"
OPENCODE_DOWNLOAD_SPEED_LIMIT="${OPENCODE_DOWNLOAD_SPEED_LIMIT:-1024}"
OPENCODE_DOWNLOAD_SPEED_TIME="${OPENCODE_DOWNLOAD_SPEED_TIME:-120}"
case "$OPENCODE_DOWNLOAD_MAX_TIME" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_MAX_TIME=0 ;; esac
case "$OPENCODE_DOWNLOAD_CONNECT_TIMEOUT" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_CONNECT_TIMEOUT=15 ;; esac
case "$OPENCODE_DOWNLOAD_SPEED_LIMIT" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_SPEED_LIMIT=1024 ;; esac
case "$OPENCODE_DOWNLOAD_SPEED_TIME" in ''|*[!0-9]*) OPENCODE_DOWNLOAD_SPEED_TIME=120 ;; esac

# 官方 API: {"channel":"latest",...,"version":"2.0.32",...}; 失败再依次用
# npm view / GitHub Release tag / update API 的 artifacts 兜底。
# 参数: $1 = 超时秒数 (默认 20)
oc_latest_version() {
    local timeout="${1:-20}" v=""
    v="$(curl -fsSL --max-time "$timeout" "$UPDATE_API" 2>/dev/null \
        | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)" || v=""
    if [ -z "$v" ]; then
        v="$(npm view @opencode/cli version --fetch-timeout=10000 --fetch-retries=0 2>/dev/null | tail -1)" || v=""
    fi
    if [ -z "$v" ]; then
        v="$(github_latest_version)" || v=""
    fi
    if [ -z "$v" ]; then
        v="$(api_artifacts_query version)" || v=""
    fi
    printf '%s' "$v"
}

# $1=版本 → 输出两个候选直连 URL (npm view 不可用时的兜底)
fallback_tarball_urls() {
    local name="${NPM_PKG##*/}" scope="${NPM_PKG%/*}"
    printf 'https://registry.npmmirror.com/%s/%s/-/%s-%s.tgz\n' "$scope" "$name" "$name" "$1"
    printf 'https://registry.npmjs.org/%s/%s/-/%s-%s.tgz\n' "$scope" "$name" "$name" "$1"
}

# $1=文件 → 输出 SHA-512 digest 的 base64, 即 npm dist.integrity 去掉 "sha512-" 后的部分。
# (hex → 二进制 → base64, 不依赖 openssl / xxd)
sha512_b64() {
    local hex
    hex="$(sha512sum "$1")" || return 1
    # shellcheck disable=SC2059  # 格式串就是数据: 把十六进制转成 \xHH 转义交给 printf
        printf "$(printf '%s' "${hex%% *}" | sed 's/../\\x&/g')" | base64 | tr -d '\n'
}

# $1=文件 $2=期望值 (sha512-<base64>, 来自 registry 的 dist.integrity) → 一致返回 0。
# 只认 sha512: 出现别的算法说明 registry 的格式变了, 宁可失败也不要放行。
verify_integrity() {
    case "$2" in sha512-*) [ "$(sha512_b64 "$1")" = "${2#sha512-}" ] ;; *) return 1 ;; esac
}

# $1=文件 → 输出 SHA-256 (hex)
sha256_of() {
    sha256sum "$1" | cut -d' ' -f1
}

# $1=文件 $2=期望的 SHA-256 (hex) → 一致返回 0
verify_sha256() {
    [ -n "$2" ] || return 1
    [ "$(sha256_of "$1")" = "$2" ]
}

# update API 的 artifacts 响应 (含各分发渠道的版本/文件/校验值), 进程内缓存一份。
_api_artifacts_cache=""
api_artifacts_json() {
    [ -n "$_api_artifacts_cache" ] && { printf '%s' "$_api_artifacts_cache"; return 0; }
    _api_artifacts_cache="$(curl -fsSL --connect-timeout 8 --max-time 20 "$UPDATE_API_ALL" 2>/dev/null)" || return 1
    [ -n "$_api_artifacts_cache" ] || return 1
    printf '%s' "$_api_artifacts_cache"
}

# 从 artifacts 响应里取 distribution=opencode 的信息。
# $1=version → 打印它的版本号; $1=asset $2=版本 → 打印 "url<TAB>sha256"。
api_artifacts_query() {
    local json mode="$1" ver="${2:-}"
    json="$(api_artifacts_json)" || return 1
    if command -v node >/dev/null 2>&1; then
        printf '%s' "$json" | node -e '
let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
  try{
    const mode=process.argv[1],ver=process.argv[2]||"";
    const j=JSON.parse(s);
    const list=(j.artifacts||[]).filter(a=>a.distribution==="opencode");
    const a=ver?list.find(x=>x.version===ver):list[0];
    if(!a)process.exit(1);
    if(mode==="version"){if(!a.version)process.exit(1);process.stdout.write(a.version);return;}
    const f=a.metadata&&a.metadata.files&&a.metadata.files["opencode-linux-arm64-musl.tar.gz"];
    if(!f||!f.url||!f.sha256)process.exit(1);
    process.stdout.write(f.url+"\t"+f.sha256);
  }catch(e){process.exit(1);}
});' "$mode" "$ver"
        return $?
    fi
    if [ "$mode" = "version" ]; then
        printf '%s' "$json" | sed -n 's/.*"distribution":"opencode"[^}]*"version":"\([^"]*\)".*/\1/p' | head -1
    else
        printf '%s' "$json" | sed -n 's/.*"opencode-linux-arm64-musl\.tar\.gz":{"url":"\([^"]*\)","sha256":"\([^"]*\)".*/\1\t\2/p' | head -1
    fi
}

# GitHub Release 的最新版本 (tag 去掉前缀 v)
github_latest_version() {
    curl -fsSL --connect-timeout 8 --max-time 20 \
        -H 'Accept: application/vnd.github+json' \
        "https://api.github.com/repos/anomalyco/opencode/releases/latest" 2>/dev/null \
        | sed -n 's/.*"tag_name":[[:space:]]*"v\{0,1\}\([^"]*\)".*/\1/p' | head -1
}

# $1=版本 → GitHub Release 里 arm64-musl 资产的 SHA-256。
# 优先 opencode.ai API (跨源校验), 其次 GitHub asset digest, 最后同源 SHA256SUMS。
github_asset_sha256() {
    local ver="$1" out="" sha=""
    out="$(api_artifacts_query asset "$ver" 2>/dev/null)" || out=""
    IFS=$'\t' read -r _ sha <<< "$out"
    if [ -z "$sha" ]; then
        out="$(curl -fsSL --connect-timeout 8 --max-time 20 \
            -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/anomalyco/opencode/releases/tags/v$ver" 2>/dev/null)" || out=""
        if [ -n "$out" ]; then
            if command -v node >/dev/null 2>&1; then
                sha="$(printf '%s' "$out" | node -e '
let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
  try{const j=JSON.parse(s);const a=(j.assets||[]).find(x=>x.name==="opencode-linux-arm64-musl.tar.gz");
  if(!a)process.exit(1);const d=(a.digest||"").replace(/^sha256:/,"");
  if(!d)process.exit(1);process.stdout.write(d);}catch(e){process.exit(1);}
});' 2>/dev/null)" || sha=""
            else
                sha="$(printf '%s' "$out" | tr -d '\n' \
                    | sed -n 's/.*"name":"opencode-linux-arm64-musl\.tar\.gz"[^}]*"digest":"sha256:\([0-9a-f]*\)".*/\1/p' | head -1)"
            fi
        fi
    fi
    if [ -z "$sha" ]; then
        for out in \
            "$OPENCODE_GH_PROXY/https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS" \
            "https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS"; do
            out="$(curl -fsSL --connect-timeout 8 --max-time 20 "$out" 2>/dev/null)" || continue
            sha="$(printf '%s\n' "$out" | awk '$2=="opencode-linux-arm64-musl.tar.gz"{print $1; exit}')"
            [ -n "$sha" ] && break
        done
    fi
    [ -n "$sha" ] || return 1
    printf '%s' "$sha"
}

# $1=版本 → 输出 "tarball URL<TAB>integrity" 两项。
# 先问 npm (跟随你配置的 registry); npm 不可用时直接问 registry 的版本元数据。
# 取不到 integrity 返回 1: 没有校验值就不下载。
npm_dist_meta() {
    local ver="$1" out="" tarball="" integ="" reg="" scope="" name=""
    out="$(npm view "$NPM_PKG@$ver" dist.tarball dist.integrity 2>/dev/null)" || out=""
    tarball="$(printf '%s\n' "$out" | sed -n "s/^dist\.tarball = '\(.*\)'$/\1/p" | head -1)"
    integ="$(printf '%s\n' "$out" | sed -n "s/^dist\.integrity = '\(.*\)'$/\1/p" | head -1)"
    if [ -z "$integ" ]; then
        # scoped 包名在 URL 里要转义: @opencode/cli-… → @opencode%2fcli-…
        scope="${NPM_PKG%%/*}"; name="${NPM_PKG#*/}"
        for reg in "$(npm config get registry 2>/dev/null)" https://registry.npmmirror.com https://registry.npmjs.org; do
            case "$reg" in http://*|https://*) ;; *) continue ;; esac
            reg="${reg%/}"
            out="$(curl -fsSL --connect-timeout 8 --max-time 20 "$reg/$scope%2f$name/$ver" 2>/dev/null)" || continue
            tarball="$(printf '%s' "$out" | sed -n 's/.*"tarball":"\([^"]*\)".*/\1/p' | head -1)"
            integ="$(printf '%s' "$out" | sed -n 's/.*"integrity":"\([^"]*\)".*/\1/p' | head -1)"
            [ -n "$integ" ] && break
        done
    fi
    [ -n "$integ" ] || return 1
    printf '%s\t%s\n' "$tarball" "$integ"
}

# 一次 curl; $1=URL $2=输出文件 $3=1 时断点续传。
# 不设总超时 (OPENCODE_DOWNLOAD_MAX_TIME=0); 1KB/s 连续 120 秒才中止。
curl_fetch() {
    local url="$1" out="$2" resume="${3:-0}"
    local -a args=(-fSL --progress-bar
        --connect-timeout "$OPENCODE_DOWNLOAD_CONNECT_TIMEOUT"
        --speed-limit "$OPENCODE_DOWNLOAD_SPEED_LIMIT"
        --speed-time "$OPENCODE_DOWNLOAD_SPEED_TIME")
    [ "$OPENCODE_DOWNLOAD_MAX_TIME" != "0" ] && args+=(--max-time "$OPENCODE_DOWNLOAD_MAX_TIME")
    [ "$resume" = "1" ] && args+=(-C -)
    curl "${args[@]}" "$url" -o "$out"
}

# 单个源: 同源最多试 2 次 (第二次续传), 再校验。
# 返回 0=成功; 1=网络/HTTP 失败 (保留已下载部分); 2=校验失败 (文件已删)。
# $1=URL $2=输出文件 $3=npm|tar $4=期望值 $5=是否续传
download_one() {
    local url="$1" out="$2" kind="$3" want="$4" resume="${5:-0}" i rc=0
    for i in 1 2; do
        curl_fetch "$url" "$out" "$resume"
        rc=$?
        if [ "$rc" -eq 0 ]; then
            if [ "$kind" = "npm" ]; then
                verify_integrity "$out" "$want" || rc=2
            else
                verify_sha256 "$out" "$want" || rc=2
            fi
            if [ "$rc" -eq 0 ]; then
                # 校验值对得上也可能不是能解开的 tar.gz (源站返回了别的东西),
                # 先列一遍目录, 免得装到一半才发现解压失败
                if tar tzf "$out" >/dev/null 2>&1; then return 0; fi
                echo "!! 解包失败, 丢弃并换源: $url" >&2
                rm -f "$out"
                return 2
            fi
            echo "!! 校验失败 ($kind), 丢弃并换源: $url" >&2
            rm -f "$out"
            return 2
        fi
        echo "!! 下载失败 (第 $i 次): $url" >&2
        if [ -s "$out" ]; then resume=1; else resume=0; fi
        [ "$i" -lt 2 ] && sleep 1
    done
    return 1
}

# $1=版本 $2=输出文件: 按源顺序下载并校验; 成功返回 0。
# npm 用 dist.integrity (SHA-512); tar.gz 用 SHA-256 (优先跨源 API 值)。
download_opencode_pkg() {
    local ver="$1" out="$2" src="$OPENCODE_DOWNLOAD_SOURCE"
    local meta="" url="" alt="" integ="" sha="" x="" kind="" u="" want="" rc=0
    local prev_kind="" resume=0
    local -a npm_urls=() tar_urls=() plan=()

    if [ "$src" = "auto" ] || [ "$src" = "npm" ]; then
        if meta="$(npm_dist_meta "$ver")"; then
            IFS=$'\t' read -r url integ <<< "$meta"
            if [ -n "$url" ]; then
                case "$url" in
                    *registry.npmjs.org*)     alt="${url/registry.npmjs.org/registry.npmmirror.com}"
                                              npm_urls+=("$alt" "$url") ;;
                    *registry.npmmirror.com*) alt="${url/registry.npmmirror.com/registry.npmjs.org}"
                                              npm_urls+=("$url" "$alt") ;;
                    *) npm_urls+=("$url") ;;
                esac
            fi
            while read -r x; do npm_urls+=("$x"); done < <(fallback_tarball_urls "$ver")
        fi
    fi

    if [ "$src" != "npm" ]; then
        if sha="$(github_asset_sha256 "$ver")" && [ -n "$sha" ]; then
            local oc_url="$OPENCODE_FILES_BASE/$ver/opencode-linux-arm64-musl.tar.gz"
            local gh_url="$OPENCODE_GITHUB_RELEASES/v$ver/opencode-linux-arm64-musl.tar.gz"
            local px_url="$OPENCODE_GH_PROXY/$gh_url"
            case "$src" in
                opencode) tar_urls+=("$oc_url") ;;
                ghproxy)  tar_urls+=("$px_url") ;;
                github)   tar_urls+=("$gh_url") ;;
                *)        tar_urls+=("$oc_url" "$px_url" "$gh_url") ;;
            esac
        fi
    fi

    for u in "${npm_urls[@]}"; do plan+=("npm"$'\t'"$u"$'\t'"$integ"); done
    for u in "${tar_urls[@]}"; do plan+=("tar"$'\t'"$u"$'\t'"$sha"); done

    if [ "${#plan[@]}" -eq 0 ]; then
        echo "!! 没有可用的下载源 (版本 $ver): npm 元数据与 GitHub 资产都取不到" >&2
        echo "   请切换网络（Wi-Fi / 移动数据）后重试" >&2
        return 1
    fi

    for x in "${plan[@]}"; do
        IFS=$'\t' read -r kind u want <<< "$x"
        if [ "$kind" != "$prev_kind" ]; then
            rm -f "$out"
            resume=0
        fi
        prev_kind="$kind"
        download_one "$u" "$out" "$kind" "$want" "$resume"
        rc=$?
        [ "$rc" -eq 0 ] && return 0
        if [ "$rc" -eq 1 ] && [ -s "$out" ]; then resume=1; else resume=0; fi
    done

    rm -f "$out" 2>/dev/null || true
    echo "!! 所有下载源均不可用或连续 ${OPENCODE_DOWNLOAD_SPEED_TIME} 秒低于 $((OPENCODE_DOWNLOAD_SPEED_LIMIT / 1024))KB/s" >&2
    echo "   请切换网络（Wi-Fi / 移动数据）后重试" >&2
    return 1
}

# 无 root 时的 resolv.conf 会随网络切换 (Wi-Fi/移动数据/DNS 变化) 失效。
# 有 root 走 dns53 常驻, 不需要这段; 无 root 每 5 分钟重测并重写一次。
refresh_dns_nonroot() {
    [ -f "$DNS_BOOT" ] || return 0
    command -v node >/dev/null 2>&1 || return 0
    if root_available && dns53_alive; then return 0; fi
    local conf="$PREFIX/etc/resolv.conf" now mt
    now=$(date +%s)
    if [ -f "$conf" ]; then
        mt=$(stat -c %Y "$conf" 2>/dev/null || echo 0)
        if [ $(( now - mt )) -lt 300 ]; then return 0; fi
    fi
    if command -v timeout >/dev/null 2>&1; then
        timeout 8 node "$DNS_BOOT" >/dev/null 2>&1 || true
    else
        node "$DNS_BOOT" >/dev/null 2>&1 || true
    fi
}

# ---- DNS 兜底 (无 root / 无 proot) --------------------------------------
# musl 的解析器把 "/etc/resolv.conf" 编译死在 loader 里; Android 的 /etc 是
# /system/etc 的只读挂载, 没有 resolv.conf。文件打不开时 musl 回退到
# 127.0.0.1:53, 那里没人监听 → 每次解析都要等超时 (表现为
# "getaddrinfo ETIMEOUT")。
#
# 解法: 复制一份 loader 到私有目录, 把里面那个字符串就地改写成
# $RESOLV_SHIM —— 该字符串后面正好有 6 字节 NUL 填充, 因此路径最长 22 字符。
# 所有 app 私有目录都超过 22 字符, /sdcard/.oc-resolv 是唯一够短的可写路径
# (实测 musl 能正常从 FUSE 读取)。系统 $PREFIX/lib/ld-musl-aarch64.so.1 不动。
ensure_musl_loader() {
    local src="$PREFIX/lib/ld-musl-aarch64.so.1" off=""
    if [ -f "$MUSL_LOADER" ] && grep -qaF "$RESOLV_SHIM" "$MUSL_LOADER"; then return 0; fi
    [ -f "$src" ] || return 1
    mkdir -p "$BIN_DIR" 2>/dev/null || return 1
    cp -f "$src" "$MUSL_LOADER" || return 1
    off="$(grep -aboF '/etc/resolv.conf' "$MUSL_LOADER" 2>/dev/null | head -1 | cut -d: -f1)"
    if [ -n "$off" ]; then
        # 就地覆盖 (不改变文件长度, 否则 ELF 偏移全废)
        printf '%s\0' "$RESOLV_SHIM" | dd of="$MUSL_LOADER" bs=1 seek="$off" conv=notrunc 2>/dev/null || true
    fi
    chmod +x "$MUSL_LOADER" 2>/dev/null || true
    grep -qaF "$RESOLV_SHIM" "$MUSL_LOADER"
}

# dns-bootstrap 会在网络切换后重写 $PREFIX/etc/resolv.conf, 同步到 shim 路径。
sync_resolv_shim() {
    [ -f "$RESOLV_SRC" ] || return 0
    cmp -s "$RESOLV_SRC" "$RESOLV_SHIM" && return 0
    cp -f "$RESOLV_SRC" "$RESOLV_SHIM" 2>/dev/null || true
}

# 存储权限: DNS shim 放在 /sdcard/.oc-resolv (见 ensure_musl_loader), 需要
# 共享存储权限。
# 注意 termux-setup-storage 是两阶段的:
#   第 1 次 → 只弹 Android 权限窗 (用户点"允许")
#   第 2 次 → 权限到位后才会在 Termux 里问 "Do you want to continue? (y/n)"
#            (重建 ~/storage 软链)
# 两次都用 printf 'y' 喂 stdin, 所以不会像直接调用那样卡在交互提问上。
ensure_storage_access() {
    local probe="/sdcard/.oc-write-test.$$" mark="$BIN_DIR/.storage-denied" i age ok=0
    ( : >"$probe" ) 2>/dev/null && { rm -f "$probe" "$mark" 2>/dev/null; return 0; }
    # 5 分钟内已经请求过且失败 → 不再重复弹窗/等待, 免得每次启动都卡
    if [ -f "$mark" ]; then
        age=$(( $(date +%s) - $(stat -c %Y "$mark" 2>/dev/null || echo 0) ))
        [ "$age" -lt 300 ] && return 1
    fi
    command -v termux-setup-storage >/dev/null 2>&1 || return 1
    echo "→ 需要存储权限 (DNS 配置放在 $RESOLV_SHIM), 正在请求…" >&2
    printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true   # 第 1 次: 弹权限窗
    for i in $(seq 1 20); do                                       # 等用户点"允许"
        ( : >"$probe" ) 2>/dev/null && { ok=1; break; }
        sleep 1
    done
    rm -f "$probe" 2>/dev/null
    if [ "$ok" = 1 ]; then
        rm -f "$mark" 2>/dev/null
        # 第 2 次: 权限到位后它才会问 y/n, 顺便把 ~/storage 软链建好
        printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
        return 0
    fi
    mkdir -p "$BIN_DIR" 2>/dev/null && : >"$mark" 2>/dev/null
    echo "!! 存储权限未授予 → musl 读不到 DNS 配置, 联网会超时。" >&2
    # shellcheck disable=SC1111  # 中文引号是给用户看的
    echo "   请在手机上点“允许”(App 需在前台), 或手动执行: termux-setup-storage" >&2
    return 1
}

# ---------- DNS 降级 (无存储权限 → proot) ----------
# 只做一次本地写探测, 不联网、不弹窗。
storage_writable() {
    local probe="/sdcard/.oc-write-test.$$"
    ( : >"$probe" ) 2>/dev/null || return 1
    rm -f "$probe" 2>/dev/null || true
    return 0
}

# proot 降级需要: 未打补丁的 .orig (系统 loader + /etc/resolv.conf 绑定) 和 proot。
dns_mode_proot_ready() {
    [ -x "$REAL_BIN.orig" ] && command -v proot >/dev/null 2>&1
}

resolve_dns_mode() {
    case "${OPENCODE_DNS_MODE:-auto}" in
        sdcard|native) printf 'sdcard' ; return 0 ;;
        proot)         printf 'proot'  ; return 0 ;;
    esac
    if storage_writable; then printf 'sdcard'; else printf 'proot'; fi
}

# 每次启动调用: 探测 → 切换 → 只在模式变化时提示 (避免每次刷屏)。
apply_dns_mode() {
    local pref="${OPENCODE_DNS_MODE:-auto}" want stored
    want="$(resolve_dns_mode)"
    DNS_MODE="$want"
    stored="$(cat "$DNS_MODE_FILE" 2>/dev/null || true)"

    if [ "$want" = "proot" ]; then
        if [ "$pref" = "auto" ] && [ ! -f "$DNS_FALLBACK_MARK" ]; then
            mkdir -p "$BIN_DIR" 2>/dev/null || true
            : >"$DNS_FALLBACK_MARK" 2>/dev/null || true
            echo "⚠ 存储权限不可用 → DNS 降级为 proot 模式 (不依赖 /sdcard)" >&2
            echo "  授予权限后会自动切回: termux-setup-storage" >&2
        fi
        if [ ! -x "$REAL_BIN.orig" ]; then
            echo "!! 缺少 $REAL_BIN.orig, 无法降级: 重跑 install.sh 或 opencode update --force" >&2
        elif ! command -v proot >/dev/null 2>&1; then
            echo "!! 缺少 proot, 无法降级: pkg install proot" >&2
        fi
    elif [ "$pref" = "auto" ] && [ -f "$DNS_FALLBACK_MARK" ]; then
        rm -f "$DNS_FALLBACK_MARK" 2>/dev/null || true
        echo "✓ 存储权限已恢复 → DNS 切回 sdcard 模式" >&2
    fi

    if [ "$want" != "$stored" ]; then
        mkdir -p "$BIN_DIR" 2>/dev/null || true
        printf '%s\n' "$want" >"$DNS_MODE_FILE" 2>/dev/null || true
    fi
}

# 运行 opencode 二进制。
#   native 模式: 直接跑 (interp 已指向 Termux musl loader, 运行库走
#                LD_LIBRARY_PATH)。不需要 proot —— 进程能看到真实内核
#                (6.6.x-...-android...), Bun 会自行禁用有问题的
#                epoll_pwait2 路径。proot 仅作最后兜底。
#   proot-bind:  二进制未打补丁, 必须经 proot 把 musl 运行库绑到标准路径;
#                直接跑会因 /lib/ld-musl-aarch64.so.1 不存在而 ENOENT。
run_opencode() {
    local bin="$1"; shift
    local _env=(env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
                    "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}")
    local mode
    mode="$(cat "$MODE_FILE" 2>/dev/null || echo native)"

    if [ "$mode" = "native" ]; then
        "${_env[@]}" "$bin" "$@" && return 0
        if command -v proot >/dev/null 2>&1; then proot_bind_run "$bin" "$@"; return; fi
        return 1
    fi

    if command -v proot >/dev/null 2>&1; then
        proot_bind_run "$bin" "$@"
    else
        "${_env[@]}" "$bin" "$@"
    fi
}

# 历史遗留的兜底判断, 仅供 proot 分支使用。
# 旧说法: Bun 在"报告的内核 >= 5.11"时走 epoll_pwait2, 返回 ENOSYS 时无兜底
# → 空指针段错误 (bun#32489), 于是用 proot -k 5.10.0 把内核降到 5.10。
# 现状 (opencode 2.1.2 / Bun 1.4.2): 该崩溃已无法复现 —— 内置 Bun 含
# PR #32490 修复 (uname 带 -android 时直接不用 epoll_pwait2), 且本机 seccomp
# 并未拦截 syscall 441 (返回 EINVAL = 调用成功)。因此 native 模式不再走 proot。
kernel_needs_proot() {
    local maj min
    maj="$(uname -r | cut -d. -f1 | tr -dc '0-9')"
    min="$(uname -r | cut -d. -f2 | tr -dc '0-9')"
    [ -z "$maj" ] && return 1
    [ "$maj" -gt 5 ] && return 0
    if [ "$maj" -eq 5 ] && [ -n "$min" ] && [ "$min" -ge 11 ]; then return 0; fi
    return 1
}

# 同上: -k 只改 uname, /proc/sys/kernel/osrelease 得靠绑定假文件一起喂
fake_osrelease() {
    local f="$BIN_DIR/.fake-osrelease"
    mkdir -p "$BIN_DIR" 2>/dev/null || return 0
    printf '5.10.0\n' >"$f" 2>/dev/null || return 0
    printf '%s' "$f"
}

# proot 绑定运行库所需的参数, 结果放进全局数组 PROOT_OPTS (下面两个函数共用):
#   -b <库>:<标准路径>   把 musl loader / 运行库绑到二进制原本要找的路径上
#   -b resolv.conf      把 $PREFIX/etc/resolv.conf 绑成 /etc/resolv.conf ——
#                       proot DNS 模式的解析全靠它 (未打补丁的 .orig 读的是这个路径)
#   -k 5.10.0 + 假 osrelease   见 kernel_needs_proot
proot_bind_opts() {
    PROOT_OPTS=()
    if kernel_needs_proot; then
        PROOT_OPTS+=(-k 5.10.0)
        local fake
        fake="$(fake_osrelease)"
        if [ -n "$fake" ] && [ -f "$fake" ]; then
            PROOT_OPTS+=(-b "$fake:/proc/sys/kernel/osrelease")
        fi
    fi
    PROOT_OPTS+=(-b "${INTERP}:/lib/ld-musl-aarch64.so.1")
    if [ -f "${RPATH}/libstdc++.so.6" ]; then
        PROOT_OPTS+=(-b "${RPATH}/libstdc++.so.6:/usr/lib/libstdc++.so.6")
    fi
    if [ -f "${RPATH}/libgcc_s.so.1" ]; then
        PROOT_OPTS+=(-b "${RPATH}/libgcc_s.so.1:/usr/lib/libgcc_s.so.1")
    fi
    if [ -f "${PREFIX}/etc/resolv.conf" ]; then
        PROOT_OPTS+=(-b "${PREFIX}/etc/resolv.conf:/etc/resolv.conf")
    fi
}

# $1=二进制, 其余=参数: 经 proot 绑定运行库运行 (等它结束, 返回它的退出码)。
# 用于: proot-bind 运行模式、打补丁失败时的验证、native 启动失败后的兜底。
proot_bind_run() {
    local bin="$1"; shift
    proot_bind_opts
    proot "${PROOT_OPTS[@]}" env -u LD_PRELOAD "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" "$bin" "$@"
}

# 同一套绑定, 但替换当前进程 (启动路径用): proot-bind 运行模式, 或
# DNS 降级模式下运行未打补丁的 .orig。
proot_bind_exec() {
    local bin="$1"; shift
    proot_bind_opts
    exec proot "${PROOT_OPTS[@]}" env -u LD_PRELOAD \
        "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" "$bin" "$@"
}

# 本地已记录版本; 无记录时从二进制本身探测 (可能为空)
current_version() {
    if [ -f "$VERSION_FILE" ]; then
        cat "$VERSION_FILE"
    else
        run_opencode "$REAL_BIN" --version 2>/dev/null \
            | grep -oE '[0-9]+(\.[0-9]+){1,3}' | head -n1 || true
    fi
}

# 版本比较: 去掉 v 前缀, $1 >= $2 返回 0
version_ge() {
    local a="${1#v}" b="${2#v}"
    [ "$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -n1)" = "$a" ]
}

# 启动检查节流: 距上次检查不足 UPDATE_CHECK_INTERVAL 就跳过。
# 时间戳是 epoch 秒, 存在 $UPDATE_CHECK_STAMP 里, 与进程生命周期无关:
# 关掉 Termux、重启手机都不影响, 到期才会再查。
# 失败也写时间戳 (默认 1 小时后再试, 离线时不会每次启动都卡); 需要立即检查可设
# OPENCODE_UPDATE_CHECK_INTERVAL=0 或 OPENCODE_NO_AUTO_UPDATE=1。
update_check_due() {
    local last now delta
    last="$(cat "$UPDATE_CHECK_STAMP" 2>/dev/null || echo 0)"
    case "$last" in
        ''|*[!0-9]*) last=0 ;;
    esac
    now="$(date +%s)"
    delta=$((now - last))
    # 时间戳在未来 (用户改了系统时间 / 时区): 当作到期, 否则会被卡住一整天
    [ "$delta" -lt 0 ] && return 0
    [ "$delta" -ge "$UPDATE_CHECK_INTERVAL" ]
}

# 记录检查时间。$1=1 成功 (记满一个间隔, 默认 24h);
# $1=0 失败 (1 小时后再试, 避免离线时每次启动都卡, 又不会白等一整天)。
mark_update_checked() {
    local ok="${1:-1}" now
    now="$(date +%s)"
    mkdir -p "$BIN_DIR" 2>/dev/null || true
    if [ "$ok" = "0" ]; then
        printf '%s\n' "$(( now - UPDATE_CHECK_INTERVAL + 3600 ))" >"$UPDATE_CHECK_STAMP" 2>/dev/null || true
    else
        printf '%s\n' "$now" >"$UPDATE_CHECK_STAMP" 2>/dev/null || true
    fi
}

# 远程安装脚本版本 (仓库根目录 VERSION, 只有十几字节)。
# 镜像顺序同其它组件: gh-proxy → jsDelivr → raw。
latest_script_version() {
    local url v bust
    bust="$(date +%s)"
    for url in "${SCRIPT_VERSION_URLS[@]}"; do
        url="${url/__TS__/$bust}"
        v="$(curl -fsSL --connect-timeout 3 --max-time 4 "$url" 2>/dev/null \
            | head -n1 | tr -d '[:space:]')" || v=""
        if [ -n "$v" ]; then
            printf '%s' "$v"
            return 0
        fi
    done
    return 1
}

# $1=远程版本。本地没有记录 (老安装) 时也返回 0, 提示用户更新一次。
script_version_newer() {
    local remote="$1" localv
    [ -n "$remote" ] || return 1
    localv="$(cat "$SCRIPT_VERSION_FILE" 2>/dev/null || true)"
    [ -n "$localv" ] || return 0
    [ "$remote" != "$localv" ] && version_ge "$remote" "$localv"
}

# ---------- 多镜像交叉比对 (与 install.sh 同) ----------
# 安装脚本经第三方镜像分发 (gh-proxy / jsDelivr), 任何一个镜像都能改内容。
# 把各镜像给的副本放在一起比: 版本号相同的副本内容哈希必须一致, 否则拒绝;
# 版本号不同是常态 (jsDelivr 缓存约 12 小时, 新提交后它还是旧版), 取版本最高的那份。
# 局限: 挡不住"改内容的同时把版本号也抬高"的镜像; 真正的防线是签名校验, 暂未做。
# stdin: 每行 "版本 哈希 路径" → 标准输出打印应采用的路径。
# 返回: 0 = 交叉比对通过; 1 = 内容不一致; 2 = 只有一份副本, 无从比对。
pick_consistent_copy() {
    local -a V=() S=() P=()
    local ver sha path top="" chosen="" want="" i n=0
    while read -r ver sha path; do V+=("$ver"); S+=("$sha"); P+=("$path"); done
    [ "${#V[@]}" -gt 0 ] || return 1
    top="$(printf '%s\n' "${V[@]}" | sort -V | tail -1)"
    for i in "${!V[@]}"; do
        [ "${V[$i]}" = "$top" ] || continue
        n=$((n + 1))
        if [ -z "$chosen" ]; then
            chosen="${P[$i]}"; want="${S[$i]}"
        elif [ "${S[$i]}" != "$want" ]; then
            echo "!! 版本 $top 在不同镜像上内容不一致, 已拒绝 (镜像被篡改或缓存损坏)" >&2
            return 1
        fi
    done
    printf '%s' "$chosen"
    [ "$n" -ge 2 ] || return 2
}

# 下载安装脚本: 各镜像各取一份, 交叉比对后运行。
# --yes: 非交互, 跳过 pkg upgrade / 镜像切换 / 存储弹窗。
run_installer_from_remote() {
    local url bust ver file work rc=0 choice="" n=0 k
    local -a VERS=() SHAS=() FILES=()
    bust="$(date +%s)"
    work="$(mktemp -d "$TMP_BASE/opencode-installer.XXXXXX")" || return 1
    # 双引号立即展开路径, 避免 RETURN trap 泄漏到调用方后 $work 未绑定
    # shellcheck disable=SC2064  # 必须双引号: 路径要现在就展开 (原因见上方注释)
    trap "rm -rf '$work'" RETURN
    for url in "${INSTALLER_URLS[@]}"; do
        url="${url/__TS__/$bust}"
        file="$work/$n.sh"
        curl -fsSL --connect-timeout 5 --max-time 90 -o "$file" "$url" 2>/dev/null || continue
        # 镜像出错时可能返回 HTTP 200 的网页, 用版本号那行认一下是不是安装脚本
        ver="$(sed -n 's/^SCRIPT_VERSION="\([^"]*\)"$/\1/p' "$file" | head -1)"
        if [ -z "$ver" ]; then
            echo "!! 镜像返回的内容不是安装脚本, 已忽略: $url" >&2
            rm -f "$file"
            continue
        fi
        VERS+=("$ver")
        SHAS+=("$(sha256sum "$file" | cut -d' ' -f1)")
        FILES+=("$file")
        n=$((n + 1))
    done
    [ "${#FILES[@]}" -gt 0 ] || return 1
    choice="$(for ((k = 0; k < ${#FILES[@]}; k++)); do
                 printf '%s %s %s\n' "${VERS[$k]}" "${SHAS[$k]}" "${FILES[$k]}"
             done | pick_consistent_copy)" || rc=$?
    if [ "$rc" = 1 ]; then
        echo "!! 安装脚本在各镜像上内容不一致, 拒绝执行" >&2
        return 1
    fi
    if [ "$rc" = 2 ]; then
        echo "  只有一个镜像提供了该版本 (其余镜像缓存滞后或不可达), 未能交叉比对" >&2
    fi
    bash "$choice" --yes
    rc=$?
    return "$rc"
}

# 打补丁 + 验证。$1=二进制 $2=未打补丁的原始副本
# 每次都从原始副本重新打, 避免上一次的产物残留。
# (历史: 曾以为 bionic 的 patchelf 0.19.2 处理不了这个二进制, 加过一条"改装 glibc 版
#   patchelf (约 214MB)"的分支。后来查明真因是 --set-rpath, 去掉 rpath 后 bionic 版一直正常,
#   那条分支已于 2026.12 删除; 打补丁失败时直接退到 proot 绑定模式。)
patch_and_verify() {
    local bin="$1" orig="$2"

    cp -f "$orig" "$bin" || return 1
    # 只打 interpreter。**不要加 --set-rpath**: patchelf 0.19.2 在加 rpath 时
    # 会写出运行时 SIGSEGV 的坏文件 (退出码却是 0)。运行库改用 LD_LIBRARY_PATH。
    # interpreter 指向私有 loader 副本 (它读 /sdcard/.oc-resolv, 见上)。
    ensure_musl_loader 2>/dev/null || true
    local interp="$MUSL_LOADER"
    [ -f "$interp" ] || interp="$INTERP"
    patchelf --set-interpreter "$interp" "$bin" 2>/dev/null || return 1

    # 验证 = 原生直跑(不经 proot), 这才代表真正可用
    env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
        "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" \
        "$bin" --version >/dev/null 2>&1 && return 0
    return 1
}

# 当前生效的 DNS 模式: 跟随 OPENCODE_DNS_MODE, auto 时按存储权限探测 (与启动时判定一致)。
# `opencode update` / `--rollback` 这两个子命令不经过启动流程的 apply_dns_mode, 所以现问。
dns_mode_now() { resolve_dns_mode; }

# 换入新版本之前, 把当前的二进制 / 版本号 / 运行模式存成 last-good (供回滚)。
# $1 = 当前的 DNS 模式 (sdcard|proot): 未打补丁的 .orig 只在 proot DNS 模式下运行,
# 那时回滚才需要把上一版的 .orig 一起还原 (否则降级路径仍跑被回滚掉的新版)。
# sdcard 模式下这份副本只写不读, 不留 —— 二进制 265MB, 以前留下的也顺手清掉。
backup_last_good() {
    [ -f "$REAL_BIN" ] || return 0
    cp -f "$REAL_BIN" "$REAL_BIN.last-good" 2>/dev/null || true
    chmod +x "$REAL_BIN.last-good" 2>/dev/null || true
    if [ "$1" = "proot" ] && [ -f "$REAL_BIN.orig" ]; then
        cp -f "$REAL_BIN.orig" "$REAL_BIN.orig.last-good" 2>/dev/null || true
    else
        rm -f "$REAL_BIN.orig.last-good"
    fi
    if [ -f "$VERSION_FILE" ]; then
        cp -f "$VERSION_FILE" "$VERSION_FILE.last-good" 2>/dev/null || true
    fi
    if [ -f "$MODE_FILE" ]; then
        cp -f "$MODE_FILE" "$MODE_FILE.last-good" 2>/dev/null || true
    fi
}

# 回滚到上一次成功安装的二进制 (smoke gate 失败或手动 --rollback)。
restore_last_good() {
    [ -f "$REAL_BIN.last-good" ] || return 1
    cp -f "$REAL_BIN.last-good" "$REAL_BIN" || return 1
    chmod +x "$REAL_BIN"
    # 未打补丁的原件必须跟着回滚: proot DNS 降级跑的是 .orig,
    # 不同步就会"二进制回到旧版、降级路径还在跑刚被回滚的新版"。
    # sdcard 模式不留 .orig.last-good (见 backup_last_good), 那里用不到, 不必提示。
    if [ -f "$REAL_BIN.orig.last-good" ]; then
        if cp -f "$REAL_BIN.orig.last-good" "$REAL_BIN.orig" 2>/dev/null; then
            chmod +x "$REAL_BIN.orig" 2>/dev/null || true
        else
            echo "!! 还原 $REAL_BIN.orig 失败, proot DNS 模式可能仍在跑新版" >&2
        fi
    elif [ "$(dns_mode_now)" = "proot" ] && [ -f "$REAL_BIN.orig" ]; then
        echo "!! 缺少 $REAL_BIN.orig.last-good, 无法同步未打补丁原件" >&2
        echo "   proot DNS 模式可能仍在跑新版; 可执行 opencode update --force 重新下载" >&2
    fi
    if [ -f "$VERSION_FILE.last-good" ]; then
        cp -f "$VERSION_FILE.last-good" "$VERSION_FILE"
    fi
    if [ -f "$MODE_FILE.last-good" ]; then
        cp -f "$MODE_FILE.last-good" "$MODE_FILE"
    fi
    return 0
}

# 下载 → 解压 → 打补丁 → 验证 → 原子换入。失败返回 1 (保留旧二进制)。
do_update() {
    local VERSION="$1"
    echo "==> 下载官方 OpenCode v$VERSION (npm 主源, GitHub Releases / opencode.ai 备选) …"
    local TMP
    TMP="$(mktemp -d "${TMPDIR:-$HOME}/.opencode-update.XXXXXX")" || return 1
    # 同上: 双引号立即展开路径, 避免 RETURN trap 泄漏到调用方后 $TMP 未绑定
    # shellcheck disable=SC2064  # 必须双引号: 路径要现在就展开 (原因见上方注释)
    trap "rm -rf '$TMP'" RETURN
    if ! download_opencode_pkg "$VERSION" "$TMP/cli.tgz"; then
        echo "!! 下载失败: 所有下载源均不可用或网络过慢" >&2
        return 1
    fi

    if ! tar xzf "$TMP/cli.tgz" -C "$TMP"; then
        echo "!! 解压失败" >&2
        return 1
    fi
    # npm 包内是 package/bin/opencode; GitHub/opencode.ai 的 tar.gz 根目录直接是 opencode
    local NEW_BIN="" NEW_P=""
    for NEW_P in "$TMP/package/bin/opencode" "$TMP/opencode"; do
        [ -f "$NEW_P" ] && { NEW_BIN="$NEW_P"; break; }
    done
    [ -n "$NEW_BIN" ] || { echo "!! tarball 内未找到 opencode 二进制" >&2; return 1; }
    chmod +x "$NEW_BIN"
    # 留一份未打补丁的原始二进制
    cp "$NEW_BIN" "$TMP/opencode.orig" || return 1

    # 打补丁必须验证: patchelf 退出码 0 不代表产物可运行。
    # 只打 interpreter (加 rpath 会让 patchelf 0.19.2 产出 SIGSEGV 的坏文件),
    # 运行库由 LD_LIBRARY_PATH 提供。原生直跑不行时退到 proot 绑定运行库模式。
    local mode=native
    echo "==> 打补丁: interpreter (运行库走 LD_LIBRARY_PATH) …"
    if patch_and_verify "$NEW_BIN" "$TMP/opencode.orig"; then
        echo "==> 补丁验证通过 (原生直跑 OK)"
    else
        echo "!! 补丁后的二进制无法原生运行" >&2
        echo "==> 改用 proot 绑定运行库模式…" >&2
        if ! command -v proot >/dev/null 2>&1; then
            # dpkg 选项同 install.sh 的 DPKG_KEEP: 遇到被脚本改过的 resolv.conf 时保留现有文件, 不停下来问
            pkg install -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold proot >/dev/null 2>&1 || true
        fi
        if command -v proot >/dev/null 2>&1 && proot_bind_run "$TMP/opencode.orig" --version >/dev/null 2>&1; then
            mode=proot-bind
            NEW_BIN="$TMP/opencode.orig"
            chmod +x "$NEW_BIN"
            echo "==> proot 绑定模式验证通过" >&2
        else
            echo "!! 新二进制无法运行, 已回滚(旧版保留)" >&2
            return 1
        fi
    fi

    # 换入前保存上一版, 供 smoke gate 失败时回滚。
    # 注意顺序: 必须先备份旧 .orig, 再写新 .orig —— 否则 smoke 失败回滚后
    # proot DNS 降级仍会跑那个已被判定为坏的新版 (只回滚一半)。
    backup_last_good "$(dns_mode_now)"

    # 旧版已备份, 这里才覆盖 .orig (自愈 / 重新打补丁 / proot 降级都用它)
    cp -f "$TMP/opencode.orig" "$REAL_BIN.orig" 2>/dev/null || true
    chmod +x "$REAL_BIN.orig" 2>/dev/null || true

    mv -f "$NEW_BIN" "$REAL_BIN" || return 1
    chmod +x "$REAL_BIN"
    echo "$VERSION" > "$VERSION_FILE"
    echo "$mode" > "$MODE_FILE"

    # 换入后两道离线 gate: --version 能跑, run --help 退出 0。
    # 失败直接回滚, 避免留下"看起来装好了但跑不起来"的新版本。
    local smoke_ok=1
    if ! run_opencode "$REAL_BIN" --version >/dev/null 2>&1; then
        smoke_ok=0
    fi
    if [ "$smoke_ok" = 1 ] && ! run_opencode "$REAL_BIN" run --help >/dev/null 2>&1; then
        smoke_ok=0
    fi
    if [ "$smoke_ok" != 1 ]; then
        if restore_last_good; then
            echo "!! 新版本 smoke test 失败, 已回滚到 $(cat "$VERSION_FILE" 2>/dev/null || echo 未知版本)" >&2
        else
            echo "!! 新版本 smoke test 失败, 且没有 last-good 可回滚" >&2
        fi
        return 1
    fi
    echo "✓ 更新完成: $(run_opencode "$REAL_BIN" --version) (模式: $mode)"
}

# 被 source 时 (测试用) 到此为止, 只加载函数; 正常执行时 return 会失败, 继续往下
return 0 2>/dev/null || true

case "${1:-}" in
    --update|-u|update|upgrade)
        FORCE=0
        if [ "${2:-}" = "--force" ] || [ "${2:-}" = "-f" ]; then FORCE=1; fi

        command -v patchelf >/dev/null 2>&1 \
            || { echo "缺少 patchelf: pkg install patchelf" >&2; exit 1; }

        echo "== 检查最新版本 …"
        VERSION="$(oc_latest_version)"
        [ -n "$VERSION" ] || { echo "!! 无法获取最新版本(网络问题?)" >&2; exit 1; }
        mark_update_checked

        CURRENT="$(current_version)"
        if [ "$FORCE" -eq 0 ] && [ -n "$CURRENT" ] && version_ge "$CURRENT" "$VERSION"; then
            echo "✓ 已是最新 ($CURRENT)"
            exit 0
        fi

        do_update "$VERSION" || exit 1
        ;;
    self-update|--self-update)
        echo "== 检查安装脚本更新 …"
        REMOTE_SCRIPT="$(latest_script_version 2>/dev/null || true)"
        [ -n "$REMOTE_SCRIPT" ] || { echo "!! 无法获取远程版本 (网络问题?)" >&2; exit 1; }
        LOCAL_SCRIPT="$(cat "$SCRIPT_VERSION_FILE" 2>/dev/null || echo 未知)"
        echo "  已安装: $LOCAL_SCRIPT / 远程: $REMOTE_SCRIPT"
        if ! script_version_newer "$REMOTE_SCRIPT"; then
            echo "✓ 安装脚本已是最新"
            mark_update_checked
            exit 0
        fi
        run_installer_from_remote || { echo "!! 安装脚本更新失败" >&2; exit 1; }
        mark_update_checked
        echo "✓ 安装脚本已更新 (重新启动 opencode 生效)"
        ;;
    --rollback|rollback)
        if restore_last_good; then
            echo "✓ 已回滚到 $(cat "$VERSION_FILE" 2>/dev/null || echo 未知版本)"
        else
            echo "!! 没有 last-good 可回滚" >&2
            exit 1
        fi
        ;;
    *)
        # 无 root: resolv.conf 会随网络切换过期, 定期(5 分钟)重测重写。
        # 这一步写的是 $PREFIX/etc/resolv.conf (bionic), 不需要存储权限,
        # proot 降级模式也依赖它。
        refresh_dns_nonroot
        apply_dns_mode
        if [ "$DNS_MODE" = "sdcard" ]; then
            # musl 实际读的是 /sdcard/.oc-resolv (见 ensure_musl_loader), 先保证它存在且最新
            ensure_musl_loader 2>/dev/null || true
            # 只有显式要求 sdcard 时才弹权限窗; auto 模式下拿不到就直接用 proot
            case "${OPENCODE_DNS_MODE:-auto}" in
                sdcard|native) ensure_storage_access || true ;;
            esac
            if root_available && dns53_alive; then
                # root + dns53 常驻: 明确指向本地转发器, 避免沿用上次网络残留的上游 DNS
                printf 'nameserver 127.0.0.1\n' > "$RESOLV_SHIM" 2>/dev/null || true
            else
                # dns53 不在 (没起来/已退出): 回退到 dns-bootstrap 实测出的可用上游
                sync_resolv_shim
            fi
        elif [ ! -s "$RESOLV_SRC" ]; then
            # proot 模式只用 $PREFIX/etc/resolv.conf; 不覆盖它 (避免影响 bionic 子进程)
            echo "!! $RESOLV_SRC 为空, DNS 可能不可用 (可重跑 opencode 或检查 dns53)" >&2
        fi
        # 自动更新: 启动前检查最新版本, 但按持久化时间戳节流 (默认 24 小时一次),
        # 避免每次启动都等网络。成功记满 24h, 失败只等 1h 再试。
        if [ "${OPENCODE_NO_AUTO_UPDATE:-0}" != "1" ] && update_check_due; then
            LATEST="$(oc_latest_version 10)" || true
            if [ -n "$LATEST" ]; then
                mark_update_checked 1
            else
                mark_update_checked 0
            fi
            if [ -n "$LATEST" ]; then
                CURRENT="$(current_version)"
                if [ -z "$CURRENT" ] || ! version_ge "$CURRENT" "$LATEST"; then
                    echo "→ 检测到新版本 $LATEST (当前 ${CURRENT:-未知}), 自动更新…"
                    if do_update "$LATEST"; then
                        echo "→ 更新完毕, 继续启动 opencode…"
                    else
                        echo "!! 自动更新失败, 继续使用现有版本启动" >&2
                        mark_update_checked 0
                    fi
                fi
            fi
            # 顺便检查安装脚本自身是否更新。默认只提示, 不自动执行远程脚本。
            REMOTE_SCRIPT="$(latest_script_version 2>/dev/null || true)"
            if script_version_newer "$REMOTE_SCRIPT"; then
                LOCAL_SCRIPT="$(cat "$SCRIPT_VERSION_FILE" 2>/dev/null || echo 未知)"
                echo "⚠ 安装脚本有更新 ($LOCAL_SCRIPT → $REMOTE_SCRIPT)"
                if [ "${OPENCODE_AUTO_UPDATE_INSTALLER:-0}" = "1" ]; then
                    echo "→ 自动更新安装脚本 (日志: $BIN_DIR/self-update.log)…"
                    if run_installer_from_remote >>"$BIN_DIR/self-update.log" 2>&1; then
                        echo "✓ 安装脚本已更新 (下次启动生效)"
                    else
                        echo "!! 安装脚本自动更新失败, 继续启动" >&2
                    fi
                else
                    echo "  更新: opencode self-update  (本次仍用当前版本启动)"
                fi
            fi
        fi
        # exec 不能调 bash 函数, 先用函数把 RUN_MODE 定好
        RUN_MODE="$(cat "$MODE_FILE" 2>/dev/null || echo native)"
        # 无存储权限: 改用未打补丁的 .orig + proot 绑定 resolv.conf。
        # .orig 或 proot 缺失时不硬切, 保持 native 并给出提示 (见 apply_dns_mode)。
        if [ "$DNS_MODE" = "proot" ] && dns_mode_proot_ready; then
            RUN_MODE="proot-dns"
        fi
        # --standalone: 进程内私有服务, 用完就退, 不连常驻后台服务。
        #   OPENCODE_STANDALONE=1 → 强制 standalone
        #   OPENCODE_STANDALONE=0 → 强制后台服务
        #   未设置 → proot 系模式默认 standalone, native 模式用官方默认
        #
        # 为什么 proot 系模式要默认 standalone: 该模式下后台服务
        # (opencode serve --service) 起来后客户端能拿到结果, 但进程**不退出**
        # —— 表现为 TUI 里输入 /exit 或按 Ctrl+C 后一直停在
        # "Starting background server…", 只能杀进程。standalone 无此问题。
        if [ "${OPENCODE_STANDALONE:-unset}" = "unset" ] && [ "$RUN_MODE" != "native" ]; then
            OPENCODE_STANDALONE=1
        fi
        # 所有子命令都接受 --standalone (2.4.3 实测)。旧版的 api 等子命令会报
        # "Unrecognized flag", 那时靠一张写死的排除表绕开 —— 上游每加一个子命令就得跟着改,
        # 表外的新子命令又会直接报错, 所以删掉了。
        if [ "${OPENCODE_STANDALONE:-0}" = "1" ] \
           && ! printf '%s\n' "$@" | grep -qx -- '--standalone'; then
            set -- --standalone "$@"
        fi
        if [ "$RUN_MODE" = "proot-dns" ]; then
            # 无存储权限: 未打补丁的 .orig + proot 把 $PREFIX/etc/resolv.conf
            # 绑到 /etc/resolv.conf, 完全不碰 /sdcard。
            proot_bind_exec "$REAL_BIN.orig" "$@"
        elif [ "$RUN_MODE" = "native" ]; then
            # 原生直跑: interp 已指向 Termux musl loader, 运行库走 LD_LIBRARY_PATH。
            # 没有 proot 层 → 进程能看到真实内核 (6.6.x-...-android...),
            # Bun 会自行禁用有问题的 epoll_pwait2 (见 kernel_needs_proot 注释)。
            exec env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
                "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" \
                "$REAL_BIN" "$@"
        elif command -v proot >/dev/null 2>&1; then
            # proot-bind 或其它兜底: 靠 proot 把运行库绑到标准路径
            proot_bind_exec "$REAL_BIN" "$@"
        else
            exec env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
                "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" \
                "$REAL_BIN" "$@"
        fi
        ;;
esac
WRAPPER_EOF
    chmod +x "$WRAPPER_PATH"

    # 共享服务入口: 强制 OPENCODE_STANDALONE=0, 不注入 --standalone。
    # 用法: opencode-shared serve --service & 之后 TUI / opencode-shared run 连它。
    local shared_path="$HOME_DIR/.local/bin/opencode-shared"
    cat > "$shared_path" << 'SHARED_EOF'
#!/data/data/com.termux/files/usr/bin/bash
# opencode-shared — 强制共享服务模式 (不注入 --standalone)
export OPENCODE_STANDALONE=0
exec "$(dirname "$0")/opencode" "$@"
SHARED_EOF
    chmod +x "$shared_path"

    ensure_path_rc
    link_prefix_bin || true

    # PATH 陷阱: 官方安装脚本 (opencode.ai/install) 创建的 ~/.opencode/bin
    # 排在 PATH 前面, 里面可能是跑不起来的 glibc 版; 换成 wrapper 副本
    if [ -d "$HOME_DIR/.opencode/bin" ]; then
        if [ -x "$HOME_DIR/.opencode/bin/opencode" ]; then
            if ! head -3 "$HOME_DIR/.opencode/bin/opencode" | grep -q 'opencode wrapper'; then
                warn "检测到官方脚本残留 (~/.opencode/bin/opencode, 非 wrapper), 替换…"
            fi
            cp "$WRAPPER_PATH" "$HOME_DIR/.opencode/bin/opencode"
            chmod +x "$HOME_DIR/.opencode/bin/opencode"
            cp "$shared_path" "$HOME_DIR/.opencode/bin/opencode-shared" 2>/dev/null || true
            chmod +x "$HOME_DIR/.opencode/bin/opencode-shared" 2>/dev/null || true
            info "已同步 wrapper 到 ~/.opencode/bin (PATH 陷阱修复)"
        fi
    fi
    ok "启动 wrapper 已生成: $WRAPPER_PATH"
}

# ---------- 验证 ----------
verify() {
    local ver mode
    ver=$(OPENCODE_NO_AUTO_UPDATE=1 PATH="$HOME_DIR/.local/bin:$PATH" "$WRAPPER_PATH" --version 2>/dev/null) \
        || fail "验证失败: opencode 无法运行"
    mode=$(cat "$MODE_FILE" 2>/dev/null || echo unknown)
    ok "安装成功: $ver (运行模式: $mode)"
    if [ "$(readlink -f "$PREFIX/bin/opencode" 2>/dev/null)" = "$(readlink -f "$WRAPPER_PATH" 2>/dev/null)" ]; then
        ok "命令链接: $PREFIX/bin/opencode (当前会话立即可用)"
    fi
    local dns_mode
    dns_mode="$(cat "$OPENCODE_DIR/.dns-mode" 2>/dev/null || echo sdcard)"
    if [ "$dns_mode" = "proot" ]; then
        if command -v proot >/dev/null 2>&1 && [ -x "$REAL_BIN.orig" ]; then
            ok "DNS 模式: proot (无存储权限可用; 授权后自动切回 sdcard)"
        else
            warn "DNS 模式为 proot, 但缺少 proot 或 $REAL_BIN.orig"
        fi
    elif [ "$mode" = "native" ]; then
        [ -f "$MUSL_LOADER" ] && ok "私有 musl loader: $MUSL_LOADER" \
            || warn "私有 musl loader 缺失, DNS 可能不可用"
        [ -s "$RESOLV_SHIM" ] && ok "DNS 配置: $RESOLV_SHIM" \
            || warn "DNS shim 缺失 ($RESOLV_SHIM), 联网可能超时"
    fi
}

# ---------- 卸载 ----------
uninstall() {
    warn "将卸载 OpenCode 并移除 wrapper…"
    # 只删指向本 wrapper 的链接, 不碰其他同名文件; 之前备份过的原文件还原
    local link="$PREFIX/bin/opencode" backup="$PREFIX/bin/opencode.pre-opencode-termux.bak"
    if [ -L "$link" ] && [ "$(readlink -f "$link" 2>/dev/null)" = "$(readlink -f "$WRAPPER_PATH" 2>/dev/null)" ]; then
        rm -f "$link"
        ok "已移除 $link"
    fi
    if [ -e "$backup" ] && [ ! -e "$link" ]; then
        mv -f "$backup" "$link" && warn "已还原原先的 $link"
    fi
    rm -f "$WRAPPER_PATH" "$HOME_DIR/.local/bin/opencode-shared"
    rm -rf "$OPENCODE_DIR"
    rm -f "$RESOLV_SHIM"
    if [ -d "$HOME_DIR/.opencode/bin" ]; then
        rm -f "$HOME_DIR/.opencode/bin/opencode" "$HOME_DIR/.opencode/bin/opencode-shared"
    fi
    ok "已卸载"
    warn "dns53 独立组件已保留 — codex 等其他 musl 程序可能依赖它"
    warn "如需一并移除: bash ~/.local/share/dns53/install.sh --uninstall"
    exit 0
}

# ---------- 配置指引 ----------
show_guide() {
    echo
    echo "=============================================================="
    echo "  安装完成! 下一步: 配置模型"
    echo "=============================================================="
    echo
    echo "  OpenCode 支持 Anthropic 兼容端点 (DeepSeek 提供):"
    echo "    export ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic"
    echo "    export ANTHROPIC_AUTH_TOKEN=sk-你的APIKey"
    echo "    export ANTHROPIC_MODEL=deepseek-v4-flash"
    echo "    (持久化: 追加到 ~/.bashrc)"
    echo
    echo "  常用命令:"
    echo "    opencode                  启动"
    echo "    opencode update           更新到最新版"
    echo "    opencode update --force   已最新也强制重装"
    echo "    opencode --rollback       回滚到上一版 (更新失败会自动回滚)"
    echo "    opencode self-update      更新安装脚本自身 (发现新版会提示)"
    echo "    opencode-shared serve --service &   启动共享服务"
    echo "    opencode-shared run ...   走共享服务 (不注入 --standalone)"
    echo "    启动检查默认 24 小时一次; OPENCODE_UPDATE_CHECK_INTERVAL=0 可每次检查"
    echo "    重跑本脚本即更新           (bash <(curl -fsSL …/install.sh))"
    echo "    重跑本脚本 --uninstall    卸载"
    echo
    echo "  当前会话即可使用: opencode   (已链接到 $PREFIX/bin/opencode)"
    echo "  如果仍提示找不到命令: exec \$SHELL -l 或新开一个会话。"
    echo "  注意: 仅把 Termux 切到后台再点开, 不算新会话, 不会重读 .bashrc。"
    echo
    if [ "$DNS_MODE_DEFAULT" = "proot" ]; then
        echo "  DNS: 无存储权限, 已启用 proot 降级模式 (不依赖 /sdcard)"
        echo "       授予存储权限后会自动切回 sdcard 模式: termux-setup-storage"
        echo
    else
        echo "  DNS: sdcard 模式; 若以后收回存储权限, 启动时会自动切到 proot 模式"
        echo
    fi
    echo "  建议的 Android 设置 (防止 Termux 被系统杀后台):"
    echo "    1. 开发者选项 → 停止限制子进程: 开启"
    echo "    2. 系统设置 → 应用 → Termux → 电池: 不优化"
    echo "    3. 后台活动 / 自启动: 设为无限制"
    echo
    echo "  官方文档: https://opencode.ai/docs"
    echo "=============================================================="
}

# ---------- 共享存储权限 ----------
# 无 root 时 DNS 兜底依赖 /sdcard/.oc-resolv (musl 只认 loader 里编译死的路径,
# 而 app 私有目录的路径都超过 22 字符的字符串上限, 只有 /sdcard 够短)。
# 所以安装阶段就要拿到共享存储权限。
#
# termux-setup-storage 是两阶段的, 必须调两次:
#   第 1 次 → 只弹 Android 权限窗 (用户点"允许")
#   第 2 次 → 权限到位后才会在 Termux 里问 "Do you want to continue? (y/n)"
#            (重建 ~/storage 软链)
# 两次都用 printf 'y' 喂 stdin, 避免脚本卡在交互提问上。
ensure_storage_permission() {
    local interactive="${1:-1}"
    local probe="/sdcard/.oc-write-test.$$" i ok=0
    if ( : >"$probe" ) 2>/dev/null; then
        rm -f "$probe" 2>/dev/null
        ok "存储权限已就绪"
        return 0
    fi
    if ! command -v termux-setup-storage >/dev/null 2>&1; then
        warn "缺少 termux-setup-storage, 跳过存储权限检查"
        return 1
    fi
    if [ "$interactive" != "1" ]; then
        warn "非交互模式: 未获得存储权限, 跳过弹窗 (DNS 可能超时)"
        warn "  请手动允许 Termux 存储权限, 或运行: termux-setup-storage"
        return 1
    fi
    # shellcheck disable=SC1111  # 中文引号是给用户看的
    info "需要存储权限 (DNS 配置放在 /sdcard/.oc-resolv), 请在手机上点“允许”…"
    printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
    for i in $(seq 1 60); do
        ( : >"$probe" ) 2>/dev/null && { ok=1; break; }
        sleep 1
    done
    rm -f "$probe" 2>/dev/null
    if [ "$ok" = 1 ]; then
        # 第 2 次: 权限到位后才会问 y/n, 顺便把 ~/storage 软链建好
        printf 'y\n' | termux-setup-storage >/dev/null 2>&1 || true
        ok "存储权限已授予"
        return 0
    fi
    warn "未获得存储权限: 继续安装, 但 opencode 联网时 DNS 会超时"
    warn "  请在手机上允许 Termux 的存储权限, 或手动执行 termux-setup-storage"
    return 1
}

# ---------- 主流程 ----------
main() {
    NONINTERACTIVE=0
    case "${1:-}" in
        --uninstall) uninstall ;;
        --yes|-y) NONINTERACTIVE=1 ;;
    esac

    info "opencode-termux 安装脚本 v$SCRIPT_VERSION — 仅支持 Termux aarch64"
    check_environment
    # 先把之前卡住的包补配置完 (见 DPKG_KEEP 的说明), 否则下面的 pkg install / upgrade 都会再卡住
    repair_dpkg
    STORAGE_OK=0
    if [ "$NONINTERACTIVE" = "1" ]; then
        info "非交互模式: 跳过 pkg upgrade / 镜像切换 / 存储权限弹窗"
        ensure_storage_permission 0 && STORAGE_OK=1 || true
    else
        ensure_storage_permission && STORAGE_OK=1 || true
        fix_mirror
        upgrade_packages
    fi
    # 拿不到存储权限 → 自动降级到 proot DNS 模式 (安装 proot 作为降级路径)
    if [ "$STORAGE_OK" != "1" ]; then
        if ensure_proot; then
            DNS_MODE_DEFAULT="proot"
            warn "无存储权限: DNS 将走 proot 模式 (不依赖 /sdcard)"
            warn "  之后授予存储权限会自动切回 sdcard, 无需重装"
        fi
    fi
    install_dependencies
    install_musl_libs
    install_dns53
    install_opencode
    write_wrapper
    verify
    if [ "$NONINTERACTIVE" != "1" ]; then
        show_guide
    fi
}

# 被 source 时 (测试用) 只加载函数, 不安装; 正常执行时 return 会失败, 于是执行 main。
# (不拿 BASH_SOURCE 和 $0 比: 那样 `curl … | bash` 的用法会两条路径对不上而不安装)
return 0 2>/dev/null || main "$@"
