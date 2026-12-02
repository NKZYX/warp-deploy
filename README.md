# WARP dual-stack deployment for mack-a/v2ray-agent

This repository contains two scripts for a VPS where mack-a/v2ray-agent has
already installed sing-box.

## Files

- `install.sh`: registers WARP once if no local registration file exists, then
  installs one dual-stack WireGuard endpoint and the two domain-routing rules.
- `update.sh`: updates only the IPv4/IPv6 tunnel addresses. It never invokes
  `warp-reg` and never changes the WireGuard private key, peer key, peer address,
  reserved bytes, or routing rules.

## Install

Run the upstream mack-a installer first and finish setting up sing-box. Then:

```bash
curl -fsSL https://raw.githubusercontent.com/OWNER/REPO/main/install.sh -o /root/warp-install.sh
chmod 700 /root/warp-install.sh
bash /root/warp-install.sh
```

Replace `OWNER/REPO` with the actual GitHub repository path.

The script supports `x86_64/amd64` (`main-linux-amd64`) and
`aarch64/arm64` (`main-linux-arm64`). It uses the `badafans/warp-reg` v1.0
release asset, matching the mack-a installer mapping.

## Update addresses

By default, `update.sh` reads `v4` and `v6` from
`/etc/v2ray-agent/warp/config` and synchronizes the endpoint fragment:

```bash
bash update.sh
```

To supply changed addresses explicitly:

```bash
bash update.sh --ipv4 172.16.0.2 --ipv6 2606:4700:....
```

Explicit address values update the sing-box endpoint only; they do not rewrite
the registration file. A later no-argument run will therefore use the addresses
in that registration file again.

## Safety and operational notes

- Run as `root`.
- Do not commit `/etc/v2ray-agent/warp/config`, generated sing-box config,
  private keys, UUIDs, passwords, certificates, or any other VPS secrets.
- `install.sh` reuses an existing WARP registration file; it does not
  automatically register a replacement identity.
- Both scripts build a candidate merged config and run `sing-box check` before
  replacing the active config. They keep a timestamped backup and attempt
  rollback if the service restart fails.
- The scripts manage only their three `warp_*` fragments and the four legacy
  `wireguard_endpoints_IPv4/IPv6` fragments. Unrelated mack-a fragments are
  retained.
- The routing regex arrays are copied from the existing mack-a WARP route
  fragments when their expected lengths (19 and 54) are present. On a clean
  installation, the built-in lists are used.
- The Cloudflare peer endpoint is pinned to `162.159.192.1:2408`, matching the
  existing configuration discussed during setup.
- Review scripts before running them on a production VPS. The `warp-reg`
  executable is downloaded from a third-party GitHub release.
