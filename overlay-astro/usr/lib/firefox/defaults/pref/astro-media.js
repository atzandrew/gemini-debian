// Astro Slide: hardware video decode (VA-API over the V4L2 stateless decoder,
// see /etc/environment.d/90-astro-vaapi.conf). Defaults, profiles can override.
// Firefox only enables VA-API by itself on Intel/AMD drivers.
pref("media.ffmpeg.vaapi.enabled", true);
pref("media.hardware-video-decoding.force-enabled", true);
pref("widget.dmabuf.force-enabled", true);
// No hardware AV1 on MT6873 (stock Android and the MT8192 SCP firmware agree):
// without this YouTube serves AV1, decoded in software. VP9/H.264 are hardware.
pref("media.av1.enabled", false);
