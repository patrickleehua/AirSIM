# AirSIM U30 Air 网关

在 ZTE U30 Air / MU300（OpenWrt，aarch64）上运行的 AirSIM 网关：通过设备已有的 AT 服务控制通话和短信，通过 ALSA 传输通话音频，并提供 LuCI 管理页面。`gateway/` 是社区仓库 `airsim-mu300` 的快照，来源、提交和许可见 [`upstream/manifest.lock`](upstream/manifest.lock)。

## 状态

- 已验证：网关自带的全部测试、可重复的 ARM64 构建、安装包签名和内容检查，程序在无硬件的 OpenWrt 25.12.6 容器中安全退出，以及用模拟硬件完成的安装、重启、升级、失败安装和卸载流程。
- 未验证：任何真机行为，包括安装、通话、短信、双向音频、升级和卸载。

## 使用

需要 Docker、Git、curl 和 Python 3；打包还需要 Node.js、OpenSSL 和 shasum。Go 编译和测试都在固定摘要的容器内进行，不使用本机 Go。

```sh
u30air/scripts/fetch-inputs.sh --tests     # 下载未入库的输入并校验
u30air/scripts/test.sh                     # 全部测试；也可指定 plugin agent node python stage lifecycle
u30air/scripts/build.sh --verify           # 构建两次并比较 SHA-256

u30air/scripts/fetch-inputs.sh --package   # 打包输入
u30air/scripts/build.sh --apk              # 生成 OpenWrt 安装包
```

结果默认写入 `~/.cache/u30air`，可用 `U30AIR_OUT` 修改。下载的文件放在 `gateway/` 内并已被 Git 忽略；如需放到别处，使用 `fetch-inputs.sh --dest DIR`，并在构建和测试时设置 `U30AIR_INPUTS=DIR`。

未设置 `U30AIR_KEY` 时，打包脚本会在输出目录生成一个仅供本地测试的签名密钥，不要提交或用于发布。两个程序的构建结果可重复；安装包包含文件时间，因此每次的 SHA-256 不同。

## DSP 固件

`agdsp.bin` 是专有固件。本仓库、构建过程和安装包都不包含也不下载它：

- 设备已有 `/lib/firmware/agdsp.bin` 时保持原样。
- 文件缺失时，音频准备会停止并说明原因。设备所有者可以自行提供文件：

```sh
/usr/lib/airsim/audio-setup --install --firmware /path/to/agdsp.bin
```

自行提供的文件必须符合固定的 SHA-256，见 [固件来源记录](gateway/docs/DSP_FIRMWARE_PROVENANCE.md)。

## 安装、升级和卸载

- **安装**：安装脚本会再次检查内核、配置和设备状态。检查或音频准备失败时，软件包文件仍在，但不启用任何 AirSIM 服务。解决提示的问题后运行 `/usr/lib/airsim/activate`。
- **升级和重装**：保留配置、配对数据和已安装的音频扩展。通话中升级会报错，已有通话不会被切断，服务不再开机启动；通话结束后运行 `/usr/lib/airsim/activate`。
- **卸载**：恢复设备原有的音频工具、开机项和语音服务。安装后被用户改过的文件会保留并列出，原文件备份在 `/mnt/mu300-disk/extra/.airsim-audio-recovery-backup`，可用其中的 `audio-restore` 继续恢复。已加载的音频模块要到下次重启才会消失。
- **卸载后保留**：`/mnt/mu300-disk/extra/airsim`（配对和设置）、`/lib/firmware/agdsp.bin`，以及改动过的 `/etc/config/airsim` 和 `/etc/airsim-power.conf`。
- **充电策略**：只有在 LuCI 中保存过设置后才启用。
- **更新检查**：默认关闭，也没有内置更新来源，因为原上游仓库已删除，名称可能被他人注册。需要时由 root 写入 `/mnt/mu300-disk/extra/airsim/data/update-source.json`，内容为 `{"repository":"owner/name"}`，再重启 `airsim-update` 服务。安装包仍须使用程序内置指纹对应的密钥签名。

## ALSA 软件包

OpenWrt 在 2026-12-18 以相同文件名重新构建了两个 ALSA 软件包，原固定版本已无法从官方地址下载。2027-01-01 比较解包结果，新旧两版的 96 个文件完全一致，因此改用新版。如果 OpenWrt 再次重建，下载会因 SHA-256 不符而停止，应先比较内容再修改固定值。

| 软件包 | 原 SHA-256 | 现 SHA-256 |
| --- | --- | --- |
| `alsa-lib-1.2.11-r1` | `8a64a215c6592301bd358243801fdc4526a616ab1fec88709fbdb681e6d159c8` | `6f010d644ee9ac5ae649329af31b057d204d7d0a4449c1b43df0442db04a8cdc` |
| `alsa-utils-1.2.11-r1` | `3c84a77d6edc3821b0737571a6b33f7693ba1881f35ac6e9619d053c150a3878` | `2b2415575f2cc6b4b158244c47e069aea7d2c206cca02b68376f3dfb7bbd1bf1` |

## 限制

- 音频组件只匹配两个内核：`5.4.254-gb50db5b6224c` 和经审计的 `6.18.67` DSP 版本，并校验内核配置。其他内核会拒绝准备音频。
- 上游仓库已不可访问，`gateway/scripts/install.sh` 无法使用。
- 不支持紧急呼叫。仅限非商业用途，见 [`gateway/LICENSE`](gateway/LICENSE)。

CI 见 [`.github/workflows/u30air.yml`](../.github/workflows/u30air.yml)：只构建和测试，不发布。
