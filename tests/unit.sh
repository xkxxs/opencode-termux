#!/usr/bin/env bash
# install.sh 与它生成的 wrapper 的单元测试。
# 全程在临时目录里跑 (假的 $PREFIX / $HOME), 不碰真实安装。
# 需要联网的用例只下很小的元数据/索引; 大文件下载由 tests/integration.sh 在真机上验。
#
# 用法: bash tests/unit.sh
# 这些数组/函数在被 source 的安装器和 wrapper 里用到, 在本文件里只赋值不读取
# shellcheck disable=SC2034
set -uo pipefail
# 本机可能已设 OPENCODE_KEEP_LAST_GOOD=0; 测试要固定"默认行为", 由用例自己控制该变量
unset OPENCODE_KEEP_LAST_GOOD
unset OPENCODE_NO_AUTO_UPDATE
unset OPENCODE_LANG LC_ALL LC_MESSAGES
# 同理, 避免外部环境里的 PTY socket 设置影响 wrapper 默认值测试
unset OPENCODE_PTY_SOCKET_DIR
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SB="$(mktemp -d "${TMPDIR:-/tmp}/oc-unit.XXXXXX")"
HTTP_PID=""
trap 'rm -rf "$SB"; [ -z "$HTTP_PID" ] || kill "$HTTP_PID" 2>/dev/null' EXIT
# 假的"镜像": 用 node 起一个本地 HTTP 服务, 把沙箱目录当网站根。不能用 file:// ——
# CI 上新版 Ubuntu 的 curl 禁用了 file 协议 (Termux 的 curl 支持, 所以本机测不出来)
PORT=$((20000 + RANDOM % 20000))
node -e '
const http = require("http"), fs = require("fs"), path = require("path");
const root = process.argv[1], port = +process.argv[2];
http.createServer((q, s) => {
    const p = path.join(root, decodeURIComponent(q.url.split("?")[0]));
    if (!p.startsWith(root)) { s.writeHead(403); return s.end(); }
    fs.readFile(p, (e, d) => { if (e) { s.writeHead(404); return s.end("not found"); } s.end(d); });
}).listen(port, "127.0.0.1");
' "$SB" "$PORT" & HTTP_PID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.1; done
# wrapper 会导出 SSL_CERT_FILE=$PREFIX/etc/tls/cert.pem; 沙箱里没有这个文件, 会让 curl 的
# HTTPS 请求全部失败, 所以先记下真实的那份, 加载完 wrapper 后指回去
REAL_CERT="${PREFIX:-/usr}/etc/tls/cert.pem"
export PREFIX="$SB/prefix" HOME="$SB/home"
mkdir -p "$PREFIX" "$HOME"

# 加载安装器的函数: 脚本末尾的 return 让它被 source 时不执行安装
# shellcheck source=../install.sh
source "$ROOT/install.sh"
# 抽出生成的 wrapper, 同样只加载函数
awk '/^    cat > "\$WRAPPER_PATH" << .WRAPPER_EOF.$/{f=1;next} /^WRAPPER_EOF$/{f=0} f' \
    "$ROOT/install.sh" >"$SB/wrapper.sh"
# 安装器自己那份 backup_last_good: 只备份当前二进制与版本号
B="$HOME/.local/opencode"; mkdir -p "$B"
printf 'BIN-old' >"$B/opencode"; printf 'ORIG-old' >"$B/opencode.orig"
echo 1.0 >"$B/.version"
backup_last_good
[ "$(cat "$B/opencode.last-good")" = BIN-old ] && [ "$(cat "$B/.version.last-good")" = 1.0 ] \
    && [ ! -e "$B/opencode.orig.last-good" ] \
    && ok "安装器 backup_last_good: 只备份二进制与版本号" || bad "安装器 backup_last_good"
# shellcheck source=/dev/null
source "$SB/wrapper.sh"
# wrapper 顶部带 set -euo pipefail, 会在测试脚本里"任何一步非零就退出", 关掉 -e
set +e
if [ -f "$REAL_CERT" ]; then export SSL_CERT_FILE="$REAL_CERT"; else unset SSL_CERT_FILE; fi

# ---------- 安装器与 wrapper 之间的"同名函数"必须一字不差 ----------
# wrapper 是安装器里内嵌的一段独立脚本, 有一批函数两边各有一份。两份一旦悄悄走样,
# 就会出现"安装时一个行为、更新时另一个行为"。这里逐个比对函数体。
fn_body() { awk -v f="$2" '$0 ~ "^"f"\\(\\) \\{$" {on=1} on {print} on && /^\}$/ {exit}' "$1"; }
for f in keep_last_good auto_update_enabled backup_last_good sha512_b64 verify_integrity sha256_of verify_sha256 \
         api_artifacts_json api_artifacts_query github_latest_version github_asset_sha256 \
         curl_fetch download_one download_opencode_pkg \
         npm_dist_meta pick_consistent_copy fallback_tarball_urls oc_latest_version; do
    [ "$(fn_body "$ROOT/install.sh" "$f")" = "$(fn_body "$SB/wrapper.sh" "$f")" ] \
        && ok "安装器与 wrapper 的 $f 一致" || bad "安装器与 wrapper 的 $f 不一致"
done

N=0; FAILED=0
ok()   { N=$((N + 1)); echo "ok $N - $*"; }
bad()  { N=$((N + 1)); FAILED=$((FAILED + 1)); echo "not ok $N - $*"; }
# $1=描述, 其余=命令/函数: 退出码为 0 记通过
t()    { local d="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
# $1=描述, 其余=命令/函数: 在子 shell 里跑, 退出码为 0 记通过
# (安装器里 fail 会直接 exit, 只能隔离在子 shell 里)
ts()   { local d="$1"; shift; if ( "$@" ) >/dev/null 2>&1; then ok "$d"; else bad "$d"; fi; }
# $1=描述 $2=期望退出码, 其余=命令/函数 (子 shell 里跑)
trc()  { local d="$1" want="$2" rc=0; shift 2; ( "$@" ) >/dev/null 2>&1; rc=$?
         [ "$rc" = "$want" ] && ok "$d" || bad "$d (exit $rc, want $want)"; }

# ---------- 版本号同步 ----------
[ "$SCRIPT_VERSION" = "$(tr -d '[:space:]' <"$ROOT/VERSION")" ] \
    && ok "install.sh 的 SCRIPT_VERSION 与 VERSION 一致" \
    || bad "install.sh SCRIPT_VERSION ($SCRIPT_VERSION) 与 VERSION ($(tr -d '[:space:]' <"$ROOT/VERSION")) 不一致"

# ---------- opencode-pty socket 目录 ----------
# Android 的 /tmp 不可写; wrapper 必须把 opencode-pty 的 socket 根指向可写的 Termux tmp
case "${OPENCODE_PTY_SOCKET_DIR:-}" in
    /*) [ -d "$OPENCODE_PTY_SOCKET_DIR" ] && [ -w "$OPENCODE_PTY_SOCKET_DIR" ] \
            && [ "${#OPENCODE_PTY_SOCKET_DIR}" -le 50 ] \
            && ok "wrapper 导出 OPENCODE_PTY_SOCKET_DIR 指向可写短路径" \
            || bad "wrapper 导出的 OPENCODE_PTY_SOCKET_DIR 不可用: ${OPENCODE_PTY_SOCKET_DIR:-<empty>}" ;;
    *) bad "wrapper 未导出 OPENCODE_PTY_SOCKET_DIR" ;;
esac
# 用户显式设置的 OPENCODE_PTY_SOCKET_DIR 必须保留, 不被 wrapper 覆盖
( export OPENCODE_PTY_SOCKET_DIR=/custom/pty-sock; source "$SB/wrapper.sh"
  [ "$OPENCODE_PTY_SOCKET_DIR" = /custom/pty-sock ] ) >/dev/null 2>&1 \
    && ok "wrapper 保留用户设置的 OPENCODE_PTY_SOCKET_DIR" \
    || bad "wrapper 覆盖了用户设置的 OPENCODE_PTY_SOCKET_DIR"

# ---------- 哈希 / 完整性 ----------
# 期望值不写死, 用另一条路算: 把 base64 解回十六进制, 与 coreutils 的摘要比对
h2b() { printf '%s' "$1" | base64 -d | od -An -tx1 | tr -d ' \n'; }
printf 'hello' >"$SB/h.txt"
[ "$(h2b "$(sha512_b64 "$SB/h.txt")")" = "$(sha512sum "$SB/h.txt" | cut -d' ' -f1)" ] \
    && ok "sha512_b64" || bad "sha512_b64"
trc "sha512_b64 文件不存在 → 1" 1 sha512_b64 "$SB/no-such-file"
GOOD="sha512-$(sha512_b64 "$SB/h.txt")"
t   "verify_integrity 一致" verify_integrity "$SB/h.txt" "$GOOD"
printf 'hellp' >"$SB/h2.txt"
trc "verify_integrity 内容被改 → 1" 1 verify_integrity "$SB/h2.txt" "$GOOD"
trc "verify_integrity 期望值被改 → 1" 1 verify_integrity "$SB/h.txt" "${GOOD}x"
trc "verify_integrity 非 sha512 算法不放行 → 1" 1 verify_integrity "$SB/h.txt" "sha256-abc"
trc "verify_integrity 期望值为空 → 1" 1 verify_integrity "$SB/h.txt" ""

# ---------- npm 元数据 (联网, 只取元数据) ----------
if meta="$(npm_dist_meta "${TEST_OC_VERSION:-2.4.3}")" && [ -n "$meta" ]; then
    IFS=$'\t' read -r TU TI <<<"$meta"
    case "$TU" in https://*) ok "npm_dist_meta 给出 tarball URL" ;; *) bad "npm_dist_meta tarball URL: $TU" ;; esac
    case "$TI" in sha512-*==) ok "npm_dist_meta 给出 sha512 integrity" ;; *) bad "npm_dist_meta integrity: $TI" ;; esac
    # npm 不可用时走 registry 元数据: 把 npm 换成空命令再取一次。
    # 两个 registry 给的 tarball 主机名不同 (npmmirror 会改写成自己的域名), 所以只比 integrity
    npm() { return 127; }
    if meta2="$(npm_dist_meta "${TEST_OC_VERSION:-2.4.3}")" && IFS=$'\t' read -r _ TI2 <<<"$meta2" && [ "$TI2" = "$TI" ]; then
        ok "npm 不可用时从 registry 元数据取到相同的 integrity"
    else
        bad "npm 不可用时的 registry 回退 (meta2=$meta2)"
    fi
    unset -f npm
else
    bad "npm_dist_meta 取不到元数据 (网络?)"
fi

# ---------- SHA-256 ----------
printf 'hello' >"$SB/hs.txt"
[ "$(sha256_of "$SB/hs.txt")" = "$(sha256sum "$SB/hs.txt" | cut -d' ' -f1)" ] \
    && ok "sha256_of" || bad "sha256_of"
SGOOD="$(sha256_of "$SB/hs.txt")"
t "verify_sha256 一致" verify_sha256 "$SB/hs.txt" "$SGOOD"
trc "verify_sha256 内容被改 → 1" 1 verify_sha256 "$SB/h2.txt" "$SGOOD"
trc "verify_sha256 期望值为空 → 1" 1 verify_sha256 "$SB/hs.txt" ""

# ---------- update API artifacts 解析 (本地 fixture) ----------
mkdir -p "$SB/art"
cat >"$SB/art/artifacts.json" <<JSON
{"channel":"latest","artifacts":[
 {"channel":"latest","name":"cli","distribution":"aur","version":"9.9.9"},
 {"channel":"latest","name":"cli","distribution":"opencode","version":"9.9.9",
  "metadata":{"files":{"opencode-linux-arm64-musl.tar.gz":{"url":"http://127.0.0.1:$PORT/files/9.9.9/opencode-linux-arm64-musl.tar.gz","sha256":"abc123","size":1}}}}
]}
JSON
UPDATE_API_ALL="http://127.0.0.1:$PORT/art/artifacts.json"
_api_artifacts_cache=""
[ "$(api_artifacts_query version)" = "9.9.9" ] && ok "api_artifacts_query 取版本" || bad "api_artifacts_query 版本"
out="$(api_artifacts_query asset 9.9.9)"
[ "$out" = "http://127.0.0.1:$PORT/files/9.9.9/opencode-linux-arm64-musl.tar.gz"$'\t'"abc123" ] \
    && ok "api_artifacts_query 取 arm64-musl 文件与 sha256" || bad "api_artifacts_query asset: $out"
trc "api_artifacts_query 版本不匹配 → 1" 1 api_artifacts_query asset 9.9.8
[ "$(github_asset_sha256 9.9.9)" = "abc123" ] \
    && ok "github_asset_sha256 优先用 opencode.ai API" || bad "github_asset_sha256 API"

# ---------- OpenCode 包下载: 校验通过 / 被改拒绝 / npm 与 tar.gz 两种布局 ----------
# 用本地 HTTP 服务当镜像 (见开头的 node), 免得每个用例都下 130MB
mkdir -p "$SB/mir" && tar czf "$SB/mir/cli.tgz" -C "$SB" h.txt
curl_ok() {   # 假的 npm_dist_meta: $2 = 声称的 integrity
    printf 'http://127.0.0.1:%s/mir/cli.tgz\t%s\n' "$PORT" "$2"
}
curl_urls() { echo "http://127.0.0.1:$PORT/mir/cli.tgz"; }
# 保存真实实现供后面的来源 profile 用例调用 (这两个函数会被替换成本地镜像桩)
eval "$(declare -f fallback_tarball_urls | sed '1s/fallback_tarball_urls/real_fallback_tarball_urls/')"
npm_dist_meta() { curl_ok "$@" "sha512-$(sha512_b64 "$SB/mir/cli.tgz")"; }
fallback_tarball_urls() { curl_urls "$@"; }
OPENCODE_DOWNLOAD_SOURCE=npm
t   "download_opencode_pkg (npm) 校验通过" download_opencode_pkg 0.0.1 "$SB/out.tgz"
cmp -s "$SB/mir/cli.tgz" "$SB/out.tgz" && ok "download_opencode_pkg 文件内容原样落盘" || bad "download_opencode_pkg 落盘内容"
rm -f "$SB/out.tgz"
npm_dist_meta() { curl_ok "$@" "sha512-$(sha512_b64 "$SB/h.txt")"; }
trc "download_opencode_pkg (npm) integrity 不符 → 1, 不留文件" 1 download_opencode_pkg 0.0.1 "$SB/out.tgz"
[ ! -e "$SB/out.tgz" ] && ok "download_opencode_pkg 失败时不产出文件" || bad "download_opencode_pkg 失败后仍有文件"
npm_dist_meta() { return 1; }
trc "npm 取不到 integrity 时不下载" 1 download_opencode_pkg 0.0.1 "$SB/out.tgz"

# tar.gz 源 (opencode.ai 布局: 根目录直接是 opencode, 这里只测下载与校验)
mkdir -p "$SB/files/9.9.9"
cp "$SB/mir/cli.tgz" "$SB/files/9.9.9/opencode-linux-arm64-musl.tar.gz"
OPENCODE_FILES_BASE="http://127.0.0.1:$PORT/files"
OPENCODE_DOWNLOAD_SOURCE=opencode
github_asset_sha256() { sha256_of "$SB/files/9.9.9/opencode-linux-arm64-musl.tar.gz"; }
t   "download_opencode_pkg (opencode.ai) 校验通过" download_opencode_pkg 9.9.9 "$SB/out3.tgz"
cmp -s "$SB/files/9.9.9/opencode-linux-arm64-musl.tar.gz" "$SB/out3.tgz" \
    && ok "download_opencode_pkg tar.gz 内容原样落盘" || bad "download_opencode_pkg tar.gz 落盘内容"
rm -f "$SB/out3.tgz"
github_asset_sha256() { printf 'deadbeef'; }
trc "download_opencode_pkg (opencode.ai) SHA-256 不符 → 1" 1 download_opencode_pkg 9.9.9 "$SB/out3.tgz"
[ ! -e "$SB/out3.tgz" ] && ok "SHA-256 不符时不产出文件" || bad "SHA-256 不符后仍有文件"

# 校验值对得上但不是 tar.gz → 当作解包失败, 换源且不留文件
printf 'not a tarball' >"$SB/files/9.9.9/opencode-linux-arm64-musl.tar.gz"
github_asset_sha256() { sha256_of "$SB/files/9.9.9/opencode-linux-arm64-musl.tar.gz"; }
trc "tar.gz 解不开 → 1" 1 download_opencode_pkg 9.9.9 "$SB/out4.tgz"
[ ! -e "$SB/out4.tgz" ] && ok "解包失败时不产出文件" || bad "解包失败后仍有文件"

# 卡死判定与续传参数: 1KB/s × 120s, 默认无总超时, 第二次尝试带 -C -
curl() {
    local out="${*: -1}"
    printf '%s\n' "$*" >>"$SB/curl.args"
    [ -s "$out" ] || printf 'partial' >"$out"
    return 28
}
: >"$SB/curl.args"
trc "download_one 两次都失败 → 1" 1 download_one "http://127.0.0.1:1/x" "$SB/partial.tgz" tar deadbeef 0
[ "$(wc -l <"$SB/curl.args")" = 2 ] && ok "download_one 同源重试 2 次" || bad "download_one 重试次数: $(wc -l <"$SB/curl.args")"
grep -q -- '--speed-limit 1024' "$SB/curl.args" && grep -q -- '--speed-time 120' "$SB/curl.args" \
    && ok "download_one 带 1KB/s × 120s 卡死判定" || bad "download_one 缺少卡死判定参数"
grep -q -- '--max-time' "$SB/curl.args" && bad "默认不应有总超时" || ok "默认不设总超时"
grep -q -- '-C -' <<<"$(sed -n '1p' "$SB/curl.args")" && bad "第一次不应续传" || ok "第一次不续传"
grep -q -- '-C -' <<<"$(sed -n '2p' "$SB/curl.args")" && ok "失败后第二次续传" || bad "第二次没有续传"
: >"$SB/curl.args"
OPENCODE_DOWNLOAD_MAX_TIME=60
trc "download_one 指定总超时仍失败 → 1" 1 download_one "http://127.0.0.1:1/x" "$SB/partial2.tgz" tar deadbeef 0
grep -q -- '--max-time 60' "$SB/curl.args" && ok "OPENCODE_DOWNLOAD_MAX_TIME 生效" || bad "OPENCODE_DOWNLOAD_MAX_TIME 未生效"
OPENCODE_DOWNLOAD_MAX_TIME=0
unset -f curl

# ---------- Alpine 包: 多镜像各取一份再比对 ----------
IDX="$SB/APKINDEX.tar.gz"
if ( alpine_select_mirror "$IDX" ) >/dev/null 2>&1 && [ -s "$IDX" ]; then
    [ -n "$(alpine_version "$IDX" musl)" ] && ok "alpine_version 取到版本号" || bad "alpine_version"
    [ "$(apk_index_text "$IDX")" = "$(gzip -dc "$IDX" | tar -xOf - APKINDEX 2>/dev/null || true)" ] \
        && ok "apk_index_text 与直接解压一致" || bad "apk_index_text"
else
    bad "alpine_select_mirror 取不到 APKINDEX (网络?)"
fi
# 用本地镜像构造各种情形: a、b 是同一份好包, c 是被改过的, d 上什么都没有
mkdir -p "$SB/fidx"; printf 'P:fakepkg\nV:1.0\nC:zz=\n' >"$SB/fidx/APKINDEX"
FIDX="$SB/fakeidx.tar.gz"; tar czf "$FIDX" -C "$SB/fidx" APKINDEX
trc "索引里没有这个包 → 1" 1 alpine_fetch_apk "$FIDX" nosuchpkg "$SB/x.apk"
mkdir -p "$SB/apk/a" "$SB/apk/b" "$SB/apk/c" "$SB/apk/d"
printf 'GOOD' >"$SB/apk/a/fakepkg-1.0.apk"; cp "$SB/apk/a/fakepkg-1.0.apk" "$SB/apk/b/"
printf 'EVIL' >"$SB/apk/c/fakepkg-1.0.apk"
apk_out() { rm -f "$SB/f.apk" "$SB"/f.apk.[0-9]*; ( alpine_fetch_apk "$FIDX" fakepkg "$SB/f.apk" ) >/dev/null 2>&1 && [ "$(cat "$SB/f.apk")" = GOOD ]; }
MA="http://127.0.0.1:$PORT/apk/a"; MB="http://127.0.0.1:$PORT/apk/b"; MC="http://127.0.0.1:$PORT/apk/c"; MD="http://127.0.0.1:$PORT/apk/d"
ALPINE_BASE="$MA"; ALPINE_MIRRORS=("$MA" "$MB")
t "alpine_fetch_apk 两镜像一致 → 采用" apk_out
ALPINE_BASE="$MA"; ALPINE_MIRRORS=("$MA" "$MB" "$MC")
t "alpine_fetch_apk 三份里两份相同 → 采用多数派 (坏镜像在后)" apk_out
ALPINE_BASE="$MC"; ALPINE_MIRRORS=("$MA" "$MB" "$MC")
t "alpine_fetch_apk 坏镜像排在第一 → 仍采用多数派" apk_out
ALPINE_BASE="$MA"; ALPINE_MIRRORS=("$MA" "$MD")
t "alpine_fetch_apk 只有一个镜像可达 → 采用仅有的一份" apk_out
[ -z "$(ls "$SB"/f.apk.[0-9]* 2>/dev/null)" ] && ok "alpine_fetch_apk 成功后不留临时副本" || bad "alpine_fetch_apk 临时副本"
printf 'X' >"$SB/apk/b/fakepkg-1.0.apk"
ALPINE_BASE="$MA"; ALPINE_MIRRORS=("$MA" "$MB" "$MC")
trc "alpine_fetch_apk 三份各不相同 → 1" 1 alpine_fetch_apk "$FIDX" fakepkg "$SB/f.apk"
[ -z "$(ls "$SB"/f.apk.[0-9]* 2>/dev/null)" ] && ok "alpine_fetch_apk 放弃后不留临时副本" || bad "alpine_fetch_apk 放弃后残留"
ALPINE_BASE="$MD"; ALPINE_MIRRORS=("$MD")
trc "alpine_fetch_apk 全部镜像都取不到 → 1" 1 alpine_fetch_apk "$FIDX" fakepkg "$SB/f.apk"
ALPINE_BASE=""; ALPINE_MIRRORS=()

# ---------- 多镜像交叉比对 ----------
r=0; out="$(printf '1.0 a /p/a\n1.0 a /p/b\n' | pick_consistent_copy)" || r=$?
[ "$r" = 0 ] && [ "$out" = "/p/a" ] && ok "pick_consistent_copy 两份一致 → 0, 取第一份" || bad "pcc 一致 (rc=$r out=$out)"
r=0; out="$(printf '1.0 a /p/a\n1.0 b /p/b\n' | pick_consistent_copy 2>/dev/null)" || r=$?
[ "$r" = 1 ] && ok "pick_consistent_copy 同版本内容不同 → 1" || bad "pcc 不一致 (rc=$r)"
r=0; out="$(printf '1.0 a /p/a\n1.0 a /p/b\n0.9 z /p/c\n' | pick_consistent_copy)" || r=$?
[ "$r" = 0 ] && [ "$out" = "/p/a" ] && ok "pick_consistent_copy 忽略低版本副本" || bad "pcc 忽略低版本 (rc=$r out=$out)"
r=0; out="$(printf '1.0 a /p/a\n0.9 z /p/c\n' | pick_consistent_copy 2>/dev/null)" || r=$?
[ "$r" = 2 ] && [ "$out" = "/p/a" ] && ok "pick_consistent_copy 版本不同 → 取最高版, 返回 2" || bad "pcc 版本不同 (rc=$r out=$out)"
r=0; out="$(printf '2026.12.3.1 a /p/a\n2026.11.17.1 b /p/b\n' | pick_consistent_copy 2>/dev/null)" || r=$?
[ "$r" = 2 ] && [ "$out" = "/p/a" ] && ok "pick_consistent_copy 按日期式版本比较" || bad "pcc 日期版本 (rc=$r out=$out)"
r=0; printf '' | pick_consistent_copy >/dev/null 2>&1 || r=$?
[ "$r" = 1 ] && ok "pick_consistent_copy 没有副本 → 1" || bad "pcc 空 (rc=$r)"
r=0; out="$(printf '2.2.1 a /p/a\n2.2.1 b /p/b\n2.2.1 a /p/c\n' | pick_consistent_copy 2>/dev/null)" || r=$?
[ "$r" = 1 ] && ok "pick_consistent_copy 三份里有一份不同 → 1" || bad "pcc 三份不一致 (rc=$r)"

# ---------- dns53 组件: 本地镜像 ----------
cp -R "$ROOT/dns53" "$SB/m53a"; cp -R "$ROOT/dns53" "$SB/m53b"
DNS53_RAW_BASES=("http://127.0.0.1:$PORT/m53a" "http://127.0.0.1:$PORT/m53b")
t "fetch_dns53_payload 两镜像一致 → 成功" fetch_dns53_payload "$SB/d53"
[ -f "$SB/d53/dns-bootstrap.js" ] && [ -f "$SB/d53/check_dns.sh" ] && [ ! -e "$SB/d53/dns53.js" ] \
    && ok "fetch_dns53_payload 文件齐全 (无 root 守护进程)" || bad "fetch_dns53_payload 文件"
echo "# tampered" >>"$SB/m53b/dnsq.js"
trc "fetch_dns53_payload 同版本内容不同 → 1" 1 fetch_dns53_payload "$SB/d53x"
[ ! -e "$SB/d53x" ] && ok "被拒绝时不产出目录" || bad "被拒绝后仍产出目录"
DNS53_RAW_BASES=("http://127.0.0.1:$PORT/m53a" "http://127.0.0.1:$PORT/does-not-exist")
rm -rf "$SB/d53"; t "fetch_dns53_payload 只有一个镜像可达 → 仍成功" fetch_dns53_payload "$SB/d53"
DNS53_RAW_BASES=("http://127.0.0.1:$PORT/does-not-exist")
trc "fetch_dns53_payload 全部不可达 → 1" 1 fetch_dns53_payload "$SB/d53y"

# ---------- wrapper self-update: 本地镜像 ----------
fake_inst() {   # $1=路径 $2=版本 $3=标记文件
    printf '#!/usr/bin/env bash\nSCRIPT_VERSION="%s"\necho "$1" >>"%s"\n' "$2" "$3" >"$1"
}
fake_inst "$SB/i_a.sh" 9.9.9 "$SB/ran"; cp "$SB/i_a.sh" "$SB/i_b.sh"
INSTALLER_URLS=("http://127.0.0.1:$PORT/i_a.sh" "http://127.0.0.1:$PORT/i_b.sh")
t "run_installer_from_remote 两镜像一致 → 运行" run_installer_from_remote
grep -qx -- '--yes' "$SB/ran" && ok "self-update 以 --yes 运行" || bad "self-update 参数"
rm -f "$SB/ran"
fake_inst "$SB/i_b.sh" 9.9.9 "$SB/ran"; echo 'echo tampered' >>"$SB/i_b.sh"
trc "self-update 同版本内容不同 → 1, 不运行" 1 run_installer_from_remote
[ ! -e "$SB/ran" ] && ok "self-update 被拒绝时没有运行脚本" || bad "self-update 被拒绝后仍运行"
fake_inst "$SB/i_b.sh" 9.9.8 "$SB/ran"
t "self-update 版本不同 → 运行最高版" run_installer_from_remote
[ "$(wc -l <"$SB/ran")" = 1 ] && ok "self-update 只运行了一份" || bad "self-update 运行次数"
rm -f "$SB/ran"
printf '<html>error page</html>' >"$SB/i_b.sh"
t "self-update 镜像返回网页 → 忽略该镜像" run_installer_from_remote
[ "$(wc -l <"$SB/ran")" = 1 ] && ok "self-update 网页镜像未被运行" || bad "self-update 网页镜像"
rm -f "$SB/ran"
INSTALLER_URLS=("http://127.0.0.1:$PORT/i_b.sh")
trc "self-update 只有网页可取 → 1" 1 run_installer_from_remote

# ---------- last-good 备份与回滚: 只有二进制与版本号 ----------
# (上面的沙箱文件: opencode=BIN-old, .orig=ORIG-old, .version=1.0)
backup_last_good proot   # 旧参数应被忽略
[ "$(cat "$B/opencode.last-good")" = BIN-old ] && [ "$(cat "$B/.version.last-good")" = 1.0 ] \
    && [ ! -e "$B/opencode.orig.last-good" ] \
    && ok "backup_last_good: 忽略旧参数, 不产生 .orig.last-good" || bad "backup_last_good 内容"
printf 'BIN-new' >"$B/opencode"
t "restore_last_good 回滚成功" restore_last_good
[ "$(cat "$B/opencode")" = BIN-old ] && [ "$(cat "$B/.version")" = 1.0 ] \
    && ok "回滚后二进制与版本号都回到上一版" || bad "回滚内容: $(cat "$B/opencode") / $(cat "$B/.version")"

# OPENCODE_KEEP_LAST_GOOD=0: 不写备份, 并清掉已有副本 (省 265MB / 写入开销)
printf 'BIN-x' >"$B/opencode"; printf 'BIN-old' >"$B/opencode.last-good"
printf '1.0\n' >"$B/.version.last-good"; printf '2.0\n' >"$B/.version"
OPENCODE_KEEP_LAST_GOOD=0 backup_last_good
[ ! -e "$B/opencode.last-good" ] && [ ! -e "$B/.version.last-good" ] \
    && ok "OPENCODE_KEEP_LAST_GOOD=0: 不写备份并清掉旧副本" || bad "关闭备份后仍存在 last-good"
OPENCODE_KEEP_LAST_GOOD=0 restore_last_good \
    && bad "关闭备份后 restore_last_good 不该成功" || ok "关闭备份后无 last-good 可回滚"
( OPENCODE_KEEP_LAST_GOOD=false; ! keep_last_good ) \
    && ok "keep_last_good: false/no/off 写法也算关闭" || bad "keep_last_good 解析 false 失败"

# 安装时交互选择的答案写在 .keep-last-good, 更新时照此执行; 环境变量优先于文件
printf '0\n' >"$B/.keep-last-good"
! keep_last_good && ok "keep_last_good: .keep-last-good=0 → 关闭" || bad "配置文件 0 未生效"
OPENCODE_KEEP_LAST_GOOD=1 keep_last_good \
    && ok "keep_last_good: 环境变量 1 覆盖文件 0" || bad "环境变量未覆盖配置文件"
printf '1\n' >"$B/.keep-last-good"
keep_last_good && ok "keep_last_good: .keep-last-good=1 → 保留" || bad "配置文件 1 未生效"
printf '0\n' >"$B/.keep-last-good"
printf 'BIN-y' >"$B/opencode"; printf 'BIN-old' >"$B/opencode.last-good"
backup_last_good
[ ! -e "$B/opencode.last-good" ] \
    && ok "配置为不保留时, backup_last_good 不写备份并清掉旧副本" || bad "仍生成 last-good"
rm -f "$B/.keep-last-good"

# 安装时交互选择的自动更新开关写在 .auto-update, 启动检查时照此执行; 环境变量优先于文件
printf '0\n' >"$B/.auto-update"
! auto_update_enabled && ok "auto_update_enabled: .auto-update=0 → 关闭" || bad "自动更新配置文件 0 未生效"
OPENCODE_NO_AUTO_UPDATE=0 auto_update_enabled \
    && ok "auto_update_enabled: 环境变量 0 覆盖文件 0" || bad "环境变量未覆盖自动更新配置"
printf '1\n' >"$B/.auto-update"
auto_update_enabled && ok "auto_update_enabled: .auto-update=1 → 开启" || bad "自动更新配置文件 1 未生效"
OPENCODE_NO_AUTO_UPDATE=1 auto_update_enabled \
    && bad "环境变量 1 应关闭自动更新" || ok "auto_update_enabled: 环境变量 1 关闭自动更新"
rm -f "$B/.auto-update"
NONINTERACTIVE=1 ask_auto_update
[ ! -e "$B/.auto-update" ] && ok "ask_auto_update: 非交互模式不写配置" || bad "非交互模式写了 .auto-update"
OPENCODE_NO_AUTO_UPDATE=1 ask_auto_update >/dev/null 2>&1
[ ! -e "$B/.auto-update" ] && ok "ask_auto_update: 环境变量已指定时不写配置" || bad "环境变量已指定仍写 .auto-update"

# ---------- 依赖: Web 控制台创建 git 仓库需要 git ----------
fake="$SB/fakebin-nogit"; mkdir -p "$fake"
printf '#!/bin/sh\necho 0.19.3\n' >"$fake/patchelf"
printf '#!/bin/sh\necho v20.0.0\n' >"$fake/node"
printf '#!/bin/sh\necho 10.0.0\n' >"$fake/npm"
printf '#!/bin/sh\necho curl 8.0\n' >"$fake/curl"
ln -sf "$(command -v grep)" "$fake/grep"
ln -sf "$(command -v awk)" "$fake/awk"
chmod +x "$fake/patchelf" "$fake/node" "$fake/npm" "$fake/curl"
(
    PATH="$fake"
    pkg_install() { printf '%s\n' "$@" >"$SB/deps.args"; }
    ensure_toolchain_works() { return 0; }
    install_dependencies
) >/dev/null 2>&1 && grep -qx git "$SB/deps.args" \
    && ok "install_dependencies: 缺少 git 时会安装 git" \
    || bad "install_dependencies 未安装 git"

# ---------- pkg / dpkg: resolv.conf 归属冲突 ----------
# 本项目会写 $PREFIX/etc/resolv.conf, 升级到带 resolv-conf 包的版本时 dpkg 会停下来问;
# stdin 不是终端时直接报错, 把包留在"已解包未配置"。所以装包一律带"保留现有文件"的选项
pkg() { printf '%s\n' "$@" >"$SB/pkg.args"; }
pkg_install git
grep -qx -- '-o' "$SB/pkg.args" && grep -Fx -- 'Dpkg::Options::=--force-confdef' "$SB/pkg.args" \
    && grep -Fx -- 'Dpkg::Options::=--force-confold' "$SB/pkg.args" && grep -qx -- 'git' "$SB/pkg.args" \
    && ok "pkg_install 带上保留现有配置文件的 dpkg 选项" || bad "pkg_install 参数: $(tr '\n' ' ' <"$SB/pkg.args")"

# 工具链可执行性: libc++/openssl 过旧时 patchelf、node 会 "cannot locate symbol",
# 安装流程后面每一步都失败却看不出根因。这里应识别出来并补一次 pkg upgrade。
pkg() { printf '%s\n' "$@" >>"$SB/pkgup.args"; }
mkdir -p "$SB/brokenbin"
printf '#!/bin/sh\nexit 1\n' >"$SB/brokenbin/patchelf"; chmod +x "$SB/brokenbin/patchelf"
: >"$SB/pkgup.args"
( PATH="$SB/brokenbin:$PATH"; ensure_toolchain_works ) >/dev/null 2>&1 \
    && bad "ensure_toolchain_works: patchelf 坏时不该通过" \
    || ok "ensure_toolchain_works: patchelf 坏时失败"
grep -qx -- 'upgrade' "$SB/pkgup.args" && ok "ensure_toolchain_works: 尝试 pkg upgrade" \
    || bad "ensure_toolchain_works 未调用 pkg upgrade"
: >"$SB/pkgup.args"
ensure_toolchain_works >/dev/null 2>&1 && ok "ensure_toolchain_works: 工具正常时通过" \
    || bad "ensure_toolchain_works: 工具正常时被误判"
[ -s "$SB/pkgup.args" ] && bad "工具正常时不该调用 pkg upgrade" || ok "工具正常时不触发 pkg upgrade"
unset -f pkg
dpkg() { return 0; }   # 没有卡住的包: --configure -a 不输出任何东西
out="$(repair_dpkg)"; [ -z "$out" ] && ok "repair_dpkg: 没有卡住的包时静默" || bad "repair_dpkg 多余输出: $out"
dpkg() { echo "Setting up resolv-conf (1.3-1) ..."; }
load_locale zh-CN
out="$(repair_dpkg 2>&1)"
grep -q 'Setting up resolv-conf' <<<"$out" && grep -q '已补上' <<<"$out" \
    && ok "repair_dpkg: 补配置并把 dpkg 的输出转述出来" || bad "repair_dpkg 输出: $out"
load_locale en
unset -f dpkg

# ---------- 已删除的 proot / root 路径 ----------
for f in proot_bind_run proot_bind_exec proot_bind_opts kernel_needs_proot fake_osrelease \
         root_available dns53_alive apply_dns_mode resolve_dns_mode ensure_storage_access; do
    command -v "$f" >/dev/null && bad "wrapper 不应再有 $f" || ok "wrapper 已移除 $f"
done
for f in require_storage_access refresh_dns run_opencode ensure_musl_loader sync_resolv_shim; do
    command -v "$f" >/dev/null && ok "wrapper 仍有 $f" || bad "wrapper 缺少 $f"
done
command -v install_glibc_patchelf >/dev/null && bad "glibc patchelf 分支应已删除" || ok "glibc patchelf 分支已删除"

# ---------- dns53: 只保留无 root 的 bootstrap 方案 ----------
grep -q 'api.deepseek' "$ROOT/dns53/dns-bootstrap.js" \
    && bad "dns-bootstrap 仍在探测 AI 服务的域名" || ok "dns-bootstrap 不再探测 AI 服务的域名"
node --check "$ROOT/dns53/dns-bootstrap.js" 2>/dev/null && node --check "$ROOT/dns53/dnsq.js" 2>/dev/null \
    && ok "dns53 的 js 语法正确" || bad "dns53 的 js 语法错误"
[ ! -e "$ROOT/dns53/dns53.js" ] && [ ! -e "$ROOT/dns53/root.sh" ] && [ ! -e "$ROOT/dns53/dns53-aaaa" ] \
    && ok "root 版 dns53 文件已删除" || bad "root 版 dns53 文件仍在"

# ---------- 不再保留未打补丁的原件 ----------
# 补丁只改 interpreter, 重复施加幂等; 只留运行中的二进制, 坏了整份重新下载。
grep -qE 'cp +[^|;]*\$(REAL_BIN|NEW_BIN|new_bin)\.orig' "$ROOT/install.sh" \
    && bad "install.sh 仍在创建 .orig 副本" || ok "install.sh 不再创建 .orig 副本"

# ---------- 镜像候选校验: 索引正常但 .deb 下不了必须判废 ----------
MR="$SB/mirror"; mkdir -p "$MR/dists/stable/main/binary-aarch64" "$MR/pool/main/p/patchelf"
printf 'Package: patchelf\nVersion: 0.19.3\nFilename: pool/main/p/patchelf/patchelf_0.19.3_aarch64.deb\n\n' \
    | gzip >"$MR/dists/stable/main/binary-aarch64/Packages.gz"
printf 'fake-deb' >"$MR/pool/main/p/patchelf/patchelf_0.19.3_aarch64.deb"
mirror_debs_ok "http://127.0.0.1:$PORT/mirror" \
    && ok "mirror_debs_ok: 索引与 .deb 都在 → 通过" || bad "mirror_debs_ok 把正常源判废"
rm -f "$MR/pool/main/p/patchelf/patchelf_0.19.3_aarch64.deb"
mirror_debs_ok "http://127.0.0.1:$PORT/mirror" \
    && bad "mirror_debs_ok: .deb 取不到仍通过" || ok "mirror_debs_ok: .deb 取不到 → 判废"
grep -q 'tuna.tsinghua.edu.cn/termux' "$ROOT/install.sh" \
    && bad "清华 Termux 源应已移除 (IPv4 403)" || ok "清华 Termux 源已移除"

# ---------- 多语言 / 持久配置 / 来源 profile ----------
t "语言包与 install.sh 内嵌块同步" bash "$ROOT/tools/build-locales.sh" --check

load_locale en
out="$(msg OC_LATEST 1.2.3)"
[[ "$out" == *"Latest version: 1.2.3"* ]] && ok "load_locale en 输出英文" || bad "en 文案: $out"
load_locale zh-CN
out="$(msg OC_LATEST 1.2.3)"
[[ "$out" == *"最新版本: 1.2.3"* ]] && ok "load_locale zh-CN 输出中文" || bad "zh-CN 文案: $out"

mkdir -p "${CONFIG_FILE%/*}"
printf 'foo=bar\nlang=zh-CN\nbaz=1\n' >"$CONFIG_FILE"
[ "$(config_read_lang)" = zh-CN ] && ok "config_read_lang 读取 lang" || bad "config_read_lang: $(config_read_lang)"
config_write_lang en
grep -qx 'lang=en' "$CONFIG_FILE" && grep -qx 'foo=bar' "$CONFIG_FILE" && grep -qx 'baz=1' "$CONFIG_FILE" \
    && ok "config_write_lang 更新 lang 并保留其它配置" || bad "配置写回内容: $(cat "$CONFIG_FILE")"
rm -f "$CONFIG_FILE"
[ "$(resolve_lang "")" = en ] && ok "默认语言为 English" || bad "默认语言: $(resolve_lang "")"
[ "$(OPENCODE_LANG=zh-CN resolve_lang "")" = zh-CN ] && ok "OPENCODE_LANG 覆盖默认/配置" || bad "OPENCODE_LANG"
[ "$(OPENCODE_LANG=zh-CN resolve_lang en)" = en ] && ok "--lang 优先于 OPENCODE_LANG" || bad "--lang 优先级"
[ "$(LANG=zh_CN.UTF-8 resolve_lang "")" = zh-CN ] && ok "LC_* / LANG 选中中文" || bad "LANG 解析"
config_write_lang zh-CN
[ "$(LANG=en_US.UTF-8 resolve_lang "")" = zh-CN ] && ok "持久配置优先于 LANG" || bad "配置优先级"
[ "$(OPENCODE_LANG=en resolve_lang "")" = en ] && ok "OPENCODE_LANG 优先于持久配置" || bad "env vs 配置"
resolve_lang xx >/dev/null 2>&1 && bad "非法语言应失败" || ok "非法语言被拒绝"
rm -f "$CONFIG_FILE"

[ "$(source_profile_for_lang en)" = official ] && [ "$(source_profile_for_lang zh-CN)" = china ] \
    && ok "语言映射来源 profile (en=official, zh-CN=china)" || bad "来源 profile 映射"

# 交互语言提示不能在 $(prompt_language) 中被吞掉 (提示走 stderr, stdout 只返回语言代码)
if command -v script >/dev/null 2>&1; then
    # 先等子 shell 起好, 输入后再保持 pty 打开一段时间, 否则 script 可能在子进程输出前就因 stdin EOF 退出 (竞态)
    prompt_out="$({ sleep 1; printf '2\n'; sleep 2; } | TEST_ROOT="$ROOT" script -qec 'source "$TEST_ROOT/install.sh" >/dev/null 2>&1; chosen="$(prompt_language)"; printf "CHOSEN=[%s]\n" "$chosen"' /dev/null 2>/dev/null | tr -d '\r')"
    chosen_line="$(printf '%s\n' "$prompt_out" | sed -n 's/^CHOSEN=\[\(.*\)\]$/\1/p' | tail -1)"
    [ "$chosen_line" = zh-CN ] && grep -q 'Select language / 选择语言' <<<"$prompt_out" \
        && ok "交互语言提示可见且选中值不被提示文本污染" || bad "交互语言提示/选值: $prompt_out"
else
    ok "交互语言提示 (无 script 命令, 跳过 pty 测试)"
fi

# 是否切换 Termux 软件镜像源: English profile 直接跳过; 中文 profile 默认 Y, 选 n 跳过
out="$( (load_locale en; apply_source_profile; ask_switch_mirror) 2>&1 )" && bado=0 || bado=1
[ "$bado" = 1 ] && grep -q 'Official-only source profile' <<<"$out" \
    && ok "ask_switch_mirror: English profile 跳过并提示仅官方源" || bad "ask_switch_mirror official: $out"
if command -v script >/dev/null 2>&1; then
    prompt_out="$({ sleep 1; printf 'n\n\n'; sleep 2; } | TEST_ROOT="$ROOT" script -qec 'source "$TEST_ROOT/install.sh" >/dev/null 2>&1; load_locale zh-CN; apply_source_profile; ask_switch_mirror && echo M1=yes || echo M1=no; ask_switch_mirror && echo M2=yes || echo M2=no' /dev/null 2>/dev/null | tr -d '\r')"
    grep -q 'M1=no' <<<"$prompt_out" && grep -q 'M2=yes' <<<"$prompt_out" \
        && grep -q '是否自动切换 Termux 软件镜像源' <<<"$prompt_out" \
        && ok "ask_switch_mirror: 中文 profile 提示可见, n 跳过 / 回车默认切换" || bad "ask_switch_mirror 中文: $prompt_out"
else
    ok "ask_switch_mirror (无 script 命令, 跳过 pty 测试)"
fi

load_locale en; apply_source_profile
[ "$SOURCE_PROFILE" = official ] && [ "${#DNS53_RAW_BASES[@]}" = 1 ] && [[ "${DNS53_RAW_BASES[0]}" == https://raw.githubusercontent.com/* ]] \
    && [ "${#ALPINE_MIRRORS[@]}" = 1 ] && [[ "${ALPINE_MIRRORS[0]}" == https://dl-cdn.alpinelinux.org/* ]] \
    && ok "English profile: 官方 raw / Alpine 官方源" || bad "English profile URLs"
out="$(real_fallback_tarball_urls 1.2.3)"
grep -q '^https://registry.npmjs.org/' <<<"$out" && ! grep -q 'npmmirror' <<<"$out" \
    && ok "English profile: npm 回退仅 registry.npmjs.org" || bad "English npm URLs: $out"
LOAD_LOCALE_OUT="$(load_locale zh-CN; apply_source_profile; printf '%s|%s|%s|%s' "$SOURCE_PROFILE" "${#DNS53_RAW_BASES[@]}" "${#ALPINE_MIRRORS[@]}" "$(real_fallback_tarball_urls 1.2.3 | wc -l)")"
[ "$LOAD_LOCALE_OUT" = "china|3|4|2" ] && ok "中文 profile: 保留多镜像 (gh-proxy/jsDelivr/raw, Alpine 四源, npm 双源)" \
    || bad "中文 profile: $LOAD_LOCALE_OUT"
load_locale en; apply_source_profile

# wrapper 的来源 URL 也必须按语言 profile 切换 (重新在子 shell 里 source wrapper)
out="$(OPENCODE_LANG=en bash -c 'source "$1" >/dev/null 2>&1; printf "%s|%s|%s|%s" "${#SCRIPT_VERSION_URLS[@]}" "${SCRIPT_VERSION_URLS[0]}" "${#INSTALLER_URLS[@]}" "${INSTALLER_URLS[0]}"' _ "$SB/wrapper.sh")"
[[ "$out" == "1|https://raw.githubusercontent.com/xkxxs/opencode-termux/main/VERSION?t=__TS__|1|https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh?t=__TS__" ]] \
    && ok "wrapper English profile: VERSION/install 仅 GitHub raw" || bad "wrapper English URLs: $out"
out="$(OPENCODE_LANG=zh-CN bash -c 'source "$1" >/dev/null 2>&1; printf "%s|%s|%s|%s" "${#SCRIPT_VERSION_URLS[@]}" "${SCRIPT_VERSION_URLS[0]}" "${#INSTALLER_URLS[@]}" "${INSTALLER_URLS[0]}"' _ "$SB/wrapper.sh")"
[[ "$out" == "3|https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/VERSION?t=__TS__|3|https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh?t=__TS__" ]] \
    && ok "wrapper 中文 profile: VERSION/install 三镜像 (gh-proxy 优先)" || bad "wrapper 中文 URLs: $out"

write_locale_catalogs || true
[ -s "$OPENCODE_DIR/locales/en.sh" ] && [ -s "$OPENCODE_DIR/locales/zh-CN.sh" ] \
    && ok "write_locale_catalogs 写出 wrapper 语言包" || bad "wrapper 语言包缺失"
config_write_lang zh-CN
out="$(bash -c 'source "$1"; msg OC_LATEST 1.2.3' _ "$SB/wrapper.sh" 2>/dev/null)"
[[ "$out" == *"最新版本: 1.2.3"* ]] && ok "wrapper 按持久配置加载中文语言包" || bad "wrapper 中文输出: $out"
config_write_lang en
out="$(bash -c 'source "$1"; msg OC_LATEST 1.2.3' _ "$SB/wrapper.sh" 2>/dev/null)"
[[ "$out" == *"Latest version: 1.2.3"* ]] && ok "wrapper 按持久配置加载英文语言包" || bad "wrapper 英文输出: $out"
rm -f "$CONFIG_FILE"

rc=0; out="$(bash "$ROOT/install.sh" --lang xx 2>&1)" || rc=$?
[ "$rc" = 1 ] && [[ "$out" == *"Unsupported language: xx"* ]] \
    && ok "--lang 非法值被拒绝并输出英文提示" || bad "--lang 非法值: rc=$rc out=$out"

# ---------- 回归测试: 本轮审查修复 ----------
# 远程 VERSION 是垃圾内容 (镜像返回网页等) 时不当作版本号
out="$(bash -c 'source "$1" >/dev/null 2>&1; curl(){ printf "not-a-version\n"; }; SCRIPT_VERSION_URLS=(https://example.invalid/VERSION); latest_script_version || echo REJECTED' _ "$SB/wrapper.sh")"
[ "$out" = REJECTED ] && ok "latest_script_version 拒绝非版本号内容" || bad "latest_script_version 垃圾内容: $out"

# 失败退避: INTERVAL < 3600 时不写未来时间戳导致立即重查
out="$(bash -c 'source "$1" >/dev/null 2>&1; d=$(mktemp -d); BIN_DIR=$d; UPDATE_CHECK_STAMP=$d/.ts; UPDATE_CHECK_INTERVAL=600; mark_update_checked 0; update_check_due && echo DUE || echo WAIT; rm -rf "$d"' _ "$SB/wrapper.sh")"
[ "$out" = WAIT ] && ok "mark_update_checked 失败退避 (INTERVAL=600) 不会立即重查" || bad "失败退避: $out"
out="$(bash -c 'source "$1" >/dev/null 2>&1; d=$(mktemp -d); BIN_DIR=$d; UPDATE_CHECK_STAMP=$d/.ts; UPDATE_CHECK_INTERVAL=0; mark_update_checked 0; update_check_due && echo DUE || echo WAIT; rm -rf "$d"' _ "$SB/wrapper.sh")"
[ "$out" = DUE ] && ok "mark_update_checked 失败退避 (INTERVAL=0) 仍每次检查" || bad "失败退避 INTERVAL=0: $out"

# ensure_path_rc: rc 里仅在注释提到 .local/bin 时仍应写入 PATH
out="$(bash -c 'source "$1" >/dev/null 2>&1; d=$(mktemp -d); HOME_DIR=$d; SHELL=/bin/bash; printf "# ~/.local/bin note\n" > "$d/.bashrc"; ensure_path_rc >/dev/null 2>&1; grep -c "export PATH=\"\$HOME/.local/bin" "$d/.bashrc"; rm -rf "$d"' _ "$ROOT/install.sh")"
[ "$out" = 1 ] && ok "ensure_path_rc 忽略注释中的 .local/bin" || bad "ensure_path_rc: $out"

# dns-bootstrap badAnswer 对畸形报文不抛异常且判坏
out="$(node -e '
const fs=require("fs");
const s=fs.readFileSync(process.argv[1],"utf8");
const a=s.indexOf("function badAnswer");
const b=s.indexOf("// 对单个服务器实测");
eval(s.slice(a,b));
const p=Buffer.alloc(22);
p.writeUInt16BE(0,2); p.writeUInt16BE(0,4); p.writeUInt16BE(1,6); p[12]=20;
console.log(badAnswer(p));
' "$ROOT/dns53/dns-bootstrap.js" 2>/dev/null)"
[ "$out" = true ] && ok "badAnswer 畸形报文返回坏应答而不崩溃" || bad "badAnswer: $out"

# ---------- 被 source 时不安装 ----------
# 这两个脚本能走到这里, 说明 source 它们没有触发安装/启动 (否则早就在这里失败了)
ok "install.sh 与 wrapper 被 source 时只加载函数"

echo "1..$N"
[ "$FAILED" = 0 ] && echo "# all passed" || echo "# FAILED: $FAILED"
[ "$FAILED" = 0 ]
