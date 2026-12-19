# Aether OpenWrt Client Guide

## Core 2.5 settings in client 0.13

For an authenticated proxy, use `aether-ctl set handshake_via` with the URL on the router. The CLI stores the URL in `/etc/aether/handshake-via` with mode 0600. LuCI sees only `private`. Clear the stored URL with `aether-ctl set handshake_via auto`. Avoid putting credentials in manual arguments or shell history.

- **Handshake Via** (`handshake_via`) accepts a two-letter Psiphon region or a proxy URL such as `socks5://127.0.0.1:1080`. Only the initial HTTP/3 handshake uses the helper. Traffic then moves to your connection. Use IPv4 and clear this field before enabling HTTP/2 or reverse modes. A helper URL conflicts with `upstream_proxy`.
- **HTTP/3 Opener** (`opener`) selects the initial packet. Choose `auto`, `stun`, `quic-v2` or `off`.
- **Modern gool** uses automatic NAT64. It tries gateways allowed by Exit Location and connects directly if none answer or Handshake Via is set. Set `nat64` to a list like `NL,GB`, `FI`, `US`, custom IPv6 `/96` prefixes or `off`.
- **MASQUE SNI** accepts a DNS name or a comma-separated list. Run `aether-ctl set masque_sni auto` to reset it. Restart with `aether-ctl restart`, then verify traffic with `aether-ctl check-ip`.
- Review manual commands before upgrading. Both `--protocol warp` and `--protocol=warp` now select WireGuard. Use `--masque` for MASQUE. Pass `--accept-warp-wireguard` only after confirming WireGuard is intended. Check the router clock and CA bundle for Zero Trust login and bridge downloads.
- Roll back with `aether-ctl change-version v2.4.0 --start`. The client retains the new settings and SNI lists and omits them on older cores.

This client integrates the Aether core with OpenWrt. It installs the Aether
binary, a procd service, the `aether-ctl` command, and a LuCI page under
**Services -> Aether**.

## What it does

Aether creates a local SOCKS5 proxy and sends traffic through a censorship-
circumvention tunnel. The OpenWrt integration:

- starts and supervises the core with procd;
- stores identities under `/etc/aether`;
- exposes start, stop, restart, status, logs, and connection tests;
- provides a LuCI configuration page;
- checks the data plane and restarts a stuck core after repeated failures.

The default proxy is `0.0.0.0:1819`. Change it to `127.0.0.1:1819` when the
proxy should be available only on the router itself.

## Protocols

- **MASQUE**: modern HTTP/3/QUIC by default. Enable **HTTP/2** when UDP or
  QUIC is blocked. `firewall` is the recommended MASQUE profile. Core v2.1.0
  implements `firewall` and `gfw` for real; earlier cores advertised them but
  fell through to `balanced`.
- **WireGuard**: usually fast on networks where WireGuard traffic is allowed.
  Use `balanced`, `aggressive`, `light`, or `off`.
- **WARP-in-WARP (gool)**: two WireGuard layers. It can work on stricter
  networks, but has more overhead. Start with the `balanced` profile.
- **MASQUE-in-MASQUE (mim, core v2+)**: two MASQUE hops that can produce a
  different exit address. It supports automatic discovery or explicit outer /
  inner endpoints and shares the MASQUE HTTP/2, fragmentation, ECH, and QUIC
  v2 settings. The two fixed endpoints must be different; MIM also needs a
  second identity registration and adds another round trip.

The client scans candidate endpoints and validates real data flow before
exposing SOCKS5. **Quick Reconnect** first verifies the last successful
endpoint and avoids a full scan when possible.

## Settings

### Basic and network settings

- **Enable on Boot** controls automatic startup after a router reboot. It does
  not prevent the Start and Stop buttons or CLI commands from controlling the
  current runtime.
- **Scan Mode**: `turbo` is fastest; `balanced` is the normal choice;
  `thorough`, `stealth`, and `ironclad` trade time for discovery or validation.
- **IP Version**: use IPv4 unless the router has working IPv6.
- **Force Peer**: optionally skip scanning and use a known `ip:port`.
- **Exit Location Policy** (core v2.1+): refuse a finished tunnel whose
  Cloudflare loc is unwanted before SOCKS opens, then recheck on a timer.
  `!IR` (the fresh-install default) refuses Iranian exits; `!IR,AZ,RU` is a
  deny list; `DE,SE` is an allow list; `off`/`auto`/empty disables the check.
  A listening SOCKS port may queue requests while the core hunts for a suitable exit.
  Check the exit and make a real request before relying on the connection.
- **HTTP/2 Mode** and **H2 Peer** apply to MASQUE and MIM. Use HTTP/2 when
  UDP/QUIC is blocked.
- **TLS Fragmentation** applies to MASQUE/MIM HTTP/2 when its handshake is blocked.
- **QUIC v2 Opener** (core v2+) is enabled by default for MASQUE/MIM HTTP/3;
  it can be disabled for networks where it causes a problem.
- **Encrypted Client Hello (ECH)** (core v1.9+) accepts `auto` or a base64
  configuration. Leave it empty to preserve the core default.
- **HTTP CONNECT Proxy** optionally exposes the same tunnel for applications
  that do not support SOCKS5.
- **Upstream Proxy** (requires core v1.7+) chains the tunnel behind another
  proxy. Accepts `socks5://[user:pass@]host:port`, `http://host:port`, or a
  bare `host:port` (read as SOCKS5). A SOCKS5 upstream carries every
  transport; an HTTP CONNECT upstream requires HTTP/2 mode. The URL is passed
  to the core via `--upstream`, and credentials are redacted in `aether-ctl show`.
- **MASQUE Startup Deadline** bounds connection and first data validation for
  MASQUE/MIM; its default is 30 seconds.
- **Disable Profile Retry** applies to WireGuard/gool/MIM and prevents retrying
  alternate noise profiles after a failed scan.

### Reliability settings

- **Keepalive** applies to WireGuard, gool, and MIM.
- **Reconnect Delay** controls the core retry delay.
- **Validation Timeout** controls the data-plane validation wait.
- **Quick Reconnect** rechecks the cached endpoint before scanning.
- **Data-plane Watchdog** periodically tests traffic through SOCKS5. After
  repeated failures it terminates the stuck core and lets procd start a clean
  instance. Install `curl` to enable it.
- **Wait for WARP Connection** (`watchdog_wait_ready`, on by default) checks
  the current core PID's logs. Registration and retries reset the failure count.
  In modern gool, the outer MASQUE tunnel alone cannot start the timer.
  After the final tunnel connects, the watchdog waits `watchdog_startup_grace`
  (default 120 seconds) before counting failed probes. Without a readiness
  message it can confirm connectivity through a successful SOCKS request.
  A core stuck registering can wait indefinitely. Inspect `logread -e aether`.
  For the old process-start timer, run `aether-ctl set watchdog_wait_ready 0`
  and restart Aether. Set it to 1 to switch back. Tor-only and Psiphon-only
  always use the process-start timer, with a 180-second minimum for an active
  exit policy.
- **Log Traffic Stats** (core v2.1+) writes bytes up/down and uptime to syslog
  (`logread -e aether`). Off by default.

## Zero Trust

The LuCI **Zero Trust** section supports headless Cloudflare organization
enrollment with:

- Team name;
- Access client ID;
- Access client secret;
- Existing access token (for headless deployments);
- optional organization Gateway mode.

The secret is stored in `/etc/config/aether`, protected as a root-only file,
and redacted from CLI output and service command listings. Gateway mode is
off by default because organization filtering and logging are opt-in.

Interactive email-code enrollment should be performed with the Aether core
directly from an interactive terminal, not from the boot service.

## Quick routes with Tor or Psiphon first

In generated mode on core 2.4 or 2.5, open Basic Settings → Quick routes. Clear Handshake Via and Upstream Proxy first. Choose a route, review the form and click Save & Apply. The buttons set existing fields. They do not start a second service. Each sets HTTP/2 and disables the other carrier while retaining its saved settings.

| Network order | Protocol | Reverse carrier |
| --- | --- | --- |
| Tor → MASQUE over HTTP/2 | MASQUE | Tor |
| Tor → MASQUE over HTTP/2 → WARP WireGuard | modern gool | Tor |
| Psiphon → MASQUE over HTTP/2 | MASQUE | Psiphon |
| Psiphon → MASQUE over HTTP/2 → WARP WireGuard | modern gool | Psiphon |

Both carriers supply TCP streams. WireGuard needs UDP, so the WireGuard presets use a MASQUE outer hop. Direct WireGuard and classic gool are incompatible with reverse mode. To return to a direct connection, set both modes to Off and review the protocol and HTTP/2 settings.

## Passwall2 Integration

If you run Passwall 2 to transparently proxy LAN clients through Aether, the
client can manage the required setup for you. Use the **Passwall2 Integration**
section on the LuCI page (below *Advanced settings*) or the CLI:

```sh
aether-ctl passwall status            # state, localhost_proxy, matching nodes
aether-ctl passwall localhost off     # stop Passwall2 proxying router-local traffic
aether-ctl passwall localhost on      # re-enable it
aether-ctl passwall add-node          # create the one canonical node: aether_node
```

Behavior:

- Save Aether first, then refresh Passwall2 status. Use the main SOCKS listener (default 127.0.0.1:1819 locally) as the final output. The Tor and Psiphon side ports bypass WARP. In manual mode the integration reads the primary bind from the command.
- Status shows the selected global node, matching SOCKS endpoints and conflicting Aether nodes. Node creation is blocked if router-local proxying is on, a listener overlaps the global SOCKS port, or the upstream points back at that local port. Resolve the warning before selecting Aether. Disabling localhost proxy affects all router-originated traffic and restarts Passwall2 if enabled. It is never changed by a route button.
- Select the created node in Passwall2 or a shunt rule and apply. Check the actual route from a LAN device. Custom firewall and ACL rules can still create a loop. A listening port alone does not confirm that WARP is ready.
- `add-node` creates exactly one node named `aether_node` (Xray, socks,
  raw transport) pointing at Aether's current listen address. It never creates
  a second entry.
- If an existing Aether-related node points at a different address/port,
  nothing is changed: the CLI and LuCI print repair instructions instead
  (edit that node's Address/Port under Services -> Passwall2 -> Nodes, or
  delete it and run `add-node` again).

### Live check with an OpenWrt LAN client

Use an isolated test client without another VPN. Repeat for each quick route on each core. Wait for the selected carrier and tunnel to connect. On the router, substitute the actual SOCKS bind. These checks assume curl with SOCKS support and the Passwall2 nftables backend.

```sh
aether-ctl passwall status
nft list table inet passwall2
curl -q -fsS --max-time 60 --noproxy '' --proxy socks5h://127.0.0.1:1819 https://www.cloudflare.com/cdn-cgi/trace | grep '^warp='
```

From the LAN client covered by the Aether ACL, run this without an explicit proxy. The request contacts Cloudflare and prints only the WARP field.

```sh
curl -q -fsS --max-time 60 --noproxy '*' https://www.cloudflare.com/cdn-cgi/trace | grep '^warp='
```

Expect `warp=on` or `warp=plus` on both probes. Verify the matching Passwall2 rule counter increases or correlate a fresh Xray access log entry with the test client and destination. The WARP field alone cannot identify the carrier. Check Aether logs for the selected route. If only the router succeeds, check LAN ACLs, IPv6 and bypass rules. On an isolated fail-closed test network, stop Aether briefly and repeat the LAN check. Any successful response indicates another path. Restore Aether and confirm recovery. Never interrupt a tunnel used for management.

## Performance Profile (core v1.8+)

Core v1.8 introduced a resource profile (`--perf low|medium|high`). During installation,
`install.sh` inspects the router's total RAM and sets the initial value in
`/etc/config/aether`. Operators can adjust it at any time in LuCI (Advanced section
-> **Performance Profile**: `Low`, `Medium`, `High`) or via
`aether-ctl set perf_profile low|medium|high`. To re-detect automatically based on RAM,
run `aether-ctl auto-perf`:
| Total RAM | Profile |
| --- | --- |
| < 256 MB | `low` |
| 256 MB – 768 MB | `medium` |
| > 768 MB | `high` |

Measured on core v1.9.0 (x86_64, peak VmRSS sampled every second; 50 MB
download plus a 5 MB PUT upload per run — the shared `__up` endpoint resets
the upload after part of the body, which does not affect the buffer-driven
peak; MB ≈ peak_kb/1024):

| Protocol | Profile | Download peak | Upload peak |
| --- | --- | --- | --- |
| MASQUE | low | 10.2 MB | 9.8 MB |
| MASQUE | medium | 15.9 MB | 12.6 MB |
| MASQUE | high | 22.6 MB | 12.3 MB |
| WireGuard | low | 7.9 MB | 7.6 MB |
| WireGuard | medium | 12.9 MB | 11.2 MB |
| WireGuard | high | 20.0 MB | 10.7 MB |
| gool | low | 7.8 MB | 7.7 MB |
| gool | medium | 13.4 MB | 11.2 MB |
| gool | high | 20.9 MB | 10.9 MB |

Peak memory scales with the profile, not the protocol; idle RSS is ~5.6–7.1 MB
across the board. The thresholds above leave headroom below the measured peaks
for routers with less RAM.

Routing rules (`--route-block`, `--route-direct`), custom in-tunnel DNS,
firewall marks, and TLS key-share groups remain deliberately unexposed by this
client. Transparent-proxy tools such as Passwall2 handle traffic splitting
better on this router; the remaining controls retain their core defaults.

## Modern gool, register and API options (core v2.3 / v2.4)

- **gool Flavor** (core v2.3+): `modern` runs WireGuard inside a MASQUE tunnel
  (the core default since 2.3); `classic` is the older WireGuard-in-WireGuard
  hop pair. Existing gool installs are kept on `classic` by the installer.
  Modern gool takes the MASQUE options (HTTP/2, fragmentation, ECH, SNI), an
  optional **gool MASQUE Hop** (`gool_peer`), and can carry reverse Tor/Psiphon.
  The dual-hop fields below belong to classic gool.
- **Register** (core v2.3+): `aether-ctl register [masque|wg|gool|gool-classic|mim|all]`
  registers WARP identities and exits without starting a tunnel. Stop the
  service first. The core also registers on demand, so this is optional; use it
  to pre-provision or to tell a registration failure from a tunnel failure.
- **Gateway certificate pinning** (`tls_verify`): the core pins the gateway
  certificate by default when a Zero Trust team is set. `0` disables it (sent to
  the core through `AETHER_TLS_VERIFY`, never as a flag), `1` forces it on.
- **ECH resolver / domain** (`ech_dns`, `ech_domain`, core v2.3+): used when ECH is set. `ech_dns` must be a URL (`udp://1.1.1.1:53`, `tcp://...` or `https://1.1.1.1/dns-query`); a bare IP makes the core stop.
- **MASQUE SNI** (`masque_sni`, core v2.4+): TLS server name sent to the gateway;
  core default `www.cloudflare.com`; a DNS name, not an IP.
- **WARP API** (`api_address`, `api_host`, `api_sni`, core v2.4+): where and under
  which names registration calls go. Leave empty for the core fallback chain.
- **TLS fingerprint tuning** (core v2.4+): `tls_ciphers`, `tls13_ciphers`,
  `tls_groups`, `tls_key_shares`, `tls_sigalgs`, `tls_cert_compression`,
  `tls_alps`, `tls_trust_anchors`, `tls_server_padding`, and the switches
  `disable_grease`, `enable_grease_sigalgs`, `enable_ech_grease`,
  `disable_ocsp_stapling`, `disable_sct`, `disable_session_ticket`,
  `disable_extension_permutation`. All off by default; wrong values can break the tunnel.
- **Verified scan** (`scan_mode=verified`, core v2.4+): the quiet scan, formerly `stealth`.
- **Upstream proxy** is validated (`[socks5|socks5h|http://][user:pass@]host:port`).
  Core v2.4 exits when it cannot dial the upstream.
- **Readiness**: in core v2.4 the SOCKS5 port is open immediately and clients wait
  until the tunnel validates. Check `aether-ctl status`/`log`, not just the port.
- **Fragment size** now defaults to `8-16` and, on v2.4, `fragment_tls` also
  fragments the WARP API calls for WireGuard and classic gool.

## Dual-Hop gool Endpoints (core v1.9+)

Core v1.9 lets you pin each WARP-in-WARP hop independently. In LuCI the
**gool Outer Hop** / **gool Inner Hop** fields appear when the protocol is
`gool` (Advanced section); on the CLI:

```sh
aether-ctl set wiw_outer 162.159.192.1:2408
aether-ctl set wiw_inner 188.114.96.1:2408
aether-ctl set wiw_outer auto   # clear back to auto-scan
```

Set one hop and the core scans only for the other; set both and no scan runs.
`auto` (or an empty value) restores the default behaviour where the core scans
both hops. A named hop is retried on reconnect instead of being replaced.

## MASQUE-in-MASQUE, QUIC v2, and Tor (core v2+)

Core v2 adds `mim`, a second MASQUE tunnel inside the first. Set `mim_outer`,
`mim_inner`, or `mim_peers` when you need fixed endpoints; otherwise the core
selects them. `quic_v2` is enabled by default and maps to `--no-quic-v2` only
when disabled.

Tor is available through `tor_mode`:

- `tunnel` keeps the normal WARP SOCKS5 listener and adds a Tor listener; Tor
  traffic travels through WARP.
- `reverse` reaches MASQUE through Tor and leaves through WARP; it requires a
  MASQUE-side carrier (MASQUE, MIM, or modern gool) over HTTP/2.
- `only` serves Tor from the main SOCKS5 listener and does not establish WARP.

The control appears only on Core v2; it requires a Core package built with Tor
support and any required pluggable transports. The client gates the controls by
version, not by inspecting whether the installed Core package has that build
feature. `reverse` additionally requires a MASQUE-side carrier — MASQUE, MIM, or
modern gool (core v2.3+). WireGuard and the classic gool are refused because the
tunnel is dialled over Tor, which carries TCP only; the CLI rejects both
directions at set time.

The Status panel shows the configured `Tor` state (`Enabled at <bind>`,
`Disabled`, or `Needs core v2.0+`); it is not proof that Tor has bootstrapped.
A **Check Tor IP** button verifies the exit
(`Tor ✓ <ip> — <ms>ms`) via `https://check.torproject.org/api/ip`. The same
check exists on the CLI:

```sh
aether-ctl check-tor        # Tor exit IP and IsTor status (alias: tor-ip)
```

`tor_bind` (default `127.0.0.1:1820`) and `tor_dir` tune the listener and
state directory; `tor_bridges` (`auto`/`on`/`off`) controls bridge fallback
for blocked networks. Core v2.1 also fetches bridgedb through the WARP tunnel
when Tor rides inside it, and adds:

- `tor_relays` (`auto` / `only` / `off` / a count) for onionoo relays as extra
  bridges;
- `tor_relay_ports` (`web` = 80/443, `any`);
- `tor_bridge_file` for a torrc-style bridge list;
- `tor_http` for an optional HTTP CONNECT listener on the Tor exit.

The CLI check is bounded (8s connect / 22s max) so the LuCI button stays under
the ubus RPC timeout — slow circuits report `FAILED`, never a transport error.
In manual command mode without `--tor` in the arguments, `check-tor` refuses
instantly instead of timing out.

If the Tor listener accepts connections but bootstrap never completes, look
for `problem with filesystem permissions` in `logread -e aether`: Arti
refuses state whose ancestor directories are not root-owned or are
group/world-writable (stock OpenWrt images and tar overlays both break this).
The service logs a warning for unsafe permissions on `/` or `/etc`. Review these directories before restarting Tor.

## Psiphon (core v2.1+)

Psiphon uses the same three-mode shape as Tor and needs the Psiphon console
client from the core archive in `/usr/bin/pt` (installed automatically).

- `tunnel` keeps the WARP SOCKS5 listener and adds a Psiphon listener
  (`psiphon_bind`, default `127.0.0.1:1821`); Psiphon traffic travels through
  WARP.
- `reverse` reaches MASQUE through Psiphon and leaves through WARP; it requires a
  MASQUE-side carrier (MASQUE, MIM, or modern gool, core forces HTTP/2) and is
  refused for WireGuard and the classic gool.
- `only` serves Psiphon from the main SOCKS5 listener and does not establish
  WARP. It cannot be combined with `tor_mode=only`.

`psiphon_front` (`auto`/`cdn`/`direct`) maps to `--psiphon-mode` and is omitted
when `auto`. `psiphon_region` is a two-letter country such as `DE`.
`psiphon_http` is an optional HTTP CONNECT listener.

The Status panel shows the configured `Psiphon` state. A **Check Psiphon IP**
button (and `aether-ctl check-psiphon`, alias `psiphon-ip`) probes the Psiphon
SOCKS listener with the same 8s/22s bound as `check-tor`. In manual mode
without `--psiphon` in the arguments, the check refuses immediately.

```sh
aether-ctl set psiphon_mode tunnel
aether-ctl set psiphon_front cdn
aether-ctl check-psiphon
```

## Custom Command Line

The **Custom Command** section (last on the LuCI page) hands you the core
command line. In **Generated** mode (default) it shows the current command
reported by procd, read-only. Refresh the page after a restart to see the new
generated command. In **Manual** mode a large text box accepts your own
arguments:

- space-separated, no quotes or shell features;
- a leading `/usr/bin/aether` or `/usr/bin/aether-run` is stripped
  automatically, so pasting the whole shown command works;
- empty input falls back to generated flags with a log line;
- still launched through `aether-run`, so Zero Trust secrets stay in the
  environment and out of process listings;
- applies on restart and is remembered in UCI (`command_mode`,
  `custom_command`; `auto` clears the latter on the CLI).

Manual mode bypasses **every** UCI option — protocol, Tor, binds, everything.
The `test`, `check-ip`, `check-tor`, and `check-psiphon` probes read the
manual binds instead (`check-tor` / `check-psiphon` refuse immediately when
`--tor` / `--psiphon` is absent rather than timing out). The CLI validates
`set` values up front (`tor_bind` as `ip:port`, `tor_dir` as an absolute path,
`reverse` only over MASQUE, MIM, or modern gool) and `status`/`show` show
the effective obfuscation profile, e.g. `balanced (stored firewall)` when the
stored value is remapped for the protocol family.

## CLI

```sh
aether-ctl start
aether-ctl stop
aether-ctl restart
aether-ctl status
aether-ctl show
aether-ctl log 100
aether-ctl test google.com
aether-ctl check-ip                     # public IP, country, latency
aether-ctl check-tor                    # Tor exit IP and IsTor status (v2+ Tor modes)
aether-ctl check-psiphon                # Psiphon exit IP (v2.1+ Psiphon modes)
aether-ctl passwall status            # Passwall2 bridge status
aether-ctl passwall localhost off     # disable Passwall2 router-local proxying
aether-ctl set protocol wg
aether-ctl auto-perf                      # auto-detect RAM and set recommended profile (v1.8+)
aether-ctl set perf_profile medium       # or set explicitly: low / medium / high (v1.8+)
aether-ctl set wiw_outer 162.159.192.1:2408   # gool outer hop (v1.9+)
aether-ctl set wiw_inner 188.114.96.1:2408    # gool inner hop (v1.9+)
aether-ctl set protocol mim                     # MASQUE-in-MASQUE (v2+)
aether-ctl set quic_v2 off                      # disable v2 QUIC opener (v2+)
aether-ctl set ech auto                         # enable ECH discovery (v1.9+)
aether-ctl set tor_mode tunnel                  # Tor through WARP (v2+)
aether-ctl set exit_loc '!IR'                   # refuse Iranian WARP exits (v2.1+)
aether-ctl set psiphon_mode tunnel              # Psiphon through WARP (v2.1+)
aether-ctl set command_mode manual               # custom core arguments
aether-ctl set custom_command '--bind 0.0.0.0:1819 --wg'  # space-separated
aether-ctl passwall add-node          # create a socks node pointing at Aether
aether-ctl set upstream_proxy socks5://192.0.2.10:1082
aether-ctl update
aether-ctl change-version v1.5.0 --start
aether-ctl update --version v1.5.0 --start
```

`Enable on Boot` is separate from runtime control:

```sh
aether-ctl set enabled yes   # enable startup after reboot
aether-ctl set enabled no    # disable startup after reboot
aether-ctl start             # start now, regardless of boot setting
aether-ctl stop              # stop now, regardless of boot setting
```

## Install and update

Run the installer as root on the router. It downloads the matching musl
binary, verifies its SHA-256 checksum, stages all support files, preserves
existing configuration by default, refreshes LuCI caches, and restarts the
required web services.

```sh
setup=$(wget -qO- https://raw.githubusercontent.com/moein8668-git/aether-openwrt-client/main/setup.sh) && sh -c "$setup" aether --start
```

Select the client by number or tag. Enter selects main. To preview a client without installing, use `aether-ctl update --client v0.10.0 --check`. Back up before downgrading. Old releases use their own defaults and migration rules.

The v0.13 installer lists up to five newest stable core releases from v1.5.0 onward
and defaults to v2.5.0. For automation use `--non-interactive`; add
`--version vX.Y.Z` to choose a valid published release from v1.5.0 onward.
`aether-ctl update` uses the same client picker. Add `--client main` to skip it.
`aether-ctl change-version vX.Y.Z` is the explicit shortcut for
switching core versions. Before starting and before LuCI renders its form, the
client detects the installed core. v1.5 hides and does not pass the v1.6-only
HTTP CONNECT proxy, MASQUE startup deadline, and core log-level options. v1.6
uses the v1.6 capability set, and v1.7 or newer adds upstream proxy chaining
(the `upstream_proxy` option). Updates preserve the UCI configuration and
identities unless `--force-config` is specified.

Fresh installs listen on `0.0.0.0:1819` for LAN clients. Because SOCKS5 has no
authentication, protect the port with firewall rules or change it to
`127.0.0.1:1819` for router-local use.

If the new LuCI page does not appear after an update, sign out and back in,
use `Ctrl+F5`, or open LuCI in an incognito/private window or a different
browser. Browser JavaScript caches can keep the previous page.

## Uninstall

Normal removal keeps configuration and identities:

```sh
setup=$(wget -qO- https://raw.githubusercontent.com/moein8668-git/aether-openwrt-client/main/setup.sh) && sh -c "$setup" aether --uninstall
```

Use `--purge` only when you also want to delete `/etc/config/aether` and
`/etc/aether`, including registered identities.

## Troubleshooting

### Diagnosing a timeout

1. On the router, run `aether-ctl status` and `aether-ctl log 100`. The `running` state confirms that the process exists. During `starting`, SOCKS may queue requests until the tunnel is ready. Tor bootstrap can take several minutes.
2. Before readiness, `Last network error` may show a hint from the current process. A single failed attempt can coexist with a working alternative route.

| Hint | What to check |
| --- | --- |
| `Network unreachable` | Check WAN status, `ip -4 route show` and `ip -6 route show`. If policy routing is enabled, inspect the applicable table and router output rules. |
| `DNS or UDP route unreachable` | Check whether the router can reach its configured resolver and send UDP. Changing resolvers alone cannot restore a missing route. |

3. For reverse routes, run `aether-ctl check-tor` or `aether-ctl check-psiphon` for the selected carrier. These use side ports. Once ready, test the final exit with `aether-ctl check-ip` and `aether-ctl test google.com`. If only the side port succeeds, check MASQUE registration and validation logs and, for modern gool, the inner WireGuard stage.
4. If the main exit works on the router but LAN traffic fails, follow the [LAN check](#live-check-with-an-openwrt-lan-client). Redact IP addresses, bridge details and private identifiers before sharing logs.

The watchdog and the SOCKS checks above ignore `.curlrc` and `NO_PROXY`. With the default `watchdog_wait_ready=1`, do not rely on automatic recovery during initial bootstrap.

### Other issues

- Tor listening on `:1820` but never connecting: look for `problem with
  filesystem permissions` in the log. Check the ownership and permissions
  of Tor's state directory and its parents. Bootstrap can take several minutes.
- In manual mode, include the desired Tor flag in the command. The core ignores `tor_mode` here. Use `--tor-reverse` for a reverse route. The client strips a leading binary path. Pasting the full shown command used to
  crash-loop the core (fixed: leading `/usr/bin/aether(-run)` is dropped).
- `aether-ctl test <host>` printing the help page means the installed
  `aether-ctl` predates the `test` dispatch (update the client files); the
  tunnel itself is unaffected — `check-ip` still proves it.
- When deploying the overlay, copy individual files to avoid changing system directory permissions.
- A blank LuCI page with `TypeError: Class must be a descendant of
  CBIAbstractValue` means a cached page referencing a widget your form.js
  lacks — hard-refresh (`Ctrl+F5`).
- If LuCI is stale, use a private window or a fresh browser before reinstalling.

## Combining Tor and Psiphon

Both can run through WARP. One can carry WARP in reverse while the other runs inside it. Reverse needs MASQUE, MIM or modern gool. Clear Handshake Via first. For either **only** mode, turn the other service off. Use the main SOCKS address and the chosen service’s HTTP address. The WARP HTTP listener is inactive. Choose distinct ports for wildcard and loopback listeners.

On core 2.4 and 2.5, LuCI can override Tor transport paths, Psiphon fronting lists, server entries and configuration. Use trusted executable paths only. Advanced core settings include tunnel DNS, socket marking, routing rules and separate identity paths. Direct rules bypass WARP. Keep private identity files backed up. Scan switches override saved endpoints without erasing them.

Keep **Skip certificate root checks** off. It weakens verification of sign-in and downloads. Generated commands omit this switch on 2.4. Clear it before downgrading so it cannot reactivate on upgrade. Review manual arguments separately before changing versions.

### Psiphon tabs on Aether 2.4 and 2.5

- **Dashboard** shows recent messages for the current Aether PID. Time since ready and available countries require matching log entries. Check exit IP on demand to send a Cloudflare trace request through Psiphon. The displayed time includes the HTTP request.
- **Connection** offers region suggestions plus manual two-letter codes. Use Automatic with CDN fronting. QUIC needs a direct connection. TLS and SSH are also available when WARP carries Psiphon.
- **CDN** tests explicit IPv4 edges directly using the first configured SNI. The optional startup check contacts up to four edges concurrently and keeps all of them even after a timeout. Manual tests accept up to 16. These requests bypass the tunnel and reveal the router's network address to the edge. TLS success alone does not verify a working tunnel.
- **Advanced** can set Psiphon bootstrap DNS and increase parallel workers from 10 to 16. This is a worker setting, since the bundled client has no BeastMode key. These settings or an explicit transport disable dynamic tactics. Leave them at defaults with custom JSON or a regional Handshake Via. DNS does not enforce LAN routing or prevent leaks.
- **Diagnostics** includes process-specific logs. Stop Aether manually before clearing the default Psiphon server database or replacing its companion. Clearing the database also discards cached tactics and server affinity. Keep a backup when offline. Custom paths are excluded. Repair downloads the exact release matching the installed core (2.4.0 or 2.5.0 on x86_64, aarch64 or armv7), verifies both the archive and executable, and replaces only the managed Psiphon binary. Ensure sufficient temporary and flash storage. If LuCI times out, run `aether-ctl psi-check` to verify the result. The CLI also supports `psi-repair` and `psi-cache`.

### Tor tabs on Aether 2.4 and 2.5

- **Dashboard** reads bootstrap progress, stage and time since readiness from recent logs for the current process. A missing log entry means the stage is unknown. The Tor Project can confirm the exit. Cloudflare reports the IP and country of its own request, which may use a different circuit. Direct IP comparison requires confirmation because it bypasses the Tor proxy.
- **Connection** controls Tor mode and the additional SOCKS and HTTP listeners. Tor-only uses the main SOCKS address. Use separate ports for Psiphon and Tor.
- **Bridges** accepts up to 128 unique lines in LuCI. The client checks basic syntax and removes duplicates. Arti performs the final checks. Lines are stored in UCI and may appear in backups. For confidential bridges, leave saved lines disabled and use a private external file. Off overrides both sources. With bridges enabled, saved lines take precedence over an external file. The transport selector filters the saved lines. List first changes file order only. Arti schedules the connections. Plain bridges can use the upstream proxy. Pluggable transports may dial outside WARP. Their names alone do not guarantee binary support.
- **Smart Connect** exposes automatic fallback timeouts in seconds. Empty values use core defaults. Aether remembers the last successful automatic transport type when trying alternative groups. It may skip fallback inside WARP. To force bridges choose the explicit bridge policy. Manual lists bypass automatic discovery. Inspect the last successful type or forget it while stopped.
- **Advanced** checks the bundled Lyrebird against the exact core release. A build may identify itself as devel. Verify the checksum before relying on a version string. Stop Aether before installing the matching binary or clearing the directory database. Only managed paths are supported. Tor keys, bridge memory and Psiphon data are preserved.
- **Diagnostics** checks SOCKS, HTTPS, remote hostname resolution, IPv6 exit reachability, directory permissions and transports. Direct IPv6 comparison is separate and may reveal the router address. These tests cannot establish that all LAN traffic uses Tor. Speed tests request 256 KiB. Use public HTTPS URLs without secrets. Log filtering and clearing affect only the Tor view. Review copied text before sharing.
