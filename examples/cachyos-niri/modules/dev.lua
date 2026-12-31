-- modules/dev.lua -- toolchains. Deliberately broad: this machine builds
-- packages, so the compilers are not optional extras.

return {
  config = {
    archLua = {
      packages = lib.mkIf(function(cfg) return cfg.dev.enable end, {
        -- C / C++ / build
        "gcc", "clang", "lld", "llvm", "llvm-libs", "cmake", "meson", "ninja",
        "make", "pkgconf", "autoconf", "automake", "libtool", "bison", "flex",
        "gdb", "valgrind", "strace", "ccache", "debugedit", "fakeroot",
        -- rust / go / node
        "rust", "rust-analyzer", "go", "gopls", "nodejs", "npm", "pnpm", "deno",
        "bun", "typescript", "node-gyp",
        -- python
        "python", "python-pip", "python-pipx", "python-virtualenv", "uv",
        "python-requests", "python-click", "python-rich",
        -- jvm / .net
        "jdk21-openjdk", "jdk8-openjdk", "jre8-openjdk", "maven", "gradle",
        "dotnet-sdk-6.0", "dotnet-runtime-6.0",
        -- lua, since this is a Lua project
        "lua", "lua54", "lua53", "lua51", "luajit", "luarocks",
        -- editors / lsp
        "neovim", "tree-sitter", "tree-sitter-cli",
      }),
    },
  },
}
