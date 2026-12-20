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
#   OPENCODE_DOWNLOAD_SOURCE=auto
#                               下载源: auto / npm / opencode / ghproxy / github
#                               auto = npm → opencode.ai → gh-proxy (Chinese profile) → GitHub
#   OPENCODE_LANG=en|zh-CN      界面语言 (优先于持久配置; en=official, zh-CN=china)
#   OPENCODE_DOWNLOAD_MAX_TIME=0
#                               下载总时长上限 (秒); 0 = 不限 (默认)
#                               连续 120 秒低于 1KB/s 会自动换源
#   OPENCODE_KEEP_LAST_GOOD=0   更新前不保留上一版 (省 265MB 和写入), --rollback 不可用;
#                               未设置时读取安装时的选择
#                               (~/.local/opencode/.keep-last-good), 默认保留
# ============================================================
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
HOME_DIR="$HOME"
BIN_DIR="$HOME_DIR/.local/opencode"
# Language: OPENCODE_LANG > ~/.config/opencode-termux/config > LC_ALL/LC_MESSAGES/LANG > English
CONFIG_FILE="${XDG_CONFIG_HOME:-$HOME_DIR/.config}/opencode-termux/config"
declare -gA LC=()
normalize_lang() {
    case "${1:-}" in
        en|en-*|en_*|EN|EN-*|EN_*) printf 'en' ;;
        zh|zh-*|zh_*|ZH|ZH-*|ZH_*) printf 'zh-CN' ;;
        *) return 1 ;;
    esac
}
config_read_lang() {
    local f="$CONFIG_FILE" v=""
    [ -f "$f" ] || return 1
    v="$(sed -n 's/^[[:space:]]*lang[[:space:]]*=[[:space:]]*//p' "$f" 2>/dev/null | tail -n1 | tr -d '\r' | sed 's/[[:space:]]*$//')"
    [ -n "$v" ] || return 1
    normalize_lang "$v"
}
# shellcheck disable=SC2120  # $1 可选: 多数调用点不传参 (按 环境变量/配置/LANG 解析)
resolve_lang() {
    local explicit="${1:-}" v=""
    if [ -n "$explicit" ]; then
        if v="$(normalize_lang "$explicit")"; then printf '%s' "$v"; return 0; fi
        return 1
    fi
    if [ -n "${OPENCODE_LANG:-}" ]; then
        if v="$(normalize_lang "$OPENCODE_LANG")"; then printf '%s' "$v"; return 0; fi
    fi
    if v="$(config_read_lang)"; then printf '%s' "$v"; return 0; fi
    for v in "${LC_ALL:-}" "${LC_MESSAGES:-}" "${LANG:-}"; do
        [ -n "$v" ] || continue
        if v="$(normalize_lang "$v")"; then printf '%s' "$v"; return 0; fi
    done
    printf 'en'
}
source_profile_for_lang() {
    case "${1:-}" in
        zh-CN) printf 'china' ;;
        *) printf 'official' ;;
    esac
}
# 来源 profile 与界面语言解耦: 语言只决定文案, 下载来源可以单独指定。
# 优先级: 显式参数 (--profile) > OPENCODE_SOURCE_PROFILE > 配置文件 (profile=) > 语言映射。
normalize_profile() {
    case "${1:-}" in
        official|global|en|en-*|en_*|EN|EN-*|EN_*) printf 'official' ;;
        china|cn|zh|zh-*|zh_*|ZH|ZH-*|ZH_*) printf 'china' ;;
        *) return 1 ;;
    esac
}
config_read_profile() {
    local f="$CONFIG_FILE" v=""
    [ -f "$f" ] || return 1
    v="$(sed -n 's/^[[:space:]]*profile[[:space:]]*=[[:space:]]*//p' "$f" 2>/dev/null | tail -n1 | tr -d '\r' | sed 's/[[:space:]]*$//')"
    [ -n "$v" ] || return 1
    normalize_profile "$v"
}
# shellcheck disable=SC2120  # $1 可选: 多数调用点不传参 (按 环境变量/配置/语言 解析)
resolve_source_profile() {
    local explicit="${1:-}" v=""
    if [ -n "$explicit" ]; then
        if v="$(normalize_profile "$explicit")"; then printf '%s' "$v"; return 0; fi
        return 1
    fi
    if [ -n "${OPENCODE_SOURCE_PROFILE:-}" ]; then
        if v="$(normalize_profile "$OPENCODE_SOURCE_PROFILE")"; then printf '%s' "$v"; return 0; fi
    fi
    if v="$(config_read_profile)"; then printf '%s' "$v"; return 0; fi
    source_profile_for_lang "$LANG_CODE"
}
msg() {
    local key="$1"; shift
    if [ -n "${LC[$key]+x}" ]; then
        # shellcheck disable=SC2059
        printf "${LC[$key]}" "$@"
    else
        printf '%s' "$key"
    fi
}
LANG_CODE="$(resolve_lang)"
SOURCE_PROFILE="$(resolve_source_profile)"
W_LOCALE_FILE="$BIN_DIR/locales/$LANG_CODE.sh"
[ -f "$W_LOCALE_FILE" ] || W_LOCALE_FILE="$BIN_DIR/locales/en.sh"
if [ -f "$W_LOCALE_FILE" ]; then
    # shellcheck disable=SC1090
    . "$W_LOCALE_FILE" || true
fi
unset W_LOCALE_FILE
# keep_last_good 与安装器共用同一份配置文件名 ($OPENCODE_DIR/.keep-last-good)
OPENCODE_DIR="$BIN_DIR"
REAL_BIN="$BIN_DIR/opencode"
VERSION_FILE="$BIN_DIR/.version"
# 启动检查的节流时间戳。持久化在磁盘上, 不是进程内计时器:
# 杀掉 Termux / 重开 App 都不会重置它, 只有到点才会再查一次。
UPDATE_CHECK_STAMP="$BIN_DIR/.last-update-check"
UPDATE_CHECK_INTERVAL="${OPENCODE_UPDATE_CHECK_INTERVAL:-86400}"
case "$UPDATE_CHECK_INTERVAL" in
    ''|*[!0-9]*) UPDATE_CHECK_INTERVAL=86400 ;;
esac
INTERP="$PREFIX/lib/ld-musl-aarch64.so.1"
MUSL_LIBS="$PREFIX/lib/musl"     # native 模式的 LD_LIBRARY_PATH
# 临时目录的根: 优先 $TMPDIR (Termux 总会设置), 否则 $PREFIX/tmp —— 后者不一定存在,
# 得先建出来, 否则下面的 mktemp 会失败
TMP_BASE="${TMPDIR:-$PREFIX/tmp}"
mkdir -p "$TMP_BASE" 2>/dev/null || true
# opencode 内置的终端守护进程 opencode-pty 把 Unix socket 目录硬编码在
# /tmp/opencode-pty-<uid>; Android 的 /tmp 归 shell 用户, App 不可写 → daemon
# 启动即 EACCES, 不写 service.json, 终端/控制台报 "无法创建终端 ENOENT ...
# service.json"。0.6.0 支持 OPENCODE_PTY_SOCKET_DIR, 改指 Termux 可写的 tmp。
# 注意 sun_path 上限 108 字节: 还要拼上 /opencode-pty-<uid>/<32hex>.sock。
if [ -z "${OPENCODE_PTY_SOCKET_DIR:-}" ]; then
    _pty_uid="$(id -u 2>/dev/null || printf '0')"
    _pty_max=$((107 - 52 - ${#_pty_uid}))
    mkdir -p "$PREFIX/tmp" 2>/dev/null || true
    for _pty_dir in "$TMP_BASE" "$PREFIX/tmp"; do
        case "$_pty_dir" in /*) ;; *) continue ;; esac
        if [ -d "$_pty_dir" ] && [ -w "$_pty_dir" ] \
           && [ "${#_pty_dir}" -le "$_pty_max" ]; then
            export OPENCODE_PTY_SOCKET_DIR="$_pty_dir"
            break
        fi
    done
    unset _pty_uid _pty_max _pty_dir
fi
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
if [ "$SOURCE_PROFILE" = "china" ]; then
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
else
    # English profile: official GitHub raw only (no mirrors)
    SCRIPT_VERSION_URLS=(
        "https://raw.githubusercontent.com/xkxxs/opencode-termux/main/VERSION?t=__TS__"
    )
    INSTALLER_URLS=(
        "https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh?t=__TS__"
    )
fi
# dns53 独立组件 (与 agent 目录解耦)
DNS53_DIR="${XDG_DATA_HOME:-$HOME_DIR/.local/share}/dns53"
DNS_BOOT="$DNS53_DIR/dns-bootstrap.js"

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
# shellcheck disable=SC2120  # $1 可选: 安装器不传 (用默认 20s), wrapper 会传 10
oc_latest_version() {
    local timeout="${1:-20}" v=""
    v="$(curl -fsSL --max-time "$timeout" "$UPDATE_API" 2>/dev/null \
        | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)" || v=""
    if [ -z "$v" ]; then
        if [ "$SOURCE_PROFILE" = "official" ]; then
            v="$(npm view --registry=https://registry.npmjs.org @opencode/cli version --fetch-timeout=10000 --fetch-retries=0 2>/dev/null | tail -1)" || v=""
        else
            v="$(npm view @opencode/cli version --fetch-timeout=10000 --fetch-retries=0 2>/dev/null | tail -1)" || v=""
        fi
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
    if [ "$SOURCE_PROFILE" != "official" ]; then
        printf 'https://registry.npmmirror.com/%s/%s/-/%s-%s.tgz\n' "$scope" "$name" "$name" "$1"
    fi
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
        local -a sums_urls=()
        if [ "$SOURCE_PROFILE" != "official" ]; then
            sums_urls+=("$OPENCODE_GH_PROXY/https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS")
        fi
        sums_urls+=("https://github.com/anomalyco/opencode/releases/download/v$ver/SHA256SUMS")
        for out in "${sums_urls[@]}"; do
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
    if [ "$SOURCE_PROFILE" = "official" ]; then
        out="$(npm view --registry=https://registry.npmjs.org "$NPM_PKG@$ver" dist.tarball dist.integrity 2>/dev/null)" || out=""
    else
        out="$(npm view "$NPM_PKG@$ver" dist.tarball dist.integrity 2>/dev/null)" || out=""
    fi
    tarball="$(printf '%s\n' "$out" | sed -n "s/^dist\.tarball = '\(.*\)'$/\1/p" | head -1)"
    integ="$(printf '%s\n' "$out" | sed -n "s/^dist\.integrity = '\(.*\)'$/\1/p" | head -1)"
    if [ -z "$integ" ]; then
        # scoped 包名在 URL 里要转义: @opencode/cli-… → @opencode%2fcli-…
        scope="${NPM_PKG%%/*}"; name="${NPM_PKG#*/}"
        local -a regs=()
        if [ "$SOURCE_PROFILE" = "official" ]; then
            regs=(https://registry.npmjs.org)
        else
            regs=("$(npm config get registry 2>/dev/null)" https://registry.npmmirror.com https://registry.npmjs.org)
        fi
        for reg in "${regs[@]}"; do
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
                printf '!! %s\n' "$(msg UNPACK_FAILED_SWITCH "$url")" >&2
                rm -f "$out"
                return 2
            fi
            printf '!! %s\n' "$(msg VERIFY_FAILED_SWITCH "$kind" "$url")" >&2
            rm -f "$out"
            return 2
        fi
        printf '!! %s\n' "$(msg DOWNLOAD_ATTEMPT_FAILED "$i" "$url")" >&2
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
                if [ "$SOURCE_PROFILE" = "official" ]; then
                    npm_urls+=("$url")
                else
                    case "$url" in
                        *registry.npmjs.org*)     alt="${url/registry.npmjs.org/registry.npmmirror.com}"
                                                  npm_urls+=("$alt" "$url") ;;
                        *registry.npmmirror.com*) alt="${url/registry.npmmirror.com/registry.npmjs.org}"
                                                  npm_urls+=("$url" "$alt") ;;
                        *) npm_urls+=("$url") ;;
                    esac
                fi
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
                ghproxy)  if [ "$SOURCE_PROFILE" != "official" ]; then tar_urls+=("$px_url"); fi ;;
                github)   tar_urls+=("$gh_url") ;;
                *)        if [ "$SOURCE_PROFILE" = "official" ]; then
                              tar_urls+=("$oc_url" "$gh_url")
                          else
                              tar_urls+=("$oc_url" "$px_url" "$gh_url")
                          fi ;;
            esac
        fi
    fi

    for u in "${npm_urls[@]}"; do plan+=("npm"$'\t'"$u"$'\t'"$integ"); done
    for u in "${tar_urls[@]}"; do plan+=("tar"$'\t'"$u"$'\t'"$sha"); done

    if [ "${#plan[@]}" -eq 0 ]; then
        printf '!! %s\n' "$(msg NO_DOWNLOAD_SOURCES "$ver")" >&2
        printf '   %s\n' "$(msg SWITCH_NETWORK_RETRY)" >&2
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
    printf '!! %s\n' "$(msg ALL_SOURCES_FAILED_SPEED "$((OPENCODE_DOWNLOAD_SPEED_LIMIT / 1024))" "$OPENCODE_DOWNLOAD_SPEED_TIME")" >&2
    printf '   %s\n' "$(msg SWITCH_NETWORK_RETRY)" >&2
    return 1
}

# resolv.conf 会随网络切换 (Wi-Fi/移动数据/DNS 变化) 失效, 每 5 分钟重测重写一次。
refresh_dns() {
    [ -f "$DNS_BOOT" ] || return 0
    command -v node >/dev/null 2>&1 || return 0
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

# ---- DNS 兜底 (无 root) --------------------------------------------------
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

# 存储权限是硬性前提: DNS 配置只能放在 /sdcard/.oc-resolv (见 ensure_musl_loader)。
# 安装时已请求过权限; 运行时只做写探测, 不再弹窗。安卓不会主动收回权限,
# 只有用户手动关闭才会丢 —— 那种情况直接报错退出, 不带着坏 DNS 硬跑。
require_storage_access() {
    local probe="/sdcard/.oc-write-test.$$"
    ( : >"$probe" ) 2>/dev/null && { rm -f "$probe" 2>/dev/null; return 0; }
    printf '%s\n' "$(msg W_STORAGE_DENIED_LINE1)" >&2
    printf '%s\n' "$(msg W_STORAGE_DENIED_LINE2)" >&2
    return 1
}

# 运行 opencode 二进制: 原生直跑 (interp 已指向私有 musl loader, 运行库走
# LD_LIBRARY_PATH)。进程能看到真实内核 (6.6.x-...-android...), Bun 会自行
# 禁用有问题的 epoll_pwait2 路径, 不需要任何额外运行层。
run_opencode() {
    local bin="$1"; shift
    env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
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
            printf '!! %s\n' "$(msg PICK_INCONSISTENT "$top")" >&2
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
            printf '%s\n' "$(msg W_HTML_NOT_INSTALLER "$url")" >&2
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
        printf '%s\n' "$(msg W_INSTALLER_MISMATCH)" >&2
        return 1
    fi
    if [ "$rc" = 2 ]; then
        printf '%s\n' "$(msg W_INSTALLER_SINGLE)" >&2
    fi
    OPENCODE_LANG="$LANG_CODE" bash "$choice" --yes
    rc=$?
    return "$rc"
}

# 打补丁 + 验证。$1=二进制
# 就地打: 补丁只改 interpreter, 重复施加是幂等的, 所以不保留未打补丁的副本;
# 验证不过返回非零, 由调用方整份重新下载。
# (历史: 曾以为 bionic 的 patchelf 0.19.2 处理不了这个二进制, 加过一条"改装 glibc 版
#   patchelf (约 214MB)"的分支。后来查明真因是 --set-rpath, 去掉 rpath 后 bionic 版一直正常,
#   那条分支已于 2026.12 删除; 打补丁失败时直接报错, 不再有降级运行方式。)
patch_and_verify() {
    local bin="$1"

    # 调用方可能把二进制放在 mktemp 出来的文件里 (权限 600), 先补可执行位
    chmod +x "$bin" 2>/dev/null || return 1
    # 只打 interpreter。**不要加 --set-rpath**: patchelf 0.19.2 在加 rpath 时
    # 会写出运行时 SIGSEGV 的坏文件 (退出码却是 0)。运行库改用 LD_LIBRARY_PATH。
    # interpreter 指向私有 loader 副本 (它读 /sdcard/.oc-resolv, 见上)。
    ensure_musl_loader 2>/dev/null || true
    local interp="$MUSL_LOADER"
    [ -f "$interp" ] || interp="$INTERP"
    patchelf --set-interpreter "$interp" "$bin" 2>/dev/null || return 1

    # 验证 = 原生直跑, 这才代表真正可用
    env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
        "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" \
        "$bin" --version >/dev/null 2>&1
}

# 是否保留上一版用于回滚。优先级:
#   OPENCODE_KEEP_LAST_GOOD 环境变量 > 安装时的选择 ($OPENCODE_DIR/.keep-last-good) > 默认保留。
# 关闭后省掉一份 265MB 副本和每次更新的写入开销, 代价是更新失败时无法 --rollback。
keep_last_good() {
    case "${OPENCODE_KEEP_LAST_GOOD:-}" in
        0|false|no|off) return 1 ;;
        1|true|yes|on) return 0 ;;
    esac
    case "$(cat "$OPENCODE_DIR/.keep-last-good" 2>/dev/null)" in
        0|false|no|off) return 1 ;;
    esac
    return 0
}

# 换入新版本之前, 把当前的二进制 / 版本号存成 last-good (供回滚)。
# 只需要当前运行的二进制: 运行方式已统一为 native, 没有别的副本要同步。
# 先写临时文件再原子换入: 更新中途被杀 (Ctrl-C / 系统杀后台) 不会把 last-good
# 留成半截文件 —— 半截的 last-good 一旦被 --rollback 换入, 就是"回滚到一个坏版本"。
backup_last_good() {
    if ! keep_last_good; then
        # 关闭时顺手清掉旧版本留下的副本 (含上次中断留下的临时文件), 让磁盘真正省下来
        rm -f "$REAL_BIN.last-good" "$VERSION_FILE.last-good" \
              "$REAL_BIN".last-good.tmp.* 2>/dev/null || true
        return 0
    fi
    [ -f "$REAL_BIN" ] || return 0
    local tmp="$REAL_BIN.last-good.tmp.$$"
    rm -f "$tmp" 2>/dev/null || true
    if cp -f "$REAL_BIN" "$tmp" 2>/dev/null; then
        chmod +x "$tmp" 2>/dev/null || true
        # 同目录内 mv 是原子替换; 换入失败就只清掉临时文件, 原有 last-good 保持不动
        mv -f "$tmp" "$REAL_BIN.last-good" 2>/dev/null || rm -f "$tmp" 2>/dev/null || true
    else
        # 拷贝失败 (磁盘满等): 不动原有 last-good, 只清掉半截临时文件
        rm -f "$tmp" 2>/dev/null || true
    fi
    if [ -f "$VERSION_FILE" ]; then
        cp -f "$VERSION_FILE" "$VERSION_FILE.last-good" 2>/dev/null || true
    fi
}

# 回滚到上一次成功安装的二进制 (smoke gate 失败或手动 --rollback)。
# 先复制到临时文件并真的跑一次 --version, 验证通过才原子换入: 坏掉的 last-good
# (半截文件 / 运行库不兼容) 不会覆盖当前还能用的版本。
# 返回: 0 = 已回滚; 1 = 没有 last-good 或换入失败; 2 = last-good 跑不起来, 已拒绝。
restore_last_good() {
    [ -f "$REAL_BIN.last-good" ] || return 1
    local tmp="$REAL_BIN.rollback.tmp.$$"
    rm -f "$tmp" 2>/dev/null || true
    cp -f "$REAL_BIN.last-good" "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 1; }
    chmod +x "$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null || true; return 1; }
    if ! run_opencode "$tmp" --version >/dev/null 2>&1; then
        rm -f "$tmp" 2>/dev/null || true
        return 2
    fi
    mv -f "$tmp" "$REAL_BIN" || { rm -f "$tmp" 2>/dev/null || true; return 1; }
    chmod +x "$REAL_BIN" 2>/dev/null || true
    if [ -f "$VERSION_FILE.last-good" ]; then
        cp -f "$VERSION_FILE.last-good" "$VERSION_FILE" 2>/dev/null || true
    fi
    return 0
}

# ---------- 更新锁 ----------
# 两个终端同时启动 (或一个在 opencode update、另一个触发启动自动更新) 会各自下载一份
# 265MB 并交叉换入; 其中一个 smoke 失败回滚时, 还可能把另一个刚装好的版本换回去。
# 这里用 mkdir 原子锁 (Termux 默认没有 flock): 拿不到锁的一方直接跳过本次更新。
# 持有者被杀 (锁没来得及释放) 时, 后来者按 pid 判定已死就接管, 锁不会永久卡住。
UPDATE_LOCK_DIR="$BIN_DIR/.update.lock"

lock_holder_alive() {
    local pid="${1:-}"
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$pid" -gt 0 ] || return 1
    kill -0 "$pid" 2>/dev/null
}

acquire_update_lock() {
    local pid
    mkdir -p "$BIN_DIR" 2>/dev/null || true
    if mkdir "$UPDATE_LOCK_DIR" 2>/dev/null; then
        printf '%s\n' "$$" >"$UPDATE_LOCK_DIR/pid" 2>/dev/null || true
        return 0
    fi
    pid="$(cat "$UPDATE_LOCK_DIR/pid" 2>/dev/null || true)"
    if lock_holder_alive "$pid"; then
        return 1
    fi
    # 陈旧锁 (持有者已死 / pid 文件缺失): 接管
    rm -rf "$UPDATE_LOCK_DIR" 2>/dev/null || true
    mkdir "$UPDATE_LOCK_DIR" 2>/dev/null || return 1
    printf '%s\n' "$$" >"$UPDATE_LOCK_DIR/pid" 2>/dev/null || true
    return 0
}

release_update_lock() {
    local pid
    pid="$(cat "$UPDATE_LOCK_DIR/pid" 2>/dev/null || true)"
    [ "$pid" = "$$" ] || return 0
    rm -rf "$UPDATE_LOCK_DIR" 2>/dev/null || true
}

# $1=函数名, 其余=参数: 在更新锁内执行。锁被占用返回 2 (已打印提示),
# 否则返回该函数的退出码。
with_update_lock() {
    local fn="$1"; shift
    local rc=0
    if ! acquire_update_lock; then
        printf '%s\n' "$(msg W_UPDATE_BUSY)" >&2
        return 2
    fi
    "$fn" "$@" || rc=$?
    release_update_lock
    return "$rc"
}

# 下载 → 解压 → 打补丁 → 验证 → 原子换入。失败返回 1 (保留旧二进制)。
do_update() {
    local VERSION="$1"
    printf '%s\n' "$(msg W_DO_UPDATE_DOWNLOADING "$VERSION")"
    local TMP
    TMP="$(mktemp -d "${TMPDIR:-$HOME}/.opencode-update.XXXXXX")" || return 1
    # 同上: 双引号立即展开路径, 避免 RETURN trap 泄漏到调用方后 $TMP 未绑定
    # shellcheck disable=SC2064  # 必须双引号: 路径要现在就展开 (原因见上方注释)
    trap "rm -rf '$TMP'" RETURN
    if ! download_opencode_pkg "$VERSION" "$TMP/cli.tgz"; then
        printf '%s\n' "$(msg W_DO_UPDATE_DOWNLOAD_FAIL)" >&2
        return 1
    fi

    if ! tar xzf "$TMP/cli.tgz" -C "$TMP"; then
        printf '%s\n' "$(msg W_UNPACK_FAILED)" >&2
        return 1
    fi
    # npm 包内是 package/bin/opencode; GitHub/opencode.ai 的 tar.gz 根目录直接是 opencode
    local NEW_BIN="" NEW_P=""
    for NEW_P in "$TMP/package/bin/opencode" "$TMP/opencode"; do
        [ -f "$NEW_P" ] && { NEW_BIN="$NEW_P"; break; }
    done
    [ -n "$NEW_BIN" ] || { printf '%s\n' "$(msg W_BIN_MISSING)" >&2; return 1; }
    chmod +x "$NEW_BIN"

    # 打补丁必须验证: patchelf 退出码 0 不代表产物可运行。
    # 只打 interpreter (加 rpath 会让 patchelf 0.19.2 产出 SIGSEGV 的坏文件),
    # 运行库由 LD_LIBRARY_PATH 提供。就地打, 不保留未打补丁的副本。
    printf '%s\n' "$(msg W_PATCHING)"
    if ! patch_and_verify "$NEW_BIN"; then
        printf '%s\n' "$(msg W_PATCH_FAILED_UPDATE)" >&2
        return 1
    fi
    printf '%s\n' "$(msg W_PATCH_OK_UPDATE)"

    # 换入前保存上一版 (长期备份, 供 opencode --rollback)。
    backup_last_good

    # smoke gate 期间把旧二进制暂存在更新临时目录里 (同一文件系统优先用硬链接,
    # 不额外占空间; 跨文件系统退化成拷贝)。这样即使关掉了 last-good 长期备份,
    # 换入后跑不起来时也能把旧版本原样换回来, 不会留下一个坏掉的 opencode。
    local PREV_BIN="$TMP/prev-opencode" PREV_VER="$TMP/prev-version" have_prev=0
    if [ -f "$REAL_BIN" ]; then
        if ln "$REAL_BIN" "$PREV_BIN" 2>/dev/null || cp -f "$REAL_BIN" "$PREV_BIN" 2>/dev/null; then
            have_prev=1
        else
            rm -f "$PREV_BIN" 2>/dev/null || true
        fi
    fi
    [ -f "$VERSION_FILE" ] && cp -f "$VERSION_FILE" "$PREV_VER" 2>/dev/null || true

    mv -f "$NEW_BIN" "$REAL_BIN" || return 1
    chmod +x "$REAL_BIN"
    # 老版本留下的 .orig 不再需要 (补丁只改 interpreter, 坏了整份重下)
    rm -f "$REAL_BIN.orig" "$REAL_BIN.orig.last-good" 2>/dev/null || true
    echo "$VERSION" > "$VERSION_FILE"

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
        local rc=0 restored=0
        if [ "$have_prev" = 1 ] && mv -f "$PREV_BIN" "$REAL_BIN" 2>/dev/null; then
            chmod +x "$REAL_BIN" 2>/dev/null || true
            [ -f "$PREV_VER" ] && cp -f "$PREV_VER" "$VERSION_FILE" 2>/dev/null || true
            restored=1
        else
            restore_last_good || rc=$?
            if [ "$rc" = 0 ]; then restored=1; fi
        fi
        if [ "$restored" = 1 ]; then
            printf '%s\n' "$(msg W_SMOKE_ROLLBACK_TO "$(cat "$VERSION_FILE" 2>/dev/null || msg W_UNKNOWN_VERSION)")" >&2
        elif [ "$rc" = 2 ]; then
            printf '%s\n' "$(msg W_LAST_GOOD_BROKEN)" >&2
        else
            printf '%s\n' "$(msg W_SMOKE_NO_ROLLBACK)" >&2
        fi
        return 1
    fi
    printf '%s\n' "$(msg W_UPDATE_COMPLETE "$(run_opencode "$REAL_BIN" --version)")"
}

# 被 source 时 (测试用) 到此为止, 只加载函数; 正常执行时 return 会失败, 继续往下
return 0 2>/dev/null || true

case "${1:-}" in
    --update|-u|update|upgrade)
        FORCE=0
        if [ "${2:-}" = "--force" ] || [ "${2:-}" = "-f" ]; then FORCE=1; fi

        command -v patchelf >/dev/null 2>&1 \
            || { printf '%s\n' "$(msg W_MISSING_PATCHELF)" >&2; exit 1; }

        printf '%s\n' "$(msg W_CHECK_VERSION)"
        VERSION="$(oc_latest_version)"
        [ -n "$VERSION" ] || { printf '%s\n' "$(msg W_NO_LATEST)" >&2; exit 1; }
        mark_update_checked

        CURRENT="$(current_version)"
        if [ "$FORCE" -eq 0 ] && [ -n "$CURRENT" ] && version_ge "$CURRENT" "$VERSION"; then
            printf '%s\n' "$(msg W_UP_TO_DATE "$CURRENT")"
            exit 0
        fi

        with_update_lock do_update "$VERSION" || exit 1
        ;;
    self-update|--self-update)
        printf '%s\n' "$(msg W_CHECK_INSTALLER)"
        REMOTE_SCRIPT="$(latest_script_version 2>/dev/null || true)"
        [ -n "$REMOTE_SCRIPT" ] || { printf '%s\n' "$(msg W_NO_REMOTE_SCRIPT)" >&2; exit 1; }
        LOCAL_SCRIPT="$(cat "$SCRIPT_VERSION_FILE" 2>/dev/null || msg W_UNKNOWN_VERSION)"
        printf '%s\n' "$(msg W_SCRIPT_VERSIONS "$LOCAL_SCRIPT" "$REMOTE_SCRIPT")"
        if ! script_version_newer "$REMOTE_SCRIPT"; then
            printf '%s\n' "$(msg W_SCRIPT_UP_TO_DATE)"
            mark_update_checked
            exit 0
        fi
        RC=0
        with_update_lock run_installer_from_remote || RC=$?
        if [ "$RC" = 2 ]; then
            exit 1
        fi
        if [ "$RC" != 0 ]; then
            printf '%s\n' "$(msg W_SCRIPT_UPDATE_FAILED)" >&2
            exit 1
        fi
        mark_update_checked
        printf '%s\n' "$(msg W_SCRIPT_UPDATED)"
        ;;
    --rollback|rollback)
        if ! keep_last_good; then
            printf '%s\n' "$(msg W_ROLLBACK_DISABLED)" >&2
            exit 1
        fi
        RC=0
        restore_last_good || RC=$?
        if [ "$RC" = 0 ]; then
            printf '%s\n' "$(msg W_ROLLED_BACK "$(cat "$VERSION_FILE" 2>/dev/null || msg W_UNKNOWN_VERSION)")"
        elif [ "$RC" = 2 ]; then
            printf '%s\n' "$(msg W_LAST_GOOD_BROKEN)" >&2
            exit 1
        else
            printf '%s\n' "$(msg W_NO_LAST_GOOD)" >&2
            exit 1
        fi
        ;;
    *)
        # resolv.conf 会随网络切换过期, 定期(5 分钟)重测重写。
        refresh_dns
        # 存储权限是硬性前提: /sdcard/.oc-resolv 是 musl 唯一够短的可写路径。
        # 安装时已请求过; 这里只检查, 不再弹窗。没有权限就直接退出。
        require_storage_access || exit 1
        # musl 实际读的是 /sdcard/.oc-resolv (见 ensure_musl_loader), 保证它存在且最新
        ensure_musl_loader 2>/dev/null \
            || { printf '%s\n' "$(msg W_NO_LOADER)" >&2; exit 1; }
        sync_resolv_shim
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
                    printf '%s\n' "$(msg W_AUTO_DETECTED "$LATEST" "${CURRENT:-$(msg W_UNKNOWN_VERSION)}")"
                    RC=0
                    with_update_lock do_update "$LATEST" || RC=$?
                    if [ "$RC" = 0 ]; then
                        printf '%s\n' "$(msg W_AUTO_DONE)"
                    elif [ "$RC" != 2 ]; then
                        # 锁被占用 (另一个进程正在更新) 时不记失败: 让它更新完, 下次启动再查
                        printf '%s\n' "$(msg W_AUTO_FAIL)" >&2
                        mark_update_checked 0
                    fi
                fi
            fi
            # 顺便检查安装脚本自身是否更新。默认只提示, 不自动执行远程脚本。
            REMOTE_SCRIPT="$(latest_script_version 2>/dev/null || true)"
            if script_version_newer "$REMOTE_SCRIPT"; then
                LOCAL_SCRIPT="$(cat "$SCRIPT_VERSION_FILE" 2>/dev/null || msg W_UNKNOWN_VERSION)"
                printf '%s\n' "$(msg W_INSTALLER_HAS_UPDATE "$LOCAL_SCRIPT" "$REMOTE_SCRIPT")"
                if [ "${OPENCODE_AUTO_UPDATE_INSTALLER:-0}" = "1" ]; then
                    printf '%s\n' "$(msg W_INSTALLER_AUTO_UPDATING "$BIN_DIR")"
                    if with_update_lock run_installer_from_remote >>"$BIN_DIR/self-update.log" 2>&1; then
                        printf '%s\n' "$(msg W_INSTALLER_AUTO_OK)"
                    else
                        printf '%s\n' "$(msg W_INSTALLER_AUTO_FAIL)" >&2
                    fi
                else
                    printf '%s\n' "$(msg W_SELF_UPDATE_HINT)"
                fi
            fi
        fi
        # --standalone: 进程内私有服务, 用完就退, 不连常驻后台服务。
        #   OPENCODE_STANDALONE=1 → 强制 standalone
        #   未设置 (或 0) → 官方默认
        # 所有子命令都接受 --standalone (2.4.3 实测)。
        if [ "${OPENCODE_STANDALONE:-0}" = "1" ] \
           && ! grep -qx -- '--standalone' <<<"$(printf '%s\n' "$@")"; then
            set -- --standalone "$@"
        fi
        # 原生直跑: interp 已指向私有 musl loader, 运行库走 LD_LIBRARY_PATH。
        # 进程能看到真实内核 (6.6.x-...-android...), Bun 会自行禁用有问题的
        # epoll_pwait2 路径, 不需要任何额外运行层。
        exec env -u LD_PRELOAD "LD_LIBRARY_PATH=$MUSL_LIBS" \
            "SSL_CERT_FILE=${SSL_CERT_FILE:-$PREFIX/etc/tls/cert.pem}" \
            "$REAL_BIN" "$@"
        ;;
esac
