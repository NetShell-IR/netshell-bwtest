#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "${HERE}")"
LAB="${HERE}/lab.sh"
OUT="${OUT:-${HERE}/results}"
WST="${WSTUNNEL_BIN:-}"
read -ra PROFILE_ARGS <<<"${CLIENT_ARGS:-}"
export PATH="${PATH}:/usr/sbin:/sbin"

declare -A SCENARIOS=(
  [clean]="--delay 0.5 --rate 1000 --queue 1024"
  [wan]="--delay 30 --a2b-rate 20 --b2a-rate 80 --queue 128"
  [mtu]="--delay 5 --rate 200 --drop-over 1400"
  [loss]="--delay 15 --rate 200 --loss 2"
  [per_flow]="--delay 20 --rate 300 --flow-police 15"
  [bloat]="--delay 5 --rate 40 --queue 1500"
  [port]="--delay 10 --rate 200 --port-police 40000:10"
  [firewall]="--delay 2 --rate 500 --queue 512"
  [udp_throttle]="--delay 20 --rate 1000 --queue 1024 --udp-police 60"
  [hostcpu]="--delay 1 --rate 1000 --queue 1024"
)

ORDER=(clean wan mtu loss per_flow bloat port firewall udp_throttle hostcpu)

firewall_on() {
  "${LAB}" as s iptables -P INPUT DROP
  "${LAB}" as s iptables -A INPUT -i lo -j ACCEPT
  "${LAB}" as s iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
  "${LAB}" as s iptables -A INPUT -p icmp -j ACCEPT
}

run_one() {
  local name="$1" sargs=() cargs=() code="" spid t0 t1 p
  mkdir -p "${OUT}"
  echo "=== ${name} (${SCENARIOS[${name}]})"
  read -ra opts <<<"${SCENARIOS[${name}]}"
  "${LAB}" up "${opts[@]}"
  if [[ -n ${WST} ]]; then
    sargs+=(--wstunnel-binary "${WST}")
    cargs+=(--wstunnel-binary "${WST}")
  fi
  if [[ ${name} == port ]]; then
    sargs+=(--high-port 40000)
  fi
  if [[ ${name} == firewall ]]; then
    firewall_on
    "${LAB}" as s iptables -S INPUT >"${OUT}/${name}.fw-before"
  fi
  if [[ ${name} == hostcpu ]]; then
    for _ in 1 2; do
      "${LAB}" as s taskset -c 0 bash -c ': bwburn; while :; do :; done' >/dev/null 2>&1 &
    done
  fi
  "${LAB}" as s env HOME=/tmp/bwt-srv bash "${ROOT}/bwtest.sh" server --timeout 10 "${sargs[@]}" >"${OUT}/${name}.server" 2>&1 &
  for _ in $(seq 1 60); do
    code="$(grep -o 'nsbw://[A-Za-z0-9_-]*' "${OUT}/${name}.server" | head -n 1 || true)"
    [[ -n ${code} ]] && break
    sleep 0.5
  done
  [[ -n ${code} ]] || {
    echo "server did not print a code"
    cat "${OUT}/${name}.server"
    "${LAB}" down
    return 1
  }
  if [[ ${name} == firewall ]]; then
    "${LAB}" as s iptables -S INPUT >"${OUT}/${name}.fw-during"
  fi
  if [[ ${name} == hostcpu ]]; then
    for p in $(pgrep -f '^iperf3 -s'); do
      sudo taskset -cp 0 "${p}" >/dev/null 2>&1 || true
      sudo renice -n 14 -p "${p}" >/dev/null 2>&1 || true
    done
  fi
  t0="$(date +%s)"
  script -q -e -T "${OUT}/${name}.timing" -c "${LAB} as c env HOME=/tmp/bwt-cli COLUMNS=110 TERM=xterm-256color LANG=C.UTF-8 bash ${ROOT}/bwtest.sh client ${code} ${cargs[*]} ${PROFILE_ARGS[*]} --report-dir ${OUT}/reports-${name}" "${OUT}/${name}.typescript" >/dev/null 2>&1 || true
  t1="$(date +%s)"
  echo "client wall time: $((t1 - t0)) s" >"${OUT}/${name}.time"
  spid="$(pgrep -f "^bash ${ROOT}/bwtest.sh server" | head -n 1 || true)"
  if [[ -n ${spid} ]]; then
    sudo kill -TERM "${spid}" 2>/dev/null || true
  fi
  for _ in $(seq 1 30); do
    pgrep -f "^bash ${ROOT}/bwtest.sh server" >/dev/null || break
    sleep 0.3
  done
  if [[ ${name} == hostcpu ]]; then
    sudo pkill -f 'bwburn' 2>/dev/null || true
  fi
  {
    echo "server processes left: $(pgrep -fc "^bash ${ROOT}/bwtest.sh server" || true)"
    echo "iperf3 servers left: $(pgrep -fc '^iperf3 -s' || true)"
    echo "wstunnel servers left: $(pgrep -fc '^[^ ]*wstunnel server' || true)"
  } >"${OUT}/${name}.cleanup"
  if [[ ${name} == firewall ]]; then
    "${LAB}" as s iptables -S INPUT >"${OUT}/${name}.fw-after"
  fi
  "${LAB}" down
  cat "$(find "${OUT}/reports-${name}" -name '*.txt' | sort | tail -n 1)"
  cat "${OUT}/${name}.time" "${OUT}/${name}.cleanup"
}

main() {
  local sel=("$@") n
  if ((${#sel[@]} == 0)); then
    sel=("${ORDER[@]}")
  fi
  for n in "${sel[@]}"; do
    run_one "${n}"
  done
}

main "$@"
