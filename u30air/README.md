# AirSIM U30 Air 网关

在 ZTE U30 Air / MU300（OpenWrt，aarch64）上运行的 AirSIM 网关：通过设备已有的 AT 服务控制通话和短信，通过 ALSA 传输通话音频，并提供 LuCI 管理页面。`gateway/` 是社区仓库 `airsim-mu300` 的快照，来源、提交和许可见 [`upstream/manifest.lock`](upstream/manifest.lock)。

## 状态

- 已验证：网关自带的全部测试、可重复的 ARM64 构建、安装包签名和内容检查，以及程序在无硬件的 OpenWrt 25.12.6 容器中安全退出。
- 未验证：任何真机行为，包括安装、通话、短信、双向音频、升级和卸载。

## 使用

需要 Docker、Git、curl 和 Python 3；打包还需要 Node.js、OpenSSL 和 shasum。Go 编译和测试都在固定摘要的容器内进行，不使用本机 Go。

```sh
u30air/scripts/fetch-inputs.sh --tests     # 下载未入库的输入并校验
u30air/scripts/test.sh                     # 全部测试；也可指定 plugin agent node python stage
u30air/scripts/build.sh --verify           # 构建两次并比较 SHA-256

u30air/scripts/fetch-inputs.sh --package   # 打包输入，约 255 MB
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

## 限制

- 音频组件只匹配两个内核：`5.4.254-gb50db5b6224c` 和经审计的 `6.18.67` DSP 版本，并校验内核配置。其他内核会拒绝准备音频。
- 在不支持的内核上安装时，安装前检查会报错，但 apk 仍会留下软件包并启用部分服务。安装前应先确认内核匹配。
- 卸载不会撤销 5.4 内核下的音频扩展和开机内存预留，需要单独回退。
- 上游仓库已不可访问，内置的更新检查和 `gateway/scripts/install.sh` 无法使用。
- 不支持紧急呼叫。仅限非商业用途，见 [`gateway/LICENSE`](gateway/LICENSE)。

CI 见 [`.github/workflows/u30air.yml`](../.github/workflows/u30air.yml)：只构建和测试，不发布。
