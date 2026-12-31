-- modules/media.lua -- playback, capture, painting, conversion.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.media.enable end, {
        "mpv", "vlc", "vlc-plugins-all", "ffmpeg", "ffmpegthumbnailer",
        "obs-studio", "krita", "imagemagick", "graphicsmagick",
        "yt-dlp", "yt-dlp-ejs", "spotify-launcher", "localsend",
        "gimp", "libheif", "libjxl", "libavif", "webp-pixbuf-loader",
        "poppler", "zathura", "zathura-pdf-mupdf",
      }),

      aurPackages = lib.mkIf(function(cfg) return cfg.media.enable end, {
        "qimgv-git", "zen-browser-bin", "helium-browser-bin",
      }),
    },
  },
}
