#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(dirname "${HERE}")"
LAB="${HERE}/lab.sh"
OUT="${OUT:-${ROOT}/tests/results}"
WST="${WSTUNNEL_BIN:-}"
CLIENT_OPTS=(--quick)
SERVER_IP="10.77.0.2"

declare -A SCENARIOS=(
  [clean]="--delay 0.5 --rate 2000 --queue 1024"
  [wan]="--delay 30 --a2b-rate 20 --b2a-rate 80 --queue 128"
  [mtu_udp]="--delay 5 --rate 200 --drop-udp-over 1400"
  [mtu_all]="--delay 5 --rate 200 --drop-over 1400"
  [loss]="--delay 15 --rate 200 --loss 2"
  [per_flow]="--delay 20 --rate 300 --flow-police 15"
  [bloat]="--delay 5 --rate 40 --queue 1500"
)

ORDER=(clean wan mtu_udp mtu_all loss per_flow bloat)

run_one() {
  local name="$1"
  shift
  mkdir -p "${OUT}"
  echo "=== scenario: ${name} (${SCENARIOS[${name}]})"
  read -ra opts <<<"${SCENARIOS[${name}]}"
  "${LAB}" up "${opts[@]}"
  local wst_args=()
  if [[ -n ${WST} ]]; then
    wst_args=(--wstunnel-binary "${WST}")
  fi
  "${LAB}" as s bash "${ROOT}/bwtest.sh" server --daemon "${wst_args[@]}" >/dev/null
  "${LAB}" as c bash "${ROOT}/bwtest.sh" client "${SERVER_IP}" "${CLIENT_OPTS[@]}" "${wst_args[@]}" --no-color \
    --json "${OUT}/${name}.json" "$@" >"${OUT}/${name}.txt" 2>"${OUT}/${name}.log" || true
  "${LAB}" as s bash "${ROOT}/bwtest.sh" stop >/dev/null 2>&1 || true
  "${LAB}" stats >"${OUT}/${name}.emulator" 2>&1 || true
  "${LAB}" down
  sed -n '/^netshell-bwtest/,$p' "${OUT}/${name}.txt"
}

main() {
  local sel=("$@")
  if ((${#sel[@]} == 0)); then
    sel=("${ORDER[@]}")
  fi
  local n
  for n in "${sel[@]}"; do
    run_one "${n}"
  done
}

main "$@"
