package local.packetscope.helper;

import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.os.SystemClock;


import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.Proxy;
import java.net.URL;
import java.nio.charset.StandardCharsets;

import org.json.JSONException;
import org.json.JSONObject;

/** Session secrets stay in memory and never go through Intents, preferences, or logs. */
final class Pairing {
    private static final String PATH = "/.well-known/liuji-connect/";
    final Network wifi;
    private final Endpoint target;
    final String host;
    final int port;
    final String username;
    final String password;
    final String code;
    final long expires = SystemClock.elapsedRealtime() + 300_000L;

    private Pairing(Endpoint endpoint, Network wifi, JSONObject json) throws IOException, JSONException {
        this.wifi = wifi;
        target = endpoint.withoutToken();
        host = endpoint.host;
        port = endpoint.port;
        username = json.getString("username");
        password = json.getString("password");
        code = json.getString("code");
        if (!host.equals(json.get("host")) || !Integer.valueOf(port).equals(json.get("port"))
                || !"liuji".equals(username) || !password.matches("[a-zA-Z0-9_-]{24}")
                || !code.matches("[0-9]{6}")) throw new IOException();
    }

    String address() { return host + ":" + port; }

    // A Wi-Fi network may itself be the underlying network of another VPN.
    // Never silently take over the VPN slot, even if the previous VPN was split.
    @SuppressWarnings("deprecation")
    static Network currentWifi(ConnectivityManager cm) {
        for (Network net : cm.getAllNetworks()) {
            NetworkCapabilities caps = cm.getNetworkCapabilities(net);
            if (caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) return null;
        }
        Network net = cm.getActiveNetwork();
        NetworkCapabilities caps = net == null ? null : cm.getNetworkCapabilities(net);
        return caps != null && caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)
                && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) ? net : null;
    }

    static boolean matches(Network wifi, ConnectivityManager cm, Endpoint endpoint) {
        return matches(cm.getLinkProperties(wifi), endpoint);
    }

    private static boolean matches(LinkProperties properties, Endpoint endpoint) {
        if (properties != null) {
            for (LinkAddress address : properties.getLinkAddresses()) {
                if (endpoint.reachableOn(address.getAddress().getAddress(), address.getPrefixLength())) return true;
            }
        }
        return false;
    }

    boolean onCurrentWifi(ConnectivityManager cm) {
        return wifi.equals(currentWifi(cm)) && matches(wifi, cm, target);
    }

    boolean matchesPhone(LinkProperties properties) {
        return target.phone == null || matches(properties, target);
    }

    private static HttpURLConnection direct(Network wifi, String host, int port, String suffix) throws IOException {
        URL url = new URL("http", host, port, PATH + suffix);
        HttpURLConnection c = (HttpURLConnection) wifi.openConnection(url, Proxy.NO_PROXY);
        c.setInstanceFollowRedirects(false);
        c.setUseCaches(false);
        c.setConnectTimeout(3_000);
        c.setReadTimeout(3_000);
        c.setRequestProperty("Connection", "close");
        return c;
    }

    static Pairing fetch(Endpoint endpoint, Network wifi) throws IOException, JSONException {
        HttpURLConnection c = direct(wifi, endpoint.host, endpoint.port, endpoint.token + "/android");
        try {
            if (c.getResponseCode() != 200) throw new IOException();
            try (InputStream in = c.getInputStream()) {
                ByteArrayOutputStream bytes = new ByteArrayOutputStream();
                byte[] chunk = new byte[512];
                int n;
                while ((n = in.read(chunk)) != -1) {
                    if (bytes.size() + n > 4096) throw new IOException();
                    bytes.write(chunk, 0, n);
                }
                return new Pairing(endpoint, wifi, new JSONObject(bytes.toString("UTF-8")));
            }
        } finally { c.disconnect(); }
    }

    boolean live() throws IOException {
        return SessionProbe.active(wifi.getSocketFactory(), host, port, username, password);
    }
}
