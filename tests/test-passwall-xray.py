"""Exercise the Passwall2 node with real Xray and an isolated SOCKS5 fixture."""
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time


def reserve(port):
    sock = socket.socket()
    sock.settimeout(4)
    sock.bind(('127.0.0.1', port))
    return sock


def request(port):
    return subprocess.Popen([
        'curl', '-q', '-fsS', '--max-time', '4', '--noproxy', '',
        '--socks5-hostname', '127.0.0.1:%d' % port, 'http://exit.invalid/'
    ], stdout=subprocess.PIPE, stderr=subprocess.PIPE)


def check(host, port):
    assert host == '127.0.0.1'
    with reserve(port) as target, reserve(0) as incoming, tempfile.TemporaryDirectory() as work:
        target.listen()
        local = incoming.getsockname()[1]
        config = {
            'inbounds': [{'listen': host, 'port': local, 'protocol': 'socks',
                          'settings': {'auth': 'noauth'}}],
            'outbounds': [{'protocol': 'socks', 'settings': {'servers': [
                {'address': host, 'port': port}]}}]
        }
        path = Path(work, 'test.json')
        path.write_text(json.dumps(config))
        incoming.close()
        proc = subprocess.Popen([os.environ['XRAY'], 'run', '-config', str(path)],
                                stdout=subprocess.DEVNULL)
        try:
            for _ in range(60):
                try:
                    with socket.create_connection((host, local), timeout=.1):
                        break
                except OSError:
                    time.sleep(.03)
            assert proc.poll() is None
            curl = request(local)
            conn, _ = target.accept()
            with conn, conn.makefile('rb') as reader:
                conn.settimeout(4)
                assert reader.read(1) == b'\x05'
                assert 0 in reader.read(reader.read(1)[0])
                conn.sendall(b'\x05\x00')
                assert reader.read(4) == b'\x05\x01\x00\x03'
                assert reader.read(reader.read(1)[0]) == b'exit.invalid'
                assert reader.read(2) == b'\x00P'
                conn.sendall(b'\x05\x00\x00\x01\x7f\x00\x00\x01\x00P')
                assert reader.readline().startswith(b'GET / ')
                conn.sendall(b'HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\npass')
                conn.shutdown(socket.SHUT_WR)
                stdout, stderr = curl.communicate(timeout=5)
                assert curl.returncode == 0 and stdout == b'pass', stderr
            target.close()
            dropped = request(local)
            dropped.communicate(timeout=5)
            assert dropped.returncode != 0
            print('Xray SOCKS round trip and disconnected upstream passed')
        finally:
            proc.terminate()
            proc.wait(timeout=5)


if __name__ == '__main__':
    check(sys.argv[1], int(sys.argv[2]))
