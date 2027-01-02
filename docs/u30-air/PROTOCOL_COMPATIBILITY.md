# U30 Air 网关与当前 iOS 客户端的协议兼容性（T02、T04）

日期：2027-01-02。本文只有源码审阅和本机模拟结果，**没有任何真机结果**。

结论：当前 iOS App 无需改动，即可在局域网内与导入的 R31+develop 网关（`8481a32`）配对、控制通话、传输双向 PCM 并收发短信。手动 IP 配对可以直接用于 PoC。开始前必须先校准 U30 Air 的时钟。T02 发现的六处差异（G1 至 G6）都已在网关修复，不需要改 iOS。2027-01-02 合并上游 v0.9.13 后复测，结论相同，新增的自建 Relay 扫码配置和短信加密也已支持。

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
| Bonjour 发现 | 兼容（源码） | 通话服务 `_airsim-vowlan._tcp`：`GW:cmd/airsim-mu300d/main.go:211` 与 `iOS:VoWLANController.swift:226,918`。配对服务 `_airsim-pair._tcp`，TXT 为 `v/session/key/expires`：`main.go:460` 与 `iOS:SamsungPairingClient.swift:106,284` | 组播未测。OpenWrt 上可能与其他 mDNS 程序共用 5353 端口，不通时改用手动 IP |
| 手动 IP 配对 | 兼容（模拟） | `GET /pair/v1/info`、`POST /pair/v1/claim`：`main.go:506,517` 与 `SamsungPairingClient.swift:521,586`。默认端口 8580、8581、8582：`GW:cmd/airsim-mu300d/management.go:37` | PoC 首选。填 LAN IP 和配对端口 8580 |
| 六位码与密钥派生 | 兼容（模拟） | X25519、HKDF-SHA256（salt 为会话 ID，info 为 `AirSIMPair/v1:`+六位码）、AES-GCM（AAD 为会话 ID）：`GW:internal/pairing/session.go:53,92` 与 `iOS:SamsungPairingCrypto.swift:26` | 错码拒绝，正确码只能用一次，窗口 120 秒 |
| 配对回执 | 兼容（模拟） | `AIRSIM-PAIR-ACK1`：`GW:internal/pairing/acknowledgement.go:13` 与 `iOS:E2EPairing.swift:108`。`AIRSIM-DIRECT1`：`main.go:618` 与 `SamsungPairingClient.swift:38` | 本地模式和云端模式的注册都能完成 |
| 两端时钟 | **兼容但有限制**（模拟） | 见 G1 | 前置条件。LuCI 会拒绝在时钟不准时打开配对窗口 |
| 请求鉴权 | 兼容（模拟） | 规范串为 `METHOD\nPATH?QUERY\nSHA256(body)\nTS\nNONCE`，HMAC-SHA256，base64url：`GW:internal/gateway/gateway.go:127-164` 与 `iOS:VoWLANAuth.swift:57`。四个 `X-AirSIM-VoWLAN-*` 头：`gateway.go:200-206` 与 `VoWLANController.swift:1514` | 时间窗 ±30 秒，nonce 保留约 61 秒。请求体上限 32 KiB |
| 路由白名单 | 兼容但有限制（模拟） | `gateway.go` 的 `allowed`。iOS 会用到而网关拒绝的共四个：`debug`、`debug/clear`、`calls/audio/record`、`sms/clear-module` | 不影响通话和短信。调试日志可能含号码，因此不开放；反馈快照只含固定词、数字和时间 |
| 健康与能力字段 | 兼容（模拟） | `gateway.go:221-235` 与 `VoWLANController.swift:146-173`。签名证明 `AIRSIM-HEALTH1`。拨号要求 `canonical_call_ids=true`：`iOS:AppModel.swift:454` | Agent 停止时网关仍返回 `ok:true`，但 `canonical_call_ids=false`。App 会显示在线却无法拨号，应先查 Agent |
| 状态与事件 | 兼容（模拟） | 长轮询 `/api/events`、`/api/calls/events`：`AG:calls.go:535,593` 与 `iOS:AirSIMAPI.swift:119,134`。Go 纳秒时间可被 iOS 解码 | 长轮询名额见 G2。局域网没有推送，App 未运行时收不到来电 |
| 通话身份 | 兼容（模拟） | `id` 与 `android_id` 同为 `mu300-<uuid>`：`AG:mu300_calls.go:74`。iOS 以 `android_id ?? id` 为键：`iOS:LocalDeviceDirectory.swift:518`。`call_uuid`、`generation` 只用于推送来电映射：`AG:mu300_resolve.go:17` | 局域网来电由 iOS 本地生成 CallKit UUID |
| 拨号、回执、幂等 | 兼容（模拟） | `AIRSIM-DIAL1`：`gateway.go:328` 与 `VoWLANAuth.swift:225`。`AIRSIM-OPERATION1`：`GW:internal/gateway/operations.go:13` 与 `VoWLANAuth.swift:206`。操作记录落盘，同一 ID 不重复拨号：`AG:mu300_operations.go:88` | 结果不明时 iOS 查询签名回执，不重拨，见 G3 |
| 接听、拒接、挂断 | 兼容（模拟） | `AG:mu300_calls.go:238-418` 与 `AirSIMAPI.swift:286-327` | 过期 ID 被拒绝，重复挂断无副作用。iOS 控制请求 8 秒超时，真机 `ATA` 耗时未测 |
| DTMF、静音 | 兼容（DTMF 模拟，静音源码） | `AT+VTS`：`AG:mu300_calls.go:288`。静音时 iOS 自行发送零样本，`AT+CMUT` 的失败被忽略：`AppModel.swift:5998-6001` | 真机需确认取消静音后 `AT+CMUT=0` 生效，否则会单向无声 |
| PCM 握手 | 兼容（模拟） | `AIRSIMVWL1 ts nonce sig\n`，应答 `AIRSIMREADY`：`gateway.go:383-447` 与 `iOS:AudioSessionController.swift:154,1071`。网关不声明 `call_scoped_pcm_version`，iOS 因此使用 V1：`AppModel.swift:4820` | 一次只允许一个 PCM 会话 |
| PCM 格式 | 兼容（模拟） | 8 kHz、单声道、s16le、每帧 320 字节（20 ms）：`GW:internal/audio/session.go:18` 与 `AudioSessionController.swift:1059,1457` | 已核对双向样本值，未核对听感 |
| PCM 关闭与重连 | 兼容但有限制（源码） | 通话结束后约两秒内网关关闭音频，旧连接不会接到下一通电话（模拟）。任一方向结束即整体关闭，没有半关闭：`gateway.go:451-455`。iOS 也不发半关闭。10 秒无上行则断开：`GW:internal/audio/session.go:198` | iOS 每次握手最多等 8 秒（`AudioSessionController.swift:1217`），网关最多给 DSP 18 秒（`gateway.go:432`）。DSP 启动若稳定超过 8 秒将一直连不上，T05 须实测 |
| 接通前音频 | 未验证 | 授权和 `AIRSIMEM1` 两端一致（源码），模拟只到 `202` 等待状态。`GW:internal/gateway/early_media.go:135,153` 与 `AudioSessionController.swift:123` | 不是 PoC 前提。失败时 iOS 继续播放本地等待音 |
| 短信收取与确认 | 兼容（模拟） | `/api/sms`、`/api/sms/ack`：`AG:mu300_sms.go:306` 与 `AppModel.swift:4344-4365` | 依赖固件提供 `/etc/mu300/sms-pool` 或 `/etc/e5-sms`，须在设备上确认 |
| 短信发送与选卡 | 兼容但有限制（模拟） | 卡账户固定为 `"0"`。单条上限为 160 个 GSM-7 字符或 70 个 UTF-16 单元，超出时按 3GPP TS 23.040 分段，最多 10 段：`AG:mu300_sms_text.go`、`AG:mu300_sms_long.go`。表情符号仅在设备的 `sms-pdu.awk` 支持时发送 | 可用，重复内容见 G6。分段是否被运营商接受、对方是否合并显示，须真机确认 |
| 靠近配对（`fe6312e`/`34c049b`） | 不支持，可降级（源码） | 需要 BLE 广播、`/pair/v1/nearby/*` 和 `near` 能力：`SamsungPairingClient.swift:811-857`。网关均未提供 | 用六位码配对即可，无需实现 |
| 按线路归档短信（`34c049b`） | 兼容但有限制（模拟） | 见 G4 | 可以直接回复。没有号码的短信，回复会归入另一个会话 |
| 短信端到端加密 | 兼容（模拟） | 配对时声明 `e2e_sms`，密钥随加密配对包到达并与注册一起保存：`AG:mu300_e2e_sms.go`。已用上游的参考向量和真实 iOS 解密代码核对 | 只涉及云端短信。旧版 App 或 Relay 不支持时仍为明文 |
| 通话记录的卡槽与接通时间 | 兼容（模拟） | `connected_at` 只在看到通话由响铃或拨号变为接通时记录，精度为轮询间隔。`slot_index` 取自设备的 `/run/mu300/sim-slot`，未知时省略：`AG:mu300_calls.go` | 卡槽未知时显示“SIM 未记录” |
| 错误码 | 兼容但有限制（模拟） | `{"error":...}`：`AG:main.go:792` 与 `AirSIMAPI.swift:546`。网关自身错误为纯文本，iOS 只显示状态码。配对 410 表示过期，401 表示拒绝 | 见 G3、G5 |
| 版本协商 | 兼容（模拟） | 只有协议号 `1` 和能力字段，不比较 App 版本号。可选接口返回 404 时 iOS 降级：`AirSIMAPI.swift:47-54` | R31 缺少的新能力不会导致解码失败 |

## 差异与网关修复

G1 至 G6 已实现并通过模拟测试。真机效果尚未验证。

### G1 时钟偏差导致无法配对（已防护，仍是前置条件）

- 原因：iOS 用手机时间判断 `expires_at`（`SamsungPairingClient.swift:210,234,569`）。设备时间慢超过 2 分钟时，Bonjour 中看不到设备，手动配对直接报“已过期”。自动发现配对不保存时钟差，此后两端相差超过 30 秒，所有请求返回 401。手动配对会保存时钟差（`SamsungPairingClient.swift:514`）。
- 这种情况发生过：`GW:docs/PAIRING_COMPATIBILITY_FIX.md` 记录一台 U30 Air 慢约两小时。
- 修复：本机状态接口增加只读的 `device_time`（Unix 秒）。点击“获取配对码”时，LuCI 先对比浏览器时间，相差超过 30 秒或读不到设备时间就不打开窗口，并提示先校时。诊断脚本也会检查时钟。两者都不修改系统时间。
- 限制：对比的是打开 LuCI 的电脑，不是 iPhone。电脑时间不准时，判断也会不准。配对之后才出现的偏差不会被发现。

### G2 长轮询只有两个名额（已修复）

- 原因：原来全局只允许两个长轮询（`AG:stability.go:19`），一台 iPhone 恰好占满（`AppModel.swift:3340`、`LocalDeviceDirectory.swift:465`）。第三个请求得到 503，iOS 便把设备标为未验证（`LocalDeviceDirectory.swift:492-503`），其间不能拨号。
- 修复：只有 `mu300-openwrt` 配置改为 8 个，其他设备仍为 2 个。
- 内存：在 macOS 上用 200 条通话记录测量，8 个等待中的轮询比 2 个约多占 1.2 MiB（含测试客户端），堆为 4.8 MiB。Agent 的软上限为 20 MiB。设备上的占用未测。

### G3 拨号结果不明时返回 409（已修复）

- 原因：`ATD` 已发送但未在 `CLCC` 中确认时，Agent 原来返回 409。iOS 只在 5xx 或网络错误后查询签名回执（`AirSIMAPI.swift:262-267`），于是按普通失败处理。电话若随后接通，用户无法在 App 内看到或挂断。
- 修复：只有 `ATD` 已提交且结果未确认时返回 502，包括用同一操作 ID 再次请求。`ATD` 之前的拒绝，以及同一操作 ID 换了号码，仍返回 409。
- 已验证：iOS 随后读到 `unknown` 回执，提示“拨号结果尚未确认”，基带只收到一次 `ATD`。

### G4 短信线路与 SIM 列表对不上（已修复，有限制）

- 原因：收到的短信标为 `SIM 1`，SIM 列表却是“MU300 当前 SIM”，iOS 无法匹配（`SMSConversationPresentation.swift:98-118`），回复前必须手动选卡。
- 修复：列表标签改为 `SIM 1`。短信首次读到时保存当时的本机号码，以 `sim_number` 返回，换卡或重启后不变。号码存于短信状态目录的 `lines.json`（权限 0600），短信确认后删除，不写日志。文件缺失或损坏只会丢失号码，不影响收信。
- 限制：Agent 启动时已在收件箱中的短信无法判断属于哪张卡，因此不带号码。SIM 未提供号码时也不带。这类短信可以直接回复，但如果 SIM 列表有号码，回复会归入另一个会话。
- 限制：直接拔插换卡后，缓存号码要到下一次读取（约 30 秒，通话中更久）才更新。其间到达的短信可能带上旧号码。

### G5 短信被拒绝时的提示有误（已修复）

- 原因：iOS 按原文识别错误（`SMSConversationPresentation.swift:317-326`），未识别的英文一律提示“发送未确认，请核实收件方”，而此时短信并未发出。
- 修复：通话中的拒绝改用 iOS 已识别的原文。SIM 未就绪或正在切换的两条错误改为中文，iOS 会原样显示，拨号被拒时也使用这两条。

### G6 两分钟内重复的短信被当作已发送（已修复）

- 原因：向同一号码再次发送相同内容时，Agent 原来返回 `sent:true` 但不提交。iOS 不会自动重发短信，所以第二次请求来自用户操作，App 却显示已发送。
- 修复：仍不重发，但返回错误“两分钟内已发送过相同内容，本次未发送”。局域网和云端一致，iOS 原样显示，并在前面加“短信发送未完成”。
- 同一操作的重试不受影响：局域网短信没有操作 ID，iOS 也不会自行重试。云端命令有 ID，Relay 在收到结果前会重复投递；Agent 保存最近 16 个命令 ID 及结果，重启后仍返回第一次的结果，不会再次提交。
- 限制：从 Watch 回复时，iOS 把所有错误都显示为“未确认”，看不到这条说明。

## 固定基线之后的四个 Agent 提交

| 提交 | 网关已有 | 仍缺少 | 局域网 PoC |
|---|---|---|---|
| `88c71ff` 纯本地模式与心跳诊断 | 手动心跳和禁止 Relay 重定向已独立实现（`AG:mu300_heartbeat.go`、`AG:push.go:859`） | `local_mode*.go` 与 `relay_egress.go` 的出网闸门 | 不需要。iOS 不调用该接口，使用本地模式配对即可 |
| `f044496` 小组件与通话生命周期 | 心跳和健康检查中的 `battery`，由 `AG:mu300_battery.go` 读取设备电量 | 只有读取安卓电量的部分 | 不需要，那部分不适用于本设备 |
| `82bd5f6` 短信来源身份 | 完整，包括 `agent_id` 和自动注册时保留设备身份（`AG:push.go:353-360,646`） | 无 | 无影响，只涉及 Relay |
| `bcbe378` SIM 显示与云端接听 | 完整，包括 `signal_observed_at_ms` 和 Relay 通知识别（`AG:cloud_call.go:71`） | 无 | 无影响 |

因此局域网 PoC 不需要升级 Agent 基线。

## 云端 Relay（局域网之后，T08）

已用真实 Relay 源码和真实 Agent 在本机模拟，未连接任何真实 Relay 或 APNs。部署步骤、测试顺序和限制见 [REMOTE_SETUP.md](REMOTE_SETUP.md)。

| 项目 | 结论（模拟） |
|---|---|
| 注册与心跳 | 兼容。心跳声明 `command_routing_version:1`、设备身份、SIM 列表和电量：`AG:push.go` 与 `push-relay-worker/src/index.mjs` |
| 来电推送 | 兼容。主题、环境、签名、通话 ID、单次密钥和媒体地址正确 |
| 云端接听、拒接、挂断、DTMF、拨号、短信 | 兼容。重放不会重复执行，过期命令不会补执行 |
| 云端 PCM | 双向数据正确，每帧 320 字节。未核对听感 |
| Relay 重启 | 命令记录保留，Agent 自动重连，排队的短信只发一次 |

### 扫码自建 Relay（v0.9.13，已支持）

- App 经 `POST /api/push/private` 下发配置。HTTP 签名不隐藏内容，因此请求和回执另用配对密钥派生的两把 AES-GCM 密钥加密：`GW:internal/gateway/private_relay.go`。已用上游向量和真实 iOS 代码核对。
- Agent 先从自己的网络向新服务器确认，再切换；切换前保留原注册，供 App 恢复。短信密钥与注册一次写入，不会出现只有其一的状态：`AG:mu300_private_relay.go`。
- 只接受已在云端模式配对的那台手机。局域网模式、通话中、LuCI 指定了其他地址时拒绝。
- 自建 Relay 只收到它认可的字段，不含短信密钥、配对标识或推送 token。没有短信密钥时停止上传短信，不会改发明文。
- 已用真实的 v0.9.13 服务端源码模拟：邀请、心跳、来电、双向 PCM、对方先挂断、拨号、加密短信、断网后补传，以及唤醒请求中没有可读内容。真实 Apple 推送和官方唤醒服务未测。

### 局域网推送登记（已开放，有限制）

- 原因：云端模式下 iOS 每约 30 秒重试一次 `push/register`（`iOS:VoIPPushController.swift:1319-1346`），网关原来拒绝，因此新的推送 token 写不进 Agent。
- 修复：开放该接口，签名、防重放、32 KiB 上限与其他接口相同，字段清理与配对使用同一函数（`GW:internal/gateway/push_register.go`）。
- Agent 只接受已在云端模式配对的同一台手机、同一密钥和同一 Relay，否则返回 409 且不改动已保存的内容（`AG:mu300_push_refresh.go`）。局域网模式、关闭云端或更换 Relay 都不能经此接口完成，须重新配对。
- `push/status` 新增 `local_mode`。网关处于局域网模式或没有云端配对时为 `true`，iOS 便不再重试。
- 限制：网关只保存一台手机的推送登记。第二台手机会收到 409，并继续约每 30 秒重试一次。

### 云端通话命令可能操作另一通电话（已修复）

- 现象：第一位来电者挂断后，第二位刚好打入。此时 iPhone 迟到的“挂断”会挂掉第二通电话，接听和 DTMF 有同样的问题。另外，经媒体通道挂断拨出的电话总是失败，要靠另一条命令通道才能挂断。
- 修复：所有云端通话命令都绑定到对应的基带通话，通话已结束时拒绝执行（`AG:mu300_cloud_target.go`）。云端挂断因此与局域网一样使用 `AT+CHUP`，不再先发 `ATH`。

### 仍有的限制

- 锁屏或 App 不在前台时的来电只能依赖 Relay 和 APNs，局域网路径不提供。
- 未加密的云端短信只带 `sim_slot`，不带号码；加密短信两者都带。标签能与 SIM 列表匹配，但回复归入另一个会话的限制仍在。
- iOS 的“云端通知”开关经 `push/mode` 生效，只限配对云端的那台手机，并且当时要能通过局域网连到网关。旧版本升级后尚未重新配对时，网关不知道是哪台手机，会拒绝。
- Watch 直连 v2 不在本次测试内。

## 测试

```sh
./u30air/tests/protocol/run.sh           # 全部必须通过，已没有“已知差异”
./u30air/tests/protocol/run.sh --update  # iOS 协议有意变化后更新夹具
./u30air/tests/relay/run.sh              # 云端路径，见 REMOTE_SETUP.md
```

- `fixtures/ios-client.json` 由 iOS 源码生成，密钥、号码和内容均为虚构。在 macOS 上，每次运行都会核对夹具是否仍与 iOS 源码一致。没有 `swiftc` 时只运行 Go 夹具测试。
- 网关测试通过 Go overlay 加载，不向 `iOS/`、`module/` 或 `u30air/gateway/` 写文件。
- 试验修复时，将 `PROTOCOL_AGENT_TREE`（云端模拟为 `RELAY_SIM_AGENT_TREE`）指向已打补丁的 Agent 目录。
- Watch、接通前音频和主叫号码已有各自的测试向量，这里没有重复。

2027-01-02 的结果：

- 协议测试（macOS）和云端模拟（macOS、Linux）：全部通过，没有发往其他主机的请求。修复前的 Agent 会让 G2 至 G6 和推送登记的断言失败。
- 各组测试的数量见 `u30air/scripts/test.sh` 的输出，结果汇总在 [TEST_REPORT.md](TEST_REPORT.md)。

## 仍须真机确认

时钟同步、mDNS、DSP 启动时间、`ATA` 与 `AT+CMUT` 的实际行为、短信存储位置、双向听感，以及 Wi-Fi 断开重连。
