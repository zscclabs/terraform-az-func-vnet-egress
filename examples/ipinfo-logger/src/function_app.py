"""Timer-triggered function: call ipinfo.io and log the egress identity and whether TLS was inspected.

No HTTP trigger, so the app exposes no callable endpoint. Standard library
only apart from azure.functions, which the Python worker provides.
"""

import http.client
import json
import logging
import os
import ssl
from urllib.parse import urlsplit

import azure.functions as func

import tls_inspection
import trust_store

# Trust extra CAs packaged under certs/ (e.g. the TLS inspection root) before any HTTPS call.
CERTS_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "certs")
if os.path.isdir(CERTS_DIR):
    trust_store.install(extra_dir=CERTS_DIR)

TARGET_URL = os.environ.get("TARGET_URL", "https://ipinfo.io/json")
TIMEOUT_SECONDS = 5

# Built once per cold start, after trust_store.install() has set SSL_CERT_FILE.
SSL_CONTEXT = ssl.create_default_context()
INSPECTION_CAS = tls_inspection.load_inspection_cas(CERTS_DIR) if os.path.isdir(CERTS_DIR) else {}
CA_NAMES = tls_inspection.ca_names(SSL_CONTEXT)

app = func.FunctionApp()


def fetch(url, context, inspection_cas, names):
    """GET a JSON URL over HTTPS. Returns (body, tls) where tls describes the connection's chain."""
    parts = urlsplit(url)
    if parts.scheme != "https":
        raise ValueError(f"TARGET_URL must be https: {url}")
    path = (parts.path or "/") + (f"?{parts.query}" if parts.query else "")

    conn = http.client.HTTPSConnection(parts.hostname, parts.port or 443, timeout=TIMEOUT_SECONDS, context=context)
    try:
        conn.connect()
        try:
            tls = tls_inspection.inspect(conn.sock, inspection_cas, names)
        except Exception as exc:  # detection must never break the call itself
            logging.warning(json.dumps({"msg": "tls inspection check failed", "error": repr(exc)}))
            tls = {"ssl_inspection": None, "tls": None}

        conn.request("GET", path, headers={"Accept": "application/json", "User-Agent": "ipinfo-logger-function"})
        response = conn.getresponse()
        data = response.read()
        if response.status >= 400:
            raise RuntimeError(f"HTTP {response.status} {response.reason}")
        return json.loads(data.decode("utf-8")), tls
    finally:
        conn.close()


@app.timer_trigger(schedule="%TIMER_SCHEDULE%", arg_name="timer", run_on_startup=False, use_monitor=True)
def ipinfo_logger(timer: func.TimerRequest) -> None:
    try:
        body, tls = fetch(TARGET_URL, SSL_CONTEXT, INSPECTION_CAS, CA_NAMES)
    except Exception as exc:
        logging.error(json.dumps({"msg": "ipinfo call failed", "url": TARGET_URL, "error": repr(exc)}))
        raise

    summary = {k: body.get(k) for k in ("ip", "city", "region", "country", "org")}
    logging.info(json.dumps({"msg": "ipinfo", **summary, **tls, "past_due": timer.past_due, "raw": body}))
