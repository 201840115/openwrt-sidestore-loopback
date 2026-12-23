# OpenWrt SideStore Loopback

[English](README.en.md) · [Apache-2.0](LICENSE)

在 OpenWrt / QSDK 路由器上反射发往 `10.7.0.1` 的 IPv4 数据包，使 iPhone 或 iPad 在 LAN 中能够通过本地回环访问自身的设备服务。已验证 AltStore 关闭 LocalDevVPN 后可以连续续签。

本项目解决部分 QSDK 固件中普通 nftables `prerouting` 回环规则命中但应用连接失败、开启 tcpdump 抓包后又恢复的情况。修复方式是在网桥成员接口的 `netdev ingress` 阶段完成无状态 IPv4 地址交换。

## 兼容性

| 环境 | 验证状态 |
| --- | --- |
| **QWRT 25.12.2 / QSDK 12.5**、内核 **5.4.213**、nftables **1.0.8**、fw4 | 已实机验证 |
| OpenWrt 22.03 / 23.05 / 24.10 / 25.12 使用 fw4 的固件 | 目标兼容环境，尚未逐版本验证 |
| 其他 QSDK / ImmortalWrt / OpenWrt 衍生固件 | 取决于内核和 nftables 功能，须先执行兼容性检查 |
| 仅使用 fw3 / iptables 的固件 | 不支持 |
| WireGuard 等三层隧道、IPv6 回环以及经过 VLAN 标记的入站帧 | 本版本未提供支持 |

已验证的 QSDK 固件版本号虽然为 25.12.2，但实际采用 Linux 5.4 内核，不能等同于同版本的官方 OpenWrt 内核。官方 OpenWrt 从 22.03 开始默认使用 fw4。参见[官方 22.03 发布说明](https://lists.openwrt.org/pipermail/openwrt-devel/2022-September/039343.html)。

最终兼容性取决于设备是否支持 nftables netdev ingress、IPv4 payload 地址写入和 `notrack`，以及 LAN 网桥是否正常工作。安装前的 `nft -c` 检查会验证实际设备能否接受生成的规则。

## 工作原理

以 LAN 客户端 `192.168.1.100` 为例：

```text
iPhone
  192.168.1.100:55000 → 10.7.0.1:49152
             │
             ▼
路由器 LAN 物理入接口（Wi-Fi 或以太网）
  nftables netdev ingress，priority -500
  目标 IPv4 地址 ← 原始源 IPv4 地址
  源 IPv4 地址   ← 10.7.0.1
             │
             ▼
正常三层路由及 LAN 转发
  10.7.0.1:55000 → 192.168.1.100:49152
             │
             ▼
iPhone
```

对返回方向执行同样的地址交换。TCP 和 UDP 原有端口保持不变，因此同一 LAN 上的多台设备可以分别反射到自身。

生成规则的形式如下（接口名、网段和 MAC 地址由程序根据环境获得）：

```nft
table netdev sidestore_ingress {
    chain ingress_1 {
        type filter hook ingress device "wlan0" priority -500; policy accept;
        ether type ip ether daddr 02:00:00:00:00:01 ip saddr { 192.168.1.0/24 } ip daddr 10.7.0.1 counter ip daddr set ip saddr ip saddr set 10.7.0.1 notrack
    }
}
```

规则仅处理选定 LAN 网桥成员接口上、源地址属于配置的 LAN 网段、以太网目标 MAC 为网桥 MAC、IPv4 目标为回环 IP 的报文。所有正常流量由原有防火墙继续处理。

## 与现有项目的区别

本项目参考了 [taney/luci-app-sidestore-loopback](https://github.com/taney/luci-app-sidestore-loopback) 的无状态地址交换思路。

| 项目 | taney/luci-app-sidestore-loopback | 本项目 |
| --- | --- | --- |
| nftables 入口 | IP prerouting，priority -350 | netdev ingress，priority -500 |
| 匹配接口 | 指定逻辑接口，如 br-lan、wg0 | 动态获取 Linux LAN 网桥成员接口 |
| 原理 | 无状态源/目标 IPv4 地址交换 | 同样的地址交换，提前至网桥处理前 |
| 主要目标 | OpenWrt 25.12+ LuCI 应用 | fw4 固件，重点适配已验证的 QSDK 5.4 桥接问题 |
| 配置 | LuCI 图形界面 | UCI / Shell |
| 安装 | 上游 APK 软件包 | 独立 Shell 安装脚本，可用于采用 opkg 或 apk 的固件 |
| 三层 VPN 接口 | 上游支持配置 WireGuard 等接口 | 当前仅实现桥接 LAN |
| 热插拔 | 上游服务按配置加载 | 按成员接口及 LAN 事件自动重建专属规则表 |

普通 OpenWrt 环境中，上游 prerouting 方案仍可适用。若已经稳定工作，可继续使用。Hairpin NAT 通常采用连接跟踪进行 DNAT/SNAT，本项目采用无状态地址交换，避免固定服务端地址及 NAT 会话依赖。

## 安装

### 前提

- 具有路由器 root SSH 权限，使用 fw4 和 nftables。
- 可执行 `nft`、`fw4`、`uci`、`ip`、`flock`、`awk`。若缺少命令，使用与当前固件和架构匹配的软件源安装对应依赖。
- iPhone 连接该路由器的 Wi-Fi，且其默认网关能够到达该路由器。
- 目标 IP 不与真实 LAN 子网冲突。未启用 LAN 内部转发的网络须先确认适当的转发策略。
- 旧回环方案的迁移方式见下文。

### 1. 获取源码并传输到路由器

从 GitHub 下载本仓库源码压缩包并解压。在电脑上将整个项目打包成 tar.gz，再通过 SSH 传输，例如：

```sh
# 在电脑上执行，替换实际项目目录和路由器地址。
tar -czf openwrt-sidestore-loopback.tar.gz openwrt-sidestore-loopback/
scp -O openwrt-sidestore-loopback.tar.gz root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

`-O` 适用于只支持传统 SCP 协议的 Dropbear 服务端。

在路由器中：

```sh
cd /tmp
tar -xzf openwrt-sidestore-loopback.tar.gz
cd openwrt-sidestore-loopback
```

### 2. 检查及安装

如果 LAN 网桥不是 `br-lan`，初次安装前编辑源码目录中的 `root/etc/config/sidestore_ingress`，填写实际网桥名称。若已经安装，检查会使用路由器上的现有 UCI 配置。

```sh
sh install.sh --check
sh install.sh
```

兼容性检查使用 `nft -c`，不加载规则。安装时：

- 备份原防火墙配置及已有项目文件，打印备份目录。
- 复制项目独立的 UCI 配置、加载脚本及 hotplug 脚本。
- 使用 nftables 单个事务创建或替换 `netdev sidestore_ingress`。
- 注册自己的 fw4 脚本 include，使规则随防火墙启动和重载自动生效。
- 在 LAN 网桥及新成员接口事件发生时重新获取实际接口和路由网段。

安装过程不需要重启防火墙、网络、代理服务或路由器。它不会修改全局混杂模式、硬件加速开关、sysctl 转发策略及其他 nftables 表。

## 配置和维护

项目配置文件为 `/etc/config/sidestore_ingress`。

| 选项 | 默认值 | 作用 |
| --- | --- | --- |
| enabled | 1 | 启用或关闭回环 |
| bridge | br-lan | Linux LAN 网桥名称 |
| target_ip | 10.7.0.1 | 被反射的目标 IPv4 地址 |
| source_cidr | auto | 从选定网桥的 connected IPv4 路由提取网段；也可指定 CIDR |

修改配置：

```sh
uci set sidestore_ingress.main.bridge='br-lan'
uci set sidestore_ingress.main.target_ip='10.7.0.1'
uci set sidestore_ingress.main.source_cidr='auto'
uci commit sidestore_ingress

/usr/libexec/sidestore-ingress check
/usr/libexec/sidestore-ingress refresh
```

如果需要手动限制允许反射的源地址，例如某个 LAN 网段，可使用：

```sh
uci set sidestore_ingress.main.source_cidr='192.168.1.0/24'
uci commit sidestore_ingress
/usr/libexec/sidestore-ingress check
/usr/libexec/sidestore-ingress refresh
```

查看防火墙加载项及运行时规则：

```sh
uci show firewall.sidestore_ingress
/usr/libexec/sidestore-ingress status
```

注册的 UCI 防火墙 include 等效于在 LuCI 自定义规则中执行 `/usr/libexec/sidestore-ingress refresh`，安装器已完成注册。参数统一通过上述 UCI 配置维护。

LAN 端口变化时系统会尝试自动更新；如果某个衍生固件没有对应的 hotplug 通知，可手动运行 refresh。每次完整重建会重置本项目计数器。

### 关闭及恢复

```sh
uci set sidestore_ingress.main.enabled='0'
uci commit sidestore_ingress
/usr/libexec/sidestore-ingress refresh
```

恢复时将 `enabled` 设为 `1` 并再次 refresh。

## 验证回环

如有 tcpdump，可在路由器上抓包：

```sh
tcpdump -p -ni br-lan host 10.7.0.1
```

`-p` 关闭 tcpdump 默认的混杂模式请求，适用于复测本项目所解决的故障。必要时在实际 Wi-Fi 成员接口上抓包。

如计数器始终为零，检查 Wi-Fi 所在网桥、客户端路由、源网段以及是否有旧规则提前处理同一地址。如果计数增长而应用仍报错，检查 LAN 同区转发及应用的设备配对、服务器连接状态。TCP 49152 完成握手只验证网络层的一部分，实际续签仍需要应用层成功。

## 卸载

从原项目目录运行：

```sh
sh uninstall.sh
```

卸载器删除本项目的 fw4 include、hotplug 脚本、专属 nftables 表和配置文件。使用 `sh uninstall.sh --keep-config` 可保留已禁用的配置。

卸载仅删除本项目创建的条目。此前禁用的其他回环方案可以由其自身安装方法恢复。

## 持久化与固件升级

安装后支持正常重启及 fw4 重新加载。刷写新系统时，OpenWrt 的 sysupgrade 对手动安装的文件保留行为取决于设备和升级设置。升级前保存 UCI 配置，升级后重新运行兼容性检查与安装脚本。

## 项目目录

```text
.
├── README.md
├── README.en.md
├── LICENSE
├── NOTICE
├── install.sh
├── uninstall.sh
└── root/
    ├── etc/
    │   ├── config/sidestore_ingress
    │   └── hotplug.d/
    │       ├── iface/95-sidestore-ingress
    │       └── net/95-sidestore-ingress
    └── usr/libexec/sidestore-ingress
```

## 测试范围与反馈

已在 QSDK 12.5 的实机上验证 netdev ingress 规则，无 tcpdump 混杂模式时 AltStore 可连续续签。该发布版的规则生成器也在相同设备通过 nftables dry-run 检查。发布版的安装、重复安装、卸载流程通过本地模拟测试，尚未在实体路由器执行完整生命周期测试。

欢迎提交兼容性反馈，建议提供：

```sh
ubus call system board
uname -r
nft --version
/usr/libexec/sidestore-ingress status
```

发布诊断前请删去设备标识、MAC 地址及不希望公开的网段。

## 致谢和许可证

感谢 [taney/luci-app-sidestore-loopback](https://github.com/taney/luci-app-sidestore-loopback) 提供无状态回环的原始思路。此实现针对网桥入站路径及 QSDK 环境重新编写规则生成与部署逻辑。

本项目使用 [Apache License 2.0](LICENSE)。第三方项目说明见 [NOTICE](NOTICE)。
