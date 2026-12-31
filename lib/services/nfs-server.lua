-- services.nfs-server -- NFS exports for the local network.

return {
  name = "nfs-server",
  summary = "nfs-server enabled (NFSv4 capable); exports stay in /etc/exports.",

  packages = { "nfs-utils" },
  units = { "nfs-server.service" },

  warnings = {
    "/etc/exports is package-owned and empty: declare the shares there "
    .. "(`/srv/nfs 192.168.1.0/24(rw,no_subtree_check)`), then `exportfs -ra`.",
    "NFS has no user authentication: anything that mounts an export does so with the "
    .. "server's uids. Keep it inside the LAN, or use NFSv4 with Kerberos.",
  },
}
