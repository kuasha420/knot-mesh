#!/usr/bin/env python3
"""
Hermetic unit tests for Knot Mesh Hub TLS security engine (core/hub/tls.py).

Verifies:
- Self-signed CA:TRUE certificate generation with keyCertSign and SAN entries
- Certificate fingerprint extraction (full 64-hex and 16-hex short forms)
- resolve_hub_cert_path() precedence (KNOT_HUB_CERT -> ~/.config/knot/tls/hub.crt -> /etc/knot/tls/hub.crt)
- build_hub_ssl_context() pinning, VERIFY_X509_STRICT compatibility, KNOT_INSECURE_TLS opt-out,
  and explicit stderr notices on fallback
- Real loopback HTTPS handshake pinned against a generated hub.crt
"""

import http.server
import os
import ssl
import subprocess
import sys
import tempfile
import threading
import urllib.request
from unittest.mock import patch

REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)

from core.hub import tls as hub_tls


def test_generate_self_signed_cert_ca_true_and_fingerprint():
    """Generated certs must carry critical CA:TRUE, keyCertSign, SAN, and valid SHA-256 fingerprints."""
    with tempfile.TemporaryDirectory() as td:
        cert_path = os.path.join(td, "hub.crt")
        key_path = os.path.join(td, "hub.key")

        ok = hub_tls.generate_self_signed_cert(
            cert_path,
            key_path,
            san_ips=["127.0.0.1"],
            san_dns=["localhost"],
            days=30,
        )
        assert ok is True
        assert os.path.isfile(cert_path)
        assert os.path.isfile(key_path)
        assert (os.stat(key_path).st_mode & 0o777) == 0o600
        assert (os.stat(cert_path).st_mode & 0o777) == 0o644

        x509_out = subprocess.check_output(
            ["openssl", "x509", "-in", cert_path, "-noout", "-text"],
            text=True,
        )
        assert "CA:TRUE" in x509_out
        assert "Certificate Sign" in x509_out
        assert "TLS Web Server Authentication" in x509_out
        assert "IP Address:127.0.0.1" in x509_out
        assert "DNS:localhost" in x509_out

        fp_full = hub_tls.get_cert_fingerprint(cert_path, short=False)
        fp_short = hub_tls.get_cert_fingerprint(cert_path, short=True)
        assert len(fp_full) == 64
        assert fp_full.startswith(fp_short)
        assert len(fp_short) == 16


def test_resolve_hub_cert_path_precedence(monkeypatch):
    """resolve_hub_cert_path() must prefer KNOT_HUB_CERT, then ~/.config/knot/tls/hub.crt, else None."""
    with tempfile.TemporaryDirectory() as td:
        home_dir = os.path.join(td, "home")
        home_tls_dir = os.path.join(home_dir, ".config", "knot", "tls")
        os.makedirs(home_tls_dir, exist_ok=True)
        home_cert = os.path.join(home_tls_dir, "hub.crt")
        with open(home_cert, "w", encoding="utf-8") as f:
            f.write("dummy-home-cert\n")

        env_cert = os.path.join(td, "custom.crt")
        with open(env_cert, "w", encoding="utf-8") as f:
            f.write("dummy-env-cert\n")

        monkeypatch.setenv("HOME", home_dir)
        monkeypatch.setenv("KNOT_HUB_CERT", env_cert)
        assert hub_tls.resolve_hub_cert_path() == env_cert

        # Without KNOT_HUB_CERT, falls back to ~/.config/knot/tls/hub.crt
        monkeypatch.delenv("KNOT_HUB_CERT", raising=False)
        assert hub_tls.resolve_hub_cert_path() == home_cert

        # When neither home cert nor /etc cert exists, returns None
        os.remove(home_cert)
        orig_isfile = os.path.isfile

        def no_etc_isfile(path):
            if str(path) == "/etc/knot/tls/hub.crt":
                return False
            return orig_isfile(path)

        with patch("core.hub.tls.os.path.isfile", side_effect=no_etc_isfile):
            assert hub_tls.resolve_hub_cert_path() is None


def test_build_hub_ssl_context_pinned_and_verified_handshake(monkeypatch, capsys):
    """build_hub_ssl_context() verifies a live loopback HTTPS server using the generated CA:TRUE cert."""
    with tempfile.TemporaryDirectory() as td:
        info = hub_tls.ensure_hub_tls(custom_dir=td)
        cert_path = info["cert_path"]
        key_path = info["key_path"]

        monkeypatch.delenv("KNOT_INSECURE_TLS", raising=False)
        monkeypatch.delenv("KNOT_SKIP_TLS_VERIFY", raising=False)
        monkeypatch.setenv("KNOT_HUB_CERT", cert_path)

        ctx = hub_tls.build_hub_ssl_context("https://127.0.0.1:4242")
        assert ctx.verify_mode == ssl.CERT_REQUIRED
        assert ctx.check_hostname is True
        if hasattr(ssl, "VERIFY_X509_STRICT"):
            assert (ctx.verify_flags & ssl.VERIFY_X509_STRICT) == 0

        captured = capsys.readouterr()
        assert captured.err == ""

        # Spin up a tiny TLS server on 127.0.0.1:0 using the generated cert & verify a real request
        class HealthHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(b'{"ok": true}')

            def log_message(self, format, *args):
                return None

        server_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server_ctx.load_cert_chain(certfile=cert_path, keyfile=key_path)

        httpd = http.server.HTTPServer(("127.0.0.1", 0), HealthHandler)
        httpd.socket = server_ctx.wrap_socket(httpd.socket, server_side=True)
        port = httpd.server_address[1]
        thread = threading.Thread(target=httpd.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True)
        thread.start()
        try:
            with urllib.request.urlopen(
                f"https://127.0.0.1:{port}/health",
                context=ctx,
                timeout=3,
            ) as resp:
                assert resp.status == 200
                assert resp.read() == b'{"ok": true}'
        finally:
            httpd.shutdown()
            httpd.server_close()
            thread.join(timeout=2)


def test_build_hub_ssl_context_insecure_opt_out_and_missing_cert_notice(monkeypatch, capsys):
    """KNOT_INSECURE_TLS=1 and missing cert fallback must both emit explicit stderr diagnostic notices."""
    with tempfile.TemporaryDirectory() as td:
        monkeypatch.setenv("HOME", td)
        monkeypatch.delenv("KNOT_HUB_CERT", raising=False)
        monkeypatch.setenv("KNOT_INSECURE_TLS", "1")

        ctx_insec = hub_tls.build_hub_ssl_context("https://127.0.0.1:4242")
        assert ctx_insec.verify_mode == ssl.CERT_NONE
        assert ctx_insec.check_hostname is False
        err_insec = capsys.readouterr().err
        assert "KNOT_INSECURE_TLS" in err_insec

        monkeypatch.delenv("KNOT_INSECURE_TLS", raising=False)
        monkeypatch.delenv("KNOT_SKIP_TLS_VERIFY", raising=False)
        with patch("core.hub.tls.resolve_hub_cert_path", return_value=None):
            ctx_missing = hub_tls.build_hub_ssl_context("https://127.0.0.1:4242")
            assert ctx_missing.verify_mode == ssl.CERT_NONE
            assert ctx_missing.check_hostname is False
            err_missing = capsys.readouterr().err
            assert "Hub CA certificate not found" in err_missing
