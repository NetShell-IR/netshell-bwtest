# netshell-bwtest

Find out what is really wrong with the path between two servers: speed, UDP throttling, MTU black holes, port shaping, DPI and bufferbloat. One script, no SSH, plain IP.

## Run it

Run the same command on **both** servers:

```bash
bash <(curl -Ls https://raw.githubusercontent.com/NetShell-IR/netshell-bwtest/main/bwtest.sh)
```

A menu opens:

```
   1  Server       run this on the foreign server
 ▸ 2  Client       test against a server (code or IP)
   3  Settings
   4  Install      iperf3, jq, wstunnel
   0  Quit
```

1. On the **foreign server** pick **Server**. It opens its ports and shows a connect code like `nsbw://...`
2. On the **Iran server** pick **Client** and paste that code.
3. Wait about a minute. Every step shows live progress, then you get the report.

When the test is done, press `Ctrl+C` on the server (it also stops by itself after a while). Ports and firewall rules are cleaned up automatically.

## What it checks

- TCP speed in both directions, single and multiple streams
- Real UDP ceiling, and whether UDP is throttled
- Path MTU in both directions and MTU black holes
- Port shaping (443 vs a random port)
- Raw TCP vs WebSocket, to see if DPI is slowing plain TCP
- Bufferbloat: how much ping rises under load

## The report

```
 Latency      69.1 ms (min 68.9) · jitter 0.9 ms · loss 0.0%
 TCP          down 4.03 Gbit/s · up 5.04 Gbit/s
 UDP clean    down ≥860 Mbit/s · up ≥2.00 Gbit/s
 Path MTU     down 1500 · up 1450
 Ports        TCP 443: 1.03 Gbit/s · 31578: 590 Mbit/s
 Bufferbloat  down +0.2 ms · up +0.1 ms under load

 Grades       Gaming B   Streaming A   VPN tunnel A

 MTU          path 1450 · WireGuard tunnel MTU 1370
 MSS clamp    direct path: 1410 · inside WireGuard: 1330

 Verdicts
  ⚠ MTU black hole on upload: packets bigger than 1450 B are
    silently dropped. Clamp TCP MSS to 1410.
```

Each run is saved in `./bwtest-reports/`.

## Good to know

- Works on Ubuntu, Debian, AlmaLinux and RHEL. Everything it needs is installed automatically.
- If the client cannot reach GitHub (common in Iran), it gets wstunnel directly from the server.
- Run the server on the side your tunnel connects **to** (usually the foreign server), so the test follows the same direction as your real traffic.

## Without the menu

```bash
bwtest.sh server
bwtest.sh client nsbw://...
bwtest.sh client nsbw://... --quick
bwtest.sh client nsbw://... --deep
bwtest.sh client nsbw://... --compare
```

`--quick` takes about 40 s, `--deep` about 3 minutes, `--compare` shows what changed since the last run.

## License

MIT · [@NetShell_IR](https://t.me/NetShell_IR)
