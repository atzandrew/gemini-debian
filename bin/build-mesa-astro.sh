#!/usr/bin/env bash
# Build Debian's trixie-backports Mesa (the Astro's and the Cosmo's Mesa)
# with the gemini-debian panfrost patches (Hydra, rootless podman).
#
#   bash bin/build-mesa-astro.sh     # ~30-60 min; -> out/mesa-astro/*.deb
#
# Both images install out/mesa-astro (bin/customize.sh, held). Patches, in
# order (MESA_PATCHES); the version suffix is +astro6:
#  1 keep-transcendental-branches: Bifrost/Valhall peephole-select keeps
#    branches holding pow/exp/log (KWin colour shader 2.6x fragment time on
#    the Astro's Mali-G57; astro-linux618 docs/frame-pacing.md).
#  2 mtk-detile-compute-batch: MTK untile in a compute-only batch.
#  3 mtk-tiled-planes-not-external-only: KWin NV12 video was dark green.
#  4 mtk-detile-16b-rows: MTK untile copies 16-byte tile rows.
#  5 blit-texture-transfers: Mesa MR !42613 backport, GPU PBO uploads.
#  6 blit-feedback-loops: upstream 4fd93a00, no flush-all around blits.
#  7 lazy-index-cache: index range cache for buffers not created as index
#    buffers (Chromium WebGL 29 -> 54 fps; panfrost never cached ANGLE's
#    GL_ARRAY_BUFFER uploads).
# (5, 6: astro-linux618 docs/firefox-perf.md Finding 3; on the Cosmo's
# Mali-G72 too: Canvas Lines c=1 27 -> 50 fps, uploads pixel-exact.)
set -euo pipefail
HERE=$(cd "$(dirname "$0")/.." && pwd)
cd "$HERE"
source ./config.env
die() { echo "!! $*" >&2; exit 1; }
MESA_PATCHES="keep-transcendental-branches mtk-detile-compute-batch mtk-tiled-planes-not-external-only mtk-detile-16b-rows blit-texture-transfers blit-feedback-loops lazy-index-cache"
rm -rf build/mesa-astro; mkdir -p build/mesa-astro out
for p in $MESA_PATCHES; do
    f=patches/mesa-panfrost-$p-26.1.6.patch
    [ -f "$f" ] || die "missing $f"
    cp "$f" "build/mesa-astro/astro-panfrost-$p.patch"
    echo "astro-panfrost-$p.patch" >> build/mesa-astro/series
done
rm -rf out/mesa-astro.new
echo "==> building Mesa in a debian:$DEBIAN_SUITE container (rootless podman)"
podman run --rm --security-opt label=disable \
    -v "$HERE:/work" \
    docker.io/library/debian:trixie \
    bash /work/bin/mesa-astro-in-container.sh
rm -rf out/mesa-astro && mv out/mesa-astro.new out/mesa-astro
echo "==> done: out/mesa-astro/"
ls -1 out/mesa-astro
