#!/usr/bin/env bash
# install.sh 与它生成的 wrapper 的单元测试。
# 全程在临时目录里跑 (假的 $PREFIX / $HOME), 不碰真实安装。
# 需要联网的用例只下很小的元数据/索引; 大文件下载由 tests/integration.sh 在真机上验。
#
# 用法: bash tests/unit.sh
# 这些数组/函数在被 source 的安装器和 wrapper 里用到, 在本文件里只赋值不读取
# shellcheck disable=SC2034
set -uo pipefail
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
# 安装器自己那份 backup_last_good: sdcard 模式不留 .orig.last-good, 旧的一份也清掉
B="$HOME/.local/opencode"; mkdir -p "$B"
printf 'BIN-old' >"$B/opencode"; printf 'ORIG-old' >"$B/opencode.orig"; printf 'STALE' >"$B/opencode.orig.last-good"
echo 1.0 >"$B/.version"; echo native >"$B/.mode"
backup_last_good sdcard
[ ! -e "$B/opencode.orig.last-good" ] && [ "$(cat "$B/opencode.last-good")" = BIN-old ] \
    && ok "安装器 backup_last_good sdcard: 不留 .orig.last-good" || bad "安装器 backup_last_good sdcard"
# shellcheck source=/dev/null
source "$SB/wrapper.sh"
# wrapper 顶部带 set -euo pipefail, 会在测试脚本里"任何一步非零就退出", 关掉 -e
set +e
if [ -f "$REAL_CERT" ]; then export SSL_CERT_FILE="$REAL_CERT"; else unset SSL_CERT_FILE; fi

# ---------- 安装器与 wrapper 之间的"同名函数"必须一字不差 ----------
# wrapper 是安装器里内嵌的一段独立脚本, 有一批函数两边各有一份。两份一旦悄悄走样,
# 就会出现"安装时一个行为、更新时另一个行为"。这里逐个比对函数体。
fn_body() { awk -v f="$2" '$0 ~ "^"f"\\(\\) \\{$" {on=1} on {print} on && /^\}$/ {exit}' "$1"; }
for f in backup_last_good sha512_b64 verify_integrity sha256_of verify_sha256 \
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
sed -n '1p' "$SB/curl.args" | grep -q -- '-C -' && bad "第一次不应续传" || ok "第一次不续传"
sed -n '2p' "$SB/curl.args" | grep -q -- '-C -' && ok "失败后第二次续传" || bad "第二次没有续传"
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
cp -r "$ROOT/dns53" "$SB/m53a"; cp -r "$ROOT/dns53" "$SB/m53b"
DNS53_RAW_BASES=("http://127.0.0.1:$PORT/m53a" "http://127.0.0.1:$PORT/m53b")
t "fetch_dns53_payload 两镜像一致 → 成功" fetch_dns53_payload "$SB/d53"
[ -f "$SB/d53/dns53.js" ] && [ -f "$SB/d53/root.sh" ] && ok "fetch_dns53_payload 文件齐全" || bad "fetch_dns53_payload 文件"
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

# ---------- last-good 备份与回滚: 仅 proot DNS 模式保留 .orig.last-good ----------
# (上面的沙箱文件: opencode=BIN-old, .orig=ORIG-old, .version=1.0)
backup_last_good proot
[ "$(cat "$B/opencode.orig.last-good")" = ORIG-old ] \
    && ok "proot 模式: 留下 .orig.last-good" || bad "proot 模式未留 .orig.last-good"
printf 'ORIG-new' >"$B/opencode.orig"; printf 'BIN-new' >"$B/opencode"
t "restore_last_good 回滚成功" restore_last_good
[ "$(cat "$B/opencode")" = BIN-old ] && [ "$(cat "$B/opencode.orig")" = ORIG-old ] \
    && ok "回滚后二进制与 .orig 都回到上一版" || bad "回滚内容: $(cat "$B/opencode") / $(cat "$B/opencode.orig")"
printf 'ORIG-new' >"$B/opencode.orig"; rm -f "$B/opencode.orig.last-good"
out="$(OPENCODE_DNS_MODE=sdcard restore_last_good 2>&1)"; [ "$(cat "$B/opencode.orig")" = ORIG-new ] && ! printf '%s' "$out" | grep -q '缺少' \
    && ok "sdcard 模式缺少 .orig.last-good: 回滚照常, 不告警" || bad "sdcard 回滚输出: $out"
printf 'ORIG-new' >"$B/opencode.orig"
out="$(OPENCODE_DNS_MODE=proot restore_last_good 2>&1)"
printf '%s' "$out" | grep -q '缺少' && ok "proot 模式缺少 .orig.last-good: 提示" || bad "proot 回滚输出: $out"

# ---------- pkg / dpkg: resolv.conf 归属冲突 ----------
# 本项目会写 $PREFIX/etc/resolv.conf, 升级到带 resolv-conf 包的版本时 dpkg 会停下来问;
# stdin 不是终端时直接报错, 把包留在"已解包未配置"。所以装包一律带"保留现有文件"的选项
pkg() { printf '%s\n' "$@" >"$SB/pkg.args"; }
pkg_install proot
grep -qx -- '-o' "$SB/pkg.args" && grep -Fx -- 'Dpkg::Options::=--force-confdef' "$SB/pkg.args" \
    && grep -Fx -- 'Dpkg::Options::=--force-confold' "$SB/pkg.args" && grep -qx -- 'proot' "$SB/pkg.args" \
    && ok "pkg_install 带上保留现有配置文件的 dpkg 选项" || bad "pkg_install 参数: $(tr '\n' ' ' <"$SB/pkg.args")"
unset -f pkg
dpkg() { return 0; }   # 没有卡住的包: --configure -a 不输出任何东西
out="$(repair_dpkg)"; [ -z "$out" ] && ok "repair_dpkg: 没有卡住的包时静默" || bad "repair_dpkg 多余输出: $out"
dpkg() { echo "Setting up resolv-conf (1.3-1) ..."; }
out="$(repair_dpkg 2>&1)"
printf '%s' "$out" | grep -q 'Setting up resolv-conf' && printf '%s' "$out" | grep -q '已补上' \
    && ok "repair_dpkg: 补配置并把 dpkg 的输出转述出来" || bad "repair_dpkg 输出: $out"
unset -f dpkg

# ---------- proot 绑定参数 (proot_bind_run / proot_bind_exec 共用) ----------
mkdir -p "$PREFIX/lib/musl" "$PREFIX/etc"
: >"$PREFIX/lib/musl/libstdc++.so.6"; : >"$PREFIX/lib/musl/libgcc_s.so.1"
proot_bind_opts; OPTS="$(printf '%s ' "${PROOT_OPTS[@]}")"
has() { case " $OPTS" in *" $1 "*) return 0 ;; esac; return 1; }
has "-b ${PREFIX}/lib/ld-musl-aarch64.so.1:/lib/ld-musl-aarch64.so.1" && has "-b ${PREFIX}/lib/musl/libstdc++.so.6:/usr/lib/libstdc++.so.6" \
    && has "-b ${PREFIX}/lib/musl/libgcc_s.so.1:/usr/lib/libgcc_s.so.1" && ok "proot_bind_opts: loader 与两个运行库的绑定齐全" || bad "proot_bind_opts: $OPTS"
if kernel_needs_proot; then
    has "-k 5.10.0" && has "-b ${BIN_DIR}/.fake-osrelease:/proc/sys/kernel/osrelease" \
        && ok "proot_bind_opts: 内核 >= 5.11 时带上 -k 5.10.0 与假 osrelease" || bad "proot_bind_opts -k: $OPTS"
else
    has "-k 5.10.0" && bad "proot_bind_opts: 内核 < 5.11 不该带 -k" || ok "proot_bind_opts: 内核 < 5.11 不带 -k"
fi
printf 'nameserver 1.1.1.1\n' >"$PREFIX/etc/resolv.conf"
proot_bind_opts; OPTS="$(printf '%s ' "${PROOT_OPTS[@]}")"
has "-b ${PREFIX}/etc/resolv.conf:/etc/resolv.conf" && ok "proot_bind_opts: 有 resolv.conf 时绑定它" || bad "proot_bind_opts resolv: $OPTS"
rm -f "$PREFIX/etc/resolv.conf"
proot_bind_opts; OPTS="$(printf '%s ' "${PROOT_OPTS[@]}")"
has "resolv.conf" && bad "proot_bind_opts: 没有 resolv.conf 时不该绑定" || ok "proot_bind_opts: 没有 resolv.conf 时不绑定"
for f in proot_bind_run proot_bind_exec proot_bind_opts kernel_needs_proot fake_osrelease; do
    command -v "$f" >/dev/null && ok "wrapper 仍有 $f" || bad "wrapper 缺少 $f"
done
command -v proot_run >/dev/null && bad "没人调用的 proot_run 应已删除" || ok "没人调用的 proot_run 已删除"
command -v install_glibc_patchelf >/dev/null && bad "glibc patchelf 分支应已删除" || ok "glibc patchelf 分支已删除"

# ---------- dns53.js: 畸形报文不能让转发器退出 ----------
# 它平时以 root 绑 127.0.0.1:53; 这里用 DNS53_PORT 绑一个高位口来测, 不需要 root
if command -v node >/dev/null 2>&1; then
    D53="$SB/dns53t"; mkdir -p "$D53"; P=$((20000 + RANDOM % 20000))
    DNS53_DIR="$D53" DNS53_PORT="$P" node "$ROOT/dns53/dns53.js" & D53PID=$!
    for _ in $(seq 1 50); do grep -q listening "$D53/logs/dns53.log" 2>/dev/null && break; sleep 0.1; done
    grep -q "listening on 127.0.0.1:$P" "$D53/logs/dns53.log" 2>/dev/null && ok "dns53.js 能在指定端口启动" || bad "dns53.js 没能启动"
    out="$(DNS53_PORT="$P" timeout 10 node -e '
        const dgram = require("dgram"); const s = dgram.createSocket("udp4"); const port = +process.env.DNS53_PORT;
        const bad = [Buffer.alloc(0), Buffer.alloc(1), Buffer.from("garbage!!"), Buffer.alloc(11)];
        const q = Buffer.concat([Buffer.from([0x12, 0x34, 0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]),
                                 Buffer.from([3, 100, 111, 109]), Buffer.from([0]), Buffer.from([0, 28, 0, 1])]);   // com. AAAA IN
        const t = setTimeout(() => { console.log("NO-REPLY"); s.close(); }, 6000);
        for (const b of bad) s.send(b, port, "127.0.0.1");
        s.send(q, port, "127.0.0.1");   // 合法的 AAAA 查询: 默认屏蔽, 直接应答, 不需要联网
        s.on("message", (m) => { if (m.length >= 12 && m[0] === 0x12 && (m[2] & 0x80)) { console.log("REPLIED"); clearTimeout(t); s.close(); } });
    ' 2>&1)"
    printf '%s' "$out" | grep -q REPLIED && ok "dns53.js 吃了 4 个畸形报文后仍能应答" || bad "dns53.js 畸形报文后没有应答 ($out)"
    kill -0 "$D53PID" 2>/dev/null && ok "dns53.js 进程还活着" || bad "dns53.js 进程已退出"
    kill "$D53PID" 2>/dev/null; wait "$D53PID" 2>/dev/null
else
    echo "# (没有 node, 跳过 dns53.js 用例)"
fi
grep -q 'api.deepseek' "$ROOT/dns53/dns-bootstrap.js" \
    && bad "dns-bootstrap 仍在探测 AI 服务的域名" || ok "dns-bootstrap 不再探测 AI 服务的域名"
node --check "$ROOT/dns53/dns53.js" 2>/dev/null && node --check "$ROOT/dns53/dns-bootstrap.js" 2>/dev/null \
    && ok "dns53 的 js 语法正确" || bad "dns53 的 js 语法错误"

# ---------- 被 source 时不安装 ----------
# 这两个脚本能走到这里, 说明 source 它们没有触发安装/启动 (否则早就在这里失败了)
ok "install.sh 与 wrapper 被 source 时只加载函数"

echo "1..$N"
[ "$FAILED" = 0 ] && echo "# all passed" || echo "# FAILED: $FAILED"
[ "$FAILED" = 0 ]
