#!/bin/sh
# Aether OpenWrt Client setup — select a client snapshot before core installation.
set -eu
umask 077
repo=moein8668-git/aether-openwrt-client
client=
check=0
action=install
interactive=1

# Rotate forwarded arguments once so quoted values stay intact.
remaining=$#
while [ "$remaining" -gt 0 ]; do
    arg=$1
    shift
    remaining=$((remaining - 1))
    case "$arg" in
        --client|--version)
            [ "$remaining" -gt 0 ] && [ -n "$1" ] || { echo "$arg requires a version" >&2; exit 1; }
            value=$1
            shift
            remaining=$((remaining - 1))
            if [ "$arg" = --client ]; then client=$value; else set -- "$@" "$arg" "$value"; fi ;;
        --client=?*) client=${arg#*=} ;;
        --check) check=1 ;;
        --uninstall) action=uninstall ;;
        --non-interactive) interactive=0; set -- "$@" "$arg" ;;
        --start|--force-config|--no-curl|--accept-warp-wireguard|--version=?*|--purge)
            set -- "$@" "$arg" ;;
        --help|-h)
            echo 'Usage: setup.sh [--client main|vX.Y.Z] [--check] [install.sh options]'
            echo '       setup.sh --uninstall [--purge] [--check]'
            exit 0 ;;
        *) echo "Unknown option: $arg" >&2; exit 1 ;;
    esac
done

tmp=$(mktemp -d /tmp/aether-setup.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
ref=heads/main
if [ "$action" = uninstall ]; then
    [ -z "$client" ] || { echo 'Uninstall uses the current removal script.' >&2; exit 1; }
elif [ "$client" != main ] && { [ -n "$client" ] || [ "$interactive" = 1 ]; }; then
    # Preserve GitHub tag spelling, but match and sort by numeric version.
    tags=
    if wget -T 30 -qO "$tmp/tags" "https://api.github.com/repos/$repo/tags?per_page=100"; then
        tags=$(jsonfilter -i "$tmp/tags" -e '@[*].name' |
            grep -E '^[vV]?[0-9]+\.[0-9]+(\.[0-9]+)?$' |
            awk '{v=$0; sub(/^[vV]/,"",v); print v, $0}' | sort -Vr)
    fi
    if [ -z "$client" ]; then
        echo 'Aether OpenWrt client versions'
        echo '  0) main (current default)'
        if [ -n "$tags" ]; then
            echo "$tags" | awk '{print "  " NR ") " $2}'
        else
            echo 'No release tags available. Check GitHub access and jsonfilter.' >&2
        fi
        printf 'Client number or version [main], q to cancel: '
        read -r client || exit 1
        case "$client" in
            q|Q) exit 0 ;;
            ''|0) client=main ;;
            *[!0-9]*) ;;
            *) client=$(echo "$tags" | awk -v n="$client" 'NR==n {print $2}') ;;
        esac
    fi
    if [ "$client" != main ]; then
        version=${client#[vV]}
        case "$version" in ''|*[!0-9.]*) echo 'Invalid client version.' >&2; exit 1 ;; esac
        [ "$version" != 0.4.0 ] || version=0.4
        tag=$(echo "$tags" | awk -v v="$version" 'NF==2 && "v"$1=="v"v {print $2;exit}')
        [ -n "$tag" ] || { echo 'Unknown or unavailable client release.' >&2; exit 1; }
        ref=tags/$tag
        echo 'Tagged installers use their original defaults and safety checks. Back up before downgrading.' >&2
    fi
fi

echo "Fetching client $ref for $action"
wget -T 60 -qO "$tmp/client.tgz" "https://codeload.github.com/$repo/tar.gz/refs/$ref" ||
    { echo 'Client download failed.' >&2; exit 1; }
tar -xzf "$tmp/client.tgz" -C "$tmp"
cd "$tmp"/aether-openwrt-client-*
script="./$action.sh"
test -s "$script" && sh -n "$script" || { echo 'Invalid client script.' >&2; exit 1; }
if [ "$action" = install ]; then
    # Older releases fetch missing files from main. Fail before touching the router.
    files=$(sed -n 's/^stage_file "\([^"]*\)".*/\1/p' "$script")
    [ -n "$files" ] || { echo 'Unsupported client layout.' >&2; exit 1; }
    for file in $files; do
        [ -s "files/$file" ] || { echo "Missing client file: $file" >&2; exit 1; }
    done
    sed -n 's/^DEFAULT_VERSION="\(.*\)"/Default core: \1/p' "$script"
fi
if [ "$check" = 1 ]; then
    sh "$script" --help
else
    sh "$script" "$@"
fi
