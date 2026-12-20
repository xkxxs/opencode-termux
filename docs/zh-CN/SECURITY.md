# 安全说明

[English](../en/SECURITY.md) | **简体中文**

本文说明 opencode-termux 的威胁模型、已知风险和降低风险的建议。
实现细节见 [ARCHITECTURE.md](ARCHITECTURE.md)。

## 这个项目会改动什么

- 在 `~/.local/opencode/` 放 OpenCode 二进制、musl loader 和版本文件
- 在 `~/.local/bin/` 生成 `opencode` / `opencode-shared` wrapper
- 在 `~/.local/share/dns53/` 安装 DNS 组件
- 在 `$PREFIX/lib/musl` 放 musl 运行库
- 写 `$PREFIX/etc/resolv.conf`（dns-bootstrap 探测结果）
- 写 `/sdcard/.oc-resolv`（musl loader 实际读取的 DNS 配置）
- 向 `~/.bashrc` / `~/.zshrc` 幂等追加 PATH

安装器不会修改系统分区，不需要 root，也不会静默安装其他软件。语言配置写在 `~/.config/opencode-termux/config`，
语言包写到 `~/.local/opencode/locales/`；`dns53/` 与标记文件写入 `~/.local/opencode/`。

## 威胁模型

### 能防住的

| 风险 | 缓解方式 |
|---|---|
| 下载被截断、缓存损坏 | npm 用 `dist.integrity` 校验 SHA-512；GitHub/opencode.ai tar.gz 用跨源 SHA-256；Alpine 包多镜像比对；脚本多镜像比对 |
| 单个镜像被篡改 | 至少两份副本内容一致才采用；版本号不同则取最高版本；tar.gz 用 opencode.ai API 的 SHA-256 交叉校验 |
| 拿不到校验值仍继续安装 | npm 包取不到 `dist.integrity`、tar.gz 取不到 SHA-256 时**不下载** |
| 更新后二进制未打补丁、无法运行 | 换入前跑 `--version` 验证，换入后再跑 `--version` 和 `run --help`；失败自动回滚（检查通过前旧二进制一直保留） |
| 息屏后进程被杀 | 文档给出保活设置；不涉及权限提升 |

### 防不住的

| 风险 | 说明 |
|---|---|
| 所有镜像同时返回同一份被改过的内容 | 交叉比对失效；需要发布签名才能防 |
| 改内容的同时抬高版本号的镜像 | 同上，当前未做签名 |
| `bash <(curl …)` 首次执行 | 脚本还没到手，无法校验；只能先下载再运行 |
| `/sdcard/.oc-resolv` 被高权限应用改写 | 见下节 |
| 设备已被 root 且恶意软件有 root 权限 | 任何用户态方案都挡不住 |
| 上游 npm 包本身被投毒 | 本项目只做完整性校验，不审计上游代码 |

## 共享存储上的 DNS 配置

默认方案把 musl loader 里编译死的 `/etc/resolv.conf` 改写成 `/sdcard/.oc-resolv`。
这是为了绕开 Android 上无法写 `/etc`、普通应用又无法监听 53 端口的限制。

**风险**：任何拥有“所有文件访问权限”（MANAGE_EXTERNAL_STORAGE）的应用都能改写这个文件，
从而把 OpenCode 的域名解析指向别处。只有普通“照片/视频”权限的应用碰不到它。

**影响范围与缓解**：

- wrapper 每次启动都会用 `$PREFIX/etc/resolv.conf` 覆盖该文件，篡改只影响被改写的那一次启动。
- OpenCode 与模型 API 之间走 HTTPS，即使被引到假服务器，也会因证书不匹配而失败。
- 本项目没有其他运行方式：没有存储权限就直接拒绝安装/启动。介意这个共享存储风险的话，
  不要使用本项目。

```bash
termux-setup-storage          # 授予/重新授予存储权限
bash ~/.local/share/dns53/check_dns.sh
```

## 自动执行远程脚本

默认**不会**自动更新安装脚本，只在启动时提示有新版本。

设置 `OPENCODE_AUTO_UPDATE_INSTALLER=1` 后会跳过确认直接执行远程脚本。这等于把
“仓库或镜像被篡改”的风险放大到无需用户确认，**不建议长期开启**。

```bash
# 不推荐：自动执行远程脚本
OPENCODE_AUTO_UPDATE_INSTALLER=1 opencode
```

## 权限建议

- 只从本仓库 README 或 Release 中给出的地址安装；英文 profile 仅从 GitHub 官方 raw 获取安装脚本，中文 profile 可使用 gh-proxy / jsDelivr 镜像。
- 不确定时先下载 `install.sh`，检查后再运行（官方直连示例；中文镜像可换 gh-proxy 前缀）：

  ```bash
  curl -fsSL https://raw.githubusercontent.com/xkxxs/opencode-termux/main/install.sh -o install.sh
  less install.sh
  bash install.sh
  ```

- 不需要 root 就不要给 Termux root。
- 存储权限是硬性前提：没有它就无法安装/运行。
- 定期 `opencode update`，不要用官方自带的自动更新（会覆盖 patchelf）。

## 供应链校验的边界

| 下载内容 | 校验方式 | 挡不住的 |
|---|---|---|
| npm tarball | registry 的 `dist.integrity`（SHA-512） | registry 元数据本身被篡改 |
| GitHub / opencode.ai tar.gz | opencode.ai API 的 SHA-256，跨源校验；退回 GitHub asset digest 或 `SHA256SUMS` | opencode.ai API 与镜像同时被改（需签名才能防） |
| Alpine `.apk` | 能取到多份时跨镜像比对（`official` profile 只有一个镜像，`china` 有多个）；只取到一份时直接采用 | 所有镜像一致被改 |
| 安装脚本 / dns53 | 中文 profile: gh-proxy、jsDelivr、raw 交叉比对；英文 profile: 官方 GitHub raw 单源（无交叉比对） | 所有副本一致被改，或改内容同时抬版本；英文 profile 依赖 GitHub 官方源 |
| 一行安装命令 | 无 | 首次执行无法校验 |

要彻底解决“所有镜像一致被改”的问题，需要维护者用私钥对发布文件签名，并在安装器中内置公钥。
本项目目前没有做，属于已知局限。

## 报告安全问题

请通过 GitHub 的私密漏洞报告提交，不要在公开 issue 中贴可利用细节：

<https://github.com/xkxxs/opencode-termux/security/advisories/new>

请尽量包含：设备与 Android 版本、Termux 版本、安装方式、复现步骤、影响范围。
