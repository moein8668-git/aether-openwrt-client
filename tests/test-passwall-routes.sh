#!/bin/sh
# All writes go to temporary UCI packages. No system service calls.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
command -v uci >/dev/null || { echo 'UCI unavailable, skipping Passwall2 package tests'; exit 0; }
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
mkdir "$dir/config" "$dir/delta"
cp "$ROOT/files/etc/config/aether" "$dir/config/aether"
if [ -n "${1:-}" ]; then
	cp "$1" "$dir/config/passwall2"
else
	printf "config global\n\toption localhost_proxy '1'\n\toption node_socks_port '1070'\n" >"$dir/config/passwall2"
fi
UCI="uci -c $dir/config -t $dir/delta"
. "$ROOT/files/usr/share/aether/validate.sh"
eval "$(sed -n '/^PW_CFG=/,/^# Use the exact companion/{ /^# Use the exact companion/!p; }' "$ROOT/files/usr/bin/aether-ctl")"
uci_get() { $UCI -q get "aether.main.$1" || :; }
log_info() { :; }
log_err() { :; }
log_warn() { :; }
log_key() { :; }
if ! command -v validate_data >/dev/null; then
	validate_data() {
		case "$1:$2" in ip4addr:0.0.0.0|ip4addr:127.0.0.1|ip4addr:127.0.0.2|ip6addr:::|ip6addr:fd00::12) return 0 ;; esac
		return 1
	}
fi
reject() { if do_passwall_add_node >/dev/null; then echo "Unexpected add: $1"; exit 1; fi; }
set_pw() { $UCI set "passwall2.@global[0].$1"; $UCI commit passwall2; }
set_ae() { $UCI set "aether.main.$1"; $UCI commit aether; }
reject localhost
set_pw localhost_proxy=0
set_pw node_socks_port=1819
reject main-port
set_pw node_socks_port=1820
set_ae tor_mode=reverse
reject tor-port
set_pw node_socks_port=1070
set_ae tor_http=127.0.0.1:1070
reject tor-http
set_ae tor_http=''
set_ae upstream_proxy=socks5://127.0.0.1:1070
reject loop
set_ae upstream_proxy=''
for carrier in tor psiphon; do
	for protocol in masque gool; do
		set_ae tor_mode=off
		set_ae psiphon_mode=off
		set_ae "${carrier}_mode=reverse"
		set_ae "protocol=$protocol"
		target=1819
		if [ -n "${XRAY:-}" ]; then
			target=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
			set_ae "socks_listen=0.0.0.0:$target"
		fi
		do_passwall_add_node
		[ "$($UCI get passwall2.aether_node.address)" = 127.0.0.1 ]
		[ "$($UCI get passwall2.aether_node.port)" = "$target" ]
		[ "$($UCI get passwall2.aether_node.protocol)" = socks ]
		if [ -n "${XRAY:-}" ]; then
			python3 "$ROOT/tests/test-passwall-xray.py" "$($UCI get passwall2.aether_node.address)" "$($UCI get passwall2.aether_node.port)"
		fi
		do_passwall_status >"$dir/status"
		grep -q '^node_found=1$' "$dir/status"
		reject duplicate
		$UCI delete passwall2.aether_node
		$UCI commit passwall2
	done
done
set_ae 'socks_listen=[fd00::12]:1909'
pw_set_host_port
[ "$PW_AE_HOST" = fd00::12 ] && [ "$PW_AE_PORT" = 1909 ] || exit 1
set_ae command_mode=manual
set_ae 'custom_command=--tor-reverse --masque --bind [::]:1940 --tor-bind 127.0.0.1:1941'
do_passwall_add_node
[ "$($UCI get passwall2.aether_node.address)" = ::1 ]
[ "$($UCI get passwall2.aether_node.port)" = 1940 ]
set_pw node=aether_node
if do_passwall_localhost on; then echo 'Allowed a direct router loop'; exit 1; fi
[ "$(pw_global_get localhost_proxy)" = 0 ]
$UCI rename passwall2.aether_node=renamed
$UCI set passwall2.renamed.remarks=local
$UCI commit passwall2
set_pw enabled=0
set_pw node=renamed
if do_passwall_localhost on; then echo 'Allowed a renamed router loop'; exit 1; fi
[ "$(pw_global_get localhost_proxy)" = 0 ]
$UCI set passwall2.renamed.port=1999
$UCI commit passwall2
do_passwall_localhost on
[ "$(pw_global_get localhost_proxy)" = 1 ]
do_passwall_localhost off
set_ae command_mode=generated
set_ae socks_listen=0.0.0.0:1819
$UCI set passwall2.renamed.port=1819
for host in 127.0.0.2 localhost $(if command -v validate_data >/dev/null; then ip -4 addr show | awk '$1=="inet" {split($2,a,"/");print a[1]}'; fi); do
	$UCI set "passwall2.renamed.address=$host"
	$UCI commit passwall2
	if do_passwall_localhost on; then echo 'Allowed a local wildcard loop'; exit 1; fi
done
$UCI set passwall2.renamed.address=192.0.2.123
$UCI commit passwall2
do_passwall_localhost on
do_passwall_localhost off
echo 'Passwall2 UCI routes, port collisions, duplicate protection and manual IPv6 passed'
