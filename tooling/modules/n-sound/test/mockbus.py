#!/usr/bin/env python3
"""Minimal mock D-Bus server for AppTestAgent host tests: accepts AUTH EXTERNAL, answers every method call with an
empty method_return, and logs member + ay body of each call as one line: '<member> <hex bytes>'. Usage: mockbus.py SOCK LOG"""
import socket, struct, sys, os, threading
sp, logp = sys.argv[1], sys.argv[2]
if os.path.exists(sp): os.unlink(sp)
srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); srv.bind(sp); srv.listen(8)
def rd(c, n):
    b = b""
    while len(b) < n:
        x = c.recv(n - len(b))
        if not x: raise EOFError
        b += x
    return b
def handle(c):
    try:
        b = b""
        while not b.endswith(b"BEGIN\r\n"):
            x = c.recv(1)
            if not x: return
            b += x
            if b.endswith(b"\r\n") and b"AUTH" in b.split(b"\r\n")[-2]: c.sendall(b"OK 1234deadbeef\r\n")
        serial_out = 1
        while True:
            fx = rd(c, 16); bl, ser, hl = struct.unpack("<III", fx[4:16])
            rest = rd(c, hl + ((8 - (16 + hl) % 8) % 8) + bl); hdr = rest[:hl]; body = rest[len(rest) - bl:] if bl else b""
            member = ""; o = 0
            while o < hl:
                o = (o + 7) & ~7
                if o >= hl: break
                code = hdr[o]; sl = hdr[o + 1]; sig = chr(hdr[o + 2]); o += 2 + sl + 1
                if sig in "so":
                    o = (o + 3) & ~3; l = struct.unpack("<I", hdr[o:o + 4])[0]; v = hdr[o + 4:o + 4 + l].decode(); o += 4 + l + 1
                    if code == 3: member = v
                elif sig == "g": l = hdr[o]; o += 1 + l + 1
                else: break
            ay = body[4:4 + struct.unpack("<I", body[:4])[0]] if bl >= 4 else b""
            with open(logp, "a") as f: f.write("%s %s\n" % (member, ay.hex()))
            # method_return: header field 5 (reply_serial, u)
            h = bytes([5, 1]) + b"u\0" + struct.pack("<I", ser); h += b"\0" * ((8 - len(h) % 8) % 8)
            msg = b"l\x02\x00\x01" + struct.pack("<III", 0, serial_out, len(h) - ((8 - 8) % 8)) + h
            msg = b"l\x02\x00\x01" + struct.pack("<III", 0, serial_out, 8) + bytes([5, 1]) + b"u\0" + struct.pack("<I", ser)
            serial_out += 1; c.sendall(msg)
    except Exception: pass
    finally: c.close()
while True:
    c, _ = srv.accept(); threading.Thread(target=handle, args=(c,), daemon=True).start()
