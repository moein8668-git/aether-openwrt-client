#!/bin/sh
# uninstall.sh — Remove Aether OpenWrt Client
#
# Usage (on the router):
#   ./uninstall.sh           # remove files
#   ./uninstall.sh --purge   # also remove config and identity data

set -e
umask 077

PURGE=0
for arg in "$@"; do
    case "$arg" in
        --purge) PURGE=1 ;;
        -h|--help)
            echo "Usage: $0 [--purge]"
            exit 0
            ;;
        *)
            echo "Unknown option: $arg" >&2
            exit 1
            ;;
    esac
done

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
RESET='\033[0m'

info()  { printf "${GREEN}[+]${RESET} %s\n" "$*"; }
warn()  { printf "${YELLOW}[!]${RESET} %s\n" "$*"; }
error() { printf "${RED}[-]${RESET} %s\n" "$*" >&2; }

if [ "$(id -u)" -ne 0 ]; then
    error "Run as root on the OpenWrt device"
    exit 1
fi

echo "========================================="
echo " Aether OpenWrt Client Uninstaller"
echo " Purge: $([ "$PURGE" -eq 1 ] && echo yes || echo no)"
echo "========================================="
echo ""

lock=/var/run/aether-maintenance.lock
mkdir "$lock" 2>/dev/null || { error "Cannot acquire Aether maintenance lock."; exit 1; }
trap 'rmdir "$lock"' EXIT
trap 'exit 1' HUP INT TERM

info "Stopping Aether..."
/etc/init.d/aether stop 2>/dev/null || true
/etc/init.d/aether disable 2>/dev/null || true

info "Removing files..."
rm -f /usr/bin/aether
rm -f /usr/bin/aether-ctl
rm -f /usr/bin/aether-run /usr/share/aether/validate.sh /usr/share/aether/monitor.sh
rm -f /usr/bin/aether-watchdog
# Only remove transports whose contents still match this installation.
remove_transports() {
    local dir="$1" receipts="$2" name file receipt
    for receipt in "$receipts"/*.sha256; do
        [ -s "$receipt" ] && [ ! -L "$receipt" ] || continue
        name="${receipt##*/}"
        file="$dir/${name%.sha256}"
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        if sha256sum "$file" | cmp -s - "$receipt"; then
            rm -f "$file"
        fi
    done
    rmdir "$dir" 2>/dev/null || true
}
remove_transports /usr/bin/pt /usr/share/aether
rm -rf /usr/share/aether
rm -f /etc/init.d/aether
# Retire only the unmodified legacy rpcd handler.
legacy=/usr/libexec/rpcd/luci-app-aether
if [ "$(sha256sum "$legacy" 2>/dev/null | cut -d' ' -f1)" = 1cd6d14df08a14789b9b9a170e45c38708fdda500f80dc8ffb645c8608117c4c ]; then
    rm -f "$legacy"
fi
rm -f /usr/share/rpcd/acl.d/luci-app-aether.json
rm -f /usr/share/luci/menu.d/luci-app-aether.json
rm -f /www/luci-static/resources/view/aether.js

if [ "$PURGE" -eq 1 ]; then
    warn "Purging config and identity data..."
    for path in /var/run/aether-tor/bridges /var/run/aether-psiphon/profile.json /var/run/aether-psiphon/recent; do
        dir=${path%/*}
        if [ -L "$dir" ]; then
            warn "Skipping linked runtime directory $dir"
            continue
        fi
        rm -f "$path"
        rmdir "$dir" 2>/dev/null || true
    done
    rm -f /etc/config/aether
    rm -rf /etc/aether
fi

rm -f /tmp/luci-indexcache 2>/dev/null || true
rm -rf /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd restart 2>/dev/null || true
/etc/init.d/uhttpd restart 2>/dev/null || true

echo ""
info "Aether OpenWrt Client removed."
[ "$PURGE" -eq 1 ] && info "Config and identity data purged."
echo ""
