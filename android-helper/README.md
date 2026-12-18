# 流迹接入 · Android 助手

适用于 Android 10 及以上的普通设备。流迹通过 [Android VPN 授权](https://developer.android.com/develop/connectivity/vpn) 临时向支持系统 HTTP 代理的应用提供本机代理，保留原 Wi-Fi 设置。部分应用会忽略[系统代理建议](https://developer.android.com/reference/android/net/VpnService.Builder#setHttpProxy(android.net.ProxyInfo))。助手不安装证书，不设置 DNS，不添加默认路由。

## 使用

1. 让 Mac 和手机连接到允许互访的可信内网，在 Mac 上生成接入码。跨子网时流迹会自动识别手机 IP，扫码一次即可。用手机相机扫码并在支持 Android Intent 的浏览器中打开，核对数字后在 Mac 上确认。
2. 首次使用可在配对页下载本机开发签名的 APK。将文件 SHA-256 与 Mac 显示的值核对，一致后再安装。请遵守设备管理要求。
3. 回到配对页点击「打开流迹助手」。跨子网或已指定手机 IP 时，请先核对助手显示的 Mac 和手机地址，再点「确认连接此 Mac」。助手随后才会请求接入信息。检查 Mac 地址和六位核对码，勾选确认后点击「授权并开启临时代理」。按系统提示允许通知及 VPN。发现其他 VPN 正在使用时，助手将拒绝接入。
4. 结束时在助手或通知栏点击「停止代理」。断开原 Wi-Fi、撤销 VPN 权限或检测到 Mac 代理不可用后，助手也会停止。链接只可领取一次，取消、过期或重连时请在 Mac 上重新生成接入码。

## 数据范围和权限

- 助手在当前 Wi-Fi 内与已核对的 Mac 直连。配对与调试代理使用 HTTP，故仅建议在可信网络调试有权访问的应用。Mac 可看到明文请求与响应，以及 HTTPS 隧道的目标。
- 跨子网时，Mac 自动在助手链接中指定本次扫码的手机 IP。两端须在同一私网地址块内（10/8、172.16/12 或 192.168/16），且手机地址与当前 Wi-Fi 接口完全匹配。指定的地址发生变化时助手会停止代理。
- 互联网和网络状态权限用于核对地址、获取本次参数并通过该 Wi-Fi 连接 Mac。助手仅接受私有 IPv4 地址，禁止重定向，核对返回地址与端口。会话凭据只在内存中保存。
- 通知和前台服务权限用于显示调试状态并提供停止按钮。VPN 启动后，助手检查系统是否采用此次代理，失败即关闭。它不支持始终开启的 VPN，不会在重启后自动恢复。
- 本地转发器仅监听随机的回环端口，向已配对 Mac 提交本次认证。助手不会记录流量。Mac 端的采集与保存设置由流迹管理。

## 本地构建和验证

在本目录执行以下命令。需要 Android SDK Platform 35、Build Tools 35.0.0 和 JDK 17 或 21。脚本默认查找 macOS 的 Android Studio JBR 和 `~/Library/Android/sdk`，也可设置 `JAVA_HOME` 及 `ANDROID_HOME`。构建过程无需联网。

```sh
./tests/test-pairing.sh
./tests/test-local-proxy.sh
./build.sh
```

输出为 `build/Liuji-Android.apk`，包名 `local.packetscope.helper`。脚本在本机用户目录 `~/.android/liuji-helper/` 生成并复用开发签名，目录权限为 700，密钥和密码文件权限为 600。请勿共享或提交这些文件。每次打包以脚本输出的 APK 摘要为准，更新同一应用需保留原签名。

测试仅用本机回环网络，覆盖链接、地址和网段验证、认证状态检查、HTTP 与 CONNECT 转发及停止。设备授权弹窗、各厂商对代理的支持和网络切换需要真机验证。
