#!/bin/sh
# Exercise the real init entry point without starting processes or touching /etc.
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
. "$ROOT/files/usr/share/aether/validate.sh"
eval "$(sed '\|^\. /usr/share/aether/validate.sh|d' "$ROOT/files/etc/init.d/aether")"
RUNNER=/bin/sh
core_version() { echo "$version"; }
logger() { :; }
remove_empty_identities() { :; }
config_load() { :; }
config_get_bool() { watchdog_enabled=0; }
config_get() {
	local setting
	# Names come from the init script, never from the setting values.
	eval "setting=\${test_$3-\$4}"
	export "$1=$setting"
}
procd_open_instance() { :; }
procd_close_instance() { :; }
procd_set_param() { printf '%s ' "$@"; }
procd_append_param() { shift; printf '%s ' "$@"; }
if ! command -v validate_data >/dev/null; then
	validate_data() {
		case "$1:$2" in ip6addr:::ffff:127.0.0.1|ip6addr:::FFFF:7F00:1) return 0 ;; esac
		case "$1:$2" in ip4addr:127.0.0.1|ip4addr:0.0.0.0|ip6addr:0:0:0:0:0:0:0:1|ip6addr:0:0:0:0:0:0:0:0|ip6addr:FD00:000a::1|ip6addr:fd00:a::1|ip6addr:::1|ip6addr:64:ff9b::) return 0 ;; esac
		return 1
	}
fi
fail() { echo "v2.5 test failed: $*" >&2; exit 1; }
run() { args="$(start_service)" || fail 'unexpected startup rejection'; }
has() { case "$args" in *"$1"*) ;; *) fail "missing $1" ;; esac; }
lacks() { case "$args" in *"$1"*) fail "unexpected $1" ;; esac; }
reject() { if start_service >/dev/null 2>&1; then fail "accepted $1"; fi; }

test_config_path=/tmp/aether-test.toml
test_opener=stun
test_nat64=GB,64:ff9b::/96
test_masque_sni=one.example,two.example
test_handshake_via=socks5://secret.example:1080
version=2.5.0
run
has '--masque '
has '--opener stun'
has '--masque-sni one.example,two.example'
has 'AETHER_USE_HANDSHAKE=1'
has '--h3 '
lacks secret
lacks --nat64
test_upstream_proxy=socks5://127.0.0.1:1080
reject 'helper URL with upstream'
test_upstream_proxy=''
test_ip_version=ipv6
reject 'IPv6-only handshake'
test_ip_version=ipv4
test_protocol=mim
run
has 'AETHER_USE_HANDSHAKE=1'
test_protocol=gool
run
has '--nat64 GB,64:ff9b::/96'
test_gool_mode=classic
run
lacks --nat64
lacks --opener
lacks AETHER_USE_HANDSHAKE
test_protocol=masque
test_http2_mode=1
reject 'HTTP/2 with helper'
test_handshake_via=''
run
has '--h2 '
lacks --opener
test_http2_mode=0
if valid_listeners '[::1]:1820' '[0:0:0:0:0:0:0:1]:1820' ||
	valid_listeners '127.0.0.1:1820' '[::ffff:127.0.0.1]:1820' ||
	valid_listeners '[::FFFF:7F00:1]:1820' '0.0.0.0:1820' ||
	valid_listeners '[FD00:000a::1]:1820' '[fd00:a::1]:1820' ||
	valid_listeners '[0:0:0:0:0:0:0:0]:1820' '127.0.0.1:1820'; then
	echo 'Missed IPv6 listener collision'; exit 1
fi
valid_listeners '[::1]:1820' '[0:0:0:0:0:0:0:1]:1821' '[fd00:a::1]:1820' || exit 1
valid_listeners '[::ffff:127.0.0.1]:1820' '127.0.0.1:1821' || exit 1
[ "$(listener_host_key '[::FFFF:7F00:1]')" = 127.0.0.1 ] || fail 'mapped listener key'
test_socks_listen='[::1]:65535'
run
has '--bind [::1]:65535'
for test_socks_listen in bad:123 0.0.0.0:0 127.0.0.1:65536 ::1:12; do reject "$test_socks_listen"; done
test_socks_listen=127.0.0.1:1
test_opener=bad
reject opener
test_opener=off
test_protocol=gool
test_gool_mode=modern
test_nat64=64:ff9b::/64
reject nat64
test_nat64=auto
test_masque_sni=bad,,list
reject masque_sni
version=2.4.0
run
lacks --opener
lacks --nat64
lacks --masque-sni
test_masque_sni=one.example
run
has '--masque-sni one.example'
version=2.5.0
test_command_mode=manual
test_custom_command='--bind 127.0.0.1:1888 --wg'
run
has '--bind 127.0.0.1:1888 --wg'
lacks --opener
lacks --nat64
lacks --masque-sni
test_custom_command='--bind=localhost:1888'
reject 'manual invalid bind'
test_custom_command='--bind 127.0.0.1:1888 --handshake-via socks5://user:secret@localhost:1080'
reject 'manual helper credentials'
version=''
reject 'unknown core'
test_command_mode=generated
test_protocol=masque
test_opener=''
test_masque_sni=''
test_dns=1.1.1.1,1.0.0.1
test_insecure=1
test_tor_pt_dir=/usr/bin/pt
test_psiphon_cdn_sets=vercel
test_http_proxy=127.0.0.1:8181
for version in 2.5.0 2.4.0; do
	for test_tor_mode in off tunnel reverse only; do
		for test_psiphon_mode in off tunnel reverse only; do
			case "$test_tor_mode:$test_psiphon_mode" in
				off:*|*:off|tunnel:tunnel|reverse:tunnel|tunnel:reverse) run ;;
				*) reject "$test_tor_mode:$test_psiphon_mode"; continue ;;
			esac
			has '--dns 1.1.1.1,1.0.0.1'
			if [ "$version" = 2.4.0 ]; then lacks --insecure; else has --insecure; fi
			if [ "$test_tor_mode" = off ]; then lacks --tor-pt-dir; else has '--tor-pt-dir /usr/bin/pt'; fi
			if [ "$test_psiphon_mode" = off ]; then lacks --psiphon-cdn-sets; else has '--psiphon-cdn-sets vercel'; fi
			case "$test_tor_mode:$test_psiphon_mode" in
				only:*|*:only) lacks --http-proxy; lacks --tor-bind; lacks --psiphon-bind ;;
				*) has '--http-proxy 127.0.0.1:8181' ;;
			esac
		done
	done
	test_tor_mode=tunnel
	test_psiphon_mode=tunnel
	test_psiphon_bind=127.0.0.1:1820
	reject 'duplicate SOCKS listeners'
	test_psiphon_bind=127.0.0.1:1821
	test_tor_http=0.0.0.0:1821
	reject 'wildcard collision'
	test_tor_http=127.0.0.1:65536
	reject 'bad Tor HTTP'
	test_tor_http=''
	test_psiphon_http=127.0.0.1:8181
	reject 'duplicate HTTP listeners'
	test_psiphon_http=''
	test_command_mode=manual
	test_custom_command='--tor-reverse --psiphon-reverse'
	reject 'manual double reverse'
	test_custom_command='--tor --psiphon --psiphon-bind=127.0.0.1:1820'
	reject 'manual duplicate side ports'
	test_custom_command='--tor --psiphon --tor-http 127.0.0.1:1819'
	reject 'manual HTTP on default bind'
	test_custom_command='--tor --psiphon-reverse'
	run
	test_custom_command='--tor-only --psiphon'
	reject 'manual ignored service'
	test_command_mode=generated
	test_protocol=mim
	test_mim_scan=1
	test_mim_outer=127.0.0.1:443
	run
	has --mim-scan
	lacks --mim-outer
	test_protocol=masque
done
echo 'v2.5 and v2.4 service checks passed'

PSI_RUNTIME=$(mktemp -d)
trap 'rm -rf "$PSI_RUNTIME"' EXIT
test_tor_mode=tunnel
test_psiphon_mode=tunnel
test_psiphon_cdn_sets=''
test_insecure=0
test_psiphon_fast=1
test_psiphon_dns=9.9.9.9,1.1.1.1
for version in 2.4.0 2.5.0; do
	test_psiphon_transport=quic
	reject 'QUIC through WARP'
	test_psiphon_transport=ssh
	test_psiphon_front=cdn
	reject 'conflicting CDN protocol override'
	test_psiphon_front=auto
	test_psiphon_config=/tmp/custom.json
	reject 'silently overriding custom config'
	test_psiphon_config=''
	run
	has '--tor '
	has '--psiphon '
	has "--psiphon-config $PSI_RUNTIME/profile.json"
	has "file $PSI_RUNTIME/profile.json "
	ssh_profile=$(cat "$PSI_RUNTIME/profile.json")
	test_psiphon_transport=tls
	run
	has "file $PSI_RUNTIME/profile.json "
	[ "$ssh_profile" != "$(cat "$PSI_RUNTIME/profile.json")" ] || fail 'unchanged TLS profile'
	test_psiphon_transport=ssh
	grep -q '"ConnectionWorkerPoolSize":16' "$PSI_RUNTIME/profile.json" || fail workers
	test_psiphon_dns='1.2.3.4","x":true'
	reject 'invalid DNS'
	test_psiphon_mode=off
	run
	has '--tor '
	lacks --psiphon
	test_psiphon_dns=1.1.1.1
	test_tor_mode=off
	test_psiphon_mode=only
	test_psiphon_transport=quic
	run
	grep -q 'QUIC-OSSH' "$PSI_RUNTIME/profile.json" || fail quic
	test_upstream_proxy=socks5://127.0.0.1:1080
	reject 'QUIC behind upstream'
	test_upstream_proxy=''
	test_tor_mode=tunnel
	test_psiphon_mode=tunnel
done
echo 'Managed Psiphon profile and Tor isolation checks passed'

TOR_RUNTIME="$PSI_RUNTIME/tor"
test_psiphon_transport=auto
config_list_foreach() {
	"$3" 'Bridge 192.0.2.1:443'
	"$3" '192.0.2.1:443'
	"$3" 'obfs4 192.0.2.2:443 cert=example iat-mode=0'
	"$3" 'webtunnel 192.0.2.3:443 url=https://example.org/x'
	"$3" 'snowflake 192.0.2.4:80'
	"$3" 'meek_lite 192.0.2.5:443'
}
test_tor_manual=1
test_tor_priority=webtunnel
test_tor_bridge_file=/tmp/external
test_tor_direct_secs=90
test_tor_bridge_secs=240
test_tor_stall_secs=40
test_handshake_via=socks5://127.0.0.1:1080
for version in 2.4.0 2.5.0; do
	test_tor_mode=tunnel
	test_tor_bridges=auto
	test_tor_kind=all
	run
	has '--tor '
	has '--psiphon '
	has "--tor-bridge-file $TOR_RUNTIME/bridges"
	has "file $TOR_RUNTIME/bridges $PSI_RUNTIME/profile.json "
	lacks external
	lacks 'cert='
	has AETHER_TOR_DIRECT_SECS=90
	has AETHER_TOR_BRIDGE_SECS=240
	has AETHER_TOR_STALL_SECS=40
	if [ "$version" = 2.5.0 ]; then has AETHER_USE_HANDSHAKE=1; else lacks AETHER_USE_HANDSHAKE; fi
	[ "$(wc -l <"$TOR_RUNTIME/bridges")" -eq 5 ] || fail dedup
	grep -q '^webtunnel ' "$TOR_RUNTIME/bridges" || fail priority
	[ "$(head -n1 "$TOR_RUNTIME/bridges" | cut -d' ' -f1)" = webtunnel ] || fail order
	for test_tor_kind in obfs4 vanilla snowflake webtunnel meek_lite; do
		run
		[ "$(wc -l <"$TOR_RUNTIME/bridges")" -eq 1 ] || fail filter
	done
	test_tor_kind=invalid
	reject 'unknown Tor bridge type'
	test_tor_bridges=off
	run
	has --no-tor-bridges
	lacks --tor-bridge-file
	test_tor_direct_secs=9
	reject 'too short Tor attempt'
	test_tor_mode=off
	run
	has '--psiphon '
	lacks AETHER_TOR
	lacks --tor-bridge-file
	test_tor_direct_secs=90
done
echo 'Tor bridges, timeouts, handshake and Psiphon isolation passed'
