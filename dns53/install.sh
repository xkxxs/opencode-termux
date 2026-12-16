#!/data/data/com.termux/files/usr/bin/bash
# dns53 独立组件安装器 (仅无 root 的 dns-bootstrap 方案)
#
# 安装目录: ${XDG_DATA_HOME:-$HOME/.local/share}/dns53
# 该目录不属于任何 agent, 删除/重装 ~/.codex、~/.config/opencode 等不会影响它。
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

info() { printf '\033[36m▸ %s\033[0m\n' "$*"; }
ok()   { printf '\033[32m✓ %s\033[0m\n' "$*"; }
warn() { printf '\033[33m! %s\033[0m\n' "$*"; }
fail() { printf '\033[31m✗ %s\033[0m\n' "$*"; exit 1; }

# $1 是否比 $2 新 (按版本号排序)
ver_gt() {
    [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -1)" = "$1" ]
}

# bash + zsh 的 rc 文件 (zsh 不读 ~/.bashrc)
# 新版本不再写自启钩子; 这里只用于清理旧版本留下的 dns53 常驻块。
shell_rcs() {
    printf '%s\n' "$HOME/.bashrc"
    if [ "$(basename "${SHELL:-bash}")" = "zsh" ] \
       || [ -f "$HOME/.zshrc" ] \
       || command -v zsh >/dev/null 2>&1; then
        printf '%s\n' "$HOME/.zshrc"
    fi
}

# 删除某个 rc 里的钩子 (旧的无标记块 + 新的 marker 块), 其余内容原样保留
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

# 清理旧安装位置 (旧版把 dns53 放在 ~/.local/bin 和 ~/.codex)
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
        : # 已在目标目录, 只补权限
    elif [ "$force" != "1" ] && [ -n "$installed_ver" ] && ver_gt "$installed_ver" "$SRC_VER"; then
        warn "已安装 $installed_ver 高于当前载荷 $SRC_VER, 保留现有文件 (--force 可强制覆盖)"
        SRC_VER="$installed_ver"
        return 0
    else
        for f in "${FILES[@]}"; do
            [ -f "$SELF_DIR/$f" ] || fail "组件载荷不完整: 缺少 $f"
            cp -f "$SELF_DIR/$f" "$DNS_DIR/$f"
        done
    fi

    chmod 700 "$DNS_DIR"/*.js "$DNS_DIR/install.sh" "$DNS_DIR/check_dns.sh"

    # 2.3.0 起删除 root 常驻方案; 升级时清掉旧文件与状态, 避免残留进程/误导诊断
    rm -f "$DNS_DIR/root.sh" "$DNS_DIR/dns53.js" "$DNS_DIR/dns53-aaaa" \
          "$DNS_DIR/.root_mode" "$DNS_DIR/.alive"

    printf '%s\n' "$SRC_VER" > "$DNS_DIR/VERSION"
}

show_status() {
    echo "目录: $DNS_DIR"
    echo "版本: $(cat "$DNS_DIR/VERSION" 2>/dev/null || echo 未安装)"
    echo "模式: dns-bootstrap (无 root)"
    awk '/^nameserver/{print "nameserver: "$2}' \
        "${PREFIX:-/data/data/com.termux/files/usr}/etc/resolv.conf" 2>/dev/null | head -4 || true
    echo "日志: $LOG_DIR"
}

uninstall() {
    strip_all_rcs
    migrate_legacy
    rm -rf "$DNS_DIR"
    ok "已卸载 dns53 (agent 目录未改动)"
}

activate() {
    migrate_legacy
    strip_all_rcs
    node "$DNS_DIR/dns-bootstrap.js" || warn "dns-bootstrap 失败 (可稍后重试)"
    ok "dns53 组件已就绪: $DNS_DIR (版本 $(cat "$DNS_DIR/VERSION" 2>/dev/null || echo '?'))"
}

main() {
    case "${1:-install}" in
        --status)    show_status ;;
        --uninstall) uninstall ;;
        --force)     install_files 1; activate ;;
        install|--install) install_files 0; activate ;;
        *) fail "用法: bash install.sh [--force|--status|--uninstall]" ;;
    esac
}

main "${1:-install}"
