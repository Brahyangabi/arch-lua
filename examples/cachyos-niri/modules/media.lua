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

        -- these three are -git/-bin AUR builds that chaotic-aur already
        -- builds, and modules/repos.lua declares that repo: pacman installs
        -- them instead of paru rebuilding them. Drop the repo and they have
        -- to move back to aurPackages.
        "qimgv-git", "zen-browser-bin", "helium-browser-bin",
      }),
    },
  },
}
