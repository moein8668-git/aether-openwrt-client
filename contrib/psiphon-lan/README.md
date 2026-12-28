# Optional Psiphon LAN profile for OpenWrt fw4

This is a separate, opt-in profile. Installing or updating Aether does not
change the firewall. It targets a **single trusted br-lan** on OpenWrt
25.12.5 with firewall4, sing-box-tiny 1.13.21 and Aether 2.5 in generated
Psiphon-only mode. Every client on that bridge uses the same policy, without
browser or device proxy settings.

* New routed IPv4 and IPv6 TCP connections go to sing-box and then Aether SOCKS5
  on 127.0.0.1:1819. Router administration and traffic between devices on
  the same bridge stay local.
* IPv4 and IPv6 TCP/UDP port 53, including queries addressed to the router or an
  external resolver, goes to DNS over HTTPS through the same SOCKS proxy.
  This bypasses local dnsmasq names, filtering and split DNS. Router-originated
  lookups, including tunnel bootstrap, are outside this policy.
* Other unicast UDP uses nftables TPROXY, sing-box and the loopback-only
  aether-udpgw adapter. It multiplexes datagrams on Psiphon's UDPGW stream
  through a SOCKS CONNECT to the server-side gateway (127.0.0.1:7300).
  No raw UDP is sent to the destination from the router. There is no direct
  fallback. The adapter accepts numeric destinations only and rejects private
  destinations, SOCKS fragments and payloads over 32768 bytes. Its limits
  are 128 simultaneous local associations and 1024 active flows.
* The guard drops remaining routed packets, including ICMP. DHCP and
  local multicast are outside the tunnel. The router must already provide
  IPv6 addresses and a default route to LAN clients. The exit must also
  support IPv6. UDP over a shared stream can add delay or packet loss.
  The exit can restrict individual services and ports.
* The policy does not cover other bridges, VLANs, alternate gateways,
  mobile data or applications on the router that relay requests for clients.
  Do not combine with another transparent proxy such as Passwall2.
  Disable flow offloading and drain existing sessions before enabling.
  Use a maintenance window with local console access and a backup.

## Build the UDP adapter

From this directory on a workstation with Go 1.21 or newer, select
`amd64`, `arm64` or `arm` (ARMv7). For example, for ARM64:

```sh
GO111MODULE=off go test ./udpgw
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 GOARM=7 go build -trimpath -o aether-udpgw ./udpgw/main.go
sha256sum aether-udpgw
```

Transfer the binary alongside the profile, verify the checksum on the router
and check that its architecture matches. The ordinary Aether installer
neither installs the adapter nor changes routing.

## Setup

Start on a clean router. Configure Aether for generated commands, Psiphon
only and a SOCKS listener of 127.0.0.1:1819. Confirm that
`aether-ctl check-psiphon` succeeds. Ensure the LAN firewall zone permits
input from clients and the router has enough RAM and flash for both cores.
Reserve ports 15181–15184, 15190, 15353 and 15354. Policy rule priority
15190, route table 15190 and mark bit 0x40000000 must be unused for both
address families. Verify with ip rule, ip route show table all, their -6
variants and nft list ruleset. Check that the following destination files
do not exist. Run as root from a copy of this directory.

```sh
apk add sing-box-tiny curl kmod-nft-tproxy ip-full
cp aether-udpgw /usr/bin/aether-udpgw
chmod 755 /usr/bin/aether-udpgw
sing-box check -c ./aether-lan.json
cp aether-lan.json /etc/aether-lan.json
cp aether-lan /etc/init.d/aether-lan
chmod 755 /etc/init.d/aether-lan
cp aether-lan.nft /etc/nftables.d/80-aether-lan.nft
fw4 check && /etc/init.d/firewall reload &&
    /etc/init.d/aether-lan start && /etc/init.d/aether-lan enable
```

If validation fails, remove the new include before restarting the firewall.
Keep the package's separate sing-box service disabled. Enable Aether on boot.
The guard remains active if either service stops. A stopped or flushed
firewall, a broken ruleset at boot or a different service taking the SOCKS
port is outside this protection. Recheck the rules after firmware upgrades.

## Checking IPv6 availability

Run `sh check-ipv6` to test HTTPS to an IPv6 literal through Aether.
If only IPv4 works, `sh check-ipv6 --retry 6` tries up to six sessions
(20 maximum). Each retry restarts Aether and interrupts existing connections.
It never changes the requested country or saved preferences. With history
enabled, a working exit code can be added to Try first. This is a preference,
not a guarantee. A successful HTTPS probe does not verify every UDP port.

## Restore normal forwarding

This restores the router's previous forwarding policy, which may permit
direct Internet access. Disconnect clients first if needed.

```sh
/etc/init.d/aether-lan disable
/etc/init.d/aether-lan stop
rm /etc/nftables.d/80-aether-lan.nft
fw4 check && /etc/init.d/firewall reload
rm /etc/init.d/aether-lan /etc/aether-lan.json /usr/bin/aether-udpgw
```

## Reproducing the LAN checks

[QEMU results](https://github.com/Graveyard9988/aether-openwrt-client/actions/runs/52378028817)
and [the exact disposable VM harness](https://github.com/Graveyard9988/aether-openwrt-client/tree/6e8aacc9125b482f377ca066e380ba3479d89b3f)
cover x86-64, AArch64 and ARMv7. The harness runs only in the fork. Never
run its guest setup on a configured router. It replaces the guest configuration.
The harness may try other egress regions in the disposable guest if IPv6
is unavailable. On a router, choose another region manually if retries fail.
The check-ipv6 command does not change your region.

1. Establish the direct HTTPS trace address on the router and on two separate
   LAN network namespaces. Neither client uses an explicit proxy.
2. Apply the profile. Confirm that the router's SOCKS trace differs from the
   direct address. Require both clients to match the respective SOCKS
   trace over IPv4 and native IPv6.
3. Resolve example.org over UDP through the router and 9.9.9.9, and over TCP
   through 8.8.8.8. Check UDP to the router's IPv6 address and TCP to an
   external IPv6 resolver. Require NTP replies over both IPv4 and IPv6
   with the original request nonce echoed. Stop Aether and repeat.
   Both clients must lose Internet access without receiving DNS answers.
4. Reload fw4 and restart Aether. Require working IP and DNS checks again.
   Inspect the WAN capture for the positive control before activation, no new
   direct TCP SYNs to the trace endpoint afterwards, no plaintext test name
   on port 53, and no packets to the selected public DNS, NTP and IPv6 probe targets.

The check covers these destinations and failure modes. It does not establish
an absence of unrelated router DNS traffic or cover every application.

### HTTP/3 and WebRTC coverage

The [live protocol run](https://github.com/Graveyard9988/aether-openwrt-client/actions/runs/52389674406)
**failed the WebRTC data-channel check** on all three architectures.
The [test harness](https://github.com/Graveyard9988/aether-openwrt-client/tree/ce290b8b72a01ad450bdc237a84fd13596d6893e/tests)
used two LAN clients per guest without application proxies.

- Before and after service recovery, both clients negotiated QUIC and
  received HTTP/3 trace responses matching the IPv4 and IPv6 tunnel exits.
  The public IPv4 addresses gathered via STUN also matched the tunnel.
- While Aether was stopped, neither client completed the tested HTTP/3
  requests, obtained a STUN reflexive candidate or resolved the test name.
  WAN capture checks found no direct UDP to the tested HTTP/3, STUN or
  Janus ICE destinations and no plaintext test names on port 53.
- Janus signaling succeeded, but ICE checks timed out through the tunnel.
  The same data-channel echo worked directly from each CI runner.
  The instrumented gateway wrote high-port UDP frames but recorded no
  matching replies. The counters alone cannot locate a drop.

A [follow-up diagnostic run](https://github.com/Graveyard9988/aether-openwrt-client/actions/runs/52397368393)
also completed the direct echo from the same LAN client through each
OpenWrt guest before activation. With Psiphon active, the test gateway
logged seven STUN binding writes to each of 12 Janus candidate ports.
In all six rounds (three architectures, before and after restart), the
client received a disallowed-traffic alert 25–191 ms after the first
such write. All 12 tunneled echo attempts timed out during ICE.

This strongly suggests an exit traffic policy restriction. The alert
does not identify a destination, so it cannot establish a blanket port
rule. The [reference server implementation](https://github.com/shirokhorshid/psiphon-tunnel-core/blob/8d6342ec68dd6d6926939347d3372a28874a15c4/psiphon/server/udp.go#L223-L228)
silently discards denied UDP forwarding requests. The live exit rules
and server logs were unavailable.

A successful STUN lookup alone does not establish that calls work.
Audio, video, TURN relays and browser exposure of local ICE addresses
were not tested. Keep the forwarding guard enabled if a call fails.
