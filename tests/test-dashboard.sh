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
echo 'Dashboard, preference, pool and protocol tests passed'
