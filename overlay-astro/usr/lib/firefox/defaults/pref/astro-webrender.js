// Astro Slide: WebRender on Panfrost (astro-linux618 docs/firefox-perf.md).
// Mozilla Firefox reads /usr/lib/firefox/defaults/pref/*.js (was
// /etc/firefox-esr with Debian's ESR until 2026-12-01).
// WebRender gives every "Mali*" renderer the ARM-driver workarounds, which
// includes Panfrost ("Mali-G57 MC4 (Panfrost)"): batched texture uploads,
// copied to the texture cache with one glBlitFramebuffer each. Panfrost
// flushes all batches around every blit (~400 flushes per frame for 10
// rotating text lines: 4.2 fps). Draw-call copies: 53 fps.
pref("gfx.webrender.draw-calls-for-texture-copy", true);

// Vsync from Firefox's own timer thread, not Wayland frame callbacks.
// Firefox handles frame callbacks on the parent main thread (GC, chrome JS
// delay them) and drops callbacks that repeat a timestamp: 30-76 missed
// frames per 10 s on a trivial animation, MotionMark 13.6-26.5. Software
// vsync: 1-3 missed, MotionMark 150.6; no extra cost when minimized
// (astro-linux618 docs/firefox-perf.md, Finding 4).
pref("widget.wayland.vsync.enabled", false);
