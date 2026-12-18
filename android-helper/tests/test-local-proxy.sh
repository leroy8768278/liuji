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
    private final boolean requireBind;
    public Network(int port) { this(port, false); }
    public Network(int port, boolean requireBind) { this.port = port; this.requireBind = requireBind; }
    public SocketFactory getSocketFactory() { return this; }
    public Socket createSocket() {
        return new Socket() {
            public void connect(SocketAddress remote, int timeout) throws IOException {
                if (requireBind && (!isBound() || !getLocalAddress().getHostAddress().equals("127.0.0.1")))
                    throw new AssertionError("source address not bound");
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
cat > "$work/UsbTest.java" <<'JAVA'
package local.packetscope.helper;
import android.net.Network;
import java.io.*;
import java.net.*;
import java.util.concurrent.*;
import static local.packetscope.helper.RelayTest.*;
import static java.nio.charset.StandardCharsets.US_ASCII;

final class UsbTest {
    static final String LINE = "192.168.12.8 55001 liuji " + PASS + " 192.168.17.10\n";
    static final String HEAD = "HEAD /.well-known/liuji-connect/status HTTP/1.1\r\nHost: 192.168.12.8:55001\r\n"
            + AUTH.substring(0, AUTH.length() - 2) + "Connection: close\r\n\r\n";

    static UsbRelay read(String input) throws IOException {
        return UsbRelay.read(new ByteArrayInputStream(input.getBytes(java.nio.charset.StandardCharsets.UTF_8)));
    }

    static void exercise(String mode) throws Exception {
        InetAddress loopback = InetAddress.getByName("127.0.0.1");
        try (ServerSocket mac = new ServerSocket(0, 4, loopback);
             PipedOutputStream control = new PipedOutputStream();
             PipedInputStream input = new PipedInputStream(control)) {
            mac.setSoTimeout(3000);
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            UsbRelay relay = read(LINE);
            UsbRelay.BoundSockets factory = new UsbRelay.BoundSockets(loopback) {
                @Override Socket open() { return new Network(mac.getLocalPort(), true).createSocket(); }
            };
            CompletableFuture<Void> task = CompletableFuture.runAsync(() -> {
                try { relay.run(input, new PrintStream(output), factory); }
                catch (IOException e) {
                    if (!"abort".equals(mode)) throw new AssertionError(e);
                } catch (InterruptedException e) { throw new AssertionError(e); }
            });
            try (Socket probe = mac.accept()) {
                expect(probe, HEAD);
                if (output.size() != 0) throw new AssertionError("premature READY");
                if ("abort".equals(mode)) {
                    control.close();
                    task.get(1, TimeUnit.SECONDS);
                    if (output.size() != 0 || probe.getInputStream().read() != -1)
                        throw new AssertionError("probe still active");
                    return;
                }
                if ("deny".equals(mode)) {
                    write(probe, "HTTP/1.1 407 Denied\r\n\r\n");
                    task.get(1, TimeUnit.SECONDS);
                    if (output.size() != 0) throw new AssertionError("failed probe accepted");
                    return;
                }
                write(probe, "HTTP/1.1 204 No Content\r\n\r\n");
            }
            for (int n = 0; n < 200 && !output.toString(US_ASCII).endsWith("\n"); n++) Thread.sleep(10);
            String ready = output.toString(US_ASCII);
            if (!ready.matches("READY [1-9][0-9]{0,4}\n")) throw new AssertionError("incorrect output");
            int port = Integer.parseInt(ready.substring(6).trim());
            try (Socket phone = new Socket(loopback, port)) {
                write(phone, CONNECT + "\r\n");
                try (Socket peer = mac.accept()) {
                    expect(peer, CONNECT + AUTH);
                    write(peer, "HTTP/1.1 200 OK\r\n\r\n");
                    expect(phone, "HTTP/1.1 200 OK\r\n\r\n");
                    if ("stop".equals(mode)) control.write("STOP\n".getBytes(US_ASCII));
                    else control.close();
                    control.flush();
                    task.get(2, TimeUnit.SECONDS);
                    if (!output.toString(US_ASCII).equals(ready) || phone.getInputStream().read() != -1
                            || peer.getInputStream().read() != -1) throw new AssertionError("relay still active");
                }
            }
            try (Socket fresh = new Socket(loopback, port)) { throw new AssertionError("listener still active"); }
            catch (ConnectException expected) {}
        }
    }

    public static void main(String[] args) throws Exception {
        read("192.168.123.123 65535 liuji " + PASS + " 192.168.234.234\n");
        for (String bad : new String[]{"", LINE.strip(), LINE.replace("\n", "\r\n"), LINE.replace(" ", "  "),
                LINE.replace("liuji", "other"), LINE.replace("55001", "055001"), LINE.replace("55001", "65536"),
                LINE.replace(PASS, "a".repeat(23)), LINE.replace(PASS, "a".repeat(25)), LINE.replace(PASS, "é".repeat(24)),
                LINE.replace("192.168.12.8", "example.invalid"), LINE.replace("192.168.17.10", "192.168.12.8"),
                LINE.replace("192.168.17.10", "10.0.1.2"), LINE.replace("192.168.12.8", "127.0.0.1"),
                LINE.replace("192.168.17.10", "192.168.17.010"), LINE.replace("\n", " extra\n")}) {
            try { read(bad); throw new AssertionError("invalid input accepted"); }
            catch (IOException expected) {}
        }
        for (String mode : new String[]{"stop", "eof", "abort", "deny"}) exercise(mode);
        System.out.println("UsbRelay: strict input, bound probe and relay, auth, READY, STOP, EOF and denial passed");
    }
}
JAVA
javac -d "$work" "$work"/*.java src/local/packetscope/helper/{Endpoint,SessionProbe,LocalProxy,UsbRelay}.java
java -cp "$work" local.packetscope.helper.RelayTest
java -cp "$work" local.packetscope.helper.UsbTest
