package local.packetscope.helper;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Context;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.ProxyInfo;
import android.net.VpnService;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.system.OsConstants;

import java.io.IOException;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;

/** An opt-in, proxy-only VPN. No default routes, DNS override, or TUN packet collection. */
public final class ProxyService extends VpnService {
    private static final String START = "local.packetscope.helper.START";
    private static final String STOP = "local.packetscope.helper.STOP";
    private static final String CHANNEL = "liuji-session";
    private static final int NOTICE = 1;

    // Activity and service run in the same process on the main thread. Passing
    // credentials here avoids both persistent state and IPC extras.
    private static Pairing pending;
    static String destination;
    static String status = "请先在 Mac 上生成接入码，用手机扫码后选择「打开流迹接入」。";

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ScheduledExecutorService worker = Executors.newSingleThreadScheduledExecutor();
    private ConnectivityManager connectivity;
    private ConnectivityManager.NetworkCallback networkCallback;
    private ParcelFileDescriptor vpn;
    private LocalProxy proxy;
    private int loopbackPort;
    private boolean closing;

    static boolean notificationsEnabled(Context context) {
        NotificationManager manager = context.getSystemService(NotificationManager.class);
        if (manager.getNotificationChannel(CHANNEL) == null) {
            manager.createNotificationChannel(new NotificationChannel(CHANNEL, "调试代理运行状态",
                    NotificationManager.IMPORTANCE_LOW));
        }
        return manager.areNotificationsEnabled()
                && manager.getNotificationChannel(CHANNEL).getImportance() != NotificationManager.IMPORTANCE_NONE;
    }

    static void start(Context context, Pairing pairing) {
        if (destination != null) return;
        pending = pairing;
        destination = pairing.address();
        status = "正在验证 Mac 代理…";
        try {
            context.startForegroundService(new Intent(context, ProxyService.class).setAction(START));
        } catch (RuntimeException e) {
            pending = null;
            destination = null;
            status = "未能启动前台服务，请重新扫码。";
        }
    }

    static void stop(Context context) {
        if (destination != null) context.startService(new Intent(context, ProxyService.class).setAction(STOP));
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && STOP.equals(intent.getAction())) {
            end("代理已停止，Wi-Fi 设置保持不变。");
        } else if (!closing && proxy == null && pending != null && intent != null && START.equals(intent.getAction())) {
            Pairing pairing = pending;
            pending = null;
            try {
                connectivity = getSystemService(ConnectivityManager.class);
                startForeground(NOTICE, notice(pairing.address(), "正在验证"));
                if (pairing.expires <= SystemClock.elapsedRealtime() || !canStart(pairing)) {
                    end("请检查 Wi-Fi、通知权限和其他 VPN，再重新扫码。");
                } else {
                    watchWifi(pairing);
                    worker.execute(() -> {
                        if (!healthy(pairing)) main.post(() -> end("Mac 代理不可用，请重新扫码。"));
                        else main.post(() -> connect(pairing));
                    });
                }
            } catch (RuntimeException e) {
                end("系统无法启动调试服务，请检查通知权限和 VPN 设置。");
            }
        } else if (destination == null) {
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    private boolean canStart(Pairing p) {
        return p.onCurrentWifi(connectivity) && notificationsEnabled(this)
                && VpnService.prepare(this) == null;
    }

    private void watchWifi(Pairing pairing) {
        networkCallback = new ConnectivityManager.NetworkCallback() {
            @Override public void onLost(Network network) {
                if (network.equals(pairing.wifi)) end("原 Wi-Fi 已断开，代理已停止。");
            }

            @Override public void onLinkPropertiesChanged(Network network, LinkProperties properties) {
                if (network.equals(pairing.wifi) && !pairing.matchesPhone(properties)) {
                    end("手机 Wi-Fi 地址已变化，代理已停止。");
                }
            }
        };
        connectivity.registerNetworkCallback(new NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN).build(), networkCallback, main);
    }

    private void connect(Pairing p) {
        if (closing) return;
        try {
            if (!canStart(p)) {
                end("网络或权限已变化，请重新扫码。");
                return;
            }
            proxy = new LocalProxy(p.wifi, p.host, p.port, p.username, p.password);
            loopbackPort = proxy.start();
            vpn = new Builder().setSession("流迹 HTTP 调试 · " + p.address())
                    .setConfigureIntent(openAction())
                    .addAddress("192.0.2.1", 32)
                    .allowFamily(OsConstants.AF_INET).allowFamily(OsConstants.AF_INET6)
                    .setUnderlyingNetworks(new Network[]{p.wifi})
                    .setMetered(false)
                    .setHttpProxy(ProxyInfo.buildDirectProxy("127.0.0.1", loopbackPort))
                    .establish();
            if (vpn == null) {
                end("VPN 授权已取消。");
                return;
            }
            status = "正在检查系统代理…";
            main.postDelayed(() -> checkProxy(p, 0), 350);
        } catch (IOException | RuntimeException e) {
            end("此设备无法启动调试代理，请检查 VPN 权限。");
        }
    }

    private void checkProxy(Pairing pairing, int attempt) {
        if (closing) return;
        ProxyInfo current = connectivity.getDefaultProxy();
        if (current == null || !"127.0.0.1".equals(current.getHost()) || current.getPort() != loopbackPort) {
            if (attempt >= 4) end("系统未采用调试代理，已自动停止。");
            else main.postDelayed(() -> checkProxy(pairing, attempt + 1), 550);
            return;
        }
        status = "临时代理已开启。支持系统 HTTP 代理的应用会通过这台 Mac 访问网络。";
        getSystemService(NotificationManager.class).notify(NOTICE, notice(pairing.address(), "已开启"));
        worker.scheduleWithFixedDelay(() -> {
            if (!healthy(pairing)) main.post(() -> end("Mac 代理已停止或无法连接，已退出调试。"));
            else if (!notificationsEnabled(this)) main.post(() -> end("通知已关闭，代理已停止。"));
        }, 5, 5, TimeUnit.SECONDS);
    }

    private static boolean healthy(Pairing p) {
        try { return p.live(); }
        catch (IOException | RuntimeException ignored) { return false; }
    }

    private PendingIntent openAction() {
        return PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
    }

    private Notification notice(String address, String state) {
        PendingIntent stop = PendingIntent.getService(this, 1,
                new Intent(this, ProxyService.class).setAction(STOP), PendingIntent.FLAG_IMMUTABLE);
        Notification.Builder builder = new Notification.Builder(this, CHANNEL)
                .setContentTitle("流迹调试代理 · " + state).setContentText("Mac " + address)
                .setContentIntent(openAction()).setSmallIcon(R.drawable.notice)
                .setOngoing(true).setOnlyAlertOnce(true).setCategory(Notification.CATEGORY_SERVICE)
                .addAction(new Notification.Action.Builder(null, "停止代理", stop).build());
        if (Build.VERSION.SDK_INT >= 31) builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        return builder.build();
    }

    private void end(String reason) {
        if (closing) return;
        closing = true;
        main.removeCallbacksAndMessages(null);
        worker.shutdownNow();
        if (networkCallback != null) {
            try { connectivity.unregisterNetworkCallback(networkCallback); }
            catch (RuntimeException ignored) { }
        }
        if (vpn != null) {
            try { vpn.close(); } catch (IOException ignored) { }
        }
        if (proxy != null) proxy.close();
        proxy = null;
        vpn = null;
        pending = null;
        destination = null;
        status = reason;
        stopForeground(STOP_FOREGROUND_REMOVE);
        stopSelf();
    }

    @Override public void onRevoke() { main.post(() -> end("系统已撤销 VPN 授权，代理已停止。")); }
    @Override public void onTaskRemoved(Intent rootIntent) { end("已退出调试。"); }
    @Override public void onDestroy() { end("调试服务已结束。"); super.onDestroy(); }
}
