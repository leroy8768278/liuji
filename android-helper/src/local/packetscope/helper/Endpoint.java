package local.packetscope.helper;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Parse the raw URI, never decoded URL components, before any network operation. */
final class Endpoint {
    private static final String IPV4 = "([0-9]{1,3}(?:[.][0-9]{1,3}){3})";
    private static final String PORT = "([1-9][0-9]{0,4})";
    private static final Pattern LINK = Pattern.compile(
            "liuji://connect/" + IPV4 + "/" + PORT + "/([a-f0-9]{32})(?:/" + IPV4 + ")?");
    final String host;
    final int port;
    final String token;
    final String phone;
    private final int address;
    private final int phoneAddress;

    private Endpoint(String host, int port, String token, int address, String phone, int phoneAddress) {
        this.host = host;
        this.port = port;
        this.token = token;
        this.address = address;
        this.phone = phone;
        this.phoneAddress = phoneAddress;
    }

    static Endpoint parse(String raw) {
        if (raw == null || raw.length() > 96) return null;
        Matcher m = LINK.matcher(raw);
        if (!m.matches()) return null;
        return checked(m.group(1), m.group(2), m.group(3), m.group(4));
    }

    static Endpoint pinned(String host, String port, String phone) {
        if (!host.matches(IPV4) || !port.matches(PORT) || !phone.matches(IPV4)) return null;
        return checked(host, port, null, phone);
    }

    private static Endpoint checked(String host, String portText, String token, String phone) {
        int port = Integer.parseInt(portText);
        if (port > 65535) return null;
        int address = ipv4(host);
        int block = privatePrefix(address);
        if (block == 0) return null;
        int phoneAddress = 0;
        if (phone != null) {
            phoneAddress = ipv4(phone);
            if (phoneAddress == address || privatePrefix(phoneAddress) != block
                    || !unicast(phoneAddress, block) || !unicast(address, block)) return null;
        }
        return new Endpoint(host, port, token, address, phone, phoneAddress);
    }

    private static int ipv4(String ip) {
        int address = 0;
        for (String part : ip.split("[.]")) {
            int value = Integer.parseInt(part);
            if (value > 255 || (part.length() > 1 && part.startsWith("0"))) return 0;
            address = (address << 8) | value;
        }
        return address;
    }

    private static int privatePrefix(int address) {
        if ((address >>> 24) == 10) return 8;
        if ((address >>> 20) == 0xac1) return 12;
        if ((address >>> 16) == 0xc0a8) return 16;
        return 0;
    }

    private static boolean unicast(int address, int prefix) {
        int hostMask = ~(-1 << (32 - prefix));
        return (address & hostMask) != 0 && (address & hostMask) != hostMask;
    }

    Endpoint withoutToken() {
        return new Endpoint(host, port, null, address, phone, phoneAddress);
    }

    boolean reachableOn(byte[] local, int prefix) {
        if (local.length != 4 || prefix < 8 || prefix > 30) return false;
        int own = 0;
        for (byte b : local) own = (own << 8) | (b & 255);
        if (own == address || !unicast(address, prefix)) return false;
        if (phone != null) return own == phoneAddress && unicast(own, prefix);
        int mask = -1 << (32 - prefix);
        return (own & mask) == (address & mask);
    }
}
