#!/usr/bin/env bash
# check_dns.sh — quick diagnosis: "DNS problem vs network/server problem"
# 用法: bash ~/.local/share/dns53/check_dns.sh [域名...]
DNS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DNSQ="$DNS_DIR/dnsq.js"
LOG="$DNS_DIR/logs/dns-bootstrap.log"
RESOLV="${PREFIX:-/data/data/com.termux/files/usr}/etc/resolv.conf"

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
    local v=""
    for v in "${OPENCODE_LANG:-}" "$(read_config_lang 2>/dev/null || true)" "${LC_ALL:-}" "${LC_MESSAGES:-}" "${LANG:-}"; do
        [ -n "$v" ] || continue
        if v="$(normalize_lang "$v")"; then printf '%s' "$v"; return 0; fi
    done
    printf 'en'
}
LANG_CODE="$(resolve_lang)"
export OPENCODE_LANG="$LANG_CODE"
if [ "$LANG_CODE" = "zh-CN" ]; then
    HOSTS=(api.deepseek.com api.anthropic.com opencode.ai www.baidu.com)
    URLS=(https://api.deepseek.com/v1 https://api.anthropic.com/v1 https://opencode.ai https://www.baidu.com)
    T_HEADER="诊断"; T_MODE="模式"; T_RESOLV="resolv.conf: %s 个 nameserver, 使用 %s"
    T_DOMAINS="域名解析 (@%s)"; T_HTTPS="HTTPS 连通性"; T_RECENT="最近 12 条 dns-bootstrap 日志"
    T_NOLOG="(无日志文件)"; T_FAIL="超时/失败"
else
    HOSTS=(opencode.ai api.anthropic.com example.com www.google.com)
    URLS=(https://opencode.ai https://api.anthropic.com/v1 https://example.com https://www.google.com)
    T_HEADER="Diagnostics"; T_MODE="Mode"; T_RESOLV="resolv.conf: %s nameservers, using %s"
    T_DOMAINS="DNS resolution (@%s)"; T_HTTPS="HTTPS connectivity"; T_RECENT="Recent 12 dns-bootstrap log lines"
    T_NOLOG="(no log file)"; T_FAIL="timeout/failed"
fi
[ $# -gt 0 ] && HOSTS=("$@")

# shellcheck disable=SC2059
printf '═══ %s %s ═══\n' "$T_HEADER" "$(date '+%F %T')"

printf '── %s ──\n' "$T_MODE"
SRV=$(awk '/^nameserver/{print $2; exit}' "$RESOLV" 2>/dev/null)
[ -n "$SRV" ] || SRV=127.0.0.1
NS_COUNT="$(grep -c '^nameserver' "$RESOLV" 2>/dev/null || true)"
[ -n "$NS_COUNT" ] || NS_COUNT=0
# shellcheck disable=SC2059
printf "$T_RESOLV\n" "$NS_COUNT" "$SRV"
grep -E 'resolv\.conf (updated|已更新)' "$LOG" 2>/dev/null | tail -1 || true

runq() {
  if command -v timeout >/dev/null 2>&1; then timeout 6 node "$DNSQ" "$1" "$SRV"
  else node "$DNSQ" "$1" "$SRV"; fi
}

# shellcheck disable=SC2059
printf '── %s ──\n' "$(printf "$T_DOMAINS" "$SRV")"
for h in "${HOSTS[@]}"; do runq "$h" || true; done

printf '── %s ──\n' "$T_HTTPS"
for u in "${URLS[@]}"; do
  printf '  %s → ' "$u"
  curl -s -o /dev/null -w "%{http_code} %{time_total}s\n" --max-time 8 "$u" || printf '%s\n' "$T_FAIL"
done

printf '── %s ──\n' "$T_RECENT"
tail -12 "$LOG" 2>/dev/null || printf '%s\n' "$T_NOLOG"
