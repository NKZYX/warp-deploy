# WARP dual-stack deployment for mack-a/v2ray-agent

适用于已经完成 mack-a/v2ray-agent 基础安装、并已部署 sing-box 的 VPS。

## 脚本

- `install.sh`：首次部署双栈 WARP WireGuard Endpoint。若本地没有 WARP 注册文件，会调用 `warp-reg` 注册；若已有则复用其身份凭据。
- `update.sh`：更新现有 Endpoint 的 IPv4/IPv6 地址清单，不重新注册 WARP，不改变私钥、Peer、Reserved 或现有路由规则。

## 安装

先完成 mack-a 官方脚本的基础安装，再执行：

```bash
curl -fsSL https://raw.githubusercontent.com/NKZYX/warp-deploy/main/install.sh -o /root/warp-install.sh
chmod 700 /root/warp-install.sh
bash /root/warp-install.sh
```

脚本会依次提示输入完整 IPv4、IPv6 地址清单。每组均为一行，使用英文逗号 `,` 分隔，不带 `/32` 或 `/128`。例如：

```text
IPv4: 162.159.192.1,162.159.193.1
IPv6: 2606:4700:110:xxxx::1,2606:4700:110:xxxx::2
```

以上仅为格式示例，请输入你实际要配置的地址。脚本会校验地址族、格式和重复项，并分别自动添加 `/32`、`/128`。

## 更新地址清单

```bash
curl -fsSL https://raw.githubusercontent.com/NKZYX/warp-deploy/main/update.sh -o /root/warp-update.sh
chmod 700 /root/warp-update.sh
bash /root/warp-update.sh
```

更新时同样要求输入完整 IPv4 和 IPv6 清单。**每次更新均全量覆盖旧清单，不追加、不保留未再次输入的旧地址。**

## 注意事项

- 两个脚本均要求 root；需要 `jq`、`python3`、`systemctl` 和 mack-a 安装的 sing-box。
- 地址输入为空、包含空项、格式错误、地址族错误或重复地址时，脚本会终止，不修改现有配置。
- WARP 私钥、公钥及 Reserved 从本机 `/etc/v2ray-agent/warp/config` 读取；该文件不得上传至公开仓库。
- 不要提交 VPS 的 sing-box 配置、UUID、密码、私钥、证书或其他凭据。
- `install.sh` 会复用已有 WARP 注册身份，不会因重新运行而自动注册新身份。
- 安装时会保留配置目录中的其他 JSON 片段原样不动；用户现有的路由规则由用户自行维护。
- 两个脚本均先生成候选配置并执行 `sing-box check`，通过后才应用；服务重启失败时会尝试回滚。
- 脚本只负责创建或更新 `warp_dualstack.json` 这个 WARP Endpoint 片段。不会内置、读取、创建、覆盖或删除任何域名分流规则，也不会读取旧的 IPv4/IPv6 route 片段。
- Cloudflare WARP Peer Endpoint 固定为 `162.159.192.1:2408`。
