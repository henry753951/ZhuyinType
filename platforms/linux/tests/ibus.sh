#!/usr/bin/env bash
set -euo pipefail

# Typing through IBus: a private D-Bus session, display, ibus-daemon and personal data; the engine under test is the
# build's (ZT_DELIVERY_INSTALLED=1: the installed package's).  No change to the desktop's running IBus.
#   ibus.sh BUILD_DIRECTORY HOST delivery|focus|gtk|panel
# Skipped (exit 77) while the host is missing, unless ZT_REQUIRE_HOST=1.
build=$(realpath "${1:?Usage: ibus.sh BUILD_DIRECTORY HOST TEST}")
host=${2:?Host executable required}
name=${3:?Test required}
skip() {
    echo "SKIP: $1" >&2
    [[ ${ZT_REQUIRE_HOST:-0} == 1 ]] && exit 1
    exit 77
}
[[ -x $host ]] || skip "host $host is not built"
host=$(realpath "$host")
if [[ ${ZT_DELIVERY_SESSION:-0} != 1 ]]; then
    exec xvfb-run -a dbus-run-session -- env ZT_DELIVERY_SESSION=1 bash "$0" "$build" "$host" "$name"
fi
work=$(mktemp -d)
daemon=
host_pid=
cleanup() {
    status=$?
    if [[ -n $daemon ]]; then kill "$daemon" 2>/dev/null || true; wait "$daemon" 2>/dev/null || true; fi
    if [[ -n $host_pid ]]; then kill "$host_pid" 2>/dev/null || true; wait "$host_pid" 2>/dev/null || true; fi
    if [[ $status != 0 && $status != 77 ]]; then tail -n 40 "$work/ibus.log" "$work/host.log"; fi
    rm -rf "$work"
}
trap cleanup EXIT
export XDG_CONFIG_HOME="$work/config" XDG_DATA_HOME="$work/share" XDG_CACHE_HOME="$work/cache"
export GSETTINGS_BACKEND=memory GTK_IM_MODULE=ibus QT_IM_MODULE=ibus XMODIFIERS=@im=ibus QT_QPA_PLATFORM=xcb
export ZT_IME_SOCKET="$work/ime-v1" ZT_PROBE_IBUS=1
mkdir -p "$XDG_CONFIG_HOME/zhuyintype" "$XDG_DATA_HOME" "$XDG_CACHE_HOME" "$work/component" "$work/assets"
export IBUS_COMPONENT_PATH=/usr/share/ibus/component
if [[ ${ZT_DELIVERY_INSTALLED:-0} != 1 ]]; then
    sed "s|<exec>.*</exec>|<exec>$build/ibus-engine-zhuyintype --ibus</exec>|" "$build/zhuyintype-ibus.xml" > "$work/component/zhuyintype.xml"
    export IBUS_COMPONENT_PATH="$work/component"
fi
if [[ $name == panel ]]; then export ZT_IBUS_PANEL=1; fi
ibus-daemon --panel disable --config disable --emoji-extension disable --cache none --xim > "$work/ibus.log" 2>&1 &
daemon=$!
for ((attempt=0; attempt<50; ++attempt)); do
    ibus list-engine 2>/dev/null | grep -q zhuyintype && break
    kill -0 "$daemon" 2>/dev/null || exit 1
    sleep 0.1
done
cat > "$work/assets/lexicon.tsv" <<'LEXICON'
ㄋㄧˇ	你	-3
ㄋㄧˇ	妳	-4
ㄏㄠˇ	好	-3
ㄋㄧˇ ㄏㄠˇ	你好	-2
LEXICON
printf '{"wordActionHintCount": 5}\n' > "$XDG_CONFIG_HOME/zhuyintype/settings.json"
lexicon=(--lexicon "$work/assets/lexicon.tsv")
if [[ ${ZT_DELIVERY_REAL_DATA:-0} == 1 ]]; then lexicon=(); fi
"$host" --background --ime-socket "$ZT_IME_SOCKET" "${lexicon[@]}" > "$work/host.log" 2>&1 &
host_pid=$!
export ZT_DELIVERY_HOST_PID="$host_pid"
for ((attempt=0; attempt<100; ++attempt)); do
    [[ -S $ZT_IME_SOCKET ]] && break
    kill -0 "$host_pid" 2>/dev/null || break
    sleep 0.05
done
[[ -S $ZT_IME_SOCKET ]] || skip "host does not serve the broker at --ime-socket"
case "$name" in
    delivery) "$build/fcitx-delivery-probe" ;;
    focus) "$build/fcitx-focus-probe" ;;
    gtk) "$build/fcitx-gtk-focus-probe" ;;
    panel) "$build/ibus-panel-probe" ;;
    *) echo "ibus.sh: unknown test $name" >&2; exit 2 ;;
esac
