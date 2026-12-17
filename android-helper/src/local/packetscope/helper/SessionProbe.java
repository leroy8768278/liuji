package local.packetscope.helper;

import java.io.IOException;
import java.io.InputStream;
import java.net.InetSocketAddress;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Base64;
import javax.net.SocketFactory;

/** Direct, bounded health check. Never follow redirects or involve a system proxy. */
final class SessionProbe {
    static boolean active(SocketFactory wifi, String host, int port, String user, String password)
            throws IOException {
        try (Socket socket = wifi.createSocket()) {
            socket.connect(new InetSocketAddress(host, port), 3_000);
            socket.setSoTimeout(3_000);
            String basic = Base64.getEncoder().encodeToString((user + ":" + password)
                    .getBytes(StandardCharsets.US_ASCII));
            String request = "HEAD /.well-known/liuji-connect/status HTTP/1.1\r\nHost: " + host + ":" + port
                    + "\r\nProxy-Authorization: Basic " + basic + "\r\nConnection: close\r\n\r\n";
            socket.getOutputStream().write(request.getBytes(StandardCharsets.US_ASCII));
            InputStream in = socket.getInputStream();
            for (byte b : "HTTP/1.1 204 ".getBytes(StandardCharsets.US_ASCII)) {
                if (in.read() != b) return false;
            }
            return true;
        }
    }
}
