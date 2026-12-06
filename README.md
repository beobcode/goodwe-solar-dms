# GoodWe Solar & Battery Monitor for DankMaterialShell / Quickshell

Real-time local monitoring for GoodWe inverters with battery storage, designed for [DankMaterialShell (DMS)](https://github.com/AvengeMedia/DankMaterialShell) on Quickshell.

![GoodWe Solar Monitor Screenshot](screenshot.png)

---

## Features

- **Zero-Config LAN Auto-Discovery**: Automatically detects your GoodWe inverter on your local subnet (Modbus TCP port `502` and legacy UDP port `8899`) with zero manual IP setup—and **automatically self-heals** if your router restarts and reassigns DHCP addresses.
- **Built-in Supervised Poller Daemon**: Ships with an integrated DMS background daemon (`GoodWeSolarDaemon.qml`) that automatically runs and supervises `poller.py` when no external `systemd --user` service is active.
- **Direct Local Polling**: Queries your inverter over LAN every 3 seconds with zero cloud delay, no tokens, and complete immunity to SEMS+ portal outages.
- **DankBar Status Bar Pill**: Compact display of solar generation (`☀️ 2.12 kW`), battery SoC (`🔋 100%`), and daily yield.
- **Modular Customizable Solar Dashboard (`DashWidgetGrid`)**: Enter DankDash **Edit Mode** to drag-and-reorder, resize (`1×1` up to `4×4`), remove, tune per-tile colors/series, or add optional diagnostic widgets (*Battery Telemetry*, *Inverter & Grid Diagnostics*)—just like DMS's built-in Weather tab. Users without a battery can remove battery tiles in one click.
- **Customizable Overview Card (`1×1` to `4×3`)**: Adapts from a compact `1×1` micro-stat up to a `4×3` chart card, with Edit-mode Tune toggles for *Show Battery*, *Show Generation Curve*, *Show Flow Breakdown*, *Show Daily Yield Badge*, and *Tone*.
- **4-Series Intra-day Canvas Graph**:
  - Solar PV generation (`Theme.warning`)
  - Home consumption / load (`Theme.secondary`)
  - Grid import/export (`Theme.info` with dynamic zero datum)
  - Battery SoC % (`Theme.success` mapped to 0–100% right Y-axis) — each individually toggleable per tile!
- **Control Center & Desktop Widget Card**: Expandable Control Center tile with one-click SEMS Portal launcher, plus a standalone desktop overlay card (`goodweSolarDesktop`).
- **Fault & Health Alarms**: Instant visual indicators for inverter faults, battery warnings, or connection/discovery status.

---

## Architecture

1. **Collector Daemon (`poller.py`)**:
   Queries the GoodWe inverter over LAN (Modbus TCP `502` or GoodWe UDP `8899`) and writes atomic JSON snapshots under `${XDG_CACHE_HOME:-~/.cache}`:
   - `goodwe_solar.json` — lightweight 3-second live telemetry snapshot
   - `goodwe_solar_history.json` — downsampled intraday series & 7-day summary for UI charts
   - `goodwe_solar_store.json` — persistent 30-day history store
   - `goodwe_inverter_endpoint.json` — cached endpoint (`ip`, `port`, `family`, `serial`, `mac`) for instant `<1s` reconnects
   - `goodwe_poller.lock` — exclusive `flock` guard ensuring duplicate pollers never collide
2. **4-Tier Automatic Inverter Discovery**:
   Whenever `poller.py` starts in `auto` mode (the default) or loses connection to a previously known IP (e.g., after a router reboot / DHCP lease change), it resolves the inverter through four progressive tiers:
   - **Tier 1 (Endpoint Cache)**: Reconnects immediately using the last verified `ip`, `port`, and GoodWe `family` (`ET` / `ES` / `DT`).
   - **Tier 2 (Kernel ARP / MAC Fast-Path)**: Matches the inverter's learned MAC address in `/proc/net/arp` (or probes active LAN neighbors) to catch DHCP IP changes in `<2s` without scanning the full subnet.
   - **Tier 3 (UDP `48899` Broadcast)**: Sends `WIFIKIT-214028-READ` to the subnet broadcast address for older GoodWe Wi-Fi kits.
   - **Tier 4 (Concurrent Subnet Modbus Scan)**: Reads `/proc/net/route` to detect the primary LAN `/24` subnet (automatically skipping Docker/VM/VPN interfaces) and runs an async Modbus/TCP `502` + UDP `8899` scan tailored for GoodWe Wi-Fi/LAN 2.0 dongles.
3. **DMS Composite Plugin (`plugins/goodweSolar2`)**:
   Provides the background supervisor (`GoodWeSolarDaemon.qml`), DankBar widget (`GoodWeSolarWidget.qml`), DankDash tab (`GoodWeSolarDashTab.qml`), DankDash overview card (`GoodWeSolarDashCard.qml`), and settings (`GoodWeSolarSettings.qml`).
4. **Desktop Plugin (`plugins/goodweSolarDesktop`)**:
   Provides the draggable desktop overlay widget card.

---

## Prerequisites

- Python `3.10+`
- `goodwe` Python library (distro package `python-goodwe` / `python3Packages.goodwe`, or a local virtualenv in `~/.cache/goodwe-solar-venv` via `python3 -m venv ~/.cache/goodwe-solar-venv && ~/.cache/goodwe-solar-venv/bin/pip install goodwe`)
- DankMaterialShell (Quickshell) `>= 2.0.0`

---

## Installation & Setup

### Option A: DMS Plugin Registry (Recommended)

1. Install `python-goodwe` (or create `~/.cache/goodwe-solar-venv` with `goodwe` installed).
2. Install **GoodWe Solar & Battery** (`goodweSolar2`) from **DMS Settings → Plugins** (or `dms plugins install goodweSolar2`).
3. Enable the plugin—`GoodWeSolarDaemon` automatically launches `poller.py --host auto`, discovers your GoodWe inverter on the local network, and streams live telemetry with no manual IP or service setup required.

*(Optional)* Open **DMS Settings → Plugins → GoodWe Solar & Battery** if you want to pin a specific inverter IP/hostname or customize the SEMS Portal URL.

---

### Option B: Manual Git Clone

```bash
git clone https://github.com/beobcode/goodwe-solar-dms.git ~/Projects/goodwe-solar-dms
cd ~/Projects/goodwe-solar-dms

python3 -m venv .venv
./.venv/bin/pip install goodwe

mkdir -p ~/.config/dms/plugins/
cp -r plugins/goodweSolar2 ~/.config/dms/plugins/
cp -r plugins/goodweSolarDesktop ~/.config/dms/plugins/

dms ipc plugin-scan scan
dms ipc plugin-scan reload goodweSolar2
```

Test LAN auto-discovery and live telemetry from the terminal if desired:

```bash
# Discover inverter IP, model, family, serial, and MAC on your LAN:
python3 plugins/goodweSolar2/poller.py --discover

# Fetch one live telemetry snapshot:
python3 plugins/goodweSolar2/poller.py --once
```

---

### Optional: Persistent Headless Daemon (`systemd --user`)

While `GoodWeSolarDaemon` supervises `poller.py` automatically while DMS is running, you can optionally run a `systemd --user` service to keep recording daily solar curves even when logged out of the desktop. The built-in lockfile ensures DMS and `systemd` never run duplicate pollers simultaneously:

```ini
# ~/.config/systemd/user/goodwe-solar.service
[Unit]
Description=GoodWe Solar Inverter Local Poller Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/bin/env python3 %h/.config/dms/plugins/goodweSolar2/poller.py --host auto
Restart=always
RestartSec=5s

[Install]
WantedBy=default.target
```

```bash
systemctl --user daemon-reload
systemctl --user enable --now goodwe-solar.service
```

---

## Configuration & CLI Reference

`poller.py` supports both CLI flags and environment variables:

| Environment Variable | CLI Argument | Default | Description |
| :--- | :--- | :--- | :--- |
| `GOODWE_INVERTER_IP` | `--host` | `auto` | Inverter IP/hostname, or `auto` for automatic LAN discovery |
| `GOODWE_INVERTER_PORT` | `--port` | `502` | Modbus TCP port (`502`) or legacy GoodWe UDP port (`8899`) |
| `GOODWE_POLL_INTERVAL` | `--interval` | `3.0` | Poll interval in seconds |
| `GOODWE_INVERTER_SERIAL` | `--serial` | *(empty)* | Optional inverter serial filter (if multiple GoodWe inverters are on the same LAN) |
| `GOODWE_INVERTER_MAC` | `--mac` | *(empty)* | Optional inverter MAC filter (e.g. `b4:bf:e9:xx:xx:xx`) |
| `GOODWE_STRICT_HOST` | `--strict-host` | `false` | Disable fallback LAN auto-discovery when a fixed `--host` is unreachable |
| `GOODWE_OUTPUT_FILE` | `--output` | `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar.json` | Live telemetry JSON snapshot path |
| `GOODWE_HISTORY_FILE` | | `${XDG_CACHE_HOME:-~/.cache}/goodwe_solar_store.json` | Persistent 30-day history store path |
| `GOODWE_ENDPOINT_CACHE` | | `${XDG_CACHE_HOME:-~/.cache}/goodwe_inverter_endpoint.json` | Cached last-known inverter endpoint metadata |
| | `--discover` | | Discover inverter on LAN, print JSON metadata, and exit |
| | `--once` | | Fetch one telemetry snapshot, update cache files, print JSON, and exit |

---

## Customizing the Solar Dashboard (Edit Mode)

1. Open **DankDash** and select the **Solar** tab.
2. Click the **3-dot menu (`⋮`)** → **Edit**:
   - **Move & Resize**: Drag any tile to rearrange, or drag its bottom-right handle to resize (`System Status` `3×1`–`4×2`, metric cards `1×1`–`2×2`, charts up to `4×4`).
   - **Tune (`⚙️`) Per Tile**: Click the sliders icon on any tile to customize its color **Tone**, toggle individual chart series (*PV*, *Load*, *Grid*, *SoC%*), or switch the 7-day history metric (*PV + Export*, *PV Only*, *Grid Export*, *Home Consumption*).
   - **Add / Remove Widgets**: Remove any tile (e.g., remove **Battery Storage** on string-only solar setups) or click **+ Add widget** to place optional **Battery Telemetry** and **Inverter & Grid Diagnostics** cards.
3. On the **Overview** tab, enter **Edit** mode and click **Tune (`⚙️`)** on the **GoodWe Solar** overview card to customize *Tone*, *Show Battery*, *Show Generation Curve*, *Show Flow Breakdown*, and *Show Daily Yield Badge*.

---

## Release Notes

- **v1.4.1**:
  - Hardened `poller.py` environment bootstrap so local virtualenvs and `uv` caches remain compatible across system Python minor-version upgrades (e.g. Python `3.10` → `3.13` → `3.14+`) without breaking polling.
- **v1.4.0**:
  - Converted the **Solar** dashboard tab to DMS's native `DashWidgetGrid` so every card can be moved, resized, tuned, added, or removed in Edit Mode.
  - Added optional **Battery Telemetry** and **Inverter & Grid Diagnostics** drawer widgets, single-array Solar PV card refinements, and `cardOnly` Edit-mode Tune options on the **Overview** card (`1×1` to `4×3`).
  - Added MIT `LICENSE` file and updated dashboard preview screenshot.
- **v1.3.0**:
  - Added 4-tier automatic LAN inverter IP discovery (`--host auto` default) with endpoint/MAC caching so DHCP IP changes after router restarts self-heal automatically.
  - Added built-in `GoodWeSolarDaemon` background supervisor so DMS manages `poller.py` out-of-the-box without requiring manual service setup.

---

## License

[MIT](LICENSE)

