#!/bin/bash
# Offline build using the local Android SDK. This is a per-Mac development signature.
set -euo pipefail
umask 077
cd "$(dirname "$0")"
sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
bt="$sdk/build-tools/35.0.0"
platform="$sdk/platforms/android-35/android.jar"
if [[ -z "${JAVA_HOME:-}" && -d '/Applications/Android Studio.app/Contents/jbr/Contents/Home' ]]; then
    export JAVA_HOME='/Applications/Android Studio.app/Contents/jbr/Contents/Home'
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
if [[ ! -f "$platform" || ! -x "$bt/aapt2" ]]; then
    echo '需要 Android SDK Platform 35 和 Build Tools 35.0.0。' >&2
    exit 1
fi
mkdir -p build
out=$(mktemp -d "$PWD/build/.tmp.XXXXXX")
trap 'rm -r "$out"' EXIT
mkdir "$out/classes" "$out/dex" "$out/java"
"$bt/aapt2" compile --dir res -o "$out/res.zip"
"$bt/aapt2" link --java "$out/java" -o "$out/code.apk" --manifest AndroidManifest.xml -I "$platform" "$out/res.zip"
javac -encoding UTF-8 -source 8 -target 8 -bootclasspath "$platform:$bt/core-lambda-stubs.jar" \
    -d "$out/classes" "$out/java/local/packetscope/helper/R.java" src/local/packetscope/helper/*.java
jar cf "$out/helper.jar" -C "$out/classes" .
"$bt/d8" --release --min-api 29 --lib "$platform" --output "$out/dex" "$out/helper.jar"
zip -qj "$out/code.apk" "$out/dex/classes.dex"
"$bt/zipalign" 4 "$out/code.apk" "$out/aligned.apk"

# Never place signing credentials or passwords in source, arguments or logs.
keys="$HOME/.android/liuji-helper"
mkdir -p "$keys"
[[ -O "$keys" && ! -L "$keys" ]] || { echo '签名目录所有者或类型不正确。' >&2; exit 1; }
chmod 700 "$keys"
keystore="$keys/development.p12"
passfile="$keys/password"
if [[ ! -e "$keystore" && ! -e "$passfile" ]]; then
    ( set -C; openssl rand -hex 32 > "$passfile" )
    keytool -genkeypair -alias liuji -storetype PKCS12 -keystore "$keystore" \
        -storepass:file "$passfile" -keyalg RSA -keysize 3072 -validity 10000 \
        -dname 'CN=Liuji Local Development'
fi
for file in "$keystore" "$passfile"; do
    [[ -O "$file" && ! -L "$file" && -f "$file" ]] || { echo '缺少本机开发签名或权限异常。' >&2; exit 1; }
    chmod 600 "$file"
done
"$bt/apksigner" sign --ks "$keystore" --ks-key-alias liuji --ks-pass "file:$passfile" \
    --v4-signing-enabled false --out "$out/signed.apk" "$out/aligned.apk"
"$bt/apksigner" verify --verbose --print-certs "$out/signed.apk"
mv "$out/signed.apk" build/Liuji-Android.apk
shasum -a 256 build/Liuji-Android.apk
