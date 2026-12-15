# Lab only: adds net-lab's three hooks to a COPY of tailscale.com/wgengine/magicsock/magicsock.go
# (v1.106.3). Each anchor must occur exactly once, or nothing is written.
#   python3 -I apply-hooks.py IN OUT
import sys

src, dst = sys.argv[1], sys.argv[2]
s = open(src).read()
hooks = [
    # 1. Every Conn gets its shaped link, if net-lab asked for one.
    ('\tc.logf("magicsock: disco key = %v", c.discoAtomic.Short())\n\treturn c, nil\n}',
     '\tc.logf("magicsock: disco key = %v", c.discoAtomic.Short())\n\tmeowLabAttach(c)\n\treturn c, nil\n}'),
    # 2. Single datagrams (disco, and WireGuard when batching is off).
    ('\tif c.onlyTCP443.Load() {\n\t\treturn false, nil\n\t}\n\tswitch {\n\tcase addr.Addr().Is4():\n\t\t_, err = c.pconn4.WriteToUDPAddrPort(b, addr)',
     '\tif c.onlyTCP443.Load() {\n\t\treturn false, nil\n\t}\n\tif l := meowLabFor(c); l != nil {\n\t\tl.send(b, addr)\n\t\treturn true, nil\n\t}\n'
     '\tswitch {\n\tcase addr.Addr().Is4():\n\t\t_, err = c.pconn4.WriteToUDPAddrPort(b, addr)'),
    # 3. WireGuard batches to a direct (non-Geneve) address: each packet is buf[offset:].
    ('\tif !hasUDPTransport {\n\t\treturn false, errNoUDP\n\t}\n\tisIPv6 := false',
     '\tif !hasUDPTransport {\n\t\treturn false, errNoUDP\n\t}\n\tif l := meowLabFor(c); l != nil && !addr.vni.IsSet() {\n'
     '\t\tfor _, b := range buffs {\n\t\t\tl.send(b[offset:], addr.ap)\n\t\t}\n\t\treturn true, nil\n\t}\n\tisIPv6 := false'),
]
for old, new in hooks:
    if s.count(old) != 1:
        sys.exit(f"anchor not found exactly once: {old[:60]!r}")
    s = s.replace(old, new)
open(dst, "w").write(s)
