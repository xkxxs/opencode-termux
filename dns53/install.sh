#!/data/data/com.termux/files/usr/bin/bash
# dns53 standalone component installer (rootless dns-bootstrap only)
#
# Install dir: ${XDG_DATA_HOME:-$HOME/.local/share}/dns53
# Independent of any agent directory: removing/reinstalling ~/.codex, ~/.config/opencode
# etc. does not touch it.
#
# Language/source profile: --lang > OPENCODE_LANG > config
# (~/.config/opencode-termux/config) > LC_ALL/LC_MESSAGES/LANG > English.
#
# 用法:
#   bash install.sh              安装/升级并写一次 resolv.conf
#   bash install.sh --force      强制覆盖已安装文件 (默认拒绝降级)
#   bash install.sh --status     查看状态
#   bash install.sh --uninstall  仅卸载本组件 (不动 agent 目录)
set -euo pipefail

DNS_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/dns53"
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOG_DIR="$DNS_DIR/logs"
SRC_VER="$(cat "$SELF_DIR/VERSION" 2>/dev/null || echo 0)"
FILES=(install.sh VERSION dns-bootstrap.js dnsq.js check_dns.sh)

normalize_lang() {
    case "${1:-}" in
        en|en-*|en_*|EN|EN-*|EN_*) printf 'en' ;;
        zh|zh-*|zh_*|ZH|ZH-*|ZH_*) printf 'zh-CN' ;;
        *) return 1 ;;
    esac
}
read_config_lang() {
    local f="${XDG_CONFIG_HOME:-$HOME/.config}/opencode-termux/config" v=""
    [ -f "$f" ] || return 1
    v="$(sed -n 's/^[[:space:]]*lang[[:space:]]*=[[:space:]]*//p' "$f" 2>/dev/null | tail -n1 | tr -d '\r' | sed 's/[[:space:]]*$//')"
    [ -n "$v" ] || return 1
    normalize_lang "$v"
}
resolve_lang() {
    local explicit="${1:-}" v=""
    if [ -n "$explicit" ]; then
        normalize_lang "$explicit" && return 0
        return 1
    fi
    for v in "${OPENCODE_LANG:-}" "$(read_config_lang 2>/dev/null || true)" "${LC_ALL:-}" "${LC_MESSAGES:-}" "${LANG:-}"; do
        [ -n "$v" ] || continue
        if v="$(normalize_lang "$v")"; then printf '%s' "$v"; return 0; fi
    done
    printf 'en'
}
LANG_CODE="$(resolve_lang "")"

say() {
    local key="$1"; shift
    local fmt=""
    if [ "$LANG_CODE" = "zh-CN" ]; then
        case "$key" in
            HIGHER_VER) fmt='已安装 %s 高于当前载荷 %s, 保留现有文件 (--force 可强制覆盖)' ;;
            MISSING_FILE) fmt='组件载荷不完整: 缺少 %s' ;;
            STATUS_DIR) fmt='目录: %s' ;;
            STATUS_VERSION) fmt='版本: %s' ;;
            STATUS_MODE) fmt='模式: dns-bootstrap (无 root)' ;;
            STATUS_LOG) fmt='日志: %s' ;;
            NOT_INSTALLED) fmt='未安装' ;;
            UNINSTALLED) fmt='已卸载 dns53 (agent 目录未改动)' ;;
            BOOTSTRAP_WARN) fmt='dns-bootstrap 失败 (可稍后重试)' ;;
            READY) fmt='dns53 组件已就绪: %s (版本 %s)' ;;
            USAGE) fmt='用法: bash install.sh [--force|--status|--uninstall]' ;;
            BAD_LANG) fmt='不支持的语言: %s' ;;
        esac
    else
        case "$key" in
            HIGHER_VER) fmt='Installed %s is newer than payload %s; keeping existing files (use --force to override)' ;;
            MISSING_FILE) fmt='incomplete component payload: missing %s' ;;
            STATUS_DIR) fmt='Directory: %s' ;;
            STATUS_VERSION) fmt='Version: %s' ;;
            STATUS_MODE) fmt='Mode: dns-bootstrap (no root)' ;;
            STATUS_LOG) fmt='Logs: %s' ;;
            NOT_INSTALLED) fmt='not installed' ;;
            UNINSTALLED) fmt='dns53 uninstalled (agent directories untouched)' ;;
            BOOTSTRAP_WARN) fmt='dns-bootstrap failed (retry later)' ;;
            READY) fmt='dns53 component ready: %s (version %s)' ;;
            USAGE) fmt='usage: bash install.sh [--force|--status|--uninstall]' ;;
            BAD_LANG) fmt='unsupported language: %s' ;;
        esac
    fi
    [ -n "$fmt" ] || fmt="$key"
    # shellcheck disable=SC2059
    printf "$fmt" "$@"
}

info() { printf '\033[36m▸ %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m✓ %s\033[0m\n' "$*"; }
warn() { printf '\033[33m! %s\033[0m\n' "$*"; }
fail() { printf '\033[31m✗ %s\033[0m\n' "$*"; exit 1; }

# $1 newer than $2? (version sort)
ver_gt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

# bash + zsh rc files (zsh does not read ~/.bashrc)
# New versions no longer write autostart hooks; used only to clean old dns53 blocks.
shell_rcs() {
    printf '%s\n' "$HOME/.bashrc"
    if [ "$(basename "${SHELL:-bash}")" = "zsh" ] \
       || [ -f "$HOME/.zshrc" ] \
       || command -v zsh >/dev/null 2>&1; then
        printf '%s\n' "$HOME/.zshrc"
    fi
}

# Remove old hook blocks from an rc file, preserving everything else.
strip_rc() {
    local rc="$1"
    [ -f "$rc" ] || return 0
    awk '
        /^# >>> dns53 >>>$/ {skip=1; next}
        /^# <<< dns53 <<<$/ {skip=0; next}
        /^# ===== DNS 转发器常驻 \(dns53\) =====$/ {legacy=1; next}
        legacy && /^fi$/ {legacy=0; next}
        !skip && !legacy {print}
    ' "$rc" > "$rc.dns53.$$"
    mv "$rc.dns53.$$" "$rc"
}

strip_all_rcs() {
    local rc
    while IFS= read -r rc; do strip_rc "$rc"; done < <(shell_rcs)
}

# Clean legacy install locations (~/.local/bin and ~/.codex)
migrate_legacy() {
    rm -f "$HOME/.local/bin/dns53.js" "$HOME/.local/bin/dns-bootstrap.js" \
          "$HOME/.local/bin/dnsq.js" "$HOME/.local/bin/dns53-aaaa" \
          "$HOME/.check_dns.sh"
    rm -f "$HOME/.codex/dns53.log" "$HOME/.codex/dns-bootstrap.log"
}

install_files() {
    local force="${1:-0}" installed_ver="" f
    mkdir -p "$DNS_DIR" "$LOG_DIR"
    installed_ver="$(cat "$DNS_DIR/VERSION" 2>/dev/null || echo "")"

    if [ "$SELF_DIR" = "$DNS_DIR" ]; then
        : # already in target dir; just fix permissions
    elif [ "$force" != "1" ] && [ -n "$installed_ver" ] && ver_gt "$installed_ver" "$SRC_VER"; then
        warn "$(say HIGHER_VER "$installed_ver" "$SRC_VER")"
        SRC_VER="$installed_ver"
        return 0
    else
        for f in "${FILES[@]}"; do
            [ -f "$SELF_DIR/$f" ] || fail "$(say MISSING_FILE "$f")"
            cp -f "$SELF_DIR/$f" "$DNS_DIR/$f"
        done
    fi

    chmod 700 "$DNS_DIR"/*.js "$DNS_DIR/install.sh" "$DNS_DIR/check_dns.sh"

    # 2.3.0+ removed root daemon mode; clean old files/state on upgrade
    rm -f "$DNS_DIR/root.sh" "$DNS_DIR/dns53.js" "$DNS_DIR/dns53-aaaa" \
          "$DNS_DIR/.root_mode" "$DNS_DIR/.alive"

    printf '%s\n' "$SRC_VER" > "$DNS_DIR/VERSION"
}

show_status() {
    local installed_ver
    installed_ver="$(cat "$DNS_DIR/VERSION" 2>/dev/null || true)"
    [ -n "$installed_ver" ] || installed_ver="$(say NOT_INSTALLED)"
    printf '%s\n' "$(say STATUS_DIR "$DNS_DIR")"
    printf '%s\n' "$(say STATUS_VERSION "$installed_ver")"
    printf '%s\n' "$(say STATUS_MODE)"
    awk '/^nameserver/{print "nameserver: "$2}' \
        "${PREFIX:-/data/data/com.termux/files/usr}/etc/resolv.conf" 2>/dev/null | head -4 || true
    printf '%s\n' "$(say STATUS_LOG "$LOG_DIR")"
}

uninstall() {
    strip_all_rcs
    migrate_legacy
    rm -rf "$DNS_DIR"
    ok "$(say UNINSTALLED)"
}

activate() {
    migrate_legacy
    strip_all_rcs
    OPENCODE_LANG="$LANG_CODE" node "$DNS_DIR/dns-bootstrap.js" || warn "$(say BOOTSTRAP_WARN)"
    ok "$(say READY "$DNS_DIR" "$(cat "$DNS_DIR/VERSION" 2>/dev/null || echo '?')")"
}

main() {
    local action="install" lang_flag=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --lang)
                shift
                [ $# -gt 0 ] || fail "$(say USAGE)"
                lang_flag="$1"
                shift
                ;;
            --lang=*) lang_flag="${1#--lang=}"; shift ;;
            *) action="$1"; shift ;;
        esac
    done
    if [ -n "$lang_flag" ]; then
        LANG_CODE="$(resolve_lang "$lang_flag")" || fail "$(say BAD_LANG "$lang_flag")"
    fi
    case "$action" in
        --status)    show_status ;;
        --uninstall) uninstall ;;
        --force)     install_files 1; activate ;;
        install|--install) install_files 0; activate ;;
        *) fail "$(say USAGE)" ;;
    esac
}

main "$@"
