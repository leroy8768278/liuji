#!/system/bin/sh
# Run only through an authorized, non-PTY adb shell. The control pipe is
# delivered directly to the relay. No credentials enter shell variables.
umask 077
dir=${0%/*}
id=${dir#/data/local/tmp/liuji-}
case "$id" in ''|*[!a-f0-9]*) exit 1 ;; esac
[ "${#id}" = 32 ] && [ "$0" = "/data/local/tmp/liuji-$id/session.sh" ] &&
    [ -d "$dir" ] && [ ! -L "$dir" ] || exit 1

relay=
owned=
original=
failure=
fail() { failure=$1; exit 1; }
valid_port() {
    case "$1" in ''|0*|*[!0-9]*) return 1 ;; esac
    [ "${#1}" -le 5 ] && [ "$1" -ge 1024 ] && [ "$1" -le 65535 ]
}

get() { settings get global "$1" </dev/null 2>/dev/null; }
put() { settings put global http_proxy "$1" </dev/null >/dev/null 2>&1; }
snapshot() {
    host=$(get global_http_proxy_host) && number=$(get global_http_proxy_port) &&
    excluded=$(get global_http_proxy_exclusion_list) && pac=$(get global_proxy_pac_url) &&
    legacy=$(get http_proxy)
}
empty() { [ "$1" = null ] || [ -z "$1" ]; }
unused() {
    empty "$host" && { [ "$number" = null ] || [ "$number" = 0 ]; } &&
    empty "$excluded" && empty "$pac"
}
mine() {
    [ "$legacy" = "$owned" ] && [ "$host" = 127.0.0.1 ] && [ "$number" = "$port" ] &&
    empty "$excluded" && empty "$pac"
}

# Changes to http_proxy are applied asynchronously to the other global keys.
await_state() {
    tries=0
    while [ "$tries" -lt 6 ]; do
        snapshot || return 1
        if [ "$1" = active ]; then
            mine && return 0
            [ "$legacy" = "$owned" ] || return 1
        else
            [ "$legacy" = :0 ] || return 1
            unused && return 0
        fi
        tries=$((tries + 1))
        sleep 0.1
    done
    return 1
}

remove_if_new() {
    [ "$2" = null ] && [ "$3" != null ] || return 0
    [ "$(get "$1")" = "$3" ] || return 1
    settings delete global "$1" </dev/null >/dev/null 2>&1 && [ "$(get "$1")" = null ]
}

restore() {
    snapshot || return 1
    # Another app or the user may have replaced our proxy. Never override it.
    [ "$legacy" = "$owned" ] || return 0
    mine || unused || return 0
    put :0 && await_state clear || return 1
    remove_if_new global_http_proxy_host "$old_host" "$host" &&
    remove_if_new global_http_proxy_port "$old_number" "$number" &&
    remove_if_new global_http_proxy_exclusion_list "$old_excluded" "$excluded" &&
    remove_if_new global_proxy_pac_url "$old_pac" "$pac" &&
    remove_if_new http_proxy "$original" :0
}

finish() {
    trap - EXIT
    trap '' HUP INT TERM PIPE
    if [ -n "$relay" ]; then
        kill "$relay" 2>/dev/null
        wait "$relay" 2>/dev/null
    fi
    if [ -n "$owned" ]; then
        restore || failure=RESTORE
    fi
    if ! (rm -f "$dir/relay.apk" "$dir/session.sh" && rmdir "$dir") 2>/dev/null; then
        failure=${failure:-CLEANUP}
    fi
    if [ -n "$failure" ]; then printf 'ERROR %s\n' "$failure"; exit 1; fi
    printf 'RESTORED\n'
    exit 0
}
trap finish EXIT
trap 'exit 1' HUP INT TERM PIPE

if [ "$#" != 0 ]; then
    [ "$#" = 3 ] && [ "$1" = restore ] && valid_port "$2" || fail ARGUMENTS
    case "$3" in null|:0) ;; *) fail ARGUMENTS ;; esac
    port=$2
    original=$3
    # After an interrupted session only the original legacy value is known.
    old_host=$original old_number=$original old_excluded=$original old_pac=$original
    owned=127.0.0.1:$port
    exit 0
fi

# Android mksh co-process. The relay watches stdin for STOP or USB EOF and
# closes its sockets. The parent waits for that process, including on errors.
exec 3<&0 </dev/null
CLASSPATH="$dir/relay.apk" app_process /system/bin local.packetscope.helper.UsbRelay <&3 3<&- 2>/dev/null |&
relay=$!
exec 3<&-
read -r -p marker port extra && [ "$marker" = READY ] && [ -z "$extra" ] &&
    valid_port "$port" || fail RELAY
snapshot || fail SETTINGS
case "$legacy" in null|:0) ;; *) fail EXISTING_PROXY ;; esac
unused || fail EXISTING_PROXY
original=$legacy
old_host=$host old_number=$number old_excluded=$excluded old_pac=$pac
printf 'PREPARE %s %s\n' "$port" "$original" || fail PIPE
kill -0 "$relay" 2>/dev/null && [ "$(get http_proxy)" = "$original" ] || fail SETTINGS
owned=127.0.0.1:$port
put "$owned" && await_state active || fail SETTINGS
printf 'READY %s\n' "$port" || fail PIPE
wait "$relay"
relay=
