#!/usr/bin/env bash
set -euo pipefail
shopt -s extglob

readonly VERSION="2.0.4"
readonly PROG="netshell-bwtest"
readonly WST_REPO="https://github.com/erebe/wstunnel"
readonly WST_FALLBACK_VERSION="10.4.4"
readonly CODE_PREFIX="nsbw://"

MODE=""
TARGET=""
PORT=5201
WS_PORT=8080
COMMON_PORT=""
HIGH_PORT=""
TIMEOUT_MIN=30
PUBLIC_IP=""
NO_FIREWALL=0
NO_WS=0
PROFILE="normal"
PARALLEL=""
SKIP=""
REPORT_DIR="./bwtest-reports"
NO_REPORT=0
COMPARE=0
COMPARE_FILE=""
WST_BIN=""
GH_MIRROR=""
NO_INSTALL=0
COLOR_MODE="auto"
DECODE_ARG=""

CACHE_DIR="${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/netshell-bwtest"
CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME:-/tmp}/.config}/netshell-bwtest"
CONFIG_FILE="${CONFIG_DIR}/config"

WORK=""
BG_PIDS=()
FW_RULES=()
TTY_OUT=0
COLS=100
UI_ON=0

C_RESET=""
C_BOLD=""
C_DIM=""
C_RED=""
C_GREEN=""
C_YELLOW=""
C_CYAN=""
C_SEL=""

G_OK="+"
G_WARN="!"
G_BAD="x"
G_ARROW=">"
G_DOT="-"
G_GE=">="
G_RANGE="-"
G_TO="->"
SPARK=(_ . : - '=' + '*' '#')
SPIN=("|" "/" "-" "\\")

declare -A R=()
VERDICT_SEV=()
VERDICT_MSG=()

init_ui() {
  local on=0
  case "${COLOR_MODE}" in
    always) on=1 ;;
    never) on=0 ;;
    *)
      if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
        on=1
      fi
      ;;
  esac
  if ((on)); then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_CYAN=$'\033[36m'
    C_SEL=$'\033[1;36m'
  else
    C_RESET=""
    C_BOLD=""
    C_DIM=""
    C_RED=""
    C_GREEN=""
    C_YELLOW=""
    C_CYAN=""
    C_SEL=""
  fi
  if [[ -t 1 && ${TERM:-dumb} != dumb ]]; then
    TTY_OUT=1
  else
    TTY_OUT=0
  fi
  local cm
  cm="$(locale charmap 2>/dev/null || true)"
  if [[ ${cm} == UTF-8 || ${LANG:-}${LC_ALL:-} == *UTF-8* || ${LANG:-}${LC_ALL:-} == *utf8* ]]; then
    G_OK="✓"
    G_WARN="⚠"
    G_BAD="✗"
    G_ARROW="▸"
    G_DOT="·"
    G_GE="≥"
    G_RANGE="–"
    G_TO="→"
    SPARK=(▁ ▂ ▃ ▄ ▅ ▆ ▇ █)
    SPIN=(⠋ ⠙ ⠹ ⠸ ⠼ ⠴ ⠦ ⠧ ⠇ ⠏)
  fi
  term_cols
}

term_cols() {
  local c=""
  if [[ -t 1 ]]; then
    c="$(stty size 2>/dev/null </dev/tty | awk '{ print $2 }' || true)"
    if ! [[ ${c} =~ ^[0-9]+$ ]] || ((c < 1)); then
      c="$(stty size 2>/dev/null <&2 | awk '{ print $2 }' || true)"
    fi
    if ! [[ ${c} =~ ^[0-9]+$ ]] || ((c < 1)); then
      c="$(tput cols 2>/dev/null || true)"
    fi
  fi
  if [[ ${c} =~ ^[0-9]+$ ]] && ((c >= 20)); then
    COLS="${c}"
  elif [[ ${COLUMNS:-} =~ ^[0-9]+$ ]] && ((COLUMNS >= 20)); then
    COLS="${COLUMNS}"
  elif ((TTY_OUT)); then
    COLS=80
  else
    COLS=100
  fi
}

ui_on() {
  if ((TTY_OUT && !UI_ON)); then
    printf '\033[?25l\033[?7l'
    UI_ON=1
    trap term_cols WINCH
  fi
}

ui_off() {
  if ((UI_ON)); then
    printf '\033[?7h\033[?25h'
    UI_ON=0
  fi
}

vis_strip() {
  VIS_TXT="${1//$'\033'\[+([0-9;?])[a-zA-Z]/}"
  VIS_LEN="${#VIS_TXT}"
}

wrap_text() {
  local text="$1" w="$3" ind="$4" word line="" avail="$2" first=1
  local -a words
  read -ra words <<<"${text}"
  for word in "${words[@]}"; do
    if [[ -z ${line} ]]; then
      line="${word}"
    elif ((${#line} + 1 + ${#word} <= avail)); then
      line+=" ${word}"
    else
      if ((first)); then
        printf '%s\n' "${line}"
        first=0
      else
        printf '%s%s\n' "${ind}" "${line}"
      fi
      line="${word}"
      avail="${w}"
    fi
  done
  if ((first)); then
    printf '%s\n' "${line}"
  else
    printf '%s%s\n' "${ind}" "${line}"
  fi
}

say() {
  printf '%s\n' "$*"
}

log() {
  printf ' %s%s%s %s\n' "${C_CYAN}" "${G_ARROW}" "${C_RESET}" "$*" >&2
}

warn() {
  printf ' %s%s%s %s\n' "${C_YELLOW}" "${G_WARN}" "${C_RESET}" "$*" >&2
}

die() {
  printf ' %s%s%s %s\n' "${C_RED}" "${G_BAD}" "${C_RESET}" "$*" >&2
  exit 1
}

usage() {
  cat <<USAGE
${PROG} ${VERSION} - bandwidth and path-health tester (TCP, UDP, WebSocket)

  bwtest.sh                         interactive menu
  bwtest.sh server [options]        run on the foreign server: opens ports, prints a connect code
  bwtest.sh client CODE|IP [opts]   run the test from the other side
  bwtest.sh install                 install dependencies (iperf3, jq, wstunnel)
  bwtest.sh decode CODE             show what a connect code contains

Server options:
  --port N            main iperf3 port (default 5201)
  --ws-port N         WebSocket port (default 8080)
  --common-port N     common port for the shaping test (default: 443, else 8443, 2053 ...)
  --high-port N       high port for the shaping test (default: random)
  --timeout MIN       stop after MIN minutes without a test (default 30, 0 = never)
  --ip ADDR           address to put in the connect code (default: auto-detected)
  --no-firewall       do not touch ufw / firewalld / iptables
  --no-ws             do not start wstunnel

Client options:
  --quick | --deep    test profile (default normal, about 60-90 s)
  --parallel N        streams for the multi-stream test (default 4, deep 8)
  --skip LIST         skip tests: udp,mtu,port,ws
  --port N            main port when connecting by IP (default 5201)
  --ws-port N         WebSocket port when connecting by IP (default 8080)
  --compare [FILE]    compare with the previous report (or FILE)
  --report-dir DIR    where reports are saved (default ./bwtest-reports)
  --no-report         do not save reports

Common:
  --wstunnel-binary PATH   use this wstunnel binary instead of downloading
  --gh-mirror URL          prefix for GitHub downloads
  --no-install             never install or download anything
  --no-color               plain output
  -h, --help | -V, --version

Telegram: https://t.me/NetShell_IR
USAGE
}

need_val() {
  (($# >= 2)) || die "$1 needs a value"
  printf '%s' "$2"
}

is_uint() {
  [[ $1 =~ ^[0-9]+$ ]]
}

is_port() {
  is_uint "$1" && (($1 >= 1 && $1 <= 65535))
}

calc() {
  awk "BEGIN { printf \"%.${2:-1}f\", $1 }"
}

cmp_num() {
  awk -v a="$1" -v b="$3" -v op="$2" 'BEGIN {
    r = 0
    if (op == "gt") r = (a + 0 > b + 0)
    else if (op == "ge") r = (a + 0 >= b + 0)
    else if (op == "lt") r = (a + 0 < b + 0)
    else if (op == "le") r = (a + 0 <= b + 0)
    exit !r
  }'
}

ratio() {
  awk -v a="$1" -v b="$2" 'BEGIN { if (b + 0 <= 0) print 0; else printf "%.2f", a / b }'
}

max_of() {
  awk -v a="$1" -v b="$2" 'BEGIN { print (a + 0 > b + 0) ? a : b }'
}

min_of() {
  awk -v a="$1" -v b="$2" 'BEGIN { print (a + 0 < b + 0) ? a : b }'
}

rset() {
  R["$1"]="$2"
}

rget() {
  if [[ -n ${R[$1]+x} ]]; then
    printf '%s' "${R[$1]}"
  else
    printf '%s' "${2:-}"
  fi
}

has() {
  [[ -n ${R[$1]+x} && -n ${R[$1]} ]]
}

skipped() {
  [[ ,${SKIP}, == *,"$1",* ]]
}

fmt_time() {
  local s="${1%.*}"
  [[ ${s} =~ ^[0-9]+$ ]] || s=0
  printf '%d:%02d' "$((s / 60))" "$((s % 60))"
}

now_us() {
  local t="${EPOCHREALTIME/[.,]/}"
  printf '%s' "${t}"
}

elapsed_s() {
  local now
  now="$(now_us)"
  printf '%s' "$(((now - $1) / 1000000))"
}

kill_tree() {
  local pid="$1" child
  if command -v pgrep >/dev/null 2>&1; then
    for child in $(pgrep -P "${pid}" 2>/dev/null || true); do
      kill_tree "${child}"
    done
  fi
  kill "${pid}" 2>/dev/null || true
}

as_root() {
  if [[ ${EUID} -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo -n "$@"
  else
    return 1
  fi
}

detect_pm() {
  if command -v apt-get >/dev/null 2>&1; then
    echo apt
  elif command -v dnf >/dev/null 2>&1; then
    echo dnf
  elif command -v yum >/dev/null 2>&1; then
    echo yum
  else
    echo none
  fi
}

pkg_for() {
  local pm="$1" cmd="$2"
  case "${cmd}" in
    ping)
      if [[ ${pm} == apt ]]; then echo iputils-ping; else echo iputils; fi
      ;;
    awk) echo gawk ;;
    timeout) echo coreutils ;;
    pgrep) echo procps ;;
    *) echo "${cmd}" ;;
  esac
}

check_deps() {
  local missing=() c pm pkgs=()
  for c in "$@"; do
    if ! command -v "${c}" >/dev/null 2>&1; then
      missing+=("${c}")
    fi
  done
  if ((${#missing[@]} == 0)); then
    return 0
  fi
  if ((NO_INSTALL)); then
    die "missing: ${missing[*]} (remove --no-install to install them automatically)"
  fi
  pm="$(detect_pm)"
  [[ ${pm} != none ]] || die "missing: ${missing[*]} (no apt/dnf/yum found, install them manually)"
  for c in "${missing[@]}"; do
    pkgs+=("$(pkg_for "${pm}" "${c}")")
  done
  log "installing ${pkgs[*]} with ${pm} ..."
  case "${pm}" in
    apt)
      as_root env DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
      as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}" >/dev/null 2>&1 ||
        die "package install failed (run as root or with sudo)"
      ;;
    *)
      if ! as_root "${pm}" install -y -q "${pkgs[@]}" >/dev/null 2>&1; then
        as_root "${pm}" install -y -q epel-release >/dev/null 2>&1 || true
        as_root "${pm}" install -y -q "${pkgs[@]}" >/dev/null 2>&1 ||
          die "package install failed (run as root or with sudo)"
      fi
      ;;
  esac
  for c in "${missing[@]}"; do
    command -v "${c}" >/dev/null 2>&1 || die "still missing after install: ${c}"
  done
  log "installed ${pkgs[*]}"
}

wst_arch() {
  case "$(uname -m)" in
    x86_64 | amd64) echo amd64 ;;
    aarch64 | arm64) echo arm64 ;;
    armv7l | armv7) echo armv7 ;;
    armv6l) echo armv6 ;;
    i386 | i686) echo 386 ;;
    *) return 1 ;;
  esac
}

wst_download() {
  local arch tag ver url sums tmp want_sum got_sum
  command -v curl >/dev/null 2>&1 || {
    warn "curl is missing, cannot download wstunnel"
    return 1
  }
  command -v tar >/dev/null 2>&1 || {
    warn "tar is missing, cannot unpack wstunnel"
    return 1
  }
  arch="$(wst_arch)" || {
    warn "no wstunnel build for $(uname -m); use --wstunnel-binary"
    return 1
  }
  mkdir -p "${CACHE_DIR}"
  tmp="$(mktemp -d "${CACHE_DIR}/dl.XXXXXX")"
  log "looking up the latest wstunnel release ..."
  tag="$(curl -fsSL --connect-timeout 8 --max-time 15 -o /dev/null -w '%{url_effective}' "${GH_MIRROR}${WST_REPO}/releases/latest" 2>/dev/null || true)"
  tag="${tag##*/}"
  if [[ ! ${tag} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    tag="v${WST_FALLBACK_VERSION}"
  fi
  ver="${tag#v}"
  url="${WST_REPO}/releases/download/${tag}/wstunnel_${ver}_linux_${arch}.tar.gz"
  log "downloading wstunnel ${tag} (${arch}), gives up after 20 s without progress"
  local got=0 mirror
  local -a mirrors=("${GH_MIRROR}")
  if [[ -z ${GH_MIRROR} ]]; then
    mirrors=("" "https://ghfast.top/" "https://gh-proxy.com/" "https://ghproxy.net/")
  fi
  for mirror in "${mirrors[@]}"; do
    if curl -fsSL --connect-timeout 8 --max-time 180 --speed-limit 1024 --speed-time 15 \
      --progress-bar -o "${tmp}/wst.tgz" "${mirror}${url}"; then
      got=1
      break
    fi
  done
  if ((!got)); then
    rm -rf "${tmp}"
    return 1
  fi
  sums="$(curl -fsSL --connect-timeout 8 --max-time 15 "${mirror}${WST_REPO}/releases/download/${tag}/checksums.txt" 2>/dev/null || true)"
  if [[ -n ${sums} ]] && command -v sha256sum >/dev/null 2>&1; then
    want_sum="$(awk -v f="wstunnel_${ver}_linux_${arch}.tar.gz" '$2 == f { print $1 }' <<<"${sums}")"
    got_sum="$(sha256sum "${tmp}/wst.tgz" | awk '{ print $1 }')"
    if [[ -n ${want_sum} && ${want_sum} != "${got_sum}" ]]; then
      rm -rf "${tmp}"
      warn "wstunnel checksum mismatch, download discarded"
      return 1
    fi
  fi
  if ! tar -xzf "${tmp}/wst.tgz" -C "${tmp}" wstunnel 2>/dev/null; then
    rm -rf "${tmp}"
    warn "could not unpack the wstunnel archive"
    return 1
  fi
  chmod +x "${tmp}/wstunnel"
  mv -f "${tmp}/wstunnel" "${CACHE_DIR}/wstunnel"
  rm -rf "${tmp}"
  WST_BIN="${CACHE_DIR}/wstunnel"
  log "wstunnel ready"
}

ensure_wstunnel() {
  if [[ -n ${WST_BIN} ]]; then
    if [[ ! -f ${WST_BIN} ]]; then
      warn "wstunnel binary not found: ${WST_BIN}"
      WST_BIN=""
      return 1
    fi
    if [[ ! -x ${WST_BIN} ]]; then
      mkdir -p "${CACHE_DIR}"
      cp -f "${WST_BIN}" "${CACHE_DIR}/wstunnel"
      chmod +x "${CACHE_DIR}/wstunnel"
      WST_BIN="${CACHE_DIR}/wstunnel"
    fi
  elif command -v wstunnel >/dev/null 2>&1; then
    WST_BIN="$(command -v wstunnel)"
  elif [[ -x ${CACHE_DIR}/wstunnel ]]; then
    WST_BIN="${CACHE_DIR}/wstunnel"
  elif ((NO_INSTALL)); then
    return 1
  else
    if ! wst_download && ! wst_from_server; then
      warn "wstunnel download failed from GitHub and its mirrors and from the bwtest server (use --wstunnel-binary PATH)"
      return 1
    fi
  fi
  if ! env -u NO_COLOR "${WST_BIN}" --version >/dev/null 2>&1; then
    warn "wstunnel does not run on this system: ${WST_BIN}"
    WST_BIN=""
    return 1
  fi
  return 0
}

start_file_server() {
  local token="$1" arch dir
  FILE_PORT=0
  command -v python3 >/dev/null 2>&1 || return 0
  [[ -n ${WST_BIN} && -f ${WST_BIN} ]] || return 0
  arch="$(wst_arch)" || return 0
  dir="${WORK}/share/${token}"
  mkdir -p "${dir}" || return 0
  cp -f "${WST_BIN}" "${dir}/wstunnel_${arch}" || return 0
  local fp
  fp="$(random_port)"
  ( cd "${WORK}/share" && exec python3 -m http.server "${fp}" --bind 0.0.0.0 ) >/dev/null 2>&1 &
  FILE_PID=$!
  BG_PIDS+=("${FILE_PID}")
  if wait_listen "${fp}" 15; then
    FILE_PORT="${fp}"
  else
    kill_tree "${FILE_PID}"
  fi
}

wst_from_server() {
  local arch tmp size
  ((T_FILE > 0)) || return 1
  [[ -n ${T_TOKEN} ]] || return 1
  command -v curl >/dev/null 2>&1 || return 1
  arch="$(wst_arch)" || return 1
  mkdir -p "${CACHE_DIR}"
  tmp="$(mktemp -d "${CACHE_DIR}/sv.XXXXXX")"
  log "GitHub unreachable, fetching wstunnel from the bwtest server (${T_HOST}:${T_FILE})"
  if ! curl -fsS --connect-timeout 8 --max-time 120 --speed-limit 1024 --speed-time 20 --progress-bar \
    -o "${tmp}/wstunnel" "http://${T_HOST}:${T_FILE}/${T_TOKEN}/wstunnel_${arch}"; then
    rm -rf "${tmp}"
    return 1
  fi
  size="$(stat -c %s "${tmp}/wstunnel" 2>/dev/null || echo 0)"
  if ((size < 1000000)) || ! head -c 4 "${tmp}/wstunnel" | grep -q 'ELF'; then
    rm -rf "${tmp}"
    return 1
  fi
  chmod +x "${tmp}/wstunnel"
  if ! env -u NO_COLOR "${tmp}/wstunnel" --version >/dev/null 2>&1; then
    rm -rf "${tmp}"
    return 1
  fi
  mv -f "${tmp}/wstunnel" "${CACHE_DIR}/wstunnel"
  rm -rf "${tmp}"
  WST_BIN="${CACHE_DIR}/wstunnel"
  log "wstunnel received from the server (${size} bytes)"
}

port_listening() {
  local hex
  hex="$(printf '%04X' "$1")"
  awk -v h="${hex}" '$4 == "0A" { n = split($2, a, ":"); if (a[n] == h) f = 1 } END { exit !f }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

udp_bound() {
  local hex
  hex="$(printf '%04X' "$1")"
  awk -v h="${hex}" 'NR > 1 { n = split($2, a, ":"); if (a[n] == h) f = 1 } END { exit !f }' /proc/net/udp /proc/net/udp6 2>/dev/null
}

port_free() {
  ! port_listening "$1" && ! udp_bound "$1"
}

wait_listen() {
  local port="$1" tries="${2:-20}" i
  for ((i = 0; i < tries; i++)); do
    if port_listening "${port}"; then
      return 0
    fi
    sleep 0.2
  done
  return 1
}

port_open() {
  timeout "${3:-3}" bash -c "exec 3<>/dev/tcp/${1}/${2}" 2>/dev/null
}

random_port() {
  local p tries=0
  while ((tries < 50)); do
    p=$((20000 + (RANDOM * 32768 + RANDOM) % 40000))
    if port_free "${p}"; then
      echo "${p}"
      return 0
    fi
    tries=$((tries + 1))
  done
  echo 45201
}

b64url_enc() {
  printf '%s' "$1" | base64 | tr -d '\n=' | tr '+/' '-_'
}

b64url_dec() {
  local s="${1//-/+}"
  s="${s//_//}"
  while ((${#s} % 4)); do
    s+="="
  done
  printf '%s' "${s}" | base64 -d 2>/dev/null
}

make_code() {
  b64url_enc "2,$1,$2,$3,$4,$5,$6,${7:-0}" | sed "s|^|${CODE_PREFIX}|"
}

parse_code() {
  local raw="$1" body dec f=()
  body="${raw#"${CODE_PREFIX}"}"
  [[ ${body} =~ ^[A-Za-z0-9_-]+$ ]] || return 1
  dec="$(b64url_dec "${body}")" || return 1
  IFS=, read -ra f <<<"${dec}"
  ((${#f[@]} == 7 || ${#f[@]} == 8)) || return 1
  C_FILE=0
  if ((${#f[@]} == 8)); then
    [[ ${f[7]} == 0 ]] || is_port "${f[7]}" || return 1
    C_FILE="${f[7]}"
  fi
  [[ ${f[0]} == 2 ]] || return 1
  host_ok "${f[1]}" || return 1
  is_port "${f[2]}" && is_port "${f[3]}" && is_port "${f[4]}" || return 1
  [[ ${f[5]} == 0 ]] || is_port "${f[5]}" || return 1
  [[ ${f[6]} =~ ^[a-z0-9]{0,32}$ ]] || return 1
  C_HOST="${f[1]}"
  C_MAIN="${f[2]}"
  C_COMMON="${f[3]}"
  C_HIGH="${f[4]}"
  C_WS="${f[5]}"
  C_TOKEN="${f[6]}"
}

host_ok() {
  local h="$1"
  [[ -n ${h} && ${#h} -le 253 ]] || return 1
  if [[ ${h} =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    local IFS=. o
    for o in ${h}; do
      ((10#${o} <= 255)) || return 1
    done
    return 0
  fi
  [[ ${h} =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] && return 0
  [[ ${h} =~ ^[0-9A-Fa-f:]+$ && ${h} == *:* ]]
}

C_HOST=""
C_MAIN=""
C_COMMON=""
C_HIGH=""
C_WS=""
C_TOKEN=""

cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  ui_off
  local p
  for p in ${BG_PIDS[@]+"${BG_PIDS[@]}"}; do
    if [[ -n ${p} ]]; then
      kill_tree "${p}"
    fi
  done
  for p in ${BG_PIDS[@]+"${BG_PIDS[@]}"}; do
    if [[ -n ${p} ]]; then
      wait "${p}" 2>/dev/null || true
    fi
  done
  BG_PIDS=()
  if ((${#FW_RULES[@]} > 0)); then
    fw_close
  fi
  if [[ -n ${WORK} && -d ${WORK} ]]; then
    rm -rf "${WORK}"
  fi
  exit "${rc}"
}

on_signal() {
  ui_off
  if ((TTY_OUT)); then
    printf '\r\033[K\n'
  fi
  if [[ ${MODE} == server ]]; then
    say " ${C_DIM}stopping ...${C_RESET}"
    exit 0
  fi
  warn "interrupted"
  exit 130
}

fw_kind() {
  if command -v ufw >/dev/null 2>&1 && as_root ufw status 2>/dev/null | grep -q 'Status: active'; then
    echo ufw
  elif command -v firewall-cmd >/dev/null 2>&1 && as_root firewall-cmd --state >/dev/null 2>&1; then
    echo firewalld
  elif command -v iptables >/dev/null 2>&1 && as_root iptables -S INPUT >/dev/null 2>&1; then
    if as_root iptables -S INPUT 2>/dev/null | grep -qE '^-P INPUT (DROP|REJECT)|-j (DROP|REJECT)'; then
      echo iptables
    else
      echo none
    fi
  else
    echo none
  fi
}

fw_open() {
  local kind="$1" item port proto spec protos
  shift
  for item in "$@"; do
    port="${item%%/*}"
    protos="${item#*/}"
    for proto in ${protos//,/ }; do
      case "${kind}" in
        ufw)
          if as_root ufw status 2>/dev/null | grep -qE "^${port}/${proto}[[:space:]]+ALLOW"; then
            continue
          fi
          if as_root ufw allow "${port}/${proto}" comment "${PROG}" >/dev/null 2>&1; then
            FW_RULES+=("ufw ${port}/${proto}")
          fi
          ;;
        firewalld)
          if as_root firewall-cmd --query-port="${port}/${proto}" >/dev/null 2>&1; then
            continue
          fi
          if as_root firewall-cmd --add-port="${port}/${proto}" >/dev/null 2>&1; then
            FW_RULES+=("firewalld ${port}/${proto}")
          fi
          ;;
        iptables)
          spec="-p ${proto} --dport ${port} -m comment --comment ${PROG} -j ACCEPT"
          read -ra args <<<"${spec}"
          if as_root iptables -I INPUT "${args[@]}" >/dev/null 2>&1; then
            FW_RULES+=("iptables ${spec}")
          else
            spec="-p ${proto} --dport ${port} -j ACCEPT"
            read -ra args <<<"${spec}"
            if as_root iptables -I INPUT "${args[@]}" >/dev/null 2>&1; then
              FW_RULES+=("iptables ${spec}")
            fi
          fi
          ;;
      esac
    done
  done
}

fw_close() {
  local r kind rest args=()
  for r in "${FW_RULES[@]}"; do
    kind="${r%% *}"
    rest="${r#* }"
    case "${kind}" in
      ufw) as_root ufw delete allow "${rest}" >/dev/null 2>&1 || true ;;
      firewalld) as_root firewall-cmd --remove-port="${rest}" >/dev/null 2>&1 || true ;;
      iptables)
        read -ra args <<<"${rest}"
        as_root iptables -D INPUT "${args[@]}" >/dev/null 2>&1 || true
        ;;
    esac
  done
  say " ${C_DIM}firewall: removed ${#FW_RULES[@]} temporary rule(s)${C_RESET}"
  FW_RULES=()
}

detect_ip() {
  local ip="" u
  if command -v curl >/dev/null 2>&1; then
    for u in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com; do
      ip="$(curl -4 -fsS --connect-timeout 2 --max-time 3 "${u}" 2>/dev/null | tr -d '[:space:]' || true)"
      if [[ ${ip} =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        printf '%s' "${ip}"
        return 0
      fi
    done
  fi
  ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit } }' || true)"
  if [[ -z ${ip} ]]; then
    ip="$(hostname -I 2>/dev/null | awk '{ print $1 }' || true)"
  fi
  printf '%s' "${ip:-127.0.0.1}"
}

start_iperf_server() {
  local port="$1" logf="${WORK}/iperf-$1.log" pid
  iperf3 -s -p "${port}" --forceflush >"${logf}" 2>&1 &
  pid=$!
  BG_PIDS+=("${pid}")
  if wait_listen "${port}" 15 && kill -0 "${pid}" 2>/dev/null; then
    SRV_PIDS["${port}"]="${pid}"
    return 0
  fi
  kill "${pid}" 2>/dev/null || true
  return 1
}

declare -A SRV_PIDS=()
declare -A PORT_ROLE=()

conn_peers() {
  local ports_hex="" p
  for p in "$@"; do
    ports_hex+="$(printf '%04X' "${p}"),"
  done
  awk -v ph=",${ports_hex}" '
    function h2d(x,   i, n) { n = 0; x = toupper(x); for (i = 1; i <= length(x); i++) n = n * 16 + index("0123456789ABCDEF", substr(x, i, 1)) - 1; return n }
    FNR == 1 { next }
    $4 == "01" {
      n = split($2, l, ":"); lp = l[n]
      if (index(ph, "," lp ",") == 0) next
      m = split($3, r, ":"); h = r[1]
      if (length(h) == 32) h = substr(h, 25, 8)
      ip = h2d(substr(h, 7, 2)) "." h2d(substr(h, 5, 2)) "." h2d(substr(h, 3, 2)) "." h2d(substr(h, 1, 2))
      if (ip ~ /^127\./ || ip == "0.0.0.0") next
      print h2d(lp), ip
    }' /proc/net/tcp /proc/net/tcp6 2>/dev/null | sort -u
}

server_panel() {
  local code="$1" line
  line="$(printf '%*s' 60 '' | tr ' ' '-')"
  if [[ ${G_DOT} == "·" ]]; then
    line="${line//-/─}"
  fi
  say ""
  say " ${C_BOLD}${PROG} ${VERSION}${C_RESET} ${C_DIM}${G_DOT} server ${G_DOT} @NetShell_IR${C_RESET}"
  say " ${C_DIM}${line}${C_RESET}"
  say "  ${C_DIM}IP${C_RESET}         ${C_BOLD}${PUBLIC_IP}${C_RESET}"
  say "  ${C_DIM}Ports${C_RESET}      ${PORT} main ${G_DOT} ${COMMON_PORT} common ${G_DOT} ${HIGH_PORT} high  ${C_DIM}(tcp+udp)${C_RESET}"
  if [[ ${WS_PORT} != 0 ]]; then
    say "  ${C_DIM}WebSocket${C_RESET}  ${WS_PORT} ${C_DIM}(tcp, token protected)${C_RESET}"
  else
    say "  ${C_DIM}WebSocket${C_RESET}  ${C_YELLOW}off${C_RESET}"
  fi
  say "  ${C_DIM}Firewall${C_RESET}   ${FW_NOTE}"
  if ((TIMEOUT_MIN > 0)); then
    say "  ${C_DIM}Auto-stop${C_RESET}  after ${TIMEOUT_MIN} min without a test"
  fi
  say " ${C_DIM}${line}${C_RESET}"
  say ""
  say "  ${C_BOLD}Connect code${C_RESET}"
  say "  ${C_GREEN}${code}${C_RESET}"
  say ""
  say "  ${C_DIM}On the other server run:${C_RESET}"
  say "  bash bwtest.sh client ${code}"
  if command -v qrencode >/dev/null 2>&1 && ((TTY_OUT)); then
    say ""
    qrencode -t ANSIUTF8 -m 1 "${code}" 2>/dev/null | sed 's/^/  /' || true
  fi
  say ""
  say " ${C_DIM}${line}${C_RESET}"
}

run_server() {
  check_deps iperf3 awk
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
  trap cleanup EXIT
  trap on_signal INT TERM HUP
  port_free "${PORT}" || die "port ${PORT} is busy (another server running?). Use --port N"
  start_iperf_server "${PORT}" || die "iperf3 could not listen on ${PORT}: $(tail -n 2 "${WORK}/iperf-${PORT}.log" 2>/dev/null)"
  PORT_ROLE["${PORT}"]="main"
  local p cands=()
  if [[ -n ${COMMON_PORT} ]]; then
    cands=("${COMMON_PORT}")
  else
    cands=(443 8443 2053 2083 2087 2096 80 8880)
  fi
  local got=""
  for p in "${cands[@]}"; do
    [[ ${p} != "${PORT}" ]] || continue
    if port_free "${p}" && start_iperf_server "${p}"; then
      got="${p}"
      break
    fi
  done
  [[ -n ${got} ]] || die "could not open any common port (${cands[*]}); try --common-port N"
  COMMON_PORT="${got}"
  PORT_ROLE["${COMMON_PORT}"]="common"
  if [[ -z ${HIGH_PORT} ]]; then
    HIGH_PORT="$(random_port)"
  fi
  port_free "${HIGH_PORT}" || HIGH_PORT="$(random_port)"
  start_iperf_server "${HIGH_PORT}" || die "iperf3 could not listen on ${HIGH_PORT}"
  PORT_ROLE["${HIGH_PORT}"]="high"
  local token
  token="$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom 2>/dev/null | head -c 12 || true)"
  [[ -n ${token} ]] || token="t$$${RANDOM}"
  FILE_PORT=0
  if ((NO_WS)); then
    WS_PORT=0
  else
    if ! port_free "${WS_PORT}"; then
      WS_PORT="$(random_port)"
    fi
    if ensure_wstunnel; then
      env -u NO_COLOR "${WST_BIN}" server --restrict-to "127.0.0.1:${PORT}" \
        --restrict-http-upgrade-path-prefix "${token}" "ws://0.0.0.0:${WS_PORT}" >"${WORK}/wstunnel.log" 2>&1 &
      BG_PIDS+=("$!")
      if wait_listen "${WS_PORT}" 25; then
        PORT_ROLE["${WS_PORT}"]="ws"
      else
        warn "wstunnel did not start: $(tail -n 2 "${WORK}/wstunnel.log" 2>/dev/null)"
        WS_PORT=0
      fi
    else
      warn "WebSocket test disabled (no wstunnel)"
      WS_PORT=0
    fi
    start_file_server "${token}"
  fi
  FW_NOTE="no active firewall found"
  if ((NO_FIREWALL)); then
    FW_NOTE="untouched (--no-firewall)"
  else
    local kind
    kind="$(fw_kind)"
    if [[ ${kind} != none ]]; then
      local open=("${PORT}/tcp,udp" "${COMMON_PORT}/tcp,udp" "${HIGH_PORT}/tcp,udp")
      if [[ ${WS_PORT} != 0 ]]; then
        open+=("${WS_PORT}/tcp")
      fi
      if [[ ${FILE_PORT} != 0 ]]; then
        open+=("${FILE_PORT}/tcp")
      fi
      fw_open "${kind}" "${open[@]}"
      FW_NOTE="${kind}: opened ${#FW_RULES[@]} temporary rule(s), removed on exit"
    fi
  fi
  if [[ -z ${PUBLIC_IP} ]]; then
    PUBLIC_IP="$(detect_ip)"
  fi
  local code
  code="$(make_code "${PUBLIC_IP}" "${PORT}" "${COMMON_PORT}" "${HIGH_PORT}" "${WS_PORT}" "${token}" "${FILE_PORT}")"
  server_panel "${code}"
  server_loop
}

server_loop() {
  local start last_act now idle peers cur spin=0 tests=0 clients p role msg prev="" head stop cand n_cl first_cl
  local v1 v2 v3 shown
  start="$(date +%s)"
  last_act="${start}"
  local watch=("${!PORT_ROLE[@]}")
  ui_on
  while :; do
    now="$(date +%s)"
    for p in "${!SRV_PIDS[@]}"; do
      if ! kill -0 "${SRV_PIDS[${p}]}" 2>/dev/null; then
        start_iperf_server "${p}" || true
      fi
    done
    peers="$(conn_peers "${watch[@]}")"
    tests="$(cat "${WORK}"/iperf-*.log 2>/dev/null | grep -c 'Accepted connection' || true)"
    if [[ -n ${peers} ]]; then
      last_act="${now}"
      clients="$(awk '{ print $2 }' <<<"${peers}" | sort -u)"
      n_cl="$(wc -l <<<"${clients}")"
      first_cl="$(head -n 1 <<<"${clients}")"
      if ((n_cl > 1)); then
        first_cl+=" +$((n_cl - 1))"
      fi
      cur=""
      while read -r p _; do
        role="${PORT_ROLE[${p}]:-}"
        case "${role}" in
          main) cur="TCP/UDP :${p}" ;;
          common | high) cur="port test :${p}" ;;
          ws) cur="WebSocket :${p}" ;;
        esac
      done <<<"${peers}"
      msg="${C_GREEN}${G_OK}${C_RESET} client ${first_cl} ${G_DOT} ${cur}"
    else
      msg="${C_DIM}waiting for a client${C_RESET}"
    fi
    idle=$((now - last_act))
    head=" ${C_CYAN}${SPIN[$((spin % ${#SPIN[@]}))]}${C_RESET} $(fmt_time "$((now - start))")"
    stop=""
    if ((TIMEOUT_MIN > 0)); then
      stop=" ${C_DIM}${G_DOT} stop in $(fmt_time "$((TIMEOUT_MIN * 60 - idle))")${C_RESET}"
    fi
    v1="${head} ${G_DOT} ${tests} tests ${G_DOT} ${msg}${stop}"
    v2="${head} ${G_DOT} ${tests} tests ${G_DOT} ${msg}"
    v3="${head} ${G_DOT} ${msg}"
    if ((TTY_OUT)); then
      term_cols
      shown="${v3}"
      for cand in "${v1}" "${v2}" "${v3}"; do
        vis_strip "${cand}"
        if ((VIS_LEN <= COLS - 3)); then
          shown="${cand}"
          break
        fi
      done
      printf '\r\033[K%s' "$(clip "${shown}")"
    elif [[ ${msg} != "${prev}" ]]; then
      say "${v1}"
      prev="${msg}"
    fi
    if ((TIMEOUT_MIN > 0 && idle >= TIMEOUT_MIN * 60)); then
      ui_off
      if ((TTY_OUT)); then
        printf '\r\033[K'
      fi
      say " ${C_DIM}no test for ${TIMEOUT_MIN} min, stopping${C_RESET}"
      return 0
    fi
    spin=$((spin + 1))
    sleep 1
  done
}

STEP_I=0
STEP_N=0
STEP_TITLE=""
STEP_EST=0
STEP_T0=0
DONE_EST=0
TOTAL_EST=1
RUN_T0=0
SPIN_I=0
HAS_CT=0
HAS_DF=0
RES_MBPS=0
RES_SEND=""
RES_RETR=0
UDP_NOW=0
U_OK=0
U_LEN=1200
U_PAR=1
U_EX=()
U_SHORT=0
U_EFF=0
U_LOSS=0
U_RECV=0
RES_LOSS=0
RES_JIT=0
RES_ERR=""
RES_SAMPLES=""
IPF_N=0

read -r -d '' IPF_AWK <<'AWK' || true
function mb(v, u) {
  if (u ~ /^G/) return v * 1000
  if (u ~ /^M/) return v
  if (u ~ /^K/) return v / 1000
  return v / 1000000
}
{
  line = $0
  if (line ~ /iperf3: error/) { sub(/.*iperf3: error - /, "", line); err = line; next }
  gsub(/\[ +/, "[", line)
  n = split(line, f, /[ \t]+/)
  if (n < 7 || f[3] != "sec" || f[7] !~ /bits\/sec$/) next
  id = f[1]
  if (par > 1) { if (id != "[SUM]") next } else { if (id == "[SUM]") next }
  rate = mb(f[6], f[7])
  role = f[n]
  lt = ""
  for (i = 8; i <= n; i++) if (f[i] ~ /^[0-9]+\/[0-9]+$/) lt = f[i]
  if (role == "sender" || role == "receiver") {
    if (role == "receiver") {
      fr = rate
      if (lt != "") { split(lt, q, "/"); rl = q[1]; rt = q[2] }
      if (f[9] == "ms") rj = f[8]
    } else {
      fs = rate
      if (kind == "tcp" && f[8] ~ /^[0-9]+$/) sr = f[8]
      if (kind == "udp") {
        if (lt != "") { split(lt, q, "/"); st = q[2] } else if (f[8] ~ /^[0-9]+$/ && f[9] == "sender") st = f[8]
      }
    }
    next
  }
  split(f[2], tt, "-")
  t = tt[2]
  samples = samples (samples == "" ? "" : " ") sprintf("%.2f", rate)
  if (kind == "tcp" && f[8] ~ /^[0-9]+$/ && f[9] != "") ir += f[8]
  if (kind == "udp" && lt != "") { split(lt, q, "/"); il += q[1]; it += q[2] }
}
END {
  printf "samples=%s\n", samples
  printf "t=%s\n", t + 0
  printf "iretr=%d\n", ir
  printf "ilost=%d\nitotal=%d\n", il, it
  printf "final=%s\n", (fr == "" ? "" : fr)
  printf "fsend=%s\n", (fs == "" ? "" : fs)
  printf "sretr=%s\n", sr
  printf "rlost=%s\nrtotal=%s\nstotal=%s\n", rl, rt, st
  printf "jitter=%s\n", rj
  printf "err=%s\n", err
}
AWK

ipf_scan() {
  local file="$1" kind="$2" par="$3" k v
  IPF_KV=()
  while IFS='=' read -r k v; do
    IPF_KV["${k}"]="${v}"
  done < <(awk -v kind="${kind}" -v par="${par}" "${IPF_AWK}" "${file}" 2>/dev/null)
}

declare -A IPF_KV=()

spark() {
  local vals=("$@") max=0 v out="" idx n=${#SPARK[@]}
  ((${#vals[@]} > 0)) || return 0
  if ((${#vals[@]} > 14)); then
    vals=("${vals[@]: -14}")
  fi
  for v in "${vals[@]}"; do
    v="${v%.*}"
    ((v > max)) && max="${v}"
  done
  for v in "${vals[@]}"; do
    v="${v%.*}"
    if ((max <= 0)); then
      idx=0
    else
      idx=$((v * (n - 1) / max))
    fi
    out+="${SPARK[${idx}]}"
  done
  printf '%s' "${out}"
}

fmt_rate() {
  awk -v v="$1" 'BEGIN { v += 0; if (v >= 999.5) printf "%.2f Gbit/s", v / 1000; else if (v >= 99.5) printf "%.0f Mbit/s", v; else if (v >= 10) printf "%.1f Mbit/s", v; else printf "%.2f Mbit/s", v }'
}

progress_txt() {
  local el pct eta done_now
  el="$(elapsed_s "${STEP_T0}")"
  done_now="${el}"
  if ((done_now > STEP_EST)); then
    done_now="${STEP_EST}"
  fi
  pct=$(((DONE_EST + done_now) * 100 / TOTAL_EST))
  ((pct > 99)) && pct=99
  eta=$((TOTAL_EST - DONE_EST - done_now))
  ((eta < 0)) && eta=0
  printf '%s%3d%% %s ETA %s%s' "${C_DIM}" "${pct}" "${G_DOT}" "$(fmt_time "${eta}")" "${C_RESET}"
}

clip() {
  local s="$1" max=$((COLS - 2)) ell="~"
  [[ ${G_DOT} == "·" ]] && ell="…"
  vis_strip "${s}"
  if ((VIS_LEN > max)); then
    printf '%s' "${VIS_TXT:0:max-1}${ell}"
  else
    printf '%s' "${s}"
  fi
}

step_begin() {
  STEP_I=$((STEP_I + 1))
  STEP_TITLE="$1"
  STEP_EST="$2"
  STEP_T0="$(now_us)"
  if ((TTY_OUT)); then
    printf ' %s[%d/%d]%s %s%s%s\n' "${C_DIM}" "${STEP_I}" "${STEP_N}" "${C_RESET}" "${C_BOLD}" "${STEP_TITLE}" "${C_RESET}"
    live_draw "${C_DIM}starting${C_RESET}"
  fi
}

step_phase() {
  if ((TTY_OUT)); then
    printf '\r\033[K\033[1A\r\033[K %s[%d/%d]%s %s%s%s %s%s%s %s\n' "${C_DIM}" "${STEP_I}" "${STEP_N}" "${C_RESET}" \
      "${C_BOLD}" "${STEP_TITLE}" "${C_RESET}" "${C_CYAN}" "${G_ARROW}" "${C_RESET}" "$1"
  fi
}

live_draw() {
  if ((TTY_OUT)); then
    SPIN_I=$((SPIN_I + 1))
    printf '\r\033[K%s' "$(clip "   ${C_CYAN}${SPIN[$((SPIN_I % ${#SPIN[@]}))]}${C_RESET} $1   $(progress_txt)")"
  fi
}

step_end() {
  local sev="$1" text="$2" g col
  case "${sev}" in
    ok) g="${G_OK}" col="${C_GREEN}" ;;
    warn) g="${G_WARN}" col="${C_YELLOW}" ;;
    bad) g="${G_BAD}" col="${C_RED}" ;;
    *) g="${G_DOT}" col="${C_DIM}" ;;
  esac
  DONE_EST=$((DONE_EST + STEP_EST))
  local out
  out="$(printf ' %s%s%s %-13s %s' "${col}" "${g}" "${C_RESET}" "${STEP_TITLE}" "${text}")"
  if ((TTY_OUT)); then
    printf '\r\033[K\033[1A\r\033[K%s\n' "$(clip "${out}")"
  else
    say "${out}"
  fi
  STEP_LINES+=("${sev}|${STEP_TITLE}|${text}")
}

STEP_LINES=()

ipf() {
  local host="$1" port="$2" dur="$3" kind="$4" par="$5"
  shift 5
  local f extra=() attempt rc pid samples cur extra_txt el
  IPF_N=$((IPF_N + 1))
  f="${WORK}/ipf.${IPF_N}"
  if ((HAS_CT)); then
    extra+=(--connect-timeout 4000)
  fi
  if ((par > 1)); then
    extra+=(-P "${par}")
  fi
  for attempt in 1 2 3; do
    : >"${f}"
    timeout -k 2 "$((dur + 12))" iperf3 -c "${host}" -p "${port}" -t "${dur}" -i 1 --forceflush \
      ${extra[@]+"${extra[@]}"} "$@" >"${f}" 2>&1 &
    pid=$!
    BG_PIDS+=("${pid}")
    while kill -0 "${pid}" 2>/dev/null; do
      ipf_scan "${f}" "${kind}" "${par}"
      samples="${IPF_KV[samples]:-}"
      el="${IPF_KV[t]:-0}"
      el="${el%.*}"
      if [[ -n ${samples} ]]; then
        cur="${samples##* }"
        extra_txt=""
        if [[ ${kind} == tcp && ${IPF_KV[iretr]:-0} != 0 ]]; then
          extra_txt="retr ${IPF_KV[iretr]}"
        elif [[ ${kind} == udp && ${IPF_KV[itotal]:-0} != 0 ]]; then
          extra_txt="loss $(calc "${IPF_KV[ilost]} * 100 / ${IPF_KV[itotal]}" 1)%"
        fi
        read -ra sv <<<"${samples}"
        live_draw "${C_CYAN}$(spark "${sv[@]}")${C_RESET} ${C_BOLD}$(printf '%11s' "$(fmt_rate "${cur}")")${C_RESET}  ${el}/${dur}s  ${extra_txt}"
      else
        live_draw "${C_DIM}connecting to ${host}:${port}${C_RESET}"
      fi
      sleep 0.25
    done
    rc=0
    wait "${pid}" 2>/dev/null || rc=$?
    ipf_scan "${f}" "${kind}" "${par}"
    RES_ERR="${IPF_KV[err]:-}"
    if [[ ${RES_ERR} == *busy* && ${attempt} -lt 3 ]]; then
      sleep 1.5
      continue
    fi
    break
  done
  RES_SAMPLES="${IPF_KV[samples]:-}"
  RES_SEND="${IPF_KV[fsend]:-}"
  RES_MBPS="${IPF_KV[final]:-}"
  if [[ -z ${RES_MBPS} ]]; then
    RES_MBPS=0
    if [[ -z ${RES_ERR} ]]; then
      if ((rc == 124 || rc == 137)); then
        RES_ERR="timed out"
      else
        RES_ERR="no result"
      fi
    fi
  fi
  RES_RETR="${IPF_KV[sretr]:-${IPF_KV[iretr]:-0}}"
  [[ -n ${RES_RETR} ]] || RES_RETR=0
  RES_JIT="${IPF_KV[jitter]:-0}"
  [[ -n ${RES_JIT} ]] || RES_JIT=0
  RES_LOSS=0
  if [[ ${kind} == udp ]]; then
    local rl="${IPF_KV[rlost]:-}" rt="${IPF_KV[rtotal]:-}" st="${IPF_KV[stotal]:-}"
    if [[ -n ${st} && ${st} -gt 0 ]]; then
      RES_LOSS="$(awk -v rl="${rl:-0}" -v rt="${rt:-0}" -v st="${st}" 'BEGIN { got = rt - rl; if (got < 0) got = 0; if (got < st * 0.5) l = 100 * (1 - got / st); else if (rt > 0) l = 100 * rl / rt; else l = 0; if (l < 0) l = 0; printf "%.2f", l }')"
    elif [[ -n ${rt} && ${rt} -gt 0 ]]; then
      RES_LOSS="$(calc "${rl:-0} * 100 / ${rt}" 2)"
    elif [[ -z ${RES_ERR} ]]; then
      RES_LOSS=100
    fi
  fi
  if [[ -z ${RES_ERR} ]] && cmp_num "${RES_MBPS}" le 0 && [[ ${kind} == tcp ]]; then
    RES_ERR="stalled (0 Mbit/s)"
  fi
  [[ -z ${RES_ERR} ]]
}

lat_pick_port() {
  LAT_PORT="${T_HIGH}"
  if [[ ${T_WS} != 0 ]]; then
    LAT_PORT="${T_WS}"
  fi
}

lat_start() {
  local dur="$1" out="$2"
  LAT_PID2=0
  if [[ ${LAT_MODE} == icmp ]]; then
    ping -n -i 0.2 -w "${dur}" -W 1 "${T_HOST}" >"${out}" 2>&1 &
    LAT_PID=$!
    BG_PIDS+=("${LAT_PID}")
    lat_pick_port
    tcp_sampler "${dur}" >"${out}.tcp" 2>&1 &
    LAT_PID2=$!
    BG_PIDS+=("${LAT_PID2}")
  else
    tcp_sampler "${dur}" >"${out}" 2>&1 &
    LAT_PID=$!
    BG_PIDS+=("${LAT_PID}")
  fi
}

lat_wait() {
  wait "${LAT_PID}" 2>/dev/null || true
  if ((LAT_PID2 > 0)); then
    wait "${LAT_PID2}" 2>/dev/null || true
  fi
}

tcp_sampler() {
  local dur="$1" end s e now
  end=$(($(date +%s) + dur))
  while (($(date +%s) < end)); do
    s="$(now_us)"
    if timeout 1 bash -c "exec 3<>/dev/tcp/${T_HOST}/${LAT_PORT}" 2>/dev/null; then
      e="$(now_us)"
      now=$((e - s))
      printf 'time=%d.%03d ms\n' "$((now / 1000))" "$((now % 1000))"
    else
      printf 'lost\n'
    fi
    sleep 0.2
  done
}

lat_parse() {
  awk '
    /time=/ { v = $0; sub(/.*time=/, "", v); sub(/ .*/, "", v); v += 0; n++; a[n] = v; s += v; if (n == 1 || v < mn) mn = v; if (v > mx) mx = v; if (n > 1) { d = v - last; if (d < 0) d = -d; js += d }; last = v }
    /^lost/ { lost++ }
    /packets transmitted/ { tx = $1 }
    END {
      if (tx == "") tx = n + lost
      loss = (tx > 0) ? 100 * (tx - n) / tx : 100
      if (loss < 0) loss = 0
      if (n > 0) {
        for (i = 1; i <= n; i++) for (j = i + 1; j <= n; j++) if (a[j] < a[i]) { t = a[i]; a[i] = a[j]; a[j] = t }
        med = (n % 2) ? a[(n + 1) / 2] : (a[n / 2] + a[n / 2 + 1]) / 2
        k = int((n - 1) * 0.1) + 1
        p10 = a[k]
      } else { med = 0; p10 = 0 }
      printf "%d %.2f %.2f %.2f %.2f %.1f %.2f %.2f\n", n, (n ? s / n : 0), mn, mx, (n > 1 ? js / (n - 1) : 0), loss, med, p10
    }' "$1"
}

idle_ping() {
  local out="$1" n avg mn mx jit loss med p10
  if [[ ${LAT_MODE} == icmp ]]; then
    ping -n -c 6 -i 0.2 -W 1 "${T_HOST}" >"${out}" 2>&1 || true
  else
    tcp_sampler 2 >"${out}" 2>&1 || true
  fi
  read -r n avg mn mx jit loss med p10 <<<"$(lat_parse "${out}")"
  IDLE_P10=""
  if ((n >= 3)); then
    IDLE_P10="${p10}"
  fi
}

bloat_measure() {
  local d="$1" lf="$2" n avg mn mx jit loss mode base="" nb med p10 loaded
  mode="${LAT_MODE}"
  read -r n avg mn mx jit loss med p10 <<<"$(lat_parse "${lf}")"
  if [[ ${LAT_MODE} == icmp ]] && { ((n < 5)) || cmp_num "${loss}" ge 60; }; then
    if [[ -s ${lf}.tcp ]]; then
      read -r n avg mn mx jit loss med p10 <<<"$(lat_parse "${lf}.tcp")"
      if ((n >= 5)); then
        step_phase "ICMP is rate limited under load, timing TCP connects instead"
        tcp_sampler 2 >"${lf}.idle" 2>&1 || true
        read -r nb base _ _ _ _ _ _ <<<"$(lat_parse "${lf}.idle")"
        if ((nb < 3)); then
          base=""
        fi
        mode="tcp"
      fi
    fi
  fi
  if ((n < 5)) || [[ ${mode} == tcp && -z ${base} ]] || cmp_num "${loss}" ge 60; then
    rset "bloat.${d}.na" "no ping replies under load"
    return 0
  fi
  loaded="${med}"
  if [[ ${mode} == icmp ]]; then
    IDLE_P10="$(rget "bloat.${d}.pre_p10")"
    if [[ -n ${IDLE_P10} ]]; then
      base="${IDLE_P10}"
    else
      base="$(rget lat.p10 "$(rget lat.min 0)")"
    fi
    if cmp_num "$(rget lat.p10 0)" gt 0 && cmp_num "$(rget lat.p10 0)" lt "${base}"; then
      base="$(rget lat.p10)"
    fi
  elif [[ -z ${base} ]]; then
    base="$(rget lat.avg 0)"
  fi
  rset "bloat.${d}.n" "${n}"
  rset "bloat.${d}.mode" "${mode}"
  rset "bloat.${d}.base" "${base}"
  rset "bloat.${d}.loaded" "${loaded}"
  rset "bloat.${d}.max" "${mx}"
  rset "bloat.${d}.inc" "$(awk -v a="${loaded}" -v b="${base}" 'BEGIN { d = a - b; if (d < 0) d = 0; printf "%.1f", d }')"
}

bloat_txt() {
  local d="$1"
  if has "bloat.${d}.inc"; then
    printf '+%s ms' "$(rget "bloat.${d}.inc")"
  else
    printf 'n/a'
  fi
}

LAT_MODE="icmp"
LAT_PORT=0
LAT_PID=0
LAT_PID2=0

profile_setup() {
  case "${PROFILE}" in
    quick)
      DUR=3
      OMIT=0
      UDUR=2
      PDUR=2
      PAR_DEF=4
      UDP_REFINE=1
      UDP_CAP=1000
      ;;
    deep)
      DUR=10
      OMIT=1
      UDUR=4
      PDUR=5
      PAR_DEF=8
      UDP_REFINE=6
      UDP_CAP=4000
      ;;
    *)
      DUR=4
      OMIT=1
      UDUR=2
      PDUR=3
      PAR_DEF=4
      UDP_REFINE=4
      UDP_CAP=2000
      ;;
  esac
  PAR="${PARALLEL:-${PAR_DEF}}"
}

omit_args() {
  if ((OMIT > 0)); then
    printf '%s\n' -O "${OMIT}"
  fi
}

dir_word() {
  if [[ $1 == up ]]; then printf 'upload'; else printf 'download'; fi
}

rev_arg() {
  if [[ $1 == down ]]; then
    printf '%s\n' -R
  fi
}

stability() {
  awk -v s="$1" 'BEGIN { n = split(s, a, " "); if (n < 3) { print 0; exit } ; for (i = 2; i <= n; i++) { t += a[i]; c++ } ; m = t / c; if (m <= 0) { print 1; exit } ; for (i = 2; i <= n; i++) v += (a[i] - m) ^ 2; printf "%.3f", sqrt(v / c) / m }'
}

sample_min() {
  awk -v s="$1" 'BEGIN { n = split(s, a, " "); if (n < 3) { print 0; exit } ; m = a[2]; for (i = 3; i <= n; i++) if (a[i] < m) m = a[i]; printf "%.1f", m }'
}

test_latency() {
  step_begin "Latency" 3
  local f="${WORK}/lat0" st
  LAT_MODE="icmp"
  ping -n -c 10 -i 0.2 -W 1 "${T_HOST}" >"${f}" 2>&1 &
  local pid=$!
  BG_PIDS+=("${pid}")
  while kill -0 "${pid}" 2>/dev/null; do
    local last
    last="$(grep -o 'time=[0-9.]* ms' "${f}" 2>/dev/null | tail -n 1 || true)"
    live_draw "ping ${T_HOST}  ${last#time=}"
    sleep 0.25
  done
  wait "${pid}" 2>/dev/null || true
  read -r n avg mn mx jit loss med p10 <<<"$(lat_parse "${f}")"
  if ((n == 0)); then
    LAT_MODE="tcp"
    lat_pick_port
    lat_start 3 "${f}"
    while kill -0 "${LAT_PID}" 2>/dev/null; do
      live_draw "ICMP blocked, timing TCP connects to port ${LAT_PORT}"
      sleep 0.25
    done
    lat_wait
    read -r n avg mn mx jit loss med p10 <<<"$(lat_parse "${f}")"
  fi
  if ((n == 0)); then
    rset lat.ok 0
    step_end bad "no reply (ICMP and TCP)"
    return 0
  fi
  rset lat.ok 1
  rset lat.mode "${LAT_MODE}"
  if cmp_num "${med:-0}" gt 0; then
    avg="${med}"
  fi
  rset lat.avg "${avg}"
  rset lat.min "${mn}"
  rset lat.p10 "${p10:-${mn}}"
  rset lat.max "${mx}"
  rset lat.jitter "${jit}"
  rset lat.loss "${loss}"
  st=ok
  if cmp_num "${loss}" gt 0 || cmp_num "${jit}" gt 10; then
    st=warn
  fi
  local how=""
  [[ ${LAT_MODE} == tcp ]] && how=" ${C_DIM}(tcp connect)${C_RESET}"
  step_end "${st}" "$(calc "${avg}" 1) ms ${G_DOT} min $(calc "${mn}" 1) ms ${G_DOT} jitter $(calc "${jit}" 1) ms ${G_DOT} loss ${loss}%${how}"
}

test_tcp() {
  local d="$1" w st="ok" single multi oa=() ra=()
  w="$(dir_word "${d}")"
  mapfile -t oa < <(omit_args)
  mapfile -t ra < <(rev_arg "${d}")
  step_begin "TCP ${w}" "$(((DUR + OMIT + 1) * 2))"
  step_phase "1 stream"
  if ipf "${T_HOST}" "${T_MAIN}" "${DUR}" tcp 1 ${oa[@]+"${oa[@]}"} ${ra[@]+"${ra[@]}"}; then
    rset "tcp.${d}.single" "${RES_MBPS}"
    rset "tcp.${d}.single_retr" "${RES_RETR}"
  else
    rset "tcp.${d}.single_err" "${RES_ERR}"
  fi
  step_phase "${PAR} streams + ping under load"
  local lf="${WORK}/lat-${d}"
  if [[ $(rget lat.ok 0) == 1 ]]; then
    idle_ping "${lf}.pre"
    rset "bloat.${d}.pre_p10" "${IDLE_P10}"
    lat_start "$((DUR + OMIT))" "${lf}"
  fi
  if ipf "${T_HOST}" "${T_MAIN}" "${DUR}" tcp "${PAR}" ${oa[@]+"${oa[@]}"} ${ra[@]+"${ra[@]}"}; then
    rset "tcp.${d}.multi" "${RES_MBPS}"
    rset "tcp.${d}.multi_retr" "${RES_RETR}"
    rset "tcp.${d}.cv" "$(stability "${RES_SAMPLES}")"
    rset "tcp.${d}.minsample" "$(sample_min "${RES_SAMPLES}")"
  else
    rset "tcp.${d}.multi_err" "${RES_ERR}"
  fi
  if [[ $(rget lat.ok 0) == 1 ]]; then
    lat_wait
    if has "tcp.${d}.multi"; then
      bloat_measure "${d}" "${lf}"
    fi
  fi
  single="$(rget "tcp.${d}.single")"
  multi="$(rget "tcp.${d}.multi")"
  if [[ -n ${single} && -n ${multi} ]] && perflow_real "${single}" "${multi}"; then
    step_phase "1 stream again (confirming)"
    if ipf "${T_HOST}" "${T_MAIN}" 5 tcp 1 ${ra[@]+"${ra[@]}"} && cmp_num "${RES_MBPS}" gt "${single}"; then
      rset "tcp.${d}.single_first" "${single}"
      single="${RES_MBPS}"
      rset "tcp.${d}.single" "${single}"
    fi
    rset "tcp.${d}.single_confirmed" 1
  fi
  if [[ -z ${single} && -z ${multi} ]]; then
    step_end bad "failed: $(rget "tcp.${d}.single_err" "$(rget "tcp.${d}.multi_err")")"
    return 0
  fi
  rset "tcp.${d}.best" "$(max_of "${single:-0}" "${multi:-0}")"
  local txt
  txt="1 flow $(fmt_rate "${single:-0}") ${G_DOT} ${PAR} flows $(fmt_rate "${multi:-0}")"
  if has "bloat.${d}.inc"; then
    txt+=" ${G_DOT} ping +$(rget "bloat.${d}.inc") ms"
    if cmp_num "$(rget "bloat.${d}.inc")" ge 30; then
      st=warn
    fi
  elif has "bloat.${d}.na"; then
    txt+=" ${G_DOT} ping n/a under load"
  fi
  if [[ -n ${single} && -n ${multi} ]] && perflow_real "${single}" "${multi}"; then
    st=warn
  fi
  step_end "${st}" "${txt}"
}

udp_pace() {
  local r="$1"
  U_LEN=1200
  U_PAR=1
  U_EX=()
  if ((r >= 300)); then
    U_LEN=1360
    U_EX=(-w 4M)
  fi
  if ((r >= 1500)); then
    U_PAR=4
  elif ((r >= 700)); then
    U_PAR=2
  fi
}

udp_try() {
  local d="$1" r="$2" ra=() tries
  mapfile -t ra < <(rev_arg "${d}")
  udp_pace "${r}"
  U_SHORT=0
  U_EFF="${r}"
  U_LOSS=100
  U_RECV=0
  for tries in 1 2 3; do
    step_phase "UDP $(dir_word "${d}") $(fmt_rate "${r}")"
    if ((UDP_NOW)); then
      U_EX=()
    fi
    if ipf "${T_HOST}" "${T_MAIN}" "${UDUR}" udp "${U_PAR}" -u -b "$((r / U_PAR))M" -l "${U_LEN}" ${U_EX[@]+"${U_EX[@]}"} ${ra[@]+"${ra[@]}"}; then
      if ((U_LEN > 1200)) && cmp_num "${RES_LOSS}" ge 95; then
        U_LEN=1200
        continue
      fi
      U_LOSS="${RES_LOSS}"
      U_RECV="${RES_MBPS}"
      if [[ -n ${RES_SEND} ]] && cmp_num "${RES_SEND}" lt "$(calc "${r} * 0.85" 2)" && cmp_num "${RES_SEND}" gt 0; then
        U_SHORT=1
        U_EFF="$(calc "${RES_SEND}" 0)"
      fi
      return 0
    fi
    if ((${#U_EX[@]} > 0)); then
      UDP_NOW=1
      U_EX=()
    else
      sleep 0.5
    fi
  done
  return 1
}

udp_hostcap() {
  local cached
  cached="$(rget host.udp_cap)"
  if [[ -n ${cached} ]]; then
    printf '%s' "${cached}"
    return 0
  fi
  local port pid cap=0
  port="$(random_port)"
  step_phase "measuring this host's UDP capacity"
  iperf3 -s -p "${port}" -1 >/dev/null 2>&1 &
  pid=$!
  BG_PIDS+=("${pid}")
  if wait_listen "${port}" 15; then
    if ipf 127.0.0.1 "${port}" 1 udp 1 -u -b 0 -l 1360 -w 4M; then
      cap="$(calc "${RES_MBPS}" 0)"
    fi
  fi
  kill_tree "${pid}"
  wait "${pid}" 2>/dev/null || true
  rset host.udp_cap "${cap}"
  printf '%s' "${cap}"
}

udp_ladder() {
  local d="$1" tcp hi0 lo hi est cand base limit n=0 short=0 lossy=0 hi_loss=0 hi_recv=0 state="full" cap
  tcp="$(rget "tcp.${d}.best" 0)"
  if cmp_num "${tcp}" le 0; then
    tcp=100
  fi
  hi0="$(awk -v t="${tcp}" -v c="${UDP_CAP}" 'BEGIN { r = int(t * 0.9); if (r > c) r = c; if (r < 10) r = 10; print r }')"
  rset "udp.${d}.hint" "${hi0}"
  if ! udp_try "${d}" 10; then
    rset "udp.${d}.ceiling" 0
    rset "udp.${d}.lowloss" 100
    rset "udp.${d}.top_tested" 10
    rset "udp.${d}.state" down
    return 0
  fi
  base="${U_LOSS}"
  rset "udp.${d}.jitter" "${RES_JIT}"
  rset "udp.${d}.lowloss" "${base}"
  rset "udp.${d}.top_tested" 10
  if cmp_num "${base}" gt 10; then
    rset "udp.${d}.ceiling" 0
    rset "udp.${d}.fail_rate" 10
    rset "udp.${d}.fail_loss" "${base}"
    rset "udp.${d}.fail_recv" "${U_RECV}"
    rset "udp.${d}.state" lossy
    return 0
  fi
  limit="$(awk -v b="${base}" 'BEGIN { l = b + 1.5; if (l < 2) l = 2; print l }')"
  lo=10
  hi=0
  if ((hi0 > 12)); then
    rset "udp.${d}.top_tested" "${hi0}"
    if udp_try "${d}" "${hi0}"; then
      if ((U_SHORT)); then
        short=1
      fi
      if cmp_num "${U_LOSS}" gt "${limit}"; then
        lossy=1
        hi="${U_EFF}"
        hi_loss="${U_LOSS}"
        hi_recv="${U_RECV}"
      else
        lo="${U_EFF}"
      fi
    else
      lossy=1
      hi="${hi0}"
      hi_loss=100
      hi_recv=0
    fi
  fi
  while ((lossy && n < UDP_REFINE)); do
    if cmp_num "${hi}" le "$(calc "${lo} * 1.18" 2)" || cmp_num "${hi_recv}" le "$(calc "${lo} * 1.18" 2)"; then
      break
    fi
    cand="$(awk -v lo="${lo}" -v hi="${hi}" -v est="${hi_recv}" -v loss="${hi_loss}" -v first="$((n == 0))" 'BEGIN {
      if (loss >= 30) c = est * 0.93; else if (lo <= 10 && first) c = hi * 0.7; else c = sqrt(lo * hi)
      if (!(c > lo * 1.06 && c < hi * 0.97)) c = sqrt(lo * hi)
      printf "%d", c }')"
    if ! cmp_num "${cand}" gt "$(calc "${lo} * 1.05" 2)" || ! cmp_num "${cand}" lt "$(calc "${hi} * 0.97" 2)"; then
      break
    fi
    n=$((n + 1))
    if udp_try "${d}" "${cand}"; then
      if ((U_SHORT)); then
        short=1
      fi
      if cmp_num "${U_LOSS}" gt "${limit}"; then
        hi="${U_EFF}"
        hi_loss="${U_LOSS}"
        hi_recv="${U_RECV}"
      else
        lo="${U_EFF}"
      fi
    else
      hi="${cand}"
      hi_loss=100
      hi_recv=0
    fi
  done
  if ((lossy)); then
    if ((short)); then
      state="hostlimit"
    elif cmp_num "${tcp}" ge 50 && cmp_num "$(calc "${lo} * 2" 2)" lt "${tcp}" && cmp_num "${hi_loss}" ge 25; then
      U_OK=0
      if udp_try "${d}" "${hi}"; then
        U_OK=1
      fi
      if ((U_OK)) && cmp_num "${U_LOSS}" gt "${limit}"; then
        hi_loss="${U_LOSS}"
        hi_recv="${U_RECV}"
        cap="$(udp_hostcap)"
        if cmp_num "${cap}" gt 0 && cmp_num "${hi}" gt "$(calc "${cap} * 0.7" 2)"; then
          state="hostlimit"
        else
          state="throttled"
        fi
      elif ((U_OK)); then
        lo="${hi}"
        lossy=0
      else
        state="limit"
      fi
    else
      state="limit"
    fi
  fi
  local hostish=0
  if ((short)); then
    hostish=1
  elif cmp_num "${lo}" ge 300; then
    hostish=1
  else
    cap="$(rget host.udp_cap)"
    if [[ -n ${cap} ]] && cmp_num "${cap}" gt 0 && cmp_num "${lo}" ge "$(calc "${cap} * 0.25" 2)"; then
      hostish=1
    fi
  fi
  if [[ ${state} == limit ]] && cmp_num "${tcp}" ge 1000 && cmp_num "${lo}" lt "$(calc "${tcp} * 0.5" 2)" && cmp_num "${hi_loss}" lt 30 && ((hostish)); then
    state="hostlimit"
  fi
  if [[ ${state} == limit ]] && cmp_num "${tcp}" ge 50 && cmp_num "$(calc "${lo} * 2" 2)" lt "${tcp}" && cmp_num "${hi_loss}" lt 25; then
    if udp_try "${d}" "${lo}" && cmp_num "${U_LOSS}" le "${limit}"; then
      local k=0
      while ((k < 2)); do
        cand="$(awk -v lo="${lo}" -v hi="${hi}" 'BEGIN { printf "%d", sqrt(lo * hi) }')"
        if ! cmp_num "${cand}" gt "$(calc "${lo} * 1.1" 2)" || ! cmp_num "${cand}" lt "$(calc "${hi} * 0.95" 2)"; then
          break
        fi
        k=$((k + 1))
        if udp_try "${d}" "${cand}" && cmp_num "${U_LOSS}" le "${limit}" && ((!U_SHORT)); then
          lo="${U_EFF}"
        else
          break
        fi
      done
      if cmp_num "$(calc "${lo} * 1.4" 2)" ge "${hi}"; then
        state="full"
      fi
    else
      state="udplimit"
    fi
    if [[ ${state} == limit ]]; then
      state="udplimit"
    fi
  fi
  rset "udp.${d}.ceiling" "${lo}"
  rset "udp.${d}.upper" "$(awk -v hi="${hi}" -v rc="${hi_recv}" -v l="${hi_loss}" 'BEGIN { u = hi; if (l >= 30 && rc * 1.1 < u) u = rc * 1.1; printf "%d", u }')"
  if ((lossy)); then
    rset "udp.${d}.fail_rate" "${hi}"
    rset "udp.${d}.fail_loss" "${hi_loss}"
    rset "udp.${d}.fail_recv" "${hi_recv}"
  fi
  rset "udp.${d}.state" "${state}"
}

test_udp() {
  step_begin "UDP ladder" "$(((UDUR + 1) * 6))"
  udp_ladder up
  udp_ladder down
  local st=ok cu cd lu ld d
  cu="$(rget udp.up.ceiling 0)"
  cd="$(rget udp.down.ceiling 0)"
  lu="$(rget udp.up.lowloss 0)"
  ld="$(rget udp.down.lowloss 0)"
  if cmp_num "${lu}" ge 1 || cmp_num "${ld}" ge 1; then
    st=warn
  fi
  for d in up down; do
    case "$(rget "udp.${d}.state")" in
      throttled) st=warn ;;
      down | lossy) st=bad ;;
    esac
  done
  if ((cu == 0 || cd == 0)); then
    st=bad
  fi
  step_end "${st}" "clean up to: down $(udp_txt down) ${G_DOT} up $(udp_txt up) ${G_DOT} loss at 10M $(calc "${ld}" 1)% / $(calc "${lu}" 1)%"
}

udp_txt() {
  local d="$1" c st
  c="$(fmt_rate "$(rget "udp.${d}.ceiling" 0)")"
  st="$(rget "udp.${d}.state")"
  case "${st}" in
    full) printf '%s%s' "${G_GE}" "${c}" ;;
    throttled) printf '%s (throttled)' "$(udp_span "${d}" "${c}")" ;;
    hostlimit) printf '%s (likely iperf3/host limit)' "$(udp_span "${d}" "${c}")" ;;
    udplimit) printf '%s (UDP limit)' "$(udp_span "${d}" "${c}")" ;;
    limit) udp_span "${d}" "${c}" ;;
    down) printf 'no reply' ;;
    *) printf '%s' "${c}" ;;
  esac
}

udp_span() {
  local d="$1" c="$2" lo up
  lo="$(rget "udp.${d}.ceiling" 0)"
  up="$(rget "udp.${d}.upper" 0)"
  if cmp_num "${up}" gt "$(calc "${lo} * 1.4" 2)"; then
    local a b
    a="$(fmt_rate "${lo}")"
    b="$(fmt_rate "${up}")"
    if [[ ${a##* } == "${b##* }" ]]; then
      a="${a% *}"
    fi
    printf '%s%s%s' "${a}" "${G_RANGE}" "${b}"
  else
    printf '%s' "${c}"
  fi
}

udp_note() {
  local d="$1" st
  st="$(rget "udp.${d}.state")"
  case "${st}" in
    throttled | hostlimit | limit)
      printf '%s: at %s only %s arrive (%s%% loss)' "${d}" "$(fmt_rate "$(rget "udp.${d}.fail_rate")")" "$(fmt_rate "$(rget "udp.${d}.fail_recv" 0)")" "$(calc "$(rget "udp.${d}.fail_loss" 0)" 0)"
      ;;
  esac
}

udp_throttled() {
  [[ $(rget "udp.$1.state") == throttled ]]
}

mtu_probe() {
  local d="$1" size="$2" ra=() df=()
  mapfile -t ra < <(rev_arg "${d}")
  if ((HAS_DF)); then
    df=(--dont-fragment)
  fi
  step_phase "$(dir_word "${d}") ${size} B payload ($((size + 28)) B packet)"
  if ! ipf "${T_HOST}" "${T_MAIN}" 1 udp 1 -u -b 2M -l "${size}" ${df[@]+"${df[@]}"} ${ra[@]+"${ra[@]}"}; then
    return 1
  fi
  cmp_num "${RES_LOSS}" lt 50
}

mtu_search() {
  local d="$1" lo=548 hi=1472 mid
  if mtu_probe "${d}" 1472; then
    rset "mtu.${d}" 1500
    return 0
  fi
  if ! mtu_probe "${d}" "${lo}"; then
    rset "mtu.${d}" 0
    return 0
  fi
  while ((hi - lo > 1)); do
    mid=$(((lo + hi) / 2))
    if mtu_probe "${d}" "${mid}"; then
      lo="${mid}"
    else
      hi="${mid}"
    fi
  done
  rset "mtu.${d}" "$((lo + 28))"
  rset "mtu.${d}.payload" "${lo}"
}

test_mtu() {
  step_begin "Path MTU" 4
  mtu_search up
  mtu_search down
  local mu md st=ok txt
  mu="$(rget mtu.up 0)"
  md="$(rget mtu.down 0)"
  if ((mu == 1500 && md == 1500)); then
    txt="1500 both ways (no black hole)"
  else
    st=bad
    txt="$(mtu_word "${md}") down ${G_DOT} $(mtu_word "${mu}") up"
    if ((mu > 0 && mu < 1500)) || ((md > 0 && md < 1500)); then
      txt+=" ${G_DOT} bigger packets are dropped"
    fi
  fi
  step_end "${st}" "${txt}"
}

mtu_word() {
  if (($1 == 0)); then printf 'unknown'; else printf '%s' "$1"; fi
}

port_pair_tcp() {
  local d="$1" ra=()
  mapfile -t ra < <(rev_arg "${d}")
  local p
  for p in "${T_COMMON}" "${T_HIGH}"; do
    step_phase "TCP $(dir_word "${d}") on port ${p}${2:+ (confirming)}"
    if ipf "${T_HOST}" "${p}" "${PDUR}" tcp 1 ${ra[@]+"${ra[@]}"}; then
      rset "port.${d}.tcp.${p}" "${RES_MBPS}"
    else
      rset "port.${d}.tcp.${p}" 0
      rset "port.${d}.tcp.${p}.err" "${RES_ERR}"
    fi
  done
}

port_pair_udp() {
  local d="$1" ra=() rate p
  mapfile -t ra < <(rev_arg "${d}")
  rate="$(awk -v c="$(rget "udp.${d}.ceiling" 0)" 'BEGIN { r = int(c / 2); if (r > 100) r = 100; if (r < 5) r = 5; print r }')"
  for p in "${T_COMMON}" "${T_HIGH}"; do
    step_phase "UDP $(dir_word "${d}") ${rate} Mbit/s on port ${p}"
    if ipf "${T_HOST}" "${p}" 2 udp 1 -u -b "${rate}M" -l 1200 ${ra[@]+"${ra[@]}"} ||
      { sleep 0.5 && ipf "${T_HOST}" "${p}" 2 udp 1 -u -b "${rate}M" -l 1200 ${ra[@]+"${ra[@]}"}; }; then
      rset "port.${d}.udp.${p}" "${RES_LOSS}"
    else
      rset "port.${d}.udp.${p}" 100
    fi
  done
  rset "port.${d}.udp_rate" "${rate}"
}

test_port() {
  local dirs=(down) est
  if [[ ${PROFILE} == deep ]]; then
    dirs=(down up)
  fi
  est=$(((PDUR + 1) * 2 * ${#dirs[@]} + 7 * ${#dirs[@]}))
  if skipped udp; then
    est=$(((PDUR + 1) * 2 * ${#dirs[@]}))
  fi
  step_begin "Port shaping" "${est}"
  if [[ ${T_COMMON} == "${T_HIGH}" ]]; then
    step_end warn "skipped: needs two different ports"
    return 0
  fi
  if ! port_open "${T_HOST}" "${T_COMMON}" 3; then
    step_end warn "skipped: port ${T_COMMON} not reachable"
    return 0
  fi
  local d
  if cmp_num "$(rget tcp.down.best 0)" le 0; then
    step_end warn "skipped: TCP does not pass on the main port"
    return 0
  fi
  for d in "${dirs[@]}"; do
    port_pair_tcp "${d}"
    if [[ -n $(rget "port.${d}.tcp.${T_COMMON}.err") && $(rget "port.${d}.tcp.${T_COMMON}" 0) == 0 && $(rget "port.${d}.tcp.${T_HIGH}" 0) != 0 ]]; then
      if [[ $(rget "port.${d}.tcp.${T_COMMON}.err") != *stalled* ]]; then
        rset port.skipped 1
        step_end warn "skipped: port ${T_COMMON} is not a bwtest server ($(rget "port.${d}.tcp.${T_COMMON}.err"))"
        return 0
      fi
    fi
    if ! skipped udp; then
      port_pair_udp "${d}"
    fi
  done
  local st=ok txt="" found=0 a b r lc lh
  for d in "${dirs[@]}"; do
    a="$(rget "port.${d}.tcp.${T_COMMON}" 0)"
    b="$(rget "port.${d}.tcp.${T_HIGH}" 0)"
    if port_differs "${a}" "${b}"; then
      local a1="${a}" b1="${b}"
      port_pair_tcp "${d}" "again"
      a="$(awk -v x="${a1}" -v y="$(rget "port.${d}.tcp.${T_COMMON}" 0)" 'BEGIN { printf "%.2f", (x + y) / 2 }')"
      b="$(awk -v x="${b1}" -v y="$(rget "port.${d}.tcp.${T_HIGH}" 0)" 'BEGIN { printf "%.2f", (x + y) / 2 }')"
      rset "port.${d}.tcp.${T_COMMON}" "${a}"
      rset "port.${d}.tcp.${T_HIGH}" "${b}"
    fi
    if port_differs "${a}" "${b}"; then
      found=1
      rset "port.${d}.tcp_shaped" 1
    fi
    if has "port.${d}.udp.${T_COMMON}"; then
      lc="$(rget "port.${d}.udp.${T_COMMON}")"
      lh="$(rget "port.${d}.udp.${T_HIGH}")"
      if udp_port_differs "${lc}" "${lh}"; then
        found=1
        rset "port.${d}.udp_shaped" 1
      fi
    fi
  done
  d=down
  a="$(rget "port.${d}.tcp.${T_COMMON}" 0)"
  b="$(rget "port.${d}.tcp.${T_HIGH}" 0)"
  txt="TCP ${T_COMMON}: $(fmt_rate "${a}") vs ${T_HIGH}: $(fmt_rate "${b}")"
  if has "port.${d}.udp.${T_COMMON}"; then
    txt+=" ${G_DOT} UDP loss $(calc "$(rget "port.${d}.udp.${T_COMMON}")" 1)% vs $(calc "$(rget "port.${d}.udp.${T_HIGH}")" 1)%"
  fi
  if ((found)); then
    st=warn
    txt="shaping found ${G_DOT} ${txt}"
  else
    txt="none ${G_DOT} ${txt}"
  fi
  rset port.shaped "${found}"
  step_end "${st}" "${txt}"
}

port_differs() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    hi = (a > b) ? a : b
    lo = (a > b) ? b : a
    if (hi <= 0 || lo * 2 >= hi) exit 1
    if (lo < 200 || lo * 10 < hi * 3) exit 0
    exit 1
  }'
}

udp_port_differs() {
  awk -v a="$1" -v b="$2" 'BEGIN { lo = (a < b) ? a : b; hi = (a < b) ? b : a; exit !(lo < 2 && hi > 10) }'
}

perflow_real() {
  local s="$1" m="$2" rtt bdp
  cmp_num "${s}" gt 0 || return 1
  cmp_num "$(ratio "${m}" "${s}")" gt 2 || return 1
  cmp_num "$(calc "${m} - ${s}" 1)" ge 5 || return 1
  cmp_num "${s}" lt 200 && return 0
  rtt="$(rget lat.avg 0)"
  bdp="$(awk -v r="${rtt}" 'BEGIN { if (r <= 0) r = 1; printf "%.0f", 33554 / r }')"
  cmp_num "${s}" lt "${bdp}"
}

bdp_txt() {
  local rtt
  rtt="$(rget lat.avg 0)"
  awk -v r="${rtt}" 'BEGIN { if (r <= 0) r = 1; printf "%.0f", 33554 / r }'
}

proc_ticks() {
  awk '{ print $14 + $15 }' "/proc/$1/stat" 2>/dev/null || echo 0
}

test_ws() {
  local dirs=(down)
  if [[ ${PROFILE} == deep ]]; then
    dirs=(down up)
  fi
  step_begin "WebSocket" "$(((DUR + 2) * ${#dirs[@]} + 1))"
  if [[ ${T_WS} == 0 ]]; then
    step_end warn "skipped: server has no WebSocket port"
    return 0
  fi
  if [[ -z ${T_TOKEN} ]]; then
    step_end warn "skipped: needs the connect code (token), not just the IP"
    return 0
  fi
  if [[ -z ${WST_BIN} ]]; then
    step_end warn "skipped: wstunnel not available on this machine"
    return 0
  fi
  local lport wpid
  lport="$(random_port)"
  step_phase "starting tunnel"
  env -u NO_COLOR "${WST_BIN}" client --http-upgrade-path-prefix "${T_TOKEN}" \
    -L "tcp://127.0.0.1:${lport}:127.0.0.1:${T_MAIN}" "ws://${T_HOST_URL}:${T_WS}" >"${WORK}/wst-client.log" 2>&1 &
  wpid=$!
  BG_PIDS+=("${wpid}")
  if ! wait_listen "${lport}" 25; then
    step_end warn "skipped: tunnel did not start"
    return 0
  fi
  local d ra=() t0 t1 hz w0 w1
  hz="$(getconf CLK_TCK 2>/dev/null || echo 100)"
  for d in "${dirs[@]}"; do
    mapfile -t ra < <(rev_arg "${d}")
    step_phase "$(dir_word "${d}") through ws://${T_HOST}:${T_WS}"
    t0="$(proc_ticks "${wpid}")"
    w0="$(now_us)"
    if ipf 127.0.0.1 "${lport}" "${DUR}" tcp 1 ${ra[@]+"${ra[@]}"}; then
      rset "ws.${d}" "${RES_MBPS}"
    else
      rset "ws.${d}" 0
      rset "ws.${d}.err" "${RES_ERR}"
    fi
    t1="$(proc_ticks "${wpid}")"
    w1="$(now_us)"
    rset "ws.${d}.cpu" "$(awk -v a="${t0}" -v b="${t1}" -v hz="${hz}" -v us="$((w1 - w0))" 'BEGIN { if (us <= 0) { print 0; exit } ; printf "%.0f", 100 * (b - a) / hz / (us / 1000000) }')"
  done
  kill "${wpid}" 2>/dev/null || true
  local w raw st=ok txt
  w="$(rget ws.down 0)"
  raw="$(rget tcp.down.single 0)"
  if cmp_num "${w}" le 0; then
    step_end warn "tunnel test failed: $(rget ws.down.err unknown)"
    return 0
  fi
  rset ws.ok 1
  txt="$(fmt_rate "${w}") vs $(fmt_rate "${raw}") raw TCP (download) ${G_DOT} tunnel CPU $(rget ws.down.cpu 0)%"
  local rr
  rr="$(ratio "${w}" "${raw}")"
  if cmp_num "${rr}" ge 1.25 && ws_tcp_shaped; then
    st=warn
  elif cmp_num "${rr}" le 0.6; then
    st=warn
  fi
  step_end "${st}" "${txt}"
}

test_cc() {
  step_begin "BBR vs CUBIC" "$(((DUR + OMIT + 1) * 2))"
  local avail oa=()
  avail="$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null || true)"
  if [[ ${avail} != *bbr* ]]; then
    step_end warn "skipped: bbr is not available on this machine (modprobe tcp_bbr)"
    return 0
  fi
  mapfile -t oa < <(omit_args)
  local cc
  for cc in cubic bbr; do
    step_phase "upload with ${cc}"
    if ipf "${T_HOST}" "${T_MAIN}" "${DUR}" tcp 1 -C "${cc}" ${oa[@]+"${oa[@]}"}; then
      rset "cc.${cc}" "${RES_MBPS}"
    else
      rset "cc.${cc}" 0
    fi
  done
  step_end ok "upload: bbr $(fmt_rate "$(rget cc.bbr 0)") vs cubic $(fmt_rate "$(rget cc.cubic 0)")"
}


ws_tcp_shaped() {
  local wsd raw bdp best=0 v
  wsd="$(rget ws.down 0)"
  raw="$(rget tcp.down.single 0)"
  cmp_num "${raw}" gt 0 || return 1
  cmp_num "$(ratio "${wsd}" "${raw}")" gt 2 || return 1
  bdp="$(bdp_txt)"
  cmp_num "${raw}" lt 200 || return 1
  cmp_num "${raw}" lt "${bdp}" || return 1
  for v in "$(rget tcp.down.multi 0)" "$(rget "port.down.tcp.${T_COMMON}" 0)" "$(rget "port.down.tcp.${T_HIGH}" 0)"; do
    if cmp_num "${v}" gt "${best}"; then
      best="${v}"
    fi
  done
  if cmp_num "${best}" ge "$(calc "${wsd} * 0.8" 2)"; then
    return 1
  fi
  return 0
}

add_verdict() {
  VERDICT_SEV+=("$1")
  VERDICT_MSG+=("$2")
}

compute_verdicts() {
  VERDICT_SEV=()
  VERDICT_MSG=()
  local d w s m b up down lo hi r pay mtu mss
  for d in down up; do
    w="$(dir_word "${d}")"
    if ! has "tcp.${d}.best"; then
      if (($(rget mtu.up 1500) < 1500 || $(rget mtu.down 1500) < 1500)); then
        add_verdict BAD "TCP ${w} stalls ($(rget "tcp.${d}.single_err" "$(rget "tcp.${d}.multi_err" "no data")")): full-size packets are dropped by the MTU black hole below. Clamp MSS and it will flow."
      else
        add_verdict BAD "TCP ${w} failed ($(rget "tcp.${d}.single_err" "$(rget "tcp.${d}.multi_err" "no data")")). Check the server firewall; heavy loss can also stall TCP."
      fi
    fi
  done
  up="$(rget tcp.up.best 0)"
  down="$(rget tcp.down.best 0)"
  if cmp_num "${up}" gt 0 && cmp_num "${down}" gt 0; then
    hi="$(max_of "${up}" "${down}")"
    lo="$(min_of "${up}" "${down}")"
    r="$(ratio "${hi}" "${lo}")"
    if cmp_num "${r}" ge 2; then
      if cmp_num "${down}" gt "${up}"; then
        add_verdict WARN "Asymmetric path: download $(fmt_rate "${down}") vs upload $(fmt_rate "${up}") (x${r}). The two directions are routed or limited differently."
      else
        add_verdict WARN "Asymmetric path: upload $(fmt_rate "${up}") vs download $(fmt_rate "${down}") (x${r}). The two directions are routed or limited differently."
      fi
    fi
  fi
  for d in down up; do
    w="$(dir_word "${d}")"
    s="$(rget "tcp.${d}.single" 0)"
    m="$(rget "tcp.${d}.multi" 0)"
    if cmp_num "${s}" gt 0 && cmp_num "$(ratio "${m}" "${s}")" ge 2 && cmp_num "$(calc "${m} - ${s}" 1)" ge 5; then
      if cmp_num "$(rget "udp.${d}.lowloss" 0)" ge 0.5; then
        add_verdict WARN "Each TCP flow is limited by packet loss on ${w} (1 stream $(fmt_rate "${s}") vs ${PAR} streams $(fmt_rate "${m}"), UDP loss $(calc "$(rget "udp.${d}.lowloss" 0)" 1)%). Fix the loss first; BBR helps meanwhile."
      elif perflow_real "${s}" "${m}"; then
        add_verdict WARN "Per-flow shaping on ${w}: one TCP flow gets $(fmt_rate "${s}") but ${PAR} flows get $(fmt_rate "${m}") (x$(ratio "${m}" "${s}")). Use several parallel connections or a UDP transport$( [[ $(rget "tcp.${d}.single_confirmed" 0) == 1 ]] && printf ' (confirmed by a repeat)' )."
      else
        add_verdict INFO "One TCP flow on ${w} gets $(fmt_rate "${s}") vs $(fmt_rate "${m}") with ${PAR} flows (x$(ratio "${m}" "${s}")), but one flow is not slow here (a 4 MB TCP window at $(calc "$(rget lat.avg 0)" 0) ms RTT allows about $(fmt_rate "$(bdp_txt)")). This is TCP window / RTT behaviour, not per-flow shaping."
      fi
    fi
  done
  for d in up down; do
    w="$(dir_word "${d}")"
    mtu="$(rget "mtu.${d}" "")"
    [[ -n ${mtu} ]] || continue
    if ((mtu > 0 && mtu < 1500)); then
      pay="$(rget "mtu.${d}.payload" 0)"
      mss=$((mtu - 40))
      if cmp_num "$(rget "tcp.${d}.best" 0)" gt 0 && ((mtu >= 1400)); then
        add_verdict WARN "MTU black hole on ${w}: packets bigger than ${mtu} B are silently dropped (UDP payload ${pay} B passes, $((pay + 1)) B does not). Direct path: clamp TCP MSS to ${mss}. Inside a WireGuard tunnel: MTU $((mtu - 80)) and MSS $((mtu - 120))."
      else
      add_verdict BAD "MTU black hole on ${w}: packets bigger than ${mtu} B are silently dropped (UDP payload ${pay} B passes, $((pay + 1)) B does not). Direct path: clamp TCP MSS to ${mss}. Inside a WireGuard tunnel: MTU $((mtu - 80)) and MSS $((mtu - 120))."
      fi
    elif ((mtu == 0)); then
      add_verdict WARN "Could not measure the ${w} path MTU (even small UDP packets are lost)."
    fi
  done
  for d in down up; do
    w="$(dir_word "${d}")"
    if has "udp.${d}.lowloss"; then
      r="$(rget "udp.${d}.lowloss")"
      if cmp_num "${r}" ge 5; then
        add_verdict BAD "Heavy packet loss on ${w}: $(calc "${r}" 1)% even at 10 Mbit/s."
      elif cmp_num "${r}" ge 1; then
        add_verdict WARN "Packet loss on ${w}: $(calc "${r}" 1)% even at 10 Mbit/s (bad link or policing)."
      fi
    fi
    case "$(rget "udp.${d}.state")" in
      throttled)
        add_verdict WARN "UDP is throttled on ${w}: clean only up to $(udp_span "${d}" "$(fmt_rate "$(rget "udp.${d}.ceiling")")"), but at $(fmt_rate "$(rget "udp.${d}.fail_rate")") only $(fmt_rate "$(rget "udp.${d}.fail_recv" 0)") arrive ($(calc "$(rget "udp.${d}.fail_loss" 0)" 0)% loss, confirmed by a repeat) while TCP reaches $(fmt_rate "$(rget "tcp.${d}.best")"). Prefer TCP or WebSocket transports."
        ;;
      hostlimit)
        add_verdict INFO "UDP ceiling on ${w} is likely an iperf3/host UDP limit, not a path problem: clean up to $(udp_span "${d}" "$(fmt_rate "$(rget "udp.${d}.ceiling")")") while TCP reaches $(fmt_rate "$(rget "tcp.${d}.best")"). This is not a throttle."
        ;;
      udplimit)
        add_verdict WARN "UDP on ${w} loses packets above ~$(udp_span "${d}" "$(fmt_rate "$(rget "udp.${d}.ceiling")")") while TCP reaches $(fmt_rate "$(rget "tcp.${d}.best")"). This could be UDP policing or congestion; re-test to confirm."
        ;;
      limit)
        add_verdict INFO "UDP on ${w} is clean up to $(udp_span "${d}" "$(fmt_rate "$(rget "udp.${d}.ceiling")")") and loses packets above that (at $(fmt_rate "$(rget "udp.${d}.fail_rate")") only $(fmt_rate "$(rget "udp.${d}.fail_recv" 0)") arrive); TCP reaches $(fmt_rate "$(rget "tcp.${d}.best")")."
        ;;
    esac
  done
  for d in down up; do
    w="$(dir_word "${d}")"
    if [[ $(rget "port.${d}.tcp_shaped" 0) == 1 ]]; then
      local a b
      a="$(rget "port.${d}.tcp.${T_COMMON}" 0)"
      b="$(rget "port.${d}.tcp.${T_HIGH}" 0)"
      if cmp_num "${a}" gt "${b}"; then
        add_verdict WARN "Port-based shaping on ${w}: port ${T_COMMON} gets $(fmt_rate "${a}") but port ${T_HIGH} only $(fmt_rate "${b}"). Run your tunnel on ${T_COMMON}."
      else
        add_verdict WARN "Port-based shaping on ${w}: port ${T_HIGH} gets $(fmt_rate "${b}") but port ${T_COMMON} only $(fmt_rate "${a}"). The common port is throttled; use a high port."
      fi
    fi
    if [[ $(rget "port.${d}.udp_shaped" 0) == 1 ]]; then
      add_verdict WARN "UDP on ${w} is treated differently per port: loss $(calc "$(rget "port.${d}.udp.${T_COMMON}")" 1)% on ${T_COMMON} vs $(calc "$(rget "port.${d}.udp.${T_HIGH}")" 1)% on ${T_HIGH}."
    fi
  done
  if [[ $(rget ws.ok 0) == 1 ]]; then
    local wsd raw rr cpu
    wsd="$(rget ws.down 0)"
    raw="$(rget tcp.down.single 0)"
    rr="$(ratio "${wsd}" "${raw}")"
    cpu="$(rget ws.down.cpu 0)"
    if cmp_num "${rr}" ge 1.25 && cmp_num "$(rget udp.down.lowloss 0)" lt 0.5; then
      if ws_tcp_shaped; then
        add_verdict WARN "WebSocket is faster than raw TCP ($(fmt_rate "${wsd}") vs $(fmt_rate "${raw}")): plain TCP looks shaped, web-like traffic is not. A WS or CDN transport is worth it."
      else
        add_verdict INFO "WebSocket got $(fmt_rate "${wsd}") vs $(fmt_rate "${raw}") for one raw TCP flow, but raw TCP is not genuinely slow here (TCP window / RTT, or other raw TCP measurements are as fast). Not treated as TCP shaping."
      fi
    elif cmp_num "${rr}" le 0.6; then
      if ((cpu >= 85)); then
        add_verdict WARN "WebSocket is slow ($(fmt_rate "${wsd}") vs $(fmt_rate "${raw}")) and the tunnel uses ${cpu}% CPU: it is CPU-bound."
      else
        add_verdict WARN "WebSocket is slow ($(fmt_rate "${wsd}") vs $(fmt_rate "${raw}")) with low CPU (${cpu}%): WS/HTTP traffic on this port looks shaped."
      fi
    fi
  fi
  for d in up down; do
    w="$(dir_word "${d}")"
    if has "bloat.${d}.inc"; then
      r="$(rget "bloat.${d}.inc")"
      if cmp_num "${r}" ge 100; then
        add_verdict BAD "Severe bufferbloat under ${w} load: ping $(calc "$(rget "bloat.${d}.base")" 1) -> $(calc "$(rget "bloat.${d}.loaded")" 1) ms (+${r}). Use fq_codel/cake or shape slightly below line rate."
      elif cmp_num "${r}" ge 30; then
        add_verdict WARN "Bufferbloat under ${w} load: ping $(calc "$(rget "bloat.${d}.base")" 1) -> $(calc "$(rget "bloat.${d}.loaded")" 1) ms (+${r}). Use fq_codel/cake or shape slightly below line rate."
      fi
    fi
  done
  if has cc.bbr && has cc.cubic && cmp_num "$(rget cc.cubic 0)" gt 0 && cmp_num "$(ratio "$(rget cc.bbr)" "$(rget cc.cubic)")" ge 1.3; then
    add_verdict INFO "BBR beats CUBIC on upload ($(fmt_rate "$(rget cc.bbr)") vs $(fmt_rate "$(rget cc.cubic)")): enable it with sysctl -w net.core.default_qdisc=fq net.ipv4.tcp_congestion_control=bbr"
  fi
  local i bad=0
  for i in "${!VERDICT_SEV[@]}"; do
    if [[ ${VERDICT_SEV[${i}]} == WARN || ${VERDICT_SEV[${i}]} == BAD ]]; then
      bad=1
    fi
  done
  if ((!bad)); then
    local fix=0 d
    for d in up down; do
      mtu="$(rget "mtu.${d}" 1500)"
      if ((mtu > 0 && mtu < 1500)); then
        fix=1
      fi
    done
    if ((fix)); then
      add_verdict OK "No other problems found: apply the MTU/MSS fix above and the path is fine."
    else
      add_verdict OK "No problems found: the path looks healthy."
    fi
  fi
}

letter() {
  awk -v s="$1" 'BEGIN { if (s >= 90) print "A"; else if (s >= 75) print "B"; else if (s >= 60) print "C"; else if (s >= 45) print "D"; else print "F" }'
}

compute_grades() {
  local rtt jit loss bloat dl cv mtu up down
  rtt="$(rget lat.avg 999)"
  jit="$(rget lat.jitter 99)"
  loss="$(max_of "$(rget lat.loss 0)" "$(max_of "$(rget udp.down.lowloss 0)" "$(rget udp.up.lowloss 0)")")"
  bloat="$(max_of "$(rget bloat.down.inc 0)" "$(rget bloat.up.inc 0)")"
  local g
  g="$(awk -v r="${rtt}" -v j="${jit}" -v l="${loss}" -v b="${bloat}" -v ok="$(rget lat.ok 0)" 'BEGIN {
    if (!ok) { print 0; exit }
    s = 100
    if (r >= 150) s -= 40; else if (r >= 100) s -= 25; else if (r >= 60) s -= 12; else if (r >= 30) s -= 5
    if (j >= 20) s -= 35; else if (j >= 10) s -= 22; else if (j >= 5) s -= 12; else if (j >= 2) s -= 4
    if (l >= 3) s -= 50; else if (l >= 1) s -= 30; else if (l >= 0.3) s -= 15; else if (l > 0) s -= 5
    if (b >= 100) s -= 35; else if (b >= 60) s -= 22; else if (b >= 30) s -= 12; else if (b >= 10) s -= 4
    if (s < 0) s = 0
    print s }')"
  rset grade.gaming "$(letter "${g}")"
  rset grade.gaming_score "${g}"
  dl="$(rget tcp.down.best 0)"
  cv="$(rget tcp.down.cv 1)"
  g="$(awk -v d="${dl}" -v c="${cv}" -v mn="$(rget tcp.down.minsample 0)" -v b="$(rget bloat.down.inc 0)" -v l="$(rget udp.down.lowloss 0)" 'BEGIN {
    s = 100
    if (d < 3) s -= 70; else if (d < 8) s -= 45; else if (d < 15) s -= 28; else if (d < 25) s -= 15; else if (d < 50) s -= 5
    if (mn < 100) { if (c >= 0.5) s -= 30; else if (c >= 0.3) s -= 18; else if (c >= 0.15) s -= 8 }
    if (b >= 100) s -= 10
    if (l >= 3) s -= 10
    if (s < 0) s = 0
    print s }')"
  rset grade.streaming "$(letter "${g}")"
  rset grade.streaming_score "${g}"
  mtu="$(min_of "$(rget mtu.up 1500)" "$(rget mtu.down 1500)")"
  up="$(rget tcp.up.best 0)"
  down="$(rget tcp.down.best 0)"
  local shaped=0 pf=0 udpt=0 udpl=0
  if [[ $(rget port.shaped 0) == 1 ]]; then shaped=1; fi
  local d
  for d in up down; do
    if perflow_real "$(rget "tcp.${d}.single" 0)" "$(rget "tcp.${d}.multi" 0)"; then
      pf=1
    fi
    if udp_throttled "${d}"; then
      udpt=1
    fi
    if [[ $(rget "udp.${d}.state") == udplimit ]] && cmp_num "$(rget "udp.${d}.ceiling" 0)" lt 100; then
      udpl=1
    fi
  done
  local mu=0 md=0 tcpfail=0
  mu="$(rget mtu.up 1500)"
  md="$(rget mtu.down 1500)"
  if ((mu < 1400 || md < 1400)); then
    tcpfail=1
  fi
  for d in up down; do
    has "tcp.${d}.best" || tcpfail=1
  done
  g="$(awk -v m="${mtu}" -v u="${up}" -v d="${down}" -v sh="${shaped}" -v pf="${pf}" -v ut="${udpt}" -v l="${loss}" -v tf="${tcpfail}" -v ul="${udpl}" 'BEGIN {
    s = 100
    if (m == 0) s -= 30; else if (tf) s -= 25
    t = (u < d) ? u : d
    if (t < 2) s -= 50; else if (t < 5) s -= 35; else if (t < 10) s -= 22; else if (t < 20) s -= 12; else if (t < 50) s -= 4
    if (sh) s -= 15
    if (pf) s -= 12
    if (ut) s -= 12
    if (ul) s -= 10
    if (l >= 3) s -= 20; else if (l >= 1) s -= 10
    if (s < 0) s = 0
    print s }')"
  rset grade.vpn "$(letter "${g}")"
  rset grade.vpn_score "${g}"
}

compute_transport() {
  local mtu udp_ok=1 d best="" why="" tip="" why_udp="UDP is unreliable or throttled here"
  mtu="$(min_of "$(rget mtu.up 1500)" "$(rget mtu.down 1500)")"
  if ((mtu == 0)); then
    mtu=1500
  fi
  for d in up down; do
    if ! has "udp.${d}.ceiling" || [[ $(rget "udp.${d}.ceiling" 0) == 0 ]]; then
      udp_ok=0
    fi
    if udp_throttled "${d}"; then
      udp_ok=0
      why_udp="UDP is throttled on ${d}load: clean only up to $(fmt_rate "$(rget "udp.${d}.ceiling")")"
    fi
    if cmp_num "$(rget "udp.${d}.lowloss" 0)" ge 1; then
      udp_ok=0
      why_udp="UDP loses $(calc "$(rget "udp.${d}.lowloss" 0)" 1)% of packets on ${d}load even at 10 Mbit/s"
    fi
    if [[ $(rget "port.${d}.udp_shaped" 0) == 1 ]]; then
      udp_ok=0
    fi
  done
  if skipped udp; then
    udp_ok=0
  fi
  local ws_better=0 rr
  if [[ $(rget ws.ok 0) == 1 ]]; then
    rr="$(ratio "$(rget ws.down 0)" "$(rget tcp.down.single 0)")"
    if cmp_num "${rr}" ge 1.25 && cmp_num "$(rget udp.down.lowloss 0)" lt 0.5; then
      ws_better=1
    fi
  fi
  local common_better=0 high_better=0
  for d in down up; do
    if [[ $(rget "port.${d}.tcp_shaped" 0) == 1 ]]; then
      if cmp_num "$(rget "port.${d}.tcp.${T_COMMON}" 0)" gt "$(rget "port.${d}.tcp.${T_HIGH}" 0)"; then
        common_better=1
      else
        high_better=1
      fi
    fi
  done
  if ((udp_ok)); then
    best="UDP: WireGuard / Hysteria2"
    why="UDP is clean and not throttled on this path"
  elif ((ws_better)); then
    best="WebSocket: VLESS/VMess + WS (CDN-friendly) or wstunnel"
    why="raw TCP is shaped but WebSocket is not"
  elif ((common_better)); then
    best="TCP + TLS on port ${T_COMMON}: VLESS/Trojan (Reality)"
    why="port ${T_COMMON} is faster than high ports"
  else
    best="TCP + TLS: VLESS/Trojan (Reality) on 443"
    why="${why_udp}"
    if ((high_better)); then
      best="TCP + TLS on a high port: VLESS/Trojan (Reality)"
      why="the common port is throttled"
    fi
  fi
  for d in up down; do
    if cmp_num "$(rget "tcp.${d}.single" 0)" gt 0 && cmp_num "$(ratio "$(rget "tcp.${d}.multi" 0)" "$(rget "tcp.${d}.single" 0)")" ge 2; then
      tip="one flow is limited: use multiple connections (no single-stream mux)"
    fi
  done
  rset transport.best "${best}"
  rset transport.why "${why}"
  rset transport.extra "${tip}"
  rset transport.path_mtu "${mtu}"
  rset transport.wg_mtu "$((mtu - 80))"
  rset transport.mss_direct "$((mtu - 40))"
  rset transport.mss_tunnel "$((mtu - 120))"
}

grade_col() {
  case "$1" in
    A | B) printf '%s' "${C_GREEN}" ;;
    C) printf '%s' "${C_YELLOW}" ;;
    *) printf '%s' "${C_RED}" ;;
  esac
}

rline() {
  printf ' %s%-12s%s %s\n' "${C_DIM}" "$1" "${C_RESET}" "$2"
}

print_report() {
  local rule
  rule="$(printf '%*s' 64 '' | tr ' ' '-')"
  [[ ${G_DOT} == "·" ]] && rule="${rule//-/─}"
  say ""
  say " ${C_BOLD}Report${C_RESET} ${C_DIM}${rule:0:57}${C_RESET}"
  rline "Server" "${T_HOST} ${G_DOT} ${PROFILE} profile ${G_DOT} $(rget meta.seconds) s ${G_DOT} $(rget meta.time)"
  if [[ $(rget lat.ok 0) == 1 ]]; then
    rline "Latency" "$(calc "$(rget lat.avg)" 1) ms (min $(calc "$(rget lat.min)" 1)) ${G_DOT} jitter $(calc "$(rget lat.jitter)" 1) ms ${G_DOT} loss $(rget lat.loss)%"
  else
    rline "Latency" "no reply"
  fi
  rline "TCP" "down ${C_BOLD}$(fmt_rate "$(rget tcp.down.best 0)")${C_RESET} ${G_DOT} up ${C_BOLD}$(fmt_rate "$(rget tcp.up.best 0)")${C_RESET}  ${C_DIM}(1 stream $(fmt_rate "$(rget tcp.down.single 0)") / $(fmt_rate "$(rget tcp.up.single 0)"))${C_RESET}"
  if has udp.down.ceiling; then
    rline "UDP clean" "down $(udp_txt down) ${G_DOT} up $(udp_txt up)  ${C_DIM}(loss < 2%)${C_RESET}"
    local un
    for un in down up; do
      if [[ -n $(udp_note "${un}") ]]; then
        rline "" "${C_DIM}$(udp_note "${un}")${C_RESET}"
      fi
    done
  fi
  if has mtu.down; then
    rline "Path MTU" "down $(mtu_word "$(rget mtu.down)") ${G_DOT} up $(mtu_word "$(rget mtu.up)")"
  fi
  if has port.shaped; then
    local pt
    pt="TCP ${T_COMMON}: $(fmt_rate "$(rget "port.down.tcp.${T_COMMON}" 0)") ${G_DOT} ${T_HIGH}: $(fmt_rate "$(rget "port.down.tcp.${T_HIGH}" 0)")"
    if has "port.down.udp.${T_COMMON}"; then
      pt+=" ${G_DOT} UDP loss $(calc "$(rget "port.down.udp.${T_COMMON}")" 1)% / $(calc "$(rget "port.down.udp.${T_HIGH}")" 1)%"
    fi
    rline "Ports" "${pt}"
  fi
  if [[ $(rget ws.ok 0) == 1 ]]; then
    rline "WebSocket" "$(fmt_rate "$(rget ws.down)") vs $(fmt_rate "$(rget tcp.down.single 0)") raw ${G_DOT} CPU $(rget ws.down.cpu 0)%"
  fi
  if has bloat.down.inc || has bloat.up.inc || has bloat.down.na || has bloat.up.na; then
    rline "Bufferbloat" "down $(bloat_txt down) ${G_DOT} up $(bloat_txt up) ${C_DIM}under load${C_RESET}"
    local bd
    for bd in down up; do
      if has "bloat.${bd}.inc"; then
        rline "" "${C_DIM}${bd}: ping $(calc "$(rget "bloat.${bd}.base")" 1) -> $(calc "$(rget "bloat.${bd}.loaded")" 1) ms (${C_RESET}$(rget "bloat.${bd}.n")${C_DIM} replies, $(rget "bloat.${bd}.mode"))${C_RESET}"
      elif has "bloat.${bd}.na"; then
        rline "" "${C_DIM}${bd}: $(rget "bloat.${bd}.na")${C_RESET}"
      fi
    done
  fi
  if has cc.bbr; then
    rline "BBR/CUBIC" "$(fmt_rate "$(rget cc.bbr 0)") / $(fmt_rate "$(rget cc.cubic 0)") upload"
  fi
  say ""
  local gg gs gv
  gg="$(rget grade.gaming F)"
  gs="$(rget grade.streaming F)"
  gv="$(rget grade.vpn F)"
  rline "Grades" "Gaming $(grade_col "${gg}")${C_BOLD}${gg}${C_RESET}   Streaming $(grade_col "${gs}")${C_BOLD}${gs}${C_RESET}   VPN tunnel $(grade_col "${gv}")${C_BOLD}${gv}${C_RESET}"
  say ""
  rline "MTU" "path $(rget transport.path_mtu) ${G_DOT} WireGuard tunnel MTU $(rget transport.wg_mtu)"
  rline "MSS clamp" "direct path: ${C_BOLD}$(rget transport.mss_direct)${C_RESET} ${C_DIM}(path MTU - 40)${C_RESET}"
  rline "" "inside WireGuard: ${C_BOLD}$(rget transport.mss_tunnel)${C_RESET} ${C_DIM}(tunnel MTU - 40)${C_RESET}"
  rline "" "${C_DIM}iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN \\${C_RESET}"
  rline "" "${C_DIM}  -j TCPMSS --set-mss <value>${C_RESET}"
  say ""
  say " ${C_BOLD}Verdicts${C_RESET}"
  local i sev g col ww=$((COLS - 6))
  if ((ww > 90)); then
    ww=90
  fi
  if ((ww < 40)); then
    ww=40
  fi
  for i in "${!VERDICT_SEV[@]}"; do
    sev="${VERDICT_SEV[${i}]}"
    case "${sev}" in
      OK) g="${G_OK}" col="${C_GREEN}" ;;
      INFO) g="${G_DOT}" col="${C_CYAN}" ;;
      WARN) g="${G_WARN}" col="${C_YELLOW}" ;;
      *) g="${G_BAD}" col="${C_RED}" ;;
    esac
    printf '  %s%s%s ' "${col}" "${g}" "${C_RESET}"
    wrap_text "${VERDICT_MSG[${i}]}" "${ww}" "${ww}" "    "
  done
}

write_json() {
  local out="$1" i
  {
    for i in "${!R[@]}"; do
      printf '%s\t%s\n' "${i}" "${R[${i}]}"
    done
  } | jq -Rn '[inputs | split("\t") | {key: .[0], value: (.[1] | (tonumber? // .))}] | from_entries' >"${WORK}/r.json"
  {
    for i in "${!VERDICT_SEV[@]}"; do
      printf '%s\t%s\n' "${VERDICT_SEV[${i}]}" "${VERDICT_MSG[${i}]}"
    done
  } | jq -Rn '[inputs | split("\t") | {severity: .[0], message: .[1]}]' >"${WORK}/v.json"
  jq -n --arg tool "${PROG}" --arg version "${VERSION}" --arg target "${T_HOST}" --arg profile "${PROFILE}" \
    --argjson ports "{\"main\": ${T_MAIN}, \"common\": ${T_COMMON}, \"high\": ${T_HIGH}, \"ws\": ${T_WS}}" \
    --slurpfile r "${WORK}/r.json" --slurpfile v "${WORK}/v.json" \
    '{tool: $tool, version: $version, target: $target, profile: $profile, ports: $ports,
      grades: {gaming: $r[0]["grade.gaming"], streaming: $r[0]["grade.streaming"], vpn: $r[0]["grade.vpn"]},
      results: $r[0], verdicts: $v[0]}' >"${out}"
}

compare_reports() {
  local prev="$1" k label cur old
  say ""
  say " ${C_BOLD}Compared with${C_RESET} ${C_DIM}${prev}${C_RESET}"
  local keys=(
    "lat.avg|Latency ms|low"
    "lat.jitter|Jitter ms|low"
    "tcp.down.best|TCP down|high"
    "tcp.up.best|TCP up|high"
    "udp.down.ceiling|UDP down|high"
    "udp.up.ceiling|UDP up|high"
    "mtu.down|MTU down|high"
    "mtu.up|MTU up|high"
    "bloat.down.inc|Bloat down|low"
    "bloat.up.inc|Bloat up|low"
  )
  local e better delta col
  for e in "${keys[@]}"; do
    IFS='|' read -r k label better <<<"${e}"
    has "${k}" || continue
    cur="$(rget "${k}")"
    old="$(jq -r --arg k "${k}" '.results[$k] // empty' "${prev}" 2>/dev/null || true)"
    [[ -n ${old} ]] || continue
    delta="$(calc "${cur} - ${old}" 1)"
    col="${C_DIM}"
    if cmp_num "${delta}" gt 0; then
      if [[ ${better} == high ]]; then col="${C_GREEN}"; else col="${C_RED}"; fi
      delta="+${delta}"
    elif cmp_num "${delta}" lt 0; then
      if [[ ${better} == high ]]; then col="${C_RED}"; else col="${C_GREEN}"; fi
    fi
    printf '  %-12s %8s  %s%s (was %s)%s\n' "${label}" "$(short_num "${cur}")" "${col}" "$(short_num "${delta}")" "$(short_num "${old}")" "${C_RESET}"
  done
  local gk
  for gk in gaming streaming vpn; do
    old="$(jq -r --arg k "${gk}" '.grades[$k] // empty' "${prev}" 2>/dev/null || true)"
    [[ -n ${old} ]] || continue
    printf '  %-12s %8s  %s(was %s)%s\n' "${gk^}" "$(rget "grade.${gk}")" "${C_DIM}" "${old}" "${C_RESET}"
  done
}

short_num() {
  awk -v v="$1" 'BEGIN { s = sprintf("%.1f", v); sub(/\.0$/, "", s); if (v ~ /^\+/ && s !~ /^\+/) s = "+" s; print s }'
}

resolve_target() {
  local t="$1"
  [[ -n ${t} ]] || die "give a connect code or the server IP"
  t="${t//[[:space:]]/}"
  if [[ ${t} == "${CODE_PREFIX}"* ]] || parse_code "${t}" 2>/dev/null; then
    parse_code "${t}" || die "this connect code is not valid (copy the whole nsbw://... line)"
    T_HOST="${C_HOST}"
    T_MAIN="${C_MAIN}"
    T_COMMON="${C_COMMON}"
    T_HIGH="${C_HIGH}"
    T_WS="${C_WS}"
    T_TOKEN="${C_TOKEN}"
    T_FILE="${C_FILE}"
  else
    host_ok "${t}" || die "not a connect code or an IP/hostname: ${t}"
    T_HOST="${t}"
    T_MAIN="${PORT}"
    T_COMMON=443
    T_HIGH="${PORT}"
    T_WS="${WS_PORT}"
    T_TOKEN=""
T_FILE=0
    T_FILE=0
  fi
  T_HOST_URL="${T_HOST}"
  if [[ ${T_HOST} == *:* ]]; then
    T_HOST_URL="[${T_HOST}]"
  fi
}

T_HOST=""
T_HOST_URL=""
T_MAIN=5201
T_COMMON=443
T_HIGH=5201
T_WS=0
T_TOKEN=""
T_FILE=0
DUR=4
OMIT=1
UDUR=2
PDUR=3
PAR=4
PAR_DEF=4
UDP_REFINE=4
UDP_CAP=2000

run_client() {
  resolve_target "${TARGET}"
  check_deps iperf3 jq ping awk timeout
  if iperf3 --help 2>&1 | grep -q -- '--connect-timeout'; then HAS_CT=1; fi
  if iperf3 --help 2>&1 | grep -q -- '--dont-fragment'; then HAS_DF=1; fi
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
  trap cleanup EXIT
  trap on_signal INT TERM HUP
  profile_setup
  R=()
  STEP_LINES=()
  STEP_I=0
  DONE_EST=0
  say ""
  say " ${C_BOLD}${PROG} ${VERSION}${C_RESET} ${C_DIM}${G_DOT} client ${G_TO} ${T_HOST} ${G_DOT} ${PROFILE} profile ${G_DOT} @NetShell_IR${C_RESET}"
  say ""
  if ! port_open "${T_HOST}" "${T_MAIN}" 4; then
    die "cannot reach ${T_HOST}:${T_MAIN}. Is '${PROG} server' running there and the port open?"
  fi
  if ! skipped ws && [[ ${T_WS} != 0 && -n ${T_TOKEN} ]]; then
    ensure_wstunnel || WST_BIN=""
  fi
  local steps=(latency tcp_down tcp_up)
  skipped udp || steps+=(udp)
  skipped mtu || steps+=(mtu)
  skipped port || steps+=(port)
  skipped ws || steps+=(ws)
  if [[ ${PROFILE} == deep ]]; then
    steps+=(cc)
  fi
  STEP_N=${#steps[@]}
  local s
  TOTAL_EST=3
  for s in "${steps[@]}"; do
    case "${s}" in
      tcp_down | tcp_up) TOTAL_EST=$((TOTAL_EST + (DUR + OMIT + 1) * 2)) ;;
      udp) TOTAL_EST=$((TOTAL_EST + (UDUR + 1) * 6)) ;;
      mtu) TOTAL_EST=$((TOTAL_EST + 4)) ;;
      port) TOTAL_EST=$((TOTAL_EST + PDUR * 2 + 9)) ;;
      ws) TOTAL_EST=$((TOTAL_EST + DUR + 3)) ;;
      cc) TOTAL_EST=$((TOTAL_EST + (DUR + OMIT + 1) * 2)) ;;
    esac
  done
  RUN_T0="$(now_us)"
  ui_on
  for s in "${steps[@]}"; do
    case "${s}" in
      latency) test_latency ;;
      tcp_down) test_tcp down ;;
      tcp_up) test_tcp up ;;
      udp) test_udp ;;
      mtu) test_mtu ;;
      port) test_port ;;
      ws) test_ws ;;
      cc) test_cc ;;
    esac
  done
  ui_off
  rset meta.seconds "$(elapsed_s "${RUN_T0}")"
  rset meta.time "$(date '+%Y-%m-%d %H:%M %z')"
  compute_verdicts
  compute_grades
  compute_transport
  print_report
  if ((!NO_REPORT)); then
    local stamp base prev=""
    stamp="$(date '+%Y%m%d-%H%M%S')"
    mkdir -p "${REPORT_DIR}" 2>/dev/null || true
    if [[ -d ${REPORT_DIR} && -w ${REPORT_DIR} ]]; then
      prev="$(find "${REPORT_DIR}" -maxdepth 1 -name '*.json' 2>/dev/null | sort | tail -n 1)"
      base="${REPORT_DIR}/${stamp}"
      write_json "${base}.json"
      {
        printf '%s\n' "${STEP_LINES[@]}" | awk -F'|' '{ g = ($1 == "ok") ? "OK  " : ($1 == "warn") ? "WARN" : ($1 == "bad") ? "FAIL" : "-   "; printf " [%s] %-13s %s\n", g, $2, $3 }'
        print_report
      } | sed $'s/\033\\[[0-9;]*m//g' >"${base}.txt"
      say ""
      say " ${C_DIM}saved ${base}.txt and ${base}.json${C_RESET}"
      if ((COMPARE)); then
        if [[ -n ${COMPARE_FILE} ]]; then
          prev="${COMPARE_FILE}"
        fi
        if [[ -n ${prev} && -f ${prev} ]]; then
          compare_reports "${prev}"
        else
          say " ${C_DIM}no previous report to compare with${C_RESET}"
        fi
      fi
    else
      warn "cannot write reports to ${REPORT_DIR}"
    fi
  fi
  say ""
}

LAST_TARGET=""
MENU_PICK=0
KEY=""

save_config() {
  mkdir -p "${CONFIG_DIR}" 2>/dev/null || return 0
  {
    printf 'PROFILE=%s\n' "${PROFILE}"
    printf 'PARALLEL=%s\n' "${PARALLEL}"
    printf 'PORT=%s\n' "${PORT}"
    printf 'WS_PORT=%s\n' "${WS_PORT}"
    printf 'TIMEOUT_MIN=%s\n' "${TIMEOUT_MIN}"
    printf 'LAST_TARGET=%s\n' "${LAST_TARGET}"
  } >"${CONFIG_FILE}.tmp" 2>/dev/null && mv -f "${CONFIG_FILE}.tmp" "${CONFIG_FILE}" 2>/dev/null || true
}

load_config() {
  [[ -f ${CONFIG_FILE} && -r ${CONFIG_FILE} ]] || return 0
  local k v
  while IFS='=' read -r k v; do
    case "${k}" in
      PROFILE) [[ ${v} =~ ^(quick|normal|deep)$ ]] && PROFILE="${v}" ;;
      PARALLEL) [[ -z ${v} || (${v} =~ ^[0-9]+$ && ${v} -ge 1 && ${v} -le 32) ]] && PARALLEL="${v}" ;;
      PORT) is_port "${v}" && PORT="${v}" ;;
      WS_PORT) is_port "${v}" && WS_PORT="${v}" ;;
      TIMEOUT_MIN) is_uint "${v}" && TIMEOUT_MIN="${v}" ;;
      LAST_TARGET) LAST_TARGET="${v}" ;;
    esac
  done <"${CONFIG_FILE}" 2>/dev/null || true
}

read_key() {
  local c="" rest=""
  KEY=""
  IFS= read -rsn1 c || return 1
  if [[ ${c} == $'\033' ]]; then
    IFS= read -rsn2 -t 0.05 rest || true
    case "${rest}" in
      "[A" | "OA") KEY=UP ;;
      "[B" | "OB") KEY=DOWN ;;
      "") KEY=ESC ;;
      *) KEY=OTHER ;;
    esac
  elif [[ -z ${c} ]]; then
    KEY=ENTER
  else
    KEY="${c}"
  fi
}

menu_simple() {
  local title="$1"
  shift
  local -a items=("$@") i ans
  say ""
  say " ${PROG} ${VERSION} - ${title}"
  for i in "${!items[@]}"; do
    IFS='|' read -r key label desc <<<"${items[${i}]}"
    printf '  %s) %-12s %s\n' "${key}" "${label}" "${desc}"
  done
  printf ' > '
  IFS= read -r ans || ans="q"
  for i in "${!items[@]}"; do
    IFS='|' read -r key _ _ <<<"${items[${i}]}"
    if [[ ${ans} == "${key}" ]]; then
      MENU_PICK="${i}"
      return 0
    fi
  done
  MENU_PICK=-1
}

menu_select() {
  local title="$1" foot="$2"
  shift 2
  local -a items=("$@")
  local sel="${MENU_PICK}" i key label desc n=${#items[@]}
  ((sel >= 0 && sel < n)) || sel=0
  if ((!TTY_OUT)) || [[ ! -t 0 ]]; then
    menu_simple "${title}" "${items[@]}"
    return 0
  fi
  printf '\033[?25l'
  UI_ON=1
  while :; do
    printf '\033[H\033[2J'
    printf '\n %s%s%s %s%s %s @NetShell_IR%s\n\n' "${C_BOLD}" "${PROG}" "${C_RESET}" "${C_DIM}" "${VERSION}" "${G_DOT}" "${C_RESET}"
    if [[ -n ${title} ]]; then
      printf ' %s%s%s\n\n' "${C_BOLD}" "${title}" "${C_RESET}"
    fi
    for i in "${!items[@]}"; do
      IFS='|' read -r key label desc <<<"${items[${i}]}"
      if ((i == sel)); then
        printf ' %s%s %s  %-12s%s %s\n' "${C_SEL}" "${G_ARROW}" "${key}" "${label}" "${C_RESET}" "${desc}"
      else
        printf '   %s%s%s  %-12s %s%s%s\n' "${C_DIM}" "${key}" "${C_RESET}" "${label}" "${C_DIM}" "${desc}" "${C_RESET}"
      fi
    done
    printf '\n %s%s%s\n' "${C_DIM}" "${foot}" "${C_RESET}"
    read_key || {
      MENU_PICK=-1
      return 0
    }
    case "${KEY}" in
      UP | k) sel=$(((sel - 1 + n) % n)) ;;
      DOWN | j) sel=$(((sel + 1) % n)) ;;
      ENTER | " ")
        MENU_PICK="${sel}"
        return 0
        ;;
      q | Q | ESC)
        MENU_PICK=-1
        return 0
        ;;
      *)
        for i in "${!items[@]}"; do
          IFS='|' read -r key _ _ <<<"${items[${i}]}"
          if [[ ${KEY} == "${key}" ]]; then
            MENU_PICK="${i}"
            return 0
          fi
        done
        ;;
    esac
  done
}

ui_plain() {
  printf '\033[?25h'
  UI_ON=0
  if ((TTY_OUT)); then
    printf '\033[H\033[2J'
  fi
}

pause_enter() {
  printf '\n %sPress Enter to go back%s ' "${C_DIM}" "${C_RESET}"
  local _x
  IFS= read -r _x || true
}

ask() {
  local prompt="$1" def="${2:-}" shown="${3:-}" ans=""
  printf '\033[?25h'
  if [[ -n ${shown} ]]; then
    printf ' %s %s[%s]%s: ' "${prompt}" "${C_DIM}" "${shown}" "${C_RESET}" >&2
  elif [[ -n ${def} ]]; then
    printf ' %s %s[%s]%s: ' "${prompt}" "${C_DIM}" "${def}" "${C_RESET}" >&2
  else
    printf ' %s: ' "${prompt}" >&2
  fi
  IFS= read -r -e ans || ans=""
  if [[ -z ${ans} ]]; then
    ans="${def}"
  fi
  ASK_VAL="${ans}"
}

ASK_VAL=""

menu_client() {
  ui_plain
  say ""
  say " ${C_BOLD}Client${C_RESET}  ${C_DIM}paste the connect code from the server, or just its IP${C_RESET}"
  say ""
  local t lip="" lport=""
  if [[ -n ${LAST_TARGET} ]]; then
    if parse_code "${LAST_TARGET}" 2>/dev/null; then
      lip="${C_HOST}"
      lport="${C_MAIN}"
    else
      lip="${LAST_TARGET}"
      lport="${PORT}"
    fi
  fi
  if [[ -n ${lip} ]]; then
    ask "Code or IP" "" "last: ${lip}"
  else
    ask "Code or IP" ""
  fi
  t="${ASK_VAL}"
  t="${t//[[:space:]]/}"
  if [[ -z ${t} && -n ${lip} ]]; then
    if port_open "${lip}" "${lport}" 3; then
      t="${LAST_TARGET}"
      say " ${C_DIM}using the last server ${lip} (still reachable)${C_RESET}"
    else
      t="${lip}"
      say " ${C_DIM}the last server ${lip} did not answer on port ${lport}; using ${lip} with the default ports${C_RESET}"
    fi
  fi
  if [[ -z ${t} ]]; then
    return 0
  fi
  if ! (parse_code "${t}" || host_ok "${t}"); then
    say " ${C_RED}${G_BAD}${C_RESET} that is not a connect code or an IP"
    pause_enter
    return 0
  fi
  LAST_TARGET="${t}"
  save_config
  TARGET="${t}"
  trap 'true' INT
  (
    MODE=client
    run_client
  ) || true
  trap on_signal INT TERM HUP
  pause_enter
}

menu_server() {
  ui_plain
  trap 'true' INT
  (
    MODE=server
    run_server
  ) || true
  trap on_signal INT TERM HUP
  pause_enter
}

install_all() {
  NO_INSTALL=0
  say ""
  say " ${C_BOLD}Dependencies${C_RESET}"
  check_deps iperf3 jq ping awk timeout curl
  local c
  for c in iperf3 jq ping awk timeout curl; do
    say "  ${C_GREEN}${G_OK}${C_RESET} ${c}"
  done
  if ensure_wstunnel; then
    say "  ${C_GREEN}${G_OK}${C_RESET} wstunnel $(env -u NO_COLOR "${WST_BIN}" --version 2>/dev/null | awk '{ print $NF }')"
  else
    say "  ${C_YELLOW}${G_WARN}${C_RESET} wstunnel not installed (the WebSocket test will be skipped)"
  fi
}

menu_install() {
  ui_plain
  (install_all) || true
  pause_enter
}

menu_settings() {
  MENU_PICK=0
  while :; do
    local items=(
      "1|Profile|${PROFILE}  (quick ~40 s, normal ~70 s, deep ~3 min)"
      "2|Streams|${PARALLEL:-auto}  (parallel TCP streams)"
      "3|Main port|${PORT}"
      "4|WS port|${WS_PORT}"
      "5|Auto-stop|${TIMEOUT_MIN} min without a test (server)"
      "0|Back|"
    )
    menu_select "Settings" "↑↓ select ${G_DOT} Enter change ${G_DOT} q back" "${items[@]}"
    case "${MENU_PICK}" in
      0)
        case "${PROFILE}" in
          quick) PROFILE=normal ;;
          normal) PROFILE=deep ;;
          *) PROFILE=quick ;;
        esac
        ;;
      1) set_value PARALLEL "Parallel streams (1-32, empty = auto)" 1 32 1 ;;
      2) set_value PORT "Main port" 1 65535 0 ;;
      3) set_value WS_PORT "WebSocket port" 1 65535 0 ;;
      4) set_value TIMEOUT_MIN "Auto-stop minutes (0 = never)" 0 1440 0 ;;
      *) return 0 ;;
    esac
    save_config
  done
}

set_value() {
  local var="$1" prompt="$2" lo="$3" hi="$4" empty_ok="$5" v cur
  cur="${!var}"
  ui_plain
  say ""
  while :; do
    ask "${prompt}" "${cur}"
    v="${ASK_VAL}"
    if [[ -z ${v} && ${empty_ok} == 1 ]]; then
      printf -v "${var}" '%s' ""
      return 0
    fi
    if [[ ${v} =~ ^[0-9]+$ ]] && ((10#${v} >= lo && 10#${v} <= hi)); then
      printf -v "${var}" '%s' "$((10#${v}))"
      return 0
    fi
    say " ${C_RED}${G_BAD}${C_RESET} enter a number from ${lo} to ${hi}"
  done
}

run_menu() {
  load_config
  trap 'ui_plain; exit 0' INT TERM HUP
  local main_pick=1
  while :; do
    local items=(
      "1|Server|run this on the foreign server"
      "2|Client|test against a server (code or IP)"
      "3|Settings|"
      "4|Install|iperf3, jq, wstunnel"
      "0|Quit|"
    )
    MENU_PICK="${main_pick}"
    menu_select "" "↑↓ select ${G_DOT} Enter open ${G_DOT} 1-4 shortcut ${G_DOT} q quit" "${items[@]}"
    main_pick="${MENU_PICK}"
    case "${MENU_PICK}" in
      0) menu_server ;;
      1) menu_client ;;
      2) menu_settings ;;
      3) menu_install ;;
      *)
        ui_plain
        return 0
        ;;
    esac
    trap 'ui_plain; exit 0' INT TERM HUP
  done
}

run_decode() {
  parse_code "${DECODE_ARG// /}" || die "not a valid connect code"
  say "host=${C_HOST} main=${C_MAIN} common=${C_COMMON} high=${C_HIGH} ws=${C_WS} token=${C_TOKEN:+set}"
}

parse_args() {
  if (($# == 0)); then
    MODE=menu
    return 0
  fi
  case "$1" in
    server | client | install | menu)
      MODE="$1"
      shift
      ;;
    decode)
      MODE=decode
      DECODE_ARG="${2:-}"
      shift
      if (($# > 0)); then shift; fi
      ;;
    -h | --help | help)
      init_ui
      usage
      exit 0
      ;;
    -V | --version | version)
      echo "${PROG} ${VERSION}"
      exit 0
      ;;
    *) die "unknown command: $1 (use server, client, install or no argument for the menu)" ;;
  esac
  while (($# > 0)); do
    case "$1" in
      --*=*)
        set -- "${1%%=*}" "${1#*=}" "${@:2}"
        continue
        ;;
      --port)
        PORT="$(need_val "$@")"
        shift 2
        ;;
      --ws-port)
        WS_PORT="$(need_val "$@")"
        shift 2
        ;;
      --common-port)
        COMMON_PORT="$(need_val "$@")"
        shift 2
        ;;
      --high-port)
        HIGH_PORT="$(need_val "$@")"
        shift 2
        ;;
      --timeout)
        TIMEOUT_MIN="$(need_val "$@")"
        shift 2
        ;;
      --ip)
        PUBLIC_IP="$(need_val "$@")"
        shift 2
        ;;
      --no-firewall)
        NO_FIREWALL=1
        shift
        ;;
      --no-ws)
        NO_WS=1
        shift
        ;;
      --quick)
        PROFILE=quick
        shift
        ;;
      --deep)
        PROFILE=deep
        shift
        ;;
      --normal)
        PROFILE=normal
        shift
        ;;
      --parallel)
        PARALLEL="$(need_val "$@")"
        shift 2
        ;;
      --skip)
        SKIP="$(need_val "$@")"
        shift 2
        ;;
      --compare)
        COMPARE=1
        if (($# > 1)) && [[ $2 != -* && -f $2 ]]; then
          COMPARE_FILE="$2"
          shift
        fi
        shift
        ;;
      --report-dir)
        REPORT_DIR="$(need_val "$@")"
        shift 2
        ;;
      --no-report)
        NO_REPORT=1
        shift
        ;;
      --wstunnel-binary)
        WST_BIN="$(need_val "$@")"
        shift 2
        ;;
      --gh-mirror)
        GH_MIRROR="$(need_val "$@")"
        GH_MIRROR="${GH_MIRROR%/}/"
        shift 2
        ;;
      --no-install)
        NO_INSTALL=1
        shift
        ;;
      --no-color)
        COLOR_MODE=never
        shift
        ;;
      -h | --help)
        init_ui
        usage
        exit 0
        ;;
      -*) die "unknown option: $1 (see --help)" ;;
      *)
        if [[ ${MODE} == client && -z ${TARGET} ]]; then
          TARGET="$1"
          shift
        else
          die "unexpected argument: $1"
        fi
        ;;
    esac
  done
}

validate_args() {
  is_port "${PORT}" || die "--port must be 1-65535"
  is_port "${WS_PORT}" || die "--ws-port must be 1-65535"
  [[ -z ${COMMON_PORT} ]] || is_port "${COMMON_PORT}" || die "--common-port must be 1-65535"
  [[ -z ${HIGH_PORT} ]] || is_port "${HIGH_PORT}" || die "--high-port must be 1-65535"
  is_uint "${TIMEOUT_MIN}" || die "--timeout must be minutes (0 = never)"
  if [[ -n ${PARALLEL} ]]; then
    { is_uint "${PARALLEL}" && ((PARALLEL >= 1 && PARALLEL <= 32)); } || die "--parallel must be 1-32"
  fi
  local s
  if [[ -n ${SKIP} ]]; then
    IFS=, read -ra _sk <<<"${SKIP}"
    for s in "${_sk[@]}"; do
      [[ ${s} =~ ^(udp|mtu|port|ws)$ ]] || die "--skip accepts udp,mtu,port,ws (got '${s}')"
    done
  fi
  if [[ -n ${PUBLIC_IP} ]]; then
    host_ok "${PUBLIC_IP}" || die "--ip is not a valid address"
  fi
  if [[ ${MODE} == client && -z ${TARGET} ]]; then
    die "usage: bwtest.sh client <connect-code | server-ip>"
  fi
}

main() {
  parse_args "$@"
  validate_args
  init_ui
  case "${MODE}" in
    server) run_server ;;
    client) run_client ;;
    install) install_all ;;
    decode) run_decode ;;
    menu)
      if [[ ! -t 0 || ! -t 1 ]]; then
        usage
        exit 2
      fi
      run_menu
      ;;
  esac
}

main "$@"
