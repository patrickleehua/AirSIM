# U30 Air 来源清单（T00）

核对日期：2027-01-01。本文区分三种状态：**已核**（本次下载、比对哈希或源码树得出）、**记录**（仅见于上游文档，未复现）、**不可得**。许可一栏只抄录许可文本与上游声明，不是法律意见。

本地材料在仓库外：克隆为 `~/u30air-src/<owner>_<repo>`，下载与解包为 `~/u30air-src/audit/`。未运行归档中的任何程序。导入记录见 [`manifest.lock`](../../u30air/upstream/manifest.lock)，选型见 [ADR 0001](adr/0001-gateway-baseline.md)。

## 1. 结论

- 5.4 音频包 `airsim-audio-0.1.0-r16.tar.gz` 及其源码包都能取得，SHA-256 与锁定值一致。来源是 FaLao2011 的 `v0.1.0-r16` Release。
- FaLao2011 的 R23 源码包等于提交 `d4cc2d7`，R27 源码包等于提交 `9b1fa74`。之后到导入点 `8481a32` 的 12 个提交没有可核对的签名发布物。
- 原仓库 `kai-wu-cortex/airsim-mu300` 与 `dikeckaan/mu300-audio`、`dikeckaan/mu300-audio-firmware` 均返回 404，获取脚本中指向它们的地址已失效。
- OpenWrt 官方源中的两个 ALSA apk 已在 2026-12-18 重新构建，与锁定哈希不符。旧字节目前只在 R27 恢复包中找到。
- 需要维护者决定的事项见第 7 节。

## 2. 仓库

| 仓库 | 核对的提交 | 状态与用途 |
|---|---|---|
| StarryGuli/airsim-mu300-community | `8481a32` | 可访问，无 Release。含原项目提交历史，是本次导入来源 |
| FaLao2011/airsim-mu300 | `8cd12b4`（R22） | 可访问。Release 覆盖 r12、r16、r17、r19–r23、r25–r27。标签 r16–r27 全部指向 `8cd12b4`，**不能用标签确定源码** |
| hanxi-p/airsim-mu300-archive | `6723604` | 可访问，另存 R21 源码包、校验清单与签名 |
| hanxi-p/f50-airsim-gateway | `8cd12b4`（main） | 可访问，FaLao2011 的 fork，main 与其相同，另有 `feature/f50-lan` 分支 |
| hanxi-p/f50-airsim-audio | main | 可访问，kai-wu-cortex/mu300-audio 的 fork，两者 main 相同 |
| hanxi-p/f50-airsim-linux | 未核提交 | 可访问，dikeckaan/mu300-linux 的 fork |
| kai-wu-cortex/mu300-audio | `53cbe6a` | 可访问，5.4 音频驱动与工具源码 |
| heyzg/mu300-audio | `f90c976` | 可访问，6.18.67 音频模块源码，归档已导入 |
| dikeckaan/mu300-linux | `02d24d7` | 可访问，系统与内核构建配方 |
| Enceka/android_kernel_zte_ums9620_mifi_u30air | `b50db5b` | 可访问，5.4 内核源码 |
| shangjie1998/airsim-f50-openwrt | `e56ac6a` | 可访问，以 R23 为基线的 F50 适配，只作参考 |
| LittleNineTails/airsim-mu300-6.18、LittleNineTails/airsim-voble-mu300 | 未读取 | **排除，待维护者决定**，见第 6 节 |
| kai-wu-cortex/airsim-mu300、dikeckaan/mu300-audio、dikeckaan/mu300-audio-firmware | 无 | 不可得（404） |

## 3. 发布签名

已核：r16、r23、r27 的 `SHA256SUMS` 均通过同一 `airsim-dev.pem`（RSA 3072）验签，已下载的文件与清单一致。

- 公钥**文件**的 SHA-256 为 `0ce703e76ea4b702194c54b90534d7127874bb38ecda17f7ed6b1add2d2cf1de`，与 R23、R31 发布说明一致。该值从 2026-10-31 的提交 `9fab022` 起就在项目历史中。
- R23 源码包 `fd43c46a…ba2c03` 的 `plugin/` 与 `d4cc2d7` 逐文件相同，只多出打包时生成的 `vendor/`。其 `AirSIM/` 等于 Agent 基线加该提交的补丁，同样只多 `vendor/`。
- R27 源码包 `241f553b…a04618` 的 `plugin/` 与 `9b1fa74` 逐文件相同，只多 `vendor/`。

签名能说明：清单由持有该私钥的一方签署，签署后文件未变，且 r16、r23、r27 使用同一密钥。

签名不能说明：签署者的真实身份（公钥与文件同渠道分发，没有独立信任根）、APK 由对应源码构建、代码安全、真机可用或第三方内容已获授权。R28–R31 与 `develop` 的提交不在上述签名范围内，只能依靠 Git 提交哈希。

## 4. 构建输入

锁定值见 `u30air/gateway/third_party/recovery.lock.json`。下表哈希均为本次实际计算，「恢复包」指 FaLao2011 `v0.1.0-r27` 的 `airsim-mu300-0.1.0-r27-recovery.tar.gz`（`e8dd71f5…0962950c`，255,085,983 字节，清单签名有效）。

### 4.1 5.4 音频

| 文件 | SHA-256 | 脚本原地址 | 可用地址 | 结果 |
|---|---|---|---|---|
| `airsim-audio-0.1.0-r16.tar.gz`（685,500 字节） | `5af9b2dd…0134af3` | 404 | [FaLao2011 r16](https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r16/airsim-audio-0.1.0-r16.tar.gz)、恢复包 | 匹配 |
| `airsim-audio-0.1.0-r16-sources.tar.gz`（617,113 字节） | `81bb1902…57646b64` | 404 | [FaLao2011 r16](https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r16/airsim-audio-0.1.0-r16-sources.tar.gz)、恢复包、R23 源码包 | 匹配 |
| `mu300-audio-5.4.tar.gz`（v1.0.5） | `8e2eb277…8b786e2b` | 两处均 404 | [FaLao2011 r12](https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r12/mu300-audio-5.4.tar.gz)、恢复包 | 匹配 |
| v1.0.5 `SHA256SUMS` | `42f991d7…5b02cf91` | 两处均 404 | [FaLao2011 r12](https://github.com/FaLao2011/airsim-mu300/releases/download/v0.1.0-r12/mu300-audio-v1.0.5-SHA256SUMS)、恢复包 | 匹配 |

r16 音频包已核内容：

- 24 个 `.ko`，vermagic 均为 `5.4.254-gb50db5b6224c SMP preempt mod_unload modversions aarch64`，哈希与包内 `abi-report.json` 一致，`manifest` 的 44 项全部通过。
- `KERNEL` 记录的配置摘要为 `1057cb97…ae6356b3`，与实施计划 3.2 节相同。
- 源码包内的 `mu300-audio/` 等于 `kai-wu-cortex/mu300-audio@53cbe6a` 依次应用 `guard-reservation.patch`、`startup-check.patch` 后的对应文件。
- `ctlset`、`pcmhost`、`mu300-hfp` 与 v1.0.5 包中的二进制相同。24 个模块均与 v1.0.5 不同，旧模块不可替代使用。
- 两个包都不含 DSP 固件。

仅为记录：978 项导入符号的 ABI 检查，以及 2026-11-01 在一台 U30 Air 上的短时双向通话。本次没有重新编译模块，也没有真机验证。

### 4.2 其余输入

| 输入 | 锁定值 | 可用地址 | 结果 |
|---|---|---|---|
| `alsa-lib-1.2.11.tar.bz2`、`alsa-utils-1.2.11.tar.bz2` | `9f3f2f69…`、`9ac6ca3a…` | 脚本原地址（alsa-project.org） | 匹配 |
| `mu300-audio-v1.0.5-source.tar.gz` | `e281c147…` | 脚本原地址（codeload，`ea03fba`） | 匹配 |
| `openwrt-packages-source.tar.gz` | `c4baab76…` | 脚本原地址（codeload，`4f35305`） | 匹配 |
| `mu300-linux-kernel-build-source.tar.gz` | `3bcc1c21…` | 脚本原地址（codeload，`c760e49`） | 匹配 |
| `alsa-lib-1.2.11-r1.apk` | `8a64a215…` | 仅恢复包 | 官方源现为 `6f010d64…`，**不匹配** |
| `alsa-utils-1.2.11-r1.apk` | `3c84a77d…` | 仅恢复包 | 官方源现为 `2b241557…`，**不匹配** |
| `mu300-update.legacy`、`.original` | `d2b45941…`、`cda543e8…` | `fetch-kernel-updater-fixtures.py` 原地址 | 匹配 |
| `linux.tar.gz`（系统配方 v2026.10.30.1） | `eda640c3…` | GitHub API tarball | 匹配 |
| `modules.tar.gz`（参考模块） | `01a29c85…` | dikeckaan/mu300-linux v2026.10.30.1 的 `mu300-kernel.tar.gz`（比对 GitHub 资产摘要）、恢复包 | 匹配 |
| `zte-b50db5b-preserved.tar.gz` | `e9ee612d…` | 仅恢复包 | 匹配 |
| 5.4 内核原始归档 | `857c5fd7…` | codeload（Enceka，`b50db5b`） | 匹配，`build-kernel.sh` 也接受此包 |
| `agdsp.bin`（6,291,456 字节） | `378ceea7…` | 脚本的两处地址均 404 | 见 4.3，未提取 |

`fetch-deps.sh` 在线运行会失败：ALSA apk 哈希不符，音频地址 404。`fetch-sources.sh` 只有音频源码一项地址失效。codeload 与 API tarball 由 GitHub 动态生成，将来字节可能变化，应保留本地副本。

Git 内的 `airsim-agent-base.tar.gz` 与 AirSIM 提交 `cc2ade3` 的导出内容相同，但不含 `module/avf-installerd` 和 `module/packaging`。`mu300-audio-f90c976.tar.gz`（`1a90700c…`）与 codeload 当前输出相同。

### 4.3 DSP 固件

- 恢复包列有 `out/firmware-backup/agdsp.bin`，6,291,456 字节。本次只记录名称与大小，没有读取或提取。**本地下载的恢复包因此含有该固件，不得上传或转发。**
- 按上游文档与快照原样的 `package-apk.sh`，R18 起的完整安装 APK 内置该文件，包元数据写为 `LicenseRef-Undocumented-DSP-Firmware`。本次没有下载 APK 核实。
- 上游写明未提供许可声明。`mu300-audio` 的 LICENSE 写明固件与厂商参数文件属于 Unisoc／ZTE，不在其许可范围内。
- 实施计划第 10 节要求不提交、不再分发。设备或所有者自行提供文件。

## 5. 许可与再分发

「可」表示许可文本允许在所列条件下再分发，前提是本 Fork 保持非商业用途。

| 组件 | 许可依据 | 本 Fork 再分发 |
|---|---|---|
| 网关（`u30air/gateway` 原创部分） | PolyForm Noncommercial 1.0.0，含两条 Required Notice | 可，仅非商业，须附许可与 NOTICE。NOTICE 不许可使用 AirSIM 名称、标志、签名密钥暗示官方认可 |
| AirSIM Agent 基线 `cc2ade3` 与补丁 | 同上。该提交是本分支祖先 | 同上 |
| mu300-audio 驱动、补丁、`.ko` | GPL-2.0（`kernel/COPYING`），源自 Unisoc／realme 发布的源码 | 可，分发二进制须同时提供对应源码 |
| mu300-audio 脚本与工具 | MIT，dikeckaan | 可，保留版权与许可声明 |
| mu300-linux | MIT，`kernel/patches/*.patch` 为 GPL-2.0 | 可，按文件区分。整包系统镜像另含多种组件，未审 |
| ZTE 5.4 内核源码 | GPL-2.0，树内另有触屏等固件 `.bin` | 源码以地址和哈希引用即可，本 Fork 不应提交整包 |
| `u30air/tests/hardware/fixtures/` 的两份内核编译配置 | GPL-2.0，取自 mu300-linux 发布的内核 | 可，仅作检查脚本的测试输入 |
| alsa-lib、alsa-utils | LGPL-2.1-or-later、GPL-2.0-or-later | 可，须提供源码与构建配方 |
| 网关 Go 依赖（8 个） | backoff、zeroconf 为 MIT，miekg/dns 与 golang.org/x/* 为 BSD 类 | 可，保留声明 |
| Agent Go 依赖 `damonto/euicc-go` v1.1.2 | MIT | 可，保留声明 |
| `contrib/airsim-mu300-5.4-power` | 源文件标 GPL-2.0-only，`sqc-5.4.patch` 修改 `GPL v2` 驱动 | 可，按 GPL。上游 `THIRD_PARTY_NOTICES.md` 未列出该例外 |
| shangjie1998 F50 适配 | **无顶层 LICENSE**。README 第 10 节称沿用上游非商业定位，`src/plugin`、`src/AirSIM` 自带 PolyForm 文本 | `overlay/f50` 等新增部分的授权不够明确。只作参考，复制前请作者确认 |
| `agdsp.bin` 与四个 DSP profile | 无许可声明，权利归 Unisoc／ZTE | **不可** |

GPL 模块与 PolyForm 程序放在同一 APK 中时，上游按独立组件分别标注许可。这种组合方式是否合适，发布前由维护者确认。

## 6. 6.18.67 与 LittleNineTails

导入时排除了两个二进制，所以当前 Git 内容没有分发它们。对应源码情况如下：

| 二进制 | 对应源码 |
|---|---|
| `audio-6.18.67.tar.gz`（25 个 `.ko`，`1b041a4e…`） | 25 个模块均能在已导入的 `mu300-audio-f90c976.tar.gz` 中找到 Kbuild 目标。其中 `snd-aloop`、`snd-dummy`、`snd-compress`、`snd-soc-core` 的 C 源码来自内核本体。构建脚本有，内核构建套件需另行生成 |
| `dsp-image.xor.gz`（对原厂 Image 的差异） | **导入内容不含完整对应源码**。只有 `ci/dsp-kernel.yml` 中的 DSP 预留补丁与步骤。其余部分靠引用：mu300-linux `e1e2b7f` 的补丁与配置（本地克隆中存在）、kernel.org 的 `linux-6.18.67.tar.xz`（可访问） |

未核：上述源码能否重建出这两个二进制。若将来分发它们，应先把完整对应源码一并归档。

来源事实：

- 6.18.67 配方由提交 `d69e902`、`b655348`（2026-12-16，作者标识为 `agent`）加入，并由 `f8caa8a`（2026-12-17，Merge PR #8）合入。上游文档把 PR #8 归于 LittleNineTails。PR 页面随原仓库 404，无法核对作者说明。
- LittleNineTails 两个仓库自 2026-12-29 起采用 MITNC-1.0（"MIT + NO CLAUDE"），其中对 Claude 保留权利。该事实由任务方提供，本次按要求没有打开两个克隆。
- 本次用 GitHub API 列出过这两个仓库的公开元数据（更新时间、Release 资产名与摘要），没有读取或下载仓库文件。
- 仍不确定：合入前的贡献适用何种条款、固定引用的提交 `fb7864d` 与 Actions 产物当时的许可、以及后来的许可变更是否影响已合入内容。本文不下结论。

## 7. 待维护者决定

1. 是否保留已导入的 `contrib/airsim-mu300-6.18` 及相关引用，以及能否用 Claude 继续修改它们。决定之前不扩展 6.18.67 路线。
2. 是否继续完全排除两个 LittleNineTails 仓库，或向作者取得书面说明。
3. 失效地址改指 FaLao2011 Release，还是另存一份不含 `agdsp.bin` 的依赖归档。两种方式都应保留哈希锁定。
4. ALSA apk 沿用恢复包中的旧字节，还是核对后改锁官方新构建。
5. 发布 APK 前确认 GPL 与 PolyForm 组件的打包方式，并用自己的签名密钥与名称。
6. 是否请 shangjie1998 为 F50 新增部分补充许可。

## 8. 对实施计划的更正

- 2.1 节称 hanxi-p 的 gateway、audio 仓库访问未成功，现均可访问，但它们是 fork，没有 Release。计划未列出的 FaLao2011 与 StarryGuli 才是主要来源。
- 2.1 节的 F50 `src/` 已核实存在，含 `plugin` 与 `AirSIM`。`upstream/r23` 只有一个 `META.md`，不是源码副本。
- 2.1 节的 `mu300-audio-firmware` 现为 404。
- 3.2 节以 R23 为基线，现由 [ADR 0001](adr/0001-gateway-baseline.md) 取代。R23 内核版本与配置摘要经 r16 音频包核对无误。
- 第 10 节只提到 PolyForm，实际还涉及 GPL-2.0、LGPL、MIT、BSD，以及第 6 节的 MITNC-1.0。
- 导入内容不能直接构建完整安装包：`package-apk.sh` 需要已排除的 `audio-6.18.67.tar.gz`，第 4 节的失效地址也须先处理。
