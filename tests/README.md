# Aether client verification

For a PowerShell deployment, run `./tests/tools/deploy.ps1 -RouterHost router.example.org` from the repository root. Replace the example with your test router's hostname or IPv4 address. The script uses SSH as root and restarts rpcd. Add `-Config` only to overwrite the router's Aether configuration.

## Local checks

Run from the repository root with Node.js available. The static suite skips its JavaScript tests when Node.js is absent.

```sh
sh tests/test-static.sh
sh tests/test-helpers.sh
node --check files/www/luci-static/resources/view/aether.js
```

The static suite runs client selection, updater forwarding, identity and transport safety, service configuration and watchdog replay. The Passwall persistence check uses a disposable UCI package when the OpenWrt CLI is available. These checks do not establish a live tunnel.

The watchdog replay also covers a new tunnel coming up during a failed probe under the same PID. Duplicate ready messages must not renew grace. The private helper tests simulate failed writes and commits and verify that credentials survive failed changes.

## OpenWrt lab

Use a disposable VM with a snapshot, root access, the v2.5 core and client files installed. Copy the repository scripts, tests, README.md and files tree to a private staging directory. Run from that directory. Check free space before the isolated installation test, which copies the core and system libraries into a temporary filesystem.

```sh
sh tests/test-static.sh
sh tests/test-helpers.sh
sh tests/test-install-lab.sh
```

The installation test runs the actual scripts under chroot. It uses local archives and simulated release metadata and init hooks. It checks preservation across both update paths, checksum rejection, ordinary removal, purge and ownership of transports. It does not exercise GitHub downloads or procd. Use `sh setup.sh --client main --check` to check the public archive separately.

The chroot suite injects a partial watchdog copy during a forced config replacement. It checks original file hashes after rollback, then verifies that an uncommitted helper deletion preserves the secret and a committed deletion removes it.

### Live network tests

For recovery, the timeout applies separately to initial connectivity and to the period after the test pauses the core. An in-flight request can add up to 12 seconds to either deadline.

Test the default `!IR` exit policy separately. A tunnel can validate and then reject the selected exit. The remaining cases disable exit policy for the duration of the test to isolate transport behavior.

Record service state, boot setting and checksums of /etc/config/aether and /etc/config/passwall2 before and after. Run cases sequentially. Results directories contain private identities. Retain only sanitized summaries and remove the temporary results after reviewing them.

```sh
sh tests/fresh-registration.sh /tmp
sh tests/live-test.sh case default-policy 120 protocol=masque
sh tests/live-test.sh case h3 120 protocol=masque exit_loc=off
sh tests/live-test.sh case h2 120 protocol=masque http2_mode=1 exit_loc=off
sh tests/live-test.sh case gool 180 protocol=gool exit_loc=off
sh tests/live-test.sh case mim 180 protocol=mim exit_loc=off
sh tests/live-test.sh recovery masque 240 protocol=masque exit_loc=off
```

Fresh registration creates new accounts. An optional second argument supplies a credential-free SOCKS5 URL only to the extra handshake case. Check the actual negotiated transport in the core log. A saved identity alone does not establish traffic.

The service harness requires an inactive service and no pending Aether UCI edits. It temporarily replaces the Aether configuration with repository defaults and uses a private identity path. The exit trap restores the original file. A power loss or SIGKILL can bypass this trap. Keep a separate backup. The recovery case pauses only its verified core PID and requires watchdog intervention, a different PID and another successful WARP trace.

In LuCI, verify the reported versions, state, protocol controls, watchdog and Passwall section. Do not save settings during a service test.

### Psiphon integration checks

Pass extracted official x86_64 release directories in 2.4.0, 2.5.0 order. The Python test reuses a temporary state directory across a 2.5 → 2.4 → 2.5 switch. It exercises real Aether and companion startup with a refusing local upstream. Only run where loopback port 1 is unused. Successful startup does not establish internet reachability, Tor bootstrap completion or a working WARP tunnel.

```sh
python3 tests/test-psiphon-cores.py /tmp/2.4.0 /tmp/2.5.0
sh tests/test-psiphon.sh /tmp/2.5.0.tar.gz /tmp/2.4.0.tar.gz
CHROMIUM=/usr/bin/chromium node tests/test-psiphon-luci.js /path/to/luci/modules/luci-base/htdocs/luci-static/resources
```

The optional maintenance archives must be named after their versions. The test uses temporary paths and never changes installed transports. The browser test requires Playwright, Chromium and LuCI (tested with openwrt-25.12). All router RPC responses are simulated.

The same commands cover Tor and coexistence with Psiphon. The release test also starts Tor with a documentation-only bridge address and checks deduplication and the unchanged Psiphon profile. The browser suite exercises six Tor tabs, diagnostics and both joint and Psiphon-only saves. The archive test checks Lyrebird replacement without modifying the Psiphon executable. Direct IP comparisons are excluded from automatic network checks.

### Passwall2 routes

With OpenWrt UCI on PATH, the static suite exercises all four presets against temporary packages. The optional command below uses the Passwall2 source defaults and starts Xray locally with the SOCKS endpoint read from each generated node. A fixture answers for Aether and then disconnects. No system configuration is edited.

```sh
XRAY=/path/to/xray sh tests/test-passwall-routes.sh /path/to/luci-app-passwall2/root/usr/share/passwall2/0_default_config
```

The separate real-core suite covers startup of all four presets on each version. These tests do not apply OpenWrt firewall rules or prove remote connectivity.

### Live route validation, 2026-12-17

The four local Xray round trips and upstream disconnect checks passed again with Passwall2 defaults. Separate Linux probes used Aether 2.4.0 and 2.5.0, each with all four reverse presets, temporary profiles and no refusing upstream. After 15 seconds of startup, all eight HTTPS requests via the primary SOCKS listener timed out at 20 seconds. Tor reported unreachable relay connections and Psiphon reported unreachable UDP DNS. The environment's HTTP proxy could reach Cloudflare, but native carrier connectivity was unavailable. These results cannot establish a client regression or validate transparent forwarding.

OpenWrt with active Passwall2 and a LAN client remains unverified. Follow the [English procedure](../CLIENT-GUIDE.en.md#live-check-with-an-openwrt-lan-client) or [Persian guide](../CLIENT-GUIDE.fa.md). Record the core version, preset, both WARP results, matching firewall or Xray evidence, and recovery outcome. Omit addresses and credentials.

A follow-up removed the startup fixture's test-only CDN address, forced alternate DNS, fast profile and disabled Tor bridges. All eight default-carrier probes still timed out (10 seconds before probing, 20 seconds per request). The host had no IPv4 routes and only loopback IPv6 connectivity. Neither longer client timeouts nor switching to a different public resolver supplies a missing route.

On OpenWrt, run `aether-ctl status` while starting. A network hint refers to the current process and can reflect a failed individual attempt. Check `ip -4 route show`, `ip -6 route show`, WAN state and router-originated DNS and relay access before testing LAN forwarding. A WAN may use policy routing. Do not disable firewall protection to diagnose it. The watchdog and explicit SOCKS checks ignore curl startup files and NO_PROXY to keep probes on the intended listener.

### Live Psiphon exits on OpenWrt

Run `sh tests/test-live-exits.sh` **only in a fresh disposable OpenWrt guest**.
It restarts the service and clears the recent history. Install curl, Aether
2.5.0 and the [optional companion](../ROUTER-DASHBOARD.md). Use generated
mode, a loopback SOCKS listener, Psiphon only, server history, dashboard
sampling and automatic exit checks. Start the service before the test.
The guest needs working DNS, a correct clock and direct Internet access.

The test compares a direct Cloudflare trace against the Psiphon trace,
checks the final IP command, checks the dashboard and requires a fresh
history entry or updated connection count after restart. It reports status
labels instead of printing public IPs or server codes. Different providers
may use different address families. An IP difference alone does not prove
that the entire router routes through the proxy.
