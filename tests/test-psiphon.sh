#!/bin/sh
# Isolate all maintenance paths and substitute only the network and service state.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
. "$ROOT/files/usr/share/aether/validate.sh"
sed -n '/^psi_bundle()/,/^case "${1:-}" in/p' "$ROOT/files/usr/bin/aether-ctl" |
	sed -e '$d' -e "s|/etc/aether|$tmpdir/etc/aether|g" -e "s|/usr/bin/pt|$tmpdir/pt|g" \
		-e "s|/usr/share/aether|$tmpdir/share|g" -e 's|/etc/init.d/aether running|false|' >"$tmpdir/functions"
. "$tmpdir/functions"
fail() { echo "Failed: $*" >&2; exit 1; }
uci_get() { :; }
pidof() { [ "$running" = 1 ]; }
running=1
data="$tmpdir/etc/aether/aether.toml-psiphon/ca.psiphon.PsiphonTunnel.tunnel-core"
mkdir -p "$data/datastore" "$tmpdir/share" "$tmpdir/pt"
touch "$data/datastore/psiphon.boltdb" "$data/remote_server_list.part" "$data/keep"
touch "$tmpdir/etc/aether/aether.toml" "$tmpdir/etc/aether/tor"
if psi_clear_cache >/dev/null; then fail 'running cache removal'; fi
[ -f "$data/datastore/psiphon.boltdb" ]
running=0
psi_clear_cache >/dev/null
[ ! -e "$data/datastore/psiphon.boltdb" ] && [ ! -e "$data/remote_server_list.part" ] || fail 'cache not cleared'
[ -f "$data/keep" ] && [ -f "$tmpdir/etc/aether/aether.toml" ] && [ -f "$tmpdir/etc/aether/tor" ] || fail 'unrelated removal'
rmdir "$data/datastore"
ln -s "$tmpdir" "$data/datastore"
if psi_clear_cache >/dev/null; then fail 'symlink accepted'; fi
curl() { echo 0.125; }
psi_edge_check edge.example 1.1.1.1 | grep -q 'TLS 0.125s'
for ip in 127.0.0.1 192.168.1.1 172.16.0.1 10.1.0.1 1.1.1.256 '1.2.3.4"'; do
	if psi_edge_check edge.example "$ip" >/dev/null; then fail "edge $ip"; fi
done
if psi_edge_check 'x.example/path' 1.1.1.1 >/dev/null; then fail 'bad host'; fi
uname() { echo x86_64; }
core_version() { echo "$version"; }
curl() {
	while [ "$1" != -o ]; do shift; done
	cp "$archive" "$2"
}
version=2.5.0
archive="$tmpdir/bad"
echo bad >"$archive"
if (set -e; psi_companion repair) >"$tmpdir/out" 2>&1; then fail 'bad checksum'; fi
[ ! -e "$tmpdir/pt/psiphon-tunnel-core" ]
for archive in "$@"; do
	version=$(basename "$archive" .tar.gz)
	psi_companion repair
	psi_companion check | grep -q 'matches the release'
done
echo 'Psiphon maintenance and edge checks passed'
