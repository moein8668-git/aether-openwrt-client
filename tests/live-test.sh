#!/bin/sh
# Live lab test harness (runs ON the router, BusyBox ash). Not part of CI.
#
#   sh live-test.sh case <name> <wait-secs> [uci-option=value ...]
#   sh live-test.sh recovery masque 240 protocol=masque
#
# Use only on an inactive lab router with the repository defaults beside tests/.
set -eu
umask 077
case "${1:-}" in case|recovery) action=$1 ;; *) exit 2 ;; esac
[ "$#" -ge 3 ] || exit 2
frozen=""
shift
name=$1
wait_s=$2
shift 2
case "$name" in ''|*[!a-zA-Z0-9_-]*) exit 2 ;; esac
case "$wait_s" in ''|*[!0-9]*) exit 2 ;; esac
service=/etc/init.d/aether
config=/etc/config/aether
defaults="$(dirname "$0")/../files/etc/config/aether"
[ -s "$defaults" ] && [ -f "$config" ] && [ ! -L "$config" ] || exit 1
if "$service" running || pidof aether >/dev/null; then echo 'Stop the lab service first' >&2; exit 1; fi
pending="$(uci changes aether)"
[ -z "$pending" ] || { echo 'Pending UCI changes' >&2; exit 1; }
OUT="$(mktemp -d /tmp/aether-live.XXXXXX)"
echo "Private results: $OUT"
cp -p "$config" "$OUT/original"
restore() {
	if [ -n "$frozen" ] && grep -qF "$OUT/aether.toml" "/proc/$frozen/cmdline" 2>/dev/null; then
		kill -CONT "$frozen" 2>/dev/null || :
	fi
	"$service" stop >/dev/null 2>&1 || :
	cp -p "$OUT/original" "$config" && rm "$OUT/original"
}
trap restore EXIT
trap 'exit 1' INT TERM HUP
cp "$defaults" "$config"
mkdir "$OUT/delta"
if [ "$action" = recovery ]; then
	set -- "$@" watchdog_enabled=1 watchdog_interval=5 watchdog_failures=2 watchdog_startup_grace=5 watchdog_cooldown=5
fi
for kv in "$@" "config_path=$OUT/aether.toml" socks_listen=127.0.0.1:1819; do
	uci -t "$OUT/delta" set "aether.main.$kv"
done
uci -t "$OUT/delta" commit aether
"$service" start
start=$(date +%s)
while [ "$(($(date +%s)-start))" -lt "$wait_s" ]; do
	sleep 2
	pid="$(ubus call service list '{"name":"aether"}' | jsonfilter -e '@.aether.instances.core.pid' || :)"
	[ -n "$pid" ] && [ "$pid" != "$frozen" ] || continue
	netstat -lntp | awk -v pid="$pid" '$4=="127.0.0.1:1819" && index($7,pid "/")==1 {ok=1} END {exit !ok}' || continue
	if curl -fsS --max-time 12 --socks5-hostname 127.0.0.1:1819 https://www.cloudflare.com/cdn-cgi/trace > "$OUT/trace" &&
	   grep -Eq '^warp=(on|plus)$' "$OUT/trace"; then
		grep -E '^(loc|warp)=' "$OUT/trace"
		if [ "$action" = recovery ]; then
			if [ -z "$frozen" ]; then
				logread -e aether-watchdog | grep -qF "connected (pid=$pid)" || continue
				grep -qF "$OUT/aether.toml" "/proc/$pid/cmdline" || exit 1
				frozen=$pid
				kill -STOP "$pid"
				# Give recovery its own deadline even after a slow initial connection.
				start=$(date +%s)
				echo "Paused test core $pid after verified traffic"
				continue
			fi
			logread -e aether-watchdog | grep -F "terminating core pid=$frozen " || exit 1
		fi
		echo "RESULT $name PASS pid=$pid"
		exit 0
	fi
done
echo "RESULT $name FAIL"
exit 1
