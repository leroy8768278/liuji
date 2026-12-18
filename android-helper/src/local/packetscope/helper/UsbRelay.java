package local.packetscope.helper;

import java.io.Closeable;
import java.io.IOException;
import java.io.InputStream;
import java.io.PrintStream;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.net.InterfaceAddress;
import java.net.NetworkInterface;
import java.net.Proxy;
import java.net.Socket;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import javax.net.SocketFactory;

/** Foreground relay for one authorized USB session. The control pipe owns its lifetime. */
public final class UsbRelay {
    private final Endpoint target;
    private final String password;

    private UsbRelay(Endpoint target, String password) {
        this.target = target;
        this.password = password;
    }

    public static void main(String[] args) {
        if (args.length != 0) return;
        try {
            UsbRelay relay = read(System.in);
            relay.run(System.in, System.out, new BoundSockets(relay.localAddress()));
        } catch (IOException | RuntimeException ignored) {
            // A closed stdout without READY signals failure. Never log the input or destination.
        } catch (InterruptedException stopped) {
            Thread.currentThread().interrupt();
        }
    }

    static UsbRelay read(InputStream input) throws IOException {
        // All five fields are ASCII subsets of UTF-8, with a single space between fields.
        byte[] line = new byte[68];
        try {
            int n = 0;
            for (int c; (c = input.read()) != '\n';) {
                if (c < 32 || c > 126 || n == line.length) throw new IOException();
                line[n++] = (byte) c;
            }
            String[] fields = new String(line, 0, n, StandardCharsets.UTF_8).split(" ", -1);
            if (fields.length != 5 || !"liuji".equals(fields[2])
                    || !fields[3].matches("[a-zA-Z0-9_-]{24}")) throw new IOException();
            Endpoint target = Endpoint.pinned(fields[0], fields[1], fields[4]);
            if (target == null) throw new IOException();
            return new UsbRelay(target, fields[3]);
        } finally { Arrays.fill(line, (byte) 0); }
    }

    private InetAddress localAddress() throws IOException {
        InetAddress phone = InetAddress.getByName(target.phone); // Already validated numeric IPv4.
        NetworkInterface local = NetworkInterface.getByInetAddress(phone);
        if (local != null && local.isUp()) {
            for (InterfaceAddress addr : local.getInterfaceAddresses()) {
                if (phone.equals(addr.getAddress())
                        && target.reachableOn(phone.getAddress(), addr.getNetworkPrefixLength())) return phone;
            }
        }
        throw new IOException();
    }

    void run(InputStream input, PrintStream output, BoundSockets outbound) throws IOException, InterruptedException {
        try (BoundSockets sockets = outbound;
             LocalProxy relay = new LocalProxy(sockets, target.host, target.port, "liuji", password)) {
            // Watch stdin even while the first connect or status read is blocked.
            Thread control = new Thread(() -> {
                try {
                    for (byte b : "STOP\n".getBytes(StandardCharsets.US_ASCII)) {
                        if (input.read() != b) break; // EOF or malformed command also stops the relay.
                    }
                } catch (IOException ignored) {
                } finally {
                    relay.close();
                    sockets.close();
                }
            }, "Liuji-USB-control");
            control.setDaemon(true);
            control.start();
            if (!SessionProbe.active(sockets, target.host, target.port, "liuji", password)) return;
            synchronized (relay) {
                int port = relay.start();
                output.print("READY " + port + "\n");
                output.flush();
            }
            if (!output.checkError()) control.join();
        }
    }

    // Both SessionProbe and LocalProxy request unconnected sockets. Never fall back
    // to a default source address if the selected phone address disappears.
    static class BoundSockets extends SocketFactory implements Closeable {
        private final InetAddress phone;
        private Socket probe;
        private boolean closed;

        BoundSockets(InetAddress phone) { this.phone = phone; }

        Socket open() { return new Socket(Proxy.NO_PROXY); }

        @Override public synchronized Socket createSocket() throws IOException {
            if (closed) throw new IOException();
            Socket socket = open();
            try {
                socket.bind(new InetSocketAddress(phone, 0));
                if (!phone.equals(socket.getLocalAddress())) throw new IOException();
                if (probe == null) probe = socket; // LocalProxy tracks all subsequent sockets.
                return socket;
            } catch (IOException | RuntimeException e) {
                socket.close();
                throw e;
            }
        }

        @Override public synchronized void close() {
            closed = true;
            if (probe != null) try { probe.close(); } catch (IOException ignored) {}
        }

        @Override public Socket createSocket(String h, int p) throws IOException { throw new IOException(); }
        @Override public Socket createSocket(InetAddress h, int p) throws IOException { throw new IOException(); }
        @Override public Socket createSocket(String h, int p, InetAddress a, int n) throws IOException { throw new IOException(); }
        @Override public Socket createSocket(InetAddress h, int p, InetAddress a, int n) throws IOException { throw new IOException(); }
    }
}
