# 架构与实现细节

本文说明 opencode-termux 的运行原理、安装流程、更新与回滚机制、DNS 处理方式。
面向想了解实现、排障或参与开发的读者。只想安装使用请看 [README](../README.md)。

## 目录

- [整体思路](#整体思路)
- [组件构成](#组件构成)
- [为什么不用 proot](#为什么不用-proot)
- [私有 loader 与 DNS 路径](#私有-loader-与-dns-路径)
- [下载与校验策略](#下载与校验策略)
- [安装流程](#安装流程)
- [更新与回滚](#更新与回滚)
- [存储权限不可用时（DNS 自动降级）](#存储权限不可用时dns-自动降级)
- [安装脚本自身的更新](#安装脚本自身的更新)
- [dns53 独立组件](#dns53-独立组件)
- [root 判定](#root-判定)
- [后台服务](#后台服务)
- [历史会话](#历史会话)
- [V1 → V2](#v1--v2)
- [已知限制](#已知限制)

## 整体思路

官方的 `@opencode/cli-linux-arm64-musl` 是**动态链接 musl**（非静态）的二进制，
Termux 默认是 Bionic libc，没有 musl 运行环境，所以不能直接跑。

本项目不改 OpenCode 源码，也不重新编译，只做三件事：

1. 从 npm 取官方 musl 包（跟随你配置的 registry）；npm 元数据/下载/校验失败时，回退到
   opencode.ai / gh-proxy / GitHub Releases 的同一版本 tar.gz。npm 便于复用 registry 镜像、
   `dist.integrity` 校验和版本元数据。
2. 用 `patchelf` **只改 interpreter**，指向 Alpine 的 `ld-musl-aarch64.so.1`；运行库通过 `LD_LIBRARY_PATH` 提供，**不写 rpath**。
3. 复制一份私有 loader，把编译死的 `/etc/resolv.conf` 原地改写成 `/sdcard/.oc-resolv`；wrapper 每次启动同步 DNS 配置。

这样可以始终跟随官方发布，不需要维护自己的构建流水线。

## 组件构成

| 组件 | 来源 | 说明 |
|---|---|---|
| `opencode` 二进制 | npm `@opencode/cli-linux-arm64-musl` | 动态链接 musl（非静态），不能直接跑 |
| `ld-musl-aarch64.so.1` | Alpine musl 包 | 装到 `$PREFIX/lib`，patchelf 设为 interpreter |
| `ld-musl-aarch64.so.1` 私有副本 | 上面的 loader 复制到 `~/.local/opencode/` | 只把编译死的 `"/etc/resolv.conf"` 原地改写成 `/sdcard/.oc-resolv`（系统 loader 不动） |
| `libstdc++.so.6` + `libgcc_s.so.1` | Alpine latest-stable 包 | 由 wrapper 用 `LD_LIBRARY_PATH=$PREFIX/lib/musl` 提供，**不写 rpath** |
| DNS | `dns53/` 独立组件 + `/sdcard/.oc-resolv` | Android 无 `/etc/resolv.conf`，musl 回退 `127.0.0.1:53` 无人监听 → 超时 |

**下载源顺序**：默认 `npm → opencode.ai → gh-proxy → GitHub Releases 直连`，
可用 `OPENCODE_DOWNLOAD_SOURCE=npm|opencode|ghproxy|github` 固定单一源。
npm 用 `npm view ... dist.tarball` 解析真实 URL（**跟随你配置的 registry**，比如配了
npmmirror 就直接走它）；失败后回退到同一版本的 tar.gz。

**切换原则**：只有连接/HTTP/截断/解包/校验失败才换源。下载慢不会切来切去；
连续 120 秒低于 1KB/s 才视为卡死（`curl --speed-limit 1024 --speed-time 120`）。
默认不设总时长上限，可用 `OPENCODE_DOWNLOAD_MAX_TIME=秒数` 限制。
同源失败会先续传重试一次；opencode.ai / gh-proxy / GitHub 三者的 tar.gz 大小和
SHA-256 相同，因此切换这三个源时也可续传。

注意：**别直接用官方的 `curl -fsSL https://opencode.ai/v2/install | bash`** ——
它判定 musl 靠 `/etc/alpine-release` 或 `ldd --version | grep musl`，
Termux 两个都不满足，会给你装 **glibc 版**，直接跑不起来。本脚本写死 musl 变体。

## 为什么不用 proot

以前无 root 只能靠 proot 把运行库和 `resolv.conf` 绑到标准路径，代价是：

- 每次启动多一层 ptrace 拦截（慢）；
- 后台服务在 proot 下退出时会卡住（只能退回 `--standalone`）；
- 部分机型的 seccomp 会拦 `epoll_pwait2`，还要额外伪装内核版本。

现在两步就够了：

1. **不打 rpath。** `patchelf --set-rpath` 配 musl 在 Android 上会让这个 265MB 的
   Bun 二进制一跑就 SIGSEGV（exit 139）。运行库改用 `LD_LIBRARY_PATH` 提供。
2. **私有 loader + 短路径。** musl 把 `/etc/resolv.conf` 编译死在 loader 里，而
   Android 的 `/etc` 是只读的 `/system/etc`。无 root 又不能监听 53 端口。
   于是复制一份 loader，把字符串原地改成 `/sdcard/.oc-resolv`——字符串后面只有
   6 个 NUL 填充字节，最长 22 字符，app 私有目录的路径都更长，**只有 `/sdcard` 够短**。
   wrapper 每次启动把真实 DNS 配置同步到这个文件。

所以需要**共享存储权限**（安装脚本会自动请求）。proot 代码只作为极端情况的兜底保留，
正常路径完全不会用到。

## 私有 loader 与 DNS 路径

Android 上没有 `/etc/resolv.conf`，musl 的解析器会回退到 `127.0.0.1:53`；普通应用无法监听
53 端口，于是 DNS 查询会卡到超时（常见表现是 API 请求恰好卡 5 秒）。

本项目的处理：

```text
$PREFIX/etc/resolv.conf  ──同步──▶  /sdcard/.oc-resolv  ◀──读取──  私有 ld-musl loader
                                                                    │
                                                                    └──▶ opencode
```

- loader 里编译死的路径被原地改成 `/sdcard/.oc-resolv`，长度刚好放得下。
- 系统自带的 `ld-musl-aarch64.so.1` **不动**，其他程序不受影响。
- 有 root 时可选走 dns53（`127.0.0.1:53`），不经过这个文件。
- 安全性分析见 [SECURITY.md](SECURITY.md)。

## 下载与校验策略

安装过程会从 npm、Alpine 镜像和 GitHub 镜像站下载东西，任何一环都可能被截断或改动，所以每一类都有校验：

| 下载内容 | 怎么校验 |
|---|---|
| OpenCode 包（npm tarball） | 对照 registry 元数据里的 `dist.integrity` 算 SHA-512，不符就换源；**取不到校验值就不下载** |
| OpenCode 包（GitHub / opencode.ai tar.gz） | 用 opencode.ai API 给出的 SHA-256 校验；API 不可用时退回 GitHub asset digest 或同版本 `SHA256SUMS`；都拿不到就跳过该源 |
| musl 运行库（Alpine `.apk`） | 多个 Alpine 镜像各取一份，至少两份内容相同才采用；各不相同就放弃 |
| 安装脚本、dns53 组件（gh-proxy / jsDelivr / raw） | 各镜像的副本放在一起比对：版本号相同的副本内容必须一致，否则拒绝执行；版本号不同（jsDelivr 缓存滞后）则取版本最高的那份 |

只有一份副本可比对时（其余镜像不可达或缓存滞后）会提示“未能交叉比对”，照常继续。

**局限**：这些校验能挡住下载损坏、缓存出错，以及单个镜像被篡改；挡不住所有镜像同时返回同一份被改过的内容，也挡不住“改内容的同时把版本号抬高”的镜像。要防后者需要给发布文件签名，本项目暂未做。

一行安装命令 `bash <(curl …)` 本身没有校验（脚本还没到手，无从校验）。介意的话可以先下载、确认来源可靠再运行。

## 安装流程

| 步骤 | 说明 |
|---|---|
| 环境检查 | 仅支持 Termux + aarch64 |
| 修复 dpkg | 把之前卡在“已解包未配置”的软件包补配置完；没有则什么都不做 |
| 存储权限 | `termux-setup-storage` 两阶段请求（已在则跳过），DNS 配置需要 `/sdcard` 可写 |
| 换源与升级 | 仅交互模式：探测各 Termux 镜像的新鲜度与速度，选一个写入 `sources.list`；然后 `pkg upgrade` 升级全部软件包（都带上“保留现有配置文件”的 dpkg 选项，不会停下来提问） |
| 依赖安装 | `pkg install patchelf nodejs-lts curl`（不需要 sudo，也不需要 proot） |
| musl 运行库 | 从 Alpine 获取 ld-musl + libstdc++ + libgcc（已存在则跳过） |
| 私有 loader | 复制 `ld-musl-aarch64.so.1` 到 `~/.local/opencode/`，把 `/etc/resolv.conf` 改写成 `/sdcard/.oc-resolv` |
| DNS 修复 | 安装独立的 `dns53` 组件到 `~/.local/share/dns53`；wrapper 启动时同步 `/sdcard/.oc-resolv`；没有存储权限时自动降级到 proot 模式（不依赖 `/sdcard`） |
| 安装 OpenCode | opencode.ai API 查最新版（npm view / GitHub 兜底）→ 多源下载 tar.gz → **只打 interpreter** → 原生直跑验证 → 换入 |
| 生成 wrapper | `~/.local/bin/opencode`：原生直跑、自动查版更新（默认 24 小时节流）、`opencode update`、`--rollback`、`self-update`、`opencode-shared`、关掉官方自动更新、修复 `~/.opencode/bin` PATH 陷阱 |
| 写入 PATH | `~/.local/bin` 幂等写入 `~/.bashrc`；默认 shell 是 zsh（或已安装 zsh / 已有 `~/.zshrc`）时同时写入 `~/.zshrc`；并创建持久软链 `$PREFIX/bin/opencode → ~/.local/bin/opencode`，当前会话立即可用（同名文件会先备份） |
| 验证 | `opencode --version`，并报告运行模式 / DNS 模式 / loader / DNS shim |

## 更新与回滚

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

> ⚠️ 用 `opencode update`（或 `upgrade`），**不要**让官方自己更新：
> 官方更新只替换文件、不重跑 patchelf，更新完 interpreter 变回 `/lib/ld-musl-aarch64.so.1` 就跑不起来了。
> 本 wrapper 已 `export OPENCODE_DISABLE_AUTOUPDATE=1` 关掉官方的自动更新，
> 并接管了 `update` / `upgrade` 两个子命令，内置完整流程（查版 → 下载 → patchelf → 验证 → 原子换入）。

### 磁盘占用

`~/.local/opencode` 里的二进制每份约 265MB，目前保留这些：

| 文件 | 用途 | 什么时候留 |
|---|---|---|
| `opencode` | 当前运行的版本（已打补丁） | 总是 |
| `opencode.last-good` | 上一版，供回滚 | 总是 |
| `opencode.orig` | 未打补丁的原件：重新打补丁的源文件；proot DNS 模式下实际运行它 | 总是 |
| `opencode.orig.last-good` | 上一版的原件，只在 proot DNS 模式回滚时用来还原 `opencode.orig` | **仅 proot DNS 模式** |

所以有存储权限的设备（sdcard 模式）占约 3×265MB ≈ 800MB，没有存储权限的设备（proot DNS 模式）多一份 ≈ 1.06GB。权限恢复后再次更新时，多余的 `opencode.orig.last-good` 会被自动清掉。

## 存储权限不可用时（DNS 自动降级）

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

## 安装脚本自身的更新

仓库根目录有 `VERSION`，安装时会写到 `~/.local/opencode/.installer-version`。
启动检查复用同一个 24 小时节流，顺带拉一次这个十几字节的文件；发现新版本只打印一行提示：

```
⚠ 安装脚本有更新 (2026.10.20.1 → 2026.10.26.1)
  更新: opencode self-update  (本次仍用当前版本启动)
```

`opencode self-update` 会从 gh-proxy → jsDelivr → raw 各取一份安装脚本，交叉比对（见[下载与校验策略](#下载与校验策略)）后以 `--yes`
非交互方式运行（跳过 `pkg upgrade`、镜像切换和存储权限弹窗），装完重新启动生效。

默认**不会**自动执行远程脚本。确实想全自动，可设置：

```bash
OPENCODE_AUTO_UPDATE_INSTALLER=1 opencode
```

自动模式的输出写到 `~/.local/opencode/self-update.log`，失败不会阻塞本次启动。
注意这等于允许无需确认执行远程脚本，仓库或镜像被篡改时风险较高，建议保持默认。

## dns53 独立组件

DNS 兜底不再写进任何 agent 目录（旧版放在 `~/.local/bin` / `~/.codex`），而是作为独立组件
安装在 `~/.local/share/dns53`，codex、opencode 等所有 musl 程序共用同一份。仓库里的
`dns53/` 是该组件的源码与安装器，主 `install.sh` 只负责获取并调用它。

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
- 安装/升级：`bash ~/.local/share/dns53/install.sh`
- 查看状态：`bash ~/.local/share/dns53/install.sh --status`
- 卸载（只删组件，不动 agent 目录）：`bash ~/.local/share/dns53/install.sh --uninstall`
- AAAA 开关：`bash ~/.local/share/dns53/dns53-aaaa off`
- 版本保护：安装器默认拒绝用旧版本覆盖新版本，`--force` 可强制。

## root 判定

dns53 需要 root 才能监听 `127.0.0.1:53`。Android 上**有 root 不等于装了 Termux 的 `sudo` 包**
（Magisk / KernelSU 只提供 `su`），所以判定按能力顺序进行，并缓存结果：

| 顺序 | 条件 | 执行方式 |
|---|---|---|
| 1 | `id -u` 为 0 | 直接执行 |
| 2 | `sudo -n true` 成功 | `sudo -n`（不弹窗） |
| 3 | `su -c 'id -u'` 返回 0 | `su -c` |
| 4 | 都不满足 | 无 root → `dns-bootstrap` |

探测结果缓存在 `~/.local/share/dns53/.root_mode`（`direct|sudo|su|none`），避免每次开 shell
都去探测 `su` 触发授权弹窗。root 状态变化后，重跑 `bash ~/.local/share/dns53/install.sh --status`
会重新探测并更新缓存。

> `su -c` 首次会弹 Magisk/KernelSU 授权框，授权一次（建议选“永久”）后不再弹。
> 不想看到弹窗也可以 `pkg install sudo`，走第 2 条。

root 模式下 dns53 每 20 秒写一次心跳 `~/.local/share/dns53/.alive`，wrapper 启动时：

- 心跳新鲜（90s 内）→ 把 musl 实际读取的 `/sdcard/.oc-resolv` 写成 `nameserver 127.0.0.1`，
  所有请求走 dns53（带多上游故障转移与 AAAA 屏蔽）
- 心跳缺失/过期（dns53 没起来、被杀、53 端口被占）→ 自动回退到 `dns-bootstrap`
  实测出的可用上游 DNS，不会因为「有 root 但 dns53 挂了」导致整个 DNS 失效

`.bashrc` / `.zshrc` 钩子（zsh 用户）也用同一个心跳判断，不再每次开 shell 都 `su pgrep`。

## 后台服务

V2 默认会拉起一个**后台服务**（`opencode serve --service`，默认监听 127.0.0.1:49374，
即 latest 通道的固定端口），跨多次调用复用，会话/项目状态都在它上面。实测**在 Termux 上能正常起来**
（不像 codex 的 app-server daemon 那样卡死），TUI 也正常。

不想要常驻进程的话可以加 `--standalone`（走进程内私有服务，用完就退）：

```bash
opencode --standalone        # 或 OPENCODE_STANDALONE=1 由 wrapper 自动附加
```

### proot-bind 兜底模式下默认走 standalone

正常安装都是 `native` 模式（`cat ~/.local/opencode/.mode`），只有原生直跑验证失败时
才会退到 **proot-bind**。该模式下 wrapper 会**自动附加 `--standalone`**，原因：

该模式下后台服务虽然能起来、也能正常返回结果，但**客户端干完活不退出** ——
表现为 TUI 里 `/exit` 或 Ctrl+C 之后一直停在 "Starting background server…"，
只能杀进程。实测对比（真 pty，发 Ctrl+C 计时）：

| 模式 | Ctrl+C 之后 |
|---|---|
| `--standalone` | **0.6 秒干净退出** |
| 后台服务 | 29 秒仍未退出，只能强杀 |

代价：每次启动重新起一次进程内服务，不能跨终端共享同一个会话实例。
想强行用后台服务：`OPENCODE_STANDALONE=0 opencode`。

> `native` 模式（patchelf 正常时）仍用官方默认的后台服务。若你遇到同样的
> 退出卡住，加 `OPENCODE_STANDALONE=1` 即可。

### 共享服务

想跨终端复用同一个后台服务时，用 `opencode-shared`（等价于 `OPENCODE_STANDALONE=0`）：

```bash
opencode-shared serve --service &    # 启动常驻服务
opencode-shared run "..."            # 走共享服务
opencode-shared                      # TUI 也连这个服务
```

它只是 wrapper 的一个入口，**不会自动启动**服务；服务没起来时行为和普通 `opencode` 一样。
Termux 进程被系统杀掉后服务也会退出，重开需要再启动一次。

### 监听 0.0.0.0 会启动失败

这是 opencode v2.4.6 的上游 bug。想让局域网里的其他设备访问时，很自然会设置：

```bash
opencode service set hostname 0.0.0.0
```

在 **opencode v2.4.6 + Termux** 上，这样会让 `opencode` 启动时卡住十几秒，然后报：

```
Error: Server process exited with code 1
Error: Managed service port 49374 on 0.0.0.0 is already in use by another process.
Configure another port with `opencode service set port <port>` and start the service again.
    ...
    [cause]: Error: Failed to start server. Is port 49374 in use?
```

但这时 49374 并没有被其他程序占用。原因在上游：

1. `hostname=0.0.0.0` 时，服务的 `/api/info` 会调用 `networkInterfaces()` 枚举网卡，用来生成可访问地址列表。
2. Termux/Android 上 Bun 的 `getifaddrs` 实现直接报错
   `Error: A system error occurred: getifaddrs returned an error`，`/api/info` 随之返回 500。
3. opencode 客户端把 500 判定为服务状态 `failed`，以为后台服务没起来，又拉起一个
   `opencode serve --service`。
4. 第一个进程其实已经绑定了 `0.0.0.0:49374`，第二个进程再绑同一端口就 `EADDRINUSE`，
   最后抛出上面那句误导性的“端口被占用”。客户端还会继续重试，所以表现为“卡住不动”。

同样因为 `/api/info` 不通，`opencode service status` 在 0.0.0.0 状态下会误报 `stopped`；
改回 `opencode service unset hostname`（127.0.0.1）后不走枚举网卡那条路径，立即恢复正常。
可以这样确认：

```bash
opencode service status
grep -m3 getifaddrs ~/.local/share/opencode/log/opencode.log
```

**解决：用手机当前的局域网 IP 代替 `0.0.0.0`。** 服务只监听这张网卡，局域网设备仍可访问：

```bash
opencode service stop
opencode service set hostname 192.168.2.111   # 换成你自己的局域网 IP
opencode
opencode service status                       # 应显示 http://192.168.2.111:49374
```

查看本机 IP：`ip addr` 或 `ifconfig` 里除 `127.0.0.1` 外的 `inet`。
IP 变化后要重新设置；建议在路由器里给手机做 DHCP 地址保留。

其他规避方式：

```bash
# 1) 手动起独立服务（Web UI 可直接访问；/api/info 仍然 500，不能依赖 service 探测）
opencode serve --hostname 0.0.0.0 --port 49380

# 2) 保持 127.0.0.1，用 socat 转发
pkg install socat
socat TCP-LISTEN:49380,fork,reuseaddr TCP:127.0.0.1:49374
```

> 这是上游实现的问题，与本安装器的补丁无关。若后续版本修复，以
> `opencode service status` 的实际输出为准。

## 历史会话

从 V1 升上来后可能以为“历史没了”——**数据没丢，是 V2 的首屏不显示历史列表**
（V1 首屏会列出上次的 Session / Continue，V2 首屏只有 logo + 输入框）。

会话都存在 `~/.local/share/opencode/opencode.db`（V2 迁移 V1 数据时就地保留）：

```bash
opencode -c                 # 继续上一次会话 (最常用)
opencode -s <session-id>    # 继续指定会话
opencode api session.list   # 列出所有会话 id
opencode --continue         # 同 -c
```

升级前想保险可以备份：`cp ~/.local/share/opencode/opencode.db ~/opencode.db.bak`
（我这边的库有 1.4GB，注意磁盘）。

## V1 → V2

| | V1 (已归档) | V2 (本仓库) |
|---|---|---|
| 本安装器获取方式 | GitHub Releases | npm 主源 + GitHub Releases / opencode.ai 备选 |
| 版本查询 | GitHub API | `opencode.ai/update/api/latest/cli/npm`（npm / GitHub 兜底） |
| 架构服务 | 无 | 后台服务 (`serve --service`) / `--standalone` |
| 仓库 | [OpenCodeV1-Termux](https://github.com/xkxxs/OpenCodeV1-Termux) | 本仓库 |

## 已知限制

- **磁盘占用**：保留当前版、上一版和原件，约 800MB–1.06GB。
- **共享存储依赖**：默认 DNS 方案需要 `/sdcard` 可写；没有权限会自动降级到 proot。
- **监听 0.0.0.0**：opencode v2.4.6 在 Termux 上会因 `getifaddrs` 失败误报端口占用，
  需改用局域网 IP（见[后台服务](#监听-0000-会启动失败)）。
- **供应链**：多镜像交叉校验能挡住单点篡改，但挡不住所有镜像一致被改；尚未做发布签名。
- **上游变化**：如果官方改变 npm 包结构、musl 链接方式或 resolv 路径长度，安装器需要跟进。
- **仅 aarch64**：目前只支持 Android ARM64，不支持 x86_64 设备或 32 位 ARM。

相关安全分析见 [SECURITY.md](SECURITY.md)。
