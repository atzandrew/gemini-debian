#!/usr/bin/env bash
# mmdebstrap --customize-hook: runs as root in the build container,
# OUTSIDE the chroot, with the finished rootfs path as $1.
set -euo pipefail
R=$1
source /work/config.env
S=/work/build/stage
B=/work/build/bundle
KVER=$(cat "$S/kver")
in_chroot() { chroot "$R" "$@"; }

echo "    customize: kernel $KVER modules + firmware"
mkdir -p "$R/usr/lib/modules" "$R/usr/lib/firmware"
cp -r --no-preserve=ownership "$S/modules/$KVER" "$R/usr/lib/modules/"
cp -r --no-preserve=ownership "$S/firmware/." "$R/usr/lib/firmware/"
in_chroot depmod -a "$KVER"

# ---- packages added after part 2 (packages/extra.list) --------------------
# Installed here from the part-2 baseline so the exact .debs it needed
# (packages + any missing dependencies) can also go into the update bundle
# for a running Gemini with no network.
# Lists per device: EXTRA_LISTS / DESKTOP_LISTS in config.env and
# devices/<name>.env.
EXTRA=$(for l in ${EXTRA_LISTS:-}; do sed -e 's/#.*//' "/work/packages/$l"; done | xargs)
mkdir -p "$B/debs"
if [ -n "$EXTRA" ]; then
    echo "    customize: extra packages: $EXTRA"
    rcbak=""
    if [ -e "$R/etc/resolv.conf" ] || [ -L "$R/etc/resolv.conf" ]; then
        mv "$R/etc/resolv.conf" "$R/etc/resolv.conf.gemini-bak"; rcbak=1
    fi
    cp /etc/resolv.conf "$R/etc/resolv.conf"
    printf '#!/bin/sh\nexit 101\n' > "$R/usr/sbin/policy-rc.d"; chmod 755 "$R/usr/sbin/policy-rc.d"
    # apt pins from the overlay must be in place BEFORE the installs (e.g.
    # no partitionmanager, which Plasma recommends); apply-files installs
    # the same files again later.
    if [ -d /work/overlay/etc/apt/preferences.d ]; then
        install -d "$R/etc/apt/preferences.d"
        install -m 644 /work/overlay/etc/apt/preferences.d/* "$R/etc/apt/preferences.d/"
    fi
    # Cosmo: Mozilla's repository (current Firefox) and its pin, also
    # before the installs.
    if [ "$DEVICE" = cosmo ]; then
        for d in keyrings sources.list.d preferences.d; do
            install -d "$R/etc/apt/$d"
            install -m 644 /work/overlay-cosmo/etc/apt/$d/* "$R/etc/apt/$d/"
        done
    fi
    # Gemini 6.18: Mozilla's repository only (no backports pins).
    if [ "$DEVICE" = gemini618 ]; then
        install -D -m 644 /work/overlay-cosmo/etc/apt/keyrings/packages.mozilla.org.asc "$R/etc/apt/keyrings/packages.mozilla.org.asc"
        install -D -m 644 /work/overlay-cosmo/etc/apt/sources.list.d/mozilla.sources "$R/etc/apt/sources.list.d/mozilla.sources"
        install -D -m 644 /work/overlay-cosmo/etc/apt/preferences.d/mozilla "$R/etc/apt/preferences.d/mozilla"
    fi
    # Astro: the same trixie-backports Mesa as the Cosmo (pin), and
    # Mozilla's repository (current Firefox, as the Cosmo).
    if [ "$DEVICE" = astro ]; then
        for d in keyrings sources.list.d preferences.d; do
            install -d "$R/etc/apt/$d"
            install -m 644 /work/overlay-astro/etc/apt/$d/* "$R/etc/apt/$d/"
        done
    fi
    export DEBIAN_FRONTEND=noninteractive
    in_chroot apt-get clean
    in_chroot apt-get update -qq
    if [ "$DEVICE" = astro ]; then
        MESA=$(in_chroot dpkg-query -W -f '${Package} ${Status} ${source:Package}\n' 2>/dev/null | awk '$4=="installed" && $5=="mesa" {print $1}' | xargs)
        if [ -n "$MESA" ]; then
            echo "    customize: Mesa from trixie-backports: $MESA"
            # shellcheck disable=SC2086
            in_chroot apt-get install -y -q --no-install-recommends $MESA
        fi
    fi
    if [ "$DEVICE" = cosmo ]; then
        MESA=$(in_chroot dpkg-query -W -f '${Package} ${Status} ${source:Package}\n' 2>/dev/null | awk '$4=="installed" && $5=="mesa" {print $1}' | xargs)
        if [ -n "$MESA" ]; then
            echo "    customize: Mesa from trixie-backports: $MESA"
            # shellcheck disable=SC2086
            in_chroot apt-get install -y -q --no-install-recommends $MESA
        fi
        PW=$(in_chroot dpkg-query -W -f '${Package} ${Status} ${source:Package}\n' 2>/dev/null | awk '$4=="installed" && ($5=="pipewire" || $5=="wireplumber") {print $1}' | xargs)
        if [ -n "$PW" ]; then
            echo "    customize: PipeWire/WirePlumber from trixie-backports: $PW"
            # shellcheck disable=SC2086
            in_chroot apt-get install -y -q --no-install-recommends $PW
        fi
        # Front camera: the Cosmo libcamera build (staged by build-rootfs.sh).
        if compgen -G "$S/libcamera/*.deb" >/dev/null; then
            mkdir -p "$R/tmp/cosmo-libcamera"
            cp "$S"/libcamera/*.deb "$R/tmp/cosmo-libcamera/"
            echo "    customize: Cosmo libcamera: $(ls "$S/libcamera" | xargs)"
            in_chroot sh -c 'apt-get install -y -q --no-install-recommends /tmp/cosmo-libcamera/*.deb'
            rm -rf "$R/tmp/cosmo-libcamera"
        fi
    fi
    # shellcheck disable=SC2086
    in_chroot apt-get install -y -q --no-install-recommends --download-only $EXTRA
    cp "$R"/var/cache/apt/archives/*.deb "$B/debs/" 2>/dev/null || true
    # shellcheck disable=SC2086
    in_chroot apt-get install -y -q --no-install-recommends $EXTRA
    # ---- desktop (packages/desktop.list): WITH Recommends, as installed
    # by hand on the tested device (Plasma needs its recommended pieces,
    # e.g. plasma-pa = the volume applet + Sound settings page). Explicit
    # --install-recommends: the mmdebstrap chroot does not install them by
    # default (2026-10-04 image came up without plasma-pa).
    DESKTOP=$(for l in ${DESKTOP_LISTS:-}; do sed -e 's/#.*//' "/work/packages/$l"; done | xargs)
    if [ -n "$DESKTOP" ]; then
        echo "    customize: desktop packages (with recommends): $DESKTOP"
        # shellcheck disable=SC2086
        in_chroot apt-get install -y -q --install-recommends --download-only $DESKTOP
        cp "$R"/var/cache/apt/archives/*.deb "$B/debs/" 2>/dev/null || true
        # shellcheck disable=SC2086
        in_chroot apt-get install -y -q --install-recommends $DESKTOP
    fi
    in_chroot apt-get clean
    echo "      bundle debs: $(ls "$B/debs" | wc -l)"
    rm -f "$R/usr/sbin/policy-rc.d" "$R/etc/resolv.conf"
    [ -z "$rcbak" ] || mv "$R/etc/resolv.conf.gemini-bak" "$R/etc/resolv.conf"
fi

# ---- Gemini Mesa (optional: present after bin/build-mesa.sh) -------------
if [ "$DEVICE" = gemini ] && compgen -G "/work/out/mesa/*.deb" >/dev/null; then
    echo "    customize: Gemini Mesa ($(ls /work/out/mesa/*.deb | wc -l) debs built)"
    mkdir -p "$R/tmp/gemini-mesa"
    cp /work/out/mesa/*.deb /work/bin/mesa-upgrade.sh "$R/tmp/gemini-mesa/"
    in_chroot bash /tmp/gemini-mesa/mesa-upgrade.sh /tmp/gemini-mesa
    rm -rf "$R/tmp/gemini-mesa"
fi

# Astro/Cosmo: the built Mesa (out/mesa-astro) is the installed one.
mesa_built_check() {
    compgen -G "/work/out/mesa-astro/mesa-libgallium_*.deb" >/dev/null || return 0
    local want; want=$(dpkg-deb -f /work/out/mesa-astro/mesa-libgallium_*.deb Version)
    [ "$(in_chroot dpkg-query -W -f '${Version}' mesa-libgallium)" = "$want" ] || { echo "!! Mesa $want built but not installed"; exit 1; }
}

# ---- Astro/Cosmo Mesa (present after bin/build-mesa-astro.sh) -----------
# trixie-backports Mesa + the gemini-debian panfrost patches (+astro5), held.
if { [ "$DEVICE" = astro ] || [ "$DEVICE" = cosmo ]; } && compgen -G "/work/out/mesa-astro/*.deb" >/dev/null; then
    echo "    customize: $DEVICE Mesa ($(ls /work/out/mesa-astro/*.deb | wc -l) debs built)"
    mkdir -p "$R/tmp/astro-mesa"
    cp /work/out/mesa-astro/*.deb /work/bin/mesa-upgrade.sh "$R/tmp/astro-mesa/"
    in_chroot bash /tmp/astro-mesa/mesa-upgrade.sh /tmp/astro-mesa
    rm -rf "$R/tmp/astro-mesa"
fi

# Cosmo: Flathub for Discover and the flatpak command (system-wide; the
# .flatpakrepo file carries the key, so no network is needed here).
if [ "$DEVICE" = cosmo ] || [ "$DEVICE" = gemini618 ]; then
    echo "    customize: Flathub remote"
    install -D -m 644 /work/overlay-cosmo/usr/share/gemini/flathub.flatpakrepo "$R/usr/share/gemini/flathub.flatpakrepo"
    in_chroot flatpak remote-add --system --if-not-exists flathub /usr/share/gemini/flathub.flatpakrepo
fi

# New accounts get scale 2.25 from /etc/skel (at exactly 2, Kickoff's first
# open loops). The login screen and the first-boot setup account keep 2:
# Calamares' pages do not fit at 2.25, and neither uses the launcher.
scale2() {
    sed -i 's/"scale": 2.25,/"scale": 2,/' "$1"
    grep -q '"scale": 2,' "$1" || { echo "!! scale 2 not set in $1"; exit 1; }
}

echo "    customize: gemini files + services"
bash /work/bin/apply-files.sh "$R" "$S/files"
if [ "$DEVICE" = cosmo ] || [ "$DEVICE" = gemini618 ]; then
    # SDDM's KWin: the same rotation and scale as the desktop default.
    SH=$(in_chroot getent passwd sddm | cut -d: -f6)
    [ -n "$SH" ] || { echo "!! no sddm user"; exit 1; }
    install -d -m 755 "$R$SH/.config"
    install -m 644 "$R/etc/skel/.config/kwinoutputconfig.json" "$R/etc/skel/.config/kwinrc" "$R$SH/.config/"
    scale2 "$R$SH/.config/kwinoutputconfig.json"
    in_chroot chown -R sddm:sddm "$SH/.config"
fi
if [ "$DEVICE" = astro ]; then
    # SDDM's KWin: the desktop's output config (Rotated270, scale 2), as
    # KWin wrote it for the Plasma session on the Astro.
    SH=$(in_chroot getent passwd sddm | cut -d: -f6)
    [ -n "$SH" ] || { echo "!! no sddm user"; exit 1; }
    install -d -m 755 "$R$SH/.config"
    install -m 644 "$R/usr/share/astro/sddm-kwinoutputconfig.json" "$R$SH/.config/kwinoutputconfig.json"
    in_chroot chown -R sddm:sddm "$SH/.config"
fi

echo "    customize: hostname, timezone, locale"
echo "$GEMINI_HOSTNAME" > "$R/etc/hostname"
cat > "$R/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	$GEMINI_HOSTNAME
::1		localhost ip6-localhost ip6-loopback
EOF
ln -sf "/usr/share/zoneinfo/$GEMINI_TIMEZONE" "$R/etc/localtime"
echo "$GEMINI_TIMEZONE" > "$R/etc/timezone"
sed -i "s/^# *\($GEMINI_LOCALE UTF-8\)/\1/" "$R/etc/locale.gen"
in_chroot locale-gen >/dev/null
echo "LANG=$GEMINI_LOCALE" > "$R/etc/default/locale"

echo "    customize: fstab"
# The boot image's initrd rewrites the first field of the "/" line to the
# partition it actually mounted (mmcblk0 vs mmcblk1 varies), so the device
# name here is only a placeholder. Keep the "<dev> / " shape.
if [ "$DEVICE" = cosmo ] || [ "$DEVICE" = astro ] || [ "$DEVICE" = gemini618 ]; then
# Cosmo/Astro/Gemini 6.18: the initramfs mounts userdata itself; name it by GPT label.
cat > "$R/etc/fstab" <<'EOF'
PARTLABEL=userdata / ext4 defaults,noatime,errors=remount-ro 0 1
EOF
else
cat > "$R/etc/fstab" <<'EOF'
/dev/mmcblk0p29 / ext4 defaults,noatime,errors=remount-ro 0 1
EOF
fi

echo "    customize: user $GEMINI_USER"
in_chroot useradd -m -s /bin/bash "$GEMINI_USER"
# GameMode ships a polkit rule for group "gamemode" but no such group.
if [ -f "$R/usr/share/polkit-1/rules.d/gamemode.rules" ]; then
    in_chroot getent group gamemode >/dev/null || in_chroot groupadd -r gamemode
fi
for g in sudo adm video render input audio plugdev netdev dialout bluetooth gamemode; do
    if in_chroot getent group "$g" >/dev/null; then in_chroot usermod -aG "$g" "$GEMINI_USER"; fi
done
printf '%s:%s\n' "$GEMINI_USER" "$(cat "$S/password-hash")" | in_chroot chpasswd -e
H=$R/home/$GEMINI_USER
install -d -m 700 "$H/.ssh"
install -m 600 "$S/authorized_keys" "$H/.ssh/authorized_keys"
in_chroot chown -R "$GEMINI_USER:$GEMINI_USER" "/home/$GEMINI_USER/.ssh"
if [ "${GEMINI_FIRST_SETUP:-0}" = 1 ]; then
    scale2 "$H/.config/kwinoutputconfig.json"
    in_chroot chown "$GEMINI_USER:$GEMINI_USER" "/home/$GEMINI_USER/.config/kwinoutputconfig.json"
fi
# root stays locked (no password); use sudo.

if [ "${GEMINI_FIRST_SETUP:-0}" = 1 ] && [ "$DEVICE" = cosmo ]; then
    echo "    customize: first-boot setup (SDDM autologin $GEMINI_USER -> Calamares)"
    install -D -m 644 "$S/firstboot/sddm-first-setup.conf" "$R/etc/sddm.conf.d/zz-gemini-first-setup.conf"
elif [ "${GEMINI_FIRST_SETUP:-0}" = 1 ]; then
    echo "    customize: first-boot setup (autologin $GEMINI_USER -> Calamares)"
    # greetd has one config file: append the [initial_session] block
    # (gemini-first-setup finish deletes it again).
    cat "$S/firstboot/greetd-initial-session.toml" >> "$R/etc/greetd/config.toml"
    grep -q '^\[initial_session\]' "$R/etc/greetd/config.toml" || { echo "!! greetd initial_session not added"; exit 1; }
fi
# Default avatar for new accounts (~/.face.icon; gemini-first-setup finish
# also sets it in AccountsService). A real file, not a link: Plasma replaces
# it when the user picks another picture.
if [ "$DEVICE" = gemini ]; then
    install -m 644 "$R/usr/share/plasma/avatars/gemini-astronaut-render.png" "$R/etc/skel/.face.icon"
fi

echo "    customize: base services"
in_chroot systemctl enable ssh.service NetworkManager.service systemd-timesyncd.service
if [ "$DEVICE" = cosmo ] || [ "$DEVICE" = astro ] || [ "$DEVICE" = gemini618 ]; then
    # Host-specific files must not ship. SSH host keys: each Cosmo makes its
    # own at first start (sshd-keygen.service, drop-in in overlay-cosmo).
    # resolv.conf: a copy of the build host's; NetworkManager writes it on
    # the device.
    rm -f "$R"/etc/ssh/ssh_host_*
    rm -f "$R/etc/resolv.conf"
    : > "$R/etc/resolv.conf"
fi

if [ "$DEVICE" = gemini618 ]; then
    # cfg80211 in the gemini-linux618 kernel trusts only the upstream
    # wireless-regdb signing keys (compiled-in certs); Debian's default
    # alternative is its own re-signed copy ("loaded regulatory.db is
    # malformed or signature is missing/invalid"). Use the upstream-signed one.
    in_chroot update-alternatives --set regulatory.db /lib/firmware/regulatory.db-upstream >/dev/null
fi

if [ "$DEVICE" = astro ]; then
    # Display helpers (astro-linux618 initramfs/, busybox scripts): run with
    # busybox's applets first on PATH (astro-console.service), as in the
    # initramfs.
    echo "    customize: astro display helpers + busybox applets"
    chmod 755 "$R/usr/bin/astro-console" "$R/usr/bin/astro-disp"
    # apply-files installs everything 0644 (only /usr/local/{s,}bin made
    # executable): the display check (astro-display.service) and the greeter
    # idle helper (SDDM's KWin) need their x bit back.
    chmod 755 "$R/usr/bin/astro-display-check" "$R/usr/libexec/astro-greeter-idle"
    chmod 755 "$R/usr/libexec/astro-bb/busybox"
    for a in $(in_chroot /usr/libexec/astro-bb/busybox --list); do
        [ -e "$R/usr/libexec/astro-bb/$a" ] || ln -s busybox "$R/usr/libexec/astro-bb/$a"
    done
    # parted: the GPT holds the bootloaders, so no partitioning tool on the
    # command line. Plasma cannot go without the package on trixie
    # (plasma-workspace -> udisks2 -> parted), so its binaries are diverted
    # (dpkg-divert survives upgrades) and left non-executable.
    if in_chroot dpkg -s parted >/dev/null 2>&1; then
        echo "    customize: parted/partprobe diverted to *.disabled"
        for b in /usr/sbin/parted /usr/sbin/partprobe; do
            in_chroot dpkg-divert --local --rename --divert "$b.disabled" --add "$b" >/dev/null
            [ ! -e "$R$b.disabled" ] || chmod 644 "$R$b.disabled"
        done
    fi
fi

echo "    customize: boot-handoff checks"
# The initrd tests [ -x /newroot/sbin/init ] and [ -f /newroot/etc/os-release ]
# from OUTSIDE the new root, so absolute symlinks there would resolve against
# the initrd and fail (=> busybox shell). Make sure both are relative.
fix_rel() { # $1 = path in rootfs, $2 = relative target to use if absolute
    local t
    if [ -L "$R$1" ]; then
        t=$(readlink "$R$1")
        case "$t" in /*) ln -sfn "$2" "$R$1"; echo "      $1: absolute link $t -> $2" ;; esac
    fi
}
fix_rel /usr/sbin/init ../lib/systemd/systemd
fix_rel /etc/os-release ../usr/lib/os-release
[ -L "$R/sbin" ] || [ -d "$R/sbin" ] || { echo "!! no /sbin in rootfs"; exit 1; }
[ -x "$R/usr/sbin/init" ] || { echo "!! /usr/sbin/init missing (systemd-sysv)"; exit 1; }
[ -f "$R/etc/os-release" ] || { echo "!! /etc/os-release missing"; exit 1; }
[ -d "$R/usr/lib/modules/$KVER/kernel" ] || { echo "!! modules not installed"; exit 1; }
if [ "$DEVICE" = gemini618 ]; then
    for d in / /etc /usr /usr/bin /usr/sbin /usr/lib /usr/local /usr/local/sbin /usr/share /var /home; do
        m=$(stat -c %a "$R$d"); [ "$m" = 755 ] || { echo "!! $d has mode $m (want 755)"; exit 1; }
    done
    for t in sshd nmcli resize2fs setupcon busybox; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing"; exit 1; }
    done
    ! compgen -G "$R/etc/ssh/ssh_host_*" >/dev/null || { echo "!! image carries SSH host keys"; exit 1; }
    [ -f "$R/etc/resolv.conf" ] && [ ! -L "$R/etc/resolv.conf" ] && [ ! -s "$R/etc/resolv.conf" ] || { echo "!! /etc/resolv.conf is not empty (build host DNS)"; exit 1; }
    grep -qx 'ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key' "$R/etc/systemd/system/sshd-keygen.service.d/missing-keys.conf" || { echo "!! sshd-keygen drop-in missing"; exit 1; }
    in_chroot systemctl is-enabled sshd-keygen.service >/dev/null 2>&1 || { echo "!! sshd-keygen.service not enabled"; exit 1; }
    # Boot confirmation must not depend on SSH/network.
    ! grep -qiE '^(After|Wants|Requires|BindsTo)=.*(ssh|network)' "$R/etc/systemd/system/gemini618-boot-ok.service" || { echo "!! gemini618-boot-ok depends on SSH/network"; exit 1; }
    for u in ssh.service NetworkManager.service gemini618-boot-ok.service gemini618-usb-dhcp.service gemini-growfs.service gemini618-wifi.service gemini618-bt.service; do
        in_chroot systemctl is-enabled "$u" >/dev/null 2>&1 || { echo "!! $u not enabled"; exit 1; }
    done
    # Rule 5 failsafes after the handoff (gemini-linux618 AGENTS.md).
    grep -qx "kernel.panic_on_oops = 1" "$R/etc/sysctl.d/90-gemini618-panic.conf" || { echo "!! panic_on_oops sysctl missing"; exit 1; }
    grep -qx "RuntimeWatchdogSec=30s" "$R/etc/systemd/system.conf.d/gemini618-watchdog.conf" || { echo "!! systemd watchdog not configured"; exit 1; }
    # Rule 4: no system sleep until the panel power-off is ported.
    for u in suspend.target sleep.target hibernate.target; do
        [ "$(in_chroot systemctl is-enabled "$u" 2>/dev/null)" = masked ] || { echo "!! $u not masked (no sleep on 6.18 yet)"; exit 1; }
    done
    grep -qx "method=manual" "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 not static"; exit 1; }
    grep -qx "address1=10.15.20.1/24" "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 address wrong (static, no gateway)"; exit 1; }
    grep -qx "start 10.15.20.2" "$R/etc/gemini618/udhcpd-usb0.conf" && ! grep -qE "^option (router|dns)" "$R/etc/gemini618/udhcpd-usb0.conf" || { echo "!! usb0 DHCP lease wrong (must have no router/DNS)"; exit 1; }
    grep -q "PARTLABEL=userdata / " "$R/etc/fstab" || { echo "!! fstab root is not PARTLABEL=userdata"; exit 1; }
    ! in_chroot dpkg -s parted >/dev/null 2>&1 || { echo "!! parted installed (GPT holds the bootloaders)"; exit 1; }
    [ -s "$R/home/$GEMINI_USER/.ssh/authorized_keys" ] || { echo "!! no SSH key for $GEMINI_USER"; exit 1; }
    # Wi-Fi bring-up runs inside the boot tripwire (crash -> rescue, no loop).
    for t in sddm startplasma-wayland kwin_wayland; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing (desktop)"; exit 1; }
    done
    in_chroot systemctl is-enabled sddm.service >/dev/null 2>&1 || { echo "!! sddm.service not enabled"; exit 1; }
    [ -s "$R/var/lib/sddm/.config/kwinoutputconfig.json" ] || { echo "!! SDDM greeter output config (rotation) missing"; exit 1; }
    [ -f "$R/usr/share/wallpapers/Gemini01/contents/images/2160x1080.png" ] || { echo "!! default wallpaper missing"; exit 1; }
    in_chroot flatpak remotes --system | grep -q '^flathub' || { echo "!! Flathub remote missing"; exit 1; }
    in_chroot dpkg-query -W -f '${Version}' firefox 2>/dev/null | grep -qv esr || { echo "!! firefox (Mozilla repository) missing"; exit 1; }
    for u in sleep.target suspend.target; do
        [ "$(readlink "$R/etc/systemd/system/$u")" = /dev/null ] || { echo "!! $u not masked (no sleep on 6.18 yet)"; exit 1; }
    done
    grep -qx "Before=gemini618-boot-ok.service" "$R/etc/systemd/system/gemini618-wifi.service" || { echo "!! gemini618-wifi not ordered before boot-ok"; exit 1; }
    [ -x "$R/usr/local/sbin/gemini618-wifi" ] || { echo "!! gemini618-wifi not executable"; exit 1; }
    grep -q "^Before=.*gemini618-boot-ok.service" "$R/etc/systemd/system/gemini618-bt.service" || { echo "!! gemini618-bt not ordered before boot-ok"; exit 1; }
    [ -x "$R/usr/local/sbin/gemini618-bt" ] || { echo "!! gemini618-bt not executable"; exit 1; }
    [ "$(readlink "$R/etc/alternatives/regulatory.db")" = /lib/firmware/regulatory.db-upstream ] || { echo "!! regulatory.db is not the upstream-signed copy"; exit 1; }
    [ -f "$R/usr/share/X11/xkb/symbols/gemini" ] || { echo "!! gemini xkb symbols missing"; exit 1; }
    grep -qx "XKBLAYOUT=\"gemini\"" "$R/etc/default/keyboard" || { echo "!! keyboard layout is not gemini"; exit 1; }
    echo "    customize: ok (gemini618)"
    exit 0
fi
if [ "$DEVICE" = cosmo ]; then
    for d in / /etc /usr /usr/bin /usr/sbin /usr/lib /usr/local /usr/local/sbin /usr/share /var /home; do
        m=$(stat -c %a "$R$d"); [ "$m" = 755 ] || { echo "!! $d has mode $m (want 755)"; exit 1; }
    done
    for t in sshd nmcli dnsmasq resize2fs; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing"; exit 1; }
    done
    ! compgen -G "$R/etc/ssh/ssh_host_*" >/dev/null || { echo "!! image carries SSH host keys (every Cosmo would share them)"; exit 1; }
    [ -f "$R/etc/resolv.conf" ] && [ ! -L "$R/etc/resolv.conf" ] && [ ! -s "$R/etc/resolv.conf" ] || { echo "!! /etc/resolv.conf is not empty (build host DNS)"; exit 1; }
    grep -qx 'ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key' "$R/etc/systemd/system/sshd-keygen.service.d/missing-keys.conf" || { echo "!! sshd-keygen drop-in missing (no host keys at first start)"; exit 1; }
    in_chroot systemctl is-enabled sshd-keygen.service >/dev/null 2>&1 || { echo "!! sshd-keygen.service not enabled"; exit 1; }
    ! grep -qiE '^(After|Wants|Requires|BindsTo)=.*ssh' "$R/etc/systemd/system/cosmo-boot-ok.service" || { echo "!! cosmo-boot-ok depends on SSH (SSH off would send every other start to rescue)"; exit 1; }
    for u in ssh.service NetworkManager.service cosmo-boot-ok.service gemini-growfs.service cosmo-wifi.service; do
        in_chroot systemctl is-enabled "$u" >/dev/null 2>&1 || { echo "!! $u not enabled"; exit 1; }
    done
    grep -qx "kernel.panic_on_oops = 1" "$R/etc/sysctl.d/90-cosmo-panic.conf" || { echo "!! panic_on_oops sysctl missing (oops would not reset)"; exit 1; }
    grep -qx "RuntimeWatchdogSec=30s" "$R/etc/systemd/system.conf.d/cosmo-watchdog.conf" || { echo "!! systemd watchdog (timer failsafe) not configured"; exit 1; }
    grep -qx "method=shared" "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 not in shared mode"; exit 1; }
    grep -q "PARTLABEL=userdata / " "$R/etc/fstab" || { echo "!! fstab root is not PARTLABEL=userdata"; exit 1; }
    [ -f "$R/usr/share/X11/xkb/symbols/cosmo" ] || { echo "!! cosmo xkb symbols missing"; exit 1; }
    grep -qx "XKBLAYOUT=\"cosmo\"" "$R/etc/default/keyboard" || { echo "!! keyboard layout is not cosmo"; exit 1; }
    for t in debugfs modprobe; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing (cosmo-wifi)"; exit 1; }
    done
    in_chroot sh -c "command -v setupcon" >/dev/null || { echo "!! console-setup missing"; exit 1; }
    for t in sddm startplasma-wayland kwin_wayland; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing (desktop)"; exit 1; }
    done
    in_chroot systemctl is-enabled sddm.service >/dev/null 2>&1 || { echo "!! sddm.service not enabled"; exit 1; }
    dm=$(readlink "$R/etc/systemd/system/display-manager.service" || true)
    [ "${dm##*/}" = sddm.service ] || { echo "!! display-manager.service is not sddm: '$dm'"; exit 1; }
    ! in_chroot dpkg -s greetd >/dev/null 2>&1 || { echo "!! greetd got installed"; exit 1; }
    [ -f "$R/usr/share/wayland-sessions/plasma.desktop" ] || { echo "!! no Plasma Wayland session (SDDM Session=plasma)"; exit 1; }
    [ -f "$R/usr/share/sddm/themes/breeze/Main.qml" ] || { echo "!! SDDM Breeze theme missing"; exit 1; }
    [ -s "$R/var/lib/sddm/.config/kwinoutputconfig.json" ] || { echo "!! SDDM greeter output config (rotation) missing"; exit 1; }
    [ -f "$R/usr/share/wallpapers/Gemini01/contents/images/2160x1080.png" ] || { echo "!! default wallpaper missing"; exit 1; }
    in_chroot flatpak remotes --system | grep -q '^flathub' || { echo "!! Flathub remote missing"; exit 1; }
    grep -qx 'CriticalPowerAction=PowerOff' "$R/etc/UPower/UPower.conf" || { echo "!! UPower does not power off at critical battery"; exit 1; }
    in_chroot systemctl is-enabled cosmo-audio-route.service >/dev/null 2>&1 || { echo "!! cosmo-audio-route.service not enabled (no sound on a fresh install)"; exit 1; }
    in_chroot sh -c "command -v amixer" >/dev/null || { echo "!! amixer missing (cosmo-audio-route)"; exit 1; }
    [ "$(readlink "$R/etc/systemd/system/smartmontools.service")" = /dev/null ] || { echo "!! smartmontools not masked (eMMC has no SMART)"; exit 1; }
    in_chroot dpkg-query -W -f '${Version}' firefox 2>/dev/null | grep -qv esr || { echo "!! firefox (Mozilla repository) missing"; exit 1; }
    ! in_chroot dpkg -s firefox-esr >/dev/null 2>&1 || { echo "!! firefox-esr got installed"; exit 1; }
    [ -f "$R/usr/lib/firefox/defaults/pref/cosmo-webrender.js" ] || { echo "!! Firefox pref cosmo-webrender.js missing (Mozilla Firefox reads /usr/lib/firefox/defaults/pref)"; exit 1; }
    # Full font hinting by default (Firefox glyph rasterization, overlay-cosmo/etc/fonts).
    [ "$(in_chroot fc-match -f '%{hintstyle}' sans-serif)" = 3 ] || { echo "!! default font hintstyle is not full"; exit 1; }
    # Mesa from trixie-backports (etc/apt/preferences.d/mesa-backports).
    in_chroot dpkg-query -W -f '${Version}' mesa-libgallium | grep -q '~bpo13' || { echo "!! Mesa is not the trixie-backports build"; exit 1; }
    mesa_built_check
    # PipeWire from trixie-backports (etc/apt/preferences.d/pipewire-backports).
    in_chroot dpkg-query -W -f '${Version}' pipewire | grep -q '~bpo13' || { echo "!! PipeWire is not the trixie-backports build"; exit 1; }
    in_chroot dpkg -s alsa-ucm-conf >/dev/null 2>&1 || { echo "!! alsa-ucm-conf missing (speaker at -10 dB without the Cosmo UCM profile)"; exit 1; }
    [ -f "$R/usr/share/alsa/ucm2/conf.d/cosmo/HiFi.conf" ] || { echo "!! Cosmo UCM profile missing"; exit 1; }
    [ -f "$R/usr/share/libcamera/ipa/simple/gc5035.yaml" ] || { echo "!! GC5035 libcamera tuning file missing"; exit 1; }
    if [ "${COSMO_RELEASE:-0}" = 1 ]; then
        in_chroot dpkg-query -W -f '${Version}' libcamera0.7 | grep -q 'cosmo' || { echo "!! libcamera is not the Cosmo build (front camera)"; exit 1; }
    fi
    # (by package: the games live in /usr/games, outside the chroot's PATH)
    for t in thunderbird libreoffice-writer kate okular gwenview kde-spectacle kpat ksudoku kblocks; do
        in_chroot dpkg -s "$t" >/dev/null 2>&1 || { echo "!! $t missing (apps)"; exit 1; }
    done
    for f in adobe-source-serif4/SourceSerif4Variable-Roman.otf adobe-source-code-pro/SourceCodeVF-Upright.otf; do
        [ -f "$R/usr/share/fonts/opentype/$f" ] || { echo "!! font $f missing"; exit 1; }
    done
    if [ "${COSMO_RELEASE:-0}" = 1 ]; then
        # Release image: no keys, a locked setup account, Calamares at first boot.
        [ ! -s "$R/home/$GEMINI_USER/.ssh/authorized_keys" ] || { echo "!! release image carries SSH keys"; exit 1; }
        [ "$(in_chroot getent shadow "$GEMINI_USER" | cut -d: -f2)" = '!' ] || { echo "!! setup account password is not locked"; exit 1; }
        grep -qx "User=$GEMINI_USER" "$R/etc/sddm.conf.d/zz-gemini-first-setup.conf" || { echo "!! SDDM first-boot autologin missing"; exit 1; }
        grep -qx 'branding: cosmo' "$R/etc/calamares/settings.conf" || { echo "!! Calamares Cosmo settings missing"; exit 1; }
        ! grep -qx '  - keyboard' "$R/etc/calamares/settings.conf" || { echo "!! Calamares keyboard page would replace the cosmo layout"; exit 1; }
        grep -qx "username: \"$GEMINI_USER\"" "$R/etc/calamares/modules/removeuser.conf" || { echo "!! Calamares removeuser does not name $GEMINI_USER"; exit 1; }
        in_chroot sh -c "command -v calamares" >/dev/null || { echo "!! calamares missing"; exit 1; }
        [ -x "$R/usr/local/sbin/gemini-first-setup" ] || { echo "!! gemini-first-setup missing"; exit 1; }
        ! grep -rq '@GEMINI_USER@' "$R/etc/calamares" "$R/etc/sudoers.d" "$R/usr/local/sbin" || { echo "!! unreplaced @GEMINI_USER@"; exit 1; }
    else
        [ -s "$R/home/$GEMINI_USER/.ssh/authorized_keys" ] || { echo "!! no SSH key for $GEMINI_USER"; exit 1; }
    fi
    echo "    customize: ok (cosmo, release=${COSMO_RELEASE:-0})"
    exit 0
fi
if [ "$DEVICE" = astro ]; then
    for d in / /etc /usr /usr/bin /usr/sbin /usr/lib /usr/local /usr/local/sbin /usr/share /var /home; do
        m=$(stat -c %a "$R$d"); [ "$m" = 755 ] || { echo "!! $d has mode $m (want 755)"; exit 1; }
    done
    for t in sshd nmcli resize2fs setupcon busybox; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing"; exit 1; }
    done
    ! compgen -G "$R/etc/ssh/ssh_host_*" >/dev/null || { echo "!! image carries SSH host keys"; exit 1; }
    [ -f "$R/etc/resolv.conf" ] && [ ! -L "$R/etc/resolv.conf" ] && [ ! -s "$R/etc/resolv.conf" ] || { echo "!! /etc/resolv.conf is not empty (build host DNS)"; exit 1; }
    grep -qx 'ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key' "$R/etc/systemd/system/sshd-keygen.service.d/missing-keys.conf" || { echo "!! sshd-keygen drop-in missing"; exit 1; }
    in_chroot systemctl is-enabled sshd-keygen.service >/dev/null 2>&1 || { echo "!! sshd-keygen.service not enabled"; exit 1; }
    # Boot confirmation must not depend on SSH/network (else a network
    # problem would send every other boot to the rescue initramfs).
    ! grep -qiE '^(After|Wants|Requires|BindsTo)=.*(ssh|network)' "$R/etc/systemd/system/astro-boot-ok.service" || { echo "!! astro-boot-ok depends on SSH/network"; exit 1; }
    for u in ssh.service NetworkManager.service astro-boot-ok.service astro-display.service gemini-growfs.service; do
        in_chroot systemctl is-enabled "$u" >/dev/null 2>&1 || { echo "!! $u not enabled"; exit 1; }
    done
    # Rule 5 failsafes after the handoff (astro-linux618 AGENTS.md).
    grep -qx "kernel.panic_on_oops = 1" "$R/etc/sysctl.d/90-astro-panic.conf" || { echo "!! panic_on_oops sysctl missing"; exit 1; }
    grep -qx "RuntimeWatchdogSec=30s" "$R/etc/systemd/system.conf.d/astro-watchdog.conf" || { echo "!! systemd watchdog not configured"; exit 1; }
    # Burn-in rule: the console helper must black the panel whenever it stops.
    grep -qx "ExecStopPost=/usr/bin/astro-disp black" "$R/etc/systemd/system/astro-console.service" || { echo "!! astro-console.service has no blank-on-stop"; exit 1; }
    for f in astro-console astro-disp; do
        [ -x "$R/usr/bin/$f" ] || { echo "!! /usr/bin/$f missing"; exit 1; }
    done
    for a in devmem usleep dmesg; do
        [ -e "$R/usr/libexec/astro-bb/$a" ] || { echo "!! busybox applet $a missing (astro-disp/astro-console)"; exit 1; }
    done
    grep -qx "method=manual" "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 not static"; exit 1; }
    grep -qx "address1=10.15.21.1/24" "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 address wrong (static, no gateway)"; exit 1; }
    ! grep -qE "^(dns=|gateway=)|^address1=.*," "$R/etc/NetworkManager/system-connections/usb0.nmconnection" || { echo "!! usb0 routes or resolves through the USB host (SSH-only link)"; exit 1; }
    grep -qx "start 10.15.21.2" "$R/etc/astro/udhcpd-usb0.conf" && ! grep -qE "^option (router|dns)" "$R/etc/astro/udhcpd-usb0.conf" || { echo "!! usb0 DHCP lease wrong (must have no router/DNS)"; exit 1; }
    in_chroot systemctl is-enabled astro-usb-dhcp.service >/dev/null 2>&1 || { echo "!! astro-usb-dhcp.service not enabled (hosts flap retrying DHCP)"; exit 1; }
    grep -q "PARTLABEL=userdata / " "$R/etc/fstab" || { echo "!! fstab root is not PARTLABEL=userdata"; exit 1; }
    [ -f "$R/usr/share/X11/xkb/symbols/cosmo" ] || { echo "!! cosmo xkb symbols missing"; exit 1; }
    grep -qx "XKBLAYOUT=\"cosmo\"" "$R/etc/default/keyboard" || { echo "!! keyboard layout is not cosmo"; exit 1; }
    for b in /usr/sbin/parted /usr/sbin/partprobe; do
        ! in_chroot dpkg -s parted >/dev/null 2>&1 || { [ ! -e "$R$b" ] && [ "$(in_chroot dpkg-divert --truename "$b")" = "$b.disabled" ]; } || { echo "!! $b usable (GPT holds the bootloaders; must be diverted)"; exit 1; }
    done
    [ -s "$R/home/$GEMINI_USER/.ssh/authorized_keys" ] || { echo "!! no SSH key for $GEMINI_USER"; exit 1; }
    # Login screen: KWin greeter with the idle screen-off (OLED burn-in rule).
    grep -qx "DisplayServer=wayland" "$R/etc/sddm.conf.d/astro.conf" || { echo "!! SDDM greeter is not Wayland"; exit 1; }
    # Mesa from trixie-backports, as the Cosmo (etc/apt/preferences.d/mesa-backports).
    in_chroot dpkg-query -W -f '${Version}' mesa-libgallium | grep -q '~bpo13' || { echo "!! Mesa is not the trixie-backports build"; exit 1; }
    mesa_built_check
    grep -qx "mediatek-cpufreq" "$R/etc/modules-load.d/astro-cpufreq.conf" || { echo "!! CPU DVFS module not loaded at boot"; exit 1; }
    grep -qx "export KWIN_COMPOSE=O2ES" "$R/etc/xdg/plasma-workspace/env/astro.sh" || { echo "!! KWin not set to OpenGL ES (GL error flood on desktop GL)"; exit 1; }
    grep -q "^CompositorCommand=env KWIN_COMPOSE=O2ES" "$R/etc/sddm.conf.d/astro.conf" || { echo "!! SDDM greeter KWin not on OpenGL ES"; exit 1; }
    grep -qx "CompositorCommand=.*kwin_wayland .* /usr/libexec/astro-greeter-idle" "$R/etc/sddm.conf.d/astro.conf" || { echo "!! SDDM's KWin does not start astro-greeter-idle"; exit 1; }
    [ -x "$R/usr/bin/astro-display-check" ] || { echo "!! astro-display-check not executable (astro-display.service)"; exit 1; }
    [ -x "$R/usr/libexec/astro-greeter-idle" ] || { echo "!! astro-greeter-idle missing"; exit 1; }
    for t in kwin_wayland swayidle kscreen-doctor; do
        in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing (greeter idle screen-off)"; exit 1; }
    done
    SH=$(in_chroot getent passwd sddm | cut -d: -f6)
    grep -q '"transform": "Rotated270"' "$R$SH/.config/kwinoutputconfig.json" || { echo "!! SDDM greeter output config (rotation) missing"; exit 1; }
    # Audio: UCM profile (fixed -2 dB stock speaker drive) and the stock
    # 300 Hz speaker high-pass as a PipeWire smart filter.
    in_chroot dpkg -s alsa-ucm-conf >/dev/null 2>&1 || { echo "!! alsa-ucm-conf missing (no Astro UCM profile)"; exit 1; }
    [ -f "$R/usr/share/alsa/ucm2/conf.d/mt8192_mt6359/Astro Slide.conf" ] && [ -f "$R/usr/share/alsa/ucm2/MediaTek/mt8192/astro-slide/HiFi.conf" ] || { echo "!! Astro UCM profile missing"; exit 1; }
    grep -q "filter.smart.target = { node.name = \"alsa_output.platform-sound.HiFi__Speaker__sink\" }" "$R/usr/share/pipewire/filter-chain.conf.d/astro-speaker.conf" && grep -q "label = bq_highpass" "$R/usr/share/pipewire/filter-chain.conf.d/astro-speaker.conf" || { echo "!! Astro speaker filter missing (or without the stock high-pass)"; exit 1; }
    in_chroot sh -c "command -v amixer" >/dev/null || { echo "!! amixer missing"; exit 1; }
    in_chroot dpkg-query -W -f '${Version}' firefox 2>/dev/null | grep -qv esr || { echo "!! firefox (Mozilla repository) missing"; exit 1; }
    ! in_chroot dpkg -s firefox-esr >/dev/null 2>&1 || { echo "!! firefox-esr got installed"; exit 1; }
    for f in astro-webrender.js astro-media.js; do
        [ -f "$R/usr/lib/firefox/defaults/pref/$f" ] || { echo "!! Firefox pref $f missing (Mozilla Firefox reads /usr/lib/firefox/defaults/pref)"; exit 1; }
    done
    echo "    customize: ok (astro)"
    exit 0
fi
[ -f "$R/usr/lib/modules/$KVER/extra/mt6351-gauge.ko" ] || { echo "!! mt6351-gauge.ko missing (fuel gauge)"; exit 1; }
in_chroot modinfo -k "$KVER" -n mt6351_gauge >/dev/null 2>&1 || { echo "!! mt6351_gauge not in modules.dep"; exit 1; }
in_chroot modinfo -k "$KVER" -n mt6797_suspend >/dev/null 2>&1 || { echo "!! mt6797_suspend not in modules.dep (system suspend)"; exit 1; }
# Core directories must be world-readable/traversable or nothing but root works.
for d in / /etc /usr /usr/bin /usr/sbin /usr/lib /usr/local /usr/local/sbin /usr/share /var /home; do
    m=$(stat -c %a "$R$d")
    [ "$m" = 755 ] || { echo "!! $d has mode $m (want 755)"; exit 1; }
done
m=$(stat -c %a "$R/usr/bin/bash"); [ "$m" = 755 ] || { echo "!! /usr/bin/bash mode $m"; exit 1; }
# Debian's imv has no /usr/bin/imv: only imv-wayland/imv-x11 and its own
# chooser /usr/libexec/imv/imv (what imv.desktop runs). Put "imv" on PATH.
if ! in_chroot sh -c "command -v imv" >/dev/null && [ -x "$R/usr/libexec/imv/imv" ]; then
    install -d "$R/usr/local/bin"
    ln -sfn ../../libexec/imv/imv "$R/usr/local/bin/imv"
    echo "      imv -> /usr/libexec/imv/imv (/usr/local/bin/imv)"
fi
for t in busybox i2cset iw debugfs nmcli greetd tuigreet firefox-esr \
         startplasma-wayland kwin_wayland Xwayland perf wpctl \
         gwenview ark kwrite okular unzip \
         pcmanfm-qt alacritty mpv featherpad imv; do
    in_chroot sh -c "command -v $t" >/dev/null || { echo "!! $t missing (device scripts / beta app set)"; exit 1; }
done
in_chroot systemctl is-enabled greetd.service >/dev/null 2>&1 || { echo "!! greetd.service not enabled"; exit 1; }
dm=$(readlink "$R/etc/systemd/system/display-manager.service" || :)
[ "${dm##*/}" = greetd.service ] || { echo "!! display-manager.service is not greetd: '$dm'"; exit 1; }
# etc/greetd/config.toml + tmpfiles run the greeter as Debian's _greetd user.
in_chroot getent passwd _greetd >/dev/null || { echo "!! no _greetd user (fix user= in etc/greetd/config.toml and etc/tmpfiles.d/gemini-tuigreet.conf)"; exit 1; }
grep -q 'tuigreet' "$R/etc/greetd/config.toml" || { echo "!! greetd config is not the Gemini one (tuigreet)"; exit 1; }
! in_chroot dpkg -s sddm >/dev/null 2>&1 || { echo "!! sddm got installed"; exit 1; }
# KWallet unlock at login (apply-files.sh edits greetd's PAM file).
compgen -G "$R/usr/lib/*/security/pam_kwallet5.so" >/dev/null || { echo "!! pam_kwallet5.so missing (libpam-kwallet5)"; exit 1; }
[ "$(grep -c 'pam_kwallet5' "$R/etc/pam.d/greetd")" = 2 ] || { echo "!! /etc/pam.d/greetd: want pam_kwallet5 auth + session lines"; exit 1; }
grep -qE '^-?session.*pam_kwallet5\.so.*force_run' "$R/etc/pam.d/greetd" || { echo "!! /etc/pam.d/greetd: pam_kwallet5 session needs force_run (greetd = tty session)"; exit 1; }
grep -qx 'First Use=false' "$R/etc/xdg/kwalletrc" || { echo "!! etc/xdg/kwalletrc missing (KWallet first-use wizard)"; exit 1; }
# Console colours for tuigreet (gemini-console-palette.service).
[ "$(grep -c ',' "$R/usr/share/gemini/vtrgb")" = 3 ] || { echo "!! usr/share/gemini/vtrgb malformed"; exit 1; }
in_chroot sh -c "command -v setvtrgb" >/dev/null || { echo "!! setvtrgb missing (kbd)"; exit 1; }
for m in packagechooser contextualprocess; do
    # (the first-boot Software page and the step that applies it)
    compgen -G "$R/usr/lib/*/calamares/modules/$m" >/dev/null || { echo "!! Calamares module $m missing"; exit 1; }
done
[ -f "$R/etc/skel/.face.icon" ] || { echo "!! default avatar missing"; exit 1; }
! in_chroot dpkg -s partitionmanager >/dev/null 2>&1 || { echo "!! partitionmanager got installed"; exit 1; }
! in_chroot dpkg -s plasma-welcome >/dev/null 2>&1 || { echo "!! plasma-welcome got installed"; exit 1; }
[ -f "$R/usr/share/plasma/plasmoids/org.kde.plasma.volume/metadata.json" ] || [ -d "$R/usr/share/plasma/plasmoids/org.kde.plasma.volume" ] || { echo "!! plasma-pa (volume applet) missing"; exit 1; }
[ -f "$R/usr/share/X11/xkb/symbols/gemini" ] || { echo "!! gemini xkb symbols missing"; exit 1; }
# Wi-Fi NVRAM: each unit's own record is copied from its nvdata at boot;
# the image carries only the fallback template, never a record.
[ ! -e "$R/data/nvram/APCFG/APRDEB/WIFI" ] || { echo "!! the image must not ship a Wi-Fi NVRAM record (one unit's MAC + calibration)"; exit 1; }
[ -f "$R/usr/share/gemini/wifi/WIFI.template" ] || { echo "!! Wi-Fi NVRAM template missing"; exit 1; }
[ -x "$R/usr/local/sbin/gemini-wifi-nvram" ] || { echo "!! gemini-wifi-nvram missing"; exit 1; }
# SPM suspend firmware (2026-10-19): mt6797-suspend loads exactly this blob
# (MediaTek pcm_suspend_v20 from the Gemini's Android /vendor/firmware, the
# revision the driver was developed and tested with). Only that revision.
SPM=$R/usr/lib/firmware/mt6797-spm/pcm_suspend.bin
[ -f "$SPM" ] || { echo "!! $SPM missing (overlay/usr/lib/firmware/mt6797-spm/; system suspend needs it)"; exit 1; }
echo "d6e8a0b8851e78e95891c995605ffbf210eade56583b14cf6b4a67e7d770f4e0  $SPM" | sha256sum -c --quiet - \
    || { echo "!! pcm_suspend.bin is not the tested pcm_suspend_v20 blob"; exit 1; }
[ -f "$R/usr/lib/firmware/WIFI_RAM_CODE_6797" ] || { echo "!! WIFI_RAM_CODE_6797 missing"; exit 1; }
echo "    customize: ok"
