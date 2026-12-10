package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"tailscale.com/net/netns"
	"tailscale.com/tsnet"
	"tailscale.com/tstest/integration"
	"tailscale.com/tstest/integration/testcontrol"
	"tailscale.com/types/logger"
)

// Exercise the same two descriptor handoffs Rust uses with a private control
// server, two real WireGuard nodes and no external login or tailnet account.
func TestTailnetSession(t *testing.T) {
	netns.SetEnabled(false)
	defer netns.SetEnabled(true)
	ctx, cancel := context.WithTimeout(context.Background(), 40*time.Second)
	defer cancel()
	const auth = "local-test-enrollment"
	control := &testcontrol.Server{RequireAuthKey: auth, DERPMap: integration.RunDERPAndSTUN(t, logger.Discard, "127.0.0.1")}
	ctl := httptest.NewServer(control)
	control.HTTPTestServer = ctl
	defer ctl.Close()
	start := func(name string) (*tsnet.Server, string) {
		s := &tsnet.Server{Dir: t.TempDir(), ControlURL: ctl.URL, AuthKey: auth, Hostname: name, Ephemeral: true, Logf: logger.Discard, UserLogf: logger.Discard}
		t.Cleanup(func() { s.Close() })
		st, err := s.Up(ctx)
		if err != nil {
			t.Fatal(err)
		}
		return s, st.TailscaleIPs[0].String()
	}
	android, ip := start("android")
	desktop, other := start("desktop")
	mu.Lock()
	node = android
	mu.Unlock()
	defer func() { mu.Lock(); closeListener(); node = nil; mu.Unlock() }()
	l, err := desktop.Listen("tcp", ":21118")
	if err != nil {
		t.Fatal(err)
	}
	defer l.Close()
	echo := func(c io.ReadWriteCloser) error {
		defer c.Close()
		payload := make([]byte, 4)
		if _, err := io.ReadFull(c, payload); err != nil {
			return err
		}
		_, err := c.Write(payload)
		return err
	}
	result := make(chan error, 1)
	go func() {
		c, err := l.Accept()
		if err == nil {
			err = echo(c)
		}
		result <- err
	}()
	var out reply
	for ctx.Err() == nil {
		out, err = dispatch(request{Op: "dial", Host: other, Port: 21118})
		if err == nil {
			break
		}
		time.Sleep(time.Millisecond * 100)
	}
	if err != nil || out.FD == nil {
		t.Fatalf("outgoing: %v", err)
	}
	roundtrip := func(c io.ReadWriteCloser) error {
		defer c.Close()
		if _, err := io.WriteString(c, "ping"); err != nil {
			return err
		}
		buf := make([]byte, 4)
		if _, err := io.ReadFull(c, buf); err != nil {
			return err
		}
		if string(buf) != "ping" {
			return fmt.Errorf("unexpected echo")
		}
		return nil
	}
	if err := roundtrip(os.NewFile(uintptr(*out.FD), "outgoing")); err != nil {
		t.Fatal(err)
	}
	if err := <-result; err != nil {
		t.Fatal(err)
	}
	// The first accept starts the listener; dial only once it is bound.
	if _, err := accept(21118); err != nil {
		t.Fatal(err)
	}
	go func() {
		c, err := desktop.Dial(ctx, "tcp", net.JoinHostPort(ip, "21118"))
		if err == nil {
			err = roundtrip(c)
		}
		result <- err
	}()
	for ctx.Err() == nil {
		in, err := accept(21118)
		if err != nil {
			t.Fatal(err)
		}
		if in.FD == nil {
			continue
		}
		f := os.NewFile(uintptr(*in.FD), "incoming")
		host, _, err := net.SplitHostPort(in.Peer)
		if err != nil || host != other {
			f.Close()
			t.Fatalf("unexpected peer %q", in.Peer)
		}
		if err := echo(f); err != nil {
			t.Fatal(err)
		}
		break
	}
	select {
	case err := <-result:
		if err != nil {
			t.Fatal(err)
		}
	case <-ctx.Done():
		t.Fatal(ctx.Err())
	}
}

func TestNodeStateRestores(t *testing.T) {
	dir := t.TempDir()
	key := base64.StdEncoding.EncodeToString(make([]byte, 32))
	s, err := stateStore(dir, key)
	if err != nil {
		t.Fatal(err)
	}
	marker := []byte("persistent node identity")
	if err = s.WriteState("node", marker); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(filepath.Join(dir, "node.json"))
	if err != nil || bytes.Contains(data, marker) || bytes.Contains(data, []byte(base64.StdEncoding.EncodeToString(marker))) {
		t.Fatal("node state was not encrypted")
	}
	restored, err := stateStore(dir, key)
	if err != nil {
		t.Fatal(err)
	}
	got, err := restored.ReadState("node")
	if err != nil || !bytes.Equal(got, marker) {
		t.Fatal("node state did not restore")
	}
}

func TestControlProfile(t *testing.T) {
	const dir = "/private/tailnet"
	for _, raw := range []string{"http://example.com", "https://user:pw@example.com", "missing-scheme", "https://example.com/?key=secret"} {
		if _, _, err := controlProfile(raw, dir); err == nil {
			t.Fatalf("accepted invalid URL: %q", raw)
		}
	}
	_, original, err := controlProfile("", dir)
	if err != nil || original != dir {
		t.Fatal("default identity moved")
	}
	server, a, err := controlProfile("https://HEADSCALE.example/", dir)
	if err != nil || server != "https://headscale.example" || a == dir {
		t.Fatal("custom control profile")
	}
	_, b, _ := controlProfile("https://headscale.example", dir)
	_, c, _ := controlProfile("https://other.example", dir)
	if a != b || a == c {
		t.Fatal("control identities overlap")
	}
}
