# OpenWrt SideStore Loopback

[简体中文](README.md) · [Apache-2.0](LICENSE)

A stateless IPv4 loopback reflector for OpenWrt and QSDK routers. It sends packets destined for `10.7.0.1` back to their originating LAN client, allowing compatible iOS tools to access their own device services without LocalDevVPN.

The implementation addresses a bridge-specific failure observed with QSDK 12.5, where a prerouting rule matched packets but reflection only worked while tcpdump was capturing in promiscuous mode. AltStore signing was verified after the fix with LocalDevVPN and packet capture turned off.

## Compatibility

| Environment | Status |
| --- | --- |
| QWRT 25.12.2 / QSDK 12.5, Linux 5.4.213, nftables 1.0.8, fw4 | Verified |
| Official OpenWrt 22.03, 23.05, 24.10 and 25.12 with fw4 | Intended compatibility, not individually tested |
| Other QSDK, ImmortalWrt and OpenWrt derivatives | Run the compatibility check first |
| fw3-only / legacy iptables firmware | Unsupported |
| Layer-3 VPN interfaces, IPv6 and VLAN-tagged ingress frames | Unsupported |

Official OpenWrt switched to fw4 by default in [22.03](https://lists.openwrt.org/pipermail/openwrt-devel/2022-September/039343.html). QSDK firmware version labels do not necessarily indicate the upstream kernel version. The kernel and nftables must support the netdev ingress hook, IPv4 address rewriting and `notrack`.

The installation script validates the actual rules on the device with `nft -c` before changing the running firewall.

## How it works

An iPhone at `192.168.1.100` sends a connection toward `10.7.0.1`, for example:

```text
192.168.1.100:55000 → 10.7.0.1:49152
                          │
                 LAN ingress interface
                 nft netdev / priority -500
                          │
10.7.0.1:55000 → 192.168.1.100:49152
                          │
                  LAN IP forwarding
```

The reply undergoes the same stateless exchange. TCP and UDP ports are preserved. Each client receives its own reflected traffic, so multiple devices can use the same router.

The following is an illustrative generated rule. The installed program discovers the real member interface, gateway MAC and LAN source networks.

```nft
table netdev sidestore_ingress {
    chain ingress_1 {
        type filter hook ingress device "wlan0" priority -500; policy accept;
        ether type ip ether daddr 02:00:00:00:00:01 ip saddr { 192.168.1.0/24 } ip daddr 10.7.0.1 counter ip daddr set ip saddr ip saddr set 10.7.0.1 notrack
    }
}
```

The match is limited to Ethernet IPv4 packets arriving on a member of the configured LAN bridge, destined for the bridge MAC and loopback target, and originating from an allowed LAN subnet.

## Related project

The stateless address exchange is inspired by [taney/luci-app-sidestore-loopback](https://github.com/taney/luci-app-sidestore-loopback).

| Feature | Upstream project | This project |
| --- | --- | --- |
| Hook | IP prerouting, priority -350 | netdev ingress, priority -500 |
| Interfaces | Configured logical interfaces such as br-lan and wg0 | Discovered Linux bridge member ports |
| Focus | OpenWrt 25.12+ LuCI application | fw4 and the verified QSDK 5.4 bridge problem |
| Configuration | LuCI GUI | UCI and shell |
| Distribution | Upstream APK package | Standalone shell installer |
| Layer-3 VPN | Supported by the upstream design | Bridged LAN only |
| Address exchange | Stateless | Stateless, before bridge processing |

Use the upstream project where its logical-interface prerouting implementation is appropriate and stable. Unlike conventional hairpin NAT, the stateless approach requires no DNAT/SNAT connection state or fixed destination device.

## Installation

### Requirements

- Root SSH access to a router running fw4 and nftables.
- Available commands: `nft`, `fw4`, `uci`, `ip`, `flock`, `awk`. Obtain missing dependencies from the package feed matching your firmware and architecture.
- An IPv4 LAN bridge with same-zone forwarding permitted.
- An iPhone connected to that LAN, with the router used for traffic to the selected target IP. The target should be outside the assigned LAN network.

Download and extract the complete repository. The following commands are an example from your computer. Replace the router address and local directory name as appropriate.

```sh
tar -czf openwrt-sidestore-loopback.tar.gz openwrt-sidestore-loopback/
scp -O openwrt-sidestore-loopback.tar.gz root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

The `-O` option is useful for Dropbear servers that support traditional SCP.

On the router:

```sh
cd /tmp
tar -xzf openwrt-sidestore-loopback.tar.gz
cd openwrt-sidestore-loopback
sh install.sh --check
sh install.sh
```

Before a first install on a bridge other than `br-lan`, edit `root/etc/config/sidestore_ingress` with the actual bridge name. On an existing installation the check reads the installed UCI configuration instead.

The installer:

- Backs up the firewall configuration and any prior project files.
- Installs a separate UCI configuration and dedicated hotplug handlers.
- Creates or replaces its own nftables table in one transaction.
- Adds a dedicated fw4 UCI script include for startup and reload.
- Refreshes member-interface rules on network events.

A firewall reload, network restart, router reboot or global offload change is unnecessary to apply the installation.

## Configuration

The installed config file is `/etc/config/sidestore_ingress`.

| Option | Default | Meaning |
| --- | --- | --- |
| enabled | 1 | Enable reflection |
| bridge | br-lan | Linux LAN bridge name |
| target_ip | 10.7.0.1 | Reflection target |
| source_cidr | auto | Detect connected IPv4 subnets, or specify a source CIDR |

For example:

```sh
uci set sidestore_ingress.main.bridge='br-lan'
uci set sidestore_ingress.main.target_ip='10.7.0.1'
uci set sidestore_ingress.main.source_cidr='auto'
uci commit sidestore_ingress
/usr/libexec/sidestore-ingress check
/usr/libexec/sidestore-ingress refresh
```

To restrict the source to one configured subnet:

```sh
uci set sidestore_ingress.main.source_cidr='192.168.1.0/24'
uci commit sidestore_ingress
/usr/libexec/sidestore-ingress check
/usr/libexec/sidestore-ingress refresh
```

Display the persistent loading entry and running rules.

```sh
uci show firewall.sidestore_ingress
/usr/libexec/sidestore-ingress status
```

The installer already registers the equivalent of adding `/usr/libexec/sidestore-ingress refresh` to LuCI's custom rules. The UCI configuration is the central place to change parameters.

Hotplug events refresh the table when LAN interfaces appear or change. If a vendor firmware omits the expected event, manually run `refresh`. A full table rebuild resets its counters.

To disable the rule persistently:

```sh
uci set sidestore_ingress.main.enabled='0'
uci commit sidestore_ingress
/usr/libexec/sidestore-ingress refresh
```

Set `enabled` back to `1` and run `refresh` to re-enable.

## Verify

For diagnostics, capture without requesting promiscuous mode:

```sh
tcpdump -p -ni br-lan host 10.7.0.1
```

Capture on the actual Wi-Fi/LAN member interface if necessary. If counters are zero, examine the bridge membership, client route, source network and any existing loopback implementations. If the counters increase but the application fails, check same-zone forwarding and application pairing or remote-server status.

## Uninstall

Run from the extracted project directory:

```sh
sh uninstall.sh
```

To retain this project's disabled configuration:

```sh
sh uninstall.sh --keep-config
```

The uninstaller removes the project's script include, hotplug scripts, owned netdev table and, by default, its configuration file. No global firewall or network restart is needed.

If reinstalling with a retained disabled config, explicitly set `enabled` back to `1` and refresh.

## Reboots and firmware upgrades

Normal reboots and fw4 reloads are covered by the registered script include and network events. A firmware sysupgrade may remove manually installed files depending on the image and upgrade settings. Save your UCI configuration, re-run the compatibility check, and reinstall after replacing the firmware.

## Validation and contributions

The underlying ingress rule has been tested on the QSDK 12.5 device listed above with promiscuous capture disabled and repeated AltStore signing. The release rule generator also passes an nftables dry run on that device. The release installer, repeated installation and uninstaller pass a local mocked lifecycle test. A complete physical-router installation lifecycle has not been tested.

When reporting compatibility include the results of:

```sh
ubus call system board
uname -r
nft --version
/usr/libexec/sidestore-ingress status
```

Remove MAC addresses, device identifiers and private network information you do not wish to publish. 

## Credits and license

Thanks to [taney/luci-app-sidestore-loopback](https://github.com/taney/luci-app-sidestore-loopback) for the original stateless loopback design. This implementation introduces an ingress-based rule generator and its own installation and hotplug logic for the bridge compatibility case.

Released under the [Apache License, Version 2.0](LICENSE). See [NOTICE](NOTICE) for attribution.
