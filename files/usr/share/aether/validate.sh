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

# Expand validated IPv6 addresses for comparison, preserving the original
# spelling for the core. Keep [::] as the dual-stack wildcard sentinel.
listener_host_key() {
	case "$1" in
		*:*) ;;
		*) printf '%s\n' "$1"; return ;;
	esac
	printf '%s\n' "$1" | awk '{
		gsub(/[][]/, "")
		if (index($0, ".")) {
			tail = $0
			sub(/^.*:/, "", tail)
			split(tail, octet, /[.]/)
			sub(/[^:]+$/, sprintf("%x:%x", octet[1]*256+octet[2], octet[3]*256+octet[4]))
		}
		split(tolower($0), parts, /::/)
		n = split(parts[1], left, ":")
		m = split(parts[2], right, ":")
		for (i=1; i<=8; i++) {
			word = i<=n ? left[i] : (i>8-m ? right[i-8+m] : "")
			sub(/^0+/, "", word)
			key = key (i>1 ? ":" : "") (word=="" ? "0" : word)
		}
		# IPv4-mapped sockets share the IPv4 port space.
		if (key ~ /^0:0:0:0:0:ffff:/) {
			split(key, words, ":")
			for (i=7; i<=8; i++) {
				value = 0
				for (j=1; j<=length(words[i]); j++)
					value = value*16 + index("0123456789abcdef", substr(words[i],j,1)) - 1
				printf "%d.%d%s", int(value/256), value%256, (i==7 ? "." : "\n")
			}
		} else print key=="0:0:0:0:0:0:0:0" ? "[::]" : "[" key "]"
	}'
}

valid_listeners() {
	local addr host port other ip seen=''
	for addr in "$@"; do
		[ -n "$addr" ] || continue
		valid_listener "$addr" || return 1
		host=$(listener_host_key "${addr%:*}") || return 1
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
		seen="$seen $host:$port"
	done
	return 0
}

# Private profile for generated commands only. The core overlays these keys on
# its built-in JSON, then enforces its own listening ports and state directory.
PSI_RUNTIME=/var/run/aether-psiphon

psi_ipv4() {
	printf '%s\n' "$1" | awk -F. '
		NR != 1 || NF != 4 {bad=1}
		{for(i=1;i<=4;i++) if($i !~ /^[0-9]+$/ || $i+0>255 || $i ~ /^0[0-9]/) bad=1}
		END {exit bad}'
}

# Bound the requested pool at service start, including after watchdog recovery.
psi_pool() {
	local cap
	case "$1" in
		[1-9][0-9]|1[0-9][0-9]|2[0-4][0-9]|250) ;;
		*) return 1 ;;
	esac
	cap=$(awk '/^MemAvailable:/ {m=$2} /^processor[[:space:]]*:/ {n++}
		END {print (m<98304 || n<2 ? 10 : m<262144 ? 16 : m<524288 || n<4 ? 32 : m<1048576 ? 64 : m<2097152 ? 128 : 250)}' /proc/meminfo /proc/cpuinfo) || return 1
	if [ "$1" -gt "$cap" ]; then echo "$cap"; else echo "$1"; fi
}

psi_codes() {
	printf '%s\n' "$1" | awk -F, 'NR>1 || NF>100 {exit 1}
		{for(i=1;i<=NF;i++){
			if(length($i)!=6 || $i~/[^0-9A-HJKMNP-TV-Z]/ || seen[$i]++) exit 1
			printf "%s\"%s\"",(i>1?",":""),$i
		}}'
}

psi_salt() (
	umask 077
	local file=/etc/aether/server.salt tmp salt
	[ ! -L "$file" ] || exit 1
	if [ ! -f "$file" ]; then
		tmp=$(mktemp /etc/aether/.salt.XXXXXX) || exit 1
		hexdump -v -n 32 -e '1/1 "%02x"' /dev/urandom >"$tmp" && ln "$tmp" "$file"
		rm -f "$tmp"
	fi
	salt=$(cat "$file") || exit 1
	case "$salt" in *[!0-9a-f]*) exit 1 ;; esac
	[ "${#salt}" = 64 ] && printf %s "$salt"
)

psi_profile() {
	local transport fast dns count=0 rest ip list='' workers='' protocols='' tmp
	config_get psi_config main psiphon_config ''
	config_get transport main psiphon_transport auto
	config_get fast main psiphon_fast 0
	config_get dns main psiphon_dns ''
	case "$transport" in
		auto|'') ;;
		tls) protocols='"TLS-OSSH","UNFRONTED-MEEK-HTTPS-OSSH"' ;;
		ssh) protocols='"SSH","OSSH"' ;;
		quic)
			if [ "$psiphon_mode" = tunnel ] || [ -n "$upstream_proxy" ]; then
				settings_error 'Psiphon QUIC requires a direct connection without an upstream or WARP carrier'
				return 1
			fi
			protocols='"QUIC-OSSH"' ;;
		custom)
			config_get rest main psiphon_protocols ''
			rest=$(printf %s "$rest" | tr " " ",")
			case "$rest" in ''|*,) settings_error 'Select protocols'; return 1 ;; esac
			rest="$rest,"
			while [ -n "$rest" ]; do
				ip="${rest%%,*}"; rest="${rest#*,}"
				case "$ip" in
					SSH|OSSH|TLS-OSSH|UNFRONTED-MEEK-HTTPS-OSSH|UNFRONTED-MEEK-OSSH|SHADOWSOCKS-OSSH) ;;
					QUIC-OSSH) [ "$psiphon_mode" != tunnel ] && [ -z "$upstream_proxy" ] || {
						settings_error 'QUIC requires direct transport'; return 1; } ;;
					*) settings_error 'Unsupported protocol'; return 1 ;;
				esac
				protocols="${protocols}${protocols:+,}\"$ip\""
			done ;;
		*) settings_error 'Unknown Psiphon transport'; return 1 ;;
	esac
	if [ -n "$protocols" ] && [ "$psiphon_front" = cdn ]; then
		settings_error 'Use Auto transport with CDN fronting'
		return 1
	fi
	[ "$fast" = 1 ] && workers=',"ConnectionWorkerPoolSize":16,"ConnectionWorkerPoolMaxSize":16'
	if [ -n "$dns" ]; then
		case "$dns" in *,) settings_error 'Empty DNS address'; return 1 ;; esac
		rest="$dns,"
		while [ -n "$rest" ]; do
			ip="${rest%%,*}"; rest="${rest#*,}"
			count=$((count+1))
			psi_ipv4 "$ip" && [ "$count" -le 6 ] || { settings_error 'Invalid Psiphon DNS list'; return 1; }
			list="${list}${list:+,}\"$ip\""
		done
	fi
	local pool history preferred avoided salt='' bin sets
	config_get pool main psiphon_workers ''
	if [ -n "$pool" ]; then
		pool=$(psi_pool "$pool") || { settings_error 'Use 10 to 250 workers'; return 1; }
		workers=",\"ConnectionWorkerPoolSize\":$pool,\"ConnectionWorkerPoolMaxSize\":$pool"
	fi
	config_get history main psiphon_history 0
	if [ "$history" = 1 ]; then
		config_get bin main psiphon_bin ''
		config_get sets main psiphon_cdn_sets ''
		[ "$bin" = /usr/bin/psiphon-shiro ] && [ -x "$bin" ] && [ -z "$sets" ] || {
			settings_error 'History requires /usr/bin/psiphon-shiro without built-in CDN sets'; return 1; }
		config_get preferred main psiphon_prefer ''
		config_get avoided main psiphon_avoid ''
		psi_codes "$preferred${preferred:+${avoided:+,}}$avoided" >/dev/null || {
			settings_error 'Use up to 100 distinct six-character server codes'; return 1; }
		# One-shot retries from check-ipv6. Avoid takes precedence in the
		# core. Do not commit a transient failure to the UCI preferences.
		if [ -n "${AETHER_IPV6_TRIED:-}" ]; then
			psi_codes "$AETHER_IPV6_TRIED" >/dev/null || return 1
			avoided=$(printf '%s,%s\n' "$avoided" "$AETHER_IPV6_TRIED" |
				awk -F, '{for(i=1;i<=NF;i++) if(length($i) && !seen[$i]++ && n<100) {
					printf "%s%s", (n?",":""), $i; n++
				}}')
		fi
		# Temporary retries override a saved preference for this launch only.
		preferred=$(printf '%s\n' "$preferred" | awk -F, -v skip="$avoided" '
			BEGIN {n=split(skip,a,","); for(i=1;i<=n;i++) blocked[a[i]]=1}
			{for(i=1;i<=NF;i++) if(!($i in blocked)) {
				printf "%s%s", sep, $i; sep=","
			}}')
		preferred=$(psi_codes "$preferred") || return 1
		avoided=$(psi_codes "$avoided") || return 1
		salt=$(psi_salt) || { settings_error 'Cannot load private server salt'; return 1; }
	fi
	[ -n "$protocols$workers$list$salt" ] || return 0
	if [ -n "$psi_config" ]; then
		settings_error 'Choose either custom Psiphon JSON or managed transport, DNS and worker settings'
		return 1
	fi
	case "$handshake_via" in ??) settings_error 'A regional handshake helper shares the Psiphon profile. Clear managed overrides first.'; return 1 ;; esac
	[ ! -L "$PSI_RUNTIME" ] && mkdir -p -m 700 "$PSI_RUNTIME" &&
		[ ! -d "$PSI_RUNTIME/profile.json" ] || return 1
	tmp=$(mktemp "$PSI_RUNTIME/profile.XXXXXX") || return 1
	psi_config="$PSI_RUNTIME/profile.json"
	(
		printf '{'
		if [ -n "$protocols$workers$list" ]; then
			printf '"DisableTactics":true%s' "$workers"
			[ -z "$salt" ] || printf ','
		fi
		if [ -n "$salt" ]; then
			printf '"ServerPreferenceHashSalt":"%s","PreferredServerEntryHashes":[%s],"AvoidedServerEntryHashes":[%s]' "$salt" "$preferred" "$avoided"
		fi
		if [ -n "$protocols" ]; then printf ',"LimitTunnelProtocols":[%s]' "$protocols"; fi
		if [ -n "$list" ]; then
			printf ',"DNSResolverPreferredAlternateServers":[%s],"DNSResolverPreferAlternateServerProbability":1' "$list"
		fi
		printf '}\n'
	) >"$tmp" && mv -f "$tmp" "$psi_config" || { rm -f "$tmp"; return 1; }
}

# Check only explicitly configured public IPv4 edges. A timeout never changes
# the candidate list. TLS reachability does not imply a working Psiphon exit.
psi_edge_check() (
	local host="$1" ip="$2" elapsed
	valid_domain "$host" && psi_ipv4 "$ip" || { echo 'Invalid hostname or IPv4'; return 1; }
	case "$ip" in
		0.*|10.*|127.*|169.254.*|172.1[6-9].*|172.2?.*|172.3[01].*|192.168.*|192.0.0.*|192.0.2.*|198.51.100.*|203.0.113.*|100.6[4-9].*|100.[789]?.*|100.1[01]?.*|100.12[0-7].*|198.1[89].*|22[4-9].*|23?.*|24?.*|25?.*) echo 'Non-public address'; return 1 ;;
	esac
	if elapsed=$(curl -q -sS --noproxy '*' --head --output /dev/null --connect-timeout 2 --max-time 3 \
		--resolve "$host:443:$ip" --write-out '%{time_appconnect}' "https://$host/" 2>/dev/null); then
		printf '%s TLS %ss\n' "$ip" "$elapsed"
	else
		echo "$ip unreachable or certificate mismatch"
		return 1
	fi
)

psi_precheck() (
	local host ips ip result count=0
	config_get host main psiphon_cdn_sni ''
	config_get ips main psiphon_cdn_ips ''
	host=${host%%[ ,;]*}
	[ -n "$host" ] && [ -n "$ips" ] || { logger -t aether 'Psiphon pre-check needs edge IPs and SNI'; exit 0; }
	set -f
	for ip in $(printf '%s' "$ips" | tr ',;' '  '); do
		( result=$(psi_edge_check "$host" "$ip"); logger -t aether "Psiphon pre-check $result" ) &
		count=$((count+1))
		[ "$count" -lt 4 ] || break
	done
	wait
)

TOR_RUNTIME=/var/run/aether-tor

# Keep individual bridge lines out of procd arguments. LuCI stores a UCI list.
tor_collect_line() {
	printf '%s\n' "$1" >>"$raw_bridges" || bridge_error=1
}

tor_build_list() (
	umask 077
	local raw_bridges tmp bridge_error=0
	[ ! -L "$TOR_RUNTIME" ] && mkdir -p "$TOR_RUNTIME" || return 1
	tmp=$(mktemp -d "$TOR_RUNTIME/edit.XXXXXX") || return 1
	trap 'rm -rf "$tmp"' EXIT
	raw_bridges="$tmp/raw"
	: >"$raw_bridges" || return 1
	config_list_foreach main tor_lines tor_collect_line
	[ "$bridge_error" = 0 ] || return 1
	awk -v kind="$tor_kind" -v priority="$tor_priority" '
		{
			sub(/^[ \t]+/,""); sub(/^[Bb]ridge[ \t]+/,""); sub(/[ \t\r]+$/,"")
			if (!length || /^#/) next
			if (length>2048 || ++count>128 || /[[:cntrl:]]/) exit 1
			t=($1 ~ /:/ ? "vanilla" : $1)
			if (t !~ /^(vanilla|obfs4|snowflake|webtunnel|meek_lite)$/) exit 1
			addr=(t=="vanilla" ? $1 : $2)
			port=addr; sub(/^.*:/,"",port)
			if (addr !~ /^([0-9.]+|\[[0-9A-Fa-f:]+\]):[0-9]+$/ || port<1 || port+0>65535) exit 1
			if (kind!="all" && t!=kind) next
			if (!seen[$0]++) {
				if (t==priority) print
				else rest[++n]=$0
				valid++
			}
		}
		END { if (!valid) exit 1; for (i=1;i<=n;i++) print rest[i] }
	' "$raw_bridges" >"$tmp/list" || return 1
	[ ! -d "$TOR_RUNTIME/bridges" ] && mv -f "$tmp/list" "$TOR_RUNTIME/bridges"
)

prepare_tor_options() {
	local manual tor_kind tor_priority key value
	config_get manual main tor_manual 0
	if [ "$tor_bridges" = off ]; then
		# Aether gives a bridge file precedence over --no-tor-bridges.
		tor_bridge_file=''
	elif [ "$manual" = 1 ]; then
		config_get tor_kind main tor_kind all
		config_get tor_priority main tor_priority none
		case "$tor_kind" in all|vanilla|obfs4|snowflake|webtunnel|meek_lite) ;; *) return 1 ;; esac
		case "$tor_priority" in none|vanilla|obfs4|snowflake|webtunnel|meek_lite) ;; *) return 1 ;; esac
		tor_build_list || { settings_error 'Invalid or empty Tor bridge selection'; return 1; }
		tor_bridge_file="$TOR_RUNTIME/bridges"
	fi
	for key in direct bridge stall; do
		config_get value main "tor_${key}_secs" ''
		case "$value" in '') continue ;; *[!0-9]*) return 1 ;; esac
		[ "$value" -ge 10 ] && [ "$value" -le 1800 ] || { settings_error 'Tor timeouts must be 10-1800 seconds'; return 1; }
		case "$key" in
			direct) transport_env="$transport_env AETHER_TOR_DIRECT_SECS=$value" ;;
			bridge) transport_env="$transport_env AETHER_TOR_BRIDGE_SECS=$value" ;;
			stall) transport_env="$transport_env AETHER_TOR_STALL_SECS=$value" ;;
		esac
	done
	return 0
}

# Recheck when Aether itself restarts: the LAN proxy may still be running.
lan_profile_compatible() {
	nft list chain inet fw4 aether_lan_guard >/dev/null 2>&1 || return 0
	[ "$1" = generated ] && [ "$2" = only ] &&
		[ "$3" = 127.0.0.1:1819 ] && [ "$4" = 1 ]
}
