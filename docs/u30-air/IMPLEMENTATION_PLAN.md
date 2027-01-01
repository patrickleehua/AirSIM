# AirSIM U30 Air｜研究汇总与 Agent 工程交接计划

> 日期：2027-01-01  
> 仓库：https://github.com/patrickleehua/AirSIM  
> 开发分支：`feat/u30-air`（由 `main` 创建）  
> 文档状态：调研及实施规格，尚未实现或真机验收。  
> 项目性质：个人、非商业研究与维护；目标设备仅为本人拥有的 ZTE U30 Air 及本人获授权的 SIM。  
> 首要目标：在现有 AirSIM iOS 客户端基础上恢复并稳定维护 U30 Air 的 OpenWrt 通话网关，实现真实双向语音、短信与 iOS 来电。不要另写一套 App。

## 0. Agent 启动指令

1. 在 `patrickleehua/AirSIM` 的 `feat/u30-air` 工作，先检查工作树、HEAD、上游关系、现有项目约定（`AGENTS.md` 如有、`codex.md`、`claude.md`、`README.md`、`LICENSE`、已有测试及构建脚本）。
2. 不改 `main`，不 force-push，不自动同步或覆盖用户修改，不提交秘密或专有固件。完成小步提交，保持 upstream 可合并。
3. 先做来源审计和真实设备只读诊断，再选方案。不要根据设备名或 OpenWrt 版本猜测内核兼容性，不要直接刷机。
4. 以旧 R23 网关为参考，优先恢复可编译、可启动、可配对的最小实现；优先复用现有客户端和协议。对缺失源码、二进制、ABI 和授权逐项列证据。
5. **第一硬性里程碑不是 UI，也不是 CI，而是 U30 Air 上真实蜂窝电话双向有声。** 路径：本地网关 → 实机 PCM → iOS。
6. 不把模拟器、单元测试、响铃、拨号成功或 RTP/PCM 有帧等同于真机双向有声。每个能力标记 `not-tested / simulated / bench / real-device-pass / fail`。
7. 未获得用户许可不实施刷机、内核更换、NV 或分区写入、电话拨出或产生费用的测试、系统网络替换；不要为了绕过限制使用不安全的配置。
8. 仅作获授权的个人通信；不得扩展为批量拨号、号码池、公共中继或对外收费业务。禁止将该系统当作紧急电话的唯一来源。

## 1. 背景与范围

用户有中兴 U30 Air，目标是将其既有 SIM 卡变成 iPhone 的远端线路：iPhone 可拨打、接听、拒接、挂断、静音、DTMF、查看通话历史、收发短信；优先支持同一 Wi-Fi，再逐步验证异地连接、锁屏后台来电与推送。保留现有 OpenWrt、Nikki、移动网络及路由设置。用户有 Apple Developer/Xcode 相关经验，可自行签名 iOS 客户端，但是否具备 PushKit/APNs 生产权限仍须实测。

U30 Air 是基于 Unisoc T760 / UMS9620 的设备，与 ZTE F50/MU300 属于同一平台，但电池、电源、板级配置、音频路由、内核构建及固件均可能有差异。U30 Pro、U60 Pro 不是同一产品，不允许盲装它们的包。原生内置基带不等同于通用 USB Quectel 模组，不应直接采用 chan-quectel 或 ModemManager USB 声卡方案。

### 1.1 优先级

| 优先级 | 功能 | 必要条件 |
|---|---|---|
| P0 | 能力诊断、网关启动、可逆安装 | 确认机型、系统、内核、固件、服务冲突 |
| P0 | 局域网加密配对与状态同步 | 兼容官方 iOS；身份、鉴权、版本协商 |
| P0 | 蜂窝电话双向音频 | 原有 SIM 支持语音；真实双向有声、可安全挂断 |
| P0 | 收发短信 | 按卡槽定义、状态与实际结果验证 |
| P1 | 来去电状态、记录、DTMF、静音及错误恢复 | 不出现幽灵通话、串线、重复发送 |
| P1 | 锁屏及后台来电 | 自有签名、APNs/PushKit、Relay；记录前后台/退出区别 |
| P1 | 异地连接 | 经授权的私网或自托管 Relay，可靠性与鉴权实测 |
| P1 | LuCI、自检、升级、卸载及日志脱敏 | 可观测、可回滚 |
| P2 | 多内核适配、Apple Watch、VoBLE、优化 UI | P0/P1 稳定后按需验证 |

### 1.2 非目标

重写 Android/iOS App；自研新通信协议；批量通信；默认公网暴露管理或 PCM 端口；绕开 iOS/运营商权限；将 U30 Air 误认为通用 USB SIP 设备；一次性支持全部内核及型号；重做 OpenWrt 发行版。VoBLE 不因现有 Android 项目支持而自动视为 U30 Air 支持。

## 2. 调研证据与源码地图

下列为 2027-01-01 之前/当日的检索结果和本 Fork 的直接读取，可能随仓库变化而失效。链接可访问不等于完整、功能可用或许可允许重分发。所有可执行包均需从可信来源复核 SHA、签名及构建材料；未经确认的不执行。

### 2.1 第一方、核心与备份

| 项目 | 链接 | 作用及状态 |
|---|---|---|
| AirSIM 主项目 | https://github.com/kai-wu-cortex/AirSIM | 当日可访问。包含 iOS/watchOS、Android、AVF Agent、Relay、协议及测试；不等于包含 U30 Air 音频适配 |
| 用户 Fork | https://github.com/patrickleehua/AirSIM | 已读取 README/LICENSE，默认 main；在独立 feat/u30-air 开发 |
| AirSIM releases | https://github.com/kai-wu-cortex/AirSIM/releases | 可检索到未签名 iOS IPA；需要自行签名，不保证 TestFlight 可用 |
| 原 AirSIM MU300 网关 | https://github.com/kai-wu-cortex/airsim-mu300 | 搜索缓存中有内容，直接访问未成功，不能断言删除或私有；U30 Air 专门的 LuCI、Linux Agent、PCM 桥 |
| R23 发布文档（历史链接） | https://github.com/kai-wu-cortex/airsim-mu300/blob/main/docs/RELEASE_v0.1.0-r23.md | 搜索缓存记录兼容矩阵、发布包及私网配对；直接访问未成功 |
| F50 衍生网关 | https://github.com/shangjie1998/airsim-f50-openwrt | 仓库根可访问，README 明确将上游 R23 并入 src/ 并增加 overlay/f50/；仓库目录还有 upstream/r23、kbuild、parts、archive、build。src 子页未直接验证，必须克隆检查完整性 |
| F50 接手说明 | https://github.com/shangjie1998/airsim-f50-openwrt/blob/main/docs/%E6%8E%A5%E6%89%8B%E8%AF%B4%E6%98%8E.md | 2026-11-23 记录 F50 双向音频、配件包、自检、构建及内核适配；为作者测试记录，非本项目验收 |
| F50 gateway 备份线索 | https://github.com/hanxi-p/f50-airsim-gateway | GitHubHelp 用户索引有同类描述；直接访问及 releases 未成功，不保证可取 |
| F50 audio 备份线索 | https://github.com/hanxi-p/f50-airsim-audio | 索引描述 F50/U30 Air 5.4 音频驱动和工具；直接访问未成功 |
| F50 AirSIM Linux | https://github.com/hanxi-p/f50-airsim-linux | 根仓库可访问，系统/内核及板级配置可参考；不能据此断言已有可工作的通话包 |
| MU300 Linux | https://github.com/dikeckaan/mu300-linux | 底层系统及用户态工具、内核选择、设备识别、构建与系统恢复 |
| MU300 Linux Wiki | https://github.com/dikeckaan/mu300-linux/wiki | 支持设备、构建、内核、板级配置 |
| U30 Air 内核配置 | https://github.com/dikeckaan/mu300-linux/blob/main/kernel/u30air.fragment | U30 Air 与 F50 的内核配置差异 |
| MU300 音频固件线索 | https://github.com/dikeckaan/mu300-audio-firmware | 文档曾引用此仓库 v1.0；未验证当前可下载/授权，不要自动获取或重分发专有固件 |
| AirSIM 备份 | https://github.com/AMercyKiller/AirSIM-Revibe | 客户端/Relay 备用来源，核验许可、差异与版本 |
| AirSIM 备份 | https://github.com/chenlee86/airsim | 同上 |
| AirSIM 备份 | https://github.com/QAQqaz/airsim | 同上 |

早期对话提及的 “DSP GitHub 项目” 没有准确仓库 URL，**没有确认它的身份或备份**。本计划依赖已找到的 AirSIM/MU300 线索，不把它们冒充 DSP 原项目。

### 2.2 比较其他路线（研究资料，不是 U30 Air 直接安装包）

| 项目 | 链接 | 用途/排除原因 |
|---|---|---|
| SIM Anywhere | https://github.com/s-leeq/sim-anywhere | USB 模组+OpenWrt+iOS+HA，备份 README 提及 CallKit/通话及 VoWiFi；其旧版未运行时的来电唤醒未实现；原 janlay 仓库访问未成功 |
| 原 SIM Anywhere | https://github.com/janlay/sim-anywhere | 历史作者称 v1.5 有后台来电推送、自有 APNs；未验证该版备份 |
| OpenU60 | https://github.com/Yakultt-t/openu60 | ZTE U60 Pro 的 ODU/DSP/RTP 音频桥，硬件不同；iOS 客户端不在该仓库 |
| SimGo | https://github.com/myleo1/SimGo | EC20 + Asterisk + SIP，面向外置模组 |
| chan-modemmanager | https://github.com/koreapyj/asterisk-chan-modemmanager | OpenWrt 25.12/Asterisk，依赖 ModemManager 暴露语音与 USB ALSA；测试 RM500Q/EM05/EC25 |
| chan-quectel | https://github.com/yasserboutaleb/asterisk-chan-quectel | 移远/SimCOM VoLTE 驱动，外置模组路线 |
| MDD SIM Gateway | https://github.com/heyzg/mdd-sim-gateway | 自托管通用模组管理参考，不作为本项目范围 |
| PhoneLink | https://github.com/shellus/phonelink | 安卓端 WebRTC 通话参考 |
| AppleCase | https://github.com/Newchana/applecase | 安卓老人机桥接参考 |
| Vonode | https://vonode.cc/ | 自有节点与 App；官方文档明确不支持 OpenWrt，通话依赖 VoWiFi |
| Groundwire | https://apps.apple.com/us/app/groundwire-voip-sip-softphone/id378503081 | SIP 客户端，如未来另做标准 SIP 适配可使用 |
| Linphone / Flexisip | https://www.linphone.org/en/flexisip-sip-server/ | SIP/移动端 push 的参考，不与现有 AirSIM 私有协议等价 |

通用 SIP 方案不能解决本机底层音频不可用的问题。第一版维持 AirSIM 协议，暂不新增 SIP 转换。

## 3. 当前已知技术基线

### 3.1 官方主仓库（已直接读取用户 Fork README）

- Apps 发布基线：v0.9.12；Android build 160，iOS build 220。README 同时说明 main 有尚未发布的变更，故不能把源码与发布包视为同一版本。
- AVF Linux Agent：v0.4.7；Relay 标称 0.2.1。
- `iOS/`：SwiftUI、CallKit、PushKit、ActivityKit、Watch；最低 iOS 16.3、watchOS 10（以 Xcode 工程再次核验）。
- `module/module-agent/`：Go Agent（README 要求 Go 1.24），原为 Android AVF，不得直接假定可在 OpenWrt 上访问 U30 基带。
- `push-relay-worker/`：Node.js 20+ / Wrangler、Cloudflare Worker/KV/Durable Objects。
- `android-standalone/`：Android Telecom/Shizuku/媒体；与 U30 Air 独立。
- `docs/`、`tests/`：协议、配对、生命周期、测试，可作为跨端契约。
- 官方维护者 Relay 限定自有签名身份，不是供第三方使用的公共服务；自行签名需配置自有 Relay/APNs 等资源。
- 主仓库有电话、短信、VoWLAN、VoBLE、云端 Relay 能力；U30 Air 应逐项通过契约和实机复核，不能继承主仓库功能标签就宣称已支持。

### 3.2 原 U30 Air 网关 R23（检索缓存）

2026-11-08 发布说明标注开发预览，R23 新功能和完整安装包未完成真机验收，历史 R17 有重启和双向通话通过的作者记录。

| 项目 | 记录值 |
|---|---|
| 目标 | U30 Air / aarch64_generic，OpenWrt APK v3 |
| 基础镜像 | mu300-linux v2026.10.30.1 / OpenWrt 25.12.6 |
| 精确内核 | 5.4.254-gb50db5b6224c |
| 内核配置 SHA-256 | 1057cb97e0d2d7f26816e8bf7841faac1153833a01d4893cdc196b75ae6356b3 |
| 历史版本线 | R12 对应 10/31 前；R16 对应之后；不能代替 ABI 检查 |
| 安装包 | luci-app-airsim-0.1.0-r23.apk |
| 历史附件 | airsim-dev.pem、install.sh、airsim-mu300-0.1.0-r23-sources.tar.gz、SHA256SUMS、SHA256SUMS.sig |
| 配对/控制/PCM 默认端口 | TCP 8580/8581/8582（须从实际源码与配置核对） |
| Agent | Linux call agent + PCM bridge；同机 AT daemon 独占串口的设计 |
| 语音 | R23 历史说明有 8kHz mono PCM、VoWLAN/云端早期媒体、Tailscale 手动配对 |

历史包路径仅供核实： https://github.com/kai-wu-cortex/airsim-mu300/releases/tag/v0.1.0-r23 。不要执行缓存中的远程安装脚本，不盲信历史签名证书；先审计源码、发布附件、许可及校验材料。原始版本并非最新 iOS 客户端的已验证配套版本。

### 3.3 F50 的可迁移经验与限制

衍生仓库 README 记载主包以 R23 为基线，F50 真机验证版本 0.1.0.45-r23-any；6.18.60 双向有声；主包与音频配件包分离。它列出 5.4.254、6.18.60、7.3.1 三个 F50 档位，**不是 U30 Air 的兼容保证**。F50 的声卡示例为 sprdphone-sc2730，播放 hw:1,53、采集 hw:1,16；不要硬编码到 U30 Air。

值得复用的设计：独立音频扩展、内核 KREL 与 module vermagic 自检、配件完整性探针、离线构建和 SHA 校验、故障诊断、保持原 AT daemon 独占、可逆安装、LuCI 配对管理。文档列出的工具有 mu300-audio-dsp、mu300-voice、mu300-hfp、ctlset、pcmhost、amixer；具体源码、版本及许可必须核对。

`agdsp.bin` 与 DSP 场景 profiles (audio_structure、dsp_vbc、cvs、dsp_smartamp) 属于专有材料；需由用户从有权限的设备/厂商来源提供。不得在本分支提交、重分发、猜测重建或写入它们。F50 文档称缺固件时可能出现声卡注册成功但双向无声的情况。Legacy PCM 回退仅在其测试条件成立时有效。

### 3.4 本机实况仍未知

之前对话曾出现 OpenWrt 25.12.6 / armsr/armv8 / aarch64_generic / 6.12.112 包源信息；是否来自同一台 U30 Air、是否为实际运行内核均未验证。不能据此决定驱动或升级。

由用户连接路由器后执行以下**只读**检测，分享脱敏输出，不提交 IMEI、IMSI、ICCID、真实号码、Wi-Fi/SSH/APNs 凭据：

```sh
ubus call system board
uname -r
uname -m
cat /etc/openwrt_release
cat /etc/mu300/image-version 2>/dev/null
command -v mu300-device >/dev/null && mu300-device
cat /proc/asound/cards 2>/dev/null
cat /proc/asound/pcm 2>/dev/null
ls -l /lib/firmware/agdsp.bin 2>/dev/null
ls -l /dev/snd 2>/dev/null
command -v mu300-audio-dsp
command -v mu300-voice
command -v amixer
command -v apk
df -h
```

不主动查询真实号码/设备身份；日志仅保留机型、版本、能力、错误码。设备与用户确认后，才进入可回滚测试。若精确 ABI 匹配、驱动可用，先恢复旧方案；若不匹配，优先验证已有目标内核源码和配置、符号及板级资源，评估移植；禁止强制加载不匹配模块或默认更换内核。

## 4. 架构与协议

```mermaid
flowchart TD
  I["iOS / watchOS (existing upstream)"] -->|"Authenticated pairing/control + media"| G["AirSIM U30 Air gateway"]
  I <-->|"Optional own APNs + Relay"| R["Self-hosted relay"]
  R <--> G
  G --> T["Call state machine / SMS / identity / transport"]
  T --> M["Modem adapter / existing AT daemon"]
  T --> A["Audio adapter / ALSA / PCM"]
  A --> D["DSP firmware + board audio routing"]
  M --> S["Authorized personal SIM / carrier"]
  D --> S
  L["LuCI / diagnostics / package lifecycle"] --> G
```

- 协议兼容：从 Fork 的 iOS、Go、Relay 代码提取实际消息/schema：配对、设备/卡槽标识、状态、心跳、呼入呼出、DTMF、短信、媒体、错误、版本协商。建立 golden fixtures；不猜字段/端口，不先改官方客户端。
- 通话状态：incoming/outgoing/ringing/active/ending/ended/error（逻辑概念，实际枚举依源码），每次调用关联稳定 call_id/generation，幂等接听/挂断，拒绝过期事件；媒体生命周期严格跟随通话，避免串线与孤儿流。
- 音频：明确上下行 PCM 帧、采样率、编码、字节序、时序、抖动缓冲、时钟漂移、超时和关闭；以 R23/iOS 实际 codec 为准，不将 VoBLE G.711 与 VoWLAN PCM 当成相同格式；以真机实际听感和可复现统计验收。
- 网关优先局域网，远程方案视协议与自有签名推送能力通过后再开；默认最小监听范围和防火墙权限；不把原始 PCM/管理接口裸露公网。私网直连不自动等于 iOS 锁屏来电唤醒。
- LuCI：服务状态、已配对设备、连接方式、来电/短信设置、音频自检、版本、维护、日志脱敏；默认不显示或上传真实号码、短信正文、音频、密钥。避免抢占现有 AT 串口、网络服务和现有代理；不做不必要的 OS 改造。
- 设备接口与平台层拆分：业务只接触 modem/audio adapter；驱动依具体内核、机型和能力探测选择。未知 ABI fail closed；禁用不支持项。

## 5. 仓库结构（在已有 AirSIM Fork 增量建设）

不移动既有 iOS/Android/module/Relay 目录，优先遵循项目已有约定；以下是建议新增结构，源码审计后可调整并写 ADR：

```text
AirSIM/
├── iOS/                        # upstream retained
├── android-standalone/         # upstream retained
├── android/                    # upstream retained
├── module/                     # upstream retained
├── push-relay-worker/          # upstream retained
├── u30air/
│   ├── README.md
│   ├── upstream/
│   │   ├── manifest.lock       # source URL, ref SHA, license, hash, retrieval date
│   │   └── patches/            # only permitted, provenance-tracked upstream changes
│   ├── gateway/
│   │   ├── protocol/
│   │   ├── telephony/
│   │   ├── messaging/
│   │   ├── media/
│   │   └── relay/
│   ├── hardware/
│   │   ├── modem/
│   │   ├── audio/
│   │   ├── dsp/                # interfaces/docs, no proprietary blobs
│   │   └── kernels/            # compatibility manifest and source/build inputs
│   ├── openwrt/
│   │   ├── luci-app-airsim/
│   │   ├── procd/
│   │   └── packages/
│   ├── scripts/                # doctor, installer, uninstaller, build
│   └── tests/
│       ├── protocol/
│       ├── integration/
│       └── hardware/
├── docs/
│   └── u30-air/
│       ├── IMPLEMENTATION_PLAN.md
│       ├── SOURCE_INVENTORY.md
│       ├── COMPATIBILITY.md
│       ├── TEST_REPORT.md
│       └── adr/
└── .github/workflows/          # fork-scoped build/test jobs
```

Do not create redundant skeleton directories solely to match this tree. Use actual upstream code first and record any necessary structure changes.

### 5.1 Git rules

- Branch: feat/u30-air; base: user fork main. Keep upstream remote and pinned commits; no unsolicited upstream PRs. In a clean checkout:
```sh
git clone https://github.com/patrickleehua/AirSIM.git
cd AirSIM
git fetch origin feat/u30-air
git switch --track origin/feat/u30-air
```
  If branch already exists locally, switch to it normally. Do not overwrite user's remote config. Inspect base divergence before future upstream sync; do not merge main automatically.
- Work branches may fork from feat/u30-air per assigned component; report diff/commit and integration status. Avoid concurrent modifications to the same protocol, hardware, packaging and iOS files; contract changes require reviewer agreement.
- Manifest inventory: source URL, exact commit/object, retrieved date, branch/tag, license/notice, origin path, included/excluded files, hash, modifications, test status. Deleted/inaccessible assets mark as unavailable; don't invent source.
- Keep license and attribution including Required Notice and third-party notices; verify compatibility of each imported component. Record decision in ADR before importing. Do not mix incompatible code or proprietary blobs.
- Use small reviewable commits, e.g. docs(u30air), test(u30air), feat(u30air), fix(u30air). Generated release binaries not committed by default. No force update, no change to main.

## 6. Task DAG and deliverables

| ID | Task | Dependencies | Concrete output & gate |
|---|---|---|---|
| T00 | Fork/source audit | none | SOURCE_INVENTORY.md + locked provenance; source completeness, missing material, license checks |
| T01 | U30 Air diagnostics | none, requires user device | COMPATIBILITY.md: exact kernel/arch/image/ALSA/DSP/daemon; read-only doctor output; no personal identifiers |
| T02 | Protocol contract | T00 | iOS current vs R23 compatibility table, fixtures, current/old version handling; existing client unchanged unless evidence requires |
| T03 | Runtime build | T00,T01 | Build reproducible ARM64 gateway with tested procd start/stop, no audio assumption, no network takeover |
| T04 | Modem adapter | T01,T03 | mock-backed call/SMS state tests, correct single ownership and SIM selection; no paid calls without user approval |
| T05 | Audio driver/bridge | T00,T01,T03 | capability probe, exact ABI source/build evidence, conservative adapter; real-device loopback and authorized call checks; no proprietary blobs |
| T06 | iOS LAN integration | T02,T04,T05 | compatible pairing, incoming/outgoing call, actual bidirectional audio and SMS verified |
| T07 | LuCI + package lifecycle | T03,T04,T05 | .apk with dependency manifest, diagnostics, install/upgrade/uninstall/recovery, no existing config regressions |
| T08 | Remote/push | T02,T06 | own Relay/APNs, authenticated remote path, locked/background and cold-state test cases; no maintainer service credentials |
| T09 | Regression/reliability | T06,T07,T08 | TEST_REPORT.md with environment and independent test outcomes; stability + network coexistence |
| T10 | Release | T09 | versioning, build inputs, SHA256, signatures where available, release notes + tested compatibility matrix; only authorized redistributable artifacts |

Parallelizable: source audit + device diagnostics + contract extraction. Audio work must not wait for UI. Once adapter interfaces are fixed, LuCI/package work and tests may proceed independently. Do not let implementation agents report a simulated or review-only gate as complete.

Suggested roles if owner uses multiple Agents: owner/integrator; upstream/protocol engineer; OpenWrt/embedded engineer; QA/release reviewer. The embedded role owns kernel compatibility; separate reviewer validates acceptance evidence; integration owner resolves contract changes and branch merges.

## 7. Implementation and milestone estimates

These are engineering estimates, not measured hours or promised completion times. Assume available upstream source, noncommercial project and access to working U30 Air.

| Phase | Estimate | Exit condition |
|---|---|---|
| Discovery / source audit + diagnostics | 0.5–1 day | exact ABI + provenance map + selected path |
| Recover on original supported kernel | 1–3 days total for basic PoC | install and true two-way audible call, no reflash assumption |
| New kernel audio adaptation | 5–15 days if needed | exact target modules and real-device audio; re-implementing drivers can exceed estimate |
| Stable personal use | ~1–2 weeks with working driver | daily-use tests, restore/reconnect, no network damage |
| Community-quality release | ~2–4 weeks with working driver | repeatable package/CI, docs, matrix, acceptance evidence and license review |

### Milestones

- v0.1 PoC: single confirmed U30 Air kernel, local pairing, actual audible phone call, SMS.
- v0.2: stable audio/modem adapter, capability probing, ABI guards and recovery.
- v0.3: remote connection and own Relay/APNs background call after LAN pass.
- v0.5: LuCI management, signed or checksum-verified package, install/upgrade/uninstall, reproducible release.
- v1.0: defined real-device acceptance matrix fully satisfied, including long-running reliability. Do not label the project stable before this.

Difficulty concentrates in DSP/ALSA routing and kernel ABI. The rest is conventional software engineering. An exact new kernel port may take longer than 2–4 weeks; if no lawful source and workable driver exist, stop and report blocker rather than invent implementation. A known-compatible boot/image may provide a fallback only with user approval and recovery plan.

## 8. Acceptance and test plan

Write TEST_REPORT.md with date, hardware model, exact kernel/image, build SHA and iOS version/build, transport mode, step, expectation, actual result, sanitized logs and test state. Synthetic tests and real-device tests must be separated. Tests making paid calls or sending SMS require user's authorization; test only owned/authorized numbers. Never use emergency numbers. Do not record audio or SMS content without explicit permission.

| Area | Required verification |
|---|---|
| Build | clean build ARM64, reproducible documented toolchain; dependencies and checksums; no secret/proprietary blob in repository or output |
| Driver guard | correct and wrong ABI tests, missing firmware/config graceful failure, unknown kernel refused; no force-load |
| Local pair | approved pairing, stale code rejected, unauthorized access denied, unpair revokes, re-pair/reboot retained as designed |
| Calls | outgoing + incoming, accept/reject/hangup either end, mute, DTMF, unanswered, busy/error, expired events; actual audible audio in both directions and clean release |
| Audio | 3 short calls each direction; one >=5-minute authorized call; two-way audible, no persistent one-way audio, measure latency/jitter/underrun/frame counters and no retained raw audio |
| SMS | send/receive test text on authorized number, actual status vs submission, duplicates, retries, reboot and card attribution; do not record personal SMS contents |
| Transport | LAN disconnect/reconnect, Wi-Fi change, stale session cleanup; optional private/remote path tested separately; no unsupported live switching claim |
| iOS | foreground, locked, background, app terminated/force-quit tested separately; true incoming CallKit via own APNs/PushKit if supported; record limitations, not guarantee unsupported cold state |
| Coexistence | before/after network access, existing route/firewall, DNS, Nikki process and configuration, SIM data connectivity; reboot; no unexpected changes |
| Reliability | 24–72h supervised idle/run target; no process crash/leaked call or audio resources, recover from known disconnects, sensible battery/CPU observations |
| Lifecycle | install, duplicate install, upgrade, rollback, uninstall with existing config preserved; invalid/untrusted package rejected |
| Security | authentication replay/wrong identity checks, no unauthenticated control/media; no sensitive values in log/CI/artifact; restrict management listeners and permissions |

Suggested acceptance thresholds are starting targets, not established measurements. Record actual audio quality and resource metrics before choosing numeric SLA. No claim of perfect lock-screen support or all-kernel support.

## 9. Build / deployment safeguards

- Use OpenWrt APK v3 for target image, not Android APK; confirm target packages, libc/architecture, kernel configuration and supported dependencies. Toolchain images pinned; CI builds/tests on fork branch; no automated publishing to public releases until owner reviews.
- Kernel-dependent parts isolated from portable gateway; metadata includes exact uname -r/vermagic and tested board ID; verify firmware identity locally only. No downloading external binaries in a privileged install step unless explicitly trusted/reviewed; never use unsigned or unverified remote scripts.
- procd lifecycle, bounded retries/backoff, no competing daemon opening AT or audio ports, authenticated local endpoints and health checks. No network firewall rewrites by default.
- Install plan first, dry-run where possible; backup relevant configs with restrictive permissions; maintain allowlist of owned paths; on failure roll back owned files/services only. No writes to NV, calibration, IMEI, bootloader, Android slot or partitions. Kernel/firmware changes require separately approved backup/recovery and exact target documentation.
- iOS: prefer original IPA from trusted releases or Xcode source build; own Team/Bundle ID/profiles/App Groups/entitlements as appropriate. Unsigned full (Watch) and sideload (without Watch) variants need signing of all included components. Self-signing alone is not proof of working push. Do not reuse maintainer's Bundle ID/APNs or production relay. Relay credentials live in operator's secret store; CI never prints or bundles them.
- Do not persist PCM audio in logs, avoid retaining PII, restrict SMS storage access and define retention. Use own numbers, authentication and least privilege for testing. Never present or enable emergency/public calling use.

## 10. Licensing and public project limits

The user fork's LICENSE was directly checked: PolyForm Noncommercial 1.0.0. This is source-available, not OSI open source. For this work, only personal noncommercial research/experimentation without anticipated commercial application is in scope. Preserve notices and license, review each imported project separately; no commercial product, commercial service, monetization, or rebranding as official/authorized. Redistribution must comply with original and third-party license terms; proprietary Unisoc/ZTE firmware/profiles should not be checked in or redistributed. If future commercial plans arise, stop and get necessary rights independently. Use only own/authorized SIM and hardware, no unlawful telecom access or third-party relay services; consult applicable carrier terms and local law before deploying beyond personal experiments.

## 11. First Agent output (required before invasive work)

Return one concise engineering report with:

- Current branch and exact commit base, working tree status, repo license and relevant existing instructions.
- Source inventory: which repositories were actually fetched, exact commits, missing files, actual import scope and license, R23 source completeness; no assumed recoverability.
- Device evidence (or explicit user action needed): run read-only doctor; identify kernel and proven driver path, not guessed from previous conversation.
- Decision: reproduce R23 baseline vs port to current kernel, rationale, estimate and risks; no flash changes.
- Protocol compatibility findings and minimal PoC commits; acceptance evidence with test status labels.
- Blockers/actions: request user provide authorized firmware or real device outputs if missing, ask approval for changes with system impact or chargeable tests.

A successful end state is not a prettier dialer: it is an independently maintainable, auditable U30 Air OpenWrt gateway compatible with existing AirSIM clients, with truthful documented hardware compatibility and repeatable packaging.

## 12. Useful direct documentation links

- https://github.com/patrickleehua/AirSIM/blob/main/README.md
- https://github.com/patrickleehua/AirSIM/blob/main/LICENSE
- https://github.com/kai-wu-cortex/AirSIM/tree/main/iOS
- https://github.com/kai-wu-cortex/AirSIM/tree/main/module/module-agent
- https://github.com/kai-wu-cortex/AirSIM/tree/main/push-relay-worker
- https://github.com/kai-wu-cortex/AirSIM/blob/main/docs/manual-ip-pairing.md
- https://github.com/kai-wu-cortex/AirSIM/blob/main/docs/self-hosted-tls-direct.md
- https://github.com/dikeckaan/mu300-linux/wiki/Kernels
- https://github.com/dikeckaan/mu300-linux/wiki/Building-from-Source
- https://github.com/shangjie1998/airsim-f50-openwrt/tree/main/src
- https://github.com/shangjie1998/airsim-f50-openwrt/tree/main/upstream/r23
- https://polyformproject.org/licenses/noncommercial/1.0.0/

Where any link fails, record the access failure and stop treating it as an available build dependency; do not confuse search snippets with actual source.
