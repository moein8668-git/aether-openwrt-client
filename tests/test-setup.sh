#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
export PATH="$tmp:$PATH" fixture="$tmp"
mkdir -p aether-openwrt-client-demo/files
echo ok > aether-openwrt-client-demo/files/example
cat > aether-openwrt-client-demo/install.sh <<'EOF'
stage_file() { test -s "files/$1"; }
stage_file "example" 755
printf '%s\n' "$@" > "$fixture/args"
EOF
echo 'echo "remove $*" > "$fixture/args"' > aether-openwrt-client-demo/uninstall.sh
cat > wget <<'EOF'
#!/bin/sh
if [ "$1" = -4 ]; then
	echo "$6" >> "$fixture/urls"
	case "$6" in */main/setup.sh) cp "$fixture/setup.sh" "$5"; exit 0 ;; *) exit 1 ;; esac
fi
echo "$5" >> "$fixture/urls"
if [ "$1" = -qO- ]; then cat "$fixture/setup.sh"; exit 0; fi
case "$5" in
    */tags\?*) echo tags > "$4" ;;
    */refs/*) cp "$fixture/client.tar.gz" "$4" ;;
    *) exit 1 ;;
esac
EOF
echo 'printf "%s\n" v0.4 V0.8.0 0.4.2 V0.10.0 test' > jsonfilter
chmod +x wget jsonfilter
tar czf client.tar.gz aether-openwrt-client-demo
run() { sh "$root/setup.sh" "$@" > output 2>&1; }
cp "$root/setup.sh" .
# Exercise both update entry points without root or router configuration.
echo 'echo 0' > id
chmod +x id
ctl="$root/files/usr/bin/aether-ctl"
eval "$(sed -n '/^do_change_version() {/,/^}/p; /^valid_update_args() {/,/^}/p; /^do_update() (/,/^)/p' "$ctl")"
log_info() { :; }
log_err() { echo "$*" >&2; }
echo 1 | do_update --start > output
grep -q '/tags/V0.10.0$' urls
test "$(cat args)" = --start
do_change_version v2.5.0 --start > output
test "$(tail -1 urls)" = 'https://codeload.github.com/moein8668-git/aether-openwrt-client/tar.gz/refs/heads/main'
test "$(cat args)" = "$(printf '%s\n' --version v2.5.0 --start)"
sed '/^\[ -x \/sbin\/uci /,/^}/d' "$root/update.sh" > update.sh
sh update.sh --client v0.8.0 --version=v2.0.0 --non-interactive > output 2>&1
grep -q '/tags/V0.8.0$' urls
test "$(cat args)" = "$(printf '%s\n' --version=v2.0.0 --non-interactive)"
# Exercise the documented command with a local download and the same stdin.
command_line=$(tr -d '\r' < "$root/README.md" | grep -m1 '^setup=.* --start$')
test -n "$command_line"
echo 1 | sh -c "$command_line" > output 2>&1
test "$(cat args)" = --start
echo 1 | run --start --version v2.4.0
grep -q '/tags/V0.10.0$' urls
test "$(cat args)" = "$(printf '%s\n' --start --version v2.4.0)"
run --client=v0.4.2 --check
grep -q '/tags/0.4.2$' urls
test "$(cat args)" = --help
run --non-interactive --client 0.4.0
grep -q '/tags/v0.4$' urls
run --non-interactive
grep -q '/heads/main$' urls
run --uninstall --purge
test "$(cat args)" = 'remove --purge'
for bad in v9.9.9 '../main' '0.4 --start'; do
    if run --client "$bad"; then exit 1; fi
done
rm aether-openwrt-client-demo/files/example
tar czf client.tar.gz aether-openwrt-client-demo
if run --client main; then exit 1; fi
test "$(cat args)" = 'remove --purge'
echo 'client selection and removal checks passed'
