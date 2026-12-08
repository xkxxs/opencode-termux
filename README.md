# opencode-termux

**在 Android 手机上跑官方 OpenCode：一条命令，国内网络可用。**

Termux (Android ARM64) 一键安装**官方** OpenCode CLI **V2**，纯脚本方案，不发布 npm 分发包。
**无 root、无 proot**，安装时自动切换可用镜像，内置 DNS 探测与修复，更新失败自动回滚。

[![release](https://img.shields.io/github/v/release/xkxxs/opencode-termux?label=release&color=blue)](https://github.com/xkxxs/opencode-termux/releases)
[![license](https://img.shields.io/badge/license-MIT-3fb950)](LICENSE)
[![platform](https://img.shields.io/badge/platform-Termux%20aarch64-1f6feb)](#前置要求)
[![国内网络](https://img.shields.io/badge/%E5%9B%BD%E5%86%85%E7%BD%91%E7%BB%9C-%E9%95%9C%E5%83%8F%E8%87%AA%E5%8A%A8%E5%88%87%E6%8D%A2%20%2B%20DNS%20%E4%BF%AE%E5%A4%8D-8957e5)](#国内网络优化重点)

> **国内优化**：Termux 软件源自动测速换源 · npm registry 跟随本机配置 · OpenCode 包 npm → GitHub Releases 多源回退 ·
> 安装脚本与依赖多镜像自动回退 · dns53 解决 Android 上 musl 程序的 DNS 超时 · 可选 AAAA 屏蔽

## 30 秒安装

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh)
```

装完当前会话就能直接用：

```bash
opencode
```

要求：**Termux + aarch64 (ARM64)**，不需要 root，也不需要 proot。
首次安装约占 800MB 磁盘（保留当前版、上一版和原件），详见[磁盘占用](#磁盘占用)。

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
| Android 没有 `/etc/resolv.conf`，musl 回退到 `127.0.0.1:53` 无人监听 → API 恰好卡 5 秒超时 | 私有 musl loader + `/sdcard/.oc-resolv`，dns53 探测可用上游并支持 AAAA 屏蔽 |
| 国内拉 GitHub / npm / Alpine 慢或断 | 安装脚本三路镜像自动回退，Termux 源测速换源，npm 跟随本机 registry，Alpine 多镜像交叉校验 |
| 官方自动更新会把打过补丁的二进制换回未打补丁的，更新完就跑不起来 | 关闭官方自动更新，接管 `update`：查版 → 下载 → patchelf → 验证 → 原子换入 |
| 更新失败，留下“装好了但跑不起来”的版本 | 保留 last-good，验证失败自动回滚；也可手动 `opencode --rollback` |
| 不想 root，也不想吃 proot 的性能损耗 | 默认原生直跑；proot 仅作 DNS 兜底 |
| 手机息屏后长任务被杀 | 文末给保活设置；proot 模式自动附加 `--standalone`，避免退出卡死 |

## 适合谁

**适合：**

- 想在手机上用**官方** OpenCode，而不是第三方重编译版本
- 国内网络，GitHub / npm 直连不稳定
- 能接受约 800MB 磁盘占用，换取自动更新和回滚
- 已经在用 Termux，或愿意花 5 分钟装一次

**不适合：**

- 只想要最小体积（60–70MB 级）→ 用 bionic 重编译方案
- 完全不想碰终端、想要图形界面 → 用手机 GUI 客户端
- 需要完全可复现的供应链 → 本项目是脚本安装，见[安全说明](#安全说明)

## 安装

### 前置要求

- Termux + aarch64 (ARM64)
- **共享存储权限** —— 安装脚本会自动调 `termux-setup-storage` 请求
  （两阶段：先弹系统权限窗，再在 Termux 里确认 `y` 建 `~/storage`），请点“允许”。
  DNS 配置要放在 `/sdcard/.oc-resolv`，没有权限会**联网超时**
- 不需要 root，也不需要 proot（proot 仅作极端情况兜底）

> 拿不到存储权限也能装：wrapper 会自动降级到 proot 模式，不依赖 `/sdcard`，
> 只是启动慢一点。详见[架构文档](docs/ARCHITECTURE.md#存储权限不可用时dns-自动降级)。

### 一条命令

优先用 gh-proxy（缓存约几分钟）；拉不动时依次换 jsDelivr（约 12 小时缓存）或 GitHub 直连（实时，但国内网络不稳定）：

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
cat ~/.local/opencode/.mode       # native / proot-bind
cat ~/.local/opencode/.dns-mode   # sdcard / proot
bash ~/.local/share/dns53/check_dns.sh
```

安装器结束时也会报告运行模式、DNS 模式、loader 和 DNS shim。

### 卸载

```bash
bash <(curl -fsSL https://gh-proxy.com/https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh) --uninstall
```

## 常用命令

| 命令 | 作用 |
|---|---|
| `opencode` | 启动；默认 24 小时检查一次新版本，非最新则自动更新后启动 |
| `opencode update` | 立即检查并更新到最新版 |
| `opencode update --force` | 已最新也强制重装 |
| `opencode --rollback` | 回滚到上一版（last-good） |
| `opencode self-update` | 更新安装脚本自身 |
| `opencode -c` | 继续上一次会话 |
| `opencode -s <session-id>` | 继续指定会话 |
| `opencode --standalone` | 不拉起常驻后台服务 |
| `opencode-shared serve --service &` | 启动跨终端共享的后台服务 |
| `bash ~/.local/share/dns53/check_dns.sh` | DNS 一键诊断 |
| `node ~/.local/share/dns53/dnsq.js api.deepseek.com` | 单点解析测试 |
| `bash ~/.local/share/dns53/dns53-aaaa off` | 关闭 AAAA 解析（国内 IPv6 不稳时有用） |

## 国内网络优化（重点）

### 安装时：镜像怎么选

| 下载内容 | 策略 |
|---|---|
| 安装脚本、dns53 组件 | gh-proxy → jsDelivr → raw 依次尝试；多份副本交叉比对，版本号相同内容必须一致 |
| Termux 软件源 | 仅交互模式：探测各镜像的新鲜度与速度，选一个写入 `sources.list`，然后 `pkg upgrade` |
| OpenCode 包 | **npm 为主源**，跟随你配置的 registry（例如 npmmirror）；npm 元数据/下载/校验失败时，依次回退 **opencode.ai → gh-proxy → GitHub Releases 直连**，用 opencode.ai API 的 SHA-256 做跨源校验 |
| musl 运行库 | 多个 Alpine 镜像各取一份，至少两份内容相同才采用；各不相同就放弃 |

每一类下载都有校验，机制和边界见[架构文档](docs/ARCHITECTURE.md#下载与校验策略)与[安全说明](docs/SECURITY.md#供应链校验的边界)。

下载源可以手动固定：

| 环境变量 | 默认 | 作用 |
|---|---|---|
| `OPENCODE_DOWNLOAD_SOURCE` | `auto` | `auto` / `npm` / `opencode` / `ghproxy` / `github`；`auto` 依次尝试 npm → opencode.ai → gh-proxy → GitHub |
| `OPENCODE_DOWNLOAD_MAX_TIME` | `0` | 下载总时长上限（秒）；`0` = 不限，只按 1KB/s × 120s 判断卡死 |

```bash
OPENCODE_DOWNLOAD_SOURCE=opencode opencode update --force
OPENCODE_DOWNLOAD_SOURCE=github opencode update --force
```

### 运行时：DNS 探测与修复

Android 没有 `/etc/resolv.conf`，musl 程序会回退到 `127.0.0.1:53`，而普通应用又监听不了 53 端口——结果就是 DNS 查询恰好卡 5 秒后超时。本项目的处理方式：

1. **有存储权限（默认）**：复制一份私有 musl loader，把编译死的 `/etc/resolv.conf` 原地改写成 `/sdcard/.oc-resolv`；wrapper 每次启动把真实 DNS 配置同步进去。
2. **有 root（可选）**：dns53 监听 `127.0.0.1:53`，带多上游故障转移和 AAAA 开关；心跳过期会自动回退到 bootstrap 探测出的可用上游。
3. **没有存储权限**：自动切到 proot 模式，把 `$PREFIX/etc/resolv.conf` 绑到 `/etc/resolv.conf`，不依赖 `/sdcard`。

```bash
bash ~/.local/share/dns53/check_dns.sh            # 一键诊断
bash ~/.local/share/dns53/install.sh --status     # 查看 dns53 状态
bash ~/.local/share/dns53/dns53-aaaa status       # 查看 AAAA 开关
OPENCODE_DNS_MODE=proot opencode                  # 强制走 proot 模式
```

## 磁盘占用

`~/.local/opencode` 里的二进制每份约 265MB，保留当前版、上一版和原件：

| 文件 | 用途 |
|---|---|
| `opencode` | 当前运行的版本（已打补丁） |
| `opencode.last-good` | 上一版，供回滚 |
| `opencode.orig` | 未打补丁的原件：重新打补丁的源文件；proot DNS 模式下实际运行它 |

所以有存储权限的设备（sdcard 模式）占约 3×265MB ≈ 800MB，没有存储权限的设备（proot DNS 模式）多一份 ≈ 1.06GB。权限恢复后再次更新时，多余的 `opencode.orig.last-good` 会被自动清掉。

## 配置模型（DeepSeek 等）

OpenCode 支持 Anthropic 兼容端点：

```bash
export ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic
export ANTHROPIC_AUTH_TOKEN=sk-你的APIKey
export ANTHROPIC_MODEL=deepseek-v4-flash
# 持久化: 追加到 ~/.bashrc
```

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

官方脚本为什么不能直接用、为什么不用 proot、下载校验怎么做、更新与回滚的完整流程，都在
[架构文档](docs/ARCHITECTURE.md) 里。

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
| 启动时提示 `需要存储权限` 或弹权限窗 | 共享存储权限未授予，写不进 `/sdcard/.oc-resolv` | 允许 Termux 的存储权限，或手动 `termux-setup-storage`；`~/.local/opencode/.storage-denied` 会缓存 5 分钟避免反复弹窗 |
| `-S: error while loading shared libraries` | Termux 命令在特定 shell 的怪癖 | 用完整路径调用或重登 shell |
| glibc 版 Segfault | 用错了非 musl 构建（官方脚本在 Termux 上就会选错） | 本方案写死 musl 变体，不要直接跑官网的 install 脚本 |
| 更新后突然 `cannot execute: required file not found` | 被官方自动更新替换成了没打补丁的二进制 | wrapper 已关掉官方自动更新；出问题时重跑 `opencode update --force` |
| `opencode` 启动后一直用 proot / 很慢 | 落到了 proot-bind 兜底模式 | `cat ~/.local/opencode/.mode`；重跑 `opencode update --force` 或 `bash install.sh` 回到 native |
| npm 挂了 / 包下载被截断 | 单一 npm 源不可用 | 自动回退 opencode.ai / gh-proxy / GitHub Releases；也可用 `OPENCODE_DOWNLOAD_SOURCE=github opencode update` 强制指定源 |
| 下载很慢，会不会一直换源 | 慢不等于坏 | 不会。只有连接/HTTP/截断/解包/校验失败才换；连续 120 秒低于 1KB/s 才视为卡死。总时长默认不限，可用 `OPENCODE_DOWNLOAD_MAX_TIME=秒数` 设置 |
| V1 的会话历史 | V2 会迁移 V1 数据 | 默认共用 `~/.local/share/opencode`，升级后历史仍在 |
| 装了以后当前会话仍提示 `opencode: command not found` | 当前 shell 还没读到新的 `.bashrc`（仅切后台不算新会话） | 正常安装已建 `$PREFIX/bin/opencode` 软链，应立即可用；否则 `exec $SHELL -l` 或新开会话，也可 `bash install.sh` 重跑补上链接 |
| 拒绝存储权限后 `opencode` 联网超时 | 旧版只警告，生成的 `/sdcard/.oc-resolv` 读不到 | 新版会自动切 proot 模式；查看 `cat ~/.local/opencode/.dns-mode`，或 `OPENCODE_DNS_MODE=proot opencode`；授权后自动切回 |
| 任何 `pkg install` 都报错，提到 `resolv.conf (Y/I/N/O/D/Z)` 或 `resolv-conf (--configure)` | 本项目会写 `$PREFIX/etc/resolv.conf`，而 Termux 的 `resolv-conf` 包也管这个文件。升级到带这个包的版本时 dpkg 会问“用谁的”；stdin 不是终端时直接报错，把包留在“已解包未配置” | 重跑安装脚本即可修复（开头的 `repair_dpkg` 步骤）；或手动执行 `dpkg --force-confdef --force-confold --configure -a`。手动 `pkg upgrade` 时如果看到这个提问，选 `N`（保留现有文件） |
| `opencode service set hostname 0.0.0.0` 后启动卡住，报 `Managed service port 49374 on 0.0.0.0 is already in use` | 上游 bug：`0.0.0.0` 模式下 `/api/info` 枚举网卡的 `getifaddrs` 在 Termux 上报错（HTTP 500），客户端误判服务未启动并重复拉起，第二个进程绑定同端口失败 | 不要用 `0.0.0.0`，改设手机局域网 IP：`opencode service stop && opencode service set hostname <IP>`；详见[架构文档](docs/ARCHITECTURE.md#0000-监听失败上游-bug) |

## 文档

- [架构与实现细节](docs/ARCHITECTURE.md)：原理、为什么不用 proot、安装流程、更新与回滚、DNS 降级、dns53、root 判定、后台服务
- [安全说明](docs/SECURITY.md)：威胁模型、供应链校验边界、共享存储风险、自动更新风险、报告漏洞

## 开发与测试

仓库结构：`install.sh` 是安装器，里面内嵌了生成的 wrapper（`opencode` 命令）和 `opencode-shared`；
`dns53/` 是独立的 DNS 组件；`tests/` 是测试。

```bash
bash tests/lint.sh          # 语法检查 + ShellCheck (没装 shellcheck 时只查语法: pkg install shellcheck)
bash tests/unit.sh          # 单元测试: 全程在临时目录里跑, 不碰真实安装; 需要联网 (npm / Alpine 的元数据)
bash tests/integration.sh   # 集成测试: 在真机上跑完整安装器 —— 会改动这台机器上真实的安装, 只在测试机上跑
```

GitHub Actions 在每次 push 和 PR 时跑前两个。集成测试需要人工在有 Termux 的设备上跑：

| 环境变量 | 作用 |
|---|---|
| `OC_TEST_STANDALONE=1` | 先把 `install.sh` 单独拷到空目录再跑（走“从镜像下载 dns53”的路径） |
| `OC_TEST_FULL=1` | 首步用交互模式（含换源 + `pkg upgrade`），默认用 `--yes` |

装了 proot 的机器会多测两条 proot 路径（DNS 降级模式、proot-bind 运行模式）。

改了 `install.sh` 记得同步递增它开头的 `SCRIPT_VERSION` 和仓库根目录的 `VERSION`；
改了 `dns53/` 下的文件记得递增 `dns53/VERSION`。

## 安全说明

- **供应链**：下载内容有完整性校验，但挡不住“所有镜像同时返回同一份被改过的内容”或“改内容同时抬高版本号”；尚未做发布签名。
- **一行命令**：`bash <(curl …)` 在脚本到手前无从校验。介意的话先下载、确认来源可靠再运行。
- **共享存储**：`/sdcard/.oc-resolv` 可被拥有“所有文件访问权限”的应用改写；wrapper 每次启动都会覆盖，且 API 走 HTTPS。介意就不要授予存储权限，走 proot 模式。
- **自动执行远程脚本**：`OPENCODE_AUTO_UPDATE_INSTALLER=1` 会跳过确认执行远程脚本，不建议长期开启。

完整分析见[安全说明](docs/SECURITY.md)。

## V1 → V2

| | V1 (已归档) | V2 (本仓库) |
|---|---|---|
| 本安装器获取方式 | GitHub Releases | npm 主源 + GitHub Releases / opencode.ai 备选 |
| 版本查询 | GitHub API | `opencode.ai/update/api/latest/cli/npm`（npm / GitHub 兜底） |
| 架构服务 | 无 | 后台服务 (`serve --service`) / `--standalone` |
| 仓库 | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | 本仓库 |

## 许可证

MIT，见 [LICENSE](LICENSE)。
