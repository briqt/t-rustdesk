package main

import "tailscale.com/net/netmon"

func reportDefault(name string) { netmon.UpdateLastKnownDefaultRouteInterface(name) }
