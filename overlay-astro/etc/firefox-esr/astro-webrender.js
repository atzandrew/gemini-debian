// Astro Slide: WebRender on Panfrost (astro-linux618 docs/firefox-perf.md).
// WebRender gives every "Mali*" renderer the ARM-driver workarounds, which
// includes Panfrost ("Mali-G57 MC4 (Panfrost)"): batched texture uploads,
// copied to the texture cache with one glBlitFramebuffer each. Panfrost
// flushes all batches around every blit (~400 flushes per frame for 10
// rotating text lines: 4.2 fps). Draw-call copies: 53 fps.
pref("gfx.webrender.draw-calls-for-texture-copy", true);
