#!/bin/sh
set -e
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
. "$root/files/usr/share/aether/validate.sh"
. "$root/files/usr/share/aether/monitor.sh"
MON=$(mktemp -d)
trap 'rm -rf "$MON"' EXIT
[ "$(psi_codes ABC123,XYZ789)" = '"ABC123","XYZ789"' ]
for bad in ABC123,ABC123 ABC123, 'ABC"12' ABCI23; do
	if psi_codes "$bad" >/dev/null; then exit 1; fi
done
for bad in 9 251 -1 '10"x'; do
	if psi_pool "$bad" >/dev/null; then exit 1; fi
done
[ "$(psi_pool 10)" = 10 ]
[ "$(psi_pool 250)" -le 250 ]
sample() {
	traffic_sample "$1" "up $2 KiB down 1.0 MiB uptime 00:01:00" >"$MON/next"
	mv "$MON/next" "$MON/count"
}
sample 77 1
sample 77 1
sample 77 3
sample 78 2
awk 'NF==9 && $5==5120 && $6==2097152 && $8==$5 && $9==$6 {ok=1} END{exit !ok}' "$MON/count"
PSI_RUNTIME="$MON"
config_get() { local value; eval "value=\${test_$3-\$4}"; export "$1=$value"; }
settings_error() { :; }
test_psiphon_transport=custom
test_psiphon_protocols='SSH TLS-OSSH'
test_psiphon_workers=250
psi_profile
grep -Fq '"LimitTunnelProtocols":["SSH","TLS-OSSH"]' "$psi_config"
test_psiphon_protocols='SSH QUIC-OSSH'
psiphon_mode=tunnel
if psi_profile; then exit 1; fi
test_psiphon_protocols='SSH bad'
if psi_profile; then exit 1; fi
[ "$(echo "IP: 192.0.2.1 (United States) 52ms" | parse_exit Final)" = "Final 192.0.2.1 -- 52ms" ]
[ "$(echo "IP: 192.0.2.1 10ms" | parse_exit Final)" = "Final 192.0.2.1 -- 10ms" ]
[ "$(echo "Psiphon: IP: 2001:db8::1 (DE) 20ms" | parse_exit Psiphon)" = "Psiphon 2001:db8::1 DE 20ms" ]
[ -z "$(echo "IP: not-an-address (NL) 20ms" | parse_exit Final)" ]
echo 'Dashboard, preference, pool and protocol tests passed'

# Keep the PID constant while the current server record changes.
sed "s|/var/run/aether-psiphon/|$MON/|g; /^MON=/d" \
	"$root/files/usr/share/aether/monitor.sh" >"$MON/functions"
. "$MON/functions"
uci_get() { case "$1" in psiphon_mode) echo only ;;auto_exit|psiphon_history) echo 1 ;; *) echo 0 ;;esac; }
service_pid() { echo 123; }
logread() { :; }
previous=''
retry=0
update_at=0
echo 'ABC123 DE OSSH 1 1' >"$MON/recent"
probe_exit() { echo "$2 192.0.2.1 DE 4ms"; echo call >>"$MON/log"; }
monitor_sample
monitor_sample
test "$(wc -l <"$MON/log")" -eq 2
current_exit >"$MON/visible"
grep -q '^Final 192.0.2.1 ' "$MON/visible"
echo 'ABC123 DE OSSH 1 2' >"$MON/recent"
test -z "$(current_exit)"
monitor_sample
test "$(wc -l <"$MON/log")" -eq 4
service_pid() { :; }
monitor_sample
test -z "$(current_exit)"
service_pid() { echo 123; }
monitor_sample
test "$(wc -l <"$MON/log")" -eq 6
probe_exit() { echo "$2 192.0.2.1 DE 4ms"; echo 'XYZ123 FR OSSH 2 1' >"$MON/recent"; }
retry=0
monitor_sample
test ! -f "$MON/exit"
echo 'same-PID reconnect, duplicate polling and stale results checks passed'

test -z "$(policy_notice)"
date +%s >"$MON/policy"
monitor_main dashboard >"$MON/rendered"
grep -q '^Traffic restriction:' "$MON/rendered"
for value in invalid 9999999999999999 "$(( $(date +%s) + 3600 ))" "$(( $(date +%s) - 301 ))"; do
	echo "$value" >"$MON/policy"
	test -z "$(policy_notice)"
done
monitor_main psi-forget >/dev/null
test ! -e "$MON/policy"
echo 'Policy notice and cleanup passed'
