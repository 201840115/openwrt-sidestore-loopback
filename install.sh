#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

project=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
runner=/usr/libexec/sidestore-ingress
config=/etc/config/sidestore_ingress
net_hook=/etc/hotplug.d/net/95-sidestore-ingress
iface_hook=/etc/hotplug.d/iface/95-sidestore-ingress
section=firewall.sidestore_ingress

die() {
    printf 'install: %s\n' "$*" >&2
    exit 1
}

[ "$(id -u)" -eq 0 ] || die "Run this script as root on the router"

for command in nft fw4 uci ip flock awk; do
    command -v "$command" >/dev/null 2>&1 || die "Missing dependency: $command"
done
[ -f /etc/config/firewall ] || die "OpenWrt firewall configuration was not found"

if [ -f "$config" ]; then
    config_dir=/etc/config
else
    config_dir="$project/root/etc/config"
fi

case "${1:-}" in
    --check)
        SIDESTORE_CONFIG_DIR="$config_dir" sh "$project/root$runner" check
        exit 0
        ;;
    '') ;;
    *) die "Usage: $0 [--check]" ;;
esac

[ -z "$(uci -q changes firewall)" ] ||
    die "Save or discard pending firewall UCI changes before installation"

existing_section=$(uci -q get "$section" || true)
if [ -n "$existing_section" ]; then
    [ "$existing_section" = include ] &&
        [ "$(uci -q get "$section.path" || true)" = "$runner" ] &&
        [ "$(uci -q get "$section.type" || true)" = script ] ||
        die "Firewall section $section already belongs to a different include"
fi

if [ ! -x "$runner" ] && nft list table netdev sidestore_ingress >/dev/null 2>&1; then
    die "netdev sidestore_ingress already exists and is not managed by this installation"
fi

# Validate kernel support and the selected bridge before installing any files.
SIDESTORE_CONFIG_DIR="$config_dir" sh "$project/root$runner" check

# Existing implementations may match the same destination before this one.
if nft list table ip sidestore >/dev/null 2>&1 ||
   nft list chain inet fw4 sidestore_loopback >/dev/null 2>&1 ||
   nft list table netdev sidestore_loopback >/dev/null 2>&1; then
    printf '%s\n' 'Notice: another loopback implementation is active. See the migration section of README.md.'
fi

umask 077
backup=$(mktemp -d /root/sidestore-ingress-backup.XXXXXX)
for path in /etc/config/firewall "$config" "$runner" "$net_hook" "$iface_hook"; do
    if [ -e "$path" ]; then
        mkdir -p "$backup$(dirname "$path")"
        cp -p "$path" "$backup$path"
    fi
done
printf 'Backup: %s\n' "$backup"

new_include=0
rules_applied=0
installed=0
rollback() {
    result=$?
    trap - EXIT
    if [ "$installed" -eq 1 ]; then
        exit "$result"
    fi
    printf 'Installation failed; restoring project files from %s\n' "$backup" >&2
    if [ "$new_include" -eq 1 ]; then
        uci -q revert "$section" || true
        if [ "$(uci -q get "$section.path" || true)" = "$runner" ]; then
            uci -q delete "$section" && uci commit firewall || true
        fi
    fi

    # A failed nft transaction leaves the old table intact.
    if [ "$rules_applied" -eq 1 ] && [ ! -e "$backup$runner" ]; then
        "$runner" stop || true
    fi
    for path in "$net_hook" "$iface_hook" "$runner" "$config"; do
        if [ -e "$backup$path" ]; then
            cp -p "$backup$path" "$path" || true
        else
            rm -f "$path"
        fi
    done
    if [ "$rules_applied" -eq 1 ] && [ -x "$runner" ] && [ -f "$config" ]; then
        "$runner" refresh || true
    fi
    exit "$result"
}
trap rollback EXIT
trap 'exit 1' HUP INT TERM

mkdir -p /usr/libexec /etc/hotplug.d/net /etc/hotplug.d/iface
cp "$project/root$runner" "$runner"
chmod 755 "$runner"
if [ ! -f "$config" ]; then
    cp "$project/root$config" "$config"
    chmod 644 "$config"
fi

# The live transaction touches only netdev sidestore_ingress.
"$runner" refresh
rules_applied=1

for path in "$net_hook" "$iface_hook"; do
    cp "$project/root$path" "$path"
    chmod 755 "$path"
done

if [ -z "$existing_section" ]; then
    new_include=1
    uci set "$section=include"
    uci set "$section.type=script"
    uci set "$section.path=$runner"
    uci set "$section.fw4_compatible=1"
    uci set "$section.enabled=1"
    uci commit firewall
fi

installed=1
printf '%s\n' 'Installed. No firewall or network restart was required.'
printf 'Inspect active rules with %s status\n' "$runner"
