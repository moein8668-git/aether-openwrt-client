package main

import (
	"bytes"
	"encoding/binary"
	"io"
	"net"
	"net/netip"
	"testing"
	"time"
)

func TestFrame(t *testing.T) {
	for _, tc := range []struct {
		to         string
		flag, atyp byte
	}{
		{"192.0.2.9:3478", 2, 1}, {"[2001:db8::42]:443", 10, 4},
	} {
		d := netip.MustParseAddrPort(tc.to)
		data := []byte("test datagram")
		packet := frame(0x1209, true, d, data)
		if binary.LittleEndian.Uint16(packet) != uint16(len(packet)-2) || packet[2] != tc.flag || packet[3] != 9 || packet[4] != 0x12 {
			t.Fatal("incorrect UDPGW header")
		}
		if frame(0x1209, false, d, data)[2]&2 != 0 {
			t.Fatal("rebind on existing flow")
		}
		packet[2] = 0
		out := response(packet[2:], d)
		if len(out) < 4 || out[3] != tc.atyp {
			t.Fatal("wrong SOCKS reply type")
		}
		r := bytes.NewReader(out[4:])
		got, err := address(r, out[3])
		if err != nil || got != d || r.Len() != len(data) || !bytes.HasSuffix(out, data) {
			t.Fatal("reply mismatch")
		}
		for i := 2; i < len(packet)-len(data); i++ {
			if response(packet[2:i], d) != nil {
				t.Fatal("accepted truncated address")
			}
		}
		if response(packet[2:], netip.AddrPortFrom(d.Addr(), 80)) != nil {
			t.Fatal("accepted wrong port")
		}
		packet[5] ^= 1
		if response(packet[2:], d) != nil {
			t.Fatal("accepted wrong IP")
		}
	}
}

func TestRejectNames(t *testing.T) {
	if _, err := address(bytes.NewReader([]byte{3, 'a', 'b', 'c', 0, 80}), 3); err == nil {
		t.Fatal("must not use host DNS")
	}
}

// Two local SOCKS associations use the same destination. Return the replies
// in reverse order and verify the gateway keeps the clients separate.
func TestSharedChannel(t *testing.T) {
	c, remote := net.Pipe()
	defer remote.Close()
	defer c.Close()
	remote.SetDeadline(time.Now().Add(3 * time.Second))
	g := gateway{conn: c, entries: make(map[uint16]entry), ids: make(map[flow]uint16)}
	done := make(chan struct{})
	go func() { g.receive(c); close(done) }()
	socket := func() *net.UDPConn {
		u, err := net.ListenUDP("udp4", &net.UDPAddr{IP: loopback})
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { u.Close() })
		u.SetReadDeadline(time.Now().Add(3 * time.Second))
		return u
	}
	d := netip.MustParseAddrPort("[2001:db8::1]:123")
	clients := []*net.UDPConn{socket(), socket()}
	var frames [][]byte
	for i, client := range clients {
		owner := &session{socket: socket(), peer: client.LocalAddr().(*net.UDPAddr).AddrPort()}
		go g.send(flow{owner, d}, []byte{byte(i)})
		packet := make([]byte, 24)
		if _, err := io.ReadFull(remote, packet); err != nil {
			t.Fatal(err)
		}
		packet[2] = 0
		frames = append(frames, packet)
	}
	if bytes.Equal(frames[0][3:5], frames[1][3:5]) {
		t.Fatal("ID collision")
	}
	for i := 1; i >= 0; i-- {
		if _, err := remote.Write(frames[i]); err != nil {
			t.Fatal(err)
		}
	}
	for i, client := range clients {
		buf := make([]byte, 32)
		n, err := client.Read(buf)
		if err != nil || n != 23 || buf[22] != byte(i) {
			t.Fatalf("wrong association: %d, %v", i, err)
		}
	}
	remote.Close()
	select {
	case <-done:
	case <-time.After(3 * time.Second):
		t.Fatal("stale reader")
	}
	if g.conn != nil || len(g.ids) != 0 || len(g.entries) != 0 {
		t.Fatal("stale flows after disconnect")
	}
}

func TestInvalidReplyDoesNotRenewFlow(t *testing.T) {
	d := netip.MustParseAddrPort("192.0.2.1:443")
	old := time.Unix(1, 0)
	owner := &session{}
	g := gateway{entries: map[uint16]entry{1: {flow{owner, d}, old}}}
	data := bytes.Repeat([]byte{7}, 1200)
	packet := frame(1, false, d, data)[2:]
	for _, bad := range [][]byte{packet[:4], frame(1, false, netip.MustParseAddrPort("192.0.2.1:444"), data)[2:]} {
		if s, b := g.reply(1, bad); s != nil || b != nil || g.entries[1].last != old {
			t.Fatal("invalid packet renewed or reached flow")
		}
	}
	if s, b := g.reply(1, packet); s != owner || !bytes.HasSuffix(b, data) || !g.entries[1].last.After(old) {
		t.Fatal("valid response failed")
	}
}
