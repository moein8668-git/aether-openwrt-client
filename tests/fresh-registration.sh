#!/bin/sh
# Live OpenWrt test. Each case creates real WARP identities in a new private directory.
# Run with a persistent results directory and optionally a credential-free handshake URL.
set -eu
umask 077
root="${1:?provide an absolute results directory}"
helper="${2:-}"
case "$root" in /*) ;; *) exit 2 ;; esac
case "$helper" in *@*) echo "Use a credential-free test helper" >&2; exit 2 ;; esac
mkdir -p "$root"
root="$(mktemp -d "$root/registration.XXXXXX")"
echo "Private results: $root"
failed=0
port=21819
if netstat -lnt | grep -q ":$port "; then
	echo "Port $port already in use" >&2
	exit 1
fi
pid=""
stop_case() {
	if [ -n "$pid" ]; then
		kill -TERM "$pid" 2>/dev/null || :
		wait "$pid" 2>/dev/null || :
		pid=""
	fi
}
trap stop_case EXIT
trap 'exit 1' INT TERM HUP

run_case() {
	name="$1"
	shift
	response=""
	dir="$(mktemp -d "$root/$name.XXXXXX")"
	start="$(date +%s)"
	echo "$start starting $name in $dir"
	/usr/bin/aether --config "$dir/aether.toml" --bind "127.0.0.1:$port" -4 --log-level info "$@" >"$dir/core.log" 2>&1 &
	pid=$!
	echo "$pid" > "$dir/pid"
	while kill -0 "$pid" 2>/dev/null && [ "$(($(date +%s) - start))" -lt 210 ]; do
		sleep 3
		grep -Eq 'tunnel validated|gool ready|handoff\] moved to this line|masque exit:' "$dir/core.log" || continue
		if [ "$name" = gool ]; then
			grep -q 'gool ready' "$dir/core.log" || continue
		fi
		netstat -lntp | awk -v pid="$pid" -v addr="127.0.0.1:$port" '
			$4 == addr && index($7, pid "/") == 1 { found=1 }
			END { exit !found }' || continue
		response="$(curl -fsS --max-time 12 --socks5-hostname "127.0.0.1:$port" \
			https://www.cloudflare.com/cdn-cgi/trace 2>>"$dir/probe.log" | grep -E '^(loc|warp)=' || :)"
		echo "$response" | grep -Eq '^warp=(on|plus)' && break
	done
	stop_case
	{
		echo "$name elapsed=$(($(date +%s) - start))s"
		identity=masque
		file=aether-masque.toml
		if [ "$name" = wg ]; then identity=warp; file=aether.toml; fi
		if [ -s "$dir/$file" ] && grep -q "saved new $identity identity" "$dir/core.log"; then
			echo "fresh_$identity=yes"
		else
			echo "fresh_$identity=unverified"
		fi
		if [ "$name" = gool ]; then
			[ -s "$dir/aether-masque-gool.toml" ] && echo "fresh_inner=yes" || echo "fresh_inner=unverified"
		fi
		grep -Ei 'provisioning dedicated|saved new .* identity|registering the gool|gool wireguard identity registered|registration retry|tunnel validated|gool ready|handshake done through|loaded existing|ERROR' "$dir/core.log" |
			sed 's/device=.*//;s/ipv4=.*//' | tail -15
		echo "$response"
	} > "$dir/result"
	cat "$dir/result"
	if grep -q '^fresh_.*=unverified' "$dir/result" ||
	   ! grep -Eq '^warp=(on|plus)$' "$dir/result" ||
	   { [ "$name" = helper ] && ! grep -q 'handshake done through' "$dir/core.log"; }; then
		echo "$name FAIL"
		failed=1
	else
		echo "$name PASS"
	fi
}

run_case h3 --masque --h3
run_case h2 --masque --h2
if [ -n "$helper" ]; then
	run_case helper --masque --h3 --handshake-via "$helper"
fi
run_case gool --gool --h3
run_case wg --wg
exit "$failed"
