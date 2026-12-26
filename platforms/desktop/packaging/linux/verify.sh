#!/usr/bin/env bash
# Installs the packages in clean containers and checks them; runs on a Linux machine with docker or podman.
#
#   packaging/linux/verify.sh DIST_DIR [image ...]      (default: every image below; `ibus=IMAGE`: with IBus alone)
#   ZT_VERIFY_FROM=OLD_DIST packaging/linux/verify.sh DIST_DIR [image ...]
#                                                       the same, upgrading from the packages in OLD_DIST first
#   packaging/linux/verify.sh DIST_DIR --lint           lintian (Debian 13) and rpmlint (Fedora) only
#   packaging/linux/verify.sh DIST_DIR --typing [BUILD] typing through Fcitx 5 into a Qt application and the
#                                                       settings window, with the installed package and its data
#   packaging/linux/verify.sh DIST_DIR --gui OUT_DIR    the settings window on Xvfb + Mesa lavapipe, screenshot;
#                                                       removal then stops it
#
# For each image: the package and its dependencies install non-interactively; the files land where they should; the
# binary and the addon resolve every library; on Debian/Ubuntu also fcitx5-setup adds ZhuyinType to a running Fcitx 5
# (D-Bus session, no display); removal leaves none of the package's files.  Prints PASS/FAIL per image.
set -euo pipefail
dist=$(realpath "${1:?Usage: verify.sh DIST_DIR [image ...|--lint|--gui OUT_DIR]}"); shift
runtime=${ZT_CONTAINER:-$(command -v podman || command -v docker || true)}
[[ -n $runtime ]] || { echo "verify.sh：需要 docker 或 podman" >&2; exit 1; }
deb=$(ls "$dist"/zhuyintype_*_amd64.deb | tail -1)
rpm=$(ls "$dist"/zhuyintype-*.x86_64.rpm | tail -1)
old_deb= old_rpm= from=()
if [[ -n ${ZT_VERIFY_FROM:-} ]]; then
    from=(-v "$(realpath "$ZT_VERIFY_FROM"):/from:ro")
    old_deb=$(basename "$(ls "$ZT_VERIFY_FROM"/zhuyintype_*_amd64.deb | tail -1)")
    old_rpm=$(basename "$(ls "$ZT_VERIFY_FROM"/zhuyintype-*.x86_64.rpm | tail -1)")
fi
run() { "$runtime" run --rm -v "$dist:/dist:ro" "${from[@]}" -e ZT_DEBIAN_MIRROR "$@"; }
# ZT_DEBIAN_MIRROR (as for build.sh): a nearer mirror for the debian:13 containers.
mirror='if [ -n "${ZT_DEBIAN_MIRROR:-}" ] && [ -f /etc/apt/sources.list.d/debian.sources ]; then
    sed -i "s|^URIs: http://deb.debian.org/debian$|URIs: $ZT_DEBIAN_MIRROR|" /etc/apt/sources.list.d/debian.sources; fi'


# Every file of the package (the same list for both formats, addon path aside), checked after install and removal.
read -r -d '' files_check <<'SH' || true
expect() {
    for path in /usr/bin/zhuyintype /usr/lib/zhuyintype/fcitx5-setup "$addon" \
        /usr/lib/zhuyintype/ibus-setup /usr/lib/zhuyintype/ibus-engine-zhuyintype /usr/share/ibus/component/zhuyintype.xml \
        /usr/share/fcitx5/addon/zhuyintype.conf /usr/share/fcitx5/inputmethod/zhuyintype.conf \
        /usr/share/zhuyintype/data/lexicon.bin /usr/share/zhuyintype/data/channel.bin \
        /usr/share/zhuyintype/data/lm/lm.bin /usr/share/zhuyintype/data/lm_chat/lm.bin \
        /usr/share/zhuyintype/data/manifest.json /usr/share/applications/zhuyintype.desktop \
        /etc/xdg/autostart/zhuyintype.desktop /usr/share/icons/hicolor/48x48/apps/zhuyintype.png \
        /usr/share/licenses/zhuyintype/AGPL-3.0.txt /usr/share/licenses/zhuyintype/Rust-crates.txt; do
        if [ "$1" = present ] && [ ! -e "$path" ]; then echo "FAIL missing $path"; exit 1; fi
    done
}
libraries() {
    # The addon and the IBus engine only where their framework is installed (the package needs one of the two).
    set -- /usr/bin/zhuyintype
    if command -v fcitx5 >/dev/null; then set -- "$@" "$addon"; fi
    if command -v ibus-daemon >/dev/null; then set -- "$@" /usr/lib/zhuyintype/ibus-engine-zhuyintype; fi
    echo "libraries of $*"
    if ldd "$@" | grep 'not found'; then echo "FAIL unresolved libraries"; exit 1; fi
}
leftovers() {
    left=$(for path in $(cat /tmp/files); do [ -e "$path" ] && [ ! -d "$path" ] && echo "$path"; done; \
        for dir in /usr/share/zhuyintype /usr/lib/zhuyintype /usr/share/licenses/zhuyintype /usr/share/doc/zhuyintype \
            /var/cache/zhuyintype; do \
            [ -e "$dir" ] && echo "$dir"; done; true)
    # A Debian conffile stays after `remove` until `purge`; we purge, so nothing may remain.
    if [ -n "$left" ]; then echo "FAIL left behind:"; echo "$left"; exit 1; fi
}
# What the updater leaves (zt_core::update downloads into /var/cache/zhuyintype): removal takes it away too.
downloaded() { mkdir -p /var/cache/zhuyintype && : > /var/cache/zhuyintype/zhuyintype_0.0.0_amd64.deb; }
# An upgrade from OLD (ZT_VERIFY_FROM) keeps an administrator's change to the autostart entry (a conffile).
upgraded() {
    grep -q '^Hidden=true' /etc/xdg/autostart/zhuyintype.desktop || { echo "FAIL autostart change lost on upgrade"; exit 1; }
    sed -i '/^Hidden=true/d' /etc/xdg/autostart/zhuyintype.desktop
}
SH

# fcitx5-setup against a real Fcitx 5 on a private D-Bus session (no display; only the dbus and keyboard addons).
read -r -d '' fcitx_check <<'SH' || true
fcitx_setup() {
    useradd -m tester
    su tester -c 'dbus-run-session -- sh -c "
        fcitx5 -d --disable=all --enable=dbus,keyboard,zhuyintype >/dev/null 2>&1
        for i in \$(seq 50); do busctl --user status org.fcitx.Fcitx5 >/dev/null 2>&1 && break; sleep 0.2; done
        sleep 1
        /usr/lib/zhuyintype/fcitx5-setup status
        /usr/lib/zhuyintype/fcitx5-setup enable
        /usr/lib/zhuyintype/fcitx5-setup status | grep -q profile=added || { echo FAIL profile; exit 1; }
        busctl --user call org.fcitx.Fcitx5 /controller org.fcitx.Fcitx.Controller1 InputMethodGroupInfo s Default
        busctl --user call org.fcitx.Fcitx5 /controller org.fcitx.Fcitx.Controller1 Exit
    "' || { echo "FAIL fcitx5-setup"; exit 1; }
}
SH

# With IBus alone (GNOME's framework): installing brings no Fcitx 5, IBus lists the engine, and ibus-setup adds it
# and keeps the entries that were there.
read -r -d '' ibus_check <<'SH' || true
ibus_setup() {
    if command -v fcitx5 >/dev/null; then echo "FAIL Fcitx 5 was pulled in beside IBus"; exit 1; fi
    id tester >/dev/null 2>&1 || useradd -m tester
    cat > /tmp/ibus-setup-check <<'CHECK'
setup=/usr/lib/zhuyintype/ibus-setup
if [ -n "$XDG_CURRENT_DESKTOP" ]; then gsettings set org.gnome.desktop.input-sources sources "[('xkb', 'us'), ('xkb', 'tw')]"; fi
ibus-daemon --panel disable --config disable --cache none >/dev/null 2>&1 &
for i in $(seq 50); do ibus list-engine >/dev/null 2>&1 && break; sleep 0.2; done
$setup enable && $setup enable || { echo "FAIL enable"; exit 1; } # Twice: added once.
$setup status
$setup status | grep -q sources=added || { echo "FAIL sources"; exit 1; }
$setup status | grep -q engine=loaded || { echo "FAIL engine"; exit 1; }
if [ -n "$XDG_CURRENT_DESKTOP" ]; then
    list=$(gsettings get org.gnome.desktop.input-sources sources)
    [ "$list" = "[('xkb', 'us'), ('xkb', 'tw'), ('ibus', 'zhuyintype')]" ] || { echo "FAIL list $list"; exit 1; }
fi
ibus exit
CHECK
    su tester -c "XDG_CURRENT_DESKTOP=$1 dbus-run-session -- sh /tmp/ibus-setup-check" || { echo "FAIL ibus-setup"; exit 1; }
}
SH

# Ubuntu's and Fedora's desktops: IBus is there before the package.
ibus() {
    local image=$1 setup install
    echo "== $image with IBus"
    case "$image" in
        debian* | ubuntu*)
            setup="$mirror
                apt-get update -qq; apt-get install -y -qq --no-install-recommends ibus dbus-daemon dbus-x11 libglib2.0-bin dconf-gsettings-backend gsettings-desktop-schemas >/dev/null 2>&1"
            install="apt-get install -y -qq --no-install-recommends /dist/$(basename "$deb")" ;;
        *)
            setup="dnf install -y -q --setopt=install_weak_deps=False ibus dbus-daemon dconf gsettings-desktop-schemas util-linux >/dev/null 2>&1"
            install="dnf install -y -q --setopt=install_weak_deps=False /dist/$(basename "$rpm")" ;;
    esac
    run -e DEBIAN_FRONTEND=noninteractive "$image" bash -c "set -e
        $files_check
        $ibus_check
        addon=/none
        $setup
        $install >/tmp/install.log 2>&1 || { tail -30 /tmp/install.log; echo FAIL install; exit 1; }
        libraries
        ibus_setup ubuntu:GNOME
        ibus_setup
        echo PASS $image with IBus"
}

debian() {
    local image=$1
    echo "== $image"
    run -e DEBIAN_FRONTEND=noninteractive "$image" bash -c "set -e
        $files_check
        $fcitx_check
        addon=/usr/lib/x86_64-linux-gnu/fcitx5/libzhuyintype.so
        $mirror
        apt-get update -qq
        if [ -n \"$old_deb\" ]; then
            apt-get install -y -qq --no-install-recommends /from/$old_deb >/tmp/apt.log 2>&1 \
                || { tail -30 /tmp/apt.log; echo FAIL install $old_deb; exit 1; }
            echo Hidden=true >> /etc/xdg/autostart/zhuyintype.desktop
            echo \"upgrading from \$(dpkg-query -W -f='\${Version}' zhuyintype)\"
        fi
        # As the updater installs it (zt_core::update): no terminal, changed conffiles kept.
        apt-get -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold install -y -qq \
            --no-install-recommends /dist/$(basename "$deb") </dev/null >/tmp/apt.log 2>&1 \
            || { tail -30 /tmp/apt.log; echo FAIL install; exit 1; }
        [ -z \"$old_deb\" ] || upgraded
        dpkg -L zhuyintype > /tmp/files
        echo \"installed: \$(dpkg-query -W -f='\${Version} \${Installed-Size} KiB' zhuyintype)\"
        expect present; libraries
        apt-get install -y -qq --no-install-recommends dbus-daemon systemd >/dev/null 2>&1 || apt-get install -y -qq dbus systemd >/dev/null
        fcitx_setup
        downloaded
        apt-get purge -y -qq zhuyintype >/dev/null
        leftovers
        echo PASS $image"
}

redhat() {
    local image=$1 install remove
    echo "== $image"
    local old=
    if [[ $image == *suse* ]]; then
        install="zypper --non-interactive --quiet install --allow-unsigned-rpm --no-recommends"
        remove="zypper --non-interactive --quiet remove zhuyintype"
    else
        install="dnf install -y -q --setopt=install_weak_deps=False"
        remove="dnf remove -y -q zhuyintype"
    fi
    if [[ -n $old_rpm ]]; then
        old="$install /from/$old_rpm >/tmp/install.log 2>&1 || [ \$? = 107 ]
            echo Hidden=true >> /etc/xdg/autostart/zhuyintype.desktop
            echo \"upgrading from \$(rpm -q --qf '%{VERSION}' zhuyintype)\""
    fi
    install="$install /dist/$(basename "$rpm")"
    run "$image" bash -c "set -e
        $files_check
        addon=/usr/lib64/fcitx5/libzhuyintype.so
        $old
        # zypper ends with 107 when another package's scriptlet fails in a container (systemd, dbus-broker); the
        # transaction is complete, and the checks below decide.
        status=0; $install >/tmp/install.log 2>&1 || status=\$?
        if [ \$status = 107 ]; then echo \"note: \$(grep -iE 'scriptlet|%post' /tmp/install.log | head -3)\"
        elif [ \$status != 0 ]; then tail -30 /tmp/install.log; echo FAIL install; exit 1; fi
        rpm -q zhuyintype >/dev/null || { tail -30 /tmp/install.log; echo FAIL install; exit 1; }
        rpm -ql zhuyintype > /tmp/files
        echo \"installed: \$(rpm -q --qf '%{VERSION}-%{RELEASE} %{SIZE} bytes' zhuyintype)\"
        expect present; libraries
        [ -z \"$old_rpm\" ] || upgraded
        downloaded
        $remove >/tmp/remove.log 2>&1 || { tail -30 /tmp/remove.log; echo FAIL remove; exit 1; }
        leftovers
        echo PASS $image"
}

lint() {
    echo "== lintian (debian:13)"
    run debian:13 bash -c "$mirror
        apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq lintian >/dev/null \
        && lintian --info --display-info /dist/$(basename "$deb") || true"
    echo "== rpmlint (fedora:latest)"
    run fedora:latest bash -c "dnf install -y -q rpmlint >/dev/null && rpmlint /dist/$(basename "$rpm") || true"
}

gui() {
    local out=$1
    mkdir -p "$out"
    echo "== settings window (debian:13, Xvfb, lavapipe)"
    "$runtime" run --rm -e ZT_DEBIAN_MIRROR -v "$dist:/dist:ro" -v "$(realpath "$out"):/out" -e OWNER="$(id -u):$(id -g)" \
        -e DEBIAN_FRONTEND=noninteractive debian:13 bash -c "set -eo pipefail
        $mirror
        apt-get update -qq
        apt-get install -y -qq /dist/$(basename "$deb") xvfb xdotool imagemagick mesa-vulkan-drivers >/dev/null 2>&1
        Xvfb :9 -ac -screen 0 1400x1000x24 -nolisten tcp >/dev/null 2>&1 & sleep 1
        export DISPLAY=:9 VK_ICD_FILENAMES=\$(ls /usr/share/vulkan/icd.d/lvp_icd*.json | head -1)
        zhuyintype > /tmp/app.log 2>&1 & app=\$!
        for i in \$(seq 50); do win=\$(xdotool search --pid \$app 2>/dev/null | tail -1 || true); [ -n \"\$win\" ] && break; sleep 0.2; done
        sleep 2
        import -window root /out/settings.png && chown \$OWNER /out/settings.png
        echo \"window: \${win:-none}\"; tail -5 /tmp/app.log
        [ -n \"\$win\" ] || { echo FAIL gui; exit 1; }
        # Removal stops the running app (scripts/preremove.sh).
        apt-get purge -y -qq zhuyintype >/dev/null
        for i in \$(seq 25); do kill -0 \$app 2>/dev/null || break; sleep 0.2; done
        if kill -0 \$app 2>/dev/null; then echo FAIL still running after removal; exit 1; fi
        echo PASS gui"
}

# Real typing: the installed package (its /usr/bin/zhuyintype, addon and engine data) under Xvfb with Fcitx 5 and
# the Qt probe application of platforms/linux/tests, built by `scripts/build.sh linux --test` in the Debian 13
# tester image (so only debian:13 runs it).
typing() {
    local build tests
    build=$(realpath "$1")
    tests=$(cd "$(dirname "$0")/../../../linux" && pwd)
    [[ -x $build/fcitx-delivery-probe ]] || { echo "verify.sh：$build 沒有 fcitx-delivery-probe（先執行 build.sh linux --test）" >&2; exit 1; }
    echo "== typing through Fcitx 5 (debian:13, installed package, real data)"
    "$runtime" run --rm --init -e ZT_DEBIAN_MIRROR -v "$dist:/dist:ro" -v "$build:/build:ro" -v "$tests:/linux:ro" \
        -e DEBIAN_FRONTEND=noninteractive debian:13 bash -c "set -eo pipefail
        $mirror
        apt-get update -qq
        apt-get install -y -qq --no-install-recommends /dist/$(basename "$deb") fcitx5-frontend-qt6 libqt6widgets6 \
            fcitx5-frontend-gtk3 libgtk-3-0t64 \
            xvfb xauth xdotool x11-utils dbus-x11 dbus-daemon mesa-vulkan-drivers fonts-noto-cjk procps >/dev/null 2>&1
        useradd -m tester
        su tester -c 'cd /tmp && LANG=C.UTF-8 ZT_DELIVERY_INSTALLED=1 ZT_DELIVERY_REAL_DATA=1 ZT_REQUIRE_HOST=1 \
            bash /linux/tests/delivery.sh /build /usr/bin/zhuyintype' 2>&1 | grep -vE '^[IDW]20|^E20.*portal'
        su tester -c 'cd /tmp && LANG=C.UTF-8 ZT_DELIVERY_INSTALLED=1 ZT_DELIVERY_REAL_DATA=1 ZT_DELIVERY_SELF_HOST=1 \
            ZT_REQUIRE_HOST=1 bash /linux/tests/delivery.sh /build /usr/bin/zhuyintype' 2>&1 | grep -vE '^[IDW]20|^E20.*portal'
        # Focus leaving mid-composition, in Qt and GTK 3 (the four-word fixture: the probes expect its candidates).
        su tester -c 'cd /tmp && LANG=C.UTF-8 ZT_DELIVERY_INSTALLED=1 ZT_DELIVERY_FOCUS=1 ZT_REQUIRE_HOST=1 \
            bash /linux/tests/delivery.sh /build /usr/bin/zhuyintype' 2>&1 | grep -vE '^[IDW]20|^E20.*portal'
        su tester -c 'cd /tmp && LANG=C.UTF-8 ZT_DELIVERY_INSTALLED=1 ZT_DELIVERY_GTK=1 ZT_REQUIRE_HOST=1 \
            bash /linux/tests/delivery.sh /build /usr/bin/zhuyintype' 2>&1 | grep -vE '^[IDW]20|^E20.*portal'"
}

case "${1:-}" in
    --lint) lint; exit ;;
    --gui) gui "${2:?output directory}"; exit ;;
    --typing) typing "${2:-${CARGO_TARGET_DIR:-$(dirname "$0")/../../target}/builder-debian13/fcitx5-debug}"; exit ;;
esac
images=("$@")
[[ ${#images[@]} -gt 0 ]] || images=(debian:13 ubuntu:24.04 ubuntu:26.04 fedora:latest opensuse/tumbleweed ibus=ubuntu:24.04 ibus=ubuntu:26.04 ibus=fedora:latest)
# Each image is a container of its own: they run at the same time, and their output is printed in order.
logs=$(mktemp -d)
trap 'rm -rf "$logs"' EXIT
pids=()
for index in "${!images[@]}"; do
    image=${images[$index]}
    case "$image" in
        ibus=*) ibus "${image#ibus=}" ;;
        debian* | ubuntu*) debian "$image" ;;
        *) redhat "$image" ;;
    esac > "$logs/$index" 2>&1 &
    pids+=($!)
done
status=0
for index in "${!images[@]}"; do
    wait "${pids[$index]}" || { status=1; echo "FAIL ${images[$index]}" >> "$logs/$index"; }
    cat "$logs/$index"
done
exit $status
