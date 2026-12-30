// Linux sidecar for the Aether Psiphon-only profile. Only loopback sockets
// are opened here. All remote datagrams use the same Psiphon UDPGW channel.
package main

import (
	"encoding/binary"
	"errors"
	"io"
	"log"
	"net"
	"net/netip"
	"sync"
	"time"
)

const (
	maxPayload = 32768
	maxFlows   = 1024
	idle       = 90 * time.Second
)

var loopback = net.IPv4(127, 0, 0, 1)
var invalid = errors.New("invalid packet")

// SOCKS requests contain literal IPs only. In particular never resolve a
// client hostname using the router resolver.
func address(r io.Reader, typ byte) (netip.AddrPort, error) {
	n := 4
	if typ == 4 {
		n = 16
	} else if typ != 1 {
		return netip.AddrPort{}, invalid
	}
	var b [18]byte
	if _, err := io.ReadFull(r, b[:n+2]); err != nil {
		return netip.AddrPort{}, err
	}
	ip, _ := netip.AddrFromSlice(b[:n])
	return netip.AddrPortFrom(ip, binary.BigEndian.Uint16(b[n:])), nil
}

func openGateway() (net.Conn, error) {
	c, err := net.DialTimeout("tcp4", "127.0.0.1:1819", 5*time.Second)
	if err != nil {
		return nil, err
	}
	c.SetDeadline(time.Now().Add(12 * time.Second))
	var answer [4]byte
	if _, err = c.Write([]byte{5, 1, 0}); err == nil {
		_, err = io.ReadFull(c, answer[:2])
	}
	if err != nil || answer[0] != 5 || answer[1] != 0 {
		c.Close()
		return nil, invalid
	}
	// Psiphon intercepts this CONNECT on its server, as in the mobile client.
	if _, err = c.Write([]byte{5, 1, 0, 1, 127, 0, 0, 1, 28, 132}); err == nil {
		_, err = io.ReadFull(c, answer[:])
	}
	if err == nil && answer[0] == 5 && answer[1] == 0 {
		if _, err = address(c, answer[3]); err == nil {
			c.SetDeadline(time.Time{})
			return c, nil
		}
	}
	c.Close()
	return nil, invalid
}

type session struct {
	socket *net.UDPConn
	peer   netip.AddrPort
}
type flow struct {
	owner *session
	dest  netip.AddrPort
}
type entry struct {
	flow
	last time.Time
}
type gateway struct {
	sync.Mutex
	conn    net.Conn
	entries map[uint16]entry
	ids     map[flow]uint16
	next    uint16
}

var gw = gateway{entries: make(map[uint16]entry), ids: make(map[flow]uint16)}

func (g *gateway) reset() {
	if g.conn != nil {
		g.conn.Close()
		g.conn = nil
	}
	clear(g.entries)
	clear(g.ids)
}

func (g *gateway) remove(id uint16) {
	delete(g.ids, g.entries[id].flow)
	delete(g.entries, id)
}

// SOCKS UDP and UDPGW both end the address with a big-endian port.
// UDPGW uses little endian for its length and connection identifier.
func frame(id uint16, fresh bool, d netip.AddrPort, payload []byte) []byte {
	h := []byte{0, 0, 0, byte(id), byte(id >> 8)}
	if fresh {
		h[2] |= 2
	}
	if d.Addr().Is6() {
		h[2] |= 8
	}
	h = append(h, d.Addr().AsSlice()...)
	h = binary.BigEndian.AppendUint16(h, d.Port())
	h = append(h, payload...)
	binary.LittleEndian.PutUint16(h, uint16(len(h)-2))
	return h
}

func (g *gateway) send(f flow, payload []byte) {
	g.Lock()
	defer g.Unlock()
	if g.conn == nil {
		c, err := openGateway()
		if err != nil {
			return
		}
		g.conn = c
		go g.receive(c)
	}
	id, known := g.ids[f]
	if !known {
		if len(g.ids) >= maxFlows {
			return
		}
		for {
			g.next++
			if _, ok := g.entries[g.next]; !ok {
				break
			}
		}
		id = g.next
		g.ids[f] = id
	}
	g.entries[id] = entry{f, time.Now()}
	g.conn.SetWriteDeadline(time.Now().Add(5 * time.Second))
	if _, err := g.conn.Write(frame(id, !known, f.dest, payload)); err != nil {
		g.reset()
	}
}

// Psiphon replies can omit the IPv6 flag. Use the bound flow family and
// require that the returned address and port match before dispatch.
func response(b []byte, d netip.AddrPort) []byte {
	n := d.Addr().BitLen() / 8
	if len(b) < 5+n || len(b) > 5+n+maxPayload {
		return nil
	}
	ip, _ := netip.AddrFromSlice(b[3 : 3+n])
	if ip != d.Addr() || binary.BigEndian.Uint16(b[3+n:]) != d.Port() {
		return nil
	}
	h := []byte{0, 0, 0, 1}
	if n == 16 {
		h[3] = 4
	}
	return append(h, b[3:]...)
}

// The caller holds the gateway lock. Invalid frames must not renew a flow.
func (g *gateway) reply(id uint16, packet []byte) (*session, []byte) {
	e, ok := g.entries[id]
	if !ok {
		return nil, nil
	}
	b := response(packet, e.dest)
	if b == nil {
		return nil, nil
	}
	e.last = time.Now()
	g.entries[id] = e
	return e.owner, b
}

func (g *gateway) receive(c net.Conn) {
	defer func() {
		g.Lock()
		defer g.Unlock()
		if g.conn == c {
			g.reset()
		}
	}()
	buf := make([]byte, maxPayload+21)
	for {
		if _, err := io.ReadFull(c, buf[:2]); err != nil {
			return
		}
		n := int(binary.LittleEndian.Uint16(buf))
		if n < 3 || n > len(buf) {
			return
		}
		if _, err := io.ReadFull(c, buf[:n]); err != nil {
			return
		}
		if buf[0]&1 != 0 {
			continue
		}
		id := binary.LittleEndian.Uint16(buf[1:])
		g.Lock()
		if g.conn != c {
			g.Unlock()
			return
		}
		owner, b := g.reply(id, buf[:n])
		g.Unlock()
		if owner != nil {
			owner.socket.WriteToUDPAddrPort(b, owner.peer)
		}
	}
}

func serve(c net.Conn) {
	defer c.Close()
	c.SetDeadline(time.Now().Add(10 * time.Second))
	var b [256]byte
	if _, err := io.ReadFull(c, b[:2]); err != nil || b[0] != 5 {
		return
	}
	methods := b[:int(b[1])]
	if _, err := io.ReadFull(c, methods); err != nil {
		return
	}
	ok := false
	for _, m := range methods {
		if m == 0 {
			ok = true
		}
	}
	if !ok {
		return
	}
	if _, err := c.Write([]byte{5, 0}); err != nil {
		return
	}
	if _, err := io.ReadFull(c, b[:4]); err != nil || b[0] != 5 || b[1] != 3 || b[2] != 0 {
		return
	}
	_, err := address(c, b[3])
	if err != nil {
		return
	}
	s, err := net.ListenUDP("udp4", &net.UDPAddr{IP: loopback})
	if err != nil {
		return
	}
	defer s.Close()
	port := s.LocalAddr().(*net.UDPAddr).Port
	if _, err = c.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, byte(port >> 8), byte(port)}); err != nil {
		return
	}
	c.SetDeadline(time.Time{})
	go func() { io.Copy(io.Discard, c); s.Close() }()
	owner := &session{socket: s}
	defer func() {
		gw.Lock()
		defer gw.Unlock()
		for id, e := range gw.entries {
			if e.owner == owner {
				gw.remove(id)
			}
		}
	}()
	buf := make([]byte, maxPayload+23)
	for {
		s.SetReadDeadline(time.Now().Add(2 * idle))
		n, src, err := s.ReadFromUDPAddrPort(buf)
		if err != nil {
			return
		}
		if !src.Addr().IsLoopback() {
			continue
		}
		if owner.peer.IsValid() && src != owner.peer {
			continue
		}
		if n < 10 || buf[0] != 0 || buf[1] != 0 || buf[2] != 0 {
			continue
		}
		size := 4
		if buf[3] == 4 {
			size = 16
		} else if buf[3] != 1 {
			continue
		}
		if n < 6+size || n > 6+size+maxPayload {
			continue
		}
		ip, _ := netip.AddrFromSlice(buf[4 : 4+size])
		p := binary.BigEndian.Uint16(buf[4+size:])
		if !ip.IsGlobalUnicast() || ip.IsPrivate() || ip.Is4In6() || p == 53 || p == 0 {
			continue
		}
		if !owner.peer.IsValid() {
			owner.peer = src
		}
		gw.send(flow{owner, netip.AddrPortFrom(ip, p)}, buf[6+size:n])
	}
}

func main() {
	l, err := net.Listen("tcp4", "127.0.0.1:15190")
	if err != nil {
		log.Fatal(err)
	}
	go func() {
		for now := range time.Tick(15 * time.Second) {
			gw.Lock()
			for id, e := range gw.entries {
				if now.Sub(e.last) > idle {
					gw.remove(id)
				}
			}
			if len(gw.entries) == 0 {
				gw.reset()
			}
			gw.Unlock()
		}
	}()
	slots := make(chan struct{}, 128)
	for {
		c, err := l.Accept()
		if err != nil {
			log.Fatal(err)
		}
		select {
		case slots <- struct{}{}:
			go func() { defer func() { <-slots }(); serve(c) }()
		default:
			c.Close()
		}
	}
}
