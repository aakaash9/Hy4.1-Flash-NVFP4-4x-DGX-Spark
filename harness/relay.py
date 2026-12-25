"""Spark Two to Four on the second pair of ConnectX links via Spark Three."""

import os
import socket
import sys
import threading

listen, peer, source, upstream = sys.argv[1:]


def forward(src, dst):
    r, w = os.pipe()
    try:
        while size := os.splice(src.fileno(), w, 1048576):
            while size:
                n = os.splice(r, dst.fileno(), size)
                if not n:
                    return
                size -= n
    except OSError:
        pass
    finally:
        os.close(r)
        os.close(w)
        try:
            dst.shutdown(socket.SHUT_WR)
        except OSError:
            pass


def relay(client):
    with (
        client,
        socket.create_connection(
            (upstream, 22049), timeout=8, source_address=(source, 0)
        ) as server,
    ):
        server.settimeout(None)
        sender = threading.Thread(target=forward, args=(client, server), daemon=True)
        sender.start()
        forward(server, client)
        sender.join()


with socket.create_server((listen, 22049)) as listener:
    while True:
        client, addr = listener.accept()
        if addr[0] == peer:
            threading.Thread(target=relay, args=(client,), daemon=True).start()
        else:
            client.close()
