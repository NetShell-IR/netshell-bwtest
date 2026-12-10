#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMPAIR_BIN="${IMPAIR_BIN:-/tmp/netshell-impair}"
STATE_DIR="${STATE_DIR:-/tmp/netshell-lab}"
NS_C="bwt-c"
NS_S="bwt-s"
NS_M="bwt-m"

SUDO=""
[[ ${EUID} -eq 0 ]] || SUDO="sudo"

build() {
  if [[ ! -x ${IMPAIR_BIN} || ${HERE}/impair.c -nt ${IMPAIR_BIN} ]]; then
    gcc -O2 -o "${IMPAIR_BIN}" "${HERE}/impair.c"
  fi
}

down() {
  if [[ -f ${STATE_DIR}/impair.pid ]]; then
    ${SUDO} kill "$(cat "${STATE_DIR}/impair.pid")" 2>/dev/null || true
    rm -f "${STATE_DIR}/impair.pid"
  fi
  local ns
  for ns in "${NS_C}" "${NS_S}" "${NS_M}"; do
    ${SUDO} ip netns del "${ns}" 2>/dev/null || true
  done
}

up() {
  build
  down
  mkdir -p "${STATE_DIR}"
  local ns
  for ns in "${NS_C}" "${NS_S}" "${NS_M}"; do
    ${SUDO} ip netns add "${ns}"
  done
  ${SUDO} ip link add c0 netns "${NS_C}" type veth peer name m0 netns "${NS_M}"
  ${SUDO} ip link add s0 netns "${NS_S}" type veth peer name m1 netns "${NS_M}"
  ${SUDO} ip -n "${NS_C}" addr add 10.77.0.1/24 dev c0
  ${SUDO} ip -n "${NS_S}" addr add 10.77.0.2/24 dev s0
  local pair dev
  for pair in "${NS_C}:c0" "${NS_S}:s0" "${NS_M}:m0" "${NS_M}:m1"; do
    ns="${pair%%:*}"
    dev="${pair##*:}"
    ${SUDO} ip -n "${ns}" link set "${dev}" up
    ${SUDO} ip netns exec "${ns}" ethtool -K "${dev}" tso off gso off gro off tx off rx off >/dev/null 2>&1 || true
  done
  ${SUDO} ip -n "${NS_C}" link set lo up
  ${SUDO} ip -n "${NS_S}" link set lo up
  ${SUDO} ip -n "${NS_M}" link set m0 promisc on
  ${SUDO} ip -n "${NS_M}" link set m1 promisc on
  ${SUDO} ip netns exec "${NS_M}" "${IMPAIR_BIN}" m0 m1 "$@" 2>"${STATE_DIR}/impair.log" &
  echo $! >"${STATE_DIR}/impair.pid"
  sleep 0.5
  ${SUDO} ip netns exec "${NS_C}" ping -c 2 -W 2 -q 10.77.0.2 >/dev/null
}

stats() {
  if [[ -f ${STATE_DIR}/impair.pid ]]; then
    ${SUDO} kill -TERM "$(cat "${STATE_DIR}/impair.pid")" 2>/dev/null || true
    sleep 0.3
  fi
  cat "${STATE_DIR}/impair.log" 2>/dev/null || true
}

as() {
  local side="$1"
  shift
  local ns="${NS_C}"
  [[ ${side} == s ]] && ns="${NS_S}"
  ${SUDO} ip netns exec "${ns}" env "PATH=${PATH}" "$@"
}

case "${1:-}" in
  up)
    shift
    up "$@"
    ;;
  down) down ;;
  stats) stats ;;
  as)
    shift
    as "$@"
    ;;
  *)
    echo "usage: lab.sh up [impair opts] | down | stats | as c|s CMD..." >&2
    exit 2
    ;;
esac
