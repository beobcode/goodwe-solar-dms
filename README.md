# GoodWe Solar & Battery Monitor for DankMaterialShell / Quickshell

Real-time local monitoring for GoodWe inverters with battery storage, designed for [DankMaterialShell (DMS)](https://github.com/AvengeMedia/DankMaterialShell) on Quickshell.

![GoodWe Solar Monitor Screenshot](screenshot.png)

---

## Features

- **Zero-Config LAN Auto-Discovery**: Automatically detects your GoodWe inverter on your local subnet (Modbus TCP port `502` and legacy UDP port `8899`) with zero manual IP setup—and **automatically self-heals** if your router restarts and reassigns DHCP addresses.
- **Built-in Supervised Poller Daemon**: Ships with an integrated DMS background daemon (`GoodWeSolarDaemon.qml`) that automatically bootstraps Python `goodwe` (if needed) and runs `poller.py` out-of-the-box when no external `systemd --user` service is active.
- **Direct Local Polling**: Queries your inverter over LAN every 3 seconds with zero cloud delay, no tokens, and complete immunity to SEMS+ portal outages.
- **DankBar Status Bar Pill**: Compact display of solar generation (`☀️ 2.12 kW`), battery SoC (`🔋 100%`), and daily yield.
- **Dedicated Solar Dashboard Tab & Overview Card**: Full DankDash tab and resizable overview card showing live power flows (`PV`, `Battery`, `House`, `Grid`), inverter/battery temperatures, active inverter IP & serial, and a 7-day generation bar chart.
- **4-Series Intra-day Canvas Graph**:
  - Solar PV generation (`Theme.warning`)
  - Home consumption / load (`Theme.secondary`)
  - Grid import/export (`Theme.info` with dynamic zero datum)
  - Battery SoC % (`Theme.success` mapped to 0–100% right Y-axis)
- **Control Center & Desktop Widget Card**: Expandable Control Center tile with one-click SEMS Portal launcher, plus a standalone desktop overlay card (`goodweSolarDesktop`).
- **Fault & Health Alarms**: Instant visual indicators for inverter faults, battery warnings, or connection/discovery status.

---

## Architecture

1. **Collector Daemon (`poller.py`)**:
   Queries the GoodWe inverter over LAN (Modbus TCP `502` or GoodWe UDP `8899`) and writes atomic JSON snapshots:
   - `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar.json` — lightweight 3-second live telemetry snapshot
   - `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar_history.json` — downsampled intraday series & 7-day summary for UI charts
   - `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar_store.json` — persistent 30-day history store
   - `${XDG_CACHE_HOME:-~/.cache}/goodwe_inverter_endpoint.json` — cached endpoint (`ip`, `port`, `family`, `serial`, `mac`) for instant `<1s` reconnects
   - `${XDG_CACHE_HOME:-~/.cache}/goodwe_poller.lock` — exclusive `flock` guard ensuring duplicate pollers never collide
2. **4-Tier Automatic Inverter Discovery**:
   Whenever `poller.py` starts in `auto` mode (the default) or loses connection to a previously known IP (e.g., after a router reboot / DHCP lease change), it resolves the inverter through four progressive tiers:
   - **Tier 1 (Endpoint Cache)**: Reconnects immediately using the last verified `ip`, `port`, and GoodWe `family` (`ET` / `ES` / `DT`).
   - **Tier 2 (Kernel ARP / MAC Fast-Path)**: Matches the inverter's learned MAC address in `/proc/net/arp` (or probes active LAN neighbors) to catch DHCP IP changes in `<2s` without scanning the full subnet.
   - **Tier 3 (UDP `48899` Broadcast)**: Sends `WIFIKIT-214028-READ` to the subnet broadcast address for older GoodWe Wi-Fi kits.
   - **Tier 4 (Concurrent Subnet Modbus Scan)**: Detects the primary LAN `/24` subnet (automatically skipping Docker/VM/VPN interfaces) and runs an async Modbus/TCP `502` + UDP `8899` scan safely tailored for GoodWe Wi-Fi/LAN 2.0 dongles.
3. **DMS Composite Plugin (`plugins/goodweSolar2`)**:
   Provides the background supervisor (`GoodWeSolarDaemon.qml`), DankBar widget (`GoodWeSolarWidget.qml`), DankDash tab (`GoodWeSolarDashTab.qml`), DankDash overview card (`GoodWeSolarDashCard.qml`), and settings (`GoodWeSolarSettings.qml`).
4. **Desktop Plugin (`plugins/goodweSolarDesktop`)**:
   Provides the draggable desktop overlay widget card.

---

## Prerequisites

- Python `3.10+`
- `goodwe` Python library (`pip install goodwe`, distro package `python-goodwe` / `python3Packages.goodwe`, or automatic bootstrap via `--auto-venv`)
- DankMaterialShell (Quickshell) `>= 2.0.0`

---

## Installation & Setup

### Option A: Automatic Setup via DMS Plugin Registry (Recommended)

Install `GoodWe Solar & Battery` (`goodweSolar2`) from DMS Settings → Plugins (or via `dms plugins install goodweSolar2`).

Once enabled:
1. The built-in `GoodWeSolarDaemon` automatically launches the bundled `poller.py --auto-venv --host auto`.
2. If `goodwe` is not installed system-wide, `poller.py` automatically creates a lightweight isolated virtualenv in `~/.cache/goodwe-solar-venv`.
3. `poller.py` auto-discovers your GoodWe inverter on the local network and starts streaming live telemetry—**no manual IP entry or systemd unit creation required**.

*(Optional)* Open **DMS Settings → Plugins → GoodWe Solar & Battery** if you want to pin a specific inverter IP/hostname or customize the SEMS Portal URL.

---

### Option B: Manual Git Clone

```bash
git clone https://github.com/beobcode/goodwe-solar-dms.git ~/Projects/goodwe-solar-dms
cd ~/Projects/goodwe-solar-dms

mkdir -p ~/.config/dms/plugins/
cp -r plugins/goodweSolar2 ~/.config/dms/plugins/
cp -r plugins/goodweSolarDesktop ~/.config/dms/plugins/

dms ipc plugin-scan scan
dms ipc plugin-scan reload goodweSolar2
```

Test LAN auto-discovery and live telemetry from the terminal if desired:

```bash
# Discover inverter IP, model, family, serial, and MAC on your LAN:
python3 plugins/goodweSolar2/poller.py --auto-venv --discover

# Fetch one live telemetry snapshot:
python3 plugins/goodweSolar2/poller.py --auto-venv --once
```

---

### Optional: Persistent Headless Daemon (`systemd --user`)

While the DMS plugin automatically supervises `poller.py` while your desktop shell is running, you can optionally install a persistent `systemd --user` service (e.g., to continue recording daily solar curves even when logged out of the GUI). The built-in lockfile ensures DMS and `systemd` never run duplicate pollers simultaneously.

Install and enable the auto-discovering service with a single command:

```bash
python3 ~/.config/dms/plugins/goodweSolar2/poller.py --auto-venv --install-service
```

*(Or from a git clone with its own `.venv`: `./.venv/bin/python3 poller.py --install-service`.)*

Check service status and logs:

```bash
systemctl --user status goodwe-solar.service
journalctl --user -u goodwe-solar.service -f
```

> **Automatic Legacy Upgrade:** If an existing `goodwe-solar.service` has a stale hardcoded `--host <old_ip>` from an earlier version, `poller.py` automatically falls back to LAN discovery when that IP stops responding and updates `~/.config/systemd/user/goodwe-solar.service` to `--host auto`.

---

## Configuration & CLI Reference

`poller.py` supports both CLI flags and environment variables:

| Environment Variable | CLI Argument | Default | Description |
| :--- | :--- | :--- | :--- |
| `GOODWE_INVERTER_IP` | `--host` | `auto` | Inverter IP/hostname, or `auto` for automatic LAN discovery |
| `GOODWE_INVERTER_PORT` | `--port` | `502` | Modbus TCP port (`502`) or legacy GoodWe UDP port (`8899`) |
| `GOODWE_POLL_INTERVAL` | `--interval` | `3.0` | Poll interval in seconds |
| `GOODWE_INVERTER_SERIAL` | `--serial` | *(empty)* | Optional inverter serial filter (useful if multiple GoodWe inverters are on the same LAN) |
| `GOODWE_INVERTER_MAC` | `--mac` | *(empty)* | Optional inverter MAC filter (e.g. `b4:bf:e9:xx:xx:xx`) |
| `GOODWE_STRICT_HOST` | `--strict-host` | `false` | Disable fallback LAN auto-discovery when a fixed `--host` is unreachable |
| `GOODWE_AUTO_VENV` | `--auto-venv` | `false` | Automatically bootstrap `~/.cache/goodwe-solar-venv` if `goodwe` is not installed |
| `GOODWE_OUTPUT_FILE` | `--output` | `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar.json` | Live telemetry JSON snapshot path |
| `GOODWE_HISTORY_FILE` | | `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar_store.json` | Persistent 30-day history store path |
| `GOODWE_ENDPOINT_CACHE` | | `${XDG_CACHE_HOME:-~/.cache}/goodwe_inverter_endpoint.json` | Cached last-known inverter endpoint metadata |
| | `--discover` | | Discover inverter on LAN, print JSON metadata, and exit |
| | `--once` | | Fetch one telemetry snapshot, update cache files, print JSON, and exit |
| | `--install-service` | | Write, enable, and start `~/.config/systemd/user/goodwe-solar.service` with `--host auto` |

---

## License

MIT
