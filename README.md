# opencode-termux

在 Termux (Android ARM64) 上一键安装**官方** OpenCode CLI **V2**,纯脚本方案,不发布 npm 分发包。

> 官方 `@opencode/cli-linux-arm64-musl` 包 + `patchelf` **只改 interpreter**,
> 运行库取自 Alpine Linux (ld-musl + libstdc++ + libgcc),**原生直跑, 不需要 proot**。

**无 root / 无 proot**:DNS 通过一份“私有 musl loader 副本 + `/sdcard/.oc-resolv`”
解决,安装时会请求共享存储权限。详见下文[为什么不用 proot](#为什么不用-proot)。

**V1 用户看这里**:V2 是官方推倒重建的版本,分发方式从 GitHub Releases 改成了
**npm** (下载页只列了 x64,但 npm 上有 `linux-arm64-musl`)。
V1 的适配已归档到 [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) (冻结)。

## 原理

| 组件 | 来源 | 说明 |
|---|---|---|
| `opencode` 二进制 | npm `@opencode/cli-linux-arm64-musl` | 动态链接 musl (非静态),不能直接跑 |
| `ld-musl-aarch64.so.1` | Alpine musl 包 | 装到 `$PREFIX/lib`,patchelf 设为 interpreter |
| `ld-musl-aarch64.so.1` 私有副本 | 上面的 loader 复制到 `~/.local/opencode/` | 只把编译死的 `"/etc/resolv.conf"` 原地改写成 `/sdcard/.oc-resolv` (系统 loader 不动) |
| `libstdc++.so.6` + `libgcc_s.so.1` | Alpine latest-stable 包 | 由 wrapper 用 `LD_LIBRARY_PATH=$PREFIX/lib/musl` 提供,**不写 rpath** |
| DNS | `dns53/` 独立组件 + `/sdcard/.oc-resolv` | Android 无 `/etc/resolv.conf`,musl 回退 `127.0.0.1:53` 无人监听 → 超时;见下节 |

**下载走 npm**:先用 `npm view ... dist.tarball` 解析真实 URL (**跟随你配置的 registry**,
比如配了 npmmirror 就直接走它),再 `curl --progress-bar` 下载;失败自动换另一个镜像。

注意:**别直接用官方的 `curl -fsSL https://opencode.ai/v2/install | bash`** ——
它判定 musl 靠 `/etc/alpine-release` 或 `ldd --version | grep musl`,
Termux 两个都不满足,会给你装** glibc 版 **,直接跑不起来。本脚本写死 musl 变体。

## 为什么不用 proot

以前无 root 只能靠 proot 把运行库和 `resolv.conf` 绑到标准路径,代价是:

- 每次启动多一层 ptrace 拦截(慢);
- 后台服务在 proot 下退出时会卡住(只能退回 `--standalone`);
- 部分机型的 seccomp 会拦 `epoll_pwait2`,还要额外伪装内核版本。

现在两步就够了:

1. **不打 rpath。** `patchelf --set-rpath` 配 musl 在 Android 上会让这个 265MB 的
   Bun 二进制一跑就 SIGSEGV(exit 139)。运行库改用 `LD_LIBRARY_PATH` 提供。
2. **私有 loader + 短路径。** musl 把 `/etc/resolv.conf` 编译死在 loader 里,而
   Android 的 `/etc` 是只读的 `/system/etc`。无 root 又不能监听 53 端口。
   于是复制一份 loader,把字符串原地改成 `/sdcard/.oc-resolv`——字符串后面只有
   6 个 NUL 填充字节,最长 22 字符,app 私有目录的路径都更长,**只有 `/sdcard` 够短**。
   wrapper 每次启动把真实 DNS 配置同步到这个文件。

所以需要**共享存储权限**(安装脚本会自动请求)。proot 代码只作为极端情况的兜底保留,
正常路径完全不会用到。

> ⚠️ **这个设计的代价**:`/sdcard/.oc-resolv` 在共享存储上,任何拿到了"所有文件访问权限"的
> 应用都能改写它,从而把 opencode 的域名解析引到别处。只是普通"照片/媒体"权限的应用碰不到它。
> wrapper 每次启动都会用 `$PREFIX/etc/resolv.conf` 覆盖一遍,所以被改写只会影响那一次启动;
> 而 opencode 与各家 API 之间走的是 HTTPS,被引到假服务器也会因证书不符而失败。
> 有 root 的设备走 dns53 (127.0.0.1:53),不经过这个文件。介意的话可以不授予存储权限,
> 让它走 proot 模式(慢一些,但不依赖 `/sdcard`)。

## 下载校验

安装过程会从 npm、Alpine 镜像和 GitHub 镜像站下载东西,任何一环都可能被截断或改动,所以每一类都有校验:

| 下载内容 | 怎么校验 |
|---|---|
| OpenCode 包 (npm tarball) | 对照 registry 元数据里的 `dist.integrity` 算 SHA-512,不符就换源;**取不到校验值就不下载** |
| musl 运行库 (Alpine `.apk`) | 多个 Alpine 镜像各取一份,至少两份内容相同才采用;各不相同就放弃 |
| 安装脚本、dns53 组件 (gh-proxy / jsDelivr / raw) | 各镜像的副本放在一起比对:版本号相同的副本内容必须一致,否则拒绝执行;版本号不同 (jsDelivr 缓存滞后) 则取版本最高的那份 |

只有一份副本可比对时 (其余镜像不可达或缓存滞后) 会提示"未能交叉比对",照常继续。

**局限**:这些校验能挡住下载损坏、缓存出错,以及单个镜像被篡改;挡不住所有镜像同时返回同一份被改过的内容,也挡不住"改内容的同时把版本号抬高"的镜像。要防后者需要给发布文件签名,本项目暂未做。

一行安装命令 `bash <(curl …)` 本身没有校验 (脚本还没到手,无从校验)。介意的话可以先下载、确认来源可靠再运行。

## 前置要求

- Termux + aarch64 (ARM64)
- **共享存储权限** —— 安装脚本会自动调 `termux-setup-storage` 请求
  (两阶段:先弹系统权限窗,再在 Termux 里确认 `y` 建 `~/storage`),请点“允许”。
  DNS 配置要放在 `/sdcard/.oc-resolv`,没有权限会**联网超时**
- 不需要 root,也不需要 proot(proot 仅作极端情况兜底)

## 一行命令安装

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

## 后台保活建议

Android 可能在息屏后杀掉 Termux 进程，导致长任务中断。装完后建议做三件事（不同 ROM 的名称/路径略有差异）：

1. **开发者选项 → 停止限制子进程**：开启（有的机型叫「后台进程限制」，设为「不限制」）。
2. **关闭 Termux 的电池优化**：设置 → 应用 → Termux → 电池 → 选「不优化」。
3. **后台活动设为无限制**：应用信息 → 电池 → 「无限制」，并允许「自启动 / 后台运行」。

MIUI/HyperOS、ColorOS、OriginOS 等定制系统的入口名称不同，按上面的关键词找即可。

## 脚本做了什么

| 步骤 | 说明 |
|---|---|
| 环境检查 | 仅支持 Termux + aarch64 |
| 修复 dpkg | 把之前卡在“已解包未配置”的软件包补配置完(见下方 [pkg 卡在 resolv.conf](#常见问题));没有则什么都不做 |
| 存储权限 | `termux-setup-storage` 两阶段请求(已在则跳过),DNS 配置需要 `/sdcard` 可写 |
| 换源与升级 | 仅交互模式:探测各 Termux 镜像的新鲜度与速度,选一个写入 `sources.list`;然后 `pkg upgrade` 升级全部软件包(都带上“保留现有配置文件”的 dpkg 选项,不会停下来提问) |
| 依赖安装 | `pkg install patchelf nodejs-lts curl`(不需要 sudo,也不需要 proot) |
| musl 运行库 | 从 Alpine 获取 ld-musl + libstdc++ + libgcc (已存在则跳过) |
| 私有 loader | 复制 `ld-musl-aarch64.so.1` 到 `~/.local/opencode/`,把 `/etc/resolv.conf` 改写成 `/sdcard/.oc-resolv` |
| DNS 修复 | 安装独立的 `dns53` 组件到 `~/.local/share/dns53`;wrapper 启动时同步 `/sdcard/.oc-resolv`;没有存储权限时自动降级到 proot 模式(不依赖 `/sdcard`) |
| 安装 OpenCode | opencode.ai API 查最新版 (npm view 兜底) → 下载 tarball → **只打 interpreter** → 原生直跑验证 → 换入 |
| 生成 wrapper | `~/.local/bin/opencode`: 原生直跑、自动查版更新(默认 24 小时节流)、`opencode update`、`--rollback`、`self-update`、`opencode-shared`、关掉官方自动更新、修复 `~/.opencode/bin` PATH 陷阱 |
| 写入 PATH | `~/.local/bin` 幂等写入 `~/.bashrc`;默认 shell 是 zsh(或已安装 zsh / 已有 `~/.zshrc`)时同时写入 `~/.zshrc`;并创建持久软链 `$PREFIX/bin/opencode → ~/.local/bin/opencode`, 当前会话立即可用(同名文件会先备份) |
| 验证 | `opencode --version`,并报告运行模式 / DNS 模式 / loader / DNS shim |

## 使用

```bash
opencode                     # 启动: 检查最新版(默认 24 小时一次), 非最新自动更新再启动
opencode update              # 立即检查并更新到最新版
opencode update --force      # 已最新也强制重装
opencode --rollback          # 回滚到上一版 (last-good)
opencode self-update         # 更新安装脚本自身 (发现新版时启动会提示)
opencode-shared serve --service &   # 共享服务模式: 起常驻服务
bash ~/.local/share/dns53/check_dns.sh       # DNS 一键诊断
node ~/.local/share/dns53/dnsq.js api.deepseek.com   # 单点解析测试
bash <(curl -fsSL …/install.sh) --uninstall  # 卸载
```

启动检查的时间戳写在 `~/.local/opencode/.last-update-check`（epoch 秒，**持久化在磁盘上**），
默认 **24 小时**内只查一次。这不是进程内计时器：关掉 Termux、重启手机都不会重置，
只有到期（或你手动 `opencode update`）才会再查。检查成功才记满 24 小时；失败（断网等）
只等 1 小时再试，既不会每次启动都卡，也不会因为一次离线就白等一整天。
想立即检查用 `OPENCODE_UPDATE_CHECK_INTERVAL=0 opencode`（或直接 `opencode update`），
完全关闭用 `OPENCODE_NO_AUTO_UPDATE=1 opencode`。

每次更新前会把当前版本保留为 `opencode.last-good`（连同 `.version.last-good` /
`.mode.last-good`）；换入后自动跑 `--version` 和 `run --help` 两道离线检查，
任一失败就回滚，不会留下“装好了但跑不起来”的版本。手动回滚：`opencode --rollback`。
同一时间只保留 **一份** 上一版（N-1），每次更新覆盖，不会越攒越多。

`~/.local/opencode` 里的二进制每份约 265MB，目前保留这些：

| 文件 | 用途 | 什么时候留 |
|---|---|---|
| `opencode` | 当前运行的版本（已打补丁） | 总是 |
| `opencode.last-good` | 上一版，供回滚 | 总是 |
| `opencode.orig` | 未打补丁的原件：重新打补丁的源文件；proot DNS 模式下实际运行它 | 总是 |
| `opencode.orig.last-good` | 上一版的原件，只在 proot DNS 模式回滚时用来还原 `opencode.orig` | **仅 proot DNS 模式** |

所以有存储权限的设备（sdcard 模式）占约 3×265MB ≈ 800MB，没有存储权限的设备（proot DNS 模式）
多一份 ≈ 1.06GB。权限恢复后再次更新时，多余的 `opencode.orig.last-good` 会被自动清掉。

### 存储权限不可用时（DNS 自动降级）

默认方案是用私有 musl loader 直接读 `/sdcard/.oc-resolv`，这需要 Termux 的存储权限。
拿不到时（用户拒绝、设备限制、或权限后来被收回），wrapper 会**自动**切到 proot 模式：

- 用未打补丁的 `~/.local/opencode/opencode.orig`
- 由 `proot` 把 `$PREFIX/etc/resolv.conf` 绑到 `/etc/resolv.conf`
- 全程不依赖 `/sdcard`

细节：

- 每次启动只做一次本地写探测，**不联网、不弹窗**；模式记在 `~/.local/opencode/.dns-mode`
- 切换时提示一次，之后不刷屏
- 之后授予存储权限（`termux-setup-storage`），下次启动会**自动切回** sdcard 模式，不需要重装
- proot 模式默认附加 `--standalone`（该模式下后台服务的客户端退出会卡住）
- 强制指定：`OPENCODE_DNS_MODE=sdcard|proot|auto`（默认 `auto`）

安装时如果存储权限被拒绝，安装器会自动 `pkg install proot` 并把 DNS 模式设为 `proot`，
不会再出现“显示安装成功、实际 DNS 不通”的假成功。

### 安装脚本自身的更新

仓库根目录有 `VERSION`，安装时会写到 `~/.local/opencode/.installer-version`。
启动检查复用同一个 24 小时节流，顺带拉一次这个十几字节的文件；发现新版本只打印一行提示：

```
⚠ 安装脚本有更新 (2026.10.20.1 → 2026.10.26.1)
  更新: opencode self-update  (本次仍用当前版本启动)
```

`opencode self-update` 会从 gh-proxy → jsDelivr → raw 各取一份安装脚本,交叉比对 (见[下载校验](#下载校验)) 后以 `--yes`
非交互方式运行（跳过 `pkg upgrade`、镜像切换和存储权限弹窗），装完重新启动生效。

默认**不会**自动执行远程脚本。确实想全自动，可设置：

```bash
OPENCODE_AUTO_UPDATE_INSTALLER=1 opencode
```

自动模式的输出写到 `~/.local/opencode/self-update.log`，失败不会阻塞本次启动。
注意这等于允许无需确认执行远程脚本，仓库或镜像被篡改时风险较高，建议保持默认。

> ⚠️ 用 `opencode update` (或 `upgrade`),**不要**让官方自己更新:
> 官方更新只替换文件、不重跑 patchelf,更新完 interpreter 变回 `/lib/ld-musl-aarch64.so.1` 就跑不起来了。
> 本 wrapper 已 `export OPENCODE_DISABLE_AUTOUPDATE=1` 关掉官方的自动更新,
> 并接管了 `update` / `upgrade` 两个子命令,内置完整流程 (查版 → 下载 → patchelf → 验证 → 原子换入)。

## dns53 独立组件

DNS 兜底不再写进任何 agent 目录(旧版放在 `~/.local/bin` / `~/.codex`),而是作为独立组件
安装在 `~/.local/share/dns53`,codex、opencode 等所有 musl 程序共用同一份。仓库里的
`dns53/` 是该组件的源码与安装器,主 `install.sh` 只负责获取并调用它。

```
~/.local/share/dns53/
├── dns53.js            # 有 root: 本地 53 端口转发器
├── dns-bootstrap.js    # 无 root: 实测校验后写 resolv.conf
├── dnsq.js             # 单点解析测试
├── check_dns.sh        # 一键诊断
├── dns53-aaaa          # AAAA 屏蔽开关: on|off|status
├── install.sh          # 安装/升级器
├── root.sh             # root 后端探测 (sudo / su)
├── VERSION             # 组件版本
└── logs/               # dns53.log / dns-bootstrap.log
```

- 删除 `~/.codex`、`~/.config/opencode` 等 agent 目录**不会**影响 DNS。
- 安装/升级: `bash ~/.local/share/dns53/install.sh`
- 查看状态: `bash ~/.local/share/dns53/install.sh --status`
- 卸载(只删组件,不动 agent 目录): `bash ~/.local/share/dns53/install.sh --uninstall`
- AAAA 开关: `bash ~/.local/share/dns53/dns53-aaaa off`
- 版本保护: 安装器默认拒绝用旧版本覆盖新版本,`--force` 可强制。

### root 判定

dns53 需要 root 才能监听 `127.0.0.1:53`。Android 上**有 root 不等于装了 Termux 的 `sudo` 包**
(Magisk / KernelSU 只提供 `su`),所以判定按能力顺序进行,并缓存结果:

| 顺序 | 条件 | 执行方式 |
|---|---|---|
| 1 | `id -u` 为 0 | 直接执行 |
| 2 | `sudo -n true` 成功 | `sudo -n`(不弹窗) |
| 3 | `su -c 'id -u'` 返回 0 | `su -c` |
| 4 | 都不满足 | 无 root → `dns-bootstrap` |

探测结果缓存在 `~/.local/share/dns53/.root_mode`(`direct|sudo|su|none`),避免每次开 shell
都去探测 `su` 触发授权弹窗。root 状态变化后,重跑 `bash ~/.local/share/dns53/install.sh --status`
会重新探测并更新缓存。

> `su -c` 首次会弹 Magisk/KernelSU 授权框,授权一次(建议选"永久")后不再弹。
> 不想看到弹窗也可以 `pkg install sudo`,走第 2 条。

root 模式下 dns53 每 20 秒写一次心跳 `~/.local/share/dns53/.alive`,wrapper 启动时:

- 心跳新鲜(90s 内) → 把 musl 实际读取的 `/sdcard/.oc-resolv` 写成 `nameserver 127.0.0.1`,
  所有请求走 dns53(带多上游故障转移与 AAAA 屏蔽)
- 心跳缺失/过期(dns53 没起来、被杀、53 端口被占) → 自动回退到 `dns-bootstrap`
  实测出的可用上游 DNS,不会因为「有 root 但 dns53 挂了」导致整个 DNS 失效

`.bashrc` / `.zshrc` 钩子(zsh 用户)也用同一个心跳判断,不再每次开 shell 都 `su pgrep`。

## 历史会话在哪

从 V1 升上来后可能以为"历史没了"——**数据没丢,是 V2 的首屏不显示历史列表**
(V1 首屏会列出上次的 Session / Continue, V2 首屏只有 logo + 输入框)。

会话都存在 `~/.local/share/opencode/opencode.db` (V2 迁移 V1 数据时就地保留):

```bash
opencode -c                 # 继续上一次会话 (最常用)
opencode -s <session-id>    # 继续指定会话
opencode api session.list   # 列出所有会话 id
opencode --continue         # 同 -c
```

升级前想保险可以备份: `cp ~/.local/share/opencode/opencode.db ~/opencode.db.bak`
(我这边的库有 1.4GB, 注意磁盘)。

## 后台服务

V2 默认会拉起一个**后台服务** (`opencode serve --service`,监听 127.0.0.1 随机端口),
跨多次调用复用,会话/项目状态都在它上面。实测**在 Termux 上能正常起来**(不像 codex 的
app-server daemon 那样卡死),TUI 也正常。

不想要常驻进程的话可以加 `--standalone` (走进程内私有服务,用完就退):

```bash
opencode --standalone        # 或 OPENCODE_STANDALONE=1 由 wrapper 自动附加
```

### proot-bind 兜底模式下默认走 standalone

正常安装都是 `native` 模式(`cat ~/.local/opencode/.mode`),只有原生直跑验证失败时
才会退到 **proot-bind**。该模式下 wrapper 会**自动附加 `--standalone`**,原因:

该模式下后台服务虽然能起来、也能正常返回结果,但**客户端干完活不退出** ——
表现为 TUI 里 `/exit` 或 Ctrl+C 之后一直停在 "Starting background server…",
只能杀进程。实测对比 (真 pty,发 Ctrl+C 计时):

| 模式 | Ctrl+C 之后 |
|---|---|
| `--standalone` | **0.6 秒干净退出** |
| 后台服务 | 29 秒仍未退出,只能强杀 |

代价:每次启动重新起一次进程内服务,不能跨终端共享同一个会话实例。
想强行用后台服务:`OPENCODE_STANDALONE=0 opencode`。

> `native` 模式 (patchelf 正常时) 仍用官方默认的后台服务。若你遇到同样的
> 退出卡住,加 `OPENCODE_STANDALONE=1` 即可。

### 共享服务

想跨终端复用同一个后台服务时,用 `opencode-shared`(等价于 `OPENCODE_STANDALONE=0`):

```bash
opencode-shared serve --service &    # 启动常驻服务
opencode-shared run "..."            # 走共享服务
opencode-shared                      # TUI 也连这个服务
```

它只是 wrapper 的一个入口,**不会自动启动**服务;服务没起来时行为和普通 `opencode` 一样。
Termux 进程被系统杀掉后服务也会退出,重开需要再启动一次。

## 配置模型 (DeepSeek 等)

OpenCode 支持 Anthropic 兼容端点:

```bash
export ANTHROPIC_BASE_URL=https://api.deepseek.com/anthropic
export ANTHROPIC_AUTH_TOKEN=sk-你的APIKey
export ANTHROPIC_MODEL=deepseek-v4-flash
# 持久化: 追加到 ~/.bashrc
```

## 常见问题

| 症状 | 原因 | 解决 |
|---|---|---|
| `cannot execute: required file not found` | 二进制 interpreter 不存在 | 重跑 `bash install.sh` (自动打补丁 + 重建私有 loader) |
| `Error relocating libtermux-exec-ld-preload.so: __register_atfork` | termux-exec 的 LD_PRELOAD hook (Bionic) 被 musl 加载 | wrapper 已 `unset LD_PRELOAD` |
| API 请求恰好卡 5s 超时 / `getaddrinfo ETIMEOUT` | musl 读不到 DNS 配置 | 检查 `/sdcard/.oc-resolv` 是否存在、存储权限是否给了;`bash ~/.local/share/dns53/check_dns.sh` 诊断 |
| 启动时提示 `需要存储权限` 或弹权限窗 | 共享存储权限未授予,写不进 `/sdcard/.oc-resolv` | 允许 Termux 的存储权限,或手动 `termux-setup-storage`;`~/.local/opencode/.storage-denied` 会缓存 5 分钟避免反复弹窗 |
| `-S: error while loading shared libraries` | Termux 命令在特定 shell 的怪癖 | 用完整路径调用或重登 shell |
| glibc 版 Segfault | 用错了非 musl 构建 (官方脚本在 Termux 上就会选错) | 本方案写死 musl 变体,不要直接跑官网的 install 脚本 |
| 更新后突然 `cannot execute: required file not found` | 被官方自动更新替换成了没打补丁的二进制 | wrapper 已关掉官方自动更新; 出问题时重跑 `opencode update --force` |
| `opencode` 启动后一直用 proot / 很慢 | 落到了 proot-bind 兜底模式 | `cat ~/.local/opencode/.mode`;重跑 `opencode update --force` 或 `bash install.sh` 回到 native |
| V1 的会话历史 | V2 会迁移 V1 数据 | 默认共用 `~/.local/share/opencode`,升级后历史仍在 |
| 装了以后当前会话仍提示 `opencode: command not found` | 当前 shell 还没读到新的 `.bashrc` (仅切后台不算新会话) | 正常安装已建 `$PREFIX/bin/opencode` 软链, 应立即可用; 否则 `exec $SHELL -l` 或新开会话, 也可 `bash install.sh` 重跑补上链接 |
| 拒绝存储权限后 `opencode` 联网超时 | 旧版只警告, 生成的 `/sdcard/.oc-resolv` 读不到 | 新版会自动切 proot 模式; 查看 `cat ~/.local/opencode/.dns-mode`, 或 `OPENCODE_DNS_MODE=proot opencode`; 授权后自动切回 |
| 任何 `pkg install` 都报错,提到 `resolv.conf (Y/I/N/O/D/Z)` 或 `resolv-conf (--configure)` | 本项目会写 `$PREFIX/etc/resolv.conf`,而 Termux 的 `resolv-conf` 包也管这个文件。升级到带这个包的版本时 dpkg 会问“用谁的”;stdin 不是终端时直接报错,把包留在“已解包未配置” | 重跑安装脚本即可修复(开头的 `repair_dpkg` 步骤);或手动执行 `dpkg --force-confdef --force-confold --configure -a`。手动 `pkg upgrade` 时如果看到这个提问,选 `N`(保留现有文件) |

## V1 → V2

| | V1 (已归档) | V2 (本仓库) |
|---|---|---|
| 分发 | GitHub Releases (+ gh-proxy) | **npm** `@opencode/cli-linux-arm64-musl` |
| 版本查询 | GitHub API | `opencode.ai/update/api/latest/cli/npm` |
| 架构服务 | 无 | 后台服务 (`serve --service`) / `--standalone` |
| 仓库 | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | 本仓库 |

## 开发与测试

仓库结构:`install.sh` 是安装器,里面内嵌了生成的 wrapper(`opencode` 命令)和 `opencode-shared`;
`dns53/` 是独立的 DNS 组件;`tests/` 是测试。

```bash
bash tests/lint.sh          # 语法检查 + ShellCheck (没装 shellcheck 时只查语法: pkg install shellcheck)
bash tests/unit.sh          # 单元测试: 全程在临时目录里跑, 不碰真实安装; 需要联网 (npm / Alpine 的元数据)
bash tests/integration.sh   # 集成测试: 在真机上跑完整安装器 —— 会改动这台机器上真实的安装, 只在测试机上跑
```

GitHub Actions 在每次 push 和 PR 时跑前两个。集成测试需要人工在有 Termux 的设备上跑:

| 环境变量 | 作用 |
|---|---|
| `OC_TEST_STANDALONE=1` | 先把 `install.sh` 单独拷到空目录再跑 (走"从镜像下载 dns53"的路径) |
| `OC_TEST_FULL=1` | 首步用交互模式 (含换源 + `pkg upgrade`), 默认用 `--yes` |

装了 proot 的机器会多测两条 proot 路径 (DNS 降级模式、proot-bind 运行模式)。

改了 `install.sh` 记得同步递增它开头的 `SCRIPT_VERSION` 和仓库根目录的 `VERSION`;
改了 `dns53/` 下的文件记得递增 `dns53/VERSION`。

## 许可证

MIT,见 [LICENSE](LICENSE)。
