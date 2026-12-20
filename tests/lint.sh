#!/usr/bin/env bash
# 语法检查 + ShellCheck。warning 及以上算失败; 有意为之的写法在源码里用
# "# shellcheck disable=…" 加了豁免并写明原因。
# 没装 shellcheck 时只做语法检查 (Termux: pkg install shellcheck)。
#
# 用法: bash tests/lint.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/oc-lint.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
rc=0
bad() { echo "not ok - $*"; rc=1; }

# wrapper / opencode-shared 的源文件在 wrapper/ (由 tools/build-wrapper.sh 嵌入 install.sh),
# 直接检查源文件; 嵌入块是否同步由 tools/build-wrapper.sh --check 负责 (tests/unit.sh 与 CI)
FILES=("$ROOT/install.sh" "$ROOT"/tests/*.sh "$ROOT"/dns53/*.sh "$ROOT"/tools/*.sh "$ROOT"/wrapper/*.sh)

for f in "${FILES[@]}"; do
    case "$f" in
        "$ROOT"/*) name="${f#"$ROOT"/}" ;;
        *) name="$(basename "$f")" ;;
    esac
    bash -n "$f" 2>/dev/null || bad "语法错误: $name"
done

if command -v shellcheck >/dev/null 2>&1; then
    # 内嵌脚本的报错行号是相对它自己的, 单独跑以便对上行号
    for f in "${FILES[@]}"; do
        case "$f" in
            "$ROOT"/*) name="${f#"$ROOT"/}" ;;
            *) name="$(basename "$f")" ;;
        esac
        out="$(shellcheck -s bash -S warning "$f" 2>&1)"
        if [ -n "$out" ]; then
            bad "ShellCheck: $name"
            printf '%s\n' "$out" | sed 's|'"$TMP"'/||; s/^/    /'
        fi
    done
else
    echo "# 未安装 shellcheck, 跳过静态检查 (Termux: pkg install shellcheck)"
fi

if [ "$rc" = 0 ]; then echo "# lint 通过 (${#FILES[@]} 个脚本)"; else echo "# lint 未通过"; fi
exit "$rc"
