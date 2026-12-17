package local.packetscope.helper;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Parse the raw URI, never decoded URL components, before any network operation. */
final class Endpoint {
    private static final Pattern LINK = Pattern.compile(
            "liuji://connect/([0-9]{1,3}(?:[.][0-9]{1,3}){3})/([1-9][0-9]{0,4})/([a-f0-9]{32})");
    final String host;
    final int port;
    final String token;
    private final int address;

    private Endpoint(String host, int port, String token, int address) {
        this.host = host;
        this.port = port;
        this.token = token;
        this.address = address;
    }

    static Endpoint parse(String raw) {
        if (raw == null || raw.length() > 80) return null;
        Matcher m = LINK.matcher(raw);
        if (!m.matches()) return null;
        int port = Integer.parseInt(m.group(2));
        if (port > 65535) return null;
        int address = 0;
        for (String part : m.group(1).split("[.]")) {
            int value = Integer.parseInt(part);
            if (value > 255 || (part.length() > 1 && part.startsWith("0"))) return null;
            address = (address << 8) | value;
        }
        if ((address >>> 24) != 10 && (address >>> 20) != 0xac1 && (address >>> 16) != 0xc0a8) return null;
        return new Endpoint(m.group(1), port, m.group(3), address);
    }

    boolean reachableOn(byte[] local, int prefix) {
        if (local.length != 4 || prefix < 8 || prefix > 30) return false;
        int own = 0;
        for (byte b : local) own = (own << 8) | (b & 255);
        int mask = -1 << (32 - prefix);
        int hostBits = address & ~mask;
        return own != address && (own & mask) == (address & mask) && hostBits != 0 && hostBits != ~mask;
    }
}
