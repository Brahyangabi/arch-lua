-- hosts/workstation.lua -- imports plus this machine's answers.
--
-- Two of the imports come from `input:shared`, which is a different directory
-- (and, in a real setup, a different repository). Nothing about them is
-- special: they declare options and set config, exactly like modules/*.lua.

return {
  imports = {
    "modules/base.lua",
    "input:shared/modules/audio.lua",
    "input:shared/modules/dev.lua",
  },

  config = {
    archLua = {
      hostName = "workstation",
      packages = { "zsh", "htop", "unzip" },
    },

    audio = {
      bluetooth = true,   -- this machine has headphones
      quantum = 256,      -- and someone here cares about latency
    },

    dev = {
      languages = { "lua", "rust", "zig" },
    },

    users = {
      users = {
        brahyan = { groups = { "wheel", "video", "audio" }, shell = "/bin/zsh" },
      },
    },

    files = {
      ["/etc/greeting"] = { text = "hello from the profile\n", mode = "0644" },
    },
  },
}
