#!/usr/bin/env bash
# Deploy one dual-stack Cloudflare WARP WireGuard endpoint into mack-a sing-box.
# Run as root AFTER mack-a/v2ray-agent has installed sing-box.
set -Eeuo pipefail
umask 077

readonly BASE="/etc/v2ray-agent"
readonly WARP_DIR="${BASE}/warp"
readonly CONF_DIR="${BASE}/sing-box/conf"
readonly FRAG_DIR="${CONF_DIR}/config"
readonly SB="${BASE}/sing-box/sing-box"
readonly REG_FILE="${WARP_DIR}/config"
readonly REG_BIN="${WARP_DIR}/warp-reg"
readonly ENDPOINT_FILE="warp_dualstack.json"
readonly ROUTE_FILE="warp_dualstack_route.json"
readonly GOOGLE_ROUTE_FILE="warp_google_route.json"
readonly ENDPOINT_TAG="warp_dualstack"
readonly PEER_ADDRESS="162.159.192.1"
readonly PEER_PORT="2408"
readonly PEER_PUBLIC_KEY="bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo="

log() { printf '[warp-deploy] %s\n' "$*"; }
die() { printf '[warp-deploy] ERROR: %s\n' "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "缺少命令：$1"; }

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
  awk -F. '{
    for (i=1; i<=4; i++) if ($i < 0 || $i > 255) exit 1
  }' <<<"$ip"
}

parse_address_list() {
  local raw="$1" family="$2"
  python3 - "$raw" "$family" <<'PYADDR'
import ipaddress, json, sys
raw, family = sys.argv[1], int(sys.argv[2])
items = raw.split(',')
if not raw.strip() or any(not item.strip() for item in items):
    raise SystemExit('地址清单不能为空，且不能包含连续逗号或首尾逗号')
result = []
seen = set()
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

prompt_address_lists() {
  local raw4 raw6
  printf '\n请输入完整的 IPv4 Endpoint 地址清单（英文逗号 , 分隔，不带掩码）：\n'
  IFS= read -r -p 'IPv4: ' raw4 || die '未读取到 IPv4 地址清单'
  printf '\n请输入完整的 IPv6 Endpoint 地址清单（英文逗号 , 分隔，不带掩码）：\n'
  IFS= read -r -p 'IPv6: ' raw6 || die '未读取到 IPv6 地址清单'
  ipv4_json="$(parse_address_list "$raw4" 4)" || die 'IPv4 地址清单校验失败'
  ipv6_json="$(parse_address_list "$raw6" 6)" || die 'IPv6 地址清单校验失败'
}

download_warp_reg() {
  local asset=""
  case "$(uname -m)" in
    x86_64|amd64) asset="main-linux-amd64" ;;
    aarch64|armv8*) asset="main-linux-arm64" ;;
    *) die "暂不支持 CPU 架构：$(uname -m)" ;;
  esac

  need curl
  mkdir -p "$WARP_DIR"
  local tmp="${REG_BIN}.download.$$"
  log "下载 warp-reg（${asset}）"
  curl -fL --retry 3 --connect-timeout 15 \
    "https://github.com/badafans/warp-reg/releases/download/v1.0/${asset}" \
    -o "$tmp"
  [[ -s "$tmp" ]] || die "warp-reg 下载文件为空"
  chmod 700 "$tmp"
  if ! file "$tmp" 2>/dev/null | grep -q 'ELF'; then
    rm -f "$tmp"
    die "下载文件不是 ELF 可执行文件；请检查 GitHub Release 资产"
  fi
  mv -f "$tmp" "$REG_BIN"
  chmod 700 "$REG_BIN"
}

register_if_needed() {
  mkdir -p "$WARP_DIR"
  chmod 700 "$WARP_DIR"

  if [[ -s "$REG_FILE" ]]; then
    log "发现已有 WARP 注册文件，复用现有身份，不重新注册"
    chmod 600 "$REG_FILE"
    return
  fi

  [[ -x "$REG_BIN" ]] || download_warp_reg
  log "执行一次 WARP 注册（注册凭据不会输出到终端）"
  local tmp="${REG_FILE}.new.$$"
  if ! "$REG_BIN" >"$tmp"; then
    rm -f "$tmp"
    die "warp-reg 注册失败"
  fi
  chmod 600 "$tmp"
  [[ -s "$tmp" ]] || { rm -f "$tmp"; die "warp-reg 未生成注册信息"; }
  mv -f "$tmp" "$REG_FILE"
}

# Defaults are used on a clean VPS. If legacy mack-a route fragments exist,
# their arrays are read and preserved verbatim instead.
default_app_regex='[
".*anthropic\\.com.*",
".*bytedance\\.com.*",
".*bytegecko\\.com.*",
".*byteoversea\\.com.*",
".*chatgpt\\.com.*",
".*claude\\.ai.*",
".*github\\.com.*",
".*githubusercontent\\.com.*",
".*ibytedt\\.com.*",
".*mail\\.traeai\\.us.*",
".*openai\\.com.*",
".*pstatp\\.com.*",
".*sentry\\.io.*",
".*snssdk\\.com.*",
".*tiktokcdn\\.com.*",
".*trae\\.ai.*",
".*traeai\\.us.*",
".*visualstudio\\.com.*",
".*x\\.com.*"
]'
default_google_regex='[
".*accounts\\.google\\.com.*",
".*ai\\.google\\.dev.*",
".*aistudio\\.google\\.com.*",
".*alkalicontent-pa\\.clients6\\.google\\.com.*",
".*alkalimakersuite-pa\\.clients6\\.google\\.com.*",
".*android\\.clients\\.google\\.com.*",
".*android\\.com.*",
".*apis\\.google\\.com.*",
".*app-measurement\\.com.*",
".*assistant-pa\\.googleapis\\.com.*",
".*bard\\.google\\.com.*",
".*chat\\.google\\.com.*",
".*chat-pa\\.googleapis\\.com.*",
".*clients1\\.google\\.com.*",
".*clients2\\.google\\.com.*",
".*clients3\\.google\\.com.*",
".*clients4\\.google\\.com.*",
".*clients6\\.google\\.com.*",
".*cloud\\.google\\.com.*",
".*connectivitycheck\\.gstatic\\.com.*",
".*content-adpc\\.googleapis\\.com.*",
".*doubleclick\\.net.*",
".*g\\.co.*",
".*gemini\\.google\\.com.*",
".*generativelanguage\\.googleapis\\.com.*",
".*ggpht\\.com.*",
".*goo\\.gl.*",
".*googleadservices\\.com.*",
".*googleapis\\.com.*",
".*google-assistant-common\\.googleapis\\.com.*",
".*google\\.cn.*",
".*google\\.com\\.hk.*",
".*googleusercontent\\.com.*",
".*googlezip\\.net.*",
".*g\\.page.*",
".*gstatic\\.com.*",
".*gvt1\\.com.*",
".*gvt2\\.com.*",
".*gvt3\\.com.*",
".*gvt5\\.com.*",
".*gvt6\\.com.*",
".*history\\.google\\.com.*",
".*labs\\.google.*",
".*myaccount\\.google\\.com.*",
".*notebooklm\\.google.*",
".*notebooklm\\.google\\.com.*",
".*pkg\\.dev.*",
".*play\\.google-apis\\.com.*",
".*play\\.google\\.com.*",
".*proactivebackend-pa\\.googleapis\\.com.*",
".*services\\.google\\.com.*",
".*www\\.google\\.com.*",
".*xn--ngstr-lra8j\\.com.*",
".*1e100\\.net.*"
]'

extract_regex() {
  local src="$1" expected="$2" fallback="$3"
  if [[ -s "$src" ]] && jq -e \
      --argjson n "$expected" \
      '(.route.rules | length) == 1 and
       (.route.rules[0].domain_regex | type) == "array" and
       (.route.rules[0].domain_regex | length) == $n' \
      "$src" >/dev/null 2>&1; then
    jq -c '.route.rules[0].domain_regex' "$src"
  else
    printf '%s' "$fallback" | jq -c .
  fi
}

atomic_apply() {
  local work="$1"
  local stamp backup candidate
  stamp="$(date +%Y%m%d_%H%M%S)"
  backup="${CONF_DIR}/warp-backup-${stamp}"
  candidate="${work}/candidate-config.json"

  mkdir -p "$backup"
  cp -a "$FRAG_DIR" "$backup/fragments"
  [[ ! -f "${CONF_DIR}/config.json" ]] || cp -a "${CONF_DIR}/config.json" "$backup/config.json"

  # Install the three new fragments and remove only the four legacy WARP fragments.
  install -m 600 "${work}/fragments/${ENDPOINT_FILE}" "${FRAG_DIR}/${ENDPOINT_FILE}"
  install -m 600 "${work}/fragments/${ROUTE_FILE}" "${FRAG_DIR}/${ROUTE_FILE}"
  install -m 600 "${work}/fragments/${GOOGLE_ROUTE_FILE}" "${FRAG_DIR}/${GOOGLE_ROUTE_FILE}"
  rm -f \
    "${FRAG_DIR}/wireguard_endpoints_IPv4.json" \
    "${FRAG_DIR}/wireguard_endpoints_IPv4_route.json" \
    "${FRAG_DIR}/wireguard_endpoints_IPv6.json" \
    "${FRAG_DIR}/wireguard_endpoints_IPv6_route.json"

  install -m 600 "$candidate" "${CONF_DIR}/config.json"
  if ! systemctl restart sing-box.service || ! systemctl is-active --quiet sing-box.service; then
    log "服务重启失败，正在恢复部署前配置"
    rm -rf "$FRAG_DIR"
    cp -a "$backup/fragments" "$FRAG_DIR"
    if [[ -f "$backup/config.json" ]]; then
      cp -a "$backup/config.json" "${CONF_DIR}/config.json"
    fi
    systemctl restart sing-box.service || true
    die "部署失败，已尝试回滚。备份位置：${backup}"
  fi
  log "配置部署成功；部署前备份保存在：${backup}"
}

main() {
  [[ $EUID -eq 0 ]] || die "请使用 root 运行"
  need jq
  need awk
  need systemctl
  need curl
  need file
  [[ -x "$SB" ]] || die "未找到 sing-box：${SB}。请先完成 mack-a 基础安装"
  [[ -d "$FRAG_DIR" ]] || die "未找到 sing-box 配置片段目录：${FRAG_DIR}"
  [[ -f "${CONF_DIR}/config.json" ]] || die "未找到正式配置，请先完成 mack-a 安装"
  need python3

  prompt_address_lists
  register_if_needed

  local private_key public_key reserved_raw reserved_json
  private_key="$(field private_key)"
  public_key="$(field public_key)"
  reserved_raw="$(field reserved)"

  [[ -n "$private_key" && -n "$public_key" && -n "$reserved_raw" ]] ||
    die "WARP 注册文件缺少必要字段（private_key/public_key/reserved）"
  [[ "$private_key" =~ ^[A-Za-z0-9+/]{42,44}=?=?$ ]] || die "private_key 格式异常"
  [[ "$public_key" == "$PEER_PUBLIC_KEY" ]] || die "注册文件中的 public_key 与预期 Cloudflare WARP Peer 不一致"
  reserved_json="$(jq -cn --arg raw "$reserved_raw" '$raw | fromjson' 2>/dev/null)" ||
    die "reserved 字段不是有效 JSON"
  jq -e 'type == "array" and length == 3 and all(.[]; type == "number" and . >= 0 and . <= 255)' \
    <<<"$reserved_json" >/dev/null || die "reserved 字段格式异常"

  local app_regex google_regex
  app_regex="$(extract_regex "${FRAG_DIR}/wireguard_endpoints_IPv4_route.json" 19 "$default_app_regex")"
  google_regex="$(extract_regex "${FRAG_DIR}/wireguard_endpoints_IPv6_route.json" 54 "$default_google_regex")"
  [[ "$(jq 'length' <<<"$app_regex")" == 19 ]] || die "第一组分流规则数量不是 19，停止以避免丢失规则"
  [[ "$(jq 'length' <<<"$google_regex")" == 54 ]] || die "Google 分流规则数量不是 54，停止以避免丢失规则"

  local work
  work="$(mktemp -d "${CONF_DIR}/.warp-install.XXXXXX")"
  trap 'rm -rf "${work:-}"' EXIT

  # Build a complete candidate fragment directory, retaining all unrelated mack-a fragments.
  mkdir -p "${work}/fragments"
  while IFS= read -r -d '' f; do
    case "$(basename "$f")" in
      wireguard_endpoints_IPv4.json|wireguard_endpoints_IPv4_route.json|wireguard_endpoints_IPv6.json|wireguard_endpoints_IPv6_route.json|"$ENDPOINT_FILE"|"$ROUTE_FILE"|"$GOOGLE_ROUTE_FILE")
        continue ;;
    esac
    cp -a "$f" "${work}/fragments/"
  done < <(find "$FRAG_DIR" -maxdepth 1 -type f -name '*.json' -print0)

  jq -n \
    --argjson ipv4 "$ipv4_json" \
    --argjson ipv6 "$ipv6_json" \
    --arg private_key "$private_key" \
    --arg public_key "$public_key" \
    --arg peer "$PEER_ADDRESS" \
    --argjson port "$PEER_PORT" \
    --argjson reserved "$reserved_json" \
    --arg tag "$ENDPOINT_TAG" \
    '{
      endpoints: [{
        type: "wireguard",
        tag: $tag,
        address: ([$ipv4[] | . + "/32"] + [$ipv6[] | . + "/128"]),
        private_key: $private_key,
        peers: [{
          address: $peer,
          port: $port,
          public_key: $public_key,
          allowed_ips: ["0.0.0.0/0", "::/0"],
          reserved: $reserved
        }]
      }]
    }' >"${work}/fragments/${ENDPOINT_FILE}"

  jq -n --arg tag "$ENDPOINT_TAG" --argjson regex "$app_regex" \
    '{route:{rules:[{outbound:$tag,domain_regex:$regex}]}}' \
    >"${work}/fragments/${ROUTE_FILE}"
  jq -n --arg tag "$ENDPOINT_TAG" --argjson regex "$google_regex" \
    '{route:{rules:[{outbound:$tag,domain_regex:$regex}]}}' \
    >"${work}/fragments/${GOOGLE_ROUTE_FILE}"

  chmod 600 "${work}/fragments/"*.json

  log "生成双栈 Endpoint 和两组分流规则"
  "$SB" merge "${work}/candidate-config.json" \
    -C "${work}/fragments/" -D "${CONF_DIR}/" ||
    die "sing-box merge 失败；现有正式配置未修改"
  "$SB" check -c "${work}/candidate-config.json" -D "${CONF_DIR}/" ||
    die "sing-box check 未通过；现有正式配置未修改"

  log "候选配置验证通过，开始应用"
  atomic_apply "$work"
  log "完成。Endpoint：${ENDPOINT_TAG}；IPv4 地址数：$(jq 'length' <<<"$ipv4_json")；IPv6 地址数：$(jq 'length' <<<"$ipv6_json")；分流规则：19 + 54 条"
}

main "$@"
