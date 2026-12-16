# 兼容性与实测

[返回首页](../README.md) · [统计与维护](guide.md)

## 第二版验证

v0.2.0 在同一台 F50 上从初版升级。通过 LuCI 状态接口核对总量和各设备用量之和，确认升级前后的日、月增量一致，保存后的统计文件也与接口一致。使用浏览器在 320、390、768 和 1280 像素宽度下检查概览排列、错误状态和恢复刷新。

在仓库根目录执行 `lua tests/monthly.lua`（Lua 5.1）可验证北京时间跨日、跨月、跨年、闰年二月、计数器重置和旧数据迁移。测试使用独立的输入时间，不改变路由器时钟。

## 适用环境

v0.1.0 在一台中兴 F50 上做了实机测试，使用 OpenWrt 25.12、aarch64、LuCI 和 Aurora 主题。固件已经提供所需的内核功能，测试时未安装额外驱动或内核模块。

| 组件 | 插件依赖的能力 |
| --- | --- |
| 局域网 | 桥名为 `br-lan`，能枚举实际接入端口。无线关联由 hostapd 通过 ubus 提供，需支持 `get_clients` 和 `del_client`。 |
| 计量 | nftables 支持 JSON 输出、具名计数器、netdev 表以及 ingress 和 egress 挂钩。硬件加速绕开内核时可能漏计。 |
| 服务 | LuCI、rpcd、procd、UCI、Lua 的 `luci.jsonc`、`nixio`、`ubus` 模块和 ucode 的 `uci`、`fs` 模块。 |
| 工具 | 需要 `ip`、`bridge`、`flock`、`sha256sum`、`tar` 等命令。没有连接跟踪文件时，管理保护会尝试读取 `netstat`。 |

### 安装前的只读检查

在路由器的 SSH 终端执行。命令只查看现有能力，不修改网络配置。

```sh
ls /sys/class/net/br-lan/brif/
ubus -v list 'hostapd.*'
for cmd in lua ucode nft ubus uci flock sha256sum ip bridge netstat tar gzip
do
    command -v "$cmd" || echo "缺少 $cmd"
done
lua -e 'require("luci.jsonc"); require("nixio"); require("nixio.fs"); require("ubus")'
ucode -e 'require("uci"); require("fs");'
nft -j list tables
```

这些命令可以检查网桥、无线接口和工具可用性，无法证明固件一定支持双向挂钩。请勿根据型号盲目安装内核模块。安装后先核对页面状态，再用已知大小的传输检查计数。

## 实测记录

| 项目 | 观察结果 |
| --- | --- |
| 识别和备注 | 3 台无线终端与实际关联列表一致，过期租约未显示在线。正常重启后备注保留。 |
| 权限 | 未登录请求被拒绝。只读会话可查看状态，无法写备注或执行连接控制。后端拒绝对受保护的管理终端断线。 |
| 透明代理 | 在启用软件流量加速的 TUN 代理环境下，实际下载 4 MiB、上传 2 MiB。按该连接独立核对，接入端分别记录 4,310,998 和 2,183,065 字节，未观察到代理流量重复翻倍。 |
| 插件统计 | 同一时间段的设备下载增量为 4,365,980 字节，上传增量为 2,222,193 字节，包含其他后台连接和协议开销。 |
| IPv6 | 局域网内 5 次 IPv6 测试均收到回复，上下行计数均增长。未验证 IPv6 外网传输。 |
| 无线控制 | 踢下线后关联消失。持续封禁期间重连被拒绝，解除后无线连接和通信恢复。 |
| 重启与回滚 | 服务自启，累计和持久封禁恢复。卸载、回装及回滚均做过验证，原有网络、无线、防火墙、DHCP 和代理配置文件校验值未变。 |
| 页面布局 | 1280 像素宽度显示双列，390 像素宽度显示单列，未观察到横向溢出。 |
| 资源占用 | 约 20 秒的样本中，采集进程常驻内存约 1.9 MiB，含辅助命令的 CPU 时间约占一个核心的 2.05%。增加管理连接识别的回退逻辑后，未重做资源测量。 |

以上为单机功能及短时采样结果。尚未做多日稳定性、强制断电或 USB 封禁测试。跨日逻辑通过时间边界用例检查。

## 参考项目

项目独立实现，下面的链接指向研究时阅读的版本。安装包不包含这些项目的代码。

| 项目 | 参考内容 | 许可 |
| --- | --- | --- |
| [luci-app-wban](https://github.com/nooblk-98/luci-app-wban/blob/818df9b50ec98ba6e91424c2a6779d76f9ce20fb/luci-app-wban/root/usr/share/ucode/wban.uc) | 无线关联、临时拒绝重连和封禁恢复 | MIT |
| [luci-app-clientstatus](https://github.com/migee99/luci-app-clientstatus/blob/f9e8aed491d9d3b8ba84e29a7f47891ec176e5b9/clientstatus/src/clientstatus.c) | 合并设备地址、租约和无线状态 | Apache-2.0 |
| [luci-app-bandix](https://github.com/timsaya/luci-app-bandix/blob/108369b8da05f01296a3ed0210a2ab60809712e5/ARCHITECTURE.md) | 采集、存储与界面分层 | Apache-2.0 |
| [openwrt-bandix](https://github.com/timsaya/openwrt-bandix/tree/597145bbef4a704dc56278548e8e3a05327d3869/openwrt-bandix) | 打包和 procd 管理 | Apache-2.0 |
| [luci-app-trafficctl](https://github.com/YusDyr/luci-app-trafficctl/blob/7846e53ccfc5fac9527b002e400ef113c4566702/trafficctl/files/usr/share/ucode/trafficctl/net.uc) | 流量加速、计数器重建和 IPv6 | Apache-2.0 |
