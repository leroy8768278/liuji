package local.packetscope.helper;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.VpnService;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.view.Gravity;
import android.view.View;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** A deep link can display a proposal but cannot grant consent or start a VPN. */
public final class MainActivity extends Activity {
    private static final int NOTIFICATIONS = 10, VPN = 11;
    private static final int INK = 0xff152c32, MUTED = 0xff486369, TEAL = 0xff006f65;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private ConnectivityManager connectivity;
    private LinearLayout page;
    private Pairing pairing;
    private int generation;
    private String lastStatus;
    private boolean permissionPending;

    @Override public void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        connectivity = getSystemService(ConnectivityManager.class);
        ScrollView scroll = new ScrollView(this);
        scroll.setBackgroundColor(0xffedf4f3);
        scroll.setFitsSystemWindows(true);
        page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(dp(24), dp(32), dp(24), dp(32));
        scroll.addView(page);
        setContentView(scroll);
        handle(getIntent());
    }

    @Override protected void onNewIntent(Intent intent) { super.onNewIntent(intent); handle(intent); }

    private void handle(Intent intent) {
        setIntent(new Intent(this, MainActivity.class));
        if (permissionPending) return;
        if (ProxyService.destination != null || !Intent.ACTION_VIEW.equals(intent.getAction())) {
            if (pairing == null) showService();
            return;
        }
        Endpoint endpoint = Endpoint.parse(intent.getDataString());
        intent.setData(null);
        int proposal = ++generation;
        pairing = null;
        if (endpoint == null) { error("接入链接格式无效。"); return; }
        Network wifi = Pairing.currentWifi(connectivity);
        if (wifi == null) {
            error("请连接 Mac 所在的 Wi-Fi。已有 VPN 时无法接入，流迹不会替换其他 VPN。");
            return;
        }
        if (!Pairing.matches(wifi, connectivity, endpoint)) {
            error(endpoint.phone == null ? "手机与 Mac 不在同一网段。请在 Mac 上指定手机的 Wi-Fi IPv4 地址。"
                    : "接入地址无效或与本机 Wi-Fi 不符。请在 Mac 上核对手机当前的 Wi-Fi IPv4 地址。");
            return;
        }
        if (endpoint.phone != null) {
            // Only the user's confirmation may initiate a request outside the Wi-Fi subnet.
            header("确认要连接的 Mac");
            text("Mac  ·  " + endpoint.host + ":" + endpoint.port, 18, TEAL, true);
            text("手机 Wi-Fi  ·  " + endpoint.phone, 17, INK, true);
            text("此链接允许跨网段连接。请核对两端地址，仅在可信网络上确认。确认后助手会向这台 Mac 请求接入信息。", 16, MUTED, false);
            button("确认连接此 Mac", true, v -> {
                if (generation == proposal && !isFinishing()) fetch(endpoint, wifi);
            });
            button("取消", false, v -> cancel());
            return;
        }
        fetch(endpoint, wifi);
    }

    private void fetch(Endpoint endpoint, Network wifi) {
        int request = ++generation;
        header("正在读取接入信息");
        text(endpoint.host + ":" + endpoint.port, 18, TEAL, true);
        button("取消", false, v -> cancel());
        worker.execute(() -> {
            try {
                if (!wifi.equals(Pairing.currentWifi(connectivity)) || !Pairing.matches(wifi, connectivity, endpoint)) {
                    main.post(() -> {
                        if (generation == request) error("Wi-Fi 地址已变化或其他 VPN 正在使用。");
                    });
                    return;
                }
                Pairing result = Pairing.fetch(endpoint, wifi);
                main.post(() -> {
                    if (generation != request || isFinishing()) return;
                    pairing = result;
                    if (valid()) present();
                });
            } catch (Exception e) {
                main.post(() -> {
                    if (generation == request) error("无法获取本次授权。链接可能已使用、过期或 Mac 已停止代理。");
                });
            }
        });
    }

    private void present() {
        header("核对 Mac 后开启代理");
        text("Mac  ·  " + pairing.address(), 17, MUTED, true);
        TextView code = text(pairing.code, 32, TEAL, true);
        code.setGravity(Gravity.CENTER);
        code.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        code.setLetterSpacing(.16f);
        code.setBackground(shape(0xffd4f2e9));
        code.setPadding(0, dp(20), 0, dp(20));
        code.setContentDescription("核对码 " + pairing.code.replaceAll(".", "$0 "));
        text("请与 Mac 上的六位数字核对，仅在可信 Wi-Fi 上使用。", 15, MUTED, false);
        text("支持系统代理的应用将通过这台 Mac 调试。Mac 可以看到明文 HTTP 内容和 HTTPS 连接目标。", 16, INK, false);
        text("流迹会占用系统 VPN，提供临时 HTTP 代理。不会修改 Wi-Fi、安装证书或接管其他流量。可从通知栏随时停止。", 15, MUTED, false);
        CheckBox checked = new CheckBox(this);
        checked.setText("我已核对接入码并信任这台 Mac");
        checked.setTextColor(INK);
        checked.setTextSize(16);
        place(checked);
        Button start = button("授权并开启临时代理", true, v -> {
            if (!permissionPending && checked.isChecked() && valid()) {
                permissionPending = true;
                if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
                    requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATIONS);
                } else requestVpn();
            }
        });
        start.setEnabled(false);
        start.setAlpha(.42f);
        checked.setOnCheckedChangeListener((v, yes) -> {
            start.setEnabled(yes);
            start.setAlpha(yes ? 1f : .42f);
        });
        button("取消接入", false, v -> cancel());
        int request = generation;
        main.postDelayed(() -> {
            if (generation == request && pairing != null) error("确认已超时。");
        }, Math.max(0, pairing.expires - SystemClock.elapsedRealtime()));
    }

    private boolean valid() {
        if (pairing != null && SystemClock.elapsedRealtime() < pairing.expires
                && pairing.onCurrentWifi(connectivity)) return true;
        error("接入已过期、Wi-Fi 已变化或其他 VPN 正在使用。");
        return false;
    }

    private void requestVpn() {
        if (!valid()) return;
        if (!ProxyService.notificationsEnabled(this)) {
            error("需要开启通知以显示代理状态和停止按钮。");
            return;
        }
        try {
            Intent consent = VpnService.prepare(this);
            if (consent != null) startActivityForResult(consent, VPN);
            else start();
        } catch (RuntimeException e) { error("此设备无法请求 VPN 授权。"); }
    }

    @Override public void onRequestPermissionsResult(int request, String[] names, int[] results) {
        super.onRequestPermissionsResult(request, names, results);
        if (request == NOTIFICATIONS && permissionPending) requestVpn();
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == VPN && permissionPending) {
            if (result == RESULT_OK) start();
            else error("你已取消 VPN 授权，代理未启动。");
        }
    }

    private void start() {
        if (!valid()) return;
        ProxyService.start(this, pairing);
        permissionPending = false;
        pairing = null;
        ++generation;
        showService();
    }

    private void showService() {
        main.removeCallbacks(refresh);
        String destination = ProxyService.destination;
        lastStatus = ProxyService.status;
        header(destination == null ? "手机接入" : "临时 HTTP 代理");
        if (destination != null) text("Mac  ·  " + destination, 18, TEAL, true);
        text(lastStatus, 17, INK, false);
        if (destination != null) {
            text("代理占用 VPN。退出调试时请点下方按钮，或从通知栏停止。", 15, MUTED, false);
            button("停止代理", true, v -> ProxyService.stop(this));
            main.postDelayed(refresh, 500);
        } else button("关闭", true, v -> finishAndRemoveTask());
    }

    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            if (!ProxyService.status.equals(lastStatus)) showService();
            else if (ProxyService.destination != null) main.postDelayed(this, 500);
        }
    };

    private void error(String message) {
        pairing = null;
        permissionPending = false;
        ++generation;
        header("未开启代理");
        text(message + " 请返回 Mac 重新扫码。", 16, INK, false);
        button("关闭", true, v -> finishAndRemoveTask());
    }

    private void cancel() {
        ++generation;
        pairing = null;
        permissionPending = false;
        finishAndRemoveTask();
    }

    @Override protected void onDestroy() {
        ++generation;
        pairing = null;
        main.removeCallbacksAndMessages(null);
        worker.shutdownNow();
        super.onDestroy();
    }

    private int dp(int value) { return Math.round(value * getResources().getDisplayMetrics().density); }

    private void header(String title) {
        page.removeAllViews();
        text("流迹   /   Android", 15, TEAL, true);
        text(title, 25, INK, true);
    }

    private void place(View view) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.topMargin = dp(16);
        page.addView(view, params);
    }

    private TextView text(String value, int size, int color, boolean bold) {
        TextView label = new TextView(this);
        label.setText(value);
        label.setTextSize(size);
        label.setTextColor(color);
        label.setLineSpacing(dp(3), 1);
        if (bold) label.setTypeface(Typeface.DEFAULT_BOLD);
        place(label);
        return label;
    }

    private GradientDrawable shape(int color) {
        GradientDrawable shape = new GradientDrawable();
        shape.setColor(color);
        shape.setCornerRadius(dp(12));
        return shape;
    }

    private Button button(String label, boolean primary, View.OnClickListener action) {
        Button result = new Button(this);
        result.setText(label);
        result.setTextSize(16);
        result.setTextColor(primary ? 0xffffffff : TEAL);
        result.setBackground(shape(primary ? TEAL : 0xffffffff));
        result.setMinHeight(dp(52));
        result.setOnClickListener(action);
        result.setFilterTouchesWhenObscured(true);
        place(result);
        return result;
    }
}
