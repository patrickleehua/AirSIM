# U30 Air 网关安装与试用指南

给设备所有者使用。**这个版本还没有在真机上运行过**，请按顺序做，出现意外就停下。

- `luci-app-airsim-*.apk` 是 **OpenWrt 软件包，装在 U30 Air 路由器上**。它不是安卓应用，不能装到手机。
- iPhone 上使用 AirSIM App，见 `docs/u30-air/IOS_TESTING.md`。
- 不支持紧急呼叫。测试只拨打你自己的或已获同意的号码。

下面的命令都在电脑上、安装包所在的文件夹里执行，电脑需连着 U30 Air 的网络。默认地址是 `192.168.78.1`，改过请替换。

## 1. 检查设备（只读）

```sh
ssh root@192.168.78.1 "DOCTOR_NOW=$(date +%s) sh -s" < doctor.sh | tee 安装前.txt
```

看最后的 `verdict` 和 `blockers`：

| 结果 | 走哪条路 |
|---|---|
| 没有 `blockers`，或只有 `audio-modules-missing`、`dsp-memory-not-reserved`、`dsp-firmware-missing`、`sound-card-missing` | 第 2 步，再做 **3A 完整安装** |
| 内核或内核配置不匹配，同时显示 `no_audio_mode_possible=yes` | 第 2 步，再做 **3B 无声音模式**，先测配对和短信。不要为此自行换内核 |
| 其他情况 | 停止，把输出发给维护者 |

`clock-skew` 表示路由器时间不准，要先校时，否则无法配对。

## 2. 安装软件包

没有通话时进行。安装前建议在 LuCI 的“备份与升级”中下载一份系统配置备份。

```sh
shasum -a 256 -c SHA256SUMS
scp -O luci-app-airsim-*.apk root@192.168.78.1:/tmp/
ssh root@192.168.78.1 'apk add --allow-untrusted --no-network /tmp/luci-app-airsim-*.apk'
```

`--allow-untrusted` 是因为安装包用本地测试密钥签名。请先确认上面的校验通过。

看到 `AirSIM is installed but not active` 时，软件已装好，但没有启用任何服务。它前面一行是原因。

## 3A. 完整安装（内核匹配）

1. 如果提示缺少固件，准备你有权使用的 `agdsp.bin`。安装包不含它，也不会下载它。

   ```sh
   scp -O agdsp.bin root@192.168.78.1:/tmp/
   ssh root@192.168.78.1 '/usr/lib/airsim/audio-setup --install --firmware /tmp/agdsp.bin && /usr/lib/airsim/activate'
   ```

   文件与固定的 SHA-256 不符时会被拒绝，系统不变。
2. 重启一次，断网几分钟：`ssh root@192.168.78.1 reboot`
3. 重启后等两分钟，再检查一次，应为 `ready-for-call-test`：

   ```sh
   ssh root@192.168.78.1 "DOCTOR_NOW=$(date +%s) sh -s" < doctor.sh | tee 安装后.txt
   ```

## 3B. 无声音模式（内核不匹配或没有固件）

```sh
ssh root@192.168.78.1 '/usr/lib/airsim/activate --without-audio'
```

可以测试配对、状态和短信。拨号和接听会被拒绝。不装驱动，不需要重启，不影响原厂语音服务。

以后条件满足了，运行 `/usr/lib/airsim/activate` 并按 3A 继续。

## 4. 检查网络没有受影响

- 比较 `安装前.txt` 和 `安装后.txt` 的“共存”一节，应当没有变化。
- 确认上网、DNS 和 Nikki 正常。

有异常就先卸载（见第 7 步）。

## 5. 配对 iPhone

1. iPhone 连接 U30 Air 的 Wi-Fi，并允许 AirSIM 访问本地网络。
2. 打开 LuCI →“服务”→“AirSIM”→“设备概览”。服务没有运行时先启动，再点“获取配对码”，两分钟内有效。
3. 在 App 中选择“手动地址配对”，填 `192.168.78.1`、端口 `8580` 和配对码。
4. App 应显示在线。

## 6. 测试

按顺序做，每步记录结果。短信和通话可能产生费用。

| 步骤 | 做什么 | 通过标准 |
|---|---|---|
| 1 | 用另一部手机给这张卡发一条短信 | App 收到，只有一条 |
| 2 | 从 App 回复一条 | 对方收到 |
| 3 | 从 App 拨打你自己的另一部电话，双方各报数 1 到 10 | **双方都听清全部数字**，挂断后两边都结束 |
| 4 | 从另一部电话打进来，在 App 接听，同样报数 | 同上 |

局域网模式没有推送，App 必须在前台，锁屏后不会响铃。

第 3 步请记下从接通到听见声音用了几秒。只有响铃或显示接通，不算通过。

## 7. 卸载

```sh
ssh root@192.168.78.1 'apk del luci-app-airsim && reboot'
```

会恢复原来的音频工具、启动项和语音服务。保留配对数据、改过的设置和你提供的固件。

## 出问题时发回什么

- 安装前后的检查输出。脚本不输出号码、设备标识和网络地址。
- 在第几步、屏幕上显示了什么。

不要发送真实号码、短信内容、录音、IMEI、ICCID 或 Wi-Fi 密码。
