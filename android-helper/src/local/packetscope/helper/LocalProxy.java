package local.packetscope.helper;

import android.net.Network;

import java.io.BufferedInputStream;
import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.URI;
import java.net.URISyntaxException;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import java.util.Base64;
import java.util.HashSet;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.SynchronousQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;
import javax.net.SocketFactory;

/** Adds this pairing's proxy credentials only on the Wi-Fi socket to the approved Mac. */
final class LocalProxy implements Closeable {
    private static final Pattern TOKEN = Pattern.compile("[!#$%&'*+.^_`|~A-Za-z0-9-]+");
    private static final int HEAD_LIMIT = 64 * 1024 - 128;
    private final SocketFactory outbound;
    private final String host;
    private final int port;
    private final byte[] authorization;
    private final Set<Socket> sockets = new HashSet<>();
    private final ExecutorService workers = new ThreadPoolExecutor(
            0, 64, 30, TimeUnit.SECONDS, new SynchronousQueue<>());
    private ServerSocket listener;

    LocalProxy(Network wifi, String host, int port, String username, String password) {
        this(wifi.getSocketFactory(), host, port, username, password);
    }

    LocalProxy(SocketFactory outbound, String host, int port, String username, String password) {
        this.outbound = outbound;
        this.host = host;
        this.port = port;
        String basic = Base64.getEncoder().encodeToString(
                (username + ":" + password).getBytes(StandardCharsets.UTF_8));
        authorization = ("Proxy-Authorization: Basic " + basic + "\r\n\r\n")
                .getBytes(StandardCharsets.US_ASCII);
    }

    synchronized int start() throws IOException {
        if (listener != null || workers.isShutdown()) throw new IOException("代理已启动或停止");
        // Parse numeric IPv4 without a DNS lookup, even for malformed input.
        String[] parts = host.split("\\.", -1);
        if (parts.length != 4 || port < 1 || port > 65535) throw new IOException("地址无效");
        byte[] bytes = new byte[4];
        for (int i = 0; i < 4; i++) {
            if (!parts[i].matches("0|[1-9][0-9]{0,2}") || Integer.parseInt(parts[i]) > 255)
                throw new IOException("地址无效");
            bytes[i] = (byte) Integer.parseInt(parts[i]);
        }
        InetAddress mac = InetAddress.getByAddress(bytes);
        if (!mac.isSiteLocalAddress()) throw new IOException("需要局域网地址");
        InetSocketAddress target = new InetSocketAddress(mac, port);
        listener = new ServerSocket(0, 16, InetAddress.getByAddress(new byte[] {127, 0, 0, 1}));
        new Thread(() -> accept(target), "Liuji-loopback").start();
        return listener.getLocalPort();
    }

    private void accept(InetSocketAddress target) {
        try {
            while (!listener.isClosed()) {
                Socket client = listener.accept();
                if (!client.getInetAddress().isLoopbackAddress() || !track(client)) {
                    drop(client);
                    continue;
                }
                try { workers.execute(() -> relay(client, target)); }
                catch (RejectedExecutionException busy) { drop(client); }
            }
        } catch (IOException stopped) {
            close();
        }
    }

    private void relay(Socket client, InetSocketAddress target) {
        try (Socket phone = client) {
            phone.setSoTimeout(10000);
            phone.setTcpNoDelay(true);
            InputStream input = new BufferedInputStream(phone.getInputStream());
            byte[] head = readHead(input);
            // One request per Mac connection. Never resolve or connect to a request URI.
            try (Socket mac = outbound.createSocket()) {
                if (!track(mac)) return;
                try {
                    mac.connect(target, 6000);
                    mac.setSoTimeout(300000);
                    mac.setTcpNoDelay(true);
                    OutputStream output = mac.getOutputStream();
                    output.write(head);
                    output.write(authorization);
                    phone.setSoTimeout(0);
                    workers.execute(() -> {
                        try {
                            copy(input, output);
                            mac.shutdownOutput();
                        } catch (IOException stopped) { drop(mac); }
                    });
                    copy(mac.getInputStream(), phone.getOutputStream());
                } finally { drop(mac); }
            }
        } catch (IOException | RejectedExecutionException stopped) {
            // Per-connection failure. No traffic, request targets or credentials in logs.
        } finally { drop(client); }
    }

    private static void copy(InputStream input, OutputStream output) throws IOException {
        byte[] buffer = new byte[16384];
        for (int n; (n = input.read(buffer)) != -1;) output.write(buffer, 0, n);
    }

    // Return the validated head up to the final field CRLF. Body and tunnel bytes
    // already buffered in the same read stay in the stream for the relay.
    private static byte[] readHead(InputStream input) throws IOException {
        StringBuilder raw = new StringBuilder();
        while (true) {
            int c = input.read();
            if (c < 0 || raw.length() >= HEAD_LIMIT || c == 127 ||
                    (c < 32 && c != '\r' && c != '\t')) throw new IOException();
            if (c == '\r') {
                if (input.read() != '\n') throw new IOException();
                int n = raw.length();
                if (n >= 2 && raw.charAt(n - 1) == '\n') break;
                raw.append("\r\n");
            } else raw.append((char) c);
        }
        String[] lines = raw.toString().split("\r\n", 130);
        if (lines.length < 2 || lines.length >= 130) throw new IOException();
        String[] request = lines[0].split(" ", 4);
        if (request.length != 3 || !TOKEN.matcher(request[0]).matches() ||
                !("HTTP/1.1".equals(request[2]) || "HTTP/1.0".equals(request[2]))) throw new IOException();
        boolean connect = "CONNECT".equals(request[0]);
        try {
            URI url = new URI(connect ? "https://" + request[1] : request[1]);
            if (url.getHost() == null || url.getRawUserInfo() != null || url.getRawFragment() != null ||
                    url.getPort() == 0 || url.getPort() > 65535 ||
                    (connect ? url.getPort() < 1 || url.getRawQuery() != null || !url.getRawPath().isEmpty()
                             : !"http".equalsIgnoreCase(url.getScheme()))) throw new IOException();
        } catch (URISyntaxException invalid) { throw new IOException(); }

        StringBuilder result = new StringBuilder(lines[0]).append("\r\n");
        boolean sawHost = false, framed = false;
        for (int i = 1; i < lines.length - 1; i++) {
            String line = lines[i];
            int colon = line.indexOf(':');
            if (colon < 1 || !TOKEN.matcher(line.substring(0, colon)).matches()) throw new IOException();
            String name = line.substring(0, colon);
            if (name.equalsIgnoreCase("Proxy-Authorization")) continue;
            if (name.equalsIgnoreCase("Host")) {
                if (sawHost || line.substring(colon + 1).trim().isEmpty()) throw new IOException();
                sawHost = true;
            }
            if (name.equalsIgnoreCase("Content-Length") || name.equalsIgnoreCase("Transfer-Encoding")) {
                String value = line.substring(colon + 1).trim();
                if (framed || (connect && !value.equals("0"))) throw new IOException();
                if (name.equalsIgnoreCase("Content-Length") ? !value.matches("[0-9]{1,19}")
                        : !value.equalsIgnoreCase("chunked")) throw new IOException();
                framed = true;
            }
            result.append(line).append("\r\n");
        }
        if (!sawHost && "HTTP/1.1".equals(request[2])) throw new IOException();
        return result.toString().getBytes(StandardCharsets.ISO_8859_1);
    }

    private synchronized boolean track(Socket socket) {
        return !workers.isShutdown() && sockets.size() < 64 && sockets.add(socket);
    }

    private synchronized void drop(Socket socket) {
        sockets.remove(socket);
        try { socket.close(); } catch (IOException ignored) {}
    }

    @Override public synchronized void close() {
        workers.shutdownNow();
        if (listener != null) try { listener.close(); } catch (IOException ignored) {}
        for (Socket socket : sockets) try { socket.close(); } catch (IOException ignored) {}
        sockets.clear();
        Arrays.fill(authorization, (byte) 0);
    }
}
