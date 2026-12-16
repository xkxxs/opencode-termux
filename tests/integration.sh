#!/usr/bin/env bash
# 真机集成测试: 在一台真实的 Termux (aarch64) 上跑完整安装器, 验证安装 / 更新 / 回滚。
# 会改动这台机器上真实的 opencode 安装 —— 只在测试机上跑。
#
# 用法: bash tests/integration.sh [仓库目录]
#   OC_TEST_STANDALONE=1  先把 install.sh 单独拷到一个空目录再跑 (走"从镜像下载 dns53"的路径,
#                         否则安装器发现旁边有 dns53/ 就直接用本地的)
#   OC_TEST_FULL=1        首步用交互模式 (含换源 + pkg upgrade), 默认用 --yes
set -uo pipefail
# 这条测试要验证回滚路径, 固定打开 last-good 备份 (不受本机 OPENCODE_KEEP_LAST_GOOD=0 影响)
export OPENCODE_KEEP_LAST_GOOD=1
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
OPENCODE_DIR="$HOME/.local/opencode"
UPDATE_API="https://opencode.ai/update/api/latest/cli/npm"
[ -d "$OPENCODE_DIR" ] || { echo "这台机器没装过 opencode-termux, 集成测试要求已有安装 (升级路径)"; exit 2; }

if [ "${OC_TEST_STANDALONE:-0}" = "1" ]; then
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/oc-int.XXXXXX")"
    cp "$ROOT/install.sh" "$WORK/"
else
    WORK="$ROOT"
fi

N=0; FAILED=0
ok()   { N=$((N + 1)); echo "ok $N - $*"; }
bad()  { N=$((N + 1)); FAILED=$((FAILED + 1)); echo "not ok $N - $*"; }
# $1=描述, 其余=命令: 退出码为 0 记通过 (输出原样显示)
t()    { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d (exit $?)"; fi; }
ver()  { OPENCODE_NO_AUTO_UPDATE=1 opencode --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }

echo "== 安装前: $(ver)"
LATEST="$(curl -fsSL --max-time 20 "$UPDATE_API" 2>/dev/null | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)"
[ -n "$LATEST" ] || LATEST="$(npm view @opencode/cli version 2>/dev/null | tail -1)"
echo "== 最新版: ${LATEST:-未知}"

# 1) 安装器
if [ "${OC_TEST_FULL:-0}" = "1" ]; then
    t "install.sh (交互模式)" bash "$WORK/install.sh" </dev/null
else
    t "install.sh --yes" bash "$WORK/install.sh" --yes </dev/null
fi
[ ! -e "$OPENCODE_DIR/.mode" ] && [ ! -e "$OPENCODE_DIR/.dns-mode" ] \
    && ok "没有旧版模式状态文件" || bad "仍存在 .mode / .dns-mode"
[ "$(cat "$OPENCODE_DIR/.version" 2>/dev/null)" = "$LATEST" ] \
    && ok "已装到最新版 $LATEST" || bad "版本: $(cat "$OPENCODE_DIR/.version" 2>/dev/null)"
[ "$(ver)" = "$LATEST" ] && ok "opencode --version 报 $LATEST" || bad "opencode --version 报 $(ver)"
[ "$(cat "$OPENCODE_DIR/.installer-version" 2>/dev/null)" = "$(sed -n 's/^SCRIPT_VERSION="\([^"]*\)"$/\1/p' "$WORK/install.sh")" ] \
    && ok "安装器版本号已记录" || bad "安装器版本号: $(cat "$OPENCODE_DIR/.installer-version" 2>/dev/null)"
# 打过补丁的二进制: interpreter 指向私有 loader, 且私有 loader 读的是 /sdcard 的 DNS 配置
[ "$(patchelf --print-interpreter "$OPENCODE_DIR/opencode" 2>/dev/null)" = "$OPENCODE_DIR/ld-musl-aarch64.so.1" ] \
    && ok "interpreter 指向私有 loader" || bad "interpreter: $(patchelf --print-interpreter "$OPENCODE_DIR/opencode" 2>&1)"
grep -qaF '/sdcard/.oc-resolv' "$OPENCODE_DIR/ld-musl-aarch64.so.1" \
    && ok "私有 loader 已改写 DNS 路径" || bad "私有 loader 未改写"
# 不再保留未打补丁的原件: 补丁只改 interpreter, 重复施加幂等, 坏了就整份重下
[ ! -e "$OPENCODE_DIR/opencode.orig" ] \
    && ok "不保留 opencode.orig" || bad "仍存在 opencode.orig"
# 本项目写 $PREFIX/etc/resolv.conf, 会与 Termux 的 resolv-conf 包撞上, 升级时 dpkg 可能停在
# "已解包未配置" (之后每次 pkg install 都卡住)。安装器应已把这种状态修好。
[ -z "$(dpkg --audit 2>&1)" ] && ok "没有卡在半路的软件包 (dpkg --audit 干净)" || bad "dpkg --audit: $(dpkg --audit 2>&1 | head -5)"

# 2) wrapper 的更新与回滚。
# 强制更新会把"当前版本"存成 last-good, 所以这之后回滚只会在同一个版本内来回,
# 验证的是回滚这条路本身走得通 (文件齐全、回滚后仍能运行)
t "opencode update --force" opencode update --force
[ "$(ver)" = "$LATEST" ] && ok "强制更新后仍是 $LATEST" || bad "强制更新后: $(ver)"
LASTGOOD="$(cat "$OPENCODE_DIR/.version.last-good" 2>/dev/null)"
[ "$LASTGOOD" = "$LATEST" ] && ok "last-good 记录为 $LATEST" || bad "last-good 记录: ${LASTGOOD:-无}"
t "opencode --rollback" opencode --rollback
[ "$(ver)" = "${LASTGOOD:-$LATEST}" ] && ok "回滚后 opencode --version 正常" || bad "回滚后: $(ver)"
t "opencode update (回到最新版)" opencode update
[ "$(ver)" = "$LATEST" ] && ok "已回到 $LATEST" || bad "回到最新版失败: $(ver)"

# 3) 真实联网: 让 opencode 二进制自己发一次请求 —— 只有它走 musl 的解析器 (读 /sdcard/.oc-resolv),
#    curl / npm 走的是 bionic 的解析器, 验证不到这条路径
t "opencode models 能取到模型列表" bash -c '
    [ "$(timeout 90 opencode models 2>/dev/null | wc -l)" -ge 3 ]
'

# 4) 单一运行方式: 不应再有 proot / root 相关的文件与状态
[ ! -e "$OPENCODE_DIR/opencode.orig.last-good" ] \
    && ok "不留 opencode.orig.last-good" || bad "仍存在 opencode.orig.last-good"
[ ! -e "$HOME/.local/share/dns53/dns53.js" ] && [ ! -e "$HOME/.local/share/dns53/root.sh" ] \
    && ok "dns53 只保留 bootstrap 方案" || bad "dns53 root 文件仍在"
t "重复 update --force" opencode update --force
[ "$(patchelf --print-interpreter "$OPENCODE_DIR/opencode" 2>/dev/null)" = "$OPENCODE_DIR/ld-musl-aarch64.so.1" ] \
    && ok "更新后 interpreter 仍指向私有 loader" || bad "更新后 interpreter 改变"
[ "$(ver)" = "$LATEST" ] && ok "结束时仍是 $LATEST" || bad "结束时版本: $(ver)"

# 5) --standalone 可以安全地加在任何子命令前 (以前靠一张写死的排除表绕开, 上游加子命令就会坏)
t "OPENCODE_STANDALONE=1 + 子命令 api 能正常运行" bash -c '
    OPENCODE_STANDALONE=1 OPENCODE_NO_AUTO_UPDATE=1 timeout 90 opencode api GET /config 2>/dev/null | grep -qi "<!doctype html>"
'
t "OPENCODE_STANDALONE=1 + 子命令 models 能正常运行" bash -c '
    [ "$(OPENCODE_STANDALONE=1 timeout 90 opencode models 2>/dev/null | wc -l)" -ge 3 ]
'

echo "1..$N"
[ "$FAILED" = 0 ] && echo "# all passed" || echo "# FAILED: $FAILED"
[ "$FAILED" = 0 ]
