#!/bin/sh
# Exercise preference merging without touching the real router or UCI.
set -eu
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
touch "$d/companion"
chmod +x "$d/companion"
sed "s|/usr/bin/psiphon-shiro|$d/companion|g" "$root/files/usr/share/aether/validate.sh" >"$d/validate"
. "$d/validate"
PSI_RUNTIME="$d/runtime"
psi_salt() { echo 0123456789abcdef; }
config_get() {
	local value="$4"
	case "$3" in
		psiphon_bin) value="$d/companion" ;;
		psiphon_history) value=1 ;;
		psiphon_prefer) value=ABC123 ;;
		psiphon_avoid) value=XYZ789 ;;
	esac
	export "$1=$value"
}
settings_error() { return 1; }
handshake_via=''
psiphon_front=auto
upstream_proxy=''
psiphon_mode=only
AETHER_IPV6_TRIED='XYZ789,DE1234' psi_profile
grep -Fq '"AvoidedServerEntryHashes":["XYZ789","DE1234"]' "$PSI_RUNTIME/profile.json"
grep -Fq '"PreferredServerEntryHashes":["ABC123"]' "$PSI_RUNTIME/profile.json"
if AETHER_IPV6_TRIED='BAD!' psi_profile; then exit 1; fi
psi_profile
grep -Fq '"AvoidedServerEntryHashes":["XYZ789"]' "$PSI_RUNTIME/profile.json"
echo 'Temporary IPv6 retry, deduplication and reset passed'
