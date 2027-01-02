# U30 Air 测试报告

更新：2027-01-02。**真机项目全部未测。** 第 1 节只有本机和容器内的结果，不能代替第 2 节。

状态：`not-tested` 未测；`simulated` 模拟通过；`bench` 在我们的设备上测过单项；`real-device-pass` 真机验收通过；`fail` 不通过。

## 1. 已有的模拟证据

CI（`.github/workflows/u30air.yml`）运行 `test.sh`、设备检查脚本、`build.sh --verify`，以及协议对接、云端路径和约一分钟的测试台。2027-01-02 在 GitHub 上全部通过。仍需手动执行：20 分钟测试台、iOS 模拟器、长短信的 OpenWrt 部分。

| 项目 | 结果 | 状态 | 复现 |
|---|---|---|---|
| 网关与 Agent 测试，含竞态检查 | 全部通过，各有 1 项因缺离线材料跳过 | `simulated` | `u30air/scripts/test.sh` |
| ARM64 构建可复现 | 两次全新构建哈希一致 | `simulated` | `u30air/scripts/build.sh --verify` |
| iOS 协议对接 | 真实 iOS 协议源码经本机回环连接网关：配对、鉴权、来去电、DTMF、短信、双向 PCM 通过。基带和 DSP 为模拟 | `simulated` | `u30air/tests/protocol/run.sh` |
| 云端路径 | 真实 Relay 源码与 Agent 经本机 HTTPS/WSS 连接：注册、心跳、来电推送、接听、挂断、拨号、短信、云端 PCM 数据、重放、错误凭据、Relay 重启、过期通话通过。APNs、iPhone、基带和 DSP 为模拟 | `simulated` | `u30air/tests/relay/run.sh` |
| 扫码自建 Relay | 真实 v0.9.13 服务端源码：邀请、配对、来电、双向 PCM 数据、对方先挂断、拨号、加密短信、断网后补传通过，唤醒请求和日志中没有可读的号码与短信。真实 iOS 代码完成加密配置、解密短信和恢复旧配置 | `simulated` | `u30air/tests/relay/run.sh`、`u30air/tests/protocol/run.sh` |
| 长短信 | 分段 PDU 由路由器自己的解码脚本还原；真实 `mu300-at` 与 `mu300-atd` 在 OpenWrt 容器中配合模拟基带，段内没有其他命令插入，某段被拒后停止 | `simulated` | 设置 `MU300_LINUX_SRC` 后运行 `u30air/tests/protocol/run.sh` |
| Mac 测试台 | 真实网关与 Agent、模拟基带和声音：双向通话、断线、Agent 重启、重叠音频、AT 错误和短信，无残留通话或音频。另有一次 20 分钟、180 个场景的运行，资源没有增长（早于“音频随通话结束”的修复，之后只重跑了约一分钟的版本） | `simulated` | `u30air/tests/bench/run.sh --auto` |
| iOS 模拟器 | 本分支的 v0.9.13 App 以 VoWLAN 模式连接测试台：配对、在线、拨出、来电接听、对方挂断、短信收发、通话记录通过。声音和接听后的保持无法判断。“自动”模式拨出因模拟器限制未能验证，App 没有卡死 | `simulated` | 见 [IOS_TESTING.md](IOS_TESTING.md) |
| 设备检查脚本 | 35 个用例通过，确认不写入、不输出个人标识 | `simulated` | `u30air/tests/hardware/run.sh` |
| 安装生命周期 | 真实 apk 与 procd、模拟硬件，13 个场景：完整安装到卸载、安装失败、用户改过文件、中途断电、6.18、无声音模式、两种模式互相切换、启动 DSP 或预留内存时重启（5.4 与 6.18）、等待重启时保持无声音模式、AT 服务迟到与残留锁、通话中卸载、失败后恢复原厂语音服务。自有清单以外的文件与网络、防火墙、Nikki 配置无变化 | `simulated` | `u30air/scripts/test.sh lifecycle` |
| 无声音模式 | 局域网、云端命令和 LuCI 的拨号与接听都被拒绝，模拟基带没有收到 `ATD` 或 `ATA` | `simulated` | `u30air/scripts/test.sh plugin agent lifecycle` |
| 5.4 音频驱动与内核 | 978 处符号校验值与 mu300-linux v2026.12.21.1 一致 | `simulated` | 见 [COMPATIBILITY.md](COMPATIBILITY.md) |

## 2. 真机验收

### 2.1 每轮先记录

日期、机型、`doctor.sh` 输出、网关提交与 APK 的 SHA-256、iPhone 型号、iOS 版本、App 版本与签名方式、连接方式。

不记录真实号码、短信正文、录音、IMEI、IMSI、ICCID 或 Wi-Fi 名称。禁止使用紧急号码。

### 2.2 需要所有者批准的操作

| 操作 | 影响 |
|---|---|
| 运行 `doctor.sh` | 只读，无影响 |
| 安装 APK | 写入系统，增加服务和 LuCI 页面 |
| 提供并写入 `agdsp.bin` | 写入 `/lib/firmware` |
| 安装音频扩展并重启 | 断网数分钟，原厂语音服务停用；卸载时恢复 |
| 更换内核 | 写入启动分区。**仅在内核不匹配时才需要，单独批准** |
| 每一批通话和短信 | 可能产生费用 |

### 2.3 PoC 步骤（按顺序，任何一步失败就停）

| 步骤 | 做什么 | 通过标准 | 状态 |
|---|---|---|---|
| A1 | 运行 `doctor.sh`，保存为“安装前” | `verdict` 不是 `stop`，时钟偏差在 20 秒内 | `not-tested` |
| A2 | 安装后再运行一次，与 A1 对比 | 共存一节无变化；网络、DNS、Nikki 正常 | `not-tested` |
| A3 | 音频准备与重启，再在 LuCI 启动服务 | 没有意外重启；`verdict=ready-for-call-test`，声卡与语音 PCM 节点出现 | `not-tested` |
| A4 | 用手动 IP（端口 8580）和六位码配对 iPhone | App 显示在线；错误的码被拒绝 | `not-tested` |
| A5 | 从 iPhone 拨打自己的另一部电话，接通后双方各报数 1 到 10 | **双方都听清全部数字**；任一端挂断后，两端都结束 | `not-tested` |
| A6 | 从另一部电话呼入，在 iPhone 接听，同样报数 | 同上 | `not-tested` |
| A7 | 通话后再运行 `doctor.sh` | `pcm_in_use=no`，没有残留通话 | `not-tested` |

内核或固件不支持声音时，改走无声音路线，代替 A3、A5 和 A6：

| 步骤 | 做什么 | 通过标准 | 状态 |
|---|---|---|---|
| N1 | 安装后运行 `/usr/lib/airsim/activate --without-audio`，再运行 `doctor.sh` | `verdict=no-audio-mode`；共存一节无变化；LuCI 显示通话已关闭 | `not-tested` |
| N2 | 配对 iPhone，查看状态，用自己的号码收发一条短信 | App 显示在线；短信收发与实际一致 | `not-tested` |
| N3 | 在 iPhone 和 LuCI 各拨一次自己的另一部电话；再呼入一次并尝试接听、拒接 | 另一部电话不响；App 显示无声音模式的提示；接听被拒绝，拒接有效 | `not-tested` |
| N4 | 重启路由器，再卸载 | 重启后模式仍在；卸载后网络、Nikki 和原厂语音服务与安装前一致 | `not-tested` |

这条路线通过不代表通话可用。

A5 和 A6 同时通过，第一个硬性里程碑才算完成。响铃、接通或有 PCM 帧都不算通过。

A5 时另外测量：从接通到听到声音的时间。iOS 每次音频握手最多等 8 秒，超过就会一直连不上。

### 2.4 完整验收

| 范围 | 项目 | 状态 |
|---|---|---|
| 通话 | 呼入、呼出各 3 次短通话，双向清晰 | `not-tested` |
| 通话 | 1 次 5 分钟以上通话，无单向无声，记录延迟、欠载和丢帧 | `not-tested` |
| 通话 | 拒接、未接、占线、对方先挂、立即重拨、DTMF | `not-tested` |
| 通话 | 静音后取消静音，对方重新听到声音 | `not-tested` |
| 短信 | 收、发各一条；回复时自动选中收信线路；重启后不重复 | `not-tested` |
| 短信 | 发一条含表情的短信、一条约 100 个汉字的长短信（按 2 条计费）；对方收到一条完整内容。长短信发送中呼入一次，确认仍能接听 | `not-tested` |
| 配对 | 过期码被拒；删除配对后旧设备无法访问；重启后配对保留 | `not-tested` |
| 连接 | iPhone 断开 Wi-Fi 再连回；两台 iPhone 同时在线 | `not-tested` |
| iOS | 前台、锁屏、后台、强制退出分别记录。局域网模式没有推送，后三种预期不响铃 | `not-tested` |
| 共存 | 安装前后比较路由、防火墙、DNS、Nikki 进程与配置、蜂窝上网 | `not-tested` |
| 生命周期 | 重复安装、升级、安装失败、卸载；卸载后原厂语音服务恢复 | `not-tested` |
| 安全 | 未配对设备、错误身份和重放请求被拒 | `not-tested` |
| 稳定性 | 24 至 72 小时运行，无崩溃、无残留通话，记录内存与温度 | `not-tested` |
| 远程 | 自建 Relay 的前台来电、双向声音和短信；对方先挂断时手机停止响铃。再测锁屏来电。在局域网通过后按 [REMOTE_SETUP.md](REMOTE_SETUP.md) 进行 | `not-tested` |
