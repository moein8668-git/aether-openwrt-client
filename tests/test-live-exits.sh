#!/bin/sh
# Run inside a fresh disposable OpenWrt guest after provisioning Aether
# and the optional companion. Only prints fixed status labels, never IPs.
set -eu
fail() { echo "TEST $1"; exit 1; }
recent=/var/run/aether-psiphon/recent
[ "$(uci -q get aether.main.psiphon_mode)" = only ] || fail wrong-mode
[ "$(uci -q get aether.main.psiphon_history)" = 1 ] || fail history-disabled
[ "$(uci -q get aether.main.dashboard)" = 1 ] || fail dashboard-disabled
[ "$(uci -q get aether.main.auto_exit)" = 1 ] || fail auto-exit-disabled
command -v curl >/dev/null || fail curl-unavailable
umask 077
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
check_ip() {
	awk -F= '$1=="ip" && $2~/^[0-9A-Fa-f.:]+$/ {print $2;exit}' "$1"
}
url=https://www.cloudflare.com/cdn-cgi/trace
curl -q --noproxy '*' -fsS --max-time 20 "$url" >"$work/direct" || fail direct-https-failed
direct=$(check_ip "$work/direct")
[ -n "$direct" ] || fail no-direct-ip
echo TEST direct-https-ok
for round in 1 2; do
	if [ "$round" = 2 ]; then
		cp "$recent" "$work/old"
		/etc/init.d/aether restart
	fi
	count=0
	while [ ! -s "$recent" ] || { [ "$round" = 2 ] && cmp -s "$work/old" "$recent"; }; do
		sleep 5
		count=$((count+1))
		if [ "$count" -ge 48 ]; then
			pidof psiphon-shiro >/dev/null || fail companion-not-running
			logread -e aether | grep -qi 'psiphon is ready' || fail no-ready-event
			fail missing-new-history
		fi
	done
	awk 'NR==1 && NF==5 && length($1)==6 && $1!~/[^0-9A-HJKMNP-TV-Z]/ && $5>=1 {ok=1}
		seen[$1]++ {bad=1} END {exit !(ok && !bad && NR<=100)}' "$recent" || fail bad-history
	echo TEST history-round-"$round"
	verified=0
	for attempt in 1 2 3; do
		aether-ctl check-ip >"$work/final" 2>&1 || continue
		aether-ctl check-psiphon >"$work/psi" 2>&1 || continue
		grep -q 'IP: ' "$work/final" || continue
		exit_ip=$(awk '/IP: /{for(i=1;i<NF;i++) if($i=="IP:") print $(i+1)}' "$work/psi")
		[ -n "$exit_ip" ] && [ "$direct" != "$exit_ip" ] || continue
		verified=1
		break
	done
	[ "$verified" = 1 ] || fail no-distinct-exit
	echo TEST verified-distinct-exit-round-"$round"
	count=0
	while :; do
		aether-ctl dashboard >"$work/dashboard"
		if grep -q '^Server 1 ' "$work/dashboard" && grep -q '^Final ' "$work/dashboard" &&
		   awk -v ip="$exit_ip" '$1=="Psiphon" && $2==ip {ok=1} END{exit !ok}' "$work/dashboard"; then
			break
		fi
		count=$((count+1))
		[ "$count" -lt 24 ] || fail missing-dashboard-exit
		sleep 5
	done
	echo TEST verified-dashboard-round-"$round"
done
aether-ctl psi-forget >/dev/null
[ ! -e "$recent" ] || fail history-not-cleared
echo TEST history-cleared
