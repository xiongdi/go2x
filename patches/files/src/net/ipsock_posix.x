// Copyright 2009 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//x:build unix || js || wasip1 || windows

// X 0.0.3 — src/net/ipsock_posix.x
module net

import context
import internal.poll
import net.netip
import os
import runtime
import syscall
import unsafe as _

// IpStackCapabilities.probe probes IPv4, IPv6 and IPv4-mapped IPv6 communication
// capabilities which are controlled by the IPV6_V6ONLY socket option
// and kernel configuration.
// Should we try to use the IPv4 socket interface if we're only
// dealing with IPv4 sockets? As long as the host system understands
// IPv4-mapped IPv6, it's okay to pass IPv4-mapped IPv6 addresses to
// the IPv6 interface. That simplifies our code and is most
// general. Unfortunately, we need to run on kernels built without
// IPv6 support too. So probe the kernel to figure it out.
function (mutable p: &IpStackCapabilities).probe() {
    when runtime::GOOS is {
        "js" | "wasip1" => {
            p.ipv4_enabled = true
            p.ipv6_enabled = true
            p.ipv4_mapped_i_pv6_enabled = true
            return
        }
    }
    let (s, err) = sys_socket(syscall::AF_INET, syscall::SOCK_STREAM, syscall::IPPROTO_TCP)
    when err is {
        syscall::EAFNOSUPPORT | syscall::EPROTONOSUPPORT => {
        }
        nil => {
            poll::close_func(s)
            p.ipv4_enabled = true
        }
    }
    let mutable probes: [struct { laddr: TCPAddr, value: integer }] = [struct { laddr: TCPAddr, value: integer } { laddr: TCPAddr { ip: parse_ip("::1") }, value: 1 }, struct { laddr: TCPAddr, value: integer } { laddr: TCPAddr { ip: i_pv4(127, 0, 0, 1) }, value: 0 }]
    when runtime::GOOS is {
        "dragonfly" | "openbsd" => {
            probes = probes[..<1]
        }
    }
    for i in 0..<probes.length() {
        let (s, mutable err) = sys_socket(syscall::AF_INET6, syscall::SOCK_STREAM, syscall::IPPROTO_TCP)
        if err != nil {
            continue
        }
        defer poll::close_func(s)
        syscall::setsockopt_int(s, syscall::IPPROTO_IPV6, syscall::IPV6_V6_ONLY, probes[i].value)
        let (sa, _re_0_1) = probes[i].laddr.sockaddr(syscall::AF_INET6)
        err = _re_0_1
        if err != nil {
            continue
        }
        {
            let err = syscall::bind(s, sa)
            if err != nil {
                if err != syscall::EPERM and err != syscall::EACCES {
                    continue
                }
            }
        }
        if i == 0 {
            let (cs, cerr) = sys_socket(syscall::AF_INET6, syscall::SOCK_STREAM, syscall::IPPROTO_TCP)
            if cerr == nil {
                defer poll::close_func(cs)
                syscall::setsockopt_int(cs, syscall::IPPROTO_IPV6, syscall::IPV6_V6_ONLY, 1)
                let (csa, caerr) = (&TCPAddr { ip: parse_ip("::1"), port: 1 }).sockaddr(syscall::AF_INET6)
                if caerr == nil {
                    let cerr2 = syscall::connect(cs, csa)
                    if cerr2 != nil and os::is_permission(cerr2) {
                        continue
                    }
                }
            }
            p.ipv6_enabled = true
        } else {
            p.ipv4_mapped_i_pv6_enabled = true
        }
    }
}

// favorite_addr_family returns the appropriate address family for the
// given network, laddr, raddr and mode.
// If mode indicates "listen" and laddr is a wildcard, we assume that
// the user wants to make a passive-open connection with a wildcard
// address family, both AF_INET and AF_INET6, and a wildcard address
// like the following:
// - A listen for a wildcard communication domain, "tcp" or
// "udp", with a wildcard address: If the platform supports
// both IPv6 and IPv4-mapped IPv6 communication capabilities,
// or does not support IPv4, we use a dual stack, AF_INET6 and
// IPV6_V6ONLY=0, wildcard address listen. The dual stack
// wildcard address listen may fall back to an IPv6-only,
// AF_INET6 and IPV6_V6ONLY=1, wildcard address listen.
// Otherwise we prefer an IPv4-only, AF_INET, wildcard address
// listen.
// - A listen for a wildcard communication domain, "tcp" or
// "udp", with an IPv4 wildcard address: same as above.
// - A listen for a wildcard communication domain, "tcp" or
// "udp", with an IPv6 wildcard address: same as above.
// - A listen for an IPv4 communication domain, "tcp4" or "udp4",
// with an IPv4 wildcard address: We use an IPv4-only, AF_INET,
// wildcard address listen.
// - A listen for an IPv6 communication domain, "tcp6" or "udp6",
// with an IPv6 wildcard address: We use an IPv6-only, AF_INET6
// and IPV6_V6ONLY=1, wildcard address listen.
// Otherwise guess: If the addresses are IPv4 then returns AF_INET,
// or else returns AF_INET6. It also returns a boolean value what
// designates IPV6_V6ONLY option.
// Note that the latest DragonFly BSD and OpenBSD kernels allow
// neither "net.inet6.ip6.v6only=1" change nor IPPROTO_IPV6 level
// IPV6_V6ONLY socket option setting.
// favoriteAddrFamily should be an internal detail,
// but widely used packages access it using linkname.
// Notable members of the hall of shame include:
// - github.com/database64128/tfo-go/v2
// - github.com/metacubex/tfo-go
// - github.com/sagernet/tfo-go
// Do not remove or change the type signature.
// See go.dev/issue/67401.
//x:linkname favorite_addr_family net.favoriteAddrFamily
function favorite_addr_family(network: string, laddr: Sockaddr, raddr: Sockaddr, mode: string) -> (integer, boolean) {
    when network[network.length() - 1] is {
        '4' => {
            return (syscall::AF_INET, false)
        }
        '6' => {
            return (syscall::AF_INET6, true)
        }
    }
    if mode == "listen" and (laddr == nil or laddr.is_wildcard()) {
        if supports_i_pv4map() or not supports_i_pv4() {
            return (syscall::AF_INET6, false)
        }
        if laddr == nil {
            return (syscall::AF_INET, false)
        }
        return (laddr.family(), false)
    }
    if (laddr == nil or laddr.family() == syscall::AF_INET) and (raddr == nil or raddr.family() == syscall::AF_INET) {
        return (syscall::AF_INET, false)
    }
    return (syscall::AF_INET6, false)
}

//x:linkname internet_socket net.internetSocket
function internet_socket(ctx: context::Context, net: string, laddr: Sockaddr, mutable raddr: Sockaddr, sotype: integer, proto: integer, mode: string, ctrl_ctx_fn: (context::Context, string, string, syscall::RawConn) -> Error) -> (&NetFD, Error) {
    when runtime::GOOS is {
        "aix" | "freebsd" | "windows" | "openbsd" | "js" | "wasip1" => {
            if mode == "dial" and raddr.is_wildcard() {
                raddr = raddr.to_local(net)
            }
        }
    }
    let (family, ipv6only) = favorite_addr_family(net, laddr, raddr, mode)
    return socket(ctx, net, family, sotype, proto, ipv6only, laddr, raddr, ctrl_ctx_fn)
}

//x:linkname ip_to_sockaddr_inet4 net.ipToSockaddrInet4
function ip_to_sockaddr_inet4(mutable ip: IP, port: integer) -> (syscall::SockaddrInet4, Error) {
    if ip.length() == 0 {
        ip = i_pv4zero
    }
    let ip4 = ip.to4()
    if ip4 == nil {
        return (syscall::SockaddrInet4 {}, &AddrError { err: "non-IPv4 address", addr: ip.string() })
    }
    let sa = syscall::SockaddrInet4 { port: port }
    sa.addr[..].copy_from(ip4)
    return (sa, nil)
}

//x:linkname ip_to_sockaddr_inet6 net.ipToSockaddrInet6
function ip_to_sockaddr_inet6(mutable ip: IP, port: integer, zone: string) -> (syscall::SockaddrInet6, Error) {
    if ip.length() == 0 or ip.equal(i_pv4zero) {
        ip = i_pv6zero
    }
    let ip6 = ip.to16()
    if ip6 == nil {
        return (syscall::SockaddrInet6 {}, &AddrError { err: "non-IPv6 address", addr: ip.string() })
    }
    let sa = syscall::SockaddrInet6 { port: port, zone_id: zone_cache.index(zone) as uint32 }
    sa.addr[..].copy_from(ip6)
    return (sa, nil)
}

// ip_to_sockaddr should be an internal detail,
// but widely used packages access it using linkname.
// Notable members of the hall of shame include:
// - github.com/database64128/tfo-go/v2
// - github.com/metacubex/tfo-go
// - github.com/sagernet/tfo-go
// Do not remove or change the type signature.
// See go.dev/issue/67401.
//x:linkname ip_to_sockaddr net.ipToSockaddr
function ip_to_sockaddr(family: integer, ip: IP, port: integer, zone: string) -> (syscall::Sockaddr, Error) {
    when family is {
        syscall::AF_INET => {
            let (mutable sa, err) = ip_to_sockaddr_inet4(ip, port)
            if err != nil {
                return (nil, err)
            }
            return (&sa, nil)
        }
        syscall::AF_INET6 => {
            let (mutable sa, err) = ip_to_sockaddr_inet6(ip, port, zone)
            if err != nil {
                return (nil, err)
            }
            return (&sa, nil)
        }
    }
    return (nil, &AddrError { err: "invalid address family", addr: ip.string() })
}

//x:linkname addr_port_to_sockaddr_inet4 net.addrPortToSockaddrInet4
function addr_port_to_sockaddr_inet4(ap: netip::AddrPort) -> (syscall::SockaddrInet4, Error) {
    let addr = ap.addr()
    if not addr.is4() and not addr.is4_in6() {
        return (syscall::SockaddrInet4 {}, &AddrError { err: "non-IPv4 address", addr: addr.string() })
    }
    let sa = syscall::SockaddrInet4 { addr: addr.as4(), port: ap.port() as integer }
    return (sa, nil)
}

//x:linkname addr_port_to_sockaddr_inet6 net.addrPortToSockaddrInet6
function addr_port_to_sockaddr_inet6(ap: netip::AddrPort) -> (syscall::SockaddrInet6, Error) {
    let addr = ap.addr()
    let sa = syscall::SockaddrInet6 { addr: addr.as16(), port: ap.port() as integer, zone_id: zone_cache.index(addr.zone()) as uint32 }
    return (sa, nil)
}
