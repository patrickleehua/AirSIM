# fixtures

`config-*.gz` 是 mu300-linux 发布内核里自带的编译配置（`/proc/config.gz` 的内容，取自内核映像的 IKCONFIG 段，顺序未改），
用来验证 `doctor.sh` 算出的摘要与安装器一致。来源：

- `config-5.4.254-gb50db5b6224c.gz`：v2026.12.21.1 的 `mu300-kernel.tar.gz`（v2026.10.30.1、v2026.12.08.1 的规范化摘要相同）
- `config-6.18.67.gz`：v2026.12.08.1 的 `mu300-kernel-6.18.tar.gz`

它们是 Linux 内核（GPL-2.0）的构建配置，不含固件、驱动或设备数据。
