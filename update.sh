#!/bin/sh
# Aether OpenWrt Client updater — fetch the current installer safely.

set -u
umask 077

REPO_RAW="https://raw.githubusercontent.com/moein8668-git/aether-openwrt-client/main"

error() { printf '%s\n' "aether update: $*" >&2; }

if [ "$(id -u)" -ne 0 ]; then
	error "run as root on the OpenWrt device"
	exit 1
fi

[ -x /sbin/uci ] || [ -x /usr/sbin/uci ] || {
	error "this does not look like OpenWrt"
	exit 1
}

valid_update_args() {
	local version="" client=""
	while [ "$#" -gt 0 ]; do
		case "$1" in
			--start|--accept-warp-wireguard|--force-config|--no-curl|--non-interactive) ;;
			--client|--client=*)
				[ -z "$client" ] || return 1
				if [ "$1" = --client ]; then
					shift
					client="${1:-}"
				else
					client="${1#*=}"
				fi
				case "$client" in
					main) ;;
					''|*[!vV0-9.]*) return 1 ;;
					*) printf '%s\n' "$client" | grep -Eq '^[vV]?[0-9]+\.[0-9]+(\.[0-9]+)?$' || return 1 ;;
				esac ;;
			--check) ;;
			--version|--version=*)
				[ -z "$version" ] || return 1
				if [ "$1" = --version ]; then
					shift
					version="${1:-}"
				else
					version="${1#*=}"
				fi
				case "$version" in ''|*[!v0-9.]*) return 1 ;; esac
				printf '%s\n' "$version" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+$' || return 1 ;;
			*) return 1 ;;
		esac
		shift
	done
	return 0
}
valid_update_args "$@" || { error "Invalid update options. Use --client main|TAG and --version vX.Y.Z"; exit 1; }

tmpdir="$(mktemp -d /tmp/aether-update.XXXXXX)" || {
	error "could not create temporary directory"
	exit 1
}
trap 'rm -rf "$tmpdir"' EXIT HUP INT TERM

installer="$tmpdir/setup.sh"
wget -4 -T 30 -O "$installer" "$REPO_RAW/setup.sh" || {
	error "failed to download the current installer"
	exit 1
}

grep -q '^# Aether OpenWrt Client setup' "$installer" && sh -n "$installer" || {
	error "downloaded installer is empty or invalid"
	exit 1
}

sh "$installer" "$@"
