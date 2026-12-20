# opencode-termux

**Run official OpenCode natively on Android with Termux — one-command install, DNS repair, no root, no proot, auto update and rollback. English (default) is for global users and uses official sources only; 简体中文 is for mainland China users and uses the China mirror profile.**

**在 Android 上通过 Termux 原生运行官方 OpenCode：一键安装、DNS 探测修复、无 root / 无 proot、自动更新与回滚。English（默认）面向海外用户，仅使用官方源；简体中文面向国内用户，使用国内镜像 profile。**

[English](README.md) | **简体中文**

Termux (Android ARM64) 一键安装**官方** OpenCode CLI **V2**，纯脚本方案，不发布 npm 分发包。
**无 root、无 proot**，安装时自动切换可用镜像，内置 DNS 探测与修复，更新失败自动回滚。

[![release](https://img.shields.io/github/v/release/xkxxs/opencode-termux?label=release&color=blue)](https://github.com/xkxxs/opencode-termux/releases)
[![license](https://img.shields.io/badge/license-MIT-3fb950)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Termux%20aarch64-1f6feb)](#前置要求)
[![国内网络](https://img.shields.io/badge/%E5%9B%BD%E5%86%85%E7%BD%91%E7%BB%9C-%E9%95%9C%E5%83%8F%E8%87%AA%E5%8A%A8%E5%88%87%E6%8D%A2%20%2B%20DNS%20%E4%BF%AE%E5%A4%8D-8957e5)](#国内网络优化重点)

> **国内优化**：Termux 软件源自动测速换源 · npm registry 跟随本机配置 · OpenCode 包 npm → GitHub Releases 多源回退 ·
> 安装脚本与依赖多镜像自动回退 · dns53 解决 Android 上 musl 程序的 DNS 超时

## 30 秒安装

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

运行后第一步选择界面语言：输入 `2` 选中文（也可在命令后加 `--lang zh-CN` 直接指定并写入持久配置；直接回车沿用已保存语言，首次默认 English）。交互安装还会询问是否保留回滚备份，以及（中文界面）是否自动切换 Termux 软件镜像源：默认 `Y` 自动测速换源，选 `n` 则保持当前镜像源配置并继续升级软件包；English 界面按设计跳过镜像切换。

装完当前会话就能直接用：

```bash
opencode
```

要求：**Termux + aarch64 (ARM64)**，不需要 root，也不需要 proot。
默认约占 530MB 磁盘（当前版 + 上一版，各约 265MB；关闭回滚备份后约 265MB），更新瞬间峰值约 900MB，详见[磁盘占用](#磁盘占用)。

<details>
<summary>拉不动？换另外两个镜像</summary>

```bash
# 备选 1: jsDelivr CDN (约 12 小时缓存, 新提交可能延迟)
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/install.sh)

# 备选 2: GitHub 直连 (实时, 但国内可能超时)
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

</details>

## 截图

<p align="center">
  <img src="docs/assets/tablet-chat.webp" alt="OpenCode 在 Android 平板上运行，连接 DeepSeek 与 MCP" width="100%">
</p>

<p align="center">
  <img src="docs/assets/phone-welcome.webp" alt="OpenCode 在 Android 手机 Termux 中启动" width="23%">
  &nbsp;&nbsp;
  <img src="docs/assets/tablet-welcome.webp" alt="OpenCode TUI 欢迎界面与模型选择" width="74%">
</p>

手机竖屏 / 平板横屏，均为 Termux 原生运行，无 proot、无投屏。

## 它解决什么问题

在 Android 上跑 OpenCode，坑几乎都不在 OpenCode 本身：

| 常见坑 | 这个项目怎么做 |
|---|---|
| 官方安装脚本在 Termux 上判定失误，装成 glibc 版，直接 segfault | 写死官方 `@opencode/cli-linux-arm64-musl`，`patchelf` 只改 interpreter |
| Android 没有 `/etc/resolv.conf`，musl 回退到 `127.0.0.1:53` 无人监听 → API 恰好卡 5 秒超时 | 私有 musl loader + `/sdcard/.oc-resolv`，dns-bootstrap 实测可用上游后写入 |
| 国内拉 GitHub / npm / Alpine 慢或断 | 安装脚本三路镜像自动回退，Termux 源测速换源，npm 跟随本机 registry，Alpine 多镜像交叉校验 |
| 官方自动更新会把打过补丁的二进制换回未打补丁的，更新完就跑不起来 | 关闭官方自动更新，接管 `update`：查版 → 下载 → patchelf → 验证 → 原子换入 |
| 更新失败，留下“装好了但跑不起来”的版本 | 保留 last-good，验证失败自动回滚；也可手动 `opencode --rollback` |
| 不想 root，也不想吃 proot 的性能损耗 | 只有一种运行方式：原生直跑 |
| 手机息屏后长任务被杀 | 文末给保活设置；需要时可用 `OPENCODE_STANDALONE=1` |

## 适合谁

**适合：**

- 想在手机上用**官方** OpenCode，而不是第三方重编译版本
- 国内网络，GitHub / npm 直连不稳定
- 能接受约 530MB 磁盘占用，换取自动更新和回滚
- 已经在用 Termux，或愿意花 5 分钟装一次

**不适合：**

- 只想要最小体积（60–70MB 级）→ 用 bionic 重编译方案
- 完全不想碰终端、想要图形界面 → 用手机 GUI 客户端
- 需要完全可复现的供应链 → 本项目是脚本安装，见[安全说明](#安全说明)

## 界面语言与来源配置

安装器第一次交互运行时会先问界面语言：`[1] English` / `[2] 中文`（直接回车沿用已保存的语言或默认 English）。
选中的语言写入持久配置：

```
~/.config/opencode-termux/config     # 遵循 XDG_CONFIG_HOME；格式: lang=en 或 lang=zh-CN
```

优先级：`--lang` 参数 > 环境变量 `OPENCODE_LANG` > 配置文件 > `LC_ALL` / `LC_MESSAGES` / `LANG` > English。
非交互安装（`--yes`）不弹窗，按上述顺序解析；`--lang en|zh-CN` 会保存到配置，`OPENCODE_LANG` 只对本次生效。
wrapper 启动时同样读取该配置，并从 `~/.local/opencode/locales/` 加载对应语言包。

**语言选项对应地区群体，并同时决定下载来源 profile：**

- **English（`en`，默认）**：面向海外用户（中国大陆以外），仅使用官方源。
- **中文（`zh-CN`）**：面向国内用户，使用国内镜像 profile。

| | English（`en`，默认，海外） | 中文（`zh-CN`，国内） |
|---|---|---|
| 安装脚本 / dns53 / self-update | 仅 GitHub raw 官方源 | gh-proxy / jsDelivr / raw 多镜像交叉比对 |
| OpenCode 包 | npm 主源（仅 registry.npmjs.org）→ opencode.ai → GitHub Releases 直连 | npm 跟随本机 registry（可走 npmmirror）→ opencode.ai → gh-proxy → GitHub Releases 直连 |
| Termux 软件源 | 不切换镜像（保持当前/官方配置），交互安装跳过 `fix_mirror` | 交互确认（默认 `Y`）：自动测速并实测 `.deb` 可下载后换源；选 `n` 保持当前源 |
| Alpine 运行库 | 仅 `dl-cdn.alpinelinux.org` | 清华 / 阿里云 / 中科大 / 官方多镜像 |
| DNS 探测（dns53） | 公共 DNS `1.1.1.1` / `8.8.8.8` / `9.9.9.9` 等，探测 `example.com` / `www.wikipedia.org` | `223.5.5.5` / `119.29.29.29` 等，探测 `www.qq.com` / `www.taobao.com` |

英文 profile **不使用任何镜像**（gh-proxy / jsDelivr / npmmirror / 国内 Alpine 源都不会被访问）。

```bash
# 指定语言（同时写入持久配置）
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --lang zh-CN
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --lang en

# 只对本次生效
OPENCODE_LANG=en opencode
OPENCODE_LANG=zh-CN bash ~/.local/share/dns53/check_dns.sh
```

## 安装

### 前置要求

- Termux + aarch64 (ARM64)
- **共享存储权限（硬性要求）** —— 安装脚本会自动调 `termux-setup-storage` 请求
  （两阶段：先弹系统权限窗，再在 Termux 里确认 `y` 建 `~/storage`），请点“允许”。
  DNS 配置必须放在 `/sdcard/.oc-resolv`，**未授权会直接拒绝安装/拒绝启动**
- 不需要 root，也不需要 proot；本项目只保留这一种运行方式

> 安装时如果拒绝存储权限，安装器会直接退出；运行中如果权限被手动关闭，
> `opencode` 会提示未授权存储权限并退出，不会带着坏 DNS 硬跑。

### 一条命令

中文界面（国内镜像 profile）优先用 gh-proxy（缓存约几分钟）；拉不动时依次换 jsDelivr（约 12 小时缓存）或 GitHub 直连（实时，但国内网络不稳定）。如需英文界面/官方源 profile，见上方[界面语言与来源配置](#界面语言与来源配置)：

```bash
# 推荐: gh-proxy
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)

# 备选 1: jsDelivr CDN (约 12 小时缓存, 新提交可能延迟)
bash <(curl -fsSL https://cdn.jsdelivr.net/gh/xkxxs/opencode-termux@main/install.sh)

# 备选 2: GitHub 直连 (国内可能超时)
bash <(curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

> **安装完成后当前会话就能直接用 `opencode`**：脚本会创建 `$PREFIX/bin/opencode` 指向
> `~/.local/bin/opencode`（持久软链，重启后仍在）。若仍提示找不到命令，执行
> `exec $SHELL -l` 或新开一个会话；**仅把 Termux 切到后台再点开不算新会话**，
> 不会重读 `.bashrc`。

### 验证

```bash
opencode --version
bash ~/.local/share/dns53/check_dns.sh
```

安装器结束时也会报告 loader 和 DNS shim 的状态。

### 卸载

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --uninstall
```

## 常用命令

| 命令 | 作用 |
|---|---|
| `opencode` | 启动；默认 24 小时检查一次新版本，非最新则自动更新后启动 |
| `opencode pair` | 打印一次性配对链接，用浏览器 / App 连接本机服务；`--remote` 会经 OpenTunnel 暴露到公网（注意安全） |
| `opencode models` | 列出当前可用的模型 |
| `opencode -c` | 继续上一次会话 |
| `opencode -s <session-id>` | 继续指定会话 |
| `opencode session list` | 列出当前项目的会话 |
| `opencode run "..."` | 非交互执行一条消息后退出 |
| `opencode serve` | 启动 v2 API / Web 服务（`--service` 交给后台服务托管） |
| `opencode-shared serve --service &` | 启动跨终端共享的后台服务 |
| `opencode --standalone` | 不拉起常驻后台服务 |
| `opencode update` | 立即检查并更新到最新版 |
| `opencode update --force` | 已最新也强制重装 |
| `opencode --rollback` | 回滚到上一版（last-good；安装时选择不保留或 `OPENCODE_KEEP_LAST_GOOD=0` 时不可用） |
| `opencode self-update` | 更新安装脚本自身 |
| `bash ~/.local/share/dns53/check_dns.sh` | DNS 一键诊断 |
| `node ~/.local/share/dns53/dnsq.js api.deepseek.com` | 单点解析测试 |

## 国内网络优化（重点）

### 安装时：镜像怎么选

| 下载内容 | 策略 |
|---|---|
| 安装脚本、dns53 组件 | gh-proxy / jsDelivr / raw 三路并行拉取（gh-proxy 带时间戳绕过缓存，最慢等 25 秒）；多份副本交叉比对，版本号相同内容必须一致 |
| Termux 软件源 | 仅交互模式：探测各镜像的新鲜度与速度，并**实测源里的 `.deb` 真能下载**，按顺序尝试直到成功，然后 `pkg upgrade`；清华 Termux 源因 IPv4 全站 403 已移除 |
| OpenCode 包 | **npm 为主源**，跟随你配置的 registry（例如 npmmirror）；npm 元数据/下载/校验失败时，依次回退 **opencode.ai → gh-proxy → GitHub Releases 直连**，用 opencode.ai API 的 SHA-256 做跨源校验 |
| musl 运行库 | 多个 Alpine 镜像各取一份，至少两份内容相同才采用；各不相同就放弃 |

每一类下载都有校验，机制和边界见[架构文档](docs/zh-CN/ARCHITECTURE.md#下载与校验策略)与[安全说明](docs/zh-CN/SECURITY.md#供应链校验的边界)。

下载源可以手动固定：

| 环境变量 | 默认 | 作用 |
|---|---|---|
| `OPENCODE_DOWNLOAD_SOURCE` | `auto` | `auto` / `npm` / `opencode` / `ghproxy` / `github`；`auto` 依次尝试 npm → opencode.ai → gh-proxy（仅中文 profile）→ GitHub |
| `OPENCODE_DOWNLOAD_MAX_TIME` | `0` | 下载总时长上限（秒）；`0` = 不限，只按 1KB/s × 120s 判断卡死 |
| `OPENCODE_KEEP_LAST_GOOD` | `1` | 设为 `0` 时不再保留上一版（省 265MB 和写入开销），代价是 `--rollback` 不可用；始终优先于安装时的选择 |
| `OPENCODE_LANG` | 未设置 | `en` 或 `zh-CN`；按优先级覆盖配置/本次运行，安装器与 wrapper 都识别 |

```bash
OPENCODE_DOWNLOAD_SOURCE=opencode opencode update --force
OPENCODE_DOWNLOAD_SOURCE=github opencode update --force
```

### 运行时：DNS 探测与修复

Android 没有 `/etc/resolv.conf`，musl 程序会回退到 `127.0.0.1:53`，而普通应用又监听不了 53 端口——结果就是 DNS 查询恰好卡 5 秒后超时。本项目的处理方式只有一条：

1. `dns-bootstrap` 实测当前网络可用的公网 DNS，写入 `$PREFIX/etc/resolv.conf`；
2. 复制一份私有 musl loader，把编译死的 `/etc/resolv.conf` 原地改写成 `/sdcard/.oc-resolv`；
3. wrapper 每次启动同步 DNS 配置：若 `$PREFIX/etc/resolv.conf` 距上次写入超过 5 分钟，启动前会用 `dns-bootstrap` 重新探测一次上游 DNS。运行中的会话不会中途重测，切换网络后请重启 `opencode`。

共享存储权限是硬性前提：安装时拒绝就退出，运行时被收回则直接报错退出。

```bash
bash ~/.local/share/dns53/check_dns.sh            # 一键诊断
bash ~/.local/share/dns53/install.sh --status     # 查看 dns53 状态
```

## 磁盘占用

`~/.local/opencode` 里只保留运行需要的文件：

| 文件 | 用途 |
|---|---|
| `opencode` | 当前运行的版本（已打补丁，约 265MB） |
| `opencode.last-good` | 上一版，供回滚（默认保留） |
| `ld-musl-aarch64.so.1` | 私有 musl loader（约 707KB） |
| `locales/` | wrapper 提示用的语言包（`en.sh`、`zh-CN.sh`） |

默认总计约 530MB；更新瞬间峰值约 900MB（下载的约 130MB 包与解压出的约 265MB 新二进制，会和当前版、
上一版同时存在，更新完即删除）。不再保存未打补丁的原件：补丁只改 interpreter，重复施加是幂等的；
二进制损坏或补丁失效时直接重新下载（`opencode update --force`）。

如果不需要回滚，可以关掉上一版备份，省下约 265MB，也省掉每次更新复制 265MB 的写入。
交互安装时会问一次「是否保留版本回滚备份?」，答案写进 `~/.local/opencode/.keep-last-good`，
以后更新一直沿用，不需要改 shell rc。优先级：

1. 环境变量 `OPENCODE_KEEP_LAST_GOOD`（`0` / `false` / `no` / `off` 关闭）
2. 安装时写入的 `.keep-last-good`
3. 默认保留

也就是说，安装时选「不保留」后，`opencode update` 不再生成 `.last-good`（并清掉已有的）。之后想重新打开：

```bash
rm -f ~/.local/opencode/.keep-last-good   # 恢复默认: 保留
# 或重跑安装器时选「保留」
```

也可以临时覆盖一次：

```bash
OPENCODE_KEEP_LAST_GOOD=0 opencode update
```

关闭后 `opencode --rollback` 不可用；更新过程中的 smoke 检查仍会执行，换入失败时仍会从本次更新的临时目录把旧版本换回来——省掉的只是供手动回滚用的长期上一版副本。

## 后台保活建议

Android 可能在息屏后杀掉 Termux 进程，导致长任务中断。装完后建议做三件事（不同 ROM 的名称/路径略有差异）：

1. **开发者选项 → 停止限制子进程**：开启（有的机型叫「后台进程限制」，设为「不限制」）。
2. **关闭 Termux 的电池优化**：设置 → 应用 → Termux → 电池 → 选「不优化」。
3. **后台活动设为无限制**：应用信息 → 电池 → 「无限制」，并允许「自启动 / 后台运行」。

MIUI/HyperOS、ColorOS、OriginOS 等定制系统的入口名称不同，按上面的关键词找即可。

## 工作原理（简版）

1. 从 npm 取官方 `@opencode/cli-linux-arm64-musl`（跟随你的 registry）；失败时回退到
   opencode.ai / gh-proxy / GitHub Releases 的同一版本 tar.gz。所有源都校验，npm 用
   `dist.integrity`（SHA-512），tar.gz 用 opencode.ai API 的 SHA-256。
2. 用 `patchelf` **只改 interpreter**，指向 Alpine 的 `ld-musl-aarch64.so.1`；运行库通过 `LD_LIBRARY_PATH` 提供，不写 rpath。
3. 复制私有 loader，把 `/etc/resolv.conf` 改写成 `/sdcard/.oc-resolv`；wrapper 每次启动同步 DNS 配置。

官方脚本为什么不能直接用、下载校验怎么做、更新与回滚的完整流程，都在
[架构文档](docs/zh-CN/ARCHITECTURE.md) 里。

**安装方式**：本安装器以 npm 为主源，获取官方 `@opencode/cli-linux-arm64-musl`，跟随你配置的
registry（例如 npmmirror）；失败时自动回退到 opencode.ai / gh-proxy / GitHub Releases。
只有连接、HTTP、截断、解包或校验失败才换源；下载慢不会切来切去，连续 120 秒低于 1KB/s 才视为卡死。

**V1 用户看这里**：V2 是官方推倒重建的版本，V1 的适配已归档到
[OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux)（冻结）。

## 常见问题

| 症状 | 原因 | 解决 |
|---|---|---|
| `cannot execute: required file not found` | 二进制 interpreter 不存在 | 重跑 `bash install.sh`（自动打补丁 + 重建私有 loader） |
| `Error relocating libtermux-exec-ld-preload.so: __register_atfork` | termux-exec 的 LD_PRELOAD hook（Bionic）被 musl 加载 | wrapper 已 `unset LD_PRELOAD` |
| API 请求恰好卡 5s 超时 / `getaddrinfo ETIMEOUT` | musl 读不到 DNS 配置 | 检查 `/sdcard/.oc-resolv` 是否存在、存储权限是否给了；`bash ~/.local/share/dns53/check_dns.sh` 诊断 |
| 启动时提示 `未授权存储权限` | 共享存储权限被手动关闭，写不进 `/sdcard/.oc-resolv` | 手动执行 `termux-setup-storage` 并允许 Termux 访问存储，然后重试；运行时不弹窗 |
| `-S: error while loading shared libraries` | Termux 命令在特定 shell 的怪癖 | 用完整路径调用或重登 shell |
| glibc 版 Segfault | 用错了非 musl 构建（官方脚本在 Termux 上就会选错） | 本方案写死 musl 变体，不要直接跑官网的 install 脚本 |
| 更新后突然 `cannot execute: required file not found` | 被官方自动更新替换成了没打补丁的二进制 | wrapper 已关掉官方自动更新；出问题时重跑 `opencode update --force` |
| npm 挂了 / 包下载被截断 | 单一 npm 源不可用 | 自动回退 opencode.ai / gh-proxy / GitHub Releases；也可用 `OPENCODE_DOWNLOAD_SOURCE=github opencode update` 强制指定源 |
| 下载很慢，会不会一直换源 | 慢不等于坏 | 不会。只有连接/HTTP/截断/解包/校验失败才换；连续 120 秒低于 1KB/s 才视为卡死。总时长默认不限，可用 `OPENCODE_DOWNLOAD_MAX_TIME=秒数` 设置 |
| 安装时选错语言 / 想切换界面语言 | 语言持久化在配置文件中，并决定来源 profile | 重跑安装器在第一步选择，或执行 `bash install.sh --lang en` / `--lang zh-CN`；也可直接编辑 `~/.config/opencode-termux/config` 中的 `lang=`。临时切换用 `OPENCODE_LANG=en opencode` |
| 英文模式为什么不用国内镜像 | English profile 面向海外用户，按“仅官方源”设计 | 国内网络用户请使用中文 profile（`--lang zh-CN`），可使用 gh-proxy / jsDelivr / npmmirror / 国内 Alpine 镜像 |
| V1 的会话历史 | V2 会迁移 V1 数据 | 默认共用 `~/.local/share/opencode`，升级后历史仍在 |
| 装了以后当前会话仍提示 `opencode: command not found` | 当前 shell 还没读到新的 `.bashrc`（仅切后台不算新会话） | 正常安装已建 `$PREFIX/bin/opencode` 软链，应立即可用；否则 `exec $SHELL -l` 或新开会话，也可 `bash install.sh` 重跑补上链接 |
| 拒绝存储权限后安装失败 / `opencode` 启动失败 | 存储权限是硬性前提，`/sdcard/.oc-resolv` 读不到 | 先执行 `termux-setup-storage` 并允许权限，再重跑安装或启动 |
| 任何 `pkg install` 都报错，提到 `resolv.conf (Y/I/N/O/D/Z)` 或 `resolv-conf (--configure)` | 本项目会写 `$PREFIX/etc/resolv.conf`，而 Termux 的 `resolv-conf` 包也管这个文件。升级到带这个包的版本时 dpkg 会问“用谁的”；stdin 不是终端时直接报错，把包留在“已解包未配置” | 重跑安装脚本即可修复（开头的 `repair_dpkg` 步骤）；或手动执行 `dpkg --force-confdef --force-confold --configure -a`。手动 `pkg upgrade` 时如果看到这个提问，选 `N`（保留现有文件） |
| `pkg install` 报 `403 Forbidden` / 依赖安装失败 | 镜像索引正常，但 pool 里的 `.deb` 取不到（例如清华 Termux 源 2026-12 IPv4 全站 403，只有 IPv6 正常；apt 在 Termux 上走 IPv4） | 重跑安装器：新版本会实测 `.deb` 并在失败时换下一个源，且已移除清华 Termux 源；也可手动 `pkg change-repo` 选其他源 |
| `opencode service set hostname 0.0.0.0` 后启动卡住，报 `Managed service port 49374 on 0.0.0.0 is already in use` | 上游 bug：`0.0.0.0` 模式下 `/api/info` 枚举网卡的 `getifaddrs` 在 Termux 上报错（HTTP 500），客户端误判服务未启动并重复拉起，第二个进程绑定同端口失败 | 不要用 `0.0.0.0`，改设手机局域网 IP：`opencode service stop && opencode service set hostname <IP>`；详见[架构文档](docs/zh-CN/ARCHITECTURE.md#监听-0000-会启动失败) |
| 终端/控制台报 `无法创建终端 ENOENT ... open '.../pty/<id>/service.json'` | 内置 `opencode-pty` 把 Unix socket 硬编码在 `/tmp/opencode-pty-<uid>`，Android 的 `/tmp` 不可写 → 守护进程启动即失败，不生成 `service.json` | wrapper 已把 `OPENCODE_PTY_SOCKET_DIR` 指到 Termux 可写的 tmp；更新 wrapper 后需重启 `opencode serve`/`opencode pair` 服务进程，旧进程仍带旧环境 |
| Web 控制台点「选择其他项目 / 打开文件夹」报 `无法打开文件夹选择器 × native file dialogs are unsupported on web`（**仅 opencode v2.6.0**） | v2.6.0 把 Web 端换成 Rune WebAssembly 界面，沿用了桌面端逻辑：页面地址是 `127.0.0.1` / `localhost` 时把服务端误当成“本机”，调用浏览器不支持的本地文件夹选择器。上游已在 **v2.6.1** 修复（PR #72138，issue #72134） | 先升级：`opencode update`（或重跑安装器），确认 `opencode --version` ≥ 2.6.1；升级后重启旧服务进程（`opencode service stop` 后重开）。仍在 2.6.0 时可用非 loopback 地址临时绕过，详见[架构文档](docs/zh-CN/ARCHITECTURE.md#web-端选择项目报-native-file-dialogs-are-unsupported-on-webv260v261-已修复) |

## 文档

- [架构与实现细节](docs/zh-CN/ARCHITECTURE.md)：原理、安装流程、更新与回滚、DNS 处理、dns53、后台服务
- [安全说明](docs/zh-CN/SECURITY.md)：威胁模型、供应链校验边界、共享存储风险、自动更新风险、报告漏洞

## 开发与测试

仓库结构：`install.sh` 是安装器（其中的语言包块与 wrapper 块是生成产物）；
`wrapper/opencode.sh` 与 `wrapper/opencode-shared.sh` 是 wrapper 源文件（由 `tools/build-wrapper.sh` 嵌入 `install.sh`）；
`locales/en.sh` 与 `locales/zh-CN.sh` 是语言包源文件（由 `tools/build-locales.sh` 嵌入 `install.sh`）；
`dns53/` 是独立的 DNS 组件；`tests/` 是测试；文档英文在 `docs/en/`，中文在 `docs/zh-CN/`。

改了 `locales/*.sh` 后执行 `bash tools/build-locales.sh` 重新嵌入，改了 `wrapper/*.sh` 后执行 `bash tools/build-wrapper.sh` 重新嵌入；
CI 会用两者的 `--check` 检查同步（语言包还会查占位符一致性）。不要手改 `install.sh` 里生成的块。

```bash
bash tools/build-locales.sh --check   # 语言包同步 + 占位符一致性
bash tools/build-wrapper.sh --check   # wrapper 源文件与内嵌块同步
bash tests/lint.sh          # 语法检查 + ShellCheck (没装 shellcheck 时只查语法: pkg install shellcheck)
bash tests/unit.sh          # 单元测试: 全程在临时目录里跑, 不碰真实安装; 需要联网 (npm / Alpine 的元数据)
bash tests/integration.sh   # 集成测试: 在真机上跑完整安装器 —— 会改动这台机器上真实的安装, 只在测试机上跑
```

GitHub Actions 在每次 push 和 PR 时跑语言包检查、lint 和单元测试。集成测试需要人工在有 Termux 的设备上跑：

| 环境变量 | 作用 |
|---|---|
| `OC_TEST_STANDALONE=1` | 先把 `install.sh` 单独拷到空目录再跑（走“从镜像下载 dns53”的路径） |
| `OC_TEST_FULL=1` | 首步用交互模式（含换源 + `pkg upgrade`），默认用 `--yes` |

改了 `install.sh` 记得同步递增它开头的 `SCRIPT_VERSION` 和仓库根目录的 `VERSION`；
改了 `dns53/` 下的文件记得递增 `dns53/VERSION`。

## 安全说明

- **供应链**：下载内容有完整性校验，但挡不住“所有镜像同时返回同一份被改过的内容”或“改内容同时抬高版本号”；尚未做发布签名。
- **一行命令**：`bash <(curl …)` 在脚本到手前无从校验。介意的话先下载、确认来源可靠再运行。
- **共享存储**：`/sdcard/.oc-resolv` 可被拥有“所有文件访问权限”的应用改写；wrapper 每次启动都会覆盖，且 API 走 HTTPS。存储权限是本项目的硬性前提，介意共享存储风险的话不要使用本项目。
- **自动执行远程脚本**：`OPENCODE_AUTO_UPDATE_INSTALLER=1` 会跳过确认执行远程脚本，不建议长期开启。

完整分析见[安全说明](docs/zh-CN/SECURITY.md)。

## V1 → V2

| | V1 (已归档) | V2 (本仓库) |
|---|---|---|
| 本安装器获取方式 | GitHub Releases | npm 主源 + GitHub Releases / opencode.ai 备选 |
| 版本查询 | GitHub API | `opencode.ai/update/api/latest/cli/npm`（npm / GitHub 兜底） |
| 架构服务 | 无 | 后台服务 (`serve --service`) / `--standalone` |
| 仓库 | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | 本仓库 |

## 许可证

MIT，见 [LICENSE](LICENSE)。
