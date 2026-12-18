#!/bin/sh
# Isolate all maintenance paths and substitute only the network and service state.
set -eu
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
tmpdir=$(mktemp -d)
trap 'rm -rf "$tmpdir"' EXIT
. "$ROOT/files/usr/share/aether/validate.sh"
sed -n '/^transport_bundle()/,/^case "${1:-}" in/p' "$ROOT/files/usr/bin/aether-ctl" |
	sed -e '$d' -e "s|/var/run/aether-maintenance.lock|$tmpdir/lock|g" -e "s|/etc/aether|$tmpdir/etc/aether|g" -e "s|/usr/bin/pt|$tmpdir/pt|g" \
		-e "s|/usr/share/aether|$tmpdir/share|g" -e 's|/etc/init.d/aether running|false|' >"$tmpdir/functions"
. "$tmpdir/functions"
fail() { echo "Failed: $*" >&2; exit 1; }
CFG=aether.main
UCI=mock_uci
mock_uci() { [ "$*" = "-q get aether.main" ] && echo aether; }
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
(
	UCI=false
	uci_get() { return 1; }
	if psi_clear_cache 2>"$tmpdir/error"; then fail 'cache cleared without UCI'; fi
	grep -q 'Cannot load Aether UCI' "$tmpdir/error"
	[ -f "$data/datastore/psiphon.boltdb" ] && [ -f "$data/remote_server_list.part" ] || fail 'cache lost'
	[ ! -d "$tmpdir/lock" ] || fail 'maintenance lock leaked'
)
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
if (set -e; transport_companion repair) >"$tmpdir/out" 2>&1; then fail 'bad checksum'; fi
[ ! -e "$tmpdir/pt/psiphon-tunnel-core" ]
# Real staging and checksums with a local release fixture.
(
	set -e
	mkdir -p "$tmpdir/new/pt"
	name=psiphon-tunnel-core
	bin="$tmpdir/pt/$name"
	stamp="$tmpdir/share/$name.sha256"
	echo new >"$tmpdir/new/pt/$name"
	archive="$tmpdir/test.tar.gz"
	tar -czf "$archive" -C "$tmpdir/new" "pt/$name"
	transport_bundle() {
		bundle_arch=x86_64
		bundle_version=$version
		archive_hash=$(sha256sum "$archive" | cut -d' ' -f1)
		binary_hash=$(sha256sum "$tmpdir/new/pt/$name" | cut -d' ' -f1)
	}
	mv() {
		if [ "$3" = "$stamp" ]; then
			[ "$(cat "$bin")" = new ] && touch "$tmpdir/injected"
			return 1
		fi
		command mv "$@"
	}
	if transport_companion repair; then fail 'missing receipt accepted'; fi
	[ -f "$tmpdir/injected" ] && [ ! -e "$bin" ] && [ ! -e "$stamp" ] || fail 'fresh rollback'
	rm "$tmpdir/injected"
	echo old >"$bin"
	chmod 755 "$bin"
	sha256sum "$bin" >"$stamp"
	if transport_companion repair; then fail 'receipt failure ignored'; fi
	[ -f "$tmpdir/injected" ] && [ -x "$bin" ] && [ "$(cat "$bin")" = old ] &&
		[ "$(cat "$stamp")" = "$(sha256sum "$bin")" ] || fail 'pair rollback'
	unset -f mv
	# UCI may become unavailable while the release archive is downloading.
	(
		curl() {
			while [ "$1" != -o ]; do shift; done
			cp "$archive" "$2"
			UCI=false
		}
		if transport_companion repair; then fail 'repair continued after losing UCI'; fi
		[ "$(cat "$bin")" = old ] && [ "$(cat "$stamp")" = "$(sha256sum "$bin")" ] || fail 'pair changed'
	)
	mkdir "$tmpdir/lock"
	if transport_companion repair; then fail 'concurrent repair'; fi
	if tor_clean cache; then fail 'concurrent cache maintenance'; fi
	rmdir "$tmpdir/lock"
	(
		curl() {
			while [ "$1" != -o ]; do shift; done
			cp "$archive" "$2"
			echo operator >"$bin"
		}
		if transport_companion repair; then fail 'ownership change ignored'; fi
		[ "$(cat "$bin")" = operator ] || fail 'operator binary lost'
	)
	rm -f "$bin" "$stamp"
	transport_companion repair
	[ "$(cat "$bin")" = new ] && [ "$(cat "$stamp")" = "$(sha256sum "$bin")" ] || fail 'retry'
	rm "$bin" "$stamp"
)
for archive in "$@"; do
	version=$(basename "$archive" .tar.gz)
	transport_companion repair
	before=$(sha256sum "$tmpdir/pt/psiphon-tunnel-core")
	transport_companion repair tor
	transport_companion check tor | grep -q 'matches the release'
	[ "$before" = "$(sha256sum "$tmpdir/pt/psiphon-tunnel-core")" ] || fail 'Tor repair modified Psiphon'
	transport_companion check | grep -q 'matches the release'
done
torroot="$tmpdir/etc/aether/aether-tor"
mkdir -p "$torroot/attempts/direct/cache" "$torroot/state"
touch "$torroot/attempts/direct/cache/dir.sqlite3" "$torroot/state/keys" "$data/remote_server_list"
echo obfs4 >"$torroot/bridges-worked.txt"
running=1
if tor_clean cache >/dev/null; then fail 'active Tor cache removal'; fi
running=0
mkdir -p "$torroot/cache" "$tmpdir/outside"
touch "$torroot/cache/dir.sqlite3" "$tmpdir/outside/dir.sqlite3"
mkdir "$torroot/attempts/other"
ln -s "$tmpdir/outside" "$torroot/attempts/other/cache"
if tor_clean cache; then fail 'linked cache accepted'; fi
[ -f "$torroot/cache/dir.sqlite3" ] && [ -f "$torroot/attempts/direct/cache/dir.sqlite3" ] &&
	[ -f "$tmpdir/outside/dir.sqlite3" ] || fail 'partial cleanup before path rejection'
rm "$torroot/attempts/other/cache"
tor_clean cache >/dev/null
[ ! -f "$torroot/attempts/direct/cache/dir.sqlite3" ] || fail 'cache unchanged'
[ -f "$data/remote_server_list" ] && [ -f "$torroot/state/keys" ] && [ -f "$torroot/bridges-worked.txt" ] || fail 'unrelated deletion'
tor_clean forget >/dev/null
[ ! -f "$torroot/bridges-worked.txt" ] || fail 'memory retained'
echo 'Tor maintenance and isolation checks passed'
echo 'Psiphon maintenance and edge checks passed'

tor_listener() { echo 127.0.0.1:1820; }
curl() {
	printf '%s\n' "$@" >"$tmpdir/args"
	printf 'ip=192.0.2.55\nloc=NL\n'
}
for op in exit socks dns ipv6 speed; do
	tor_probe "$op" >/dev/null
	grep -qx -- '--socks5-hostname' "$tmpdir/args" || fail "no SOCKS proxy $op"
	grep -qx '127.0.0.1:1820' "$tmpdir/args" || fail 'wrong endpoint'
done
for url in http://example.org/ https://localhost/ https://example.lan/ https://user@example.org/ https://127.0.0.1/; do
	if tor_probe url "$url" >/dev/null; then fail "unsafe URL $url"; fi
done
tor_probe url https://example.org/ >/dev/null
tor_probe direct >/dev/null
if grep -qx -- '--socks5-hostname' "$tmpdir/args"; then fail 'baseline still proxied'; fi
curl() { echo 'HTTP 000'; return 7; }
if tor_probe dns >"$tmpdir/out"; then fail 'failed DNS labelled OK'; fi
if grep -q 'TLS OK' "$tmpdir/out"; then fail 'misleading diagnostic'; fi
echo 'Tor diagnostic routing checks passed'
