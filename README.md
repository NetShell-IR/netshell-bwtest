# netshell-bwtest

Fast bandwidth and path-health test between two Linux servers over **plain IP**: TCP, UDP and WebSocket. You get the numbers, the reason behind them, A-F grades, and the transport that will work best on that path.

- **Two commands, no SSH.** Run `server` on the foreign server; it opens its ports and prints a one-line connect code. Paste the code into `client` on the other side.
- **Live output.** Each step shows a header, a per-second line (current Mbit/s, sparkline, elapsed seconds, retransmits or loss) and the overall progress and ETA. It never sits silent.
- **About 60 s by default.** `--quick` takes about 40 s and `--deep` about 3 min.
- **Explains the result.** Verdicts cover per-flow shaping, asymmetric paths, MTU black holes, packet loss, throttled UDP, **port-based shaping**, WebSocket shaping and bufferbloat.
- **Grades and a recommendation.** Gaming, Streaming and VPN-tunnel grades, plus a "best transport for this path" line with the tunnel MTU and the MSS clamp command.
- **Reports saved automatically.** Every run is written to `./bwtest-reports/<timestamp>.txt` and `.json`. `--compare` shows the change since the previous run.

Supported systems: Ubuntu, Debian, AlmaLinux and RHEL. `iperf3` and `jq` are installed automatically (apt/dnf). `wstunnel` is downloaded from its GitHub releases, with a timeout and a visible progress bar. If it is not available, only the WebSocket step is skipped.

## Quick start

On the **foreign server**:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh) server
```

It prints the connect code:

```
 netshell-bwtest 2.0.0 · server · @NetShell_IR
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
 ⠋ up 0:00 · tests 0 · waiting for a client · auto-stop in 10:00
```

On the **other server** (for example in Iran), paste the code:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh) client nsbw://...
```

You can also run it with no arguments for a small menu (Server / Client / Settings / Install / Quit), or use `client <ip>` with the default ports.

## What you see while it runs

```
 netshell-bwtest 2.0.0 · client → 10.77.0.2 · normal profile · @NetShell_IR

 ✓ Latency       60.5 ms · jitter 0.2 ms · loss 0.0%
 ✓ TCP download  1 stream 53.5 · 4 streams 76.5 Mbit/s · ping +4.6 ms under load
 [3/7] TCP upload ▸ 1 stream
   ⠸ ▇▇█▇    18.9 Mbit/s  3/4s  retr 10    26% · ETA 0:52
```

## Sample report

This report is from a real run in the test lab: a 60 ms RTT path with 80 Mbit/s down and 20 Mbit/s up.

```
 [OK  ] Latency       60.5 ms · jitter 0.2 ms · loss 0.0%
 [OK  ] TCP download  1 stream 53.5 · 4 streams 76.5 Mbit/s · ping +4.6 ms under load
 [WARN] TCP upload    1 stream 19.3 · 4 streams 19.2 Mbit/s · ping +35.6 ms under load
 [OK  ] UDP ladder    clean up to: down 68 · up 17 Mbit/s · loss at 10M 0.0% / 0.0%
 [OK  ] Path MTU      1500 both ways (no black hole)
 [OK  ] Port shaping  none · TCP 443: 46.8 vs 42162: 46.5 Mbit/s · UDP loss 0.0% vs 0.0%
 [OK  ] WebSocket     46.9 vs 53.5 Mbit/s raw TCP (download) · tunnel CPU 2%

 Report ─────────────────────────────────────────────────────────
 Server       10.77.0.2 · normal profile · 58 s · 2026-12-10 19:33 +0330
 Latency      60.5 ms · jitter 0.2 ms · loss 0.0%
 TCP          down 76.5 · up 19.3 Mbit/s  (1 stream 53.5 / 19.3)
 UDP clean    down 68 · up 17 Mbit/s  (loss < 2%, tested up to 68)
 Path MTU     down 1500 · up 1500
 Ports        TCP 443: 46.8 · 42162: 46.5 Mbit/s · UDP loss 0.0% / 0.0%
 WebSocket    46.9 vs 53.5 Mbit/s raw · CPU 2%
 Bufferbloat  down +4.6 · up +35.6 ms under load

 Grades       Gaming B   Streaming A   VPN tunnel B

 Best         UDP: WireGuard / Hysteria2
              UDP is clean and not throttled on this path
 MTU          path 1500 · WireGuard MTU 1420
 MSS clamp    iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --clamp-mss-to-pmtu

 Verdicts
  ⚠ Asymmetric path: download 76.5 vs upload 19.3 Mbit/s (x3.96). The two directions are routed 
    or limited differently.
  ⚠ Bufferbloat under upload load: ping 60.5 -> 96.1 ms (+35.6). Use fq_codel/cake or shape 
    slightly below line rate.
```

## Tests

| Step | What it does |
|---|---|
| Latency | 10 pings; if ICMP is blocked, it times TCP connects instead |
| TCP download / upload | 1 stream and N streams (default 4), with pings during the load to measure bufferbloat |
| UDP ladder | Rates scaled to the measured TCP speed, in both directions. It stops early once loss starts to rise |
| Path MTU | Exact to the byte: 1472 B payload first, then a binary search, in each direction |
| Port shaping | The same short TCP and UDP test on a common port (443) and on a random high port. A difference is confirmed by a second run |
| WebSocket | TCP through a wstunnel WebSocket tunnel compared with raw TCP, plus the tunnel's CPU use |
| BBR vs CUBIC | Only with `--deep` |

## Grades

Grades go from A (great) to F (unusable).

- **Gaming** is based on latency, jitter, packet loss and bufferbloat.
- **Streaming** is based on download throughput and its stability (how much the per-second rate varies).
- **VPN tunnel** is based on path MTU, port and per-flow shaping, throttled UDP, the slower direction's throughput, and loss.

**Best transport** picks one of these:

- UDP (WireGuard / Hysteria2), when UDP is clean.
- WebSocket (VLESS+WS, CDN or wstunnel), when raw TCP is shaped but WebSocket is not.
- TCP + TLS (VLESS/Trojan Reality), on 443 or on a high port depending on the port test.

It also prints the WireGuard MTU and an `iptables` MSS clamp line that fits the measured path MTU.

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
 netshell-bwtest 2.0.0 · @NetShell_IR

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

- `impair.c` is a userspace bridge between network namespaces. It adds delay, per-direction rate limits, random loss, a per-flow policer, size-based drops (MTU black hole) and a per-port policer.
- `lab.sh` builds and removes the lab.
- `scenarios.sh` runs these scenarios: clean, wan, mtu, loss, per_flow, bloat, port and firewall.

```bash
WSTUNNEL_BIN=/path/to/wstunnel tests/scenarios.sh
```

## Links

- Telegram: https://t.me/NetShell_IR
- GitHub: https://github.com/NetShell-IR

## License

MIT, see [LICENSE](LICENSE).
