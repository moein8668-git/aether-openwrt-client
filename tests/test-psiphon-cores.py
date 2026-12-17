"""Run with extracted Linux x86_64 Aether 2.4.0 and 2.5.0 release directories.

The local refusing upstream deliberately prevents real enrollment or egress.
"""
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
fixture = (ROOT / 'tests/test-v25.sh').read_text().split('test_config_path=')[0]
fixture += """
PSI_RUNTIME="$work/runtime"
test_config_path="$work/identity"
test_tor_dir="$work/tor"
test_psiphon_dir="$work/psi"
test_psiphon_bin="$release/pt/psiphon-tunnel-core"
test_tor_bridges=off
test_psiphon_fast=1
test_psiphon_dns=1.1.1.1,9.9.9.9
test_psiphon_region=DE
test_upstream_proxy=socks5://127.0.0.1:1
procd_set_param() { if [ "$1" = command ]; then echo "$release/aether"; fi; }
procd_append_param() { shift; printf '%s\\n' "$@"; }
start_service
"""


def port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return '127.0.0.1:%d' % sock.getsockname()[1]


def check(release, version, temp, mode, tor, transport):
    bind, side, onion = port(), port(), port()
    env = dict(os.environ, work=temp, version=version, release=str(release),
               test_psiphon_mode=mode, test_tor_mode=tor, test_psiphon_transport=transport,
               test_socks_listen=bind, test_psiphon_bind=side, test_tor_bind=onion)
    if transport == 'auto':
        env.update(test_psiphon_front='cdn', test_psiphon_cdn_ips='192.0.2.1',
                   test_psiphon_cdn_sni='edge.example')
    args = subprocess.check_output(['sh', '-c', fixture, str(ROOT / 'tests/test-v25.sh')],
                                   env=env, text=True).splitlines()
    if mode == 'off':
        assert '--tor-only' in args and not any(x.startswith('--psiphon') for x in args)
    assert ('--tor' in args) == (tor == 'tunnel'), args
    assert ('--psiphon-only' in args) == (mode == 'only'), args
    cfg = Path(temp, 'psi/aether-psiphon.json')
    if mode != 'off':
        cfg.unlink(missing_ok=True)
    original = cfg.read_bytes() if cfg.exists() else None
    with tempfile.TemporaryFile() as log:
        proc = subprocess.Popen(args, cwd=temp, stdout=log, stderr=log, start_new_session=True)
        try:
            for _ in range(50):
                if proc.poll() is not None:
                    break
                if mode == 'off' and Path(temp, 'tor').is_dir():
                    time.sleep(.4)
                    break
                if cfg.exists() and Path(temp, 'psi/ca.psiphon.PsiphonTunnel.tunnel-core/datastore/psiphon.boltdb').exists():
                    time.sleep(.25)
                    break
                time.sleep(.1)
            log.seek(0)
            output = log.read().decode(errors='replace')
            assert proc.poll() is None and cfg.exists(), output[-1600:]
            with socket.create_connection(('127.0.0.1', int(bind.split(':')[1])), timeout=1):
                pass
            if mode == 'off':
                assert 'tor reaching the network' in output and 'starting psiphon' not in output, output[-1200:]
                assert original == cfg.read_bytes()
                print(version, 'Tor-only startup, Psiphon file unchanged')
                return
            assert 'starting psiphon from' in output and 'psiphon stopped' not in output, output[-1200:]
            settings = json.loads(cfg.read_text())
            assert settings['ConnectionWorkerPoolSize'] == 16
            assert settings['DNSResolverPreferredAlternateServers'] == ['1.1.1.1', '9.9.9.9']
            assert settings['EgressRegion'] == 'DE'
            assert '127.0.0.1:1' in settings['UpstreamProxyURL']
            if transport == 'auto':
                assert settings['FrontedMeekCDNScanSpec']['IPCandidates'] == ['192.0.2.1']
                assert all('CDN' in p and 'QUIC' not in p for p in settings['LimitTunnelProtocols'])
            else:
                expected = 'TLS-OSSH' if transport == 'tls' else 'SSH'
                assert expected in settings['LimitTunnelProtocols']
            print(version, mode, tor, transport, 'startup OK')
        finally:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
                proc.wait(timeout=2)
            except ProcessLookupError:
                pass
            except subprocess.TimeoutExpired:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()


if __name__ == '__main__':
    assert len(sys.argv) == 3, 'pass extracted 2.4.0 and 2.5.0 directories'
    with tempfile.TemporaryDirectory() as temp:
        for idx in (2, 1, 2):
            release = Path(sys.argv[idx]).resolve()
            version = '2.4.0' if idx == 1 else '2.5.0'
            assert subprocess.check_output([release / 'aether', '--version'], text=True).strip() == 'aether ' + version
            for case in [('only', 'off', 'tls'), ('only', 'off', 'auto'), ('reverse', 'tunnel', 'ssh'), ('off', 'only', 'auto')]:
                check(release, version, temp, *case)
