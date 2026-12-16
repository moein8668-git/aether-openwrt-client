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
		case "$1:$2" in ip4addr:127.0.0.1|ip4addr:0.0.0.0|ip6addr:::1|ip6addr:64:ff9b::) return 0 ;; esac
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
echo 'v2.5 service checks passed'
