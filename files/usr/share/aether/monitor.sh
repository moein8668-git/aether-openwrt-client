# Sourced by aether-ctl. Keep counters and exit addresses in private RAM.
MON=/var/run/aether-monitor

# Internal reconnects can reuse the same PID and server. The first row
# includes a timestamp and a connection count, so it changes on reuse.
session_key() {
	local key="$1"
	if [ "$(uci_get psiphon_history)" = 1 ]; then
		key="$key:$(head -n1 /var/run/aether-psiphon/recent 2>/dev/null)"
	fi
	printf '%s' "$key"
}

release_check() {
	local repo tag
	for repo in moein8668-git/aether-openwrt-client CluvexStudio/Aether shirokhorshid/psiphon-tunnel-core; do
		tag=$(wget -T 6 -qO - "https://api.github.com/repos/$repo/tags?per_page=30" |
			jsonfilter -e '@[*].name' 2>/dev/null | sed 's/^[vV]//' |
			awk -F. '/^[0-9]+\.[0-9]+\.[0-9]+$/ {
				if(!best || $1+0>a || ($1+0==a && ($2+0>b || ($2+0==b && $3+0>c)))){
					best=$0;a=$1+0;b=$2+0;c=$3+0
				}
			} END {print best}')
		echo "Latest ${repo#*/} ${tag:-unknown}"
	done
}

probe_exit() {
	/usr/bin/aether-ctl "$1" 2>/dev/null | parse_exit "$2"
}

parse_exit() {
	# Country names may contain spaces and the country field is optional.
	awk -v kind="$1" '
		{for(i=1;i<=NF-2;i++) if($i=="IP:" && $(i+1)~/^[0-9a-fA-F:.]+$/){
			c=$(i+2); t=$NF
			gsub(/[()]/,"",c)
			if(c!~/^[A-Z][A-Z]$/) c="--"
			if(t~/^[0-9]+([.][0-9]+)?ms$/) {print kind,$(i+1),c,t;exit}
		}}'
}

# Use deltas of cumulative counters. Never add the same log entry twice.
traffic_sample() {
	local day month
	day=$(date +%Y%m%d)
	month=${day%??}
	awk -v key="$1" -v day="$day" -v month="$month" '
		function bytes(x,u) {return x*(u=="GiB"?1073741824:u=="MiB"?1048576:u=="KiB"?1024:1)}
		NR==1 {old=$1;u=$2;d=$3;if($4==day){du=$5;dd=$6}if($7==month){mu=$8;md=$9};next}
		$1=="up" && $4=="down" && $7=="uptime" {
			up=bytes($2,$3);down=bytes($5,$6)
			x=up-(old==key && up>=u?u:0);y=down-(old==key && down>=d?d:0)
			printf "%s %.0f %.0f %s %.0f %.0f %s %.0f %.0f\n",key,up,down,day,du+x,dd+y,month,mu+x,md+y
		}' <<END
$(cat "$MON/count" 2>/dev/null)
$2
END
}

monitor_sample() {
	local pid event stats next now cpu mem key expected
	pid=$(service_pid)
	case "$pid" in ''|*[!0-9]*) previous=''; retry=0; rm -f "$MON/exit" "$MON/resources"; return ;; esac
	now=$(date +%s)
	logread -e aether 2>/dev/null | awk -v p="$pid" '
		index($0,"aether[" p "]:") || index($0,"aether-run[" p "]:"){
			if(/psiphon is ready|tunnel validated|gool ready:|masque exit:|lost its tunnel/) event=$0
			if(/\[=\] up /){sub(/^.*\[=\] /,"");stats=$0}
		} END{print event;print stats}' >"$MON/input"
	event=$(head -n1 "$MON/input")
	stats=$(tail -n1 "$MON/input")
	rm -f "$MON/input"
	mem=$(awk '/^MemAvailable:/{print int($2/1024)}' /proc/meminfo)
	cpu=$(awk -v last="$(cat "$MON/cpu" 2>/dev/null)" -v path="$MON/cpu" 'NR==1{
		split(last,a);for(i=2;i<=9;i++) total+=$i
		print total,$5+$6 >path
		print (last && total>a[1]?int(100*(1-($5+$6-a[2])/(total-a[1]))):0);exit}' /proc/stat)
	echo "CPU $cpu% • available ${mem} MiB • PID $pid" >"$MON/resources"
	if [ -n "$stats" ]; then
		next=$(traffic_sample "$pid" "$stats")
		if [ -n "$next" ] && [ "$next" != "$(cat "$MON/count" 2>/dev/null)" ]; then
			echo "$next" >"$MON/count"
			echo "$next" | awk '{print "sample",$1,$2,$3}' >>"$MON/chart"
			tail -n 121 "$MON/chart" >"$MON/new" && mv "$MON/new" "$MON/chart"
		fi
	fi
	if [ "$(uci_get auto_exit)" = 1 ]; then
		key=$(session_key "$pid")
		if [ "$previous" != "$key:$event" ] || [ "$now" -ge "$retry" ]; then
			previous="$key:$event"
			expected=1
			rm -f "$MON/exit"
			{
				probe_exit check-ip Final
				case "$(uci_get psiphon_mode)" in tunnel|reverse|only) expected=2; probe_exit check-psiphon Psiphon ;; esac
			} >"$MON/probe"
			retry=$((now+60))
			if [ -s "$MON/probe" ] && [ "$key" = "$(session_key "$(service_pid)")" ]; then
				{ printf '%s\n' "$key"; cat "$MON/probe"; } >"$MON/next-exit" &&
					mv "$MON/next-exit" "$MON/exit"
				[ "$(wc -l <"$MON/exit")" -eq "$((expected+1))" ] && retry=$((now+300))
			fi
		fi
	else
		previous=''; retry=0
		rm -f "$MON/exit"
	fi
	if [ "$(uci_get update_notice)" = 1 ] && [ "$now" -ge "$update_at" ]; then
		release_check >"$MON/tags.tmp" && mv "$MON/tags.tmp" "$MON/tags"
		update_at=$((now+86400))
	fi
}

policy_notice() {
	local stamp now
	[ -f /var/run/aether-psiphon/policy ] || return 0
	stamp=$(cat /var/run/aether-psiphon/policy 2>/dev/null) || return 0
	case "$stamp" in ''|*[!0-9]*) return 0 ;; esac
	[ "${#stamp}" -le 10 ] || return 0
	now=$(date +%s) || return 0
	if [ "$stamp" -le "$now" ] && [ "$stamp" -gt "$((now-300))" ]; then
		echo 'Traffic restriction: Psiphon denied a request in the last 5 minutes. The destination is unknown. WebRTC calls may fail.'
	fi
}

current_exit() {
	local key rows
	[ -s "$MON/exit" ] || return 0
	{
		IFS= read -r key || return 0
		rows=$(cat)
	} <"$MON/exit" || return 0
	if [ "$key" = "$(session_key "$(service_pid)")" ]; then
		printf '%s\n' "$rows"
	fi
}

monitor_main() {
	local previous='' retry=0 update_at=0
	umask 077
	[ ! -L "$MON" ] && mkdir -p -m 700 "$MON" || return 1
	case "$1" in
		releases) release_check ;;
		psi-forget) rm -f /var/run/aether-psiphon/recent /var/run/aether-psiphon/policy && echo 'History cleared. Saved preferences retained.' ;;
		monitor)
			while :; do monitor_sample; sleep 15; done ;;
		dashboard)
			case "$(uci_get psiphon_mode)" in only|tunnel|reverse) policy_notice ;; esac
			if [ "$(uci_get dashboard)" = 1 ] && [ -n "$(service_pid)" ]; then
				cat "$MON/resources" "$MON/chart" 2>/dev/null
				awk '{printf "Today ↑%.2f ↓%.2f MiB • Month ↑%.2f ↓%.2f MiB\n",$5/1048576,$6/1048576,$8/1048576,$9/1048576}' "$MON/count" 2>/dev/null
				[ "$(uci_get auto_exit)" = 1 ] && current_exit
				[ "$(uci_get update_notice)" = 1 ] && cat "$MON/tags" 2>/dev/null
			else
				echo 'Enable dashboard sampling and start the service for live readings.'
			fi
			if [ "$(uci_get psiphon_history)" = 1 ]; then
				awk 'NF==4 || NF==5 {print "Server",NR,$0}' /var/run/aether-psiphon/recent 2>/dev/null
			fi
			return 0 ;;
	esac
}
