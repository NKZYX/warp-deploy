#!/usr/bin/env bash
# Replace the complete IPv4/IPv6 address lists of the existing WARP endpoint.
set -Eeuo pipefail
umask 077

readonly BASE="/etc/v2ray-agent"
readonly CONF_DIR="${BASE}/sing-box/conf"
readonly FRAG_DIR="${CONF_DIR}/config"
readonly SB="${BASE}/sing-box/sing-box"
readonly ENDPOINT_FILE="${FRAG_DIR}/warp_dualstack.json"

log() { printf '[warp-update] %s\n' "$*"; }
die() { printf '[warp-update] ERROR: %s\n' "$*" >&2; exit 1; }

parse_address_list() {
  local raw="$1" family="$2"
  python3 - "$raw" "$family" <<'PYADDR'
import ipaddress, json, sys
raw, family = sys.argv[1], int(sys.argv[2])
items = raw.split(',')
if not raw.strip() or any(not item.strip() for item in items):
    raise SystemExit('地址清单不能为空，且不能包含连续逗号或首尾逗号')
result, seen = [], set()
for item in items:
    try:
        addr = ipaddress.ip_address(item.strip())
    except ValueError:
        raise SystemExit(f'无效 IP 地址：{item.strip()}')
    if addr.version != family:
        raise SystemExit(f'地址族不匹配：{item.strip()}')
    normalized = str(addr)
    if normalized in seen:
        raise SystemExit(f'地址重复：{normalized}')
    seen.add(normalized)
    result.append(normalized)
print(json.dumps(result, separators=(',', ':')))
PYADDR
}

main() {
  [[ $EUID -eq 0 ]] || die '请使用 root 运行'
  (($# == 0)) || die '本脚本不接受命令行地址参数，请按提示输入两组完整地址清单'
  command -v jq >/dev/null 2>&1 || die '缺少 jq'
  command -v python3 >/dev/null 2>&1 || die '缺少 python3'
  command -v systemctl >/dev/null 2>&1 || die '缺少 systemctl'
  [[ -x "$SB" ]] || die "未找到 sing-box：${SB}"
  [[ -s "$ENDPOINT_FILE" ]] || die '未找到双栈 Endpoint 片段，请先运行 install.sh'

  local raw4 raw6 ipv4_json ipv6_json
  printf '\n请输入完整的 IPv4 Endpoint 地址清单（英文逗号 , 分隔，不带掩码）：\n'
  IFS= read -r -p 'IPv4: ' raw4 || die '未读取到 IPv4 地址清单'
  printf '\n请输入完整的 IPv6 Endpoint 地址清单（英文逗号 , 分隔，不带掩码）：\n'
  IFS= read -r -p 'IPv6: ' raw6 || die '未读取到 IPv6 地址清单'
  ipv4_json="$(parse_address_list "$raw4" 4)" || die 'IPv4 地址清单校验失败'
  ipv6_json="$(parse_address_list "$raw6" 6)" || die 'IPv6 地址清单校验失败'

  local work stamp backup
  work="$(mktemp -d "${CONF_DIR}/.warp-update.XXXXXX")"
  trap 'rm -rf "${work:-}"' EXIT
  stamp="$(date +%Y%m%d_%H%M%S)"
  backup="${CONF_DIR}/warp-update-backup-${stamp}"
  mkdir -p "$backup"
  cp -a "$ENDPOINT_FILE" "$backup/"
  cp -a "${CONF_DIR}/config.json" "$backup/" 2>/dev/null || true

  # Full replacement: no old endpoint addresses are retained.
  jq --argjson ipv4 "$ipv4_json" --argjson ipv6 "$ipv6_json" \
    'if (.endpoints | length) == 1 and .endpoints[0].type == "wireguard"
     then .endpoints[0].address = ([$ipv4[] | . + "/32"] + [$ipv6[] | . + "/128"])
     else error("Endpoint 结构与预期不符")
     end' \
    "$ENDPOINT_FILE" >"${work}/warp_dualstack.json" ||
    die '更新 Endpoint 地址失败'
  chmod 600 "${work}/warp_dualstack.json"

  mkdir -p "${work}/fragments"
  while IFS= read -r -d '' f; do
    if [[ "$(basename "$f")" == 'warp_dualstack.json' ]]; then
      cp -a "${work}/warp_dualstack.json" "${work}/fragments/"
    else
      cp -a "$f" "${work}/fragments/"
    fi
  done < <(find "$FRAG_DIR" -maxdepth 1 -type f -name '*.json' -print0)

  "$SB" merge "${work}/candidate-config.json" \
    -C "${work}/fragments/" -D "${CONF_DIR}/" ||
    die 'sing-box merge 失败；当前配置未修改'
  "$SB" check -c "${work}/candidate-config.json" -D "${CONF_DIR}/" ||
    die 'sing-box check 未通过；当前配置未修改'

  install -m 600 "${work}/warp_dualstack.json" "$ENDPOINT_FILE"
  install -m 600 "${work}/candidate-config.json" "${CONF_DIR}/config.json"

  if ! systemctl restart sing-box.service || ! systemctl is-active --quiet sing-box.service; then
    log '重启失败，恢复旧配置'
    cp -a "$backup/warp_dualstack.json" "$ENDPOINT_FILE"
    if [[ -f "$backup/config.json" ]]; then
      cp -a "$backup/config.json" "${CONF_DIR}/config.json"
    fi
    systemctl restart sing-box.service || true
    die "更新失败，已尝试回滚。备份：${backup}"
  fi

  log "完整地址清单更新成功：IPv4 $(jq 'length' <<<"$ipv4_json") 个，IPv6 $(jq 'length' <<<"$ipv6_json") 个"
  log '本次输入已完全替换旧地址清单；未重新注册 WARP，未修改 WireGuard 凭据、Peer 或路由规则'
  log "备份位置：${backup}"
}

main "$@"
