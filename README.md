# netshell-bwtest

Fast bandwidth and path-health test between two Linux servers over **plain IP**: TCP, UDP and WebSocket. You get the numbers, the reason behind them, A-F grades, and the transport that will work best on that path.

- **Two commands, no SSH.** Run `server` on the foreign server; it opens its ports and prints a one-line connect code. Paste the code into `client` on the other side.
- **Live output.** Each step shows a header, a per-second line (current Mbit/s, sparkline, elapsed seconds, retransmits or loss) and the overall progress and ETA. It never sits silent.
- **About 60 s by default.** `--quick` takes about 40 s and `--deep` about 3 min.
- **Honest UDP numbers.** The UDP ceiling is refined, and the report says "test host limit" instead of "throttled" when the test machines run out first. Values of 1000 Mbit/s and more are shown as Gbit/s.
- **Explains the result.** Verdicts cover per-flow shaping, asymmetric paths, MTU black holes, packet loss, throttled UDP, **port-based shaping**, WebSocket shaping and bufferbloat.
- **Grades.** Gaming, Streaming and VPN-tunnel grades, plus the tunnel MTU and the MSS clamp command.
- **Reports saved automatically.** Every run is written to `./bwtest-reports/<timestamp>.txt` and `.json`. `--compare` shows the change since the previous run.

Supported systems: Ubuntu, Debian, AlmaLinux and RHEL. `iperf3` and `jq` are installed automatically (apt/dnf). `wstunnel` is downloaded from its GitHub releases, with a timeout and a visible progress bar. If it is not available, only the WebSocket step is skipped.

## Quick start

On the **foreign server**:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh) server
```

It prints the connect code:

```
 netshell-bwtest 2.0.4 · server · @NetShell_IR
 ────────────────────────────────────────────────────────────
  IP         10.77.0.2
  Ports      5201 main · 443 common · 42162 high  (tcp+udp)
  WebSocket  8080 (tcp, token protected)
  Firewall   no active firewall found
  Auto-stop  after 10 min without a test
 ────────────────────────────────────────────────────────────

  Connect code
  nsbw://MiwxMC43Ny4wLjIsNTIwMSw0NDMsNDIxNjIsODA4MCxydWtlcG52NjFxbGM

  On the other server run:
  bash bwtest.sh client nsbw://MiwxMC43Ny4wLjIsNTIwMSw0NDMsNDIxNjIsODA4MCxydWtlcG52NjFxbGM

 ────────────────────────────────────────────────────────────
 ⠋ 0:00 · 0 tests · waiting for a client · stop in 10:00
```

On the **other server** (for example in Iran), paste the code:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh) client nsbw://...
```

You can also run it with no arguments for a small menu (Server / Client / Settings / Install / Quit), or use `client <ip>` with the default ports.

## What you see while it runs

```
 netshell-bwtest 2.0.4 · client → 10.77.0.2 · normal profile · @NetShell_IR

 ✓ Latency       40.4 ms · jitter 0.2 ms · loss 0.0%
 ⚠ TCP download  1 stream 354 Mbit/s · 4 streams 728 Mbit/s · ping +1.3 ms under load
 ⚠ TCP upload    1 stream 296 Mbit/s · 4 streams 702 Mbit/s · ping +0.0 ms under load
 [4/7] UDP ladder ▸ UDP download 54.0 Mbit/s
   ⠏ █ 54.0 Mbit/s
```

## Sample report

This report is from a real run in the test lab: a 40 ms RTT, 1 Gbit/s path where UDP is policed to 60 Mbit/s. The ladder first tries a rate near the TCP speed, sees heavy loss, then narrows down to the real ceiling and repeats the lossy step before it calls it throttling.

```
 [OK  ] Latency       40.4 ms · jitter 0.2 ms · loss 0.0%
 [WARN] TCP download  1 stream 354 Mbit/s · 4 streams 728 Mbit/s · ping +1.3 ms under load
 [WARN] TCP upload    1 stream 296 Mbit/s · 4 streams 702 Mbit/s · ping +0.0 ms under load
 [WARN] UDP ladder    clean up to: down 54.0 Mbit/s (throttled) · up 53.0 Mbit/s (throttled) · loss at 10M 0.0% / 0.0%
 [OK  ] Path MTU      1500 both ways (no black hole)
 [OK  ] Port shaping  none · TCP 443: 308 Mbit/s vs 42560: 295 Mbit/s · UDP loss 0.0% vs 0.0%
 [OK  ] WebSocket     326 Mbit/s vs 354 Mbit/s raw TCP (download) · tunnel CPU 7%

 Report ─────────────────────────────────────────────────────────
 Server       10.77.0.2 · normal profile · 62 s · 2026-12-10 21:01 +0330
 Latency      40.4 ms · jitter 0.2 ms · loss 0.0%
 TCP          down 728 Mbit/s · up 702 Mbit/s  (1 stream 354 Mbit/s / 296 Mbit/s)
 UDP clean    down 54.0 Mbit/s (throttled) · up 53.0 Mbit/s (throttled)  (loss < 2%)
              down: at 655 Mbit/s only 58.4 Mbit/s arrive (91% loss)
              up: at 631 Mbit/s only 57.1 Mbit/s arrive (91% loss)
 Path MTU     down 1500 · up 1500
 Ports        TCP 443: 308 Mbit/s · 42560: 295 Mbit/s · UDP loss 0.0% / 0.0%
 WebSocket    326 Mbit/s vs 354 Mbit/s raw · CPU 7%
 Bufferbloat  down +1.3 ms · up +0.0 ms under load
              down: ping 40.4 -> 41.7 ms (25 replies, icmp)
              up: ping 40.4 -> 40.4 ms (25 replies, icmp)

 Grades       Gaming A   Streaming A   VPN tunnel B

 MTU          path 1500 · WireGuard tunnel MTU 1420
 MSS clamp    direct path: 1460 (path MTU - 40)
              inside WireGuard: 1380 (tunnel MTU - 40)
              iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN \
                -j TCPMSS --set-mss <value>

 Verdicts
  ⚠ Per-flow shaping on download: one TCP flow gets 354 Mbit/s but 4 flows get 728 Mbit/s
    (x2.06). Use several parallel connections or a UDP transport.
  ⚠ Per-flow shaping on upload: one TCP flow gets 296 Mbit/s but 4 flows get 702 Mbit/s
    (x2.37). Use several parallel connections or a UDP transport.
  ⚠ UDP is throttled on download: clean only up to 54.0 Mbit/s, but at 655 Mbit/s only 58.4
    Mbit/s arrive (91% loss, confirmed by a repeat) while TCP reaches 728 Mbit/s. Prefer TCP
    or WebSocket transports.
  ⚠ UDP is throttled on upload: clean only up to 53.0 Mbit/s, but at 631 Mbit/s only 57.1
    Mbit/s arrive (91% loss, confirmed by a repeat) while TCP reaches 702 Mbit/s. Prefer TCP
    or WebSocket transports.
```

@@
- Adaptive UDP ladder with refinement, actual received rate at the lossy step, sender-shortfall and host-capacity checks, and a repeat before any "throttled" verdict.
- Bufferbloat shows the measured ping before and after load and the reply count. It falls back to TCP-connect timing if ICMP is rate limited, and prints n/a when there is no data.
- Proper word wrap for verdicts (visible width, hanging indent).
- Server and client live lines never wrap: compact server line, cursor hidden and autowrap off while live, width refreshed on terminal resize.
- Clear MSS clamp values for direct and WireGuard-tunnel traffic.
- Rates of 1000 Mbit/s and more are shown in Gbit/s. Streaming grade no longer punishes a fast link for normal second-to-second variation.

## What changed in 2.0.4

- The "likely iperf3/host UDP limit" label is used only when the UDP ceiling is high (300 Mbit/s or more, or at least 25% of the local loopback UDP capacity) or the sender could not reach its target. At low ceilings, a UDP ceiling far below TCP with mild loss (<25%) is re-probed once. If it is lossy again it is a plain ⚠ "UDP limit" ("could be UDP policing or congestion, re-test to confirm"), which costs at most one VPN grade step and only if the ceiling is under 100 Mbit/s. If the re-probe is clean, the refinement continues.
- "WebSocket is faster than raw TCP, plain TCP looks shaped" is now a warning only when one raw TCP flow is genuinely slow (under 200 Mbit/s and below the TCP window / RTT expectation), WebSocket is more than 2x faster, and no other raw TCP measurement (multi-flow or the port test) reaches 80% of the WebSocket speed. Otherwise it is an info line.
- The client menu prompt shows only the last server IP, e.g. `Code or IP [last: 46.224.48.89]`. Pressing Enter reuses the last connect code if that server still answers, otherwise it uses the IP with the default ports.

## What changed in 2.0.3

- Bufferbloat uses a fresh idle ping burst (6 pings) taken right before each load phase. The baseline is the 10th percentile of that burst (or of the initial latency, whichever is lower), and the under-load value is the median. The Latency line shows the median and the minimum.
- When one TCP flow looks slow enough to suggest per-flow shaping, the single-flow test is repeated once (5 s) and the better result is used. It is flagged only if it is still slow, and the verdict says "(confirmed by a repeat)".

## What changed in 2.0.2

- The "Best transport" lines are gone from the report.
- Per-flow shaping is flagged only when one flow is genuinely slow: under 200 Mbit/s, or below what a 4 MB TCP window allows at the measured RTT, and the multi-flow result is more than 2x higher. Otherwise it is an info line ("TCP window / RTT behaviour").
- Port shaping needs a big gap: the slower port must be under half the faster one, and under 200 Mbit/s or under 30% of the faster one. The per-port UDP probe runs at half the clean UDP ceiling (5-100 Mbit/s) and only flags one clean port (<2% loss) against one clearly lossy one (>10%).
- An MTU black hole that does not stall TCP is a warning with the fix, and no longer lowers the VPN grade. It costs at most one grade step only if TCP itself fails.
- At TCP speeds of 1 Gbit/s and more, a much lower UDP ceiling with under 30% loss is labelled "likely iperf3/host UDP limit".
- wstunnel: if GitHub fails, the client tries GitHub mirrors, then downloads the binary from the bwtest server. The server runs a short-lived file server on a separate random port, only under the session token path, and only for the matching CPU architecture. The download is checked for ELF header, size and that it runs.
- Shorter live step summaries ("1 flow ... · 4 flows ... · ping +x ms") so they fit about 70 columns.

## Tests

| Step | What it does |
|---|---|
| Latency | 10 pings; if ICMP is blocked, it times TCP connects instead |
| TCP download / upload | 1 stream and N streams (default 4), with pings during the load to measure bufferbloat |
| UDP ladder | Adaptive. A 10 Mbit/s baseline, then a rate near the TCP speed (capped, with -l 1360 and -P 2-4 at high rates). If that is lossy it narrows the bracket in a few short probes, using the rate that actually arrives as a hint, until the clean ceiling is within about 15-20%. "Throttled" is claimed only when loss is heavy far below TCP speed, confirmed by a repeat, and the test host itself is not the limit |
| Path MTU | Exact to the byte: 1472 B payload first, then a binary search, in each direction |
| Port shaping | The same short TCP and UDP test on a common port (443) and on a random high port. A difference is confirmed by a second run |
| WebSocket | TCP through a wstunnel WebSocket tunnel compared with raw TCP, plus the tunnel's CPU use |
| BBR vs CUBIC | Only with `--deep` |

## Grades

Grades go from A (great) to F (unusable).

- **Gaming** is based on latency, jitter, packet loss and bufferbloat.
- **Streaming** is based on download throughput and its stability (how much the per-second rate varies).
- **VPN tunnel** is based on path MTU, port and per-flow shaping, throttled UDP, the slower direction's throughput, and loss.

The report also prints the WireGuard tunnel MTU and two labelled MSS clamp values: one for the direct path (path MTU - 40) and one for traffic inside a WireGuard tunnel (tunnel MTU - 40), with the `iptables` line to use them.

## Server

```bash
bwtest.sh server [--port 5201] [--ws-port 8080] [--common-port 443] [--high-port N] [--timeout 30] [--ip ADDR]
```

- It starts three iperf3 listeners (main, common, high) and a wstunnel server.
  - The common port is 443 if it is free, otherwise 8443, 2053 and so on.
  - The high port is random.
- If ufw, firewalld or a restrictive iptables INPUT chain is active, it adds temporary allow rules for exactly those ports and removes exactly those rules on exit. Use `--no-firewall` to leave the firewall alone.
- It shows a live status line: uptime, tests served, the connected client and the current test.
- It stops after `--timeout` minutes without a test (default 30). Ctrl-C stops it and cleans up.
- If `qrencode` is installed, the connect code is also shown as a QR code.

**Protection.** The listeners only exist while the server runs, they use a random high port, and they shut down automatically when idle.

- The WebSocket endpoint only accepts the secret path token from the connect code, and it can only forward to the local iperf3 port, so it is not an open proxy.
- iperf3 itself has no lightweight token auth (its RSA auth needs a key file on both sides), so iperf3 ports are protected by being temporary.

The connect code is `nsbw://` followed by base64url of `2,ip,main,common,high,ws,token`. `bwtest.sh decode <code>` shows what is inside.

## Client

```bash
bwtest.sh client <code|ip> [--quick|--deep] [--parallel N] [--skip udp,mtu,port,ws] [--compare [FILE]] [--report-dir DIR]
```

With a plain IP, the client uses ports 5201 and 8080 (or `--port` / `--ws-port`). It compares 443 with the main port, and skips the WebSocket step, which needs the token.

## Menu

```
 netshell-bwtest 2.0.4 · @NetShell_IR

   1  Server       run this on the foreign server
 ▸ 2  Client       test against a server (code or IP)
   3  Settings
   4  Install      iperf3, jq, wstunnel
   0  Quit

 ↑↓ select · Enter open · 1-4 shortcut · q quit
```

Use the arrow keys or j/k, Enter, or the number shortcuts. q goes back. Settings has only the profile (quick, normal, deep), parallel streams, the ports and the auto-stop time.

## Testing

`tests/` contains the lab used to validate every verdict without real servers:

- `impair.c` is a userspace bridge between network namespaces. It adds delay, per-direction rate limits, random loss, a per-flow policer, size-based drops (MTU black hole) a per-port policer and a UDP-only policer.
- `lab.sh` builds and removes the lab.
- `scenarios.sh` runs these scenarios: clean, wan, mtu, loss, per_flow, bloat, port, firewall, udp_throttle (UDP policed) and hostcpu (starved iperf3 server, to check the "test host limit" detection).

```bash
WSTUNNEL_BIN=/path/to/wstunnel tests/scenarios.sh
```

## Links

- Telegram: https://t.me/NetShell_IR
- GitHub: https://github.com/NetShell-IR

## License

MIT, see [LICENSE](LICENSE).
