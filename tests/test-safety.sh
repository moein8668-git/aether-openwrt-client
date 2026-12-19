#!/bin/sh
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
. "$ROOT/files/usr/share/aether/validate.sh"
dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
cd "$dir"
printf '%s\n' 'unknown_format=true' > aether.toml
touch aether-masque.toml unrelated.toml aether-lastconn.toml
ln -s unrelated.toml aether-secondary.toml
remove_empty_identities "$dir/aether.toml"
test -s aether.toml
test ! -e aether-masque.toml
test -L aether-secondary.toml
test -f unrelated.toml
test -f aether-lastconn.toml

eval "$(sed -n '/^remove_transports() {/,/^}/p' "$ROOT/uninstall.sh")"
mkdir pt receipts
touch pt/other pt/lyrebird pt/psiphon-tunnel-core
remove_transports pt receipts
test -f pt/lyrebird
touch pt/extra-transport
for name in lyrebird psiphon-tunnel-core extra-transport; do
	sha256sum "pt/$name" > "receipts/$name.sha256"
done
echo changed > pt/lyrebird
remove_transports pt receipts
test -s pt/lyrebird
test -f pt/other
test ! -e pt/psiphon-tunnel-core
test ! -e pt/extra-transport

CTL="$ROOT/files/usr/bin/aether-ctl"
eval "$(sed -n '/^pw_apply() (/,/^)/p; /^do_passwall_add_node() {/,/^}/p; /^do_passwall_localhost() {/,/^}/p' "$CTL")"
PW_CFG=passwall2 PW_NODE=aether_node UCI=mock_uci
pw_installed() { return 0; }
pw_global_get() { echo 0; }
pw_node_sections() { :; }
pw_route_risk() { :; }
pw_set_host_port() { PW_AE_HOST=127.0.0.1; PW_AE_PORT=1819; }
log_err() { :; }
log_info() { echo success; }
log_warn() { :; }
mock_uci() {
	if [ "$1" = -q ]; then return 1; fi
	if [ "$1" = changes ]; then
		if [ "$failure" = pending ]; then echo pending; fi
		return 0
	fi
	[ "$1" = -t ] && [ -d "$2" ] || exit 2
	echo "$3" >> writes
	[ "$failure" != "$3" ]
}
for failure in pending set commit; do
	: > writes
	if out="$(do_passwall_add_node)"; then exit 1; fi
	test -z "$out"
	if out="$(do_passwall_localhost off)"; then exit 1; fi
	test -z "$out"
	if [ "$failure" != commit ]; then ! grep -q commit writes || exit 1; fi
	if [ "$failure" = pending ]; then test ! -s writes; fi
done
failure=none
test "$(do_passwall_add_node)" = success
# OpenWrt -P disables commits even when uci reports success.
if command -v uci >/dev/null; then
	mkdir config delta
	echo "config global 'test'" > config/pwtest
	UCI="uci -c $PWD/config -t $PWD/delta"
	PW_CFG=pwtest
	pw_apply test.value=good
	grep -q good config/pwtest
	$UCI set pwtest.test.value=pending
	if pw_apply test.value=wrong; then exit 1; fi
	test "$($UCI get pwtest.test.value)" = pending
fi

eval "$(sed -n '/^save_handshake() (/,/^)/p' "$CTL")"
HANDSHAKE_FILE="$dir/helper"
CFG=aether.main
UCI=helper_uci
helper_uci() {
	[ "$1" != changes ] || return 0
	[ "$1" = -t ] && [ -d "$2" ] && [ "$3" != "$failure" ]
}
url='socks5://user:example@127.0.0.1:1080'
for failure in set commit; do
	rm -f "$HANDSHAKE_FILE"
	if save_handshake "$url"; then exit 1; fi
	test ! -e "$HANDSHAKE_FILE"
	echo original > "$HANDSHAKE_FILE"
	if save_handshake "$url"; then exit 1; fi
	test "$(cat "$HANDSHAKE_FILE")" = original
	if save_handshake ""; then exit 1; fi
	test "$(cat "$HANDSHAKE_FILE")" = original
done
failure=none
save_handshake "$url"
test "$(cat "$HANDSHAKE_FILE")" = "$url"
save_handshake ""
test ! -e "$HANDSHAKE_FILE"

for file in "$CTL" "$ROOT/update.sh"; do
	eval "$(sed -n '/^valid_update_args() {/,/^}/p' "$file")"
	valid_update_args --client V0.10.0 --version v2.4.0 --start
	valid_update_args --client=main --check
	valid_update_args --client 0.4.2
	if valid_update_args --client '../main' ||
	   valid_update_args --client 'v0.10.0 --start' ||
	   valid_update_args --client main --client=v0.4 ||
	   valid_update_args --uninstall ||
	   valid_update_args --purge ||
	   valid_update_args --client; then exit 1; fi
	valid_update_args --version v2.5.0 --start
	valid_update_args --non-interactive --version=v2.4.0
	if valid_update_args --version 'v2.5.0 --force-config' ||
	   valid_update_args '--version=v2.5.0 --start' ||
	   valid_update_args --version 'v2.*.0' ||
	   valid_update_args --version v2.5.0 --version v2.4.0 ||
	   valid_update_args --version; then exit 1; fi
done
