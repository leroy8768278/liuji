#!/usr/bin/env python3
"""Mac and paired-phone TLS on loopback. All signing and trust are confined to the fixture."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import http.client
import http.server
import os
from pathlib import Path
import plistlib
import select
import socket
import ssl
import subprocess
import tempfile
import threading
import time
from urllib.parse import urlsplit

PROJECT = Path(__file__).resolve().parents[1]


def openssl(*args):
    subprocess.run(["/usr/bin/openssl", *args], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def make_certificates():
    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.crt",
            "-days", "2", "-subj", "/CN=Liuji Disposable Test CA")
    Path("ext").write_text("subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n")
    for name in ["leaf", "other"]:
        openssl("req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", f"{name}.key",
                "-out", f"{name}.csr", "-subj", "/CN=localhost")
        openssl("x509", "-req", "-in", f"{name}.csr", "-CA", "ca.crt", "-CAkey", "ca.key", "-CAcreateserial",
                "-out", f"{name}.crt", "-days", "1", "-extfile", "ext")
        openssl("pkcs12", "-export", "-inkey", f"{name}.key", "-in", f"{name}.crt", "-certfile", "ca.crt",
                "-out", f"{name}.p12", "-passout", "pass:fixture")
    openssl("x509", "-in", "ca.crt", "-outform", "der", "-out", "ca.der")


def build_probe():
    files = []
    for source in sorted((PROJECT / "Sources/PacketScope").glob("*.swift")):
        if source.name == "PacketScopeApp.swift":
            text = source.read_text().replace("@main\n", "", 1)
        elif source.name == "MobileProxySettings.swift":
            # Validate a synthetic private subnet normally, then bind the test
            # listener and its single permitted peer to loopback on this Mac.
            text = source.read_text()
            for old, new in [
                ("listenAddress = interface.address", 'listenAddress = "127.0.0.1"'),
                ("self.clientAddress = client.address.description", 'self.clientAddress = "127.0.0.1"'),
                ("let client = try interface.validatedClient(clientAddress, restrictedTo: restrictedTo)",
                 "_ = try interface.validatedClient(clientAddress, restrictedTo: restrictedTo)"),
            ]:
                assert text.count(old) == 1, old
                text = text.replace(old, new)
        elif source.name == "ProxyEngine.swift":
            # Darwin has a single 127.0.0.1 address. In this isolated build only,
            # simulate independent private peers by the source port's last digit.
            text = source.read_text()
            for old, new in [
                ("MobileProxyConfiguration.availableInterfaces().contains(interface)", 'interface.name == "fixture"'),
                ("let address = IPv4Address(interface.address)", 'let address = IPv4Address("127.0.0.1")'),
                (".hostPort(.ipv4(actualPeer), _)", ".hostPort(.ipv4(actualPeer), fixturePort)"),
                ('let ip = actualPeer.rawValue.map { String($0) }.joined(separator: ".")',
                 'let ip = "192.168.55." + String(20 + fixturePort.rawValue % 10)'),
            ]:
                assert text.count(old) == 1, old
                text = text.replace(old, new)
        elif source.name == "OwnedHTTPSSettings.swift":
            # Avoid editing the Mac trust store. Only this one invocation of SecTrust
            # receives the throw-away CA; the original hostname and leaf checks still run.
            marker = "let trust = sec_trust_copy_ref(securityTrust).takeRetainedValue()"
            code = source.read_text()
            assert code.count(marker) == 1
            text = code.replace(marker, marker + """
            if CommandLine.arguments.contains("--test-anchor") {
                let der = try! Data(contentsOf: URL(fileURLWithPath: "ca.der"))
                let anchor = SecCertificateCreateWithData(nil, der as CFData)!
                precondition(SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess)
                precondition(SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess)
            }
            """)
        else:
            text = source.read_text()
        Path(source.name).write_text(text)
        files.append(source.name)
    env = os.environ.copy()
    xcode = Path("/Applications/Xcode.app/Contents/Developer")
    if xcode.is_dir():
        env.setdefault("DEVELOPER_DIR", str(xcode))
    # Apple's python3 launcher can inject a Command Line Tools SDKROOT.
    # Select the matching macOS SDK and SwiftUI plugins from the same toolchain.
    subprocess.run(["xcrun", "--sdk", "macosx", "swiftc", "-parse-as-library", *files,
                    str(PROJECT / "Tests/Fixtures/OwnedHTTPSProbe.swift"),
                    "-o", "fixture"], check=True, env=env)


class Origin(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.received.append((self.path, self.headers.get("X-Debug-Phase")))
        self.send_response(200)
        self.send_header("Content-Length", "12")
        self.end_headers()
        self.wfile.write(b"owned-origin")

    def do_POST(self):
        data = self.rfile.read(int(self.headers["Content-Length"]))
        result = data.replace(b'"in"', b'"out"')
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(result)))
        self.end_headers()
        self.wfile.write(result)

    def log_message(self, *_):
        pass


def read_headers(sock):
    header = b""
    while b"\r\n\r\n" not in header:
        chunk = sock.recv(1024)
        if not chunk:
            break
        header += chunk
    return header


def check(origin, case):
    port = origin.server_port
    domain = "wrong.invalid" if case == "wrong SAN" else "localhost"
    p12 = "other.p12" if case == "different leaf" else "leaf.p12"
    args = ["./fixture", str(port), domain, p12]
    if case != "untrusted":
        args.append("--test-anchor")
    with subprocess.Popen(args, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as app:
        try:
            assert select.select([app.stdout], [], [], 10)[0], "fixture failed to start"
            first = app.stdout.readline().strip()
            if case == "wrong SAN":
                assert first.startswith("CONFIG_ERROR ") and app.wait(timeout=5) == 2
                return
            assert first.startswith("PORT "), first
            initial = len(origin.received)
            authority = f"localhost:{port}"
            with socket.create_connection(("127.0.0.1", int(first.split()[1])), timeout=6) as plain:
                plain.sendall(f"CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n".encode())
                status = read_headers(plain).splitlines()[0]
                if case in ["different leaf", "untrusted"]:
                    assert b" 502 " in status and len(origin.received) == initial
                    return
                assert b" 200 " in status, status
                client = ssl.create_default_context(cafile="ca.crt")
                client.set_alpn_protocols(["http/1.1"])
                with client.wrap_socket(plain, server_hostname=domain) as tls:
                    host = "other.invalid" if case == "wrong Host" else authority
                    target = "https://other.invalid/escape" if case == "absolute URI" else "/owned-check"
                    tls.sendall(f"GET {target} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode())
                    response = tls.makefile("rb").read()
            if case in ["wrong Host", "absolute URI"]:
                assert b" 400 " in response.splitlines()[0] and len(origin.received) == initial
            else:
                assert b" 200 " in response.splitlines()[0] and response.endswith(b"owned-origin")
                assert b"X-Debug-Phase: response" in response and origin.received[initial:] == [("/owned-check", "request")]
                expected = f"FINISHED GET https://localhost:{port}/owned-check 200 owned-origin"
                output = b""
                deadline = time.monotonic() + 5
                while expected.encode() not in output:
                    timeout = max(0, deadline - time.monotonic())
                    assert select.select([app.stdout], [], [], timeout)[0], output
                    chunk = os.read(app.stdout.fileno(), 8192)
                    assert chunk, output
                    output += chunk
        finally:
            if app.poll() is None:
                app.terminate()


def fixture_reply(app, expected, command=None):
    if command:
        app.stdin.write(command + "\n")
        app.stdin.flush()
    assert select.select([app.stdout], [], [], 10)[0], "No reply from mobile fixture"
    parts = app.stdout.readline().split()
    assert parts and parts[0] == expected, "Unexpected fixture response"
    return parts[1:]


def download(url, *, proxied=False, expected=200):
    parts = urlsplit(url)
    assert parts.hostname == "127.0.0.1" and parts.scheme == "http"
    connection = http.client.HTTPConnection(parts.hostname, parts.port, timeout=6)
    try:
        connection.request("GET", url if proxied else parts.path)
        response = connection.getresponse()
        assert response.status == expected, response.status
        assert response.getheader("Cache-Control") == "no-store"
        return response.read()
    finally:
        connection.close()


def read_service_certificate(port, origin, trusted_root, authorization=None):
    authority = f"localhost:{origin.server_port}"
    headers = f"CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n"
    if authorization:
        headers += f"Proxy-Authorization: Basic {authorization}\r\n"
    with socket.create_connection(("127.0.0.1", int(port)), timeout=6) as plain:
        plain.sendall((headers + "\r\n").encode())
        status = read_headers(plain).splitlines()[0]
        if trusted_root is None:
            assert b" 407 " in status, status
            return
        assert b" 200 " in status, status
        client = ssl.create_default_context(cadata=trusted_root)
        client.set_alpn_protocols(["http/1.1"])
        with client.wrap_socket(plain, server_hostname="localhost") as tls:
            certificate = tls.getpeercert(binary_form=True)
            tls.sendall(f"GET /paired HTTP/1.1\r\nHost: {authority}\r\nConnection: close\r\n\r\n".encode())
            response = tls.makefile("rb").read()
            assert b" 200 " in response.splitlines()[0] and response.endswith(b"owned-origin")
            return certificate


def public_key(der):
    return subprocess.check_output(["/usr/bin/openssl", "x509", "-inform", "DER", "-pubkey", "-noout"], input=der)


def check_mobile(origin):
    args = ["./fixture", str(origin.server_port), "localhost", "leaf.p12", "--test-anchor", "--test-mobile"]
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as app:
        try:
            mac, phone, authorization, fingerprint = fixture_reply(app, "MOBILE")
            ios, android = fixture_reply(app, "LINKS", "download")
            root = download(android, proxied=True)
            assert hashlib.sha256(root).hexdigest() == fingerprint.replace(":", "").lower()
            profile = plistlib.loads(download(ios))
            payload, = profile["PayloadContent"]
            assert payload["PayloadType"] == "com.apple.security.root" and payload["PayloadContent"] == root
            read_service_certificate(phone, origin, None)
            print("PASS paired downloads, matching public root and proxy authentication", flush=True)

            _, refreshed = fixture_reply(app, "LINKS", "download")
            assert not download(ios, expected=404)
            assert download(refreshed) == root
            fixture_reply(app, "REVOKED", "revoke")
            assert not download(refreshed, proxied=True, expected=404)
            print("PASS refreshed and revoked download links", flush=True)

            original_root = Path("ca.der").read_bytes()
            original_leaf = ssl.PEM_cert_to_DER_cert(Path("leaf.crt").read_text())
            assert read_service_certificate(phone, origin, original_root, authorization) == original_leaf
            fixture_reply(app, "UPDATED", "enable")
            mobile_leaf = read_service_certificate(phone, origin, root, authorization)
            assert mobile_leaf != original_leaf and public_key(mobile_leaf) == public_key(original_leaf)
            assert read_service_certificate(mac, origin, original_root) == original_leaf
            print("PASS paired TLS uses the downloaded CA and original service key, Mac retains original chain", flush=True)

            count = len(origin.received)
            try:
                read_service_certificate(phone, origin, original_root, authorization)
            except ssl.SSLCertVerificationError:
                assert len(origin.received) == count
            else:
                raise AssertionError("Unexpected trust of phone certificate under origin CA")
            fixture_reply(app, "UPDATED", "disable")
            assert read_service_certificate(phone, origin, original_root, authorization) == original_leaf
            print("PASS incorrect phone trust rejected and mobile CA disabled", flush=True)
        finally:
            if app.poll() is None:
                app.terminate()


def lab_socket(port, device):
    # Reserve a source port indicating the fixture device (see build_probe).
    for candidate in range(21000 + device, 49000, 10):
        sock = socket.socket()
        sock.settimeout(6)
        try:
            sock.bind(("127.0.0.1", candidate))
        except OSError:
            sock.close()
            continue
        sock.connect(("127.0.0.1", port))
        return sock
    raise AssertionError("No free source ports for simulated device")


def check_lab(origin):
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    args = ["./fixture", str(origin.server_port), "localhost", str(port), "--test-anchor", "--lab"]
    # No origin p12 is supplied to the group fixture.
    with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as app:
        try:
            actual, fingerprint = fixture_reply(app, "LAB")
            assert int(actual) == port

            def local_file(index, target):
                with lab_socket(port, index) as sock:
                    sock.sendall(f"GET /ca{target} HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n\r\n".encode())
                    response = http.client.HTTPResponse(sock)
                    response.begin()
                    assert response.status == 200
                    return response.read()

            def denied(index):
                try:
                    local_file(index, "")
                except (ConnectionResetError, http.client.RemoteDisconnected, BrokenPipeError):
                    return
                raise AssertionError("Unapproved device reached portal")

            denied(8)
            assert b"/ca/android" in local_file(1, "")
            root = local_file(1, "/android")
            assert hashlib.sha256(root).hexdigest() == fingerprint.replace(":", "").lower()
            assert plistlib.loads(local_file(0, "/ios"))["PayloadContent"][0]["PayloadContent"] == root
            assert ssl.PEM_cert_to_DER_cert(local_file(2, "/harmony").decode()) == root
            print("PASS fixed port, admission and three public CA formats", flush=True)

            def post(index, anchor=root):
                authority = f"localhost:{origin.server_port}"
                with lab_socket(port, index) as plain:
                    plain.sendall(f"CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n".encode())
                    assert b" 200 " in read_headers(plain).splitlines()[0]
                    context = ssl.create_default_context(cadata=anchor)
                    context.set_alpn_protocols(["http/1.1"])
                    with context.wrap_socket(plain, server_hostname="localhost") as tls:
                        body = ('{"in":%d}' % index).encode()
                        head = (f"POST /group HTTP/1.1\r\nHost: {authority}\r\n"
                                f"Content-Type: application/json\r\nContent-Length: {len(body)}\r\n"
                                "Connection: close\r\n\r\n")
                        tls.sendall(head.encode() + body)
                        response = http.client.HTTPResponse(tls)
                        response.begin()
                        assert response.status == 200 and response.read() == body.replace(b'"in"', b'"out"')

            with ThreadPoolExecutor(max_workers=3) as pool:
                list(pool.map(post, range(3)))
            def read_rows(count):
                result = set()
                for _ in range(count):
                    row = app.stdout.readline().strip()
                    assert row.startswith("BODY "), row
                    result.add(row)
                return result
            expected = ['BODY %s 200 {"in":%d} {"out":%d}' % (label, n, n)
                        for n, label in enumerate(("ios", "android", "harmony"))]
            assert read_rows(3) == set(expected)
            print("PASS three concurrent HTTPS POST bodies and responses attributed correctly without a server key", flush=True)
            fixture_reply(app, "UPDATED", "remove")
            denied(0)
            post(1)
            assert read_rows(1) == {expected[1]}
            fixture_reply(app, "UPDATED", "disable")
            post(2, Path("ca.der").read_bytes())
            print("PASS selective revocation, remaining client and TLS passthrough", flush=True)
        finally:
            if app.poll() is None:
                app.terminate()


def run():
    make_certificates()
    build_probe()
    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Origin) as server:
        server.received = []
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain("leaf.crt", "leaf.key")
        ctx.set_alpn_protocols(["http/1.1"])
        server.socket = ctx.wrap_socket(server.socket, server_side=True)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            for case in ["wrong SAN", "untrusted", "different leaf", "verified HTTPS", "wrong Host", "absolute URI"]:
                check(server, case)
                print("PASS", case, flush=True)
            check_mobile(server)
            check_lab(server)
        finally:
            server.shutdown()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="liuji-tls-") as directory:
        previous = os.getcwd()
        os.chdir(directory)
        try:
            run()
        finally:
            os.chdir(previous)
