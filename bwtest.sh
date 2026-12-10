#!/usr/bin/env bash
set -euo pipefail

readonly VERSION="1.1.0"
readonly PROG="netshell-bwtest"
readonly RAW_URL="https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh"
readonly WST_REPO="https://github.com/erebe/wstunnel"
readonly WST_FALLBACK_VERSION="11.1.0"
readonly SELF="${BASH_SOURCE[0]}"

MODE=""
TARGET=""
PORT=5201
WS_PORT=8080
DURATION=""
UDP_DURATION=""
PROBE_DURATION=""
PARALLEL=""
UDP_RATES=""
UDP_SIZES=""
UDP_LEN=1200
PROBE_RATE=5
ONLY="tcp,udp,ws,bloat"
JSON_OUT=""
QUICK=0
COLOR_MODE="auto"
SSH_TARGET=""
SSH_PORT=""
SSH_KEY=""
WST_BIN=""
REMOTE_WST_BIN=""
NO_INSTALL=0
GH_MIRROR=""
DAEMON=0
NO_WS=0
BIND_ADDR=""
CC_LIST="bbr,cubic"
OMIT=2

WORK=""
CACHE_DIR="${XDG_CACHE_HOME:-${HOME:-/tmp}/.cache}/netshell-bwtest"
STATE_DIR=""
BG_PIDS=()
SSH_ARGS=()
SSH_STARTED=0
REMOTE_SCRIPT=""
KEEP_REMOTE=0
REMOTE_WS=0
IPERF_ERR=""
PROBE_LOSS=0
IPERF_RETRIES=6
T_HOST=""
T_PORT=""
HAS_CONNECT_TIMEOUT=0

declare -A R=()
VERDICT_SEV=()
VERDICT_KEY=()
VERDICT_MSG=()

C_RESET=""
C_BOLD=""
C_DIM=""
C_RED=""
C_GREEN=""
C_YELLOW=""
C_CYAN=""
C_BAR=""
LOG_COLOR=0

init_colors() {
  local use=0
  case "${COLOR_MODE}" in
    always) use=1 ;;
    never) use=0 ;;
    *)
      if [[ -t 1 && -z ${NO_COLOR:-} && ${TERM:-dumb} != dumb ]]; then
        use=1
      fi
      ;;
  esac
  if ((use)); then
    C_RESET=$'\033[0m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RED=$'\033[31m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_CYAN=$'\033[36m'
    C_BAR=$'\033[30;46m'
  else
    C_BAR=$'\033[7m'
  fi
  if [[ ${COLOR_MODE} != never && -z ${NO_COLOR:-} && -t 2 ]]; then
    LOG_COLOR=1
  fi
}

log() {
  if ((LOG_COLOR)); then
    printf '\033[36m[*]\033[0m %s\n' "$*" >&2
  else
    printf '[*] %s\n' "$*" >&2
  fi
}

sub() {
  if ((LOG_COLOR)); then
    printf '    \033[2m%s\033[0m\n' "$*" >&2
  else
    printf '    %s\n' "$*" >&2
  fi
}

warn() {
  if ((LOG_COLOR)); then
    printf '\033[33m[!]\033[0m %s\n' "$*" >&2
  else
    printf '[!] %s\n' "$*" >&2
  fi
}

die() {
  if ((LOG_COLOR)); then
    printf '\033[31m[x]\033[0m %s\n' "$*" >&2
  else
    printf '[x] %s\n' "$*" >&2
  fi
  exit 1
}

usage() {
  cat <<USAGE
${PROG} ${VERSION} - TCP / UDP / WebSocket bandwidth and path-health tester

Usage:
  bwtest.sh server [options]            start iperf3 (+ wstunnel) on this machine
  bwtest.sh client HOST [options]       run the full suite against HOST
  bwtest.sh stop [--port N]             stop a daemonised server started with --daemon
  bwtest.sh menu                        interactive menu (also: run with no arguments)

Client options:
  --ssh USER@HOST         start/stop the remote server over SSH automatically
  --ssh-port N            SSH port
  --ssh-key FILE          SSH identity file
  --port N                iperf3 port (default 5201)
  --ws-port N             wstunnel port (default 8080)
  --duration SEC          seconds per TCP test (default 10)
  --parallel N            streams for the multi-stream test (default 8)
  --quick                 short run: 4s tests, fewer UDP steps
  --only LIST             comma list of: tcp,udp,ws,bloat (default all)
  --udp-rates LIST        UDP ladder in Mbit/s (default 10,25,50,100,200)
  --udp-sizes LIST        UDP payload sizes for the MTU probe
                          (default 1200,1300,1350,1400,1420,1450,1472)
  --cc LIST               congestion controls to compare (default bbr,cubic)
  --json FILE             write a machine-readable report
  --no-color              disable colors
  --wstunnel-binary PATH  use a local wstunnel binary (offline use)
  --remote-wstunnel-binary PATH
                          wstunnel binary path on the remote host (with --ssh)
  --gh-mirror URL         prefix for GitHub downloads (mirror/proxy)
  --no-install            never install packages or download binaries
  --keep-remote           with --ssh: leave the remote server running afterwards

Server options:
  --port N  --ws-port N  --bind ADDR  --no-ws  --daemon
  --wstunnel-binary PATH  --gh-mirror URL  --no-install

General:
  -h, --help     show this help
  -V, --version  show version
USAGE
}

need_val() {
  [[ $# -ge 2 ]] || die "option $1 needs a value"
  printf '%s' "$2"
}

is_uint() {
  [[ $1 =~ ^[0-9]+$ ]]
}

is_list() {
  [[ $1 =~ ^[0-9]+(,[0-9]+)*$ ]]
}

parse_args() {
  if (($# == 0)); then
    if [[ -t 0 && -t 1 ]]; then
      MODE="menu"
      return 0
    fi
    usage
    exit 2
  fi
  case "$1" in
    server | client | stop | menu)
      MODE="$1"
      shift
      ;;
    -h | --help | help)
      usage
      exit 0
      ;;
    -V | --version | version)
      echo "${PROG} ${VERSION}"
      exit 0
      ;;
    -*)
      if [[ -t 0 && -t 1 ]]; then
        MODE="menu"
      else
        die "unknown command: $1 (use server, client, stop or menu)"
      fi
      ;;
    *) die "unknown command: $1 (use server, client, stop or menu)" ;;
  esac
  while (($# > 0)); do
    case "$1" in
      --*=*)
        set -- "${1%%=*}" "${1#*=}" "${@:2}"
        continue
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      -V | --version)
        echo "${PROG} ${VERSION}"
        exit 0
        ;;
      --port)
        PORT="$(need_val "$@")"
        shift 2
        ;;
      --ws-port)
        WS_PORT="$(need_val "$@")"
        shift 2
        ;;
      --duration)
        DURATION="$(need_val "$@")"
        shift 2
        ;;
      --parallel)
        PARALLEL="$(need_val "$@")"
        shift 2
        ;;
      --quick)
        QUICK=1
        shift
        ;;
      --only)
        ONLY="$(need_val "$@")"
        shift 2
        ;;
      --udp-rates)
        UDP_RATES="$(need_val "$@")"
        shift 2
        ;;
      --udp-sizes)
        UDP_SIZES="$(need_val "$@")"
        shift 2
        ;;
      --udp-len)
        UDP_LEN="$(need_val "$@")"
        shift 2
        ;;
      --cc)
        CC_LIST="$(need_val "$@")"
        shift 2
        ;;
      --json)
        JSON_OUT="$(need_val "$@")"
        shift 2
        ;;
      --lang)
        need_val "$@" >/dev/null
        shift 2
        ;;
      --no-color)
        COLOR_MODE="never"
        shift
        ;;
      --ssh)
        SSH_TARGET="$(need_val "$@")"
        shift 2
        ;;
      --ssh-port)
        SSH_PORT="$(need_val "$@")"
        shift 2
        ;;
      --ssh-key)
        SSH_KEY="$(need_val "$@")"
        shift 2
        ;;
      --wstunnel-binary)
        WST_BIN="$(need_val "$@")"
        shift 2
        ;;
      --remote-wstunnel-binary)
        REMOTE_WST_BIN="$(need_val "$@")"
        shift 2
        ;;
      --gh-mirror)
        GH_MIRROR="$(need_val "$@")"
        shift 2
        ;;
      --no-install)
        NO_INSTALL=1
        shift
        ;;
      --keep-remote)
        KEEP_REMOTE=1
        shift
        ;;
      --no-ws)
        NO_WS=1
        shift
        ;;
      --bind)
        BIND_ADDR="$(need_val "$@")"
        shift 2
        ;;
      --daemon)
        DAEMON=1
        shift
        ;;
      -*) die "unknown option: $1" ;;
      *)
        if [[ ${MODE} == client || ${MODE} == menu ]] && [[ -z ${TARGET} ]]; then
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
  is_uint "${PORT}" || die "--port must be a number"
  is_uint "${WS_PORT}" || die "--ws-port must be a number"
  ((PORT >= 1 && PORT <= 65535)) || die "--port out of range"
  ((WS_PORT >= 1 && WS_PORT <= 65535)) || die "--ws-port out of range"
  if [[ ${MODE} != client ]]; then
    return 0
  fi
  [[ -n ${TARGET} ]] || die "client mode needs a HOST: bwtest.sh client HOST"
  if [[ ${QUICK} -eq 1 ]]; then
    : "${DURATION:=4}"
    : "${UDP_DURATION:=2}"
    : "${PROBE_DURATION:=2}"
    : "${PARALLEL:=4}"
    : "${UDP_RATES:=10,50,100}"
    : "${UDP_SIZES:=1200,1350,1400,1450,1472}"
    OMIT=1
  else
    : "${DURATION:=10}"
    : "${UDP_DURATION:=5}"
    : "${PROBE_DURATION:=3}"
    : "${PARALLEL:=8}"
    : "${UDP_RATES:=10,25,50,100,200}"
    : "${UDP_SIZES:=1200,1300,1350,1400,1420,1450,1472}"
  fi
  is_uint "${DURATION}" || die "--duration must be a number"
  ((DURATION >= 3)) || die "--duration must be at least 3"
  is_uint "${PARALLEL}" || die "--parallel must be a number"
  ((PARALLEL >= 2)) || die "--parallel must be at least 2"
  is_list "${UDP_RATES}" || die "--udp-rates must look like 10,25,50"
  is_list "${UDP_SIZES}" || die "--udp-sizes must look like 1200,1400"
  is_uint "${UDP_LEN}" || die "--udp-len must be a number"
  local t
  IFS=, read -ra _only_items <<<"${ONLY}"
  for t in "${_only_items[@]}"; do
    case "${t}" in
      tcp | udp | ws | bloat) ;;
      *) die "--only accepts tcp,udp,ws,bloat (got '${t}')" ;;
    esac
  done
}

want() {
  [[ ,${ONLY}, == *,"$1",* ]]
}

num() {
  local v="${1:-0}"
  if [[ ${v} =~ ^-?[0-9]+(\.[0-9]+)?([eE][-+]?[0-9]+)?$ ]]; then
    printf '%s' "${v}"
  else
    printf '0'
  fi
}

calc() {
  awk "BEGIN { printf \"%.${2:-1}f\", $1 }"
}

cmp_num() {
  awk -v a="$1" -v b="$3" -v op="$2" 'BEGIN {
    r = 0
    if (op == "gt") r = (a > b)
    else if (op == "ge") r = (a >= b)
    else if (op == "lt") r = (a < b)
    else if (op == "le") r = (a <= b)
    exit !r
  }'
}

rset() {
  R["$1"]="$2"
}

rget() {
  if [[ -n ${R[$1]+x} ]]; then
    printf '%s' "${R[$1]}"
  elif (($# > 1)); then
    printf '%s' "$2"
  else
    printf '0'
  fi
}

signed() {
  if cmp_num "$1" ge 0; then
    printf '+%s' "$1"
  else
    printf '%s' "$1"
  fi
}

max_of() {
  awk -v a="$1" -v b="$2" 'BEGIN { print (a + 0 > b + 0) ? a : b }'
}

single_best() {
  local d="$1" best=0 k
  for k in "tcp.${d}.single" "tcp.${d}.recheck" "tcp.${d}.recheck2" "tcp.${d}.cc.cubic"; do
    if [[ $(rget "${k}.status" none) == ok ]]; then
      best="$(max_of "${best}" "$(rget "${k}.mbps")")"
    fi
  done
  printf '%s' "${best}"
}

clean_text() {
  local s="${1//$'\t'/ }"
  s="${s//$'\n'/ }"
  printf '%s' "${s:0:160}"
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

proc_comm_ok() {
  local comm
  comm="$(ps -p "$1" -o comm= 2>/dev/null || true)"
  [[ ${comm} == *iperf3* || ${comm} == *wstunnel* ]]
}

stop_state() {
  local dir="$1" f pid
  [[ -d ${dir} ]] || return 0
  for f in "${dir}"/*.pid; do
    [[ -f ${f} ]] || continue
    pid="$(cat "${f}" 2>/dev/null || true)"
    if [[ -n ${pid} ]] && proc_comm_ok "${pid}"; then
      kill "${pid}" 2>/dev/null || true
      sleep 0.2
      kill -9 "${pid}" 2>/dev/null || true
    fi
    rm -f "${f}"
  done
}

cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  ui_leave
  local p
  for p in ${BG_PIDS[@]+"${BG_PIDS[@]}"}; do
    if [[ -n ${p} ]]; then
      kill_tree "${p}"
      wait "${p}" 2>/dev/null || true
    fi
  done
  if ((SSH_STARTED)) && [[ -n ${REMOTE_SCRIPT} ]] && ((!KEEP_REMOTE)); then
    ssh_run "bash $(printf '%q' "${REMOTE_SCRIPT}") stop --port ${PORT}; rm -f $(printf '%q' "${REMOTE_SCRIPT}")" >/dev/null 2>&1 || true
    ssh "${SSH_ARGS[@]}" -O exit "${SSH_TARGET}" >/dev/null 2>&1 || true
  fi
  if [[ -n ${WORK} && -d ${WORK} ]]; then
    rm -rf "${WORK}"
  fi
  exit "${rc}"
}

on_signal() {
  ui_leave
  warn "interrupted, cleaning up"
  exit 130
}

as_root() {
  if [[ ${EUID} -eq 0 ]]; then
    "$@"
  elif command -v sudo >/dev/null 2>&1; then
    sudo "$@"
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
    ssh)
      if [[ ${pm} == apt ]]; then echo openssh-client; else echo openssh-clients; fi
      ;;
    awk) echo gawk ;;
    timeout) echo coreutils ;;
    pgrep | ps) echo procps ;;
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
    die "missing dependencies: ${missing[*]} (remove --no-install to auto-install)"
  fi
  pm="$(detect_pm)"
  [[ ${pm} != none ]] || die "missing dependencies: ${missing[*]} (no apt/dnf/yum found, install them manually)"
  for c in "${missing[@]}"; do
    pkgs+=("$(pkg_for "${pm}" "${c}")")
  done
  log "installing missing packages via ${pm}: ${pkgs[*]}"
  case "${pm}" in
    apt)
      as_root apt-get update -qq >/dev/null 2>&1 || true
      as_root env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}" >/dev/null ||
        die "package install failed (are you root or do you have sudo?)"
      ;;
    *)
      if ! as_root "${pm}" install -y -q "${pkgs[@]}" >/dev/null 2>&1; then
        as_root "${pm}" install -y -q epel-release >/dev/null 2>&1 || true
        as_root "${pm}" install -y -q "${pkgs[@]}" >/dev/null ||
          die "package install failed (are you root or do you have sudo?)"
      fi
      ;;
  esac
  for c in "${missing[@]}"; do
    command -v "${c}" >/dev/null 2>&1 || die "still missing after install: ${c}"
  done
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
  command -v curl >/dev/null 2>&1 || check_deps curl
  command -v tar >/dev/null 2>&1 || die "tar is required to unpack wstunnel"
  local arch tag ver url sums tmp
  arch="$(wst_arch)" || die "unsupported CPU architecture: $(uname -m); use --wstunnel-binary"
  mkdir -p "${CACHE_DIR}"
  tmp="$(mktemp -d "${CACHE_DIR}/dl.XXXXXX")"
  log "resolving latest wstunnel release"
  tag="$(curl -fsSL --connect-timeout 10 --max-time 20 -o /dev/null -w '%{url_effective}' "${GH_MIRROR}${WST_REPO}/releases/latest" 2>/dev/null || true)"
  tag="${tag##*/}"
  if [[ ! ${tag} =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    warn "could not resolve the latest release, using v${WST_FALLBACK_VERSION}"
    tag="v${WST_FALLBACK_VERSION}"
  fi
  ver="${tag#v}"
  url="${GH_MIRROR}${WST_REPO}/releases/download/${tag}/wstunnel_${ver}_linux_${arch}.tar.gz"
  log "downloading wstunnel ${tag} (${arch}) - stalls abort after 30s"
  if ! curl -fL --connect-timeout 10 --max-time 900 --speed-limit 2048 --speed-time 30 --retry 2 \
    --progress-bar -o "${tmp}/wst.tgz" "${url}" 2>&2; then
    rm -rf "${tmp}"
    die "wstunnel download failed. Download it manually and pass --wstunnel-binary PATH (or use --gh-mirror)"
  fi
  sums="$(curl -fsSL --connect-timeout 10 --max-time 20 "${GH_MIRROR}${WST_REPO}/releases/download/${tag}/checksums.txt" 2>/dev/null || true)"
  if [[ -n ${sums} ]] && command -v sha256sum >/dev/null 2>&1; then
    local want_sum got_sum
    want_sum="$(awk -v f="wstunnel_${ver}_linux_${arch}.tar.gz" '$2 == f { print $1 }' <<<"${sums}")"
    got_sum="$(sha256sum "${tmp}/wst.tgz" | awk '{ print $1 }')"
    if [[ -n ${want_sum} && ${want_sum} != "${got_sum}" ]]; then
      rm -rf "${tmp}"
      die "wstunnel checksum mismatch, refusing to use the download"
    fi
    sub "sha256 verified"
  fi
  tar -xzf "${tmp}/wst.tgz" -C "${tmp}" wstunnel || {
    rm -rf "${tmp}"
    die "could not unpack the wstunnel archive"
  }
  chmod +x "${tmp}/wstunnel"
  mv -f "${tmp}/wstunnel" "${CACHE_DIR}/wstunnel"
  rm -rf "${tmp}"
  WST_BIN="${CACHE_DIR}/wstunnel"
}

ensure_wstunnel() {
  if [[ -n ${WST_BIN} ]]; then
    [[ -f ${WST_BIN} ]] || {
      warn "wstunnel binary not found: ${WST_BIN}"
      return 1
    }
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
    warn "wstunnel not found and --no-install is set"
    return 1
  else
    wst_download
  fi
  if ! "${WST_BIN}" --version >/dev/null 2>&1; then
    warn "wstunnel binary does not run on this system: ${WST_BIN}"
    WST_BIN=""
    return 1
  fi
  return 0
}

port_open() {
  timeout 2 bash -c "exec 3<>/dev/tcp/\$1/\$2" _ "$1" "$2" 2>/dev/null
}

port_listening() {
  local hex
  hex="$(printf '%04X' "$1")"
  awk -v h="${hex}" '$4 == "0A" { n = split($2, a, ":"); if (a[n] == h) found = 1 } END { exit !found }' /proc/net/tcp /proc/net/tcp6 2>/dev/null
}

wait_listen() {
  local port="$1" tries="${2:-20}" i
  for ((i = 0; i < tries; i++)); do
    if port_listening "${port}"; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

wait_port() {
  local host="$1" port="$2" tries="${3:-20}" i
  for ((i = 0; i < tries; i++)); do
    if port_open "${host}" "${port}"; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

pick_port() {
  local p=$((15000 + RANDOM % 20000))
  while port_open 127.0.0.1 "${p}"; do
    p=$((p + 1))
  done
  echo "${p}"
}

start_detached() {
  local pidfile="$1" logfile="$2"
  shift 2
  if command -v setsid >/dev/null 2>&1; then
    setsid nohup "$@" >"${logfile}" 2>&1 </dev/null &
  else
    nohup "$@" >"${logfile}" 2>&1 </dev/null &
  fi
  echo $! >"${pidfile}"
}

run_server() {
  check_deps iperf3
  STATE_DIR="/tmp/netshell-bwtest-$(id -u)-${PORT}"
  mkdir -p "${STATE_DIR}"
  stop_state "${STATE_DIR}"
  local ws_ok=0 bind="${BIND_ADDR:-0.0.0.0}"
  if ((!NO_WS)); then
    if ensure_wstunnel; then
      ws_ok=1
    else
      warn "continuing without WebSocket support"
    fi
  fi
  local iperf_args=(-s -p "${PORT}")
  if [[ -n ${BIND_ADDR} ]]; then
    iperf_args+=(-B "${BIND_ADDR}")
  fi
  local wst_args=()
  if ((ws_ok)); then
    wst_args=(server)
    if "${WST_BIN}" server --help 2>&1 | grep -q -- '--restrict-to'; then
      wst_args+=(--restrict-to "127.0.0.1:${PORT}")
    else
      warn "this wstunnel has no --restrict-to; the WS port is an open proxy, firewall it"
    fi
    wst_args+=("ws://${bind}:${WS_PORT}")
  fi
  if ((DAEMON)); then
    start_detached "${STATE_DIR}/iperf3.pid" "${STATE_DIR}/iperf3.log" iperf3 "${iperf_args[@]}"
    if ((ws_ok)); then
      start_detached "${STATE_DIR}/wstunnel.pid" "${STATE_DIR}/wstunnel.log" env -u NO_COLOR "${WST_BIN}" "${wst_args[@]}"
    fi
    wait_listen "${PORT}" 40 || die "iperf3 server did not start: $(tail -n 3 "${STATE_DIR}/iperf3.log" 2>/dev/null || true)"
    if ((ws_ok)); then
      wait_listen "${WS_PORT}" 40 || {
        warn "wstunnel server did not start: $(tail -n 3 "${STATE_DIR}/wstunnel.log" 2>/dev/null || true)"
        ws_ok=0
      }
    fi
    echo "BWTEST_READY ws=${ws_ok}"
    trap - EXIT
    return 0
  fi
  if ((ws_ok)); then
    env -u NO_COLOR "${WST_BIN}" "${wst_args[@]}" >"${STATE_DIR}/wstunnel.log" 2>&1 &
    BG_PIDS+=("$!")
    echo $! >"${STATE_DIR}/wstunnel.pid"
  fi
  iperf3 "${iperf_args[@]}" &
  local ipid=$!
  BG_PIDS+=("${ipid}")
  echo "${ipid}" >"${STATE_DIR}/iperf3.pid"
  sleep 0.5
  log "${PROG} server ready"
  sub "iperf3 : TCP+UDP ${PORT}"
  if ((ws_ok)); then
    sub "wstunnel: TCP ${WS_PORT} (forwards only to 127.0.0.1:${PORT})"
  else
    sub "wstunnel: disabled"
  fi
  sub "open these ports in the firewall, then run: bwtest.sh client <this-server-ip>"
  wait "${ipid}" || true
}

run_stop() {
  STATE_DIR="/tmp/netshell-bwtest-$(id -u)-${PORT}"
  stop_state "${STATE_DIR}"
  log "server on port ${PORT} stopped"
}

ssh_init() {
  SSH_ARGS=(-o ConnectTimeout=10 -o ServerAliveInterval=15 -o ControlMaster=auto -o "ControlPath=${WORK}/cm-%C" -o ControlPersist=300)
  if [[ -n ${SSH_PORT} ]]; then
    SSH_ARGS+=(-p "${SSH_PORT}")
  fi
  if [[ -n ${SSH_KEY} ]]; then
    SSH_ARGS+=(-i "${SSH_KEY}")
  fi
}

ssh_run() {
  local sshcmd=(ssh "${SSH_ARGS[@]}" "${SSH_TARGET}" "$*")
  "${sshcmd[@]}"
}

start_remote_server() {
  check_deps ssh
  ssh_init
  local src="${SELF}"
  if [[ ! -f ${src} || ${src} == /dev/fd/* || ${src} == /proc/* ]]; then
    check_deps curl
    src="${WORK}/self.sh"
    log "fetching a copy of the script for the remote side"
    curl -fsSL --connect-timeout 10 --max-time 30 -o "${src}" "${RAW_URL}" ||
      die "cannot read the script from a pipe; save bwtest.sh to a file and run it from there"
  fi
  REMOTE_SCRIPT="/tmp/netshell-bwtest-r$$.sh"
  SSH_STARTED=1
  log "starting remote server on ${SSH_TARGET}"
  ssh_run "cat > $(printf '%q' "${REMOTE_SCRIPT}")" <"${src}" || die "ssh to ${SSH_TARGET} failed"
  local rcmd out
  rcmd="bash $(printf '%q' "${REMOTE_SCRIPT}") server --daemon --port ${PORT} --ws-port ${WS_PORT}"
  if ((NO_INSTALL)); then
    rcmd+=" --no-install"
  fi
  if [[ -n ${REMOTE_WST_BIN} ]]; then
    rcmd+=" --wstunnel-binary $(printf '%q' "${REMOTE_WST_BIN}")"
  fi
  if [[ -n ${GH_MIRROR} ]]; then
    rcmd+=" --gh-mirror $(printf '%q' "${GH_MIRROR}")"
  fi
  if ! want ws; then
    rcmd+=" --no-ws"
  fi
  out="$(ssh_run "${rcmd}" 2>&1)" || die "remote server failed to start: $(clean_text "${out}")"
  if [[ ${out} == *"BWTEST_READY ws=1"* ]]; then
    REMOTE_WS=1
  fi
  sub "remote server up (websocket: $([[ ${REMOTE_WS} -eq 1 ]] && echo yes || echo no))"
}

iperf_run() {
  local out="$1" dur="$2"
  shift 2
  local attempt=0 rc err extra=()
  if ((HAS_CONNECT_TIMEOUT)); then
    extra=(--connect-timeout 5000)
  fi
  IPERF_ERR=""
  while ((attempt < IPERF_RETRIES)); do
    attempt=$((attempt + 1))
    rc=0
    timeout -k 3 "$((dur + OMIT + 20))" iperf3 -c "${T_HOST}" -p "${T_PORT}" -J ${extra[@]+"${extra[@]}"} "$@" >"${out}" 2>"${out}.err" || rc=$?
    err=""
    if jq -e . "${out}" >/dev/null 2>&1; then
      err="$(jq -r '.error // empty' "${out}")"
    elif ((rc == 124 || rc == 137)); then
      err="timeout"
    else
      err="$(head -c 200 "${out}.err" 2>/dev/null | tr '\n' ' ')"
      [[ -n ${err} ]] || err="no result (exit ${rc})"
    fi
    if [[ -z ${err} ]]; then
      return 0
    fi
    case "${err}" in
      *busy* | *refused* | *"unable to connect"* | *"Connection reset"* | *"closed unexpectedly"*)
        sleep 2
        continue
        ;;
    esac
    break
  done
  IPERF_ERR="$(clean_text "${err}")"
  return 1
}

tcp_extract() {
  jq -r '[(.end.sum_received.bits_per_second // 0), (.end.sum_sent.retransmits // 0), (.end.sum_sent.bytes // 0), (.end.cpu_utilization_percent.host_total // 0)] | map(tostring) | join(" ")' "$1" 2>/dev/null || echo "0 0 0 0"
}

udp_extract() {
  jq -r '(.end.sum_received // .end.sum) as $r | (.end.sum_sent // .end.sum) as $s
    | [($r.bits_per_second // 0),
       (if ($s.bytes // 0) <= 0 then 100
        elif ($r.bytes // 0) < 0.5 * $s.bytes then (100 * (1 - $r.bytes / $s.bytes))
        else ($r.lost_percent // 0) end),
       ($r.jitter_ms // 0)] | map(tostring) | join(" ")' "$1" 2>/dev/null || echo "0 100 0"
}

tcp_test() {
  local key="$1" dir="$2" par="$3" cc="${4:-}" label="$5"
  local args=(-t "${DURATION}" -O "${OMIT}" -P "${par}")
  if [[ ${dir} == down ]]; then
    args+=(-R)
  fi
  if [[ -n ${cc} ]]; then
    args+=(-C "${cc}")
  fi
  log "TCP ${label} ${dir}load"
  local attempt
  for attempt in 1 2; do
    if iperf_run "${WORK}/${key}.json" "${DURATION}" "${args[@]}"; then
      local bps retr bytes cpu mbps pct
      read -r bps retr bytes cpu <<<"$(tcp_extract "${WORK}/${key}.json")"
      bps="$(num "${bps}")"
      retr="$(num "${retr}")"
      bytes="$(num "${bytes}")"
      cpu="$(num "${cpu}")"
      if cmp_num "${bps}" le 0; then
        IPERF_ERR="stalled: no data transferred"
        continue
      fi
      mbps="$(calc "${bps} / 1000000" 2)"
      pct="$(calc "(${bytes} > 0) ? ${retr} / (${bytes} / 1448) * 100 : 0" 2)"
      rset "${key}.status" ok
      rset "${key}.mbps" "${mbps}"
      rset "${key}.retr" "${retr}"
      rset "${key}.retr_pct" "${pct}"
      rset "${key}.cpu" "${cpu}"
      sub "${mbps} Mbit/s, retransmits ${retr} (${pct}%)"
      return 0
    fi
    if [[ ${IPERF_ERR} != "stalled"* && ${IPERF_ERR} != timeout ]]; then
      break
    fi
  done
  rset "${key}.status" error
  rset "${key}.mbps" 0
  rset "${key}.retr" 0
  rset "${key}.retr_pct" 0
  rset "${key}.error" "${IPERF_ERR}"
  sub "failed: ${IPERF_ERR}"
  return 0
}

run_tcp() {
  local d
  for d in up down; do
    tcp_test "tcp.${d}.single" "${d}" 1 "" "single stream"
    tcp_test "tcp.${d}.multi" "${d}" "${PARALLEL}" "" "${PARALLEL} streams"
    if [[ $(rget "tcp.${d}.single.status" none) == ok && $(rget "tcp.${d}.multi.status" none) == ok ]] &&
      cmp_num "$(rget "tcp.${d}.multi.mbps")" ge 2 &&
      cmp_num "$(rget "tcp.${d}.multi.mbps")" gt "$(calc "$(rget "tcp.${d}.single.mbps") * 1.6" 2)"; then
      tcp_test "tcp.${d}.recheck" "${d}" 1 "" "single stream (confirming)"
    fi
  done
  local cc dirs
  IFS=, read -ra _ccs <<<"${CC_LIST}"
  dirs=(up down)
  if ((QUICK)); then
    dirs=(down)
  fi
  for d in "${dirs[@]}"; do
    for cc in "${_ccs[@]}"; do
      if [[ ${d} == up ]] && ! grep -qw "${cc}" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        rset "tcp.${d}.cc.${cc}.status" na
        sub "congestion control ${cc} not available locally, skipped"
        continue
      fi
      tcp_test "tcp.${d}.cc.${cc}" "${d}" 1 "${cc}" "${cc}"
      if [[ $(rget "tcp.${d}.cc.${cc}.status" na) != ok ]]; then
        rset "tcp.${d}.cc.${cc}.status" na
      fi
    done
  done
}

udp_one() {
  local key="$1" rate="$2" len="$3" dur="$4" dir="$5"
  local args=(-u -b "${rate}M" -l "${len}" -t "${dur}")
  if [[ ${dir} == down ]]; then
    args+=(-R)
  fi
  local attempt got=0
  for attempt in 1 2; do
    if iperf_run "${WORK}/${key}.json" "${dur}" "${args[@]}"; then
      got=1
      break
    fi
    sleep 1
  done
  if ((got)); then
    local bps loss jit
    read -r bps loss jit <<<"$(udp_extract "${WORK}/${key}.json")"
    rset "${key}.status" ok
    rset "${key}.mbps" "$(calc "$(num "${bps}") / 1000000" 2)"
    rset "${key}.loss" "$(calc "$(num "${loss}")" 2)"
    rset "${key}.jitter" "$(calc "$(num "${jit}")" 3)"
  else
    rset "${key}.status" error
    rset "${key}.mbps" 0
    rset "${key}.loss" 100
    rset "${key}.jitter" 0
    rset "${key}.error" "${IPERF_ERR}"
  fi
}

run_udp_ladder() {
  local d rate stop clean
  local -a rates=()
  IFS=, read -ra _rates <<<"${UDP_RATES}"
  while IFS= read -r rate; do
    rates+=("${rate}")
  done < <(printf '%s\n' "${_rates[@]}" | sort -n -u)
  for d in up down; do
    stop=0
    clean=0
    local contiguous=1
    for rate in "${rates[@]}"; do
      if ((stop)); then
        rset "udp.${d}.${rate}.status" skipped
        continue
      fi
      log "UDP ${d}load at ${rate} Mbit/s"
      udp_one "udp.${d}.${rate}" "${rate}" "${UDP_LEN}" "${UDP_DURATION}" "${d}"
      sub "got $(rget "udp.${d}.${rate}.mbps") Mbit/s, loss $(rget "udp.${d}.${rate}.loss")%, jitter $(rget "udp.${d}.${rate}.jitter") ms"
      if cmp_num "$(rget "udp.${d}.${rate}.loss")" ge 50; then
        stop=1
      fi
      if ((contiguous)) && cmp_num "$(rget "udp.${d}.${rate}.loss")" lt 1 && [[ $(rget "udp.${d}.${rate}.status" error) == ok ]]; then
        clean="${rate}"
      else
        contiguous=0
      fi
    done
    rset "udp.${d}.max_clean" "${clean}"
  done
}

probe_bad() {
  awk -v l="$1" -v b="$2" 'BEGIN { exit !(l >= 25 && l - b >= 25) }'
}

probe_one() {
  local d="$1" size="$2" base="${3:-0}" first
  udp_one "probe.${d}.${size}" "${PROBE_RATE}" "${size}" "${PROBE_DURATION}" "${d}"
  PROBE_LOSS="$(rget "probe.${d}.${size}.loss" 100)"
  if probe_bad "${PROBE_LOSS}" "${base}"; then
    first="${PROBE_LOSS}"
    sub "loss ${first}%, confirming"
    udp_one "probe.${d}.${size}" "${PROBE_RATE}" "${size}" "${PROBE_DURATION}" "${d}"
    PROBE_LOSS="$(rget "probe.${d}.${size}.loss" 100)"
    if cmp_num "${first}" lt "${PROBE_LOSS}"; then
      PROBE_LOSS="${first}"
      rset "probe.${d}.${size}.loss" "${first}"
    fi
  fi
}

run_udp_probe() {
  local d s loss base hole clean lo hi mid i
  local sizes=()
  IFS=, read -ra _raw_sizes <<<"${UDP_SIZES}"
  while IFS= read -r s; do
    sizes+=("${s}")
  done < <(printf '%s\n' "${_raw_sizes[@]}" | sort -n -u)
  rset probe.sizes "${UDP_SIZES}"
  for d in up down; do
    base=""
    hole=0
    clean=0
    for s in "${sizes[@]}"; do
      if ((hole)); then
        rset "probe.${d}.${s}.status" skipped
        continue
      fi
      log "UDP ${d}load packet size ${s} B"
      probe_one "${d}" "${s}" "${base:-0}"
      loss="${PROBE_LOSS}"
      sub "loss ${loss}%"
      if [[ -z ${base} ]]; then
        base="${loss}"
      fi
      if probe_bad "${loss}" "${base}"; then
        hole="${s}"
      else
        clean="${s}"
      fi
    done
    rset "probe.${d}.base_loss" "${base:-0}"
    if cmp_num "${base:-0}" ge 50; then
      rset "probe.${d}.state" inconclusive
      rset "probe.${d}.clean" 0
      rset "probe.${d}.hole" 0
      continue
    fi
    if ((hole && clean && hole - clean > 6)); then
      lo="${clean}"
      hi="${hole}"
      for ((i = 0; i < 5; i++)); do
        if ((hi - lo <= 4)); then
          break
        fi
        mid=$(((lo + hi) / 2))
        log "UDP ${d}load refining packet size ${mid} B"
        probe_one "${d}" "${mid}" "${base}"
        loss="${PROBE_LOSS}"
        sub "loss ${loss}%"
        if probe_bad "${loss}" "${base}"; then
          hi="${mid}"
        else
          lo="${mid}"
        fi
      done
      clean="${lo}"
      hole="${hi}"
    fi
    rset "probe.${d}.clean" "${clean}"
    rset "probe.${d}.hole" "${hole}"
    if ((hole)); then
      rset "probe.${d}.state" blackhole
    else
      rset "probe.${d}.state" clean
    fi
  done
}

ping_parse() {
  awk '
    /packet loss/ { for (i = 1; i <= NF; i++) if ($i ~ /%/) { l = $i; gsub("%", "", l) } }
    /min\/avg\/max/ { split($4, a, "/"); mn = a[1]; av = a[2]; mx = a[3]; md = (a[4] == "" ? 0 : a[4]); have = 1 }
    END { if (have) printf "%s %s %s %s %s\n", mn, av, mx, md, (l == "" ? 0 : l); else print "NA" }
  '
}

ping_run() {
  local count="$1" pargs=(-n -q -c "$1" -i 0.2 -W 2)
  if [[ ${TARGET} == *:* ]]; then
    pargs+=(-6)
  fi
  timeout -k 2 "$((count / 4 + 12))" ping "${pargs[@]}" "${TARGET}" 2>/dev/null | ping_parse || echo NA
}

run_idle_ping() {
  log "idle latency (ping)"
  local out mn av mx md loss
  out="$(ping_run 15)"
  if [[ ${out} == NA* ]]; then
    rset ping.status na
    sub "ping failed (ICMP blocked?), latency checks skipped"
    return 0
  fi
  read -r mn av mx md loss <<<"${out}"
  loss="$(calc "${loss}" 1)"
  rset ping.status ok
  rset ping.min "${mn}"
  rset ping.avg "${av}"
  rset ping.max "${mx}"
  rset ping.jitter "${md}"
  rset ping.loss "${loss}"
  sub "rtt min/avg/max ${mn}/${av}/${mx} ms, loss ${loss}%"
}

run_bloat() {
  if [[ $(rget ping.status na) != ok ]]; then
    return 0
  fi
  local d out mn av mx md loss ldur pcount bg
  for d in up down; do
    log "latency under ${d}load"
    ldur=$((DURATION + 3))
    local args=(-t "${ldur}" -P 4)
    if [[ ${d} == down ]]; then
      args+=(-R)
    fi
    (iperf_run "${WORK}/bloat.${d}.json" "${ldur}" "${args[@]}" || true) &
    bg=$!
    BG_PIDS+=("${bg}")
    sleep 2
    pcount=$(((DURATION - 1) * 5))
    ((pcount >= 10)) || pcount=10
    out="$(ping_run "${pcount}")"
    wait "${bg}" 2>/dev/null || true
    if [[ ${out} == NA* ]]; then
      rset "bloat.${d}.status" na
      sub "no ping replies under load"
      continue
    fi
    read -r mn av mx md loss <<<"${out}"
    loss="$(calc "${loss}" 1)"
    rset "bloat.${d}.status" ok
    rset "bloat.${d}.avg" "${av}"
    rset "bloat.${d}.max" "${mx}"
    rset "bloat.${d}.loss" "${loss}"
    rset "bloat.${d}.delta" "$(calc "${av} - $(rget ping.avg)" 1)"
    sub "avg ${av} ms (idle $(rget ping.avg) ms), max ${mx} ms, loss ${loss}%"
  done
}

proc_ticks() {
  awk '{ print $14 + $15 }' "/proc/$1/stat" 2>/dev/null || echo 0
}

now_ms() {
  date +%s%3N
}

ws_measure() {
  local d="$1" key="$2" wpid="$3" args=(-t "${DURATION}" -O "${OMIT}")
  if [[ ${d} == down ]]; then
    args+=(-R)
  fi
  local clk k0 k1 t0 t1 elapsed cpu bps
  clk="$(getconf CLK_TCK 2>/dev/null || echo 100)"
  k0="$(proc_ticks "${wpid}")"
  t0="$(now_ms)"
  if iperf_run "${WORK}/${key}.json" "${DURATION}" "${args[@]}"; then
    t1="$(now_ms)"
    k1="$(proc_ticks "${wpid}")"
    elapsed="$(calc "(${t1} - ${t0}) / 1000" 3)"
    cpu="$(calc "(${k1} - ${k0}) / ${clk} / (${elapsed} > 0 ? ${elapsed} : 1) * 100" 0)"
    read -r bps _ _ _ <<<"$(tcp_extract "${WORK}/${key}.json")"
    if cmp_num "$(num "${bps}")" le 0; then
      IPERF_ERR="stalled: no data transferred"
      return 1
    fi
    rset "${key}.status" ok
    rset "${key}.mbps" "$(calc "$(num "${bps}") / 1000000" 2)"
    rset "${key}.cpu" "${cpu}"
    return 0
  fi
  return 1
}

run_ws() {
  if ! ensure_wstunnel; then
    rset ws.status error
    rset ws.error "wstunnel unavailable (use --wstunnel-binary)"
    return 0
  fi
  local lport hostref="${TARGET}" wpid bd
  for bd in up down; do
    if [[ -z $(rget "tcp.${bd}.single.status" "") ]]; then
      tcp_test "tcp.${bd}.single" "${bd}" 1 "" "single stream (WS baseline)"
    fi
  done
  if [[ ${TARGET} == *:* ]]; then
    hostref="[${TARGET}]"
  fi
  lport="$(pick_port)"
  log "starting wstunnel client -> ws://${hostref}:${WS_PORT}"
  env -u NO_COLOR "${WST_BIN}" client -L "tcp://${lport}:127.0.0.1:${PORT}" "ws://${hostref}:${WS_PORT}" >"${WORK}/wst-client.log" 2>&1 &
  wpid=$!
  BG_PIDS+=("${wpid}")
  if ! wait_listen "${lport}" 40; then
    rset ws.status error
    rset ws.error "wstunnel client did not start"
    return 0
  fi
  local d saved_host="${T_HOST}" saved_port="${T_PORT}" saved_retries="${IPERF_RETRIES}" ok_any=0 raw w
  T_HOST=127.0.0.1
  T_PORT="${lport}"
  IPERF_RETRIES=3
  for d in down up; do
    log "WS ${d}load through wstunnel"
    if ws_measure "${d}" "ws.${d}" "${wpid}"; then
      ok_any=1
      sub "$(rget "ws.${d}.mbps") Mbit/s, wstunnel client CPU $(rget "ws.${d}.cpu")%"
    else
      rset "ws.${d}.status" error
      rset "ws.${d}.mbps" 0
      rset "ws.${d}.error" "${IPERF_ERR}"
      sub "failed: ${IPERF_ERR}"
      if ((!ok_any)); then
        break
      fi
    fi
  done
  for d in down up; do
    [[ $(rget "ws.${d}.status" error) == ok ]] || continue
    raw="$(single_best "${d}")"
    w="$(rget "ws.${d}.mbps")"
    if cmp_num "${raw}" gt 0 && cmp_num "${w}" le "$(calc "${raw} * 0.5" 2)"; then
      log "WS ${d}load much slower than raw TCP, confirming"
      if ws_measure "${d}" "ws.${d}.re" "${wpid}" && cmp_num "$(rget "ws.${d}.re.mbps")" gt "${w}"; then
        rset "ws.${d}.mbps" "$(rget "ws.${d}.re.mbps")"
        rset "ws.${d}.cpu" "$(rget "ws.${d}.re.cpu")"
        sub "second run: $(rget "ws.${d}.mbps") Mbit/s"
      fi
    fi
  done
  T_HOST="${saved_host}"
  T_PORT="${saved_port}"
  IPERF_RETRIES="${saved_retries}"
  kill_tree "${wpid}"
  wait "${wpid}" 2>/dev/null || true
  for d in down up; do
    [[ $(rget "ws.${d}.status" error) == ok ]] || continue
    raw="$(single_best "${d}")"
    w="$(rget "ws.${d}.mbps")"
    if cmp_num "${w}" ge "$(calc "${raw} * 1.25" 2)" && cmp_num "$(calc "${w} - ${raw}" 2)" ge 2; then
      tcp_test "tcp.${d}.recheck2" "${d}" 1 "" "single stream (confirming)"
    fi
  done
  if ((ok_any)); then
    rset ws.status ok
  else
    rset ws.status error
    rset ws.error "$(rget ws.down.error "$(rget ws.up.error "no result")")"
  fi
}

dir_label() {
  if [[ $1 == up ]]; then echo "upload"; else echo "download"; fi
}

vtext() {
  local key="$1"
  shift
  case "${key}" in
    healthy) printf 'No problems detected: the link looks healthy.' ;;
    tcp_fail) printf 'TCP %s test failed or stalled (%s). Check the firewall and the server; an MTU black hole or heavy loss can also freeze TCP.' "$@" ;;
    per_flow) printf 'Per-flow shaping or DPI suspected on %s: %s parallel streams reach %s Mbit/s but a single stream only %s Mbit/s (x%s). Use several parallel connections, or check whether the ISP throttles single flows.' "$@" ;;
    window_hint) printf 'With %s ms RTT and few retransmits, the single-stream limit may just be the TCP window: try BBR and larger net.ipv4.tcp_rmem / tcp_wmem.' "$@" ;;
    asymmetric) printf 'Asymmetric path: %s reaches %s Mbit/s but %s only %s Mbit/s (x%s slower). The two directions are routed or limited differently.' "$@" ;;
    mtu_hole) printf 'MTU black hole on the %s path: UDP payloads up to %s bytes pass, %s bytes and larger are dropped. Keep IP packets under %s bytes: set the interface MTU to about %s (subtract the overhead if it is inside a tunnel: WireGuard about 60, udp2raw more) and clamp TCP: iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss %s' "$@" ;;
    multi_loss) printf 'Multi-stream beats single-stream on %s (%s streams %s vs %s Mbit/s) because random packet loss limits each TCP flow; this is loss, not per-flow shaping. Fix the loss first.' "$@" ;;
    udp_vs_tcp) printf 'On %s UDP passes cleanly at %s Mbit/s while one TCP flow only gets %s Mbit/s: the limit is applied to TCP flows, not to the link.' "$@" ;;
    retrans_high) printf 'High TCP retransmits on %s: %s%% of packets (retransmits single/multi: %s). The path is losing packets: congestion, a policer or a bad link.' "$@" ;;
    loss_low) printf 'Packet loss of %s%% on %s even at only %s Mbit/s: the path is lossy (random loss, bad link or aggressive policing).' "$@" ;;
    udp_ceiling) printf 'Highest UDP rate with loss under 1%%: upload %s, download %s (Mbit/s).' "$@" ;;
    cc_bbr) printf 'BBR beats CUBIC on %s (%s vs %s Mbit/s): loss is hurting loss-based congestion control. Enable BBR: sysctl -w net.core.default_qdisc=fq net.ipv4.tcp_congestion_control=bbr' "$@" ;;
    ws_faster) printf 'WebSocket is faster than raw TCP on %s (%s vs %s Mbit/s): plain TCP looks shaped while web-like traffic is not. A WS (or CDN-style) transport is worth using.' "$@" ;;
    ws_slow_cpu) printf 'WebSocket is much slower than raw TCP on %s (%s vs %s Mbit/s) and wstunnel uses %s%% of a core: the tunnel is CPU bound. Use a faster CPU or a lighter transport.' "$@" ;;
    ws_slow_shape) printf 'WebSocket is much slower than raw TCP on %s (%s vs %s Mbit/s) while the tunnel CPU is fine (%s%%): WS/HTTP traffic is probably shaped on this port, or the WS path is worse.' "$@" ;;
    ws_ok) printf 'WebSocket overhead is small on %s (%s vs %s Mbit/s raw TCP).' "$@" ;;
    ws_fail) printf 'WebSocket test failed (%s). Is the wstunnel server running and TCP port %s open?' "$@" ;;
    bloat) printf 'Bufferbloat under %s load: latency rises from %s ms to %s ms (+%s ms). Use fq_codel/cake (SQM) or a shaper slightly below line rate on the bottleneck.' "$@" ;;
    *) printf '%s' "${key}" ;;
  esac
}

add_verdict() {
  local sev="$1" key="$2"
  shift 2
  VERDICT_SEV+=("${sev}")
  VERDICT_KEY+=("${key}")
  VERDICT_MSG+=("$(vtext "${key}" "$@")")
}

compute_verdicts() {
  local d s m ratio pct rtt label
  rtt="$(rget ping.avg 0)"
  if want tcp; then
    for d in up down; do
      label="$(dir_label "${d}")"
      s="$(single_best "${d}")"
      m="$(rget "tcp.${d}.multi.mbps")"
      if [[ $(rget "tcp.${d}.single.status" error) != ok || $(rget "tcp.${d}.multi.status" error) != ok ]]; then
        add_verdict BAD tcp_fail "${label}" "$(rget "tcp.${d}.single.error" "$(rget "tcp.${d}.multi.error" "no data")")"
        continue
      fi
      if cmp_num "${m}" ge 2 && cmp_num "${m}" gt "$(calc "${s} * 2" 2)"; then
        ratio="$(calc "${m} / (${s} > 0.01 ? ${s} : 0.01)" 1)"
        if want udp && cmp_num "$(rget "probe.${d}.base_loss" 0)" ge 1; then
          add_verdict INFO multi_loss "${label}" "${PARALLEL}" "${m}" "${s}"
        else
          add_verdict WARN per_flow "${label}" "${PARALLEL}" "${m}" "${s}" "${ratio}"
          if want udp && cmp_num "$(rget "udp.${d}.max_clean" 0)" ge "$(calc "${s} * 2" 2)"; then
            add_verdict INFO udp_vs_tcp "${label}" "$(rget "udp.${d}.max_clean" 0)" "${s}"
          fi
          if cmp_num "$(rget "tcp.${d}.single.retr_pct")" lt 0.3 && cmp_num "${rtt}" ge 40; then
            add_verdict INFO window_hint "${rtt}"
          fi
        fi
      fi
      pct="$(rget "tcp.${d}.single.retr_pct")"
      if cmp_num "$(rget "tcp.${d}.multi.retr_pct")" gt "${pct}"; then
        pct="$(rget "tcp.${d}.multi.retr_pct")"
      fi
      if cmp_num "${pct}" ge 3; then
        add_verdict BAD retrans_high "${label}" "${pct}" "$(rget "tcp.${d}.single.retr")/$(rget "tcp.${d}.multi.retr")"
      elif cmp_num "${pct}" ge 0.5; then
        add_verdict WARN retrans_high "${label}" "${pct}" "$(rget "tcp.${d}.single.retr")/$(rget "tcp.${d}.multi.retr")"
      fi
      if [[ $(rget "tcp.${d}.cc.bbr.status" na) == ok && $(rget "tcp.${d}.cc.cubic.status" na) == ok ]]; then
        local bb cu
        bb="$(rget "tcp.${d}.cc.bbr.mbps")"
        cu="$(rget "tcp.${d}.cc.cubic.mbps")"
        if cmp_num "${bb}" ge "$(calc "${cu} * 1.5" 2)" && cmp_num "$(calc "${bb} - ${cu}" 2)" ge 2; then
          add_verdict WARN cc_bbr "${label}" "${bb}" "${cu}"
        fi
      fi
    done
    local bu bd
    bu="$(max_of "$(rget tcp.up.multi.mbps)" "$(single_best up)")"
    bd="$(max_of "$(rget tcp.down.multi.mbps)" "$(single_best down)")"
    if cmp_num "${bu}" gt 0 && cmp_num "${bd}" gt 0; then
      if cmp_num "${bu}" ge "$(calc "${bd} * 2" 2)"; then
        add_verdict WARN asymmetric "$(dir_label up)" "${bu}" "$(dir_label down)" "${bd}" "$(calc "${bu} / ${bd}" 1)"
      elif cmp_num "${bd}" ge "$(calc "${bu} * 2" 2)"; then
        add_verdict WARN asymmetric "$(dir_label down)" "${bd}" "$(dir_label up)" "${bu}" "$(calc "${bd} / ${bu}" 1)"
      fi
    fi
  fi
  if want udp; then
    local hole clean min_clean=0 hole_dir="" first_hole=0 l mtu mss ip_len
    for d in up down; do
      if [[ $(rget "probe.${d}.state" none) == blackhole ]]; then
        hole="$(rget "probe.${d}.hole")"
        clean="$(rget "probe.${d}.clean")"
        if ((first_hole == 0 || hole < first_hole)); then
          first_hole="${hole}"
          min_clean="${clean}"
          hole_dir="${hole_dir:+${hole_dir}+}$(dir_label "${d}")"
        else
          hole_dir="${hole_dir:+${hole_dir}+}$(dir_label "${d}")"
        fi
      fi
      l="$(rget "probe.${d}.base_loss" -1)"
      if cmp_num "${l}" ge 1; then
        local sev=WARN
        if cmp_num "${l}" ge 5; then sev=BAD; fi
        add_verdict "${sev}" loss_low "${l}" "$(dir_label "${d}")" "${PROBE_RATE}"
      fi
    done
    if ((first_hole)); then
      ip_len=$((min_clean + 28))
      mtu=$((ip_len / 10 * 10))
      if ((mtu < 1280)); then mtu=1280; fi
      mss=$((ip_len - 40))
      add_verdict BAD mtu_hole "${hole_dir}" "${min_clean}" "${first_hole}" "${ip_len}" "${mtu}" "${mss}"
    fi
    if [[ -n $(rget udp.up.max_clean "") ]]; then
      cu="$(rget udp.up.max_clean 0)"
      cd_="$(rget udp.down.max_clean 0)"
      none_word="none"
      cmp_num "${cu}" le 0 && cu="${none_word}"
      cmp_num "${cd_}" le 0 && cd_="${none_word}"
      add_verdict INFO udp_ceiling "${cu}" "${cd_}"
    fi
  fi
  if want ws && [[ -n $(rget ws.status "") ]]; then
    if [[ $(rget ws.status error) != ok ]]; then
      add_verdict WARN ws_fail "$(rget ws.error unknown)" "${WS_PORT}"
    else
      local w raw cpu
      for d in down up; do
        [[ $(rget "ws.${d}.status" error) == ok ]] || continue
        label="$(dir_label "${d}")"
        w="$(rget "ws.${d}.mbps")"
        raw="$(single_best "${d}")"
        cpu="$(rget "ws.${d}.cpu")"
        if ! cmp_num "${raw}" gt 0; then
          continue
        fi
        if cmp_num "${w}" ge "$(calc "${raw} * 1.25" 2)" && cmp_num "$(calc "${w} - ${raw}" 2)" ge 2; then
          add_verdict WARN ws_faster "${label}" "${w}" "${raw}"
        elif cmp_num "${w}" le "$(calc "${raw} * 0.5" 2)"; then
          if cmp_num "${cpu}" ge 85; then
            add_verdict WARN ws_slow_cpu "${label}" "${w}" "${raw}" "${cpu}"
          else
            add_verdict WARN ws_slow_shape "${label}" "${w}" "${raw}" "${cpu}"
          fi
        else
          add_verdict INFO ws_ok "${label}" "${w}" "${raw}"
        fi
      done
    fi
  fi
  if want bloat; then
    local idle loaded delta
    idle="$(rget ping.avg 0)"
    for d in up down; do
      [[ $(rget "bloat.${d}.status" na) == ok ]] || continue
      loaded="$(rget "bloat.${d}.avg")"
      delta="$(rget "bloat.${d}.delta")"
      if cmp_num "${delta}" ge 50 || { cmp_num "${delta}" ge 25 && cmp_num "${loaded}" ge "$(calc "${idle} * 3" 2)"; }; then
        add_verdict BAD bloat "$(dir_label "${d}")" "${idle}" "${loaded}" "${delta}"
      elif cmp_num "${delta}" ge 25; then
        add_verdict WARN bloat "$(dir_label "${d}")" "${idle}" "${loaded}" "${delta}"
      fi
    done
  fi
  local i bad=0
  for i in "${!VERDICT_SEV[@]}"; do
    if [[ ${VERDICT_SEV[${i}]} == BAD || ${VERDICT_SEV[${i}]} == WARN ]]; then
      bad=1
    fi
  done
  if ((!bad)); then
    add_verdict OK healthy
  fi
}

paint() {
  local color="$1" text="$2" width="${3:-0}"
  printf '%s%*s%s' "${color}" "${width}" "${text}" "${C_RESET}"
}

loss_color() {
  if cmp_num "$1" lt 1; then
    printf '%s' "${C_GREEN}"
  elif cmp_num "$1" lt 5; then
    printf '%s' "${C_YELLOW}"
  else
    printf '%s' "${C_RED}"
  fi
}

cell_mbps() {
  local key="$1" w="${2:-10}"
  if [[ $(rget "${key}.status" none) == ok ]]; then
    paint "" "$(rget "${key}.mbps")" "${w}"
  elif [[ $(rget "${key}.status" none) == na ]]; then
    paint "${C_DIM}" "n/a" "${w}"
  elif [[ $(rget "${key}.status" none) == error ]]; then
    paint "${C_RED}" "FAIL" "${w}"
  else
    paint "${C_DIM}" "-" "${w}"
  fi
}

cell_retr() {
  local key="$1" w="${2:-10}"
  if [[ $(rget "${key}.status" none) == ok ]]; then
    paint "" "$(rget "${key}.retr")" "${w}"
  else
    paint "${C_DIM}" "-" "${w}"
  fi
}

cell_loss() {
  local key="$1" w="${2:-9}" st
  st="$(rget "${key}.status" none)"
  if [[ ${st} == ok ]]; then
    paint "$(loss_color "$(rget "${key}.loss")")" "$(rget "${key}.loss")%" "${w}"
  else
    paint "${C_DIM}" "-" "${w}"
  fi
}

rule() {
  printf '%s%s%s\n' "${C_DIM}" "------------------------------------------------------------------------" "${C_RESET}"
}

heading() {
  printf '\n%s%s%s\n' "${C_BOLD}${C_CYAN}" "$1" "${C_RESET}"
}

print_summary() {
  printf '\n%s%s %s%s  target %s  %s\n' "${C_BOLD}" "${PROG}" "${VERSION}" "${C_RESET}" "${TARGET}" "$(date '+%Y-%m-%d %H:%M:%S %z')"
  rule
  if [[ $(rget ping.status na) == ok ]]; then
    printf 'Latency   min/avg/max %s/%s/%s ms   jitter %s ms   loss %s%%\n' "$(rget ping.min)" "$(rget ping.avg)" "$(rget ping.max)" "$(rget ping.jitter)" "$(rget ping.loss)"
  else
    printf 'Latency   n/a (ICMP blocked or ping failed)\n'
  fi
  if want tcp; then
    heading "TCP throughput (Mbit/s)"
    printf '  %-20s %10s %10s %10s %10s\n' "test" "upload" "download" "retr up" "retr down"
    local row name
    for row in "single:1 stream" "multi:${PARALLEL} streams"; do
      name="${row#*:}"
      printf '  %-20s ' "${name}"
      cell_mbps "tcp.up.${row%%:*}" 10
      printf ' '
      cell_mbps "tcp.down.${row%%:*}" 10
      printf ' '
      cell_retr "tcp.up.${row%%:*}" 10
      printf ' '
      cell_retr "tcp.down.${row%%:*}" 10
      printf '\n'
    done
    local cc
    IFS=, read -ra _ccs <<<"${CC_LIST}"
    for cc in "${_ccs[@]}"; do
      printf '  %-20s ' "${cc} (1 stream)"
      cell_mbps "tcp.up.cc.${cc}" 10
      printf ' '
      cell_mbps "tcp.down.cc.${cc}" 10
      printf ' '
      cell_retr "tcp.up.cc.${cc}" 10
      printf ' '
      cell_retr "tcp.down.cc.${cc}" 10
      printf '\n'
    done
  fi
  if want udp; then
    heading "UDP rate ladder (payload ${UDP_LEN} B)"
    printf '  %-8s %10s %9s %9s   %10s %9s %9s\n' "target" "up recv" "loss" "jitter" "down recv" "loss" "jitter"
    local rate
    local -a rates=()
    IFS=, read -ra _rates <<<"${UDP_RATES}"
    while IFS= read -r rate; do
      rates+=("${rate}")
    done < <(printf '%s\n' "${_rates[@]}" | sort -n -u)
    for rate in "${rates[@]}"; do
      printf '  %-8s ' "${rate}M"
      cell_mbps "udp.up.${rate}" 10
      printf ' '
      cell_loss "udp.up.${rate}" 9
      printf ' '
      if [[ $(rget "udp.up.${rate}.status" none) == ok ]]; then paint "" "$(rget "udp.up.${rate}.jitter")ms" 9; else paint "${C_DIM}" "-" 9; fi
      printf '   '
      cell_mbps "udp.down.${rate}" 10
      printf ' '
      cell_loss "udp.down.${rate}" 9
      printf ' '
      if [[ $(rget "udp.down.${rate}.status" none) == ok ]]; then paint "" "$(rget "udp.down.${rate}.jitter")ms" 9; else paint "${C_DIM}" "-" 9; fi
      printf '\n'
    done
    local cu cd_
    cu="$(rget udp.up.max_clean 0) Mbit/s"
    cd_="$(rget udp.down.max_clean 0) Mbit/s"
    cmp_num "$(rget udp.up.max_clean 0)" le 0 && cu="none"
    cmp_num "$(rget udp.down.max_clean 0)" le 0 && cd_="none"
    printf '  max rate with loss < 1%%:  up %s%s%s   down %s%s%s\n' "${C_BOLD}" "${cu}" "${C_RESET}" "${C_BOLD}" "${cd_}" "${C_RESET}"
    heading "UDP packet-size probe (loss at ${PROBE_RATE} Mbit/s)"
    printf '  %-12s %10s %10s\n' "payload B" "upload" "download"
    local s
    IFS=, read -ra _raw_sizes <<<"${UDP_SIZES}"
    while IFS= read -r s; do
      printf '  %-12s ' "${s}"
      cell_loss "probe.up.${s}" 10
      printf ' '
      cell_loss "probe.down.${s}" 10
      printf '\n'
    done < <(printf '%s\n' "${_raw_sizes[@]}" | sort -n -u)
    for s in up down; do
      case "$(rget "probe.${s}.state" none)" in
        blackhole) printf '  %s: largest clean %s B, first dropped %s B  %s<- black hole%s\n' "${s}" "$(rget "probe.${s}.clean")" "$(rget "probe.${s}.hole")" "${C_RED}" "${C_RESET}" ;;
        clean) printf '  %s: all tested sizes clean (largest %s B)\n' "${s}" "$(rget "probe.${s}.clean")" ;;
        inconclusive) printf '  %s: inconclusive, heavy loss even at the smallest size\n' "${s}" ;;
      esac
    done
  fi
  if want ws && [[ -n $(rget ws.status "") ]]; then
    heading "WebSocket vs raw TCP (1 stream, Mbit/s)"
    printf '  %-20s %10s %10s\n' "test" "upload" "download"
    printf '  %-20s ' "raw TCP"
    cell_mbps "tcp.up.single" 10
    printf ' '
    cell_mbps "tcp.down.single" 10
    printf '\n'
    printf '  %-20s ' "wstunnel (WS)"
    cell_mbps "ws.up" 10
    printf ' '
    cell_mbps "ws.down" 10
    printf '\n'
    printf '  %-20s %10s %10s\n' "wstunnel client CPU" "$(rget ws.up.cpu -)%" "$(rget ws.down.cpu -)%"
  fi
  if want bloat && [[ $(rget bloat.up.status na) != na || $(rget bloat.down.status na) != na ]]; then
    heading "Bufferbloat (ping latency under load)"
    printf '  %-12s %10s %10s %10s %10s\n' "load" "idle ms" "loaded ms" "max ms" "increase"
    local dd
    for dd in up down; do
      if [[ $(rget "bloat.${dd}.status" na) == ok ]]; then
        printf '  %-12s %10s %10s %10s ' "${dd}load" "$(rget ping.avg)" "$(rget "bloat.${dd}.avg")" "$(rget "bloat.${dd}.max")"
        local col="${C_GREEN}"
        if cmp_num "$(rget "bloat.${dd}.delta")" ge 50; then col="${C_RED}"; elif cmp_num "$(rget "bloat.${dd}.delta")" ge 25; then col="${C_YELLOW}"; fi
        paint "${col}" "$(signed "$(rget "bloat.${dd}.delta")")" 10
        printf '\n'
      fi
    done
  fi
  heading "Verdict"
  local i tag col
  for i in "${!VERDICT_SEV[@]}"; do
    case "${VERDICT_SEV[${i}]}" in
      BAD)
        tag="[BAD] "
        col="${C_RED}"
        ;;
      WARN)
        tag="[WARN]"
        col="${C_YELLOW}"
        ;;
      OK)
        tag="[ OK ]"
        col="${C_GREEN}"
        ;;
      *)
        tag="[INFO]"
        col="${C_CYAN}"
        ;;
    esac
    if ((WRAP_WIDTH > 20)); then
      local wrapped first=1 wl
      wrapped="$(printf '%s' "${VERDICT_MSG[${i}]}" | fold -s -w "$((WRAP_WIDTH - 8))")"
      while IFS= read -r wl; do
        if ((first)); then
          printf ' %s%s%s %s\n' "${col}" "${tag}" "${C_RESET}" "${wl}"
          first=0
        else
          printf '        %s\n' "${wl}"
        fi
      done <<<"${wrapped}"
    else
      printf ' %s%s%s %s\n' "${col}" "${tag}" "${C_RESET}" "${VERDICT_MSG[${i}]}"
    fi
  done
  rule
}

write_json() {
  local out="$1" results verdicts k
  results="$(
    for k in "${!R[@]}"; do
      printf '%s\t%s\n' "${k}" "${R[${k}]}"
    done | jq -Rn 'reduce (inputs | split("\t")) as $kv ({}; setpath(($kv[0] | split(".")); (($kv[1] | tonumber?) // $kv[1])))'
  )"
  verdicts="$(
    local i
    for i in "${!VERDICT_SEV[@]}"; do
      printf '%s\t%s\t%s\n' "${VERDICT_SEV[${i}]}" "${VERDICT_KEY[${i}]}" "${VERDICT_MSG[${i}]}"
    done | jq -Rn '[inputs | split("\t") | {severity: .[0], key: .[1], message: .[2]}]'
  )"
  jq -n \
    --arg tool "${PROG}" --arg version "${VERSION}" --arg target "${TARGET}" \
    --arg time "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" \
    --argjson port "${PORT}" --argjson ws_port "${WS_PORT}" --argjson duration "${DURATION}" \
    --argjson parallel "${PARALLEL}" --arg only "${ONLY}" --arg rates "${UDP_RATES}" --arg sizes "${UDP_SIZES}" \
    --argjson results "${results}" --argjson verdicts "${verdicts}" \
    '{tool: $tool, version: $version, target: $target, timestamp: $time,
      params: {port: $port, ws_port: $ws_port, duration: $duration, parallel: $parallel, only: $only, udp_rates: $rates, udp_sizes: $sizes},
      results: $results, verdicts: $verdicts}' >"${out}"
  log "JSON report written to ${out}"
}

preflight() {
  log "checking server ${TARGET}:${PORT}"
  local saved="${IPERF_RETRIES}"
  IPERF_RETRIES=8
  if ! iperf_run "${WORK}/pre.json" 1 -t 1; then
    IPERF_RETRIES="${saved}"
    die "cannot reach the iperf3 server at ${TARGET}:${PORT} (${IPERF_ERR}). Start it with 'bwtest.sh server', open the port (TCP+UDP) in the firewall, or use --ssh user@host"
  fi
  IPERF_RETRIES="${saved}"
}

run_client() {
  local deps=(iperf3 jq ping awk timeout)
  check_deps "${deps[@]}"
  if iperf3 --help 2>&1 | grep -q -- '--connect-timeout'; then
    HAS_CONNECT_TIMEOUT=1
  fi
  if [[ -n ${JSON_OUT} ]]; then
    local jd
    jd="$(dirname -- "${JSON_OUT}")"
    [[ -d ${jd} && -w ${jd} ]] || die "cannot write JSON report to ${JSON_OUT}"
  fi
  T_HOST="${TARGET}"
  T_PORT="${PORT}"
  if [[ -n ${SSH_TARGET} ]]; then
    start_remote_server
  fi
  preflight
  if want ws && ((!NO_WS)); then
    if [[ -n ${SSH_TARGET} && ${REMOTE_WS} -eq 0 ]]; then
      warn "remote wstunnel is not running, WebSocket test will report a failure"
    fi
  fi
  run_idle_ping
  if want tcp; then run_tcp; fi
  if want udp; then
    run_udp_probe
    run_udp_ladder
  fi
  if want ws; then run_ws; fi
  if want bloat; then run_bloat; fi
  compute_verdicts
  print_summary
  if [[ -n ${JSON_OUT} ]]; then
    write_json "${JSON_OUT}"
  fi
}

UI_ACTIVE=0
UI_ROWS=24
UI_COLS=80
UI_W=66
UI_SIMPLE=0
UI_COMPACT=0
UI_MIN_ROWS=20
UI_MIN_COLS=78
FRAME=""
KEY=""
MENU_SEL=0
MAIN_SEL=0
MENU_PICK=""
MENU_TITLE=""
MENU_VALFN=""
MENU_FOOT="foot_main"
ASK_RESULT=""
WRAP_WIDTH=0
MENU_INT=0
CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME:-/tmp}/.config}/netshell-bwtest"
CONFIG_FILE="${CONFIG_DIR}/config"
LAST_REPORT="${CONFIG_DIR}/last-report.txt"
LAST_JSON="${CONFIG_DIR}/last-report.json"
TL="+"
TR="+"
BL="+"
BR="+"
HZ="-"
VT="|"
ARROW=">"
BAR_F="#"
BAR_E="."
DOT="-"
KUD="Up/Down"
BX_ON="[x]"
BX_OFF="[ ]"
SPIN=("|" "/" "-" "\\")
LOGO=()

ui_theme() {
  local loc="${LC_ALL:-${LC_CTYPE:-${LANG:-}}}"
  if [[ ${loc} == *[Uu][Tt][Ff]-8* || ${loc} == *[Uu][Tt][Ff]8* ]]; then
    TL='╭'
    TR='╮'
    BL='╰'
    BR='╯'
    HZ='─'
    VT='│'
    ARROW='▸'
    BAR_F='█'
    BAR_E='░'
    DOT='·'
    KUD='↑↓'
    BX_ON='[✔]'
    SPIN=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
  fi
  mapfile -t LOGO <<'LOGOEOF'
 _  _     _   ___ _        _ _ 
| \| |___| |_/ __| |_  ___| | |
| .` / -_)  _\__ \ ' \/ -_) | |
|_|\_\___|\__|___/_||_\___|_|_|
LOGOEOF
}

tl() {
  case "$1" in
    l_full) printf '%s' 'Run full test' ;;
    l_quick) printf '%s' 'Run quick test' ;;
    l_tests) printf '%s' 'Choose tests' ;;
    l_target) printf '%s' 'Target, SSH and ports' ;;
    l_server) printf '%s' 'Start server mode' ;;
    l_settings) printf '%s' 'Settings' ;;
    l_deps) printf '%s' 'Check / install dependencies' ;;
    l_report) printf '%s' 'View last report' ;;
    l_about) printf '%s' 'About' ;;
    l_quit) printf '%s' 'Quit' ;;
    l_back) printf '%s' 'Back' ;;
    l_done) printf '%s' 'Done' ;;
    l_host) printf '%s' 'Target host (IP or name)' ;;
    l_ssh) printf '%s' 'SSH user@host (auto server)' ;;
    l_port) printf '%s' 'iperf3 port' ;;
    l_wsport) printf '%s' 'WebSocket port' ;;
    l_duration) printf '%s' 'Test duration (seconds)' ;;
    l_parallel) printf '%s' 'Parallel streams' ;;
    l_rates) printf '%s' 'UDP rates (Mbit/s)' ;;
    l_sizes) printf '%s' 'UDP packet sizes (bytes)' ;;
    l_json) printf '%s' 'JSON report path' ;;
    l_tcp) printf '%s' 'TCP throughput' ;;
    l_udp) printf '%s' 'UDP ladder + MTU probe' ;;
    l_ws) printf '%s' 'WebSocket vs raw TCP' ;;
    l_bloat) printf '%s' 'Bufferbloat' ;;
    h_full) printf '%s' 'Everything: TCP, UDP, WebSocket and bufferbloat (about 3-5 minutes)' ;;
    h_quick) printf '%s' 'Shorter tests and fewer UDP steps (about 90 seconds)' ;;
    h_tests) printf '%s' 'Pick which tests run: TCP, UDP, WebSocket, bufferbloat' ;;
    h_target) printf '%s' 'Host to measure, optional SSH for automatic server, ports' ;;
    h_server) printf '%s' 'Run iperf3 + wstunnel here so another machine can test to you' ;;
    h_settings) printf '%s' 'Duration, streams, UDP rates and sizes, JSON output' ;;
    h_deps) printf '%s' 'See what is installed and install what is missing' ;;
    h_report) printf '%s' 'Open the report from the last run' ;;
    h_about) printf '%s' 'Version, author and links' ;;
    h_quit) printf '%s' 'Leave the menu' ;;
    h_host) printf '%s' 'The server you want to measure against' ;;
    h_ssh) printf '%s' 'If set, the remote server is started and stopped for you' ;;
    h_json) printf '%s' 'Where to save the machine-readable report (- = none)' ;;
    ti_main) printf '%s' 'Main menu' ;;
    ti_tests) printf '%s' 'Choose tests' ;;
    ti_target) printf '%s' 'Target, SSH and ports' ;;
    ti_settings) printf '%s' 'Settings' ;;
    foot_main) printf '%s' '@UD@ move  @DOT@  Enter select  @DOT@  0-9 shortcut  @DOT@  q quit' ;;
    foot_sub) printf '%s' '@UD@ move  @DOT@  Enter edit  @DOT@  0-9 shortcut  @DOT@  q back' ;;
    foot_toggle) printf '%s' '@UD@ move  @DOT@  Enter/Space toggle  @DOT@  q done' ;;
    st_target) printf '%s' 'Target' ;;
    st_ports) printf '%s' 'Ports' ;;
    st_tests) printf '%s' 'Tests' ;;
    unset) printf '%s' 'not set' ;;
    dflt) printf '%s' 'default' ;;
    err_target) printf '%s' 'Set a target host first (Target, SSH and ports).' ;;
    err_host) printf '%s' 'That is not a valid IP address or host name.' ;;
    err_ssh) printf '%s' 'Use the form user@host, for example root@203.0.113.10.' ;;
    err_port) printf '%s' 'A port is a number from 1 to 65535.' ;;
    err_num) printf '%s' 'Enter a whole number between @1@ and @2@.' ;;
    err_rates) printf '%s' 'Use comma separated Mbit/s values, for example 10,25,50,100.' ;;
    err_sizes) printf '%s' 'Use comma separated sizes from 200 to 1472, for example 1200,1400,1472.' ;;
    err_json) printf '%s' 'That folder does not exist or is not writable.' ;;
    err_empty) printf '%s' 'This value is required.' ;;
    err_tests) printf '%s' 'Keep at least one test selected.' ;;
    p_hint) printf '%s' 'Enter = keep current  |  - = clear / default' ;;
    press_key) printf '%s' 'Press any key to continue' ;;
    run_full) printf '%s' 'Running full test' ;;
    run_quick) printf '%s' 'Running quick test' ;;
    run_cancel) printf '%s' 'q = cancel' ;;
    run_cancelled) printf '%s' 'The run was cancelled.' ;;
    run_failed) printf '%s' 'The run failed:' ;;
    res_title) printf '%s' 'Results' ;;
    no_report) printf '%s' 'There is no report yet. Run a test first.' ;;
    pager_keys) printf '%s' '@UD@ scroll  @DOT@  PgUp/PgDn  @DOT@  q back' ;;
    srv_bg) printf '%s' 'Run in the background? [y/N]' ;;
    srv_fg) printf '%s' 'Server running. Press Ctrl-C to stop it and return to the menu.' ;;
    srv_bgdone) printf '%s' 'Server is running in the background. Stop it later with: bwtest.sh stop' ;;
    srv_client) printf '%s' 'On the other machine run:' ;;
    dep_install) printf '%s' 'Install the missing packages now? [Y/n]' ;;
    dep_ws) printf '%s' 'Download wstunnel now? [y/N]' ;;
    dep_ok) printf '%s' 'Everything needed is installed.' ;;
    about_1) printf '%s' 'Measures TCP, UDP and WebSocket bandwidth and path health' ;;
    about_2) printf '%s' 'between two Linux servers and explains what is wrong.' ;;
    *) return 0 ;;
  esac
}

t() {
  local out
  out="$(tl "$1")"
  out="${out//@UD@/${KUD}}"
  out="${out//@DOT@/${DOT}}"
  printf '%s' "${out}"
}

tf() {
  local s
  s="$(t "$1")"
  s="${s//@1@/${2:-}}"
  s="${s//@2@/${3:-}}"
  printf '%s' "${s}"
}

rep() {
  local s n="$2"
  if ((n < 0)); then n=0; fi
  printf -v s '%*s' "${n}" ''
  printf '%s' "${s// /$1}"
}

fr() {
  FRAME+="$1"$'\033[K\n'
}

fr_flush() {
  printf '\033[H%s\033[J' "${FRAME}"
  FRAME=""
}

ui_size() {
  local r c
  if read -r r c < <(stty size 2>/dev/null </dev/tty); then
    if [[ ${r} =~ ^[0-9]+$ && ${c} =~ ^[0-9]+$ && ${r} -gt 0 ]]; then
      UI_ROWS="${r}"
      UI_COLS="${c}"
    fi
  fi
  UI_W=$((UI_COLS - 4))
  if ((UI_W > 68)); then UI_W=68; fi
  UI_COMPACT=0
  if ((UI_ROWS < 28)); then UI_COMPACT=1; fi
}

ui_too_small() {
  ((UI_ROWS < UI_MIN_ROWS || UI_COLS < UI_MIN_COLS))
}

ui_enter() {
  if ((UI_SIMPLE || UI_ACTIVE)); then
    return 0
  fi
  UI_ACTIVE=1
  printf '\033[?1049h\033[?25l'
}

ui_leave() {
  if ((UI_ACTIVE)); then
    UI_ACTIVE=0
    printf '\033[?25h\033[?1049l'
    stty sane 2>/dev/null </dev/tty || true
  fi
}

ui_suspend() {
  if ((UI_ACTIVE)); then
    printf '\033[?25h\033[2J\033[H'
  fi
}

ui_resume() {
  if ((UI_ACTIVE)); then
    printf '\033[?25l'
  fi
}

read_key() {
  local to="${1:-0.5}" c="" rest="" rc=0
  KEY=""
  IFS= read -rsn1 -t "${to}" c || rc=$?
  if ((rc > 128)); then
    return 1
  fi
  if ((rc != 0)); then
    KEY="EOF"
    return 0
  fi
  case "${c}" in
    "") KEY="ENTER" ;;
    " ") KEY="SPACE" ;;
    $'\177' | $'\010') KEY="BS" ;;
    $'\033')
      IFS= read -rsn2 -t 0.05 rest || true
      case "${rest}" in
        "[A" | "OA") KEY="UP" ;;
        "[B" | "OB") KEY="DOWN" ;;
        "[C" | "OC") KEY="RIGHT" ;;
        "[D" | "OD") KEY="LEFT" ;;
        "[H" | "OH") KEY="HOME" ;;
        "[F" | "OF") KEY="END" ;;
        "[5")
          IFS= read -rsn1 -t 0.05 _ || true
          KEY="PGUP"
          ;;
        "[6")
          IFS= read -rsn1 -t 0.05 _ || true
          KEY="PGDN"
          ;;
        "[1" | "[4" | "[3" | "[2")
          IFS= read -rsn1 -t 0.05 _ || true
          if [[ ${rest} == "[1" ]]; then KEY="HOME"; elif [[ ${rest} == "[4" ]]; then KEY="END"; else KEY="NONE"; fi
          ;;
        "") KEY="ESC" ;;
        *) KEY="NONE" ;;
      esac
      ;;
    *) KEY="${c}" ;;
  esac
  return 0
}

wait_key() {
  while :; do
    if read_key 1; then
      return 0
    fi
  done
}

pad_to() {
  local s="$1" n="$2" len="${#1}"
  if ((len > n)); then
    printf '%s' "${s:0:n}"
  else
    printf '%s%*s' "${s}" "$((n - len))" ''
  fi
}

ui_header() {
  local inner=$((UI_W - 2)) i left right pad
  local rights=("" "bandwidth & path-health" "v${VERSION} ${DOT} MIT" "@NetShell_IR")
  fr " ${C_CYAN}${TL}$(rep "${HZ}" "${inner}")${TR}${C_RESET}"
  if ((UI_COMPACT)); then
    left="  NetShell bwtest v${VERSION}"
    right="@NetShell_IR"
    pad=$((inner - ${#left} - ${#right} - 2))
    if ((pad < 1)); then pad=1; fi
    fr " ${C_CYAN}${VT}${C_RESET}${C_BOLD}${left}${C_RESET}$(rep ' ' "${pad}")${C_CYAN}${right}${C_RESET}  ${C_CYAN}${VT}${C_RESET}"
  else
    for i in 0 1 2 3; do
      left="$(pad_to "${LOGO[${i}]:-}" 32)"
      right="${rights[${i}]}"
      pad=$((inner - 2 - 32 - 3 - ${#right}))
      if ((pad < 0)); then pad=0; fi
      fr " ${C_CYAN}${VT}${C_RESET}  ${C_BOLD}${C_CYAN}${left}${C_RESET}   ${C_DIM}${right}${C_RESET}$(rep ' ' "${pad}")${C_CYAN}${VT}${C_RESET}"
    done
  fi
  fr " ${C_CYAN}${BL}$(rep "${HZ}" "${inner}")${BR}${C_RESET}"
}

ui_status() {
  local hv col sv timing
  if [[ -z ${TARGET} ]]; then
    hv="$(t unset)"
    col="${C_YELLOW}"
  else
    hv="${TARGET:0:30}"
    col="${C_GREEN}"
  fi
  sv="${SSH_TARGET:--}"
  fr " ${C_DIM}$(t st_target):${C_RESET} ${col}${hv}${C_RESET}   ${C_DIM}SSH:${C_RESET} ${sv:0:28}   ${C_DIM}$(t st_ports):${C_RESET} ${PORT}/${WS_PORT}"
  if [[ -z ${DURATION} && -z ${PARALLEL} ]]; then
    timing="$(t dflt)"
  else
    timing="${DURATION:-~}s x${PARALLEL:-~}"
  fi
  fr " ${C_DIM}$(t st_tests):${C_RESET} ${ONLY}   ${C_DIM}${DOT}${C_RESET} ${timing}"
}

ui_draw_menu() {
  local ids=("$@") n=$# i id lbl val num row padw valcol
  FRAME=""
  ui_header
  ui_status
  fr ""
  if [[ -n ${MENU_TITLE} ]]; then
    fr " ${C_BOLD}$(t "${MENU_TITLE}")${C_RESET}"
    fr ""
  fi
  for ((i = 0; i < n; i++)); do
    id="${ids[${i}]}"
    lbl="$(t "l_${id}")"
    if ((i == n - 1)); then num=0; else num=$((i + 1)); fi
    val=""
    if [[ -n ${MENU_VALFN} ]]; then
      val="$("${MENU_VALFN}" "${id}")"
    fi
    valcol="${C_CYAN}"
    if [[ ${val} == "${BX_ON}"* ]]; then valcol="${C_GREEN}"; fi
    padw=36
    if [[ -z ${val} ]]; then padw=$((UI_W - 2)); fi
    if ((i == MENU_SEL)); then
      row=" ${ARROW} ${num}  ${lbl}"
      row="$(pad_to "${row}" "${padw}")${val:0:$((UI_W - 38))}"
      fr " ${C_BAR}$(pad_to "${row}" "$((UI_W - 2))")${C_RESET}"
    else
      row="   ${C_DIM}${num}${C_RESET}  ${lbl}"
      row+="$(rep ' ' "$((padw - 5 - ${#lbl}))")"
      fr " ${row}${valcol}${val:0:$((UI_W - 38))}${C_RESET}"
    fi
  done
  fr ""
  fr " ${C_DIM}$(t "h_${ids[${MENU_SEL}]}")${C_RESET}"
  fr ""
  fr " ${C_DIM}$(t "${MENU_FOOT}")${C_RESET}"
  fr_flush
}

ui_menu_simple() {
  local ids=("$@") n=$# i id lbl val num choice
  MENU_PICK=""
  while :; do
    printf '\nNetShell bwtest v%s  (@NetShell_IR)\n' "${VERSION}"
    printf '%s: %s | SSH: %s | %s: %s/%s\n' "$(t st_target)" "${TARGET:-$(t unset)}" "${SSH_TARGET:--}" "$(t st_ports)" "${PORT}" "${WS_PORT}"
    if [[ -n ${MENU_TITLE} ]]; then
      printf '\n== %s ==\n' "$(t "${MENU_TITLE}")"
    fi
    for ((i = 0; i < n; i++)); do
      id="${ids[${i}]}"
      lbl="$(t "l_${id}")"
      if ((i == n - 1)); then num=0; else num=$((i + 1)); fi
      val=""
      if [[ -n ${MENU_VALFN} ]]; then
        val="$("${MENU_VALFN}" "${id}")"
      fi
      printf '  %s) %s%s\n' "${num}" "${lbl}" "${val:+   [${val}]}"
    done
    if ! read -r -p "> " choice; then
      MENU_PICK=""
      return 0
    fi
    case "${choice}" in
      q | Q | "")
        MENU_PICK=""
        return 0
        ;;
      0)
        MENU_PICK="${ids[$((n - 1))]}"
        return 0
        ;;
      [1-9])
        if ((choice <= n - 1)); then
          MENU_PICK="${ids[$((choice - 1))]}"
          return 0
        fi
        ;;
    esac
    printf '?\n'
  done
}

ui_menu() {
  local ids=("$@") n=$# redraw=1 oldr=0 oldc=0 idx
  if ((UI_SIMPLE)); then
    ui_menu_simple "$@"
    return 0
  fi
  MENU_PICK=""
  while :; do
    ui_size
    if ((UI_ROWS != oldr || UI_COLS != oldc)); then
      oldr="${UI_ROWS}"
      oldc="${UI_COLS}"
      redraw=1
    fi
    if ((redraw)); then
      if ui_too_small; then
        FRAME=""
        fr " NetShell bwtest v${VERSION}"
        fr " Terminal too small: need ${UI_MIN_COLS}x${UI_MIN_ROWS}, have ${UI_COLS}x${UI_ROWS}. q = back"
        fr_flush
      else
        ui_draw_menu "${ids[@]}"
      fi
      redraw=0
    fi
    if ! read_key 0.4; then
      continue
    fi
    case "${KEY}" in
      UP | k)
        MENU_SEL=$(((MENU_SEL + n - 1) % n))
        redraw=1
        ;;
      DOWN | j)
        MENU_SEL=$(((MENU_SEL + 1) % n))
        redraw=1
        ;;
      HOME | g)
        MENU_SEL=0
        redraw=1
        ;;
      END | G)
        MENU_SEL=$((n - 1))
        redraw=1
        ;;
      ENTER | SPACE | RIGHT | l)
        MENU_PICK="${ids[${MENU_SEL}]}"
        return 0
        ;;
      q | Q | ESC | LEFT | h | EOF)
        MENU_PICK=""
        return 0
        ;;
      0)
        MENU_SEL=$((n - 1))
        MENU_PICK="${ids[${MENU_SEL}]}"
        return 0
        ;;
      [1-9])
        idx=$((KEY - 1))
        if ((idx < n - 1)); then
          MENU_SEL="${idx}"
          MENU_PICK="${ids[${idx}]}"
          return 0
        fi
        ;;
    esac
  done
}

ui_notice() {
  local kind="$1" text="$2" col="${C_CYAN}"
  case "${kind}" in
    err) col="${C_RED}" ;;
    warn) col="${C_YELLOW}" ;;
    ok) col="${C_GREEN}" ;;
  esac
  if ((UI_SIMPLE)); then
    printf '\n%s\n' "${text}"
    read -r -p "$(t press_key) " _ || true
    return 0
  fi
  FRAME=""
  ui_header
  ui_status
  fr ""
  fr " ${col}${text}${C_RESET}"
  fr ""
  fr " ${C_DIM}$(t press_key)${C_RESET}"
  fr_flush
  wait_key
}

ui_pager() {
  local file="$1" title="$2" lines=() total top=0 h maxtop i end redraw=1 oldr=0 oldc=0
  mapfile -t lines <"${file}"
  total="${#lines[@]}"
  if ((UI_SIMPLE)); then
    cat "${file}"
    read -r -p "$(t press_key) " _ || true
    return 0
  fi
  while :; do
    ui_size
    if ((UI_ROWS != oldr || UI_COLS != oldc)); then
      oldr="${UI_ROWS}"
      oldc="${UI_COLS}"
      redraw=1
    fi
    h=$((UI_ROWS - 3))
    if ((h < 5)); then h=5; fi
    maxtop=$((total - h))
    if ((maxtop < 0)); then maxtop=0; fi
    if ((top > maxtop)); then top="${maxtop}"; fi
    if ((redraw)); then
      FRAME=""
      fr "${C_CYAN}${TL}${HZ} ${C_BOLD}${title}${C_RESET}${C_CYAN} $(rep "${HZ}" "$((UI_COLS - 8 - ${#title}))")${C_RESET}"
      end=$((top + h))
      for ((i = top; i < end; i++)); do
        if ((i < total)); then
          fr "${C_CYAN}${VT}${C_RESET} ${lines[${i}]}${C_RESET}"
        else
          fr "${C_CYAN}${VT}${C_RESET}"
        fi
      done
      if ((end > total)); then end="${total}"; fi
      fr "${C_CYAN}${BL}${HZ}${C_RESET} ${C_DIM}$((top + 1))-${end}/${total}  ${DOT}  $(t pager_keys)${C_RESET}"
      fr_flush
      redraw=0
    fi
    if ! read_key 0.4; then
      continue
    fi
    case "${KEY}" in
      UP | k)
        if ((top > 0)); then top=$((top - 1)); fi
        redraw=1
        ;;
      DOWN | j)
        top=$((top + 1))
        redraw=1
        ;;
      PGUP | b)
        top=$((top - h + 1))
        if ((top < 0)); then top=0; fi
        redraw=1
        ;;
      PGDN | SPACE | f)
        top=$((top + h - 1))
        redraw=1
        ;;
      HOME | g)
        top=0
        redraw=1
        ;;
      END | G)
        top="${maxtop}"
        redraw=1
        ;;
      q | Q | ESC | ENTER | LEFT | h | EOF) return 0 ;;
    esac
  done
}

ask_value() {
  local label="$1" cur="$2" validator="$3" required="${4:-0}" line msg
  ASK_RESULT=""
  printf '\n %s\n' "$(t p_hint)"
  while :; do
    printf '\033[?25h'
    if ! IFS= read -e -r -p " ${label} [${cur:--}] > " line; then
      line=""
    fi
    if ((UI_ACTIVE)); then printf '\033[?25l'; fi
    if [[ -z ${line} ]]; then
      return 1
    fi
    if [[ ${line} == "-" ]]; then
      if ((required)); then
        printf ' %s%s%s\n' "${C_RED}" "$(t err_empty)" "${C_RESET}"
        continue
      fi
      ASK_RESULT=""
      return 0
    fi
    if msg="$("${validator}" "${line}")"; then
      ASK_RESULT="${line}"
      return 0
    fi
    printf ' %s%s%s\n' "${C_RED}" "${msg}" "${C_RESET}"
  done
}

ipv4_ok() {
  local IFS=. o
  [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || return 1
  for o in $1; do
    ((10#${o} <= 255)) || return 1
  done
  return 0
}

host_ok() {
  local h="$1"
  [[ -n ${h} && ${#h} -le 253 ]] || return 1
  if [[ ${h} =~ ^[0-9.]+$ ]]; then
    ipv4_ok "${h}"
    return
  fi
  if [[ ${h} == *:* ]]; then
    [[ ${h} =~ ^[0-9A-Fa-f:.]+$ && ${h} == *:*:* ]]
    return
  fi
  [[ ${h} =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]]
}

v_host() {
  if host_ok "$1"; then
    return 0
  fi
  tf err_host
  return 1
}

v_ssh() {
  local u="${1%%@*}" h="${1#*@}"
  if [[ $1 == *@* && ${u} =~ ^[A-Za-z0-9._-]+$ ]] && host_ok "${h}"; then
    return 0
  fi
  tf err_ssh
  return 1
}

v_port() {
  if is_uint "$1" && ((10#$1 >= 1 && 10#$1 <= 65535)); then
    return 0
  fi
  tf err_port
  return 1
}

v_num() {
  if is_uint "$3" && ((10#$3 >= $1 && 10#$3 <= $2)); then
    return 0
  fi
  tf err_num "$1" "$2"
  return 1
}

v_duration() {
  v_num 3 3600 "$1"
}

v_parallel() {
  v_num 2 128 "$1"
}

list_in_range() {
  local list="$1" lo="$2" hi="$3" item
  local -a items=()
  is_list "${list}" || return 1
  IFS=, read -ra items <<<"${list}"
  for item in "${items[@]}"; do
    ((10#${item} >= lo && 10#${item} <= hi)) || return 1
  done
  return 0
}

v_rates() {
  if list_in_range "$1" 1 10000; then
    return 0
  fi
  tf err_rates
  return 1
}

v_sizes() {
  if list_in_range "$1" 200 1472; then
    return 0
  fi
  tf err_sizes
  return 1
}

v_json() {
  local p="${1/#\~/${HOME:-}}" d
  d="$(dirname -- "${p}")"
  if [[ -d ${d} && -w ${d} && ! -d ${p} ]]; then
    return 0
  fi
  tf err_json
  return 1
}

save_config() {
  mkdir -p "${CONFIG_DIR}" 2>/dev/null || return 0
  {
    printf 'TARGET=%s\n' "${TARGET}"
    printf 'SSH=%s\n' "${SSH_TARGET}"
    printf 'PORT=%s\n' "${PORT}"
    printf 'WS_PORT=%s\n' "${WS_PORT}"
    printf 'DURATION=%s\n' "${DURATION}"
    printf 'PARALLEL=%s\n' "${PARALLEL}"
    printf 'UDP_RATES=%s\n' "${UDP_RATES}"
    printf 'UDP_SIZES=%s\n' "${UDP_SIZES}"
    printf 'JSON=%s\n' "${JSON_OUT}"
    printf 'ONLY=%s\n' "${ONLY}"
  } >"${CONFIG_FILE}.tmp" 2>/dev/null || return 0
  chmod 600 "${CONFIG_FILE}.tmp" 2>/dev/null || true
  mv -f "${CONFIG_FILE}.tmp" "${CONFIG_FILE}" 2>/dev/null || true
}

load_config() {
  local k v t ok
  [[ -f ${CONFIG_FILE} && -r ${CONFIG_FILE} ]] || return 0
  while IFS='=' read -r k v; do
    [[ -n ${v} ]] || continue
    case "${k}" in
      TARGET) if host_ok "${v}"; then TARGET="${v}"; fi ;;
      SSH) if v_ssh "${v}" >/dev/null; then SSH_TARGET="${v}"; fi ;;
      PORT) if v_port "${v}" >/dev/null; then PORT=$((10#${v})); fi ;;
      WS_PORT) if v_port "${v}" >/dev/null; then WS_PORT=$((10#${v})); fi ;;
      DURATION) if v_duration "${v}" >/dev/null; then DURATION=$((10#${v})); fi ;;
      PARALLEL) if v_parallel "${v}" >/dev/null; then PARALLEL=$((10#${v})); fi ;;
      UDP_RATES) if v_rates "${v}" >/dev/null; then UDP_RATES="${v}"; fi ;;
      UDP_SIZES) if v_sizes "${v}" >/dev/null; then UDP_SIZES="${v}"; fi ;;
      JSON) JSON_OUT="${v}" ;;
      ONLY)
        ok=1
        IFS=, read -ra _cfg_only <<<"${v}"
        for t in "${_cfg_only[@]}"; do
          case "${t}" in
            tcp | udp | ws | bloat) ;;
            *) ok=0 ;;
          esac
        done
        if ((ok)); then ONLY="${v}"; fi
        ;;
    esac
  done <"${CONFIG_FILE}"
}

own_ip() {
  local ip=""
  if command -v hostname >/dev/null 2>&1; then
    ip="$(hostname -I 2>/dev/null | awk '{ print $1 }')"
  fi
  printf '%s' "${ip:-<this-server-ip>}"
}

estimate_steps() {
  local q="$1" n=3 nr ns
  if [[ -n ${UDP_RATES} ]]; then
    IFS=, read -ra _est <<<"${UDP_RATES}"
    nr="${#_est[@]}"
  elif ((q)); then nr=3; else nr=5; fi
  if [[ -n ${UDP_SIZES} ]]; then
    IFS=, read -ra _est <<<"${UDP_SIZES}"
    ns="${#_est[@]}"
  elif ((q)); then ns=5; else ns=7; fi
  if want tcp; then
    n=$((n + 5))
    if ((q)); then n=$((n + 1)); else n=$((n + 4)); fi
  fi
  if want udp; then n=$((n + 2 * (ns + 2) + 2 * nr)); fi
  if want ws; then n=$((n + 3)); fi
  if want bloat; then n=$((n + 2)); fi
  echo "${n}"
}

fmt_elapsed() {
  printf '%d:%02d' "$(($1 / 60))" "$(($1 % 60))"
}

ui_running() {
  local title="$1" start="$2" steps="$3" expected="$4" frame="$5" errf="$6"
  local pct filled width cur sub1 sub2 el
  pct=$((steps * 100 / expected))
  if ((pct > 99)); then pct=99; fi
  width=$((UI_W - 12))
  if ((width < 10)); then width=10; fi
  filled=$((pct * width / 100))
  el=$((SECONDS - start))
  local plain
  plain="$(sed $'s/\033\\[[0-9;]*m//g' "${errf}" 2>/dev/null || true)"
  cur="$(grep '^\[\*\]' <<<"${plain}" | tail -n 1 | cut -c5- || true)"
  sub1="$(grep -v '^\[\*\]' <<<"${plain}" | tail -n 1 | sed 's/^ *//' || true)"
  sub2="$(grep '^\[!\]' <<<"${plain}" | tail -n 1 | cut -c5- || true)"
  FRAME=""
  ui_header
  ui_status
  fr ""
  fr " ${C_CYAN}${SPIN[$((frame % ${#SPIN[@]}))]}${C_RESET} ${C_BOLD}${title}${C_RESET}   ${C_DIM}$(fmt_elapsed "${el}")${C_RESET}"
  fr ""
  fr " ${C_CYAN}$(rep "${BAR_F}" "${filled}")${C_DIM}$(rep "${BAR_E}" "$((width - filled))")${C_RESET} ${pct}%"
  fr ""
  fr " ${C_BOLD}${ARROW}${C_RESET} ${cur:0:$((UI_W - 4))}"
  fr "   ${C_DIM}${sub1:0:$((UI_W - 6))}${C_RESET}"
  if [[ -n ${sub2} ]]; then
    fr "   ${C_YELLOW}${sub2:0:$((UI_W - 6))}${C_RESET}"
  else
    fr ""
  fi
  fr ""
  fr " ${C_DIM}$(t run_cancel)${C_RESET}"
  fr_flush
}

menu_child_test() {
  UI_ACTIVE=0
  MODE=client
  TARGET="$1"
  QUICK="$2"
  JSON_OUT="$3"
  if [[ ${COLOR_MODE} != never ]]; then COLOR_MODE=always; fi
  WRAP_WIDTH=$((UI_COLS - 6))
  if ((WRAP_WIDTH > 100)); then WRAP_WIDTH=100; fi
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
  trap cleanup EXIT
  trap on_signal INT TERM HUP
  validate_args
  init_colors
  run_client
}

menu_child_server() {
  UI_ACTIVE=0
  MODE=server
  DAEMON="$1"
  if (($1 == 0)); then
    WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
    trap cleanup EXIT
    trap on_signal INT TERM HUP
  fi
  run_server
}

menu_child_install() {
  UI_ACTIVE=0
  NO_INSTALL=0
  check_deps iperf3 jq ping awk timeout
}

menu_child_wstunnel() {
  UI_ACTIVE=0
  NO_INSTALL=0
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
  trap cleanup EXIT
  ensure_wstunnel
  sub "wstunnel ready: ${WST_BIN}"
}

menu_run() {
  local mode="$1" out err pid steps expected frame=0 start title rc=0 cancelled=0 host json_file
  host="${TARGET}"
  if [[ -z ${host} && -n ${SSH_TARGET} ]]; then
    host="${SSH_TARGET#*@}"
  fi
  if [[ -z ${host} ]]; then
    ui_notice err "$(t err_target)"
    return 0
  fi
  mkdir -p "${CONFIG_DIR}" 2>/dev/null || true
  out="${WORK}/run.out"
  err="${WORK}/run.err"
  : >"${out}"
  : >"${err}"
  json_file="${JSON_OUT:-${LAST_JSON}}"
  json_file="${json_file/#\~/${HOME:-}}"
  local quick=0
  if [[ ${mode} == quick ]]; then quick=1; fi
  expected="$(estimate_steps "${quick}")"
  if ((quick)); then title="$(t run_quick)"; else title="$(t run_full)"; fi
  MENU_INT=0
  trap 'MENU_INT=1' INT
  menu_child_test "${host}" "${quick}" "${json_file}" >"${out}" 2>"${err}" </dev/null &
  pid=$!
  start="${SECONDS}"
  while kill -0 "${pid}" 2>/dev/null; do
    steps="$(sed $'s/\033\\[[0-9;]*m//g' "${err}" 2>/dev/null | grep -c '^\[\*\]' || true)"
    ui_size
    if ((UI_SIMPLE)); then
      sleep 1
    else
      ui_running "${title}" "${start}" "${steps:-0}" "${expected}" "${frame}" "${err}"
      frame=$((frame + 1))
      if read_key 0.12; then
        case "${KEY}" in
          q | Q | ESC) MENU_INT=1 ;;
        esac
      fi
    fi
    if ((MENU_INT)); then
      cancelled=1
      kill_tree "${pid}"
      break
    fi
  done
  wait "${pid}" 2>/dev/null || rc=$?
  trap on_signal INT TERM HUP
  if ((cancelled)); then
    ui_notice warn "$(t run_cancelled)"
    return 0
  fi
  if ((rc != 0)) || [[ ! -s ${out} ]]; then
    ui_notice err "$(t run_failed) $(grep -v '^\s*$' "${err}" | tail -n 1 | cut -c1-120)"
    return 0
  fi
  cp -f "${out}" "${LAST_REPORT}" 2>/dev/null || true
  if [[ -n ${JSON_OUT} ]]; then
    cp -f "${json_file}" "${LAST_JSON}" 2>/dev/null || true
  fi
  ui_pager "${out}" "$(t res_title)  ${DOT}  ${host}"
}

tests_val() {
  if [[ $1 == "done" ]]; then
    return 0
  fi
  if want "$1"; then
    printf '%s' "${BX_ON}"
  else
    printf '%s' "${BX_OFF}"
  fi
}

toggle_test() {
  local id="$1" cur=() t keep=()
  IFS=, read -ra cur <<<"${ONLY}"
  if want "${id}"; then
    for t in "${cur[@]}"; do
      if [[ ${t} != "${id}" ]]; then keep+=("${t}"); fi
    done
    if ((${#keep[@]} == 0)); then
      ui_notice warn "$(t err_tests)"
      return 0
    fi
  else
    keep=("${cur[@]}" "${id}")
  fi
  local ordered=() o
  for o in tcp udp ws bloat; do
    for t in "${keep[@]}"; do
      if [[ ${t} == "${o}" ]]; then ordered+=("${o}"); fi
    done
  done
  ONLY="$(IFS=,; echo "${ordered[*]}")"
  save_config
}

menu_tests() {
  MENU_SEL=0
  while :; do
    MENU_TITLE="ti_tests"
    MENU_VALFN="tests_val"
    MENU_FOOT="foot_toggle"
    ui_menu tcp udp ws bloat "done"
    case "${MENU_PICK}" in
      tcp | udp | ws | bloat) toggle_test "${MENU_PICK}" ;;
      *) break ;;
    esac
  done
}

target_val() {
  case "$1" in
    host) printf '%s' "${TARGET:-$(t unset)}" ;;
    ssh) printf '%s' "${SSH_TARGET:--}" ;;
    port) printf '%s' "${PORT}" ;;
    wsport) printf '%s' "${WS_PORT}" ;;
  esac
}

edit_field() {
  local id="$1" label cur validator required=0
  label="$(t "l_${id}")"
  case "${id}" in
    host)
      cur="${TARGET}"
      validator=v_host
      required=1
      ;;
    ssh)
      cur="${SSH_TARGET}"
      validator=v_ssh
      ;;
    port)
      cur="${PORT}"
      validator=v_port
      required=1
      ;;
    wsport)
      cur="${WS_PORT}"
      validator=v_port
      required=1
      ;;
    duration)
      cur="${DURATION}"
      validator=v_duration
      ;;
    parallel)
      cur="${PARALLEL}"
      validator=v_parallel
      ;;
    rates)
      cur="${UDP_RATES}"
      validator=v_rates
      ;;
    sizes)
      cur="${UDP_SIZES}"
      validator=v_sizes
      ;;
    json)
      cur="${JSON_OUT}"
      validator=v_json
      ;;
    *) return 0 ;;
  esac
  if ! ask_value "${label}" "${cur}" "${validator}" "${required}"; then
    return 0
  fi
  case "${id}" in
    host) TARGET="${ASK_RESULT}" ;;
    ssh) SSH_TARGET="${ASK_RESULT}" ;;
    port) PORT=$((10#${ASK_RESULT})) ;;
    wsport) WS_PORT=$((10#${ASK_RESULT})) ;;
    duration) DURATION="${ASK_RESULT:+$((10#${ASK_RESULT}))}" ;;
    parallel) PARALLEL="${ASK_RESULT:+$((10#${ASK_RESULT}))}" ;;
    rates) UDP_RATES="${ASK_RESULT}" ;;
    sizes) UDP_SIZES="${ASK_RESULT}" ;;
    json) JSON_OUT="${ASK_RESULT/#\~/${HOME:-}}" ;;
  esac
  save_config
}

menu_target() {
  MENU_SEL=0
  while :; do
    MENU_TITLE="ti_target"
    MENU_VALFN="target_val"
    MENU_FOOT="foot_sub"
    ui_menu host ssh port wsport back
    case "${MENU_PICK}" in
      host | ssh | port | wsport) edit_field "${MENU_PICK}" ;;
      *) break ;;
    esac
  done
}

settings_val() {
  case "$1" in
    duration) printf '%s' "${DURATION:-$(t dflt)}" ;;
    parallel) printf '%s' "${PARALLEL:-$(t dflt)}" ;;
    rates) printf '%s' "${UDP_RATES:-$(t dflt)}" ;;
    sizes) printf '%s' "${UDP_SIZES:-$(t dflt)}" ;;
    json) printf '%s' "${JSON_OUT:--}" ;;
  esac
}

menu_settings() {
  MENU_SEL=0
  while :; do
    MENU_TITLE="ti_settings"
    MENU_VALFN="settings_val"
    MENU_FOOT="foot_sub"
    ui_menu duration parallel rates sizes json back
    case "${MENU_PICK}" in
      duration | parallel | rates | sizes | json) edit_field "${MENU_PICK}" ;;
      *) break ;;
    esac
  done
}

menu_server() {
  local ans="" bg=0 ip out
  ip="$(own_ip)"
  ui_suspend
  printf '\n %s%s%s\n\n' "${C_BOLD}" "$(t l_server)" "${C_RESET}"
  printf '  iperf3   TCP+UDP %s\n  wstunnel TCP %s\n\n' "${PORT}" "${WS_PORT}"
  printf '  %s\n    %sbwtest.sh client %s%s\n\n' "$(t srv_client)" "${C_GREEN}" "${ip}" "${C_RESET}"
  printf '  %s ' "$(t srv_bg)"
  read -r ans || true
  if [[ ${ans} =~ ^[Yy] ]]; then bg=1; fi
  if ((bg)); then
    out="$(menu_child_server 1 2>&1 || true)"
    printf '\n%s\n' "$(grep -v '^BWTEST_READY' <<<"${out}")"
    printf ' %s%s%s\n' "${C_GREEN}" "$(t srv_bgdone)" "${C_RESET}"
  else
    printf '\n  %s\n\n' "$(t srv_fg)"
    trap '' INT
    menu_child_server 0 &
    wait $! || true
    trap on_signal INT TERM HUP
  fi
  printf '\n %s%s%s\n' "${C_DIM}" "$(t press_key)" "${C_RESET}"
  wait_key
  ui_resume
}

dep_line() {
  local name="$1" path="$2"
  if [[ -n ${path} ]]; then
    printf '  %s%s%s %-10s %s%s%s\n' "${C_GREEN}" "OK" "${C_RESET}" "${name}" "${C_DIM}" "${path}" "${C_RESET}"
  else
    printf '  %s%s%s %-10s %smissing%s\n' "${C_RED}" "--" "${C_RESET}" "${name}" "${C_YELLOW}" "${C_RESET}"
  fi
}

menu_deps() {
  local cmd cpath lack=0 ans="" wst=""
  ui_suspend
  printf '\n %s%s%s\n\n' "${C_BOLD}" "$(t l_deps)" "${C_RESET}"
  for cmd in iperf3 jq ping awk timeout curl ssh; do
    cpath="$(command -v "${cmd}" 2>/dev/null || true)"
    dep_line "${cmd}" "${cpath}"
    if [[ -z ${cpath} && ${cmd} != curl && ${cmd} != ssh ]]; then lack=1; fi
  done
  if command -v wstunnel >/dev/null 2>&1; then
    wst="$(command -v wstunnel)"
  elif [[ -x ${CACHE_DIR}/wstunnel ]]; then
    wst="${CACHE_DIR}/wstunnel"
  fi
  dep_line wstunnel "${wst}"
  printf '\n'
  if ((lack)); then
    printf '  %s ' "$(t dep_install)"
    read -r ans || true
    if [[ -z ${ans} || ${ans} =~ ^[Yy] ]]; then
      menu_child_install &
      wait $! || true
    fi
  else
    printf '  %s%s%s\n' "${C_GREEN}" "$(t dep_ok)" "${C_RESET}"
  fi
  if [[ -z ${wst} ]]; then
    printf '\n  %s ' "$(t dep_ws)"
    ans=""
    read -r ans || true
    if [[ ${ans} =~ ^[Yy] ]]; then
      menu_child_wstunnel &
      wait $! || true
    fi
  fi
  printf '\n %s%s%s\n' "${C_DIM}" "$(t press_key)" "${C_RESET}"
  wait_key
  ui_resume
}

menu_report() {
  if [[ -s ${LAST_REPORT} ]]; then
    ui_pager "${LAST_REPORT}" "$(t res_title)"
  else
    ui_notice warn "$(t no_report)"
  fi
}

menu_about() {
  if ((UI_SIMPLE)); then
    printf '\nnetshell-bwtest v%s\n%s\n%s\nTelegram: https://t.me/NetShell_IR\nGitHub:   https://github.com/NetShell-IR/netshell-bwtest\nMIT License\n' "${VERSION}" "$(t about_1)" "$(t about_2)"
    read -r -p "$(t press_key) " _ || true
    return 0
  fi
  FRAME=""
  ui_header
  fr ""
  fr " ${C_BOLD}netshell-bwtest ${C_CYAN}v${VERSION}${C_RESET}"
  fr ""
  fr " $(t about_1)"
  fr " $(t about_2)"
  fr ""
  fr " ${C_DIM}Telegram${C_RESET}  https://t.me/NetShell_IR"
  fr " ${C_DIM}GitHub  ${C_RESET}  https://github.com/NetShell-IR/netshell-bwtest"
  fr " ${C_DIM}License ${C_RESET}  MIT"
  fr ""
  fr " ${C_DIM}$(t press_key)${C_RESET}"
  fr_flush
  wait_key
}

run_menu() {
  ui_theme
  ui_size
  if [[ -z ${TERM:-} || ${TERM} == dumb ]] || ui_too_small; then
    UI_SIMPLE=1
  fi
  ui_enter
  MAIN_SEL=0
  while :; do
    MENU_SEL="${MAIN_SEL}"
    MENU_TITLE="ti_main"
    MENU_VALFN=""
    MENU_FOOT="foot_main"
    ui_menu full quick tests target server settings deps report about quit
    MAIN_SEL="${MENU_SEL}"
    case "${MENU_PICK}" in
      full) menu_run full ;;
      quick) menu_run quick ;;
      tests) menu_tests ;;
      target) menu_target ;;
      server) menu_server ;;
      settings) menu_settings ;;
      deps) menu_deps ;;
      report) menu_report ;;
      about) menu_about ;;
      *) break ;;
    esac
  done
  ui_leave
}
main() {
  if (($# == 0)) || [[ ${1:-} == menu || ${1:-} == -* ]]; then
    load_config
  fi
  parse_args "$@"
  validate_args
  init_colors
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/bwtest.XXXXXX")"
  trap cleanup EXIT
  trap on_signal INT TERM HUP
  case "${MODE}" in
    server) run_server ;;
    stop) run_stop ;;
    client) run_client ;;
    menu)
      if [[ ! -t 0 || ! -t 1 ]]; then
        die "the menu needs an interactive terminal"
      fi
      run_menu
      ;;
  esac
}

main "$@"
