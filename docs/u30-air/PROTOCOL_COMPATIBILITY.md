# U30 Air 网关与当前 iOS 客户端的协议兼容性（T02）

日期：2027-01-01。本文只有源码审阅和本机模拟结果，**没有任何真机结果**。

结论：当前 iOS App 无需改动，即可在局域网内与导入的 R31+develop 网关（`8481a32`）配对、控制通话、传输双向 PCM 并收发短信。手动 IP 配对可以直接用于 PoC。开始前必须先校准 U30 Air 的时钟。另有五处网关差异，建议在 PoC 前或 PoC 中修复，都不需要改 iOS。

## 对照对象与证据等级

| 项目 | 内容 |
|---|---|
| iOS | 本分支 `iOS/`，即 v0.9.12 加 `main` 未发布改动（含 `34c049b`） |
| 网关 | `u30air/gateway/{cmd,internal}`，程序名 `airsim-mu300d` |
| Agent | `module/module-agent@cc2ade3` 加 `patches/AirSIM-mu300.patch`。`third_party/airsim-agent-base.tar.gz` 与该提交逐文件一致 |
| `源码` | 已对照两端源码，未运行 |
| `模拟` | 已由 `u30air/tests/protocol/` 执行：真实 iOS 源码编译为 macOS 程序，经回环 TCP 连接真实网关和 Agent。基带和 DSP 为模拟 |

下文路径省略前缀：`iOS:` 指 `iOS/AirSIM/`，`GW:` 指 `u30air/gateway/`，`AG:` 指打补丁后的 `module/module-agent/`。Agent 行号以打补丁后的文件为准。

## 分项结论

| 领域 | 结论 | 证据 | 对 PoC 的影响 |
|---|---|---|---|
| Bonjour 发现 | 兼容（源码） | 通话服务 `_airsim-vowlan._tcp`：`GW:cmd/airsim-mu300d/main.go:211` 与 `iOS:VoWLANController.swift:226,918`。配对服务 `_airsim-pair._tcp`，TXT 为 `v/session/key/expires`：`main.go:457` 与 `iOS:SamsungPairingClient.swift:106,284` | 组播未测。OpenWrt 上可能与其他 mDNS 程序共用 5353 端口，不通时改用手动 IP |
| 手动 IP 配对 | 兼容（模拟） | `GET /pair/v1/info`、`POST /pair/v1/claim`：`main.go:503,514` 与 `SamsungPairingClient.swift:521,586`。默认端口 8580、8581、8582：`GW:cmd/airsim-mu300d/management.go:37` | PoC 首选。填 LAN IP 和配对端口 8580 |
| 六位码与密钥派生 | 兼容（模拟） | X25519、HKDF-SHA256（salt 为会话 ID，info 为 `AirSIMPair/v1:`+六位码）、AES-GCM（AAD 为会话 ID）：`GW:internal/pairing/session.go:53,92` 与 `iOS:SamsungPairingCrypto.swift:26` | 错码拒绝，正确码只能用一次，窗口 120 秒 |
| 配对回执 | 兼容（模拟） | `AIRSIM-PAIR-ACK1`：`GW:internal/pairing/acknowledgement.go:13` 与 `iOS:E2EPairing.swift:108`。`AIRSIM-DIRECT1`：`main.go:615` 与 `SamsungPairingClient.swift:38` | 本地模式和云端模式的注册都能完成 |
| 两端时钟 | **兼容但有限制**（模拟） | 见 G1 | 前置条件，不满足则无法配对 |
| 请求鉴权 | 兼容（模拟） | 规范串为 `METHOD\nPATH?QUERY\nSHA256(body)\nTS\nNONCE`，HMAC-SHA256，base64url：`GW:internal/gateway/gateway.go:127-164` 与 `iOS:VoWLANAuth.swift:57`。四个 `X-AirSIM-VoWLAN-*` 头：`gateway.go:200-206` 与 `VoWLANController.swift:1514` | 时间窗 ±30 秒，nonce 保留约 61 秒。请求体上限 32 KiB |
| 路由白名单 | 兼容但有限制（模拟） | `gateway.go:165-182`。iOS 会用到而网关拒绝的共七个：`debug`、`debug/clear`、`feedback`、`calls/audio/record`、`push/register`、`push/mode`、`sms/clear-module` | 不影响局域网通话和短信。缺少 iOS 端诊断快照，推送刷新见 Relay 一节 |
| 健康与能力字段 | 兼容（模拟） | `gateway.go:221-235` 与 `VoWLANController.swift:146-173`。签名证明 `AIRSIM-HEALTH1`。拨号要求 `canonical_call_ids=true`：`iOS:AppModel.swift:454` | Agent 停止时网关仍返回 `ok:true`，但 `canonical_call_ids=false`。App 会显示在线却无法拨号，应先查 Agent |
| 状态与事件 | **兼容但有限制**（模拟） | 长轮询 `/api/events`、`/api/calls/events`：`AG:calls.go:535,593` 与 `iOS:AirSIMAPI.swift:119,134`。Go 纳秒时间可被 iOS 解码 | 见 G2。局域网没有推送，App 未运行时收不到来电 |
| 通话身份 | 兼容（模拟） | `id` 与 `android_id` 同为 `mu300-<uuid>`：`AG:mu300_calls.go:74`。iOS 以 `android_id ?? id` 为键：`iOS:LocalDeviceDirectory.swift:518`。`call_uuid`、`generation` 只用于推送来电映射：`AG:mu300_resolve.go:17` | 局域网来电由 iOS 本地生成 CallKit UUID |
| 拨号、回执、幂等 | **兼容但有限制**（模拟） | `AIRSIM-DIAL1`：`gateway.go:328` 与 `VoWLANAuth.swift:225`。`AIRSIM-OPERATION1`：`GW:internal/gateway/operations.go:13` 与 `VoWLANAuth.swift:206`。操作记录落盘，同一 ID 不重复拨号：`AG:mu300_operations.go:88` | 正常拨号可用，结果不明时见 G3 |
| 接听、拒接、挂断 | 兼容（模拟） | `AG:mu300_calls.go:238-418` 与 `AirSIMAPI.swift:286-327` | 过期 ID 被拒绝，重复挂断无副作用。iOS 控制请求 8 秒超时，真机 `ATA` 耗时未测 |
| DTMF、静音 | 兼容（DTMF 模拟，静音源码） | `AT+VTS`：`AG:mu300_calls.go:288`。静音时 iOS 自行发送零样本，`AT+CMUT` 的失败被忽略：`AppModel.swift:5998-6001` | 真机需确认取消静音后 `AT+CMUT=0` 生效，否则会单向无声 |
| PCM 握手 | 兼容（模拟） | `AIRSIMVWL1 ts nonce sig\n`，应答 `AIRSIMREADY`：`gateway.go:383-447` 与 `iOS:AudioSessionController.swift:154,1071`。网关不声明 `call_scoped_pcm_version`，iOS 因此使用 V1：`AppModel.swift:4820` | 一次只允许一个 PCM 会话 |
| PCM 格式 | 兼容（模拟） | 8 kHz、单声道、s16le、每帧 320 字节（20 ms）：`GW:internal/audio/session.go:18` 与 `AudioSessionController.swift:1059,1457` | 已核对双向样本值，未核对听感 |
| PCM 关闭与重连 | 兼容但有限制（源码） | 任一方向结束即整体关闭，没有半关闭：`gateway.go:451-455`。iOS 也不发半关闭。10 秒无上行则断开：`GW:internal/audio/session.go:198` | iOS 每次握手最多等 8 秒（`AudioSessionController.swift:1217`），网关最多给 DSP 18 秒（`gateway.go:432`）。DSP 启动若稳定超过 8 秒将一直连不上，T05 须实测 |
| 接通前音频 | 未验证 | 授权和 `AIRSIMEM1` 两端一致（源码），模拟只到 `202` 等待状态。`GW:internal/gateway/early_media.go:135,153` 与 `AudioSessionController.swift:123` | 不是 PoC 前提。失败时 iOS 继续播放本地等待音 |
| 短信收取与确认 | 兼容（模拟） | `/api/sms`、`/api/sms/ack`：`AG:mu300_sms.go:298` 与 `AppModel.swift:4344-4365` | 依赖固件提供 `/etc/mu300/sms-pool` 或 `/etc/e5-sms`，须在设备上确认 |
| 短信发送与选卡 | **兼容但有限制**（模拟） | 卡账户固定为 `"0"`：`AG:mu300_sms.go:422`。1 至 70 个字符，不支持表情，不拆分长短信：`AG:mu300_sms.go:356-361` | 可用，见 G4、G5、G6。长短信会被明确拒绝 |
| 靠近配对（`fe6312e`/`34c049b`） | 不支持，可降级（源码） | 需要 BLE 广播、`/pair/v1/nearby/*` 和 `near` 能力：`SamsungPairingClient.swift:811-857`。网关均未提供 | 用六位码配对即可，无需实现 |
| 按线路归档短信（`34c049b`） | **不兼容**（模拟） | 见 G4 | 收到短信后不能直接回复，须先手动选卡 |
| 短信端到端加密 | 不支持，可降级（源码） | 网关不声明 `e2e_sms`，iOS 便不发送密钥：`SamsungPairingClient.swift:535` | 只涉及云端短信 |
| 通话记录的卡槽与接通时间 | 兼容但有限制（源码） | `AG:calls.go:16-27` 没有 `slot_index`、`connected_at`，iOS 视为可选：`APIModels.swift:83-91` | 显示“SIM 未记录”，不影响通话 |
| 错误码 | 兼容但有限制（模拟） | `{"error":...}`：`AG:main.go:788` 与 `AirSIMAPI.swift:546`。网关自身错误为纯文本，iOS 只显示状态码。配对 410 表示过期，401 表示拒绝 | 见 G3、G5 |
| 版本协商 | 兼容（模拟） | 只有协议号 `1` 和能力字段，不比较 App 版本号。可选接口返回 404 时 iOS 降级：`AirSIMAPI.swift:47-54` | R31 缺少的新能力不会导致解码失败 |

## 差异与最小网关修复

G2 至 G6 的修复已在仓库外的 Agent 副本上试验，对应测试全部转为通过。正式实现由集成负责人安排。

### G1 时钟偏差导致无法配对（前置条件）

- 现象：iOS 用手机时间判断 `expires_at`（`SamsungPairingClient.swift:210,234,569`）。设备时间慢超过 2 分钟时，Bonjour 中看不到设备，手动配对直接报“已过期”。自动发现配对不保存时钟差，此后两端相差超过 30 秒，所有请求返回 401。手动配对会保存时钟差（`SamsungPairingClient.swift:514`）。
- 这种情况发生过：`GW:docs/PAIRING_COMPATIBILITY_FIX.md` 记录一台 U30 Air 慢约两小时。
- 修复：诊断脚本检查 NTP。LuCI 打开配对窗口时用浏览器时间对比设备时间，相差超过 30 秒就拒绝并提示校时。

### G2 长轮询只有两个名额

- 现象：`AG:stability.go:19` 全局只允许两个长轮询，一台 iPhone 恰好占满（`AppModel.swift:3340`、`LocalDeviceDirectory.swift:465`）。第三个请求立即得到 503。iOS 随即把设备标为未验证并退避重试（`LocalDeviceDirectory.swift:492-503`），其间不能拨号。
- 触发条件：第二台 iPhone 同时在线，或手机无声断开 Wi-Fi 后马上重连（旧请求最长保留 25 秒）。
- 修复：在补丁中把 `defaultLongPolls` 从 2 改为 8。修复前 PoC 只用一台 iPhone。

### G3 拨号结果不明时返回 409

- 现象：`ATD` 已发送但 10 秒内未在 `CLCC` 中确认时，Agent 返回 409（`AG:calls.go:683-684`、`AG:mu300.go:225-237`）。iOS 只在 5xx 或网络错误后查询签名回执（`AirSIMAPI.swift:262-267`），于是按普通失败结束界面。
- 风险：电话若随后接通，iOS 不会显示这通呼出电话（`AppModel.swift:806`），用户也无法在 App 内挂断。出现概率低，但可能产生话费。
- 修复：该操作的记录为 `unknown` 时返回 502，明确未执行的拒绝仍返回 409。iOS 会改为提示“结果尚未确认”，且不重拨。
- PoC 提示：看到“已发送，但尚未确认”时，先在 LuCI 确认没有通话，再重试。

### G4 短信线路与 SIM 列表对不上

- 现象：收到的短信固定标为 `SIM 1`（`AG:mu300_sms.go:102`、`AG:mu300_sms_native_json.go:75`），SIM 列表却是“MU300 当前 SIM”且没有 `slot_index`（`AG:mu300_sim_roster.go:92`）。iOS 无法匹配（`SMSConversationPresentation.swift:98-118`），回复前必须手动选卡（`PhoneViews.swift:2096`）。选卡后，回复还会归入另一个会话。
- 修复：列表标签改为 `SIM 1`，并在短信中附带与列表一致的 `sim_number`。号码未知时两边都省略。换卡后的旧短信不能写入新号码，应在首次读到短信时保存号码。

### G5 通话中发短信的错误提示有误

- 现象：iOS 按原文识别错误（`SMSConversationPresentation.swift:317-326`）。带卡账户时，Agent 返回的是另一句（`AG:mu300_sms.go:454`）。短信并未发出，iOS 却提示“发送未确认，请核实收件方”。
- 修复：改用 iOS 已识别的 `finish calls before sending SMS; unknown call state blocks submission`。同一路径上的 SIM 错误也改为中文，iOS 会原样显示。

### G6 两分钟内重复的短信被当作已发送

- 现象：向同一号码再次发送相同内容时，Agent 返回 `sent:true` 但不提交（`AG:mu300_sms.go:387-390`）。iOS 不会自动重发短信，所以第二次请求来自用户操作。
- 这是网关有意的防重发设计，已有三项测试固定该行为，是否更改需要集成负责人决定。
- 建议：保留不重发，但返回中文错误“两分钟内已发送过相同内容，本次未发送”。

## 固定基线之后的四个 Agent 提交

| 提交 | 网关已有 | 仍缺少 | 局域网 PoC |
|---|---|---|---|
| `88c71ff` 纯本地模式与心跳诊断 | 手动心跳和禁止 Relay 重定向已独立实现（`AG:mu300_heartbeat.go`、`AG:push.go:859`） | `local_mode*.go` 与 `relay_egress.go` 的出网闸门 | 不需要。iOS 不调用该接口，使用本地模式配对即可 |
| `f044496` 小组件与通话生命周期 | 心跳和健康检查中的 `battery`，由 `AG:mu300_battery.go` 读取设备电量 | 只有读取安卓电量的部分 | 不需要，那部分不适用于本设备 |
| `82bd5f6` 短信来源身份 | 完整，包括 `agent_id` 和自动注册时保留设备身份（`AG:push.go:353-360,646`） | 无 | 无影响，只涉及 Relay |
| `bcbe378` SIM 显示与云端接听 | 完整，包括 `signal_observed_at_ms` 和 Relay 通知识别（`AG:cloud_call.go:71`） | 无 | 无影响 |

因此局域网 PoC 不需要升级 Agent 基线。

## 云端 Relay（局域网之后，T08）

仅审阅源码，未连接任何 Relay。

- 心跳声明 `command_routing_version:1`、设备身份、SIM 列表和电量，字段与当前 Worker 一致（`AG:push.go:758`，`push-relay-worker/src/index.mjs:1625`）。拨号和短信支持 `sim_account`。
- 锁屏或 App 被结束后的来电只能依赖 Relay 和 APNs，局域网路径不提供。
- 网关拒绝局域网的 `push/register`。云端模式下 iOS 会约每 30 秒重试一次（`iOS:VoIPPushController.swift:1319-1346`），Push token 更新也无法经局域网写入 Agent。T08 应开放该接口，并复用配对时的字段清理（`GW:cmd/airsim-mu300d/main.go:635`）。
- 云端短信只带 `sim_slot`，G4 在云端同样存在。
- Watch 直连 v2 不在本次测试内。

## 测试

```sh
./u30air/tests/protocol/run.sh                    # 已知差异只报告，其余必须通过
PROTOCOL_STRICT=1 ./u30air/tests/protocol/run.sh  # 已知差异也算失败
./u30air/tests/protocol/run.sh --update           # iOS 协议有意变化后更新夹具
```

- `fixtures/ios-client.json` 由 iOS 源码生成，密钥、号码和内容均为虚构。在 macOS 上，每次运行都会核对夹具是否仍与 iOS 源码一致。没有 `swiftc` 时只运行 Go 夹具测试。
- 网关测试通过 Go overlay 加载，不向 `iOS/`、`module/` 或 `u30air/gateway/` 写文件。
- 试验修复时，将 `PROTOCOL_AGENT_TREE` 指向已打补丁的 Agent 目录。
- Watch、接通前音频和主叫号码已有各自的测试向量，这里没有重复。

2027-01-01 在 macOS 上的结果：普通模式通过，用时约 24 秒，报告上述六处差异。严格模式按预期失败，失败项只有这六处。

## 仍须真机确认

时钟同步、mDNS、DSP 启动时间、`ATA` 与 `AT+CMUT` 的实际行为、短信存储位置、双向听感，以及 Wi-Fi 断开重连。
