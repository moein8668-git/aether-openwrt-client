#!/bin/sh
# Disposable OpenWrt VM only. Real scripts and core, local download fixtures, no procd.
set -eu
umask 077
root="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
d=$(mktemp -d /tmp/aether-install-test.XXXXXX)
trap 'rm -rf "$d"' EXIT
trap 'exit 1' HUP INT TERM
cd "$d"
mkdir -p bin lib usr/lib usr/bin etc/init.d etc/config etc/ssl/certs sbin tmp dev proc root core/pt var/run
cp /bin/busybox bin/
cp -a /lib/*.so* lib/
cp -a /usr/lib/*.so* usr/lib/
cp /sbin/uci sbin/
cp /sbin/validate_data sbin/
cp /usr/bin/jsonfilter usr/bin/
cp /etc/ssl/certs/ca-certificates.crt etc/ssl/certs/
for a in sh date touch mkdir rm cp cat ls dirname readlink head tail sed grep sort tr tar chmod awk mv mktemp sha256sum find uname id sleep cut rmdir cmp ln; do
	ln -s busybox "bin/$a"
done
touch dev/null
cp /proc/meminfo proc/
echo 'exit 0' > etc/rc.common
mkdir aether-openwrt-client-test
cp -R "$root/files" "$root/install.sh" "$root/uninstall.sh" aether-openwrt-client-test/
cp "$root/setup.sh" "$root/update.sh" .
tar czf client.tgz aether-openwrt-client-test
cp /usr/bin/aether core/
echo fixture > core/pt/extra-transport
case "$(uname -m)" in
	x86_64) arch=x86_64 ;;
	aarch64) arch=aarch64 ;;
	*) echo 'Unsupported lab architecture' >&2; exit 1 ;;
esac
archive="aether-linux-$arch-musl.tar.gz"
tar czf "$archive" -C core aether pt
sha256sum "$archive" > "$archive.sha256"
cat > bin/wget <<'EOF'
#!/bin/sh
for url in "$@"; do :; done
case "$url" in
	*/setup.sh) cp /setup.sh "$5" ;;
	*/tags\?*) echo '[{"name":"V0.13.0"}]' > "$4" ;;
	*/refs/*) cp /client.tgz "$4" ;;
	*/releases\?*) echo '[{"tag_name":"v2.5.0","draft":false,"prerelease":false}]' ;;
	*/download/v2.5.0/*) cp "/${url##*/}" "$5" ;;
	*) echo "Unexpected download: $url" >&2; exit 1 ;;
esac
EOF
cat > bin/cp-test <<'EOF'
#!/bin/sh
for dst in "$@"; do :; done
if [ "$dst" = /usr/bin/aether-watchdog ] && [ -f /fail-copy ]; then
    echo partial > "$dst"
    rm /fail-copy
    exit 1
fi
exec /bin/busybox cp "$@"
EOF
chmod +x bin/wget bin/cp-test
chroot "$d" /bin/sh -e <<'EOF'
sh /setup.sh --client v0.13.0 --non-interactive --no-curl
test -x /usr/bin/aether-ctl
test -s /usr/share/aether/monitor.sh
/usr/bin/aether --version | grep '2\.5\.0'
test -x /usr/bin/pt/extra-transport
sed 's|^PROG=.*|PROG=/tmp/version24|' /usr/bin/aether-ctl >/tmp/ctl24
printf '#!/bin/sh\necho aether 2.4.0\n' >/tmp/version24
chmod +x /tmp/version24
sh /tmp/ctl24 set custom_command '--masque --tor-reverse'
if sh /tmp/ctl24 set custom_command '--tor-reverse --psiphon-reverse'; then exit 1; fi
test "$(uci get aether.main.custom_command)" = '--masque --tor-reverse'
sh /tmp/ctl24 set custom_command auto
echo '2.4 CLI preserves the previous command on validation failure'
echo 'device_id="fixture"' > /etc/aether/aether.toml
echo other > /usr/bin/pt/unowned
uci set aether.main.socks_listen=127.0.0.1:29999
uci set aether.main.protocol=gool
uci delete aether.main.gool_mode
uci delete aether.main.exit_loc
uci delete aether.main.perf_profile
uci commit aether
sh /update.sh --client main --version v2.5.0 --non-interactive --no-curl
test "$(uci get aether.main.gool_mode)" = classic
test "$(uci get aether.main.exit_loc)" = '!IR'
test -n "$(uci get aether.main.perf_profile)"
aether-ctl update --client v0.13.0 --non-interactive --no-curl
test "$(uci get aether.main.socks_listen)" = 127.0.0.1:29999
grep -q fixture /etc/aether/aether.toml
echo 'Upgrade preserved configuration and identity'
uci set aether.main.socks_listen=127.0.0.1:29998
if sh /setup.sh --client main --non-interactive --no-curl; then exit 1; fi
test "$(uci get aether.main.socks_listen)" = 127.0.0.1:29998
uci revert aether
test "$(uci get aether.main.socks_listen)" = 127.0.0.1:29999
echo '# previous release' >> /usr/bin/aether-ctl
sha256sum /usr/bin/aether /usr/bin/aether-ctl /usr/bin/aether-watchdog /etc/config/aether /etc/aether/aether.toml > /before
lock=/var/run/aether-maintenance.lock
mkdir "$lock"
if sh /setup.sh --client main --non-interactive --no-curl; then exit 1; fi
test -d "$lock"
if sh /setup.sh --uninstall --purge; then exit 1; fi
rmdir "$lock"
sha256sum -c /before
echo 'Concurrent installer and purge refusal passed'
mv /bin/cp-test /bin/cp
touch /fail-copy
if sh /setup.sh --client main --non-interactive --no-curl --force-config; then exit 1; fi
test ! -e /fail-copy
test ! -d "$lock"
sha256sum -c /before
echo 'Rollback passed'
aether-ctl set handshake_via socks5://demo:fixture@127.0.0.1:1080
test "$(uci get aether.main.handshake_via)" = private
aether-ctl cleanup-handshake
test -s /etc/aether/handshake-via
uci delete aether.main.handshake_via
aether-ctl cleanup-handshake
test -s /etc/aether/handshake-via
uci commit aether
aether-ctl cleanup-handshake
test ! -e /etc/aether/handshake-via
echo 'Confirmed change cleared the old private helper'
for receipt in /aether-linux-*.sha256; do echo invalid > "$receipt"; done
if sh /setup.sh --client main --non-interactive --no-curl; then exit 1; fi
test -x /usr/bin/aether
sh /setup.sh --uninstall
test ! -e /usr/bin/aether
test ! -e /usr/bin/pt/extra-transport
test -f /usr/bin/pt/unowned
test -f /etc/config/aether
grep -q fixture /etc/aether/aether.toml
mkdir -p /var/run/aether-tor /var/run/aether-psiphon
touch /var/run/aether-tor/bridges /var/run/aether-tor/keep /var/run/aether-psiphon/profile.json
sh /setup.sh --uninstall --purge
test ! -e /var/run/aether-tor/bridges
test ! -e /var/run/aether-psiphon/profile.json
test -f /var/run/aether-tor/keep
mkdir /tmp/unrelated
touch /tmp/unrelated/profile.json
ln -s /tmp/unrelated /var/run/aether-psiphon
sh /setup.sh --uninstall --purge
test -f /tmp/unrelated/profile.json
test ! -e /etc/config/aether
test ! -e /etc/aether
test -f /usr/bin/pt/unowned
echo 'Isolated install, updates, checksum rejection, removal and purge passed'
EOF
