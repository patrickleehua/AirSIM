# 远程来电：自建 Relay 与推送

更新：2027-01-02。**只有模拟结果，没有部署过，也没有真机结果。** 先完成局域网通话（[TEST_REPORT.md](TEST_REPORT.md) 第 2.3 节），再做这里的步骤。

局域网模式没有推送，手机锁屏或 App 不在前台时不会响铃。要收到后台来电，或在外面使用，需要自己的 Relay 和 Apple 推送密钥：

```text
U30 Air 网关  →  你的 Relay  →  Apple APNs  →  iPhone
```

不要使用上游维护者的 Relay。它们只服务维护者自己签名的 App。

## 1. 你需要准备

| 项目 | 说明 |
|---|---|
| 付费 Apple Developer 账户 | 免费账户不能使用推送 |
| 自己的 Bundle ID | 例如 `org.example.airsim`，不能使用别人的 |
| APNs 密钥 | 在 Apple Developer 的 Keys 页面创建，下载 `.p8`，记下 Key ID 和 Team ID。通常只能下载一次 |
| 一种 Relay 部署方式 | Cloudflare 账户，或一台有公网地址的 Linux x64 服务器 |
| 可信的 HTTPS 地址 | iPhone 和网关都会校验证书，自签名证书不行 |
| Dashboard token | 自己生成的随机值，至少 32 个字符 |

`.p8` 和 Dashboard token 只放在 Relay 上。不要放进网关、App、Git、截图或聊天记录。

## 2. Bundle ID 与签名

以主 App `org.example.airsim` 为例，以下各项必须一致：

| 位置 | 值 |
|---|---|
| 主 App、`ALLOWED_BUNDLE_ID` | `org.example.airsim` |
| Watch App | `org.example.airsim.watchkitapp` |
| 实时活动扩展 | `org.example.airsim.liveactivity` |
| 通知扩展 | `org.example.airsim.notificationservice` |

Relay 会自己生成推送主题，例如来电使用 `org.example.airsim.voip`。签名步骤见 [Relay 手册第 2 节](../../push-relay-worker/README.md)。

## 3. 测试环境与正式环境

推送 token 分两种，不能混用：

| 安装方式 | `AIRSIM_APNS_ENVIRONMENT` | `APS_ENVIRONMENT` |
|---|---|---|
| Xcode 直接安装（Debug） | `sandbox` | `development` |
| TestFlight 或 App Store | `production` | `production` |

App 注册时会告诉 Relay 使用哪种环境，同一个 Relay 支持两种。APNs 返回 `BadDeviceToken` 时，先检查这里。

## 4. 部署 Relay（二选一）

两种方式使用同一份业务代码，数据互不相通。

### 方式 A：Cloudflare

按 [Relay 手册](../../push-relay-worker/README.md) 第 3 至 5 节操作。**第一次部署前**先改一处：示例文件 `wrangler.example.toml` 把 `NOTION_TOKEN` 和 `NOTION_DATABASE_ID` 也列为必需，缺少时 Wrangler 会拒绝部署。不使用 Notion 反馈时，在你自己的 `wrangler.toml` 中改为：

```toml
[secrets]
required = ["APNS_P8", "DASHBOARD_TOKEN"]
```

### 方式 B：自己的服务器

按 [自建说明](../../push-relay-worker/self-hosted/README.md) 操作，需要 root 和 systemd。

- 说明中的 IP 和域名属于上游维护者，要全部换成你自己的。
- Relay 只监听本机，必须由 Nginx 提供 HTTPS 和 WebSocket，并传递 `X-Forwarded-Proto: https`。
- 不要把 8787、8789、8790 端口开放到公网。
- 只有单机运行，没有自动备份和故障转移。

### 部署后检查

`https://你的地址/healthz` 应返回 `"service":"airsim-push-relay"`。它只说明服务在运行，不说明推送可用。

## 5. 连接 iPhone 和网关

顺序很重要：

1. iPhone 打开 App，允许通知。在设置的“云端 Relay”中填写地址并保存。也可以在构建时设置 `AIRSIM_PUSH_RELAY_URL`。
2. 通话方式选择“自动”或“云端”，并打开“云端通知”。
3. 在 LuCI 停止 AirSIM 服务，把连接模式设为云端，“Relay HTTPS 地址”填写同一地址，保存后启动服务。地址留空时，以手机配对时提供的为准；填写后，只接受这个地址。
4. 让 iPhone 与网关在同一局域网，用六位码重新配对。“仅本次配对不写入云端”必须关闭。
5. LuCI 应显示“云端命令通道已连接”。再在 App 中运行云端自检。

网关从配对中得到 Relay 地址、设备身份和推送 token，不需要手工填写密钥。

### 什么时候要重新配对

| 变化 | 处理 |
|---|---|
| 推送 token 更新，或从 Xcode 版换成 TestFlight 版 | 手机与网关在同一局域网时自动更新 |
| 更换 Relay 地址 | 重新配对 |
| 换一台 iPhone 接收推送 | 在新手机上以云端模式配对 |
| 删除 App 后重装 | 无法连接时重新配对 |

自动更新只接受原来那台手机、原来的 Relay。局域网模式下一律拒绝。

## 6. 测试顺序

每一步通过后再做下一步。记录 iOS 版本、安装方式和网络。会产生费用的电话和短信先由你确认，不要拨打紧急号码。

| 步骤 | 做什么 | 通过标准 |
|---|---|---|
| R1 | App 中运行云端自检 | 注册和网关心跳都正常 |
| R2 | 前台：iPhone 关闭 Wi-Fi，用蜂窝网络接听 | 双方都能听清 |
| R3 | 前台：同样条件下拨出、挂断、发短信 | 只拨一次、只发一条，两端都结束 |
| R4 | 锁屏 5 分钟后来电 | 出现系统来电界面，接听后双向有声 |
| R5 | App 在后台 30 分钟后来电 | 同上 |
| R6 | 来电响铃时对方先挂断 | 手机停止响铃，不留下通话 |
| R7 | 从多任务界面上滑关闭 App 后来电 | **只记录结果**。Apple 不保证唤醒，不能当作可靠功能 |
| R8 | iPhone 重启后，解锁前和解锁后各来电一次 | 只记录结果 |
| R9 | 重启 Relay，再重复 R4 | 网关自动重连。连续断线后，最长约需 75 秒 |
| R10 | 先用 Xcode 版，再用 TestFlight 版重复 R4 | 两种环境都能收到 |

R2 失败时先查 Relay 与音频，不要继续查推送。R4 失败而 R2 通过时，再查第 3 节的环境和 Bundle ID。

## 7. 限制

- 上游 v0.9.13 新增了“扫码连接自建 Relay”和可选的共享唤醒网关，用户的 Relay 可以不放 Apple 推送密钥。本网关还不支持这种方式，只支持上面的做法。
- 网关只为一台 iPhone 推送，以最后一次云端配对的为准。其他手机仍可在局域网使用，它们的推送登记会被拒绝。
- 在 iPhone 上关闭“云端通知”，不会让网关停止推送。要停止，在 LuCI 改为局域网模式。
- 云端短信和来电号码会以明文经过你的 Relay 和 Apple。网关不支持短信端到端加密。
- 通话声音经 Relay 转发，没有点对点连接，延迟和流量未测。
- 网关访问 Relay 时直接查询公共 DNS，并绑定默认路由的网络接口，可能绕过 Nikki 等代理。是否影响你的网络须实测。
- 推送可能延迟或丢失。不要把它当作紧急电话的唯一来源。
- 未验证：真实 APNs、Cloudflare 部署、自建服务器部署、Watch 和实时活动。

## 8. 模拟测试

```sh
u30air/tests/relay/run.sh
```

需要 Go、Node.js 22 以上和 npm，约两分钟。首次运行按自建目录的锁定文件下载 workerd，存放在 `~/.cache/u30air/relay-sim`，不写入仓库。

| 部分 | 来源 |
|---|---|
| Relay | 真实、未修改的 `push-relay-worker/src`，由真实 workerd 运行，数据存于临时目录 |
| Agent | 真实的已打补丁 Agent，经本机 HTTPS 和 WSS 连接 Relay |
| 基带、DSP、iPhone、APNs | 模拟。密钥、token 和证书每次运行时生成 |

已覆盖：注册、心跳、来电推送内容与签名、云端接听和挂断、拨号、DTMF、短信、双向云端 PCM 数据、错误凭据、重放、Relay 重启与重连、过期通话、推送 token 更新。

发往其他主机的请求会被截住并算作失败。在 macOS 上，系统沙箱还会禁止所有非本机连接。

未覆盖：Cloudflare 的 KV 和边缘网络（测试使用自建版的存储适配）、APNs 的 HTTP/2 传输、iOS 界面与 CallKit、听感、弱网。
