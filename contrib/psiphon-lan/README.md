# Optional Psiphon LAN profile for OpenWrt fw4

This is a separate, opt-in profile. Installing or updating Aether does not
change the firewall. It targets a **single trusted br-lan** on OpenWrt
25.12.5 with firewall4, sing-box-tiny 1.13.21 and Aether 2.5 in generated
Psiphon-only mode. Every client on that bridge uses the same policy, without
browser or device proxy settings.

* New routed IPv4 TCP connections go to sing-box and then Aether SOCKS5
  on 127.0.0.1:1819. Router administration and traffic between devices on
  the same bridge stay local.
* IPv4 TCP/UDP port 53, including queries addressed to the router or an
  external resolver, goes to DNS over HTTPS through the same SOCKS proxy.
  This bypasses local dnsmasq names, filtering and split DNS. Router-originated
  lookups, including tunnel bootstrap, are outside this policy.
* The forward guard drops remaining traffic from br-lan, including QUIC,
  other UDP, ICMP and IPv6. These protocols are **blocked**, not tunneled.
  IPv6 DNS to the router is blocked too. Clients need IPv4 DNS. Some games,
  voice calls, VPNs, IPv6-only sites and access to other routed subnets can
  stop working.
* The policy does not cover other bridges, VLANs, alternate gateways,
  mobile data or applications on the router that relay requests for clients.
  Do not combine with another transparent proxy such as Passwall2.
  Disable flow offloading and drain existing sessions before enabling.
  Use a maintenance window with local console access and a backup.

## Setup

Start on a clean router. Configure Aether for generated commands, Psiphon
only and a SOCKS listener of 127.0.0.1:1819. Confirm that
`aether-ctl check-psiphon` succeeds. Ensure the LAN firewall zone permits
input from clients and the router has enough RAM and flash for both cores.
Reserve TCP 15181 and TCP/UDP 15353. Check that the following destination
files do not exist. Run as root from a copy of this directory.

```sh
apk add sing-box-tiny curl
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

## Restore normal forwarding

This restores the router's previous forwarding policy, which may permit
direct Internet access. Disconnect clients first if needed.

```sh
/etc/init.d/aether-lan disable
/etc/init.d/aether-lan stop
rm /etc/nftables.d/80-aether-lan.nft
fw4 check && /etc/init.d/firewall reload
rm /etc/init.d/aether-lan /etc/aether-lan.json
```

## Reproducing the LAN checks

[QEMU results](https://github.com/Graveyard9988/aether-openwrt-client/actions/runs/52373239612)
and [the exact disposable VM harness](https://github.com/Graveyard9988/aether-openwrt-client/tree/2d0f6339533c66464534a8b876e57719e98aed15)
cover x86-64, AArch64 and ARMv7. The harness runs only in the fork. Never
run its guest setup on a configured router. It replaces the guest configuration.

1. Establish the direct HTTPS trace address on the router and on two separate
   LAN network namespaces. Neither client uses an explicit proxy.
2. Apply the profile. Confirm that the router's SOCKS trace differs from the
   direct address and both clients match the SOCKS result.
3. Resolve example.org over UDP through the router and 9.9.9.9, and over TCP
   through 8.8.8.8. Send IPv4 and IPv6 UDP probes. Stop Aether and repeat.
   Both clients must lose Internet access without receiving DNS answers.
4. Reload fw4 and restart Aether. Require working IP and DNS checks again.
   Inspect the WAN capture for the positive control before activation, no new
   direct TCP SYNs to the trace endpoint afterwards, no plaintext test name
   on port 53, and no packets to the selected public DNS and IPv6 probe targets.

The check covers these destinations and failure modes. It does not establish
an absence of unrelated router DNS traffic or cover every application.
