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
