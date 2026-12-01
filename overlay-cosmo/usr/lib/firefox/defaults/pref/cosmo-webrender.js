// Cosmo Communicator: WebRender on Panfrost (Mali-G72), as on the Astro
// (astro-linux618 docs/firefox-perf.md, Findings 1 and 4).
// Mozilla Firefox reads /usr/lib/firefox/defaults/pref/*.js; profiles can
// override these defaults.
// WebRender gives every "Mali*" renderer the ARM-driver workarounds, which
// includes Panfrost: batched texture uploads, copied to the texture cache
// with one glBlitFramebuffer each, and Panfrost 26.1.6 flushes all batches
// around every blit. Draw-call copies avoid the blits.
pref("gfx.webrender.draw-calls-for-texture-copy", true);

// Vsync from Firefox's own timer thread, not Wayland frame callbacks.
// Firefox handles frame callbacks on the parent main thread (GC, chrome JS
// delay them) and drops callbacks that repeat a timestamp, losing frames
// on trivial animations.
pref("widget.wayland.vsync.enabled", false);
