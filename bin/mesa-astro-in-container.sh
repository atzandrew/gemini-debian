#!/usr/bin/env bash
# Runs INSIDE the debian:trixie container started by bin/build-mesa-astro.sh.
set -euo pipefail
source /work/config.env
export DEBIAN_FRONTEND=noninteractive
P=/work/build/mesa-astro   # patches + series, from bin/build-mesa-astro.sh
OUT=/work/out/mesa-astro.new
WANT=26.1.6-1~bpo13+1

sed -i 's/^Types: deb$/Types: deb deb-src/' /etc/apt/sources.list.d/debian.sources
cat > /etc/apt/sources.list.d/backports.sources <<'SRC'
Types: deb deb-src
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
apt-get update -qq
apt-get install -y -qq --no-install-recommends dpkg-dev fakeroot ca-certificates patch >/dev/null

mkdir -p /src && cd /src
echo "    fetching Debian mesa $WANT source (trixie-backports)"
apt-get source -qq -t trixie-backports "mesa=$WANT"
cd /src/mesa-*/
VER=$(dpkg-parsechangelog -S Version)
echo "    Debian mesa: $VER"
[ "$VER" = "$WANT" ] || { echo "!! patch is for $WANT, got $VER"; exit 1; }

echo "    checking the patches apply, in order"
while read -r f; do
    patch -p1 -s --dry-run < "$P/$f" >/dev/null || { echo "!! $f does not apply to $VER (after the ones before it)"; exit 1; }
    patch -p1 -s < "$P/$f"
done < "$P/series"
tac "$P/series" | while read -r f; do patch -p1 -s -R < "$P/$f"; done
# dpkg-source applies them from debian/patches/series
while read -r f; do
    cp "$P/$f" debian/patches/
    echo "$f" >> debian/patches/series
done < "$P/series"

NEW="${VER}+astro5"
{
  printf 'mesa (%s) %s-backports; urgency=medium\n\n' "$NEW" "$DEBIAN_SUITE"
  printf '  * gemini-debian panfrost patches (Astro Slide Mali-G57, Cosmo Mali-G72):\n'
  while read -r f; do printf '    - %s\n' "$f"; done < "$P/series"
  printf '    (gemini-debian patches/, see bin/build-mesa-astro.sh)\n\n'
  printf ' -- gemini-debian <root@gemini>  %s\n\n' "$(date -R)"
  cat debian/changelog
} > /tmp/changelog && mv /tmp/changelog debian/changelog

echo "    installing build dependencies (large, from trixie as Debian's backports build)"
# From trixie, not -t trixie-backports: the result must keep the library
# dependencies of Debian's own 26.1.6~bpo13 packages (libwayland-client0 >=
# 1.23 etc.), else it pulls more than Mesa from backports onto the device.
# The one build-dep trixie lacks (header-only, no runtime dependency):
apt-get install -y -qq -t trixie-backports directx-headers-dev >/dev/null
apt-get build-dep -y -qq ./ >/dev/null

echo "    building $NEW with $(nproc) jobs"
DEB_BUILD_OPTIONS="nocheck noddebs parallel=$(nproc)" dpkg-buildpackage -b -us -uc

mkdir -p "$OUT"
cp /src/*.deb "$OUT/"
echo "    built $(ls "$OUT" | wc -l) packages"
