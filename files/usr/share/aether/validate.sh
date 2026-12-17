# Shared by init, aether-ctl and the watchdog.

# v1.6 introduced HTTP CONNECT, the MASQUE startup deadline, and core log
# controls. v1.7 added upstream proxy chaining (--upstream).
# Newer core versions inherit the latest capability set until a later version
# receives an explicit compatibility profile here.
core_version() {
	"$PROG" --version 2>/dev/null | awk 'NR == 1 {
		for (i = 1; i <= NF; i++) {
			version = $i
			sub(/^v/, "", version)
			if (version ~ /^[0-9]+\.[0-9]+\.[0-9]+/) {
				print version
				exit
			}
		}
	}'
}

core_supports_v16() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 1 ] 2>/dev/null ||
		{ [ "$major" -eq 1 ] 2>/dev/null && [ "$minor" -ge 6 ] 2>/dev/null; }
}

core_supports_v17() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 1 ] 2>/dev/null ||
		{ [ "$major" -eq 1 ] 2>/dev/null && [ "$minor" -ge 7 ] 2>/dev/null; }
}

core_supports_v18() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 1 ] 2>/dev/null ||
		{ [ "$major" -eq 1 ] 2>/dev/null && [ "$minor" -ge 8 ] 2>/dev/null; }
}

core_supports_v19() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 1 ] 2>/dev/null ||
		{ [ "$major" -eq 1 ] 2>/dev/null && [ "$minor" -ge 9 ] 2>/dev/null; }
}

# v2 adds MASQUE-in-MASQUE, the QUIC v2 control, and optional Tor modes.
core_supports_v20() {
	local version="$1" major
	major="${version%%.*}"
	[ "$major" -ge 2 ] 2>/dev/null
}

# v2.1 adds exit-location policy, Psiphon, Tor relays/HTTP, and --stats.
core_supports_v21() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 2 ] 2>/dev/null ||
		{ [ "$major" -eq 2 ] 2>/dev/null && [ "$minor" -ge 1 ] 2>/dev/null; }
}

# v2.3 splits gool: --gool is WireGuard carried inside MASQUE and the older
# WireGuard-in-WireGuard transport moved to --gool-classic. It also adds
# --gool-peer, --register, --tls-verify, --tls-ciphers, --ech-dns/--ech-domain.
core_supports_v23() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 2 ] 2>/dev/null ||
		{ [ "$major" -eq 2 ] 2>/dev/null && [ "$minor" -ge 3 ] 2>/dev/null; }
}

# v2.4 adds --masque-sni, --api-address/--api-host/--api-sni, the rest of the
# TLS fingerprint options, held listeners, and refuses an undialable --upstream.
core_supports_v24() {
	local version="$1" major minor rest
	major="${version%%.*}"
	rest="${version#*.}"
	minor="${rest%%.*}"
	[ "$major" -gt 2 ] 2>/dev/null ||
		{ [ "$major" -eq 2 ] 2>/dev/null && [ "$minor" -ge 4 ] 2>/dev/null; }
}

# Validate --upstream the way core 2.4 does before it will start:
# [scheme://][user:pass@]host:port with port 1-65535. Schemes: socks5,
# socks5h, http. https is accepted only without credentials. Core 2.3 and
# older silently connected around a proxy they could not dial; refusing here
# keeps that from ever happening on any core version.
valid_upstream() {
	local url="$1" scheme="" rest hostport host port
	[ -n "$url" ] || return 1
	case "$url" in
		*://*)
			scheme="${url%%://*}"
			rest="${url#*://}"
			;;
		*) rest="$url" ;;
	esac
	case "$scheme" in
		''|socks5|socks5h|http) ;;
		https)
			case "$rest" in *@*) return 1 ;; esac ;;
		*) return 1 ;;
	esac
	rest="${rest%%/*}"
	hostport="${rest##*@}"
	[ -n "$hostport" ] || return 1
	case "$hostport" in
		'['*']:'*)
			host="${hostport%%]:*}"
			host="${host#[}"
			port="${hostport##*]:}"
			;;
		'['*) return 1 ;;
		*:*)
			host="${hostport%:*}"
			port="${hostport##*:}"
			case "$host" in *:*) return 1 ;; esac
			;;
		*) return 1 ;;
	esac
	[ -n "$host" ] || return 1
	case "$port" in ''|*[!0-9]*) return 1 ;; esac
	[ "$port" -ge 1 ] 2>/dev/null && [ "$port" -le 65535 ] 2>/dev/null
}

# Automatic performance profile from total RAM. Thresholds follow the
# measured RSS table in CLIENT-GUIDE.en.md (core 1.9.0, x86_64): peak RSS
# stays under the next-lower boundary with headroom for id-load spikes.
select_perf_profile() {
	local total_kb
	total_kb="$(awk '/^MemTotal/ {print $2}' /proc/meminfo 2>/dev/null)"
	case "$total_kb" in
		''|*[!0-9]*) echo "low"; return ;;
	esac
	if [ "$total_kb" -lt 262144 ]; then
		echo "low"
	elif [ "$total_kb" -lt 786432 ]; then
		echo "medium"
	else
		echo "high"
	fi
}

# In manual command mode the running listener addresses come from
# custom_command, not from UCI. manual_opt prints the value of a flag
# (space or = form) found in custom_command, or nothing.
manual_opt() {
	local args flag w prev val
	args="$1"
	flag="$2"
	prev=""
	val=""
	for w in $args; do
		if [ -n "$prev" ]; then
			val="$w"
			break
		fi
		case "$w" in
			"$flag") prev=1 ;;
			"$flag="*) val="${w#*=}" ;;
		esac
	done
	echo "$val"
}

manual_primary_listener() (
	set -f
	local addr
	addr=$(manual_opt "$1" --bind)
	[ -n "$addr" ] || addr=$(manual_opt "$1" --socks)
	echo "${addr:-127.0.0.1:1819}"
)

local_proxy_address() {
	case "$1" in
		0.0.0.0:*) echo "127.0.0.1:${1##*:}" ;;
		'[::]:'*) echo "[::1]:${1##*:}" ;;
		*) echo "$1" ;;
	esac
}

# A held SOCKS port or the outer MASQUE hop alone does not mean gool is ready.
warp_protocol() {
	local args proto
	if [ "$(uci_get command_mode)" = manual ]; then
		args="$(uci_get custom_command)"
		case " $args " in
			*" --tor-only "*|*" --psiphon-only "*) return ;;
			*" --gool-classic "*) echo gool-classic ;;
			*" --gool "*) echo gool ;;
			*" --mim "*) echo mim ;;
			*" --wg "*|*" --wireguard "*|*" --warp "*) echo wg ;;
			*) proto="$(manual_opt "$args" --protocol)"; echo "${proto:-masque}" ;;
		esac
	else
		case "$(uci_get tor_mode):$(uci_get psiphon_mode)" in
			only:*|*:only) return ;;
		esac
		proto="$(uci_get protocol)"
		if [ "$proto" = gool ] && [ "$(uci_get gool_mode)" = classic ]; then
			proto=gool-classic
		fi
		echo "${proto:-masque}"
	fi
}

# Track session boundaries even when the core reconnects without changing PID.
warp_event() {
	logread -e aether 2>/dev/null | awk -v pid="$1" -v proto="$protocol" -v policy="$exit_loc" '
		index($0, "aether-run[" pid "]:") || index($0, "aether[" pid "]:") {
			previous = state
			line = tolower($0)
			if (line ~ /tunnel ended:|tunnel stale:|exit location [a-z][a-z] rejected/) state = "starting"
			if (line ~ /provisioning (dedicated|a new)|registering (a fresh|the gool)|registration (retry|goes by)|enrolling masque key/) {
				# Retries can share a timestamp, even with identical messages.
				session = ++seen[$0] "-" $0
				state = "registering"
			}
			if (proto == "gool") {
				if (line ~ /gool ready:|warp-in-warp exit:/) state = "ready"
			} else if (proto == "mim") {
				if (line ~ /masque-in-masque ready:/) state = "ready"
			} else if (policy != "" && policy != "auto" && policy != "off") {
				if (line ~ /exit location [a-z][a-z] accepted/) state = "ready"
			} else if (proto == "gool-classic") {
				if (line ~ /warp-in-warp exit:|\[inner\] wireguard tunnel validated/) state = "ready"
			} else if (line ~ /tunnel validated .*socks5|handoff\] moved to this line|masque exit:|wireguard exit:/) {
				state = "ready"
			}
			# A second readiness message for the same tunnel must not extend grace.
			if (state == "ready" && previous != "ready")
				session = ++seen[$0] "-" $0
		}
		END { if (state) print state ":" session }
	'
}

# Mirror Aether's derive_sibling_path: insert -<suffix> before the extension.
identity_sibling() {
	local base="$1" suffix="$2"
	local dir name
	dir="${base%/*}"
	name="${base##*/}"
	case "$name" in
		*.*) echo "${dir}/${name%.*}-${suffix}.${name##*.}" ;;
		*)   echo "${base}-${suffix}" ;;
	esac
}

# Older installers created zero-byte stubs. Never infer corruption from file contents.
remove_empty_identities() {
	local base="$1" masque f
	masque="$(identity_sibling "$base" masque)"
	for f in "$base" "$(identity_sibling "$base" secondary)" "$masque" \
		"$(identity_sibling "$masque" secondary)" "$(identity_sibling "$masque" gool)"; do
		[ -f "$f" ] && [ ! -L "$f" ] && [ ! -s "$f" ] || continue
		rm -f -- "$f" || return 1
	done
}

core_supports_v25() {
	local major="${1%%.*}" rest="${1#*.}"
	[ "$major" -gt 2 ] 2>/dev/null ||
		{ [ "$major" -eq 2 ] 2>/dev/null && [ "${rest%%.*}" -ge 5 ] 2>/dev/null; }
}

# A DNS name (labels of letters, digits and hyphens separated by dots).
# Rejects IPv4 literals, which --masque-sni refuses.
valid_domain() {
	local d="$1" label rest
	[ -n "$d" ] || return 1
	case "$d" in
		*[!A-Za-z0-9.-]*|.*|*.|*..*|-*|*-.*|*.-*) return 1 ;;
		*.*) ;;
		*) return 1 ;;
	esac
	# An all-numeric dotted string is an IPv4 address, not a name.
	case "$d" in
		*[A-Za-z]*) ;;
		*) return 1 ;;
	esac
	rest="$d."
	while [ -n "$rest" ]; do
		label="${rest%%.*}"
		rest="${rest#*.}"
		[ -n "$label" ] && [ "${#label}" -le 63 ] || return 1
	done
	[ "${#d}" -le 253 ]
}

valid_listener() {
	local host="${1%:*}" port="${1##*:}" family=ip4addr
	case "$1" in
		'['*']:'*) host="${host#\[}"; host="${host%\]}"; family=ip6addr ;;
		*:*) ;;
		*) return 1 ;;
	esac
	case "$port" in ''|*[!0-9]*) return 1 ;; esac
	[ "$port" -ge 1 ] 2>/dev/null && [ "$port" -le 65535 ] 2>/dev/null &&
		validate_data "$family" "$host" >/dev/null 2>&1
}

# Use the same whitespace splitting as the manual launcher, without globbing.
valid_manual_transport() (
	set -f
	local word prev="" tor=off psi=off
	local bind=127.0.0.1:1819 http='' tb=127.0.0.1:1820 pb=127.0.0.1:1821 th='' ph=''
	local key value
	for word in $1; do
		case "$word" in
			--tor|--tor-only|--tor-reverse) tor="${word#--tor-}" ;;
			--psiphon|--psiphon-only|--psiphon-reverse) psi="${word#--psiphon-}" ;;
		esac
		case "$word" in
			--*=*) key="${word%%=*}"; value="${word#*=}" ;;
			*) key="$prev"; value="$word" ;;
		esac
		case "$key" in
			--bind|--socks) bind="$value" ;;
			--http-proxy) http="$value" ;;
			--tor-bind) tb="$value" ;;
			--tor-http) th="$value" ;;
			--psiphon-bind) pb="$value" ;;
			--psiphon-http) ph="$value" ;;
			--handshake-via) case "$value" in *@*) return 1 ;; esac ;;
		esac
		prev="$word"
	done
	case "$prev" in
		--bind|--socks|--http-proxy|--tor-bind|--tor-http|--psiphon-bind|--psiphon-http|--handshake-via) return 1 ;;
	esac
	valid_carriers "$tor" "$psi" || return 1
	case "$tor" in off) tb=''; th='' ;; only) tb='' ;; esac
	case "$psi" in off) pb=''; ph='' ;; only) pb='' ;; esac
	[ -n "$bind" ] && valid_listeners "$bind" "$http" "$tb" "$th" "$pb" "$ph"
)

# Authenticated helper URLs must not appear in LuCI's uci.get response.
HANDSHAKE_FILE=/etc/aether/handshake-via

valid_handshake() {
	case "$1" in
		private)
			[ -s "$HANDSHAKE_FILE" ] || return 1
			local url
			url="$(cat "$HANDSHAKE_FILE")" || return 1
			case "$url" in *'@'*) valid_handshake "$url" ;; *) return 1 ;; esac ;;
		[A-Za-z][A-Za-z]) return 0 ;;
		*[[:space:]]*) return 1 ;;
		socks5://*|socks5h://*|http://*)
			case "${1#*://}" in */*|*\?*|*\#*) return 1 ;; esac
			valid_upstream "$1" ;;
		*) return 1 ;;
	esac
}

valid_core_list() {
	local key="$1" rest="$2," item
	while [ -n "$rest" ]; do
		item="${rest%%,*}"
		rest="${rest#*,}"
		case "$key" in
			masque_sni) valid_domain "$item" || return 1 ;;
			nat64)
				case "$item" in
					[Nn][Ll]|[Gg][Bb]|[Ff][Ii]|[Uu][Ss]) continue ;;
				esac
				item="${item%/96}"
				case "$item" in '['*']') item="${item#\[}"; item="${item%\]}" ;; esac
				validate_data ip6addr "$item" >/dev/null 2>&1 || return 1 ;;
		esac
	done
}

valid_v25_option() {
	case "$1:$2" in
		handshake_via:*) valid_handshake "$2" ;;
		opener:auto|opener:off|opener:stun|opener:quic-v2|nat64:auto|nat64:off|masque_sni:auto) return 0 ;;
		nat64:*|masque_sni:*) valid_core_list "$1" "$2" ;;
		*) return 1 ;;
	esac
}

# Only modes return before the other service starts. Reverse has one carrier.
valid_carriers() {
	case "${1:-off}:${2:-off}" in
		off:*|*:off) return 0 ;;
		only:*|*:only|reverse:reverse) return 1 ;;
	esac
	return 0
}

valid_listeners() {
	local addr host port other ip seen=''
	for addr in "$@"; do
		[ -n "$addr" ] || continue
		valid_listener "$addr" || return 1
		host="${addr%:*}"
		port="${addr##*:}"
		for other in $seen; do
			[ "$port" -eq "${other##*:}" ] || continue
			ip="${other%:*}"
			[ "$ip" != "$host" ] || return 1
			case "$host,$ip" in
				'[::],'*|*',[::]') return 1 ;;
				'['*|*',['*) continue ;;
				0.0.0.0,*|*,0.0.0.0) return 1 ;;
			esac
		done
		seen="$seen $addr"
	done
	return 0
}
