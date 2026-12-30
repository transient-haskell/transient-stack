# A TCP proxy that loses one message and then closes the connection, as a link that fails after the write of the sender
# succeeded. usage: dropproxy.py listenPort targetPort request|response
import socket, sys, threading, time

listen, target, what = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3]
dropped = threading.Event()

def pipe(a, b, direction):
    try:
        while True:
            data = a.recv(65536)
            if not data:
                break
            if direction == what and b'SMore' in data and not dropped.is_set():
                dropped.set()
                print("DROPPED", flush=True)
                # what goes before the message (the greeting of the connection, sent in the same packet) does arrive
                head = data[:data.index(b'SMore')].rstrip(b'0123456789')
                b.sendall(head)
                time.sleep(0.5)
                break
            b.sendall(data)
    except Exception:
        pass
    for s in (a, b):
        try:
            s.shutdown(socket.SHUT_RDWR)
        except Exception:
            pass

server = socket.socket()
server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
server.bind(("127.0.0.1", listen))
server.listen()
while True:
    client, _ = server.accept()
    other = socket.create_connection(("127.0.0.1", target))
    threading.Thread(target=pipe, args=(client, other, "request"), daemon=True).start()
    threading.Thread(target=pipe, args=(other, client, "response"), daemon=True).start()
