"""Unit tests for src/tls_inspection.py and function_app.fetch(). Run from examples/ipinfo-logger:

    python3 -m unittest discover -s tests -v

Offline: a local HTTPS server on 127.0.0.1 presents a leaf + intermediate signed by a
throwaway root CA that the openssl CLI generates at test time (no keys in the repo).
Needs Python 3.10+ and openssl on PATH. azure.functions is stubbed, so the Functions
worker is not needed.
"""

import _ssl
import json
import os
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import types
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "src"))

import tls_inspection  # noqa: E402


def stub_azure_functions():
    """Minimal azure.functions so function_app imports outside the Functions worker."""
    if "azure.functions" in sys.modules:
        return
    funcs = types.ModuleType("azure.functions")

    class FunctionApp:
        def timer_trigger(self, **kwargs):
            return lambda f: f

    funcs.FunctionApp = FunctionApp
    funcs.TimerRequest = object
    azure = sys.modules.setdefault("azure", types.ModuleType("azure"))
    azure.functions = funcs
    sys.modules["azure.functions"] = funcs

ZSCALER_CRT = os.path.join(HERE, "..", "certs", "zscaler-root-ca.crt")
ZSCALER_SHA256 = "b5ca18b668d1d85b51e964ee06407b0d88e48df6daabd59e93f5b74c29229997"

OPENSSL_CNF = """
[req]
distinguished_name = dn
[dn]
[v3_ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
[v3_int]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
[v3_leaf]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = DNS:localhost,IP:127.0.0.1
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
"""

BODY = {"ip": "198.51.100.7", "org": "AS64500 TEST"}


def make_pki(d):
    """Write root.pem, server-chain.pem (leaf + intermediate) and leaf.key into d."""
    def run(*args):
        subprocess.run(["openssl", *args], cwd=d, check=True, capture_output=True)

    with open(os.path.join(d, "openssl.cnf"), "w") as f:
        f.write(OPENSSL_CNF)
    key = ["-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes"]
    run("req", "-x509", "-new", *key, "-keyout", "root.key", "-out", "root.pem", "-days", "3650",
        "-subj", "/O=Test/CN=Test Inspection Root CA", "-config", "openssl.cnf", "-extensions", "v3_ca")
    for name, cn, issuer, ext, serial in (
        ("int", "Test Inspection Intermediate CA", "root", "v3_int", "2"),
        ("leaf", "localhost", "int", "v3_leaf", "3"),
    ):
        run("req", "-new", *key, "-keyout", f"{name}.key", "-out", f"{name}.csr",
            "-subj", f"/O=Test/CN={cn}", "-config", "openssl.cnf")
        run("x509", "-req", "-in", f"{name}.csr", "-CA", f"{issuer}.pem", "-CAkey", f"{issuer}.key",
            "-set_serial", serial, "-days", "3650", "-out", f"{name}.pem",
            "-extfile", "openssl.cnf", "-extensions", ext)
    with open(os.path.join(d, "server-chain.pem"), "w") as out:
        for name in ("leaf", "int"):
            with open(os.path.join(d, f"{name}.pem")) as f:
                out.write(f.read())


def zscaler_pem():
    with open(ZSCALER_CRT, encoding="utf-8") as f:
        return tls_inspection.PEM_RE.search(f.read()).group(0) + "\n"


class JsonHandler(BaseHTTPRequestHandler):
    def do_GET(self):
        data = json.dumps(BODY).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


class QuietServer(ThreadingHTTPServer):
    def handle_error(self, request, client_address):
        pass  # inspect-only tests close the connection without sending a request


@unittest.skipUnless(sys.version_info >= (3, 10), "needs Python 3.10+")
@unittest.skipUnless(shutil.which("openssl"), "needs the openssl CLI")
class TlsInspectionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp()
        make_pki(cls.tmp)
        cls.root = os.path.join(cls.tmp, "root.pem")

        # Directory that marks the test root as an inspection CA.
        cls.test_ca_dir = os.path.join(cls.tmp, "test-cas")
        os.makedirs(cls.test_ca_dir)
        shutil.copy(cls.root, os.path.join(cls.test_ca_dir, "test-root-ca.pem"))

        # Directory with only the real Zscaler root: the test server is then "not inspected".
        cls.zscaler_dir = os.path.join(cls.tmp, "zscaler-cas")
        os.makedirs(cls.zscaler_dir)
        with open(os.path.join(cls.zscaler_dir, "zscaler-root-ca.pem"), "w", encoding="utf-8") as f:
            f.write(zscaler_pem())

        server_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server_ctx.load_cert_chain(os.path.join(cls.tmp, "server-chain.pem"), os.path.join(cls.tmp, "leaf.key"))
        cls.server = QuietServer(("127.0.0.1", 0), JsonHandler)
        cls.server.socket = server_ctx.wrap_socket(cls.server.socket, server_side=True)
        cls.port = cls.server.server_address[1]
        threading.Thread(target=cls.server.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def client_context(self):
        # Same defaults as the Lambda (incl. VERIFY_X509_STRICT), trusting the test root.
        return ssl.create_default_context(cafile=self.root)

    def inspect(self, inspection_cas):
        ctx = self.client_context()
        with ctx.wrap_socket(socket.create_connection(("127.0.0.1", self.port)),
                             server_hostname="localhost") as sock:
            return tls_inspection.inspect(sock, inspection_cas)

    def test_detects_inspection_ca(self):
        result = self.inspect(tls_inspection.load_inspection_cas(self.test_ca_dir))
        self.assertIs(result["ssl_inspection"], True)
        tls = result["tls"]
        self.assertEqual(tls["inspected_by"], "test-root-ca")
        self.assertEqual(tls["leaf_issuer"], "Test Inspection Intermediate CA")
        self.assertEqual(tls["root"], "Test Inspection Root CA")
        self.assertEqual(tls["chain_length"], 3)
        self.assertRegex(tls["root_sha256"], r"^[0-9a-f]{64}$")
        self.assertTrue(tls["version"].startswith("TLS"))

    def test_private_chain_matches_public(self):
        ctx = self.client_context()
        with ctx.wrap_socket(socket.create_connection(("127.0.0.1", self.port)), server_hostname="localhost") as sock:
            private = [c.public_bytes(_ssl.ENCODING_DER) for c in sock._sslobj.get_verified_chain()]
            self.assertEqual(len(private), 3)
            self.assertEqual(tls_inspection.verified_chain_der(sock), private)
            if hasattr(sock, "get_verified_chain"):  # 3.13+: the public API returns the same chain
                self.assertEqual(sock.get_verified_chain(), private)

    def test_other_root_is_not_inspection(self):
        result = self.inspect(tls_inspection.load_inspection_cas(self.zscaler_dir))
        self.assertIs(result["ssl_inspection"], False)
        self.assertIsNone(result["tls"]["inspected_by"])
        self.assertEqual(result["tls"]["root"], "Test Inspection Root CA")

    def test_no_inspection_cas(self):
        result = self.inspect({})
        self.assertIs(result["ssl_inspection"], False)

    def test_function_fetch(self):
        stub_azure_functions()
        import function_app  # noqa: E402

        ctx = self.client_context()
        body, tls = function_app.fetch(f"https://localhost:{self.port}/json", ctx,
                                  tls_inspection.load_inspection_cas(self.test_ca_dir),
                                  tls_inspection.ca_names(ctx))
        self.assertEqual(body, BODY)
        self.assertIs(tls["ssl_inspection"], True)
        self.assertEqual(tls["tls"]["inspected_by"], "test-root-ca")

    def test_function_rejects_http(self):
        stub_azure_functions()
        import function_app  # noqa: E402

        with self.assertRaises(ValueError):
            function_app.fetch("http://localhost/json", self.client_context(), {}, {})


class LoadInspectionCasTest(unittest.TestCase):
    def setUp(self):
        self.saved = os.environ.pop("EXTRA_CA_CERTS_DIR", None)

    def tearDown(self):
        if self.saved is not None:
            os.environ["EXTRA_CA_CERTS_DIR"] = self.saved

    def test_empty_without_dir(self):
        self.assertEqual(tls_inspection.load_inspection_cas(), {})

    def test_zscaler_fingerprint_and_name(self):
        d = tempfile.mkdtemp()
        try:
            with open(os.path.join(d, "zscaler-root-ca.pem"), "w", encoding="utf-8") as f:
                f.write(zscaler_pem())
            with open(os.path.join(d, "ignored.txt"), "w", encoding="utf-8") as f:
                f.write(zscaler_pem())
            os.environ["EXTRA_CA_CERTS_DIR"] = d
            self.assertEqual(tls_inspection.load_inspection_cas(), {ZSCALER_SHA256: "zscaler-root-ca"})
        finally:
            shutil.rmtree(d, ignore_errors=True)


if __name__ == "__main__":
    unittest.main()
