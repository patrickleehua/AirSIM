# AirSIM U30 Air 网关

在 ZTE U30 Air / MU300（OpenWrt，aarch64）上运行的 AirSIM 网关：通过设备已有的 AT 服务控制通话和短信，通过 ALSA 传输通话音频，并提供 LuCI 管理页面。`gateway/` 是社区仓库 `airsim-mu300` 的快照，来源、提交和许可见 [`upstream/manifest.lock`](upstream/manifest.lock)。

## 状态

版本 `0.1.0-r33`：上游 r31 加本仓库的修复和 v0.9.13 App 兼容，见[版本说明](gateway/docs/RELEASE_v0.1.0-r33.md)。**没有在真机上运行过。**

- 已通过模拟测试：网关、iOS 协议、云端路径、安装到卸载的全过程，以及可重复的 ARM64 构建。明细见 [测试报告](../docs/u30-air/TEST_REPORT.md)。
- 未验证：任何真机行为，包括安装、通话、短信和双向音频。

| 想做什么 | 看哪里 |
| --- | --- |
| 装到路由器上试用 | [安装指南](../docs/u30-air/INSTALL.md) |
| 手边没有路由器，用 Mac 和 iPhone 先测 App | [iPhone 测试](../docs/u30-air/IOS_TESTING.md) |
| 锁屏来电和异地使用 | [远程设置](../docs/u30-air/REMOTE_SETUP.md) |
| 确认内核能不能通话 | [兼容性](../docs/u30-air/COMPATIBILITY.md) |

## 使用

需要 Docker、Git、curl 和 Python 3；打包还需要 Node.js、OpenSSL 和 shasum。Go 编译和测试都在固定摘要的容器内进行，不使用本机 Go。

```sh
u30air/scripts/fetch-inputs.sh --tests     # 下载未入库的输入并校验
u30air/scripts/test.sh                     # 全部测试；也可指定 plugin agent node python stage lifecycle
u30air/scripts/build.sh --verify           # 构建两次并比较 SHA-256

u30air/scripts/fetch-inputs.sh --package   # 打包输入
u30air/scripts/build.sh --apk              # 生成 OpenWrt 安装包
u30air/scripts/kit.sh                      # 把安装包、检查脚本和指南打成一个压缩包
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

## 无声音模式

内核或固件不支持通话声音时，安装后默认不启动任何服务。想先测配对、设备状态和短信，由 root 运行：

```sh
/usr/lib/airsim/activate --without-audio
```

- **能用**：配对、在线状态、收发短信和短信线路信息；来电可以拒接或挂断。
- **不能用**：拨打、接听和通话声音。局域网、云端和 LuCI 的请求都会在到达基带之前被拒绝，App 显示“网关处于无声音模式，不能拨打或接听电话”。App 没有隐藏拨号键的开关，所以按键还在；来电也仍会响铃。
- **不改动**：不安装或加载音频驱动、DSP 和 ALSA 工具，不增加音频开机项，不停止原厂语音服务，不改变充电策略，不重启。
- **以前装过音频扩展时**：没有准备成功的会撤销，并恢复原厂语音服务。已经可用的保持原样，原厂语音服务也保持停用，命令会说明；卸载后恢复。
- **仍会拒绝**：不是 U30 Air、不是 64 位 ARM OpenWrt、`/mnt/mu300-disk` 未挂载、缺少 AT 服务或必要命令，以及正在通话或发短信时。拒绝时不做任何改动。
- **保持与退出**：重启和升级后仍然有效，标记文件是 `/mnt/mu300-disk/extra/airsim/data/no-audio`，不要手动删除。声音条件具备后运行 `/usr/lib/airsim/activate`。需要重启时，重启前后都继续拒绝通话，配对和短信可用；声音就绪后才退出，不成功则回到这个模式。等待重启期间原厂语音服务停用。卸载会清除这个模式。

LuCI 概览、自检和 `doctor.sh` 都会显示正在使用无声音模式。此模式尚未在真机上测试。

## 安装、升级和卸载

- **安装**：安装脚本会再次检查内核、配置和设备状态。检查或音频准备失败时，软件包文件仍在，但不启用任何 AirSIM 服务；没有完成的音频安装会撤销，原厂语音服务恢复。解决提示的问题后运行 `/usr/lib/airsim/activate`，或改用上面的无声音模式。
- **升级和重装**：保留配置、配对数据和已安装的音频扩展。通话中升级会报错，已有通话不会被切断，服务不再开机启动；通话结束后运行 `/usr/lib/airsim/activate`。
- **启动声音的保护**：启动 DSP 和开机预留内存都有可能让路由器重启。每次尝试前先在磁盘写入记录，之后稳定运行十分钟或正常关机才删除。开机时发现上次的记录，就不再启动，原因写入系统日志，只有运行 `/usr/lib/airsim/activate` 才会再试一次。十分钟内直接断电也会被当成失败。这样即使重启发生在启动之后，也不会反复重启，直到系统退回安卓。超过十分钟才发生的重启不在保护范围内。
- **开机顺序**：声音和服务在后台启动，不拖慢开机。AT 服务还没响应时最多等五分钟。
- **卸载**：先挂断 AirSIM 拨出或正在传声音的通话，并向基带确认；其他通话不会挂断。仍有通话时会提示 `STILL CONNECTED`，卸载照常完成。恢复设备原有的音频工具、开机项和语音服务。安装后被用户改过的文件会保留并列出，原文件备份在 `/mnt/mu300-disk/extra/.airsim-audio-recovery-backup`，可用其中的 `audio-restore` 继续恢复。已加载的音频模块要到下次重启才会消失。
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

- 音频组件只匹配两个内核：`5.4.254-gb50db5b6224c` 和经审计的 `6.18.67` DSP 版本，并校验内核配置。其他内核会拒绝准备音频，只能使用无声音模式。
- 上游仓库已不可访问，`gateway/scripts/install.sh` 无法使用。
- 不支持紧急呼叫。仅限非商业用途，见 [`gateway/LICENSE`](gateway/LICENSE)。

CI 见 [`.github/workflows/u30air.yml`](../.github/workflows/u30air.yml)：只构建和测试，不发布。
