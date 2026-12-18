"""本机多端联调示例。仅用模拟数据，不接收手机连接，不更改系统信任或代理。"""
import datetime
import http.client
import json
import os
import ssl
import tempfile
import threading
import uuid
from concurrent.futures import ThreadPoolExecutor
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.x509.oid import NameOID


def local_tls(folder):
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")])
    now = datetime.datetime.now(datetime.timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - datetime.timedelta(minutes=1))
            .not_valid_after(now + datetime.timedelta(minutes=10))
            .add_extension(x509.SubjectAlternativeName([x509.DNSName("localhost")]), False)
            .sign(key, hashes.SHA256()))
    pem = cert.public_bytes(serialization.Encoding.PEM)
    path = Path(folder) / "local.pem"
    path.write_bytes(pem + key.private_bytes(serialization.Encoding.PEM,
                     serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(path)
    client = ssl.create_default_context(cadata=pem.decode("ascii"))
    path.unlink()
    return server, client


def demo(server_tls, client_tls):
    devices = ("ios-01", "android-01", "harmony-01")
    surfaces = ("app", "mini", "h5")
    run = uuid.uuid4().hex
    slots = {device: uuid.uuid4().hex for device in devices}
    sessions = {slot: device for device, slot in slots.items()}
    fixtures = {uuid.uuid4().hex: (device, surface) for device in devices for surface in surfaces}
    # 仅模拟测试业务服务自身正常的加解密过程。代理和查看器不需要这把临时密钥。
    cipher = AESGCM(AESGCM.generate_key(bit_length=128))
    events = {}
    lock = threading.Lock()

    def seal(body, rid):
        nonce = os.urandom(12)
        return nonce + cipher.encrypt(nonce, json.dumps(body).encode(), rid.encode())

    def unseal(blob, rid):
        return json.loads(cipher.decrypt(blob[:12], blob[12:], rid.encode()))

    class TestService(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            rid = self.headers.get("X-Request-ID")
            device = sessions.get(self.headers.get("X-Demo-Session"))
            surface = self.headers.get("X-QA-Surface")
            if (self.path != "/qa/items" or self.headers.get("X-QA-Run") != run
                    or not device or surface not in surfaces or not rid):
                self.send_error(403)
                return
            size = int(self.headers.get("Content-Length", "0"))
            if not 28 <= size <= 4096:
                self.send_error(400)
                return
            body = unseal(self.rfile.read(size), rid)
            page = body["page"]
            if type(page) is not int or not 1 <= page <= 9:
                self.send_error(400)
                return
            result = {"count": page * 2, "private": "OMIT_RESPONSE"}
            # 真实系统在这里用已认证的测试会话查设备，按接口挑选允许显示的字段。
            event = dict(run=run, device=device, surface=surface, requestId=rid,
                         route="POST /qa/items", request={"page": page},
                         response={"count": result["count"]}, status=200)
            with lock:
                if rid in events:
                    self.send_error(409)
                    return
                events[rid] = event
            payload = seal(result, rid)
            self.send_response(200)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

    with ThreadingHTTPServer(("127.0.0.1", 0), TestService) as server:
        server.socket = server_tls.wrap_socket(server.socket, server_side=True)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        # 每台模拟设备一个客户端，同时发起各场景请求。
        gate = threading.Barrier(len(devices), timeout=8)

        def send(rid, page, batch, slot, surface, expected=200):
            payload = seal({"page": page, "private": "OMIT_REQUEST"}, rid)
            client = http.client.HTTPSConnection("localhost", server.server_port,
                                                  context=client_tls, timeout=8)
            try:
                client.request("POST", "/qa/items", payload, {
                    "X-Demo-Session": slot, "X-QA-Surface": surface,
                    "X-QA-Run": batch, "X-Request-ID": rid, "Cookie": "fake=OMIT_COOKIE"})
                response = client.getresponse()
                data = response.read()
                assert response.status == expected
                if expected == 200:
                    assert unseal(data, rid)["count"] == page * 2
            finally:
                client.close()

        def simulate(device):
            for page, (rid, (owner, surface)) in enumerate(fixtures.items(), start=1):
                if owner == device:
                    gate.wait()
                    send(rid, page, run, slots[device], surface)

        try:
            with ThreadPoolExecutor(max_workers=len(devices)) as pool:
                list(pool.map(simulate, devices))
            send(uuid.uuid4().hex, 9, "wrong-run", slots[devices[0]], "app", 403)
            send(uuid.uuid4().hex, 9, run, "unknown-session", "app", 403)
            send(next(iter(fixtures)), 9, run, slots[devices[1]], "app", 409)
            assert set(events) == set(fixtures)
            for page, (rid, (device, surface)) in enumerate(fixtures.items(), start=1):
                event = events[rid]
                assert (event["device"], event["surface"]) == (device, surface)
                assert event["request"] == {"page": page}
                assert event["response"] == {"count": page * 2}
            assert "OMIT_" not in json.dumps(events)
            assert all(slot not in json.dumps(events) for slot in sessions)
            for device in devices:
                rows = [r for r in events.values() if r["device"] == device]
                print(device, " ".join(f'{r["surface"]}={r["status"]}' for r in rows))
            print("9/9 模拟请求与响应配对成功。错误批次、未知会话、重复 ID 均被拒绝，示例敏感字段未进入记录。")
        finally:
            server.shutdown()
            worker.join()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("请使用普通 Python 模式运行，以保留断言。")
    with tempfile.TemporaryDirectory() as tmp:
        demo(*local_tls(tmp))
