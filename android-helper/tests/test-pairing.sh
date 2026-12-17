#!/bin/bash
# Pure Java URI validation and a local-only, fake Mac HTTP endpoint.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -z "${JAVA_HOME:-}" && -d '/Applications/Android Studio.app/Contents/jbr/Contents/Home' ]]; then
    export JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home'
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
work=$(mktemp -d "${TMPDIR:-/tmp}/liuji-pairing.XXXXXXXX")
trap 'rm -r "$work"' EXIT
cat > "$work/Test.java" <<'JAVA'
package local.packetscope.helper;

import java.io.*;
import java.net.*;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import java.util.concurrent.*;
import javax.net.SocketFactory;

class Test {
    static void check(boolean value) { if (!value) throw new AssertionError(); }

    static void probe(String status, boolean expected) throws Exception {
        try (ServerSocket server = new ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))) {
            int port = server.getLocalPort();
            CompletableFuture<Boolean> result = CompletableFuture.supplyAsync(() -> {
                try {
                    return SessionProbe.active(SocketFactory.getDefault(), "127.0.0.1", port, "liuji", "fixture");
                } catch (IOException e) { throw new AssertionError(e); }
            });
            server.setSoTimeout(4000);
            try (Socket client = server.accept()) {
                client.setSoTimeout(3000);
                BufferedReader lines = new BufferedReader(new InputStreamReader(client.getInputStream()));
                check("HEAD /.well-known/liuji-connect/status HTTP/1.1".equals(lines.readLine()));
                check(("Host: 127.0.0.1:" + port).equals(lines.readLine()));
                String basic = Base64.getEncoder().encodeToString("liuji:fixture".getBytes(StandardCharsets.US_ASCII));
                check(("Proxy-Authorization: Basic " + basic).equals(lines.readLine()));
                check("Connection: close".equals(lines.readLine()));
                check("".equals(lines.readLine()));
                client.getOutputStream().write(("HTTP/1.1 " + status + "\r\n\r\n").getBytes(StandardCharsets.US_ASCII));
            }
            check(result.get(4, TimeUnit.SECONDS) == expected);
        }
    }

    public static void main(String[] args) throws Exception {
        String token = "abcdef0123456789abcdef0123456789";
        String base = "liuji://connect/";
        String link = base + "192.168.2.3/65535/" + token;
        Endpoint entry = Endpoint.parse(link);
        check(entry != null && entry.host.equals("192.168.2.3") && entry.port == 65535 && entry.token.equals(token));
        check(entry.reachableOn(new byte[]{(byte)192,(byte)168,2,13}, 24));
        check(!entry.reachableOn(new byte[]{(byte)192,(byte)168,2,3}, 24));
        check(!entry.reachableOn(new byte[]{(byte)192,(byte)168,3,13}, 24));
        check(!entry.reachableOn(new byte[]{(byte)192,(byte)168,2,2}, 30));
        for (String ip : new String[]{"10.1.2.3", "172.16.2.1", "172.31.1.1"}) {
            check(Endpoint.parse(base + ip + "/1/" + token) != null);
        }
        for (String bad : new String[]{"127.0.0.1/1234", "172.32.0.1/1", "8.8.8.8/1", "10.2.3.4/65536",
                "10.2.3.4/0", "10.02.3.4/1", "10.2.3.256/1", "[::1]/1", "10.2.3.4@host/3", "10.2.3.4%2F1"}) {
            check(Endpoint.parse(base + bad + "/" + token) == null);
        }
        for (String bad : new String[]{null, link+"?token", link+"#abc", link+"/", link.replace("connect","open"),
                link.substring(0, link.length()-1), link.toUpperCase()}) check(Endpoint.parse(bad) == null);
        probe("204 No Content", true);
        probe("404 Not Found", false);
        probe("302 Found\r\nLocation: http://invalid.local", false);
        System.out.println("PASS: strict pairing URI, Wi-Fi subnet, authenticated 204 probe and redirect rejection");
    }
}
JAVA
javac -encoding UTF-8 -d "$work" src/local/packetscope/helper/{Endpoint,SessionProbe}.java "$work/Test.java"
java -cp "$work" local.packetscope.helper.Test
