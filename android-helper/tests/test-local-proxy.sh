#!/bin/bash
# JDK-only smoke test. Replace Android's Network with a loopback-only socket factory.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${JAVA_HOME:-}" && -d '/Applications/Android Studio.app/Contents/jbr/Contents/Home' ]]; then
    export JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home'
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
work=$(mktemp -d "${TMPDIR:-/tmp}/liuji-relay.XXXXXX")
trap 'rm -r "$work"' EXIT

cat > "$work/Network.java" <<'JAVA'
package android.net;
import java.io.*;
import java.net.*;
import javax.net.SocketFactory;

public final class Network extends SocketFactory {
    private final int port;
    public Network(int port) { this.port = port; }
    public SocketFactory getSocketFactory() { return this; }
    public Socket createSocket() {
        return new Socket() {
            public void connect(SocketAddress remote, int timeout) throws IOException {
                InetSocketAddress address = (InetSocketAddress) remote;
                if (!address.getAddress().getHostAddress().equals("192.168.12.8") || address.getPort() != 55001)
                    throw new AssertionError("unexpected upstream");
                super.connect(new InetSocketAddress("127.0.0.1", port), timeout);
            }
        };
    }
    public Socket createSocket(String h, int p) { throw new AssertionError(); }
    public Socket createSocket(InetAddress h, int p) { throw new AssertionError(); }
    public Socket createSocket(String h, int p, InetAddress l, int lp) { throw new AssertionError(); }
    public Socket createSocket(InetAddress h, int p, InetAddress l, int lp) { throw new AssertionError(); }
}
JAVA

cat > "$work/RelayTest.java" <<'JAVA'
package local.packetscope.helper;
import android.net.Network;
import java.io.*;
import java.net.*;
import java.util.Base64;
import static java.nio.charset.StandardCharsets.ISO_8859_1;

final class RelayTest {
    static final String PASS = "a".repeat(24);
    static final String AUTH = "Proxy-Authorization: Basic " +
            Base64.getEncoder().encodeToString(("liuji:" + PASS).getBytes(ISO_8859_1)) + "\r\n\r\n";
    static final String POST = "POST http://example.invalid/upload HTTP/1.1\r\nHost: example.invalid\r\n";
    static final String CONNECT = "CONNECT example.invalid:443 HTTP/1.1\r\nHost: example.invalid:443\r\n";
    static final String BINARY = "\000\001\377\r\n\000AZ";
    static void write(Socket s, String bytes) throws IOException {
        s.getOutputStream().write(bytes.getBytes(ISO_8859_1));
    }
    static void expect(Socket s, String bytes) throws IOException {
        s.setSoTimeout(3000);
        if (!bytes.equals(new String(s.getInputStream().readNBytes(bytes.length()), ISO_8859_1)))
            throw new AssertionError("relay changed data");
    }
    public static void main(String[] args) throws Exception {
        try (ServerSocket mac = new ServerSocket(0, 4, InetAddress.getByName("127.0.0.1"));
             LocalProxy relay = new LocalProxy(new Network(mac.getLocalPort()), "192.168.12.8", 55001, "liuji", PASS)) {
            mac.setSoTimeout(3000);
            int port = relay.start();
            for (String bad : new String[]{"GET / HTTP/1.1\r\nHost: example.invalid", POST + " folded: value",
                    POST + "Host: duplicate", POST + "Proxy-Authorization : bad",
                    POST + "Content-Length: 1\r\nTransfer-Encoding: chunked", CONNECT + "Content-Length: 4"}) {
                try (Socket phone = new Socket("127.0.0.1", port)) {
                    phone.setSoTimeout(3000);
                    write(phone, bad + "\r\n\r\n");
                    if (phone.getInputStream().read() != -1) throw new AssertionError("invalid request accepted");
                }
            }
            try (Socket phone = new Socket("127.0.0.1", port)) {
                String header = POST + "Content-Length: " + BINARY.length() + "\r\n";
                write(phone, header + "Proxy-Authorization: first\r\nproxy-authorization: second\r\n\r\n" + BINARY);
                phone.shutdownOutput();
                try (Socket peer = mac.accept()) {
                    expect(peer, header + AUTH + BINARY);
                    if (peer.getInputStream().read() != -1) throw new AssertionError("missing half-close");
                    write(peer, "HTTP/1.1 204 No Content\r\n\r\n");
                    expect(phone, "HTTP/1.1 204 No Content\r\n\r\n");
                }
            }
            try (Socket phone = new Socket("127.0.0.1", port)) {
                write(phone, CONNECT + "\r\n");
                try (Socket peer = mac.accept()) {
                    expect(peer, CONNECT + AUTH);
                    write(peer, "HTTP/1.1 200 OK\r\n\r\n" + BINARY);
                    expect(phone, "HTTP/1.1 200 OK\r\n\r\n" + BINARY);
                    write(phone, BINARY);
                    expect(peer, BINARY);
                    relay.close();
                    if (phone.getInputStream().read() != -1 || peer.getInputStream().read() != -1)
                        throw new AssertionError("shutdown left sockets open");
                }
            }
        }
        System.out.println("LocalProxy: validation, paired endpoint, auth, binary HTTP, CONNECT, shutdown passed");
    }
}
JAVA
javac -d "$work" "$work"/*.java src/local/packetscope/helper/LocalProxy.java
java -cp "$work" local.packetscope.helper.RelayTest
