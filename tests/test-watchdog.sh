#!/bin/sh
# Replay the shipped watchdog loop without UCI, networking, real delays or signals.
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
wd="$ROOT/files/usr/bin/aether-watchdog"
. "$ROOT/files/usr/share/aether/validate.sh"
eval "$(sed '\|^\. /usr/share/aether/validate.sh|d; /^if ! command -v curl/,$d' "$wd")"
loop="$(sed -n '/^load_watchdog_settings() {/,$p' "$wd")"
[ -n "$loop" ] || exit 1

fail() { echo "watchdog test failed: $*" >&2; exit 1; }
logread() { printf '%s\n' "$records"; }
record() {
	records="$records
Sun Dec 13 15:23:14 2026 daemon.err aether-run[$1]: [$step INFO aether] $2"
}
check() {
	result="$(warp_event 42)"
	[ "${result%%:*}" = "$1" ] || fail "$protocol: expected $1, got $result"
}

(
	set -e
	dir="$(mktemp -d)"
	trap 'rm -rf "$dir"' EXIT
	log() { :; }
	uci_get() { case "$1" in command_mode) echo generated ;; config_path) echo "$dir/test.toml" ;; esac; }
	touch "$dir/test-lastconn.toml" "$dir/test-masque-lastconn.toml" "$dir/other-lastconn.toml"
	clear_connection_cache
	test ! -e "$dir/test-lastconn.toml"
	test ! -e "$dir/test-masque-lastconn.toml"
	test -f "$dir/other-lastconn.toml"
)
[ "$?" = 0 ] || fail 'cache cleanup crossed profile boundaries'

step=1
protocol=gool
exit_loc=off
record 420 'gool ready: old pid'
record 42 'socks5 server listening on 127.0.0.1:1819'
record 42 'masque tunnel validated (end-to-end data confirmed); exposing socks5'
check ''
record 42 'registering the gool wireguard identity through the masque tunnel'
record 42 'registration goes by api.devices.cloudflare.com on the cloudflare edge 104.24.4.6'
record 42 '[inner] wireguard tunnel validated (end-to-end data confirmed)'
check registering
record 42 'gool ready: masque carries wireguard'
check ready
record 42 'registration retry 1/4'
check registering
first="$result"
record 42 'gool ready: temporary'
record 42 'registration retry 1/4'
check registering
[ "$result" != "$first" ] || fail 'same-second registration was missed'
protocol=masque
record 42 '[h2] tunnel validated (end-to-end data confirmed); exposing socks5'
check ready
exit_loc='!IR'
record 42 'exit location IR rejected'
check starting
record 42 'exit location GB accepted'
check ready
exit_loc=off
protocol=mim
record 42 'provisioning dedicated masque account'
record 42 '[handoff] moved to this line, local -> peer'
check registering
record 42 'masque-in-masque ready: outer and inner'
check ready
protocol=wg
record 42 'provisioning dedicated wireguard account'
record 42 'wireguard tunnel validated (end-to-end data confirmed); serving socks5'
check ready

# The mock clock advances only at sleep calls. Registration must never consume
# grace or a failure, even when it begins during the final failing probe.
uci_get() {
	case "$1" in
		protocol) echo "${mode:-gool}" ;;
		command_mode) echo "${command_mode:-generated}" ;;
		custom_command) echo '--wg' ;;
		socks_listen) echo "${listener:-127.0.0.1:1819}" ;;
		watchdog_interval) echo 11 ;;
		watchdog_failures) echo 2 ;;
		watchdog_startup_grace) echo "${grace:-15}" ;;
		watchdog_wait_ready) echo "$enabled" ;;
		log_level) echo "$level" ;;
		*) echo "" ;;
	esac
}
log() { :; }
core_pid() { echo "$current"; }
recover_core() {
	[ "$scenario:$step:$1" = "registration:7:42" ] || fail "unexpected recovery $scenario/$step/$1"
	exit 0
}
probe_data_plane() {
	case "$scenario:$step" in
		reconnect:2)
			record 42 'MASQUE tunnel ended: h2 keepalive timeout'
			record 42 'gool ready: replacement' ;;
		missing:3) return 1 ;;
		missing:6) record 42 'registration retry 3/4'; return 0 ;;
		missing:9) return 0 ;;
		missing:*) fail "unexpected fallback probe at $step" ;;
		registration:4) record 42 'registration retry 1/4' ;;
		quiet:1) return 0 ;;
		changed:1) current=99 ;;
	esac
	return 1
}
sleep() {
	case "$scenario:$step:$1:$failures" in
		reconnect:0:15:0) record 42 'gool ready: duplicate' ;;
		reconnect:1:11:1) ;;
		reconnect:2:15:0) exit 0 ;;
		idle:0:5:0)
			current=99
			command_mode=generated
			record 99 'gool ready: restored' ;;
		idle:1:15:0) exit 0 ;;
		switch:0:15:0)
			current=99
			mode=masque
			listener=127.0.0.1:1900
			grace=20
			record 99 'masque tunnel validated (end-to-end data confirmed); exposing socks5' ;;
		switch:1:20:0)
			[ "$protocol:$socks" = "masque:127.0.0.1:1900" ] || fail 'stale protocol or listener'
			exit 0 ;;
		missing:1:5:0) record 42 'registration retry 2/4' ;;
		missing:[0-8]:5:0) ;;
		missing:9:15:0) exit 0 ;;
		registration:0:5:0) record 42 'masque tunnel validated; exposing socks5' ;;
		registration:1:5:0) record 42 'gool ready: first' ;;
		registration:2:15:0|registration:3:11:1) ;;
		registration:4:5:0) record 42 'gool ready: second' ;;
		registration:5:15:0) ;;
		registration:6:11:1) ;;
		legacy:0:15:0|quiet:1:15:0|changed:1:5:0) exit 0 ;;
		quiet:0:11:0|changed:0:15:0) ;;
		*) fail "unexpected sleep $scenario/$step: $1 seconds, failures=$failures" ;;
	esac
	step=$((step + 1))
}
for scenario in registration legacy quiet changed missing switch idle reconnect; do
	(
		enabled=1
		level=info
		current=42
		step=0
		records=""
		case "$scenario" in
			switch|reconnect) record 42 'gool ready: previous' ;;
			idle) command_mode=manual ;;
			registration|missing) record 42 'registration retry 1/4' ;;
			legacy) enabled=0 ;;
			quiet) level=warn; record 42 'registration retry 1/4' ;;
			changed) record 42 'gool ready: previous'; record 99 'registration retry 1/4' ;;
		esac
		eval "$loop"
		fail "loop ended"
	) || exit 1
done
echo 'watchdog registration checks passed'

(
	eval "$(sed -n '/^startup_hint() {/,/^}/p' "$ROOT/files/usr/bin/aether-ctl")"
	service_pid() { echo 42; }
	records=""
	record 420 'dial udp: network is unreachable'
	[ -z "$(startup_hint)" ] || exit 1
	record 42 'Direct(NetworkUnreachable) [private]'
	case "$(startup_hint)" in *private*|'') exit 1 ;; Network*) ;; *) exit 1 ;; esac
	record 42 'ResolveIP: dial udp: network is unreachable'
	case "$(startup_hint)" in DNS*) ;; *) exit 1 ;; esac
	record 42 'gool ready: connected'
	[ -z "$(startup_hint)" ] || exit 1
	curl() {
		[ "$1" = -q ] && [ "$2" = --noproxy ] && [ "$3" = '' ] || return 1
		echo 204
	}
	eval "$(sed -n '/^probe_data_plane() {/,/^}/p' "$wd")"
	NO_PROXY='*' probe_data_plane 127.0.0.1:1819
) || fail 'startup hints or explicit SOCKS probe'
