#!/usr/bin/env bash
# Build the Gemini Debian rootfs image on Hydra.
#
#   bash bin/build-rootfs.sh
#
# Run as your normal user (atzero), NOT with sudo: it runs `nix build` as
# you (never `sudo nix` on Hydra) and calls sudo only for podman.
#
# Steps:
#   1. nix build the gemini-nixos system once, and copy the kernel modules,
#      firmware and console keymap out of it into build/stage/ (the kernel
#      itself stays in the boot image that is already flashed)
#   2. ask for the login password (hash only is kept)
#   3. in a Debian trixie container: mmdebstrap a fresh arm64 rootfs, apply
#      overlay/ + bin/customize.sh, and pack it into out/gemini-debian-rootfs.img
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
cd "$HERE"
# shellcheck source=../config.env
source ./config.env

die() { echo "!! $*" >&2; exit 1; }

[ "$(id -u)" -ne 0 ] || die "run as your normal user, not root (sudo is used only for podman)"
[ "$DEVICE" != gemini ] || command -v nix >/dev/null || die "nix not found"
case "$DEVICE" in gemini) ;; cosmo) [ "${DEVICE_LOADED:-}" = cosmo ] || die "devices/cosmo.env not loaded" ;;
    astro) [ "${DEVICE_LOADED:-}" = astro ] || die "devices/astro.env not loaded" ;;
    gemini618) [ "${DEVICE_LOADED:-}" = gemini618 ] || die "devices/gemini618.env not loaded" ;;
    *) die "unknown DEVICE=$DEVICE (gemini, gemini618, cosmo or astro)" ;; esac
command -v podman >/dev/null || die "podman not found — install it with: sudo dnf install podman"
command -v openssl >/dev/null || die "openssl not found"

if [ "$DEVICE" = gemini ]; then
    NIXOS=$(cd "$HERE" && cd "$GEMINI_NIXOS_DIR" && pwd) || die "gemini-nixos not found at $GEMINI_NIXOS_DIR"
fi
STAGE=$HERE/build/stage

# Previous runs leave read-only Nix copies behind; make them deletable.
# A failed container run can leave root-owned files in build/ (sudo fallback).
if [ -d build ]; then
    chmod -R u+w build 2>/dev/null || true
    rm -rf build 2>/dev/null || sudo rm -rf build
fi
mkdir -p "$STAGE" out

# Gemini wallpapers: Wallpapers/gemini_NN.png (2160x1080, the panel's
# landscape size; the Cosmo panel is the same) as Plasma wallpaper packages
# /usr/share/wallpapers/GeminiNN, listed in System Settings -> Wallpaper.
# gemini_01 is the default (overlay .../plasma/shells/org.kde.plasma.desktop/
# contents/updates/gemini-wallpaper.js, etc/xdg/kscreenlockerrc).
install_wallpapers() {
    local w n
    for w in Wallpapers/gemini_*.png; do
        [ -f "$w" ] || continue
        n=$(basename "$w" .png); n=${n#gemini_}
        install -D -m 644 "$w" "$F/usr/share/wallpapers/Gemini$n/contents/images/2160x1080.png"
        printf '{\n    "KPlugin": {\n        "Id": "Gemini%s",\n        "Name": "Gemini %s"\n    }\n}\n' "$n" "$n" \
            > "$F/usr/share/wallpapers/Gemini$n/metadata.json"
    done
    [ -f "$F/usr/share/wallpapers/Gemini01/contents/images/2160x1080.png" ] || die "Wallpapers/gemini_01.png missing (default wallpaper)"
}

# Cosmo: kernel modules from cosmo-linux618 (out/modroot), files tree from
# overlay-cosmo/ plus the generic Gemini files named in devices/cosmo.common.
stage_cosmo() {
    local K MODS f krev drev
    K=$(cd "$HERE" && cd "$COSMO_KERNEL_DIR" && pwd) || die "cosmo-linux618 not found at $COSMO_KERNEL_DIR"
    echo "==> 1/3 kernel modules from $K"
    MODS=$K/out/modroot/lib/modules
    [ -d "$MODS/$EXPECT_KVER/kernel" ] || die "no $MODS/$EXPECT_KVER (run bin/build-kernel.sh in $K)"
    KVER=$EXPECT_KVER
    mkdir -p "$STAGE/modules" "$STAGE/firmware"
    cp -r "$MODS/$KVER" "$STAGE/modules/"
    echo "$KVER" > "$STAGE/kver"
    # The commit the modules were built from (written by build-kernel.sh),
    # not whatever the checkout is on now. Older module trees lack the file.
    if [ -f "$K/out/modroot/cosmo-linux618-rev" ]; then
        krev=$(cat "$K/out/modroot/cosmo-linux618-rev")
    else
        krev="unknown (modules built before cosmo-linux618-rev; checkout is $(git -C "$K" rev-parse --short HEAD 2>/dev/null || echo "?"))"
    fi
    drev=$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo "?")
    [ -z "$(git -C "$HERE" status --porcelain --untracked-files=no -- bin config.env devices overlay-cosmo packages 2>/dev/null)" ] || drev="$drev +uncommitted changes"
    {
        echo "built: $(date -Is) on $(hostname)"
        echo "device: cosmo"
        echo "cosmo-linux618: $krev"
        echo "gemini-debian: $drev"
        echo "kernel: $KVER"
        echo "suite: $DEBIAN_SUITE"
        echo "release: $COSMO_RELEASE"
    } > "$STAGE/build-info"
    echo "    kernel: $KVER, modules: $(du -sh "$STAGE/modules" | cut -f1)"
    F=$STAGE/files
    mkdir -p "$F"
    while read -r f; do
        f=${f%%#*}; f=$(echo $f)
        [ -n "$f" ] || continue
        [ -f "overlay/$f" ] || die "devices/cosmo.common: overlay/$f missing"
        install -D -m 644 "overlay/$f" "$F/$f"
    done < devices/cosmo.common
    cp -r overlay-cosmo/. "$F/"
    # Front camera: libcamera tuning and configuration from cosmo-linux618
    # (single source), and its libcamera packages if they were built
    # (userspace/libcamera/build-libcamera.sh with /out = $K/out/libcamera).
    install -D -m 644 "$K/userspace/libcamera/gc5035.yaml" "$F/usr/share/libcamera/ipa/simple/gc5035.yaml"
    install -D -m 644 "$K/userspace/libcamera/configuration.yaml" "$F/etc/libcamera/configuration.yaml"
    rm -rf "$STAGE/libcamera" && mkdir -p "$STAGE/libcamera"
    for p in libcamera0.7 libcamera-ipa libcamera-tools libcamera-v4l2 gstreamer1.0-libcamera; do
        for d in "$K"/out/libcamera/${p}_*_arm64.deb; do
            [ -f "$d" ] && cp "$d" "$STAGE/libcamera/"
        done
    done
    if compgen -G "$STAGE/libcamera/*.deb" >/dev/null; then
        echo "    libcamera (Cosmo build): $(ls "$STAGE/libcamera" | sed 's/_arm64.deb//' | xargs)"
    elif [ "$COSMO_RELEASE" = 1 ]; then
        die "no Cosmo libcamera packages in $K/out/libcamera (front camera; see cosmo-linux618 userspace/libcamera)"
    else
        echo "    !! no Cosmo libcamera packages in $K/out/libcamera: the front camera will not be detected"
    fi
    install_wallpapers
    sed -i "s|@USB_ADDR@|$USB_ADDR|" "$F/etc/NetworkManager/system-connections/usb0.nmconnection"
    install -D -m 644 "$STAGE/build-info" "$F/etc/gemini/build-info"
    # First-boot setup files name the build-time account (Calamares
    # removeuser, sudo rule, SDDM automatic login).
    grep -rl '@GEMINI_USER@' "$F" | xargs -r sed -i "s/@GEMINI_USER@/$GEMINI_USER/g"
    rm -rf "$STAGE/firstboot" && mkdir -p "$STAGE/firstboot"
    if [ "$GEMINI_FIRST_SETUP" = 1 ]; then
        cp firstboot/* "$STAGE/firstboot/"
        sed -i "s/@GEMINI_USER@/$GEMINI_USER/g" "$STAGE"/firstboot/*
    fi
    echo "    files tree: $(find "$F" -type f | wc -l) files"
}

# Astro: kernel modules from astro-linux618 (out/modroot), files tree from
# overlay-astro/ plus the shared files named in devices/astro.common, and
# the display helpers from astro-linux618 initramfs/ (single source).
stage_astro() {
    local K MODS f krev drev
    K=$(cd "$HERE" && cd "$ASTRO_KERNEL_DIR" && pwd) || die "astro-linux618 not found at $ASTRO_KERNEL_DIR"
    echo "==> 1/3 kernel modules from $K"
    MODS=$K/out/modroot/lib/modules
    [ -d "$MODS/$EXPECT_KVER/kernel" ] || die "no $MODS/$EXPECT_KVER (run bin/build-kernel.sh in $K)"
    KVER=$EXPECT_KVER
    mkdir -p "$STAGE/modules" "$STAGE/firmware"
    cp -r "$MODS/$KVER" "$STAGE/modules/"
    echo "$KVER" > "$STAGE/kver"
    krev=$(cat "$K/out/modroot/astro-linux618-rev" 2>/dev/null || echo "unknown")
    drev=$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo "?")
    [ -z "$(git -C "$HERE" status --porcelain --untracked-files=no -- bin config.env devices overlay-astro packages 2>/dev/null)" ] || drev="$drev +uncommitted changes"
    {
        echo "built: $(date -Is) on $(hostname)"
        echo "device: astro"
        echo "astro-linux618: $krev"
        echo "gemini-debian: $drev"
        echo "kernel: $KVER"
        echo "suite: $DEBIAN_SUITE"
    } > "$STAGE/build-info"
    echo "    kernel: $KVER, modules: $(du -sh "$STAGE/modules" | cut -f1)"
    F=$STAGE/files
    mkdir -p "$F"
    while read -r f; do
        f=${f%%#*}; f=$(echo $f)
        [ -n "$f" ] || continue
        [ -f "$f" ] || die "devices/astro.common: $f missing"
        install -D -m 644 "$f" "$F/${f#*/}"
    done < devices/astro.common
    cp -r overlay-astro/. "$F/"
    for f in astro-console astro-disp; do
        [ -f "$K/initramfs/$f" ] || die "$K/initramfs/$f missing"
        install -D -m 644 "$K/initramfs/$f" "$F/usr/bin/$f"
    done
    # The helpers' applets (devmem, usleep, ...) come from the same static
    # busybox the initramfs is packed with (astro-linux618
    # bin/build-boot-img.sh BUSYBOX); Debian's busybox has no devmem.
    ASTRO_BUSYBOX=${ASTRO_BUSYBOX:-/usr/bin/busybox}
    file -L "$ASTRO_BUSYBOX" | grep -q 'statically linked' || die "$ASTRO_BUSYBOX is not a static busybox"
    install -D -m 644 "$ASTRO_BUSYBOX" "$F/usr/libexec/astro-bb/busybox"
    sed -i "s|@USB_ADDR@|$USB_ADDR|g; s|@USB_GW@|$USB_GW|g" "$F/etc/NetworkManager/system-connections/usb0.nmconnection"
    install -D -m 644 "$STAGE/build-info" "$F/etc/gemini/build-info"
    rm -rf "$STAGE/firstboot" && mkdir -p "$STAGE/firstboot"
    echo "    files tree: $(find "$F" -type f | wc -l) files"
}

# Gemini PDA on 6.18: kernel modules from gemini-linux618 (out/modroot),
# files tree from overlay-gemini618/ plus the shared files named in
# devices/gemini618.common. The DEVICE=gemini (gemini-nixos) path is separate.
stage_gemini618() {
    local K MODS f krev drev
    K=$(cd "$HERE" && cd "$GEMINI618_KERNEL_DIR" && pwd) || die "gemini-linux618 not found at $GEMINI618_KERNEL_DIR"
    echo "==> 1/3 kernel modules from $K"
    MODS=$K/out/modroot/lib/modules
    [ -d "$MODS/$EXPECT_KVER/kernel" ] || die "no $MODS/$EXPECT_KVER (run bin/build-kernel.sh in $K)"
    KVER=$EXPECT_KVER
    mkdir -p "$STAGE/modules" "$STAGE/firmware"
    cp -r "$MODS/$KVER" "$STAGE/modules/"
    echo "$KVER" > "$STAGE/kver"
    krev=$(cat "$K/out/modroot/gemini-linux618-rev" 2>/dev/null || echo "unknown")
    drev=$(git -C "$HERE" rev-parse --short HEAD 2>/dev/null || echo "?")
    [ -z "$(git -C "$HERE" status --porcelain --untracked-files=no -- bin config.env devices overlay-gemini618 packages 2>/dev/null)" ] || drev="$drev +uncommitted changes"
    {
        echo "built: $(date -Is) on $(hostname)"
        echo "device: gemini618"
        echo "gemini-linux618: $krev"
        echo "gemini-debian: $drev"
        echo "kernel: $KVER"
        echo "suite: $DEBIAN_SUITE"
    } > "$STAGE/build-info"
    echo "    kernel: $KVER, modules: $(du -sh "$STAGE/modules" | cut -f1)"
    F=$STAGE/files
    mkdir -p "$F"
    while read -r f; do
        f=${f%%#*}; f=$(echo $f)
        [ -n "$f" ] || continue
        [ -f "$f" ] || die "devices/gemini618.common: $f missing"
        install -D -m 644 "$f" "$F/${f#*/}"
    done < devices/gemini618.common
    cp -r overlay-gemini618/. "$F/"
    # Battery guard, verbatim from gemini-nixos (its single source, as for
    # the 6.6 image): poweroff at 3.50 V on battery, warnings, and the 2.5 A
    # input limit put back after every plug-in (no charger IRQ on 6.18).
    local NIXOS
    NIXOS=$(cd "$HERE" && cd "$GEMINI_NIXOS_DIR" && pwd) || die "gemini-nixos not found at $GEMINI_NIXOS_DIR"
    install -D -m 755 "$NIXOS/services/scripts/battery-guard.sh" "$F/usr/local/sbin/battery-guard.sh"
    install_wallpapers
    sed -i "s|@USB_ADDR@|$USB_ADDR|g" "$F/etc/NetworkManager/system-connections/usb0.nmconnection"
    install -D -m 644 "$STAGE/build-info" "$F/etc/gemini/build-info"
    rm -rf "$STAGE/firstboot" && mkdir -p "$STAGE/firstboot"
    echo "    files tree: $(find "$F" -type f | wc -l) files"
}

if [ "$DEVICE" = cosmo ]; then
stage_cosmo
elif [ "$DEVICE" = astro ]; then
stage_astro
elif [ "$DEVICE" = gemini618 ]; then
stage_gemini618
else
echo "==> 1/3 kernel modules + firmware from $NIXOS"
SYS=$(cd "$NIXOS" && nix build .#packages.aarch64-linux.toplevel --print-out-paths --no-link)
echo "    system: $SYS"
[ -d "$SYS/kernel-modules/lib/modules" ] || die "$SYS has no kernel-modules/lib/modules"
KVER=$(ls "$SYS/kernel-modules/lib/modules")
[ "$(echo "$KVER" | wc -w)" -eq 1 ] || die "expected one module tree, found: $KVER"
[ "$KVER" = "$EXPECT_KVER" ] || die "gemini-nixos built modules for $KVER but config.env expects $EXPECT_KVER (the flashed boot image)"
echo "    kernel: $KVER"

mkdir -p "$STAGE/modules" "$STAGE/firmware"
cp -rL "$SYS/kernel-modules/lib/modules/$KVER" "$STAGE/modules/"
# NixOS links $SYS/firmware straight to <hardware.firmware>/lib/firmware
# (nixos/modules/system/boot/kernel.nix), i.e. the firmware dir itself.
if [ -d "$SYS/firmware/lib/firmware" ]; then
    cp -rL "$SYS/firmware/lib/firmware/." "$STAGE/firmware/"
elif [ -d "$SYS/firmware" ]; then
    cp -rL "$SYS/firmware/." "$STAGE/firmware/"
else
    die "$SYS has no firmware link"
fi
# Debian's wireless-regdb package owns regulatory.db{,.p7s} (via
# alternatives symlinks); keep Debian's, drop the NixOS copies.
chmod -R u+w "$STAGE/firmware"
rm -f "$STAGE/firmware/regulatory.db" "$STAGE/firmware/regulatory.db.p7s"
echo "    kernel build: $(readlink -f "$SYS/kernel")"
chmod -R u+w "$STAGE"
# MT6351 fuel gauge (gemini-nixos devices/planet-geminipda/kernel/modules/
# mt6351-gauge): an out-of-tree module built against the same kernel
# derivation, so it lands in the module tree's extra/ (customize.sh runs
# depmod). Installed after the chmod above (the Nix copy is read-only).
# Loaded at boot by etc/modules-load.d/gemini-gauge.conf.
GAUGE=$(cd "$NIXOS" && nix build .#packages.aarch64-linux.mt6351-gauge --print-out-paths --no-link)
[ -f "$GAUGE/mt6351-gauge.ko" ] || die "mt6351-gauge build has no mt6351-gauge.ko ($GAUGE)"
install -D -m 644 "$GAUGE/mt6351-gauge.ko" "$STAGE/modules/$KVER/extra/mt6351-gauge.ko"
echo "    fuel gauge module: $GAUGE"
# System suspend through the SPM (gemini-nixos .../kernel/modules/mt6797-suspend),
# same kind of out-of-tree module. Loaded by etc/modules-load.d/gemini-suspend.conf.
SUSP=$(cd "$NIXOS" && nix build .#packages.aarch64-linux.mt6797-suspend --print-out-paths --no-link)
[ -f "$SUSP/mt6797-suspend.ko" ] || die "mt6797-suspend build has no mt6797-suspend.ko ($SUSP)"
install -D -m 644 "$SUSP/mt6797-suspend.ko" "$STAGE/modules/$KVER/extra/mt6797-suspend.ko"
echo "    suspend module: $SUSP"
echo "$KVER" > "$STAGE/kver"
# A release image must come only from committed repo state. Uncommitted
# changes to tracked files are built in (nix flakes include them), so record
# them in build-info and warn loudly.
rev() { # repo dir -> "abc1234" or "abc1234 +uncommitted changes"
    local r; r=$(git -C "$1" rev-parse --short HEAD 2>/dev/null) || { echo "not a git repo"; return; }
    if [ -n "$(git -C "$1" status --porcelain --untracked-files=no 2>/dev/null)" ]; then
        echo "$r +uncommitted changes"
    else echo "$r"; fi
}
NIXOS_REV=$(rev "$NIXOS"); DEBIAN_REV=$(rev "$HERE")
case "$NIXOS_REV $DEBIAN_REV" in *uncommitted*)
    echo "    !! WARNING: building with uncommitted changes (gemini-nixos $NIXOS_REV, gemini-debian $DEBIAN_REV)"
    echo "    !! fine for a test image; commit first for a release image" ;;
esac
{
    echo "built: $(date -Is) on $(hostname)"
    echo "gemini-nixos: $NIXOS_REV"
    echo "gemini-debian: $DEBIAN_REV"
    echo "nixos system (modules/firmware source): $SYS"
    echo "kernel: $KVER"
    echo "suite: $DEBIAN_SUITE"
} > "$STAGE/build-info"
echo "    modules: $(du -sh "$STAGE/modules" | cut -f1), firmware: $(du -sh "$STAGE/firmware" | cut -f1)"

# ---- the Gemini files tree (goes into the image AND the update bundle) ----
# overlay/ + device scripts, keymap and the Wi-Fi NVRAM template copied from
# gemini-nixos.
F=$STAGE/files
mkdir -p "$F"
cp -r overlay/. "$F/"
sed -i -e "s|@USB_ADDR@|$USB_ADDR|" -e "s|@USB_GW@|$USB_GW|" \
    "$F/etc/NetworkManager/system-connections/usb0.nmconnection"
# Device scripts, verbatim (gemini-nixos services/scripts/). They call
# busybox devmem, i2cset, iw, modprobe by name — all on Debian's PATH.
SCRIPTS="gemini-gpu-poweron.sh panfrost-load.sh wifi-internal battery-guard.sh
         backlight battstat bq25896-raw.sh gemini-wdt-reboot"
# (cl2-up.sh / cl2-down.sh dropped 2026-10-06: the kernel powers the A72
# cluster itself — gemini-nixos mt6797-cl2-power driver, docs/cpu-dvfs.md.)
mkdir -p "$F/usr/local/sbin"
for s in $SCRIPTS; do
    [ -f "$NIXOS/services/scripts/$s" ] || die "missing $NIXOS/services/scripts/$s"
    cp "$NIXOS/services/scripts/$s" "$F/usr/local/sbin/$s"
done
install -D -m 644 "$NIXOS/config/keymaps/gemini-uk.map" "$F/usr/share/gemini/keymaps/gemini-uk.map"
# The "gemini" xkb layout for X (part 6), verbatim from gemini-nixos.
install -D -m 644 "$NIXOS/config/xkb/symbols/gemini" "$F/usr/share/X11/xkb/symbols/gemini"
install -D -m 644 "$STAGE/build-info" "$F/etc/gemini/build-info"
install_wallpapers
# Wi-Fi NVRAM (MAC + TX calibration): NOT shipped as a record. Each Gemini's
# own is copied from its Android nvdata partition at boot
# (gemini-wifi-nvram.service). The record gemini-nixos carries (from cjdell's
# unit) is only a TEMPLATE for the fallback when nvdata is unreadable; that
# fallback replaces its MAC with one made from the unit's eMMC serial.
install -D -m 644 "$NIXOS/pkgs/gemini-firmware/WIFI_factory.bin" "$F/usr/share/gemini/wifi/WIFI.template"
# Kernel modules changed WITHOUT a new kernel/boot image (CONFIG_MODVERSIONS
# and module signing are off, so a rebuilt module loads into the flashed
# kernel). Shipped in the files tree so the update bundle refreshes them on a
# running Gemini; same path as in the module tree, so no depmod is needed.
#   geminipda-drm.ko: the display scanout driver (2026-10-02 cache sync;
#   2026-10-07 vsync1 = RDMA0 hardware vblank, no tearing). Taken from the
#   same kernel build as everything else, so a full flash always carries the
#   matching module; the bundle copy lets a boot-only update catch up.
MODULE_OVERRIDES="kernel/drivers/gpu/drm/tiny/geminipda-drm.ko"
for m in $MODULE_OVERRIDES; do
    src="$STAGE/modules/$KVER/$m"
    [ -f "$src" ] || die "module override $m not in the module tree (find $STAGE/modules -name 'geminipda*')"
    install -D -m 644 "$src" "$F/usr/lib/modules/$KVER/$m"
done
# @GEMINI_USER@ in the files tree and firstboot/ = the build-time account
# (first-boot setup: Calamares removeuser, sudo rule, greetd automatic login).
grep -rl '@GEMINI_USER@' "$F" | xargs -r sed -i "s/@GEMINI_USER@/$GEMINI_USER/g"
# firstboot/: installed into fresh images only (bin/customize.sh), never into
# the update bundle — a running Gemini must not log in automatically again.
rm -rf "$STAGE/firstboot" && cp -r firstboot "$STAGE/firstboot"
sed -i "s/@GEMINI_USER@/$GEMINI_USER/g" "$STAGE"/firstboot/*
echo "    files tree: $(find "$F" -type f | wc -l) files"
fi # DEVICE

echo "==> 2/3 login"
: > "$STAGE/authorized_keys"
for k in $AUTHORIZED_KEYS; do
    if [ -f "$k" ]; then cat "$k" >> "$STAGE/authorized_keys"; echo "    ssh key: $k"
    else echo "    (skipping missing key $k)"; fi
done
if [ -n "${GEMINI_PASSWORD_HASH:-}" ]; then
    echo "$GEMINI_PASSWORD_HASH" > "$STAGE/password-hash"
else
    while :; do
        read -r -s -p "    password for $GEMINI_USER on the $DEVICE: " p1; echo
        read -r -s -p "    again: " p2; echo
        [ -n "$p1" ] && [ "$p1" = "$p2" ] && break
        echo "    (empty or mismatch — try again)"
    done
    printf '%s' "$p1" | openssl passwd -6 -stdin > "$STAGE/password-hash"
    unset p1 p2
fi
chmod 600 "$STAGE/password-hash"

echo "==> 3/3 Debian $DEBIAN_SUITE rootfs (container; sudo for podman)"
sudo podman run --rm --privileged --security-opt label=disable \
    -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" -e DEVICE="$DEVICE" -e COSMO_RELEASE="${COSMO_RELEASE:-0}" \
    -v "$HERE:/work" \
    docker.io/library/debian:trixie \
    bash /work/bin/in-container.sh

echo
echo "==> done:"
if [ "$DEVICE" = gemini ]; then
    ls -lh out/gemini-debian-rootfs.img out/gemini-update.tar.gz
else
    ls -lh "out/$IMAGE_NAME"
fi
echo "Full flash: docs/flashing.md    Update a running Gemini: docs/updating.md"
