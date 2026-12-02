#!/usr/bin/env bash
# 真机集成测试: 在一台真实的 Termux (aarch64) 上跑完整安装器, 验证安装 / 更新 / 回滚。
# 会改动这台机器上真实的 opencode 安装 —— 只在测试机上跑。
#
# 用法: bash tests/integration.sh [仓库目录]
#   OC_TEST_STANDALONE=1  先把 install.sh 单独拷到一个空目录再跑 (走"从镜像下载 dns53"的路径,
#                         否则安装器发现旁边有 dns53/ 就直接用本地的)
#   OC_TEST_FULL=1        首步用交互模式 (含换源 + pkg upgrade), 默认用 --yes
set -uo pipefail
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
mode() { cat "$OPENCODE_DIR/.mode" 2>/dev/null; }
ver()  { OPENCODE_NO_AUTO_UPDATE=1 opencode --version 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1; }

echo "== 安装前: $(ver) (模式 $(mode))"
LATEST="$(curl -fsSL --max-time 20 "$UPDATE_API" 2>/dev/null | sed -n 's/.*"version":"\([^"]*\)".*/\1/p' | head -1)"
[ -n "$LATEST" ] || LATEST="$(npm view @opencode/cli version 2>/dev/null | tail -1)"
echo "== 最新版: ${LATEST:-未知}"

# 1) 安装器
if [ "${OC_TEST_FULL:-0}" = "1" ]; then
    t "install.sh (交互模式)" bash "$WORK/install.sh" </dev/null
else
    t "install.sh --yes" bash "$WORK/install.sh" --yes </dev/null
fi
[ "$(mode)" = native ] && ok "运行模式 native" || bad "运行模式: $(mode)"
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
# 未打补丁的原件: interpreter 仍是官方的 /lib/ld-musl-aarch64.so.1
[ "$(patchelf --print-interpreter "$OPENCODE_DIR/opencode.orig" 2>/dev/null)" = "/lib/ld-musl-aarch64.so.1" ] \
    && ok "opencode.orig 保持官方原样" || bad "opencode.orig 被改过"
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

# 4) DNS 模式决定要不要留 .orig.last-good (265MB): 只有 proot DNS 模式 (运行未打补丁的 .orig)
#    的回滚才用得到它。用 OPENCODE_DNS_MODE 强制切换, 不依赖真实的权限变化
[ ! -e "$OPENCODE_DIR/opencode.orig.last-good" ] \
    && ok "sdcard 模式: 不留 opencode.orig.last-good" || bad "sdcard 模式下仍有 opencode.orig.last-good"
t "proot DNS 模式下 opencode update --force" env OPENCODE_DNS_MODE=proot opencode update --force
[ -f "$OPENCODE_DIR/opencode.orig.last-good" ] && cmp -s "$OPENCODE_DIR/opencode.orig" "$OPENCODE_DIR/opencode.orig.last-good" \
    && ok "proot 模式: 留下 opencode.orig.last-good" || bad "proot 模式下缺少 opencode.orig.last-good"
printf 'tampered\n' >>"$OPENCODE_DIR/opencode.orig"
t "proot DNS 模式下 opencode --rollback" env OPENCODE_DNS_MODE=proot opencode --rollback
[ "$(sha256sum <"$OPENCODE_DIR/opencode.orig")" = "$(sha256sum <"$OPENCODE_DIR/opencode.orig.last-good")" ] \
    && ok "proot 模式回滚: .orig 跟着还原" || bad "回滚后 .orig 没有还原"
t "sdcard 模式下再更新 (应清掉那份副本)" opencode update --force
[ ! -e "$OPENCODE_DIR/opencode.orig.last-good" ] \
    && ok "回到 sdcard 模式: opencode.orig.last-good 被清掉" || bad "sdcard 模式下副本仍在"
[ "$(ver)" = "$LATEST" ] && ok "结束时仍是 $LATEST" || bad "结束时版本: $(ver)"

# 5) proot 路径 (装了 proot 才测): DNS 降级模式运行未打补丁的 .orig; proot-bind 运行模式。
#    两条都慢 (ptrace), 只验"能启动 + 能联网"
if command -v proot >/dev/null 2>&1; then
    t "proot DNS 模式能启动" env OPENCODE_DNS_MODE=proot OPENCODE_NO_AUTO_UPDATE=1 timeout 180 opencode --version
    t "proot DNS 模式能联网" bash -c '
        [ "$(OPENCODE_DNS_MODE=proot timeout 240 opencode models 2>/dev/null | wc -l)" -ge 3 ]
    '
    cp "$OPENCODE_DIR/.mode" "$OPENCODE_DIR/.mode.test-bak" 2>/dev/null
    echo proot-bind >"$OPENCODE_DIR/.mode"
    t "proot-bind 运行模式能启动" env OPENCODE_NO_AUTO_UPDATE=1 timeout 180 opencode --version
    t "proot-bind 运行模式能联网" bash -c '
        [ "$(timeout 240 opencode models 2>/dev/null | wc -l)" -ge 3 ]
    '
    if [ -f "$OPENCODE_DIR/.mode.test-bak" ]; then
        mv -f "$OPENCODE_DIR/.mode.test-bak" "$OPENCODE_DIR/.mode"
    else
        echo native >"$OPENCODE_DIR/.mode"
    fi
    [ "$(mode)" = native ] && ok "运行模式已恢复 native" || bad "运行模式未恢复: $(mode)"
else
    echo "# (未安装 proot, 跳过 proot 路径)"
fi

# 6) --standalone 可以安全地加在任何子命令前 (以前靠一张写死的排除表绕开, 上游加子命令就会坏)
t "OPENCODE_STANDALONE=1 + 子命令 api 能正常运行" bash -c '
    OPENCODE_STANDALONE=1 OPENCODE_NO_AUTO_UPDATE=1 timeout 90 opencode api GET /config 2>/dev/null | grep -qi "<!doctype html>"
'
t "OPENCODE_STANDALONE=1 + 子命令 models 能正常运行" bash -c '
    [ "$(OPENCODE_STANDALONE=1 timeout 90 opencode models 2>/dev/null | wc -l)" -ge 3 ]
'

echo "1..$N"
[ "$FAILED" = 0 ] && echo "# all passed" || echo "# FAILED: $FAILED"
[ "$FAILED" = 0 ]
