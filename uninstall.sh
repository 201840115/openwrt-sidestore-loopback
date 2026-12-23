#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

runner=/usr/libexec/sidestore-ingress
section=firewall.sidestore_ingress
config=/etc/config/sidestore_ingress

[ "$(id -u)" -eq 0 ] || { echo 'Run as root on the router' >&2; exit 1; }
case "${1:-}" in
    ''|--keep-config) ;;
    *) echo "Usage: $0 [--keep-config]" >&2; exit 1 ;;
esac

command -v uci >/dev/null 2>&1 || { echo 'Missing uci' >&2; exit 1; }
command -v nft >/dev/null 2>&1 || { echo 'Missing nft' >&2; exit 1; }

if [ ! -x "$runner" ] && nft list table netdev sidestore_ingress >/dev/null 2>&1; then
    echo 'Rule table exists, but its owner script is missing. Review it before removal:' >&2
    echo '  nft list table netdev sidestore_ingress' >&2
    exit 1
fi

existing=$(uci -q get "$section" || true)
if [ -n "$existing" ]; then
    if [ "$existing" != include ] ||
       [ "$(uci -q get "$section.path" || true)" != "$runner" ]; then
        echo "Refusing to remove an unrelated firewall entry: $section" >&2
        exit 1
    fi
    [ -z "$(uci -q changes firewall)" ] || {
        echo 'Save or discard pending firewall UCI changes before uninstalling.' >&2
        exit 1
    }
    uci -q delete "$section"
    uci commit firewall
fi

# Remove event hooks before stopping the live table so it cannot be recreated.
rm -f /etc/hotplug.d/net/95-sidestore-ingress
rm -f /etc/hotplug.d/iface/95-sidestore-ingress

if [ -x "$runner" ]; then
    if [ -f "$config" ]; then
        # Disable first to prevent an already queued event from restoring rules.
        # Direct UCI staging must be committed only to this package.
        uci set sidestore_ingress.main.enabled=0
        uci commit sidestore_ingress
    fi
    "$runner" stop
    rm -f "$runner"
fi

if [ "${1:-}" != --keep-config ]; then
    rm -f "$config"
else
    printf '%s\n' "Retained disabled configuration: $config"
fi

printf '%s\n' 'Uninstalled. The firewall and network were not restarted.'
