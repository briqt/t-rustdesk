package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"golang.org/x/sys/unix"
	"tailscale.com/envknob"
	"tailscale.com/logtail"
	"tailscale.com/net/netmon"
	"tailscale.com/tsnet"
	"tailscale.com/types/logger"
)

type request struct {
	Op, Dir, Host, Default, Key string
	ControlURL, AuthKey         string
	Port                        int
	Interfaces                  []device
}
type device struct {
	Index, MTU int
	Name       string
	Flags      uint
	Addresses  []string
}
type reply struct {
	Error       string `json:"error,omitempty"`
	State       string `json:"state,omitempty"`
	URL         string `json:"url,omitempty"`
	IP          string `json:"ip,omitempty"`
	FD          *int   `json:"fd,omitempty"`
	Local, Peer string
}

var mu sync.Mutex
var node *tsnet.Server
var listener net.Listener
var listenPort int
var incoming chan net.Conn
var stopped chan struct{}
var snapshot struct {
	sync.RWMutex
	list []netmon.Interface
}

func configureNetwork(q request) error {
	result := make([]netmon.Interface, 0, len(q.Interfaces))
	for _, d := range q.Interfaces {
		addrs := make([]net.Addr, 0, len(d.Addresses))
		for _, s := range d.Addresses {
			ip, network, err := net.ParseCIDR(s)
			if err != nil {
				return err
			}
			network.IP = ip
			addrs = append(addrs, network)
		}
		result = append(result, netmon.Interface{Interface: &net.Interface{Index: d.Index, MTU: d.MTU, Name: d.Name, Flags: net.Flags(d.Flags)}, AltAddrs: addrs})
	}
	snapshot.Lock()
	snapshot.list = result
	snapshot.Unlock()
	reportDefault(q.Default)
	if node != nil {
		if mon, ok := node.Sys().NetMon.GetOK(); ok {
			mon.InjectEvent()
		}
	}
	return nil
}

func init() {
	envknob.SetNoLogsNoSupport()
	logtail.Disable()
	netmon.RegisterInterfaceGetter(func() ([]netmon.Interface, error) {
		snapshot.RLock()
		defer snapshot.RUnlock()
		return snapshot.list, nil
	})
}

func closeListener() {
	if listener != nil {
		close(stopped)
		listener.Close()
		listener, incoming = nil, nil
		listenPort = 0
	}
}

// An unbuffered handoff lets stopping a listener cancel every pending accept.
func acceptLoop(l net.Listener, queue chan<- net.Conn, done <-chan struct{}) {
	for {
		c, err := l.Accept()
		if err != nil {
			return
		}
		select {
		case queue <- c:
		case <-done:
			c.Close()
			return
		}
	}
}

func accept(port int) (reply, error) {
	mu.Lock()
	if port != listenPort {
		closeListener()
	}
	if node == nil || port == 0 {
		mu.Unlock()
		return reply{}, nil
	}
	if listener == nil {
		l, err := node.Listen("tcp", fmt.Sprintf(":%d", port))
		if err != nil {
			mu.Unlock()
			return reply{}, err
		}
		listener, listenPort = l, port
		incoming, stopped = make(chan net.Conn), make(chan struct{})
		go acceptLoop(l, incoming, stopped)
	}
	queue, done := incoming, stopped
	mu.Unlock()
	select {
	case c := <-queue:
		return handoff(c)
	case <-done:
	case <-time.After(time.Second):
	}
	return reply{}, nil
}

// Pass the connected stream through a private socketpair. Only the Rust endpoint
// receives a descriptor; no LAN or loopback proxy accepts connections.
func handoff(remote net.Conn) (reply, error) {
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_STREAM, 0)
	if err != nil {
		remote.Close()
		return reply{}, err
	}
	for _, fd := range pair {
		unix.CloseOnExec(fd)
	}
	f := os.NewFile(uintptr(pair[0]), "tailnet")
	local, err := net.FileConn(f)
	f.Close()
	if err != nil {
		unix.Close(pair[1])
		remote.Close()
		return reply{}, err
	}
	go func() {
		var wg sync.WaitGroup
		transfer := func(dst, src net.Conn) {
			defer wg.Done()
			_, err := io.Copy(dst, src)
			if w, ok := dst.(interface{ CloseWrite() error }); ok && err == nil {
				w.CloseWrite()
			} else {
				dst.Close()
			}
		}
		wg.Add(2)
		go transfer(remote, local)
		transfer(local, remote)
		wg.Wait()
		local.Close()
		remote.Close()
	}()
	return reply{FD: &pair[1], Local: remote.LocalAddr().String(), Peer: remote.RemoteAddr().String()}, nil
}

// Each coordination server has its own node identity. The default keeps the
// state directory used by the first release.
func controlProfile(raw, dir string) (string, string, error) {
	if raw == "" {
		return "", dir, nil
	}
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.RawQuery != "" || u.Fragment != "" {
		return "", "", errors.New("enter an HTTPS control server URL")
	}
	u.Host = strings.ToLower(u.Host)
	normalized := strings.TrimRight(u.String(), "/")
	return normalized, filepath.Join(dir, fmt.Sprintf("%x", sha256.Sum256([]byte(normalized)))), nil
}

func dispatch(q request) (reply, error) {
	if q.Op == "accept" {
		return accept(q.Port)
	}
	mu.Lock()
	switch q.Op {
	case "network":
		defer mu.Unlock()
		return reply{}, configureNetwork(q)
	case "start":
		defer mu.Unlock()
		if node != nil {
			return reply{}, nil
		}
		if !filepath.IsAbs(q.Dir) {
			return reply{}, errors.New("invalid private directory")
		}
		control, dir, err := controlProfile(q.ControlURL, q.Dir)
		if err != nil {
			return reply{}, err
		}
		if err := os.MkdirAll(dir, 0700); err != nil {
			return reply{}, err
		}
		if err := os.Setenv("TS_LOGS_DIR", q.Dir); err != nil {
			return reply{}, err
		}
		store, err := stateStore(dir, q.Key)
		if err != nil {
			return reply{}, err
		}
		s := &tsnet.Server{Store: store, Dir: dir, ControlURL: control, AuthKey: q.AuthKey, Hostname: q.Host, Logf: logger.Discard, UserLogf: logger.Discard}
		if err := s.Start(); err != nil {
			s.Close()
			return reply{}, err
		}
		node = s
		return reply{}, nil
	case "stop":
		defer mu.Unlock()
		closeListener()
		if node != nil {
			s := node
			node = nil
			return reply{}, s.Close()
		}
		return reply{}, nil
	}
	s := node
	mu.Unlock()
	if s == nil {
		if q.Op == "status" || q.Op == "dial" {
			return reply{State: "Off"}, nil
		}
		return reply{}, errors.New("Tailscale is disabled")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	client, err := s.LocalClient()
	if err != nil {
		return reply{}, err
	}
	if q.Op == "login" {
		return reply{}, client.StartLoginInteractive(ctx)
	}
	if q.Op == "logout" {
		return reply{}, client.Logout(ctx)
	}
	if q.Op == "status" {
		st, err := client.StatusWithoutPeers(ctx)
		if err != nil {
			return reply{}, err
		}
		r := reply{State: st.BackendState, URL: st.AuthURL}
		if len(st.TailscaleIPs) > 0 {
			r.IP = st.TailscaleIPs[0].String()
		}
		return r, nil
	}
	if q.Op != "dial" {
		return reply{}, errors.New("unknown operation")
	}
	ip, err := netip.ParseAddr(q.Host)
	if err != nil {
		st, err := client.Status(ctx)
		if err != nil {
			return reply{}, err
		}
		name := strings.TrimSuffix(q.Host, ".")
		for _, peer := range st.Peer {
			if strings.EqualFold(strings.TrimSuffix(peer.DNSName, "."), name) && len(peer.TailscaleIPs) > 0 {
				ip = peer.TailscaleIPs[0]
				break
			}
		}
	}
	if !ip.IsValid() || q.Port <= 0 || q.Port > 65535 {
		return reply{}, errors.New("unknown tailnet peer or port")
	}
	d, ok := s.Sys().Dialer.GetOK()
	if !ok || d.NetstackDialTCP == nil {
		return reply{}, errors.New("tailnet is starting")
	}
	target := netip.AddrPortFrom(ip, uint16(q.Port))
	_, via, err := d.UserDialPlan(ctx, "tcp", target.String())
	if err != nil || !via {
		return reply{}, errors.New("no tailnet route to " + net.JoinHostPort(q.Host, strconv.Itoa(q.Port)))
	}
	c, err := d.NetstackDialTCP(ctx, target)
	if err != nil {
		return reply{}, err
	}
	return handoff(c)
}

//export TailnetRequest
func TailnetRequest(raw *C.char) *C.char {
	var q request
	var r reply
	err := json.Unmarshal([]byte(C.GoString(raw)), &q)
	if err == nil {
		r, err = dispatch(q)
	}
	if err != nil {
		r = reply{Error: err.Error()}
	}
	out, _ := json.Marshal(r)
	return C.CString(string(out))
}
func main() {}
