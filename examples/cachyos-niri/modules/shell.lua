-- modules/shell.lua -- zsh, the terminal, and the CLI tools that replace the
-- GNU ones. Gated on shell.enable so a headless host can import the profile
-- and skip all of it.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.shell.enable end, {
        -- shell
        "zsh", "zsh-antidote", "zsh-completions", "zsh-syntax-highlighting",
        "zsh-autosuggestions", "starship", "atuin", "zoxide", "fzf",
        -- terminal
        "kitty", "kitty-shell-integration", "kitty-terminfo", "tmux", "zellij",
        -- replace the usual suspects
        "eza", "bat", "fd", "ripgrep", "sd", "dust", "duf", "procs", "bottom",
        "tealdeer", "just", "entr", "jq", "yq", "tree", "watch", "file", "less",
        -- editing from a terminal
        "neovim", "tree-sitter", "tree-sitter-cli", "tree-sitter-lua",
        "tree-sitter-markdown", "tree-sitter-vim", "tree-sitter-query",
        "git", "lazygit", "delta", "github-cli",
      }),
    },
  },
}
