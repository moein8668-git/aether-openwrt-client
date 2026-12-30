# Dashboard and optional Psiphon companion

These settings are off by default. Use the generated command and Aether 2.4 or later for managed Psiphon profiles. Existing installations keep the companion shipped by Aether.

## Router dashboard

In LuCI → Services → Aether → Advanced, enable Dashboard sampling. Enable Stats and info logging for traffic. Apply and wait for two changed reports. The bars show changes between reports, blue for upload and green for download. Figures are estimates from the core's rounded counters, not billing data. The last 121 samples and daily/monthly totals live in RAM. Reboot clears them. Gaps, restarts and log rotation can lose reports. CPU is system-wide. Available memory is in MiB.

Automatic exit checks require curl and contact the existing IP providers over SOCKS. A new PID or a readiness change in the core log triggers a check on the next sample. Successful checks refresh after five minutes. The final exit can differ from the Psiphon hop in reverse mode. Probe duration includes TLS and HTTP. The requested country is a preference. Download diagnostics omits raw logs, addresses, server codes and secrets.

Daily version checks contact GitHub directly. Check releases also works manually. The dashboard compares numeric tags. It offers a confirmed upgrade for a newer client with a non-older core. Save and back up settings before installation. This uses the project's existing setup path including the core archive checksum and rollback on installation errors. It trusts the upstream client scripts over HTTPS. It does not revert an otherwise successful upgrade for connectivity issues. To select a known pair, run e.g. `aether-ctl update --client v0.13.0 --version v2.5.0 --start`. Older clients may lack these controls. Optional Shiro builds are never replaced automatically.

## Parallel attempts and transport

In Psiphon → Connection, select Custom and pick one or more protocols. UCI accepts a list named psiphon_protocols. QUIC cannot be combined with an upstream or WARP carrier. CDN fronting requires Auto. Managed transport, DNS and pool overrides disable tactics. Leave Parallel attempts blank to preserve Fast connect behavior. Otherwise use 10–250. At startup and on procd recovery the pool is capped as follows, using the first matching row.

| Available memory or CPU | Maximum workers |
|---|---:|
| Under 96 MiB or under 2 CPUs | 10 |
| Under 256 MiB | 16 |
| Under 512 MiB or under 4 CPUs | 32 |
| Under 1 GiB | 64 |
| Under 2 GiB | 128 |
| Otherwise | 250 |

These are conservative policy limits, not guarantees. The existing data-plane watchdog can restart a failed core. Recovery can lower the current pool. Restart the service to reapply the saved target.

## Optional history

Build on a workstation using Go 1.26.8 and git. The build script archives the pinned revision of [Shirokhorshid's core](https://github.com/shirokhorshid/psiphon-tunnel-core/tree/8d6342ec68dd6d6926939347d3372a28874a15c4) and adds a local notice handler. No Android libraries are used.

```sh
git clone --depth 1 --branch 2026.12.28 https://github.com/shirokhorshid/psiphon-tunnel-core.git shiro-core
tools/build-psiphon.sh shiro-core amd64 psiphon-shiro
sha256sum psiphon-shiro
```

Choose amd64, arm64 or arm (ARMv7). Check free space first. Copy the result as /usr/bin/psiphon-shiro, verify its checksum, set owner root and mode 0755. In Psiphon → Advanced set this executable and enable history. Clear custom JSON, regional handshake helpers and built-in CDN sets. Apply. To revert, turn off history and clear the executable override. The administrator owns the extra binary and removes it separately.

Recent servers shows at most 100 distinct successful connections by code, newest first, with region, protocol, last success and count while retained. Codes are local to the persistent private /etc/aether/server.salt. Put comma-separated codes in Try first or Try last and apply. The latter reduces priority, not a block. Clearing recent history leaves preferences and salt intact. No per-server speed or failure rate is inferred from a proxy-wide counter.

## Checks

Run `sh tests/test-dashboard.sh`, `GO111MODULE=off go test ./tools` and the existing LuCI Playwright test. Run tests/test-install-lab.sh only in a disposable OpenWrt VM.

### Recent traffic restrictions

Rebuild and deploy the optional Psiphon console with the updated build script.
Use a managed profile (for example, enable recent server history) so the
private runtime directory exists. When the server reports disallowed traffic, the dashboard shows a warning for
five minutes in Psiphon modes. The only new data is the last event time in
RAM, cleared by Clear history. The warning can refer to an earlier connection.
It does not identify a destination, port or application. Servers may suppress
duplicate alerts. No warning does not guarantee that WebRTC is available.

A WebRTC application with access to an authorized TURN service can try
`turns:HOST:443?transport=tcp` with relay-only ICE. Configure this in the
application. The router cannot supply credentials for arbitrary clients.
Keep the LAN forwarding guard enabled.

The [isolated test](https://github.com/Graveyard9988/aether-openwrt-client/actions/runs/52400692688)
used coturn and aiortc 1.18.0 without a default route. A relay-only client
exchanged a random DataChannel message through TURN over TLS/TCP 443
and gathered no candidate when TURN was stopped. This checks application
behavior in the lab. It does not demonstrate reachability through a public
Psiphon exit or replace the OpenWrt forwarding guard.
