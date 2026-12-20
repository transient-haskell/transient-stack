"""Hostile peers against one node: sends what a well-behaved node never sends and prints one line per case.
usage: hostile_probe.py <port>"""
import socket, sys, time

port = int(sys.argv[1])


def talk(first, after=b""):
    s = socket.create_connection(("127.0.0.1", port), timeout=0.7)
    s.sendall(first)
    try:
        answer = s.recv(16)
    except OSError:
        answer = b""
    if after:
        try:
            s.sendall(after)
        except OSError:
            pass
    time.sleep(0.1)
    s.close()
    return answer.decode()


def hello(cookie, node_port):
    return f"CLOS {cookie} b \r\nHost: 127.0.0.1\r\nPort: {node_port}\r\n\r\n".encode()


print("bad-cookie", talk(hello("wrong", 9999)))
print("bad-port", talk(b"CLOS cookie1 b \r\nHost: 127.0.0.1\r\nPort: abc\r\n\r\n"))
print("no-host", talk(b"CLOS cookie1 b \r\nPort: 9997\r\n\r\n"))
print("huge-length", talk(hello("cookie1", 9998), b"99999999999SMore/x"))
print("garbage", talk(hello("cookie1", 9996), b"5hello"))
print("not-a-number", talk(hello("cookie1", 9995), b"abc"))
print("huge-post", talk(b"POST /x HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n"))
print("alive", talk(hello("cookie1", 9990)))
