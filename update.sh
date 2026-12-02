#!/usr/bin/env bash
# Update only the IPv4/IPv6 tunnel addresses of the existing WARP endpoint.
# Does not run warp-reg and does not alter WireGuard keys, peer, reserved, or routes.
set -Eeuo pipefail
umask 077

readonly BASE="/etc/v2ray-agent"
readonly CONF_DIR="${BASE}/sing-box/conf"
readonly FRAG_DIR="${CONF_DIR}/config"
readonly SB="${BASE}/sing-box/sing-box"
readonly REG_FILE="${BASE}/warp/config"
readonly ENDPOINT_FILE="${FRAG_DIR}/warp_dualstack.json"

log() { printf '[warp-update] %s\n' "$*"; }
die() { printf '[warp-update] ERROR: %s\n' "$*" >&2; exit 1; }

field() {
  local key="$1"
  awk -F: -v key="$key" '
    $1 == key {
      sub(/^[^:]*:[[:space:]]*/, "")
      sub(/[[:space:]]+$/, "")
      print
      exit
    }
  ' "$REG_FILE"
}
validate_ipv4() {
  local ip="$1"
  [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
  awk -F. '{for (i=1;i<=4;i++) if ($i<0 || $i>255) exit 1}' <<<"$ip"
}
validate_ipv6() { [[ "$1" == *:* && "$1" =~ ^[0-9A-Fa-f:]+$ ]]; }

ipv4=""
ipv6=""
while (($#)); do
  case "$1" in
    --ipv4) (($# >= 2)) || die "--ipv4 缺少参数"; ipv4="$2"; shift 2 ;;
    --ipv6) (($# >= 2)) || die "--ipv6 缺少参数"; ipv6="$2"; shift 2 ;;
    -h|--help)
      cat <<'HELP'
用法：
  sudo bash update.sh
  sudo bash update.sh --ipv4 172.16.0.2 --ipv6 2606:4700:....
不带参数时，从 /etc/v2ray-agent/warp/config 读取 v4/v6。
带参数时，只更新指定地址；未指定的地址仍从注册文件读取。
不会重新注册 WARP，也不会修改私钥、公钥、Peer、Reserved 或路由规则。
HELP
      exit 0 ;;
    *) die "未知参数：$1" ;;
  esac
done

main() {
  [[ $EUID -eq 0 ]] || die "请使用 root 运行"
  command -v jq >/dev/null 2>&1 || die "缺少 jq"
  command -v systemctl >/dev/null 2>&1 || die "缺少 systemctl"
  [[ -x "$SB" ]] || die "未找到 sing-box：${SB}"
  [[ -s "$REG_FILE" ]] || die "未找到 WARP 注册文件：${REG_FILE}"
  [[ -s "$ENDPOINT_FILE" ]] || die "未找到双栈 Endpoint 片段，请先运行 install.sh"

  [[ -n "$ipv4" ]] || ipv4="$(field v4)"
  [[ -n "$ipv6" ]] || ipv6="$(field v6)"
  validate_ipv4 "$ipv4" || die "IPv4 地址格式异常"
  validate_ipv6 "$ipv6" || die "IPv6 地址格式异常"

  local work stamp backup
  work="$(mktemp -d "${CONF_DIR}/.warp-update.XXXXXX")"
  trap 'rm -rf "${work:-}"' EXIT
  stamp="$(date +%Y%m%d_%H%M%S)"
  backup="${CONF_DIR}/warp-update-backup-${stamp}"
  mkdir -p "$backup"
  cp -a "$ENDPOINT_FILE" "$backup/"
  cp -a "${CONF_DIR}/config.json" "$backup/" 2>/dev/null || true

  # Change only the address array; all credentials and peer fields remain byte-for-byte values.
  jq --arg v4 "${ipv4}/32" --arg v6 "${ipv6}/128" \
    'if (.endpoints | length) == 1 and .endpoints[0].type == "wireguard"
     then .endpoints[0].address = [$v4, $v6]
     else error("Endpoint 结构与预期不符")
     end' \
    "$ENDPOINT_FILE" >"${work}/${ENDPOINT_FILE}" ||
    die "更新 Endpoint 地址失败"
  chmod 600 "${work}/${ENDPOINT_FILE}"

  mkdir -p "${work}/fragments"
  while IFS= read -r -d '' f; do
    if [[ "$(basename "$f")" == "warp_dualstack.json" ]]; then
      cp -a "${work}/${ENDPOINT_FILE}" "${work}/fragments/"
    else
      cp -a "$f" "${work}/fragments/"
    fi
  done < <(find "$FRAG_DIR" -maxdepth 1 -type f -name '*.json' -print0)

  "$SB" merge "${work}/candidate-config.json" \
    -C "${work}/fragments/" -D "${CONF_DIR}/" ||
    die "sing-box merge 失败；当前配置未修改"
  "$SB" check -c "${work}/candidate-config.json" -D "${CONF_DIR}/" ||
    die "sing-box check 未通过；当前配置未修改"

  install -m 600 "${work}/${ENDPOINT_FILE}" "$ENDPOINT_FILE"
  install -m 600 "${work}/candidate-config.json" "${CONF_DIR}/config.json"

  if ! systemctl restart sing-box.service || ! systemctl is-active --quiet sing-box.service; then
    log "重启失败，恢复旧配置"
    cp -a "$backup/warp_dualstack.json" "$ENDPOINT_FILE"
    if [[ -f "$backup/config.json" ]]; then
      cp -a "$backup/config.json" "${CONF_DIR}/config.json"
    fi
    systemctl restart sing-box.service || true
    die "更新失败，已尝试回滚。备份：${backup}"
  fi

  log "地址更新成功：IPv4 ${ipv4}/32；IPv6 ${ipv6}/128"
  log "未重新注册 WARP，未修改任何 WireGuard 凭据或路由规则"
  log "备份位置：${backup}"
}

main "$@"
