# netshell-bwtest

A single-file bash tool that measures bandwidth **and path health** between two Linux servers over **TCP, UDP and WebSocket**, then tells you *why* the numbers look the way they do.

One speed number lies. `netshell-bwtest` runs both directions, compares one stream with many, compares BBR with CUBIC, walks a UDP rate ladder, probes UDP packet sizes to find MTU black holes, pushes TCP through a WebSocket tunnel, and measures latency under load. A verdict section then points at the likely cause: per-flow shaping, an asymmetric path, an MTU black hole, packet loss, WebSocket shaping, or bufferbloat.

Supported: Ubuntu / Debian (apt) and AlmaLinux / RHEL (dnf, yum). Dependencies: `iperf3`, `jq`, `ping`, `awk`, `timeout`; `wstunnel` is downloaded automatically from GitHub releases (sha256 verified).

## Install

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh) --help
```

Or download it once:

```bash
curl -Ls -o bwtest.sh https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh
chmod +x bwtest.sh
```

## Usage

**Interactive menu** (just run it in a terminal, see [Interactive menu](#interactive-menu)):

```bash
./bwtest.sh            # or: ./bwtest.sh menu
```

**One command for everything** (starts and stops the remote side over SSH):

```bash
./bwtest.sh client 203.0.113.10 --ssh root@203.0.113.10
```

**Two commands** (no SSH access needed, open TCP/UDP 5201 and TCP 8080 on the server):

```bash
./bwtest.sh server                       # on the remote server
./bwtest.sh client 203.0.113.10          # on the local server
```

Useful options:

```bash
./bwtest.sh client HOST --quick                  # ~2x shorter run
./bwtest.sh client HOST --only tcp,udp           # pick tests: tcp,udp,ws,bloat
./bwtest.sh client HOST --json report.json       # machine-readable report
./bwtest.sh client HOST --udp-rates 10,50,100,300 --parallel 16
./bwtest.sh client HOST --wstunnel-binary ./wstunnel   # offline / slow GitHub
./bwtest.sh server --daemon                      # background server; stop with: ./bwtest.sh stop
```

| Flag | Meaning | Default |
|---|---|---|
| `--port N` | iperf3 port | 5201 |
| `--ws-port N` | wstunnel port | 8080 |
| `--duration SEC` | seconds per TCP test | 10 (quick: 4) |
| `--parallel N` | streams in the multi-stream test | 8 (quick: 4) |
| `--udp-rates LIST` | UDP rate ladder, Mbit/s | 10,25,50,100,200 |
| `--udp-sizes LIST` | UDP payload sizes for the MTU probe | 1200,1300,1350,1400,1420,1450,1472 |
| `--cc LIST` | congestion controls to compare | bbr,cubic |
| `--ssh USER@HOST` | auto-start/stop remote server over SSH | off |
| `--keep-remote` | with `--ssh`: leave the remote server running | off |
| `--wstunnel-binary PATH` | use a local wstunnel binary | download |
| `--remote-wstunnel-binary PATH` | wstunnel binary on the remote host | same as local logic |
| `--gh-mirror URL` | prefix for GitHub downloads | none |
| `--no-install` | never install packages or download | off |
| `--json FILE` | write JSON report | off |
| `--no-color` | disable colors | auto |

## Interactive menu

Run `./bwtest.sh` (or `./bwtest.sh menu`) in a terminal. Pure bash and ANSI escapes: no `dialog`, `whiptail` or `fzf`. Every CLI flag keeps working; `bwtest.sh` without arguments and without a TTY still prints the usage.

```
 ╭──────────────────────────────────────────────────────────────────╮
 │   _  _     _   ___ _        _ _                                  │
 │  | \| |___| |_/ __| |_  ___| | |    bandwidth & path-health      │
 │  | .` / -_)  _\__ \ ' \/ -_) | |    v1.1.0 · MIT                 │
 │  |_|\_\___|\__|___/_||_\___|_|_|    @NetShell_IR                 │
 ╰──────────────────────────────────────────────────────────────────╯
 Target: not set   SSH: -   Ports: 5201/8080
 Tests: tcp,udp,ws,bloat   · default

 Main menu

    1  Run full test
    2  Run quick test
  ▸ 3  Choose tests
    4  Target, SSH and ports
    5  Start server mode
    6  Settings
    7  Check / install dependencies
    8  View last report
    9  About
    0  Quit

 Pick which tests run: TCP, UDP, WebSocket, bufferbloat

 ↑↓ move  ·  Enter select  ·  0-9 shortcut  ·  q quit
```

| Key | Action |
|---|---|
| `↑` `↓` / `j` `k` | move the selection bar |
| `Enter` | open / edit / toggle |
| `0`-`9` | jump straight to an item |
| `Space` | toggle a checkbox |
| `q` / `Esc` | go back (quit from the main menu) |
| `Ctrl-C` | cancel a running test; at the menu it quits |

Menu items: run a full or quick test, choose tests (checkboxes for tcp / udp / ws / bloat), target host, SSH `user@host` and ports, start server mode (foreground or background), settings (duration, parallel streams, UDP rates, packet sizes, JSON report path), check / install dependencies, view the last report, about.

```
 Tests: tcp,udp,ws,bloat   · default

 Choose tests

  ▸ 1  TCP throughput                [✔]
    2  UDP ladder + MTU probe         [✔]
    3  WebSocket vs raw TCP           [✔]
    4  Bufferbloat                    [✔]
    0  Done



 ↑↓ move  ·  Enter/Space toggle  ·  q done
```

While a test runs you get a spinner, a progress bar and the current step. The result opens in a scrollable pager (`PgUp` / `PgDn`), ending with colored verdicts (green OK, cyan INFO, yellow WARN, red BAD):

```
╭─ Results  ·  10.77.0.2 ───────────────────────────────────────────────────────────────────────
│   100M              -         -         -        77.29    21.41%   0.022ms
│   max rate with loss < 1%:  up 10 Mbit/s   down 50 Mbit/s
│
│ UDP packet-size probe (loss at 5 Mbit/s)
│   payload B        upload   download
│   1200              0.00%      0.00%
│   1350              0.00%      0.00%
│   1400              0.00%      0.00%
│   1450              0.00%      0.00%
│   1472              0.00%      0.00%
│   up: all tested sizes clean (largest 1472 B)
│   down: all tested sizes clean (largest 1472 B)
│
│ WebSocket vs raw TCP (1 stream, Mbit/s)
│   test                     upload   download
│   raw TCP                   18.98      53.74
│   wstunnel (WS)             18.95      53.22
│   wstunnel client CPU          0%         2%
│
│ Bufferbloat (ping latency under load)
│   load            idle ms  loaded ms     max ms   increase
│   upload           60.419    100.021    111.766      +39.6
│   download         60.419     65.853     72.837       +5.4
│
│ Verdict
│  [WARN] Asymmetric path: download reaches 76.28 Mbit/s but upload only 19.13 Mbit/s (x4.0
│         slower). The two directions are routed or limited differently.
│  [INFO] Highest UDP rate with loss under 1%: upload 10, download 50 (Mbit/s).
│  [INFO] WebSocket overhead is small on download (53.22 vs 53.74 Mbit/s raw TCP).
│  [INFO] WebSocket overhead is small on upload (18.95 vs 18.98 Mbit/s raw TCP).
│  [WARN] Bufferbloat under upload load: latency rises from 60.419 ms to 100.021 ms (+39.6 ms).
│         Use fq_codel/cake (SQM) or a shaper slightly below line rate on the bottleneck.
│ ------------------------------------------------------------------------
╰─ 17-49/49  ·  ↑↓ scroll  ·  PgUp/PgDn  ·  q back
```

Details:

- Inputs are validated inline (host, ports, durations, rate lists) with a friendly error and a retry.
- Settings are saved to `~/.config/netshell-bwtest/config`; the last report is kept next to it.
- The terminal is restored on exit, `Ctrl-C` and errors (cursor, alternate screen). Resizing redraws the menu.
- Minimum size is 78x20. With a smaller terminal at start, or with `TERM=dumb`, you get a plain numbered prompt instead.

## Sample output

Real run in the test lab: 60 ms RTT, upload capped at 20 Mbit/s, download capped at 80 Mbit/s, 128 KB queue (`--quick`).

```text
netshell-bwtest 1.0.0  target 10.77.0.2  2026-12-10 17:45:01 +0330
------------------------------------------------------------------------
Latency   min/avg/max 60.229/60.441/60.702 ms   jitter 0.127 ms   loss 0.0%

TCP throughput (Mbit/s)
  test                     upload   download    retr up  retr down
  1 stream                  18.98      53.48         12          0
  4 streams                 19.40      76.02         10          3
  bbr (1 stream)                -        n/a          -          -
  cubic (1 stream)              -      53.48          -          0

UDP rate ladder (payload 1200 B)
  target      up recv      loss    jitter    down recv      loss    jitter
  10M            9.71     0.00%   0.042ms        10.00     0.00%   0.072ms
  50M           18.77    60.36%   0.116ms        50.00     0.00%   0.003ms
  100M              -         -         -        77.30    21.42%   0.018ms
  max rate with loss < 1%:  up 10 Mbit/s   down 50 Mbit/s

UDP packet-size probe (loss at 5 Mbit/s)
  payload B        upload   download
  1200              0.00%      0.00%
  1350              0.00%      0.00%
  1400              0.00%      0.00%
  1450              0.00%      0.00%
  1472              0.00%      0.00%
  up: all tested sizes clean (largest 1472 B)
  down: all tested sizes clean (largest 1472 B)

WebSocket vs raw TCP (1 stream, Mbit/s)
  test                     upload   download
  raw TCP                   18.98      53.48
  wstunnel (WS)             18.94      52.17
  wstunnel client CPU          0%         2%

Bufferbloat (ping latency under load)
  load            idle ms  loaded ms     max ms   increase
  upload           60.441    103.045    111.819      +42.6
  download         60.441     66.441     72.803       +6.0

Verdict
 [WARN] Asymmetric path: download reaches 76.02 Mbit/s but upload only 19.40 Mbit/s (x3.9 slower). The two directions are routed or limited differently.
 [INFO] Highest UDP rate with loss under 1%: upload 10, download 50 (Mbit/s).
 [INFO] WebSocket overhead is small on download (52.17 vs 53.48 Mbit/s raw TCP).
 [INFO] WebSocket overhead is small on upload (18.94 vs 18.98 Mbit/s raw TCP).
 [WARN] Bufferbloat under upload load: latency rises from 60.441 ms to 103.045 ms (+42.6 ms). Use fq_codel/cake (SQM) or a shaper slightly below line rate on the bottleneck.
------------------------------------------------------------------------
```

## What each test does

**Latency.** 15 pings give idle min/avg/max RTT, jitter and loss. This is the baseline for bufferbloat.

**TCP.** Four main runs: upload and download, each with 1 stream and with `-P N` streams. Throughput is the receiver bitrate. Retransmits come from the iperf3 JSON and are shown as a percentage of sent segments. If multi-stream clearly beats single-stream, the single-stream test is repeated once to rule out a one-off bad run. BBR and CUBIC are compared with `-C` when the local kernel offers them (the sender's congestion control), otherwise the row shows `n/a`.

**UDP rate ladder.** UDP does not adapt its rate, so the tool sends at fixed rates (default 10, 25, 50, 100, 200 Mbit/s) in both directions and records received throughput, loss and jitter. It reports the highest rate where loss stays under 1%. A step with 50% loss or more stops the ladder for that direction.

**UDP packet-size probe.** Small UDP packets at 5 Mbit/s with growing payloads (1200 ... 1472 bytes). If loss jumps by 25 points or more at some size, and a repeat confirms it, that is an MTU black hole: something on the path drops large packets without sending ICMP "fragmentation needed". The tool bisects between the last clean size and the first dropped size to narrow the boundary down to about 4 bytes.

**WebSocket.** A `wstunnel` client on the local side (`wstunnel client -L tcp://LOCAL:127.0.0.1:5201 ws://HOST:8080`) forwards iperf3 through WebSocket to the `wstunnel` server on the remote side (`wstunnel server --restrict-to 127.0.0.1:5201 ws://0.0.0.0:8080`, which only forwards to the local iperf3). The WS result is compared with raw single-stream TCP. The CPU used by the local wstunnel process is measured to tell a CPU-bound tunnel from a shaped one.

**Bufferbloat.** Ping while 4 parallel TCP streams load the link, upload and download separately. The increase over idle latency is reported.

## Verdicts

| Verdict | Rule | What to do |
|---|---|---|
| Per-flow shaping / DPI suspected | multi-stream > 2x single-stream (confirmed by a repeat), UDP not lossy | use parallel connections, check ISP throttling |
| Multi-stream beats single-stream because of loss | same ratio, but the UDP probe shows loss | fix the loss first, it is not shaping |
| Asymmetric path | one direction >= 2x the other | different routes or limits per direction |
| MTU black hole | packet-size probe shows a sharp loss jump | lower the interface MTU, clamp MSS (`--set-mss` value given) |
| High retransmits | retransmits >= 0.5% (WARN) or >= 3% (BAD) of segments | congestion, policer or bad link |
| Packet loss at low rate | UDP probe loss >= 1% (WARN) / >= 5% (BAD) at 5 Mbit/s | random loss or aggressive policing |
| BBR beats CUBIC | BBR >= 1.5x CUBIC | enable BBR |
| WS faster than raw TCP | WS >= 1.25x raw single-stream TCP (confirmed by a TCP repeat) | non-web traffic is shaped, WS transport helps |
| WS much slower, CPU bound | WS <= 0.5x raw TCP and wstunnel CPU >= 85% | faster CPU or lighter transport |
| WS much slower, CPU fine | WS <= 0.5x raw TCP and CPU low | WS/HTTP shaped on this port |
| Bufferbloat | latency under load +25 ms (WARN), +50 ms or 3x idle (BAD) | fq_codel / cake (SQM) |

If nothing above triggers, the verdict is `No problems detected: the link looks healthy.`

## Security notes

- The wstunnel server is started with `--restrict-to 127.0.0.1:<iperf port>`, so the WS port cannot be used as an open proxy.
- wstunnel downloads are checked against the release `checksums.txt`.
- Stop a background server with `./bwtest.sh stop`.

## Testing

The menu was driven through a pseudo-terminal against the same lab scenarios (clean: healthy, wan: asymmetric path plus bufferbloat) and gave the same verdicts as the CLI.

`tests/` contains a lab that needs no kernel netem (the test box kernel has no `sch_netem`/`tbf`). `impair.c` is a userspace bridge between two veth pairs inside network namespaces that adds delay, rate limits per direction, random loss, a per-flow policer, and drops IP/UDP packets above a size. `lab.sh up|down` builds and removes it, `scenarios.sh` runs all scenarios:

```bash
sudo tests/scenarios.sh                 # clean wan mtu_udp mtu_all loss per_flow bloat
```

## Links

- Telegram: https://t.me/NetShell_IR
- GitHub: https://github.com/NetShell-IR

## License

MIT, see [LICENSE](LICENSE).
