-- modules/users.lua -- the human account.
--
-- Passwords are not declarable yet (the secrets backend is milestone 4), so
-- this module converges groups, shell and comment; `apply` reports a blocked
-- action if you declare hashedPasswordFile, rather than pretend.

return {
  config = {
    users = {
      users = {
        brahyan = {
          groups = { "wheel", "video", "audio", "input", "docker" },
          shell = "/bin/zsh",
          comment = "Brahyan",
        },
      },
    },
  },
}
