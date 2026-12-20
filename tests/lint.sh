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

FILES=("$ROOT/install.sh" "$ROOT"/tests/*.sh "$ROOT"/dns53/*.sh "$ROOT"/tools/*.sh)

# 安装器里内嵌了两段独立脚本 (heredoc 里), shellcheck 看不到, 先抽出来
awk '/^    cat > "\$WRAPPER_PATH" << .WRAPPER_EOF.$/{f=1;next} /^WRAPPER_EOF$/{f=0} f' \
    "$ROOT/install.sh" >"$TMP/wrapper.sh"
awk '/^    cat > "\$shared_path" << .SHARED_EOF.$/{f=1;next} /^SHARED_EOF$/{f=0} f' \
    "$ROOT/install.sh" >"$TMP/opencode-shared.sh"
[ -s "$TMP/wrapper.sh" ] || bad "没能从 install.sh 里抽出 wrapper"
[ -s "$TMP/opencode-shared.sh" ] || bad "没能从 install.sh 里抽出 opencode-shared"
FILES+=("$TMP/wrapper.sh" "$TMP/opencode-shared.sh")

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
