#!/usr/bin/env python3
"""
GoodWe Inverter Poller Daemon
Reads telemetry locally via Modbus TCP (port 502) or GoodWe UDP (port 8899),
automatically discovers the inverter IP on the local network (surviving router/DHCP changes),
maintains historical daily & intraday power trends, and writes atomic status JSON.
"""

import argparse
import asyncio
import fcntl
import ipaddress
import json
import logging
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import venv
from pathlib import Path

_xdg_cache = os.environ.get("XDG_CACHE_HOME")
_cache_dir = Path(_xdg_cache) if _xdg_cache else Path.home() / ".cache"

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S"
)
logger = logging.getLogger("goodwe_poller")


def _bootstrap_goodwe_env():
    """Ensure 'goodwe' is importable, re-execing into an existing or managed venv if needed."""
    try:
        import goodwe as _gw  # noqa: F401
        return
    except ImportError:
        pass

    if os.environ.get("_GOODWE_BOOTSTRAPPED") == "1":
        print(
            "Error: 'goodwe' Python library is required. Install via 'pip install goodwe' "
            "or run with '--auto-venv'.",
            file=sys.stderr,
        )
        sys.exit(1)

    script_path = Path(__file__).resolve()
    candidates = [
        script_path.parent / ".venv" / "bin" / "python3",
        script_path.parent.parent.parent / ".venv" / "bin" / "python3",
        _cache_dir / "goodwe-solar-venv" / "bin" / "python3",
        Path.home() / "Projects" / "goodwe-solar-dms" / ".venv" / "bin" / "python3",
    ]

    for cand in candidates:
        if cand.is_file() and os.access(cand, os.X_OK):
            try:
                chk = subprocess.run(
                    [str(cand), "-c", "import goodwe"],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    timeout=5,
                )
                if chk.returncode == 0:
                    os.environ["_GOODWE_BOOTSTRAPPED"] = "1"
                    os.execv(str(cand), [str(cand), *sys.argv])
            except Exception:
                continue

    auto_venv = ("--auto-venv" in sys.argv) or (os.environ.get("GOODWE_AUTO_VENV") == "1")
    if auto_venv:
        venv_dir = _cache_dir / "goodwe-solar-venv"
        venv_py = venv_dir / "bin" / "python3"
        venv_pip = venv_dir / "bin" / "pip"
        try:
            logger.info(f"Bootstrapping managed Python environment at {venv_dir}...")
            venv_dir.parent.mkdir(parents=True, exist_ok=True)
            if not venv_py.is_file():
                venv.create(str(venv_dir), with_pip=True)
            subprocess.run(
                [str(venv_pip), "install", "--quiet", "--upgrade", "goodwe"],
                check=True,
                timeout=180,
            )
            os.environ["_GOODWE_BOOTSTRAPPED"] = "1"
            os.execv(str(venv_py), [str(venv_py), *sys.argv])
        except Exception as e:
            logger.error(f"Automatic venv bootstrap failed: {e}")

    print(
        "Error: 'goodwe' library is required. Install via 'pip install goodwe', "
        "your distro package 'python-goodwe', or pass '--auto-venv'.",
        file=sys.stderr,
    )
    sys.exit(1)


_bootstrap_goodwe_env()
import goodwe  # noqa: E402


DEFAULT_HOST = os.environ.get("GOODWE_INVERTER_IP", "auto")
DEFAULT_PORT = int(os.environ.get("GOODWE_INVERTER_PORT", "502"))
DEFAULT_INTERVAL = float(os.environ.get("GOODWE_POLL_INTERVAL", "3.0"))
DEFAULT_SERIAL = os.environ.get("GOODWE_INVERTER_SERIAL", "").strip()
DEFAULT_MAC = os.environ.get("GOODWE_INVERTER_MAC", "").strip().lower()
STRICT_HOST = os.environ.get("GOODWE_STRICT_HOST", "").strip().lower() in ("1", "true", "yes")

DEFAULT_OUTPUT_FILE = os.environ.get("GOODWE_OUTPUT_FILE", str(_cache_dir / "goodwe_solar.json"))
HISTORY_FILE = os.environ.get("GOODWE_HISTORY_FILE", str(_cache_dir / "goodwe_solar_store.json"))
ENDPOINT_CACHE_FILE = os.environ.get("GOODWE_ENDPOINT_CACHE", str(_cache_dir / "goodwe_inverter_endpoint.json"))
LOCK_FILE = os.environ.get("GOODWE_LOCK_FILE", str(_cache_dir / "goodwe_poller.lock"))

_SKIP_IFACE_PREFIXES = (
    "lo", "docker", "br-", "virbr", "veth", "wg", "tun", "tap",
    "tailscale", "zt", "cni", "flannel", " cali", "podman", "vboxnet", "vmnet",
)

_LOCK_HANDLE = None


def acquire_single_instance_lock(lock_path=LOCK_FILE):
    """Acquire a non-blocking exclusive flock so duplicate daemons never collide."""
    global _LOCK_HANDLE
    p = Path(lock_path)
    p.parent.mkdir(parents=True, exist_ok=True)
    fh = open(p, "a+")
    try:
        fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        fh.close()
        return False
    fh.seek(0)
    fh.truncate()
    fh.write(f"{os.getpid()}\n")
    fh.flush()
    _LOCK_HANDLE = fh
    return True


def clean_val(val, default=0):
    if val is None or val == "":
        return default
    return val


def clean_model_name(inv):
    raw = str(getattr(inv, "model_name", "") or "")
    cleaned = raw.replace("\x00", "").replace("\u4757", "").replace("\u4d57", "").strip()
    if not cleaned or cleaned.lower() == "unknown":
        if isinstance(inv, (goodwe.ET, goodwe.ES)):
            return "GoodWe Hybrid"
        return "GoodWe Inverter"
    return cleaned


def normalize_mac(mac):
    if not mac:
        return ""
    s = mac.strip().lower().replace("-", ":")
    if re.fullmatch(r"([0-9a-f]{2}:){5}[0-9a-f]{2}", s):
        return s
    return ""


def _is_ignored_iface(iface):
    name = (iface or "").strip().lower()
    return any(name == p or name.startswith(p) for p in _SKIP_IFACE_PREFIXES)


def read_arp_neighbors():
    """Read active IPv4 -> MAC mappings from /proc/net/arp."""
    entries = []
    arp_path = Path("/proc/net/arp")
    if arp_path.exists():
        try:
            lines = arp_path.read_text().splitlines()[1:]
            for line in lines:
                parts = line.split()
                if len(parts) < 6:
                    continue
                ip_str, _hw_type, flags, mac_str, _mask, dev = parts[:6]
                if flags == "0x0" or mac_str == "00:00:00:00:00:00":
                    continue
                if _is_ignored_iface(dev):
                    continue
                mac_norm = normalize_mac(mac_str)
                if mac_norm:
                    entries.append((ip_str, mac_norm, dev))
        except Exception:
            pass
    return entries


def lookup_mac_for_ip(ip_str):
    for ip_cand, mac_cand, _dev in read_arp_neighbors():
        if ip_cand == ip_str:
            return mac_cand
    return ""


def detect_lan_subnets():
    """Detect active private LAN IPv4 /24 subnets, ordered with default-route interface first."""
    primary_ip = ""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("1.1.1.1", 80))
            primary_ip = s.getsockname()[0]
    except Exception:
        pass

    networks = []
    seen = set()

    def _add_ip_cidr(ip_str, prefix_len):
        try:
            addr = ipaddress.IPv4Address(ip_str)
            if addr.is_loopback or addr.is_link_local:
                return
            eff_prefix = max(int(prefix_len), 24)
            net = ipaddress.IPv4Network(f"{ip_str}/{eff_prefix}", strict=False)
            if str(net) not in seen:
                seen.add(str(net))
                networks.append((net, ip_str))
        except Exception:
            pass

    if primary_ip:
        _add_ip_cidr(primary_ip, 24)

    ip_bin = shutil.which("ip")
    if ip_bin:
        try:
            proc = subprocess.run(
                [ip_bin, "-4", "-j", "addr", "show", "up"],
                capture_output=True,
                text=True,
                timeout=3,
            )
            if proc.returncode == 0:
                ifaces = json.loads(proc.stdout)
                for iface in ifaces:
                    ifname = iface.get("ifname", "")
                    if _is_ignored_iface(ifname):
                        continue
                    for ainfo in iface.get("addr_info", []):
                        local = ainfo.get("local")
                        plen = ainfo.get("prefixlen", 24)
                        if local:
                            _add_ip_cidr(local, plen)
        except Exception:
            pass

    return networks


def load_endpoint_cache():
    p = Path(ENDPOINT_CACHE_FILE)
    if p.exists():
        try:
            with open(p, "r") as f:
                data = json.load(f)
                if isinstance(data, dict):
                    return data
        except Exception:
            pass
    return {}


def save_endpoint_cache(ip_str, port, inv, prev_cache=None):
    prev = prev_cache or {}
    mac = lookup_mac_for_ip(ip_str) or prev.get("mac", "")
    payload = {
        "ip": ip_str,
        "port": int(port),
        "family": type(inv).__name__,
        "serial": str(getattr(inv, "serial_number", "") or prev.get("serial", "")),
        "model": clean_model_name(inv),
        "mac": mac,
        "updated_at": int(time.time()),
    }
    try:
        write_atomic_json(ENDPOINT_CACHE_FILE, payload, compact=False)
    except Exception as e:
        logger.debug(f"Could not write endpoint cache: {e}")
    return payload


async def try_connect_inverter(ip_str, port, family=None, target_serial="", target_mac="", timeout=3, retries=1):
    """Attempt GoodWe handshake on ip_str:port and validate optional serial/MAC filters."""
    families_to_try = [family, None] if family else [None]
    for fam in families_to_try:
        try:
            inv = await goodwe.connect(ip_str, port=port, family=fam, timeout=timeout, retries=retries)
            serial = str(getattr(inv, "serial_number", "") or "")
            if target_serial and serial and serial.lower() != target_serial.lower():
                logger.info(f"Skipping inverter at {ip_str}:{port} (serial {serial} != {target_serial})")
                return None
            if target_mac:
                observed_mac = lookup_mac_for_ip(ip_str)
                if observed_mac and observed_mac != target_mac:
                    logger.info(f"Skipping inverter at {ip_str}:{port} (MAC {observed_mac} != {target_mac})")
                    return None
            return inv
        except Exception:
            continue
    return None


def _probe_udp_48899_broadcast(subnets, wait_sec=1.0):
    """Send legacy WIFIKIT-214028-READ broadcast to LAN broadcast addresses."""
    discovered_ips = []
    targets = set()
    for net, _self_ip in subnets:
        targets.add(str(net.broadcast_address))
    targets.add("255.255.255.255")

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
        sock.setblocking(False)
        for brd in targets:
            try:
                sock.sendto(b"WIFIKIT-214028-READ", (brd, 48899))
            except Exception:
                pass

        deadline = time.monotonic() + wait_sec
        while time.monotonic() < deadline:
            rem = max(0.05, deadline - time.monotonic())
            import select
            rlist, _, _ = select.select([sock], [], [], rem)
            if not rlist:
                break
            try:
                data, addr = sock.recvfrom(1024)
                text = data.decode("utf-8", errors="ignore").strip()
                first_field = text.split(",")[0].strip()
                cand_ip = first_field if re.fullmatch(r"\d+\.\d+\.\d+\.\d+", first_field) else addr[0]
                if cand_ip not in discovered_ips:
                    discovered_ips.append(cand_ip)
            except Exception:
                break
    finally:
        sock.close()
    return discovered_ips


async def _scan_tcp_open_hosts(ips, port, timeout=2.5, concurrency=128):
    """
    Probe candidate IPs on TCP 'port' using a valid Modbus/TCP read frame.
    Sending a real Modbus request (instead of closing an empty TCP socket) prevents
    GoodWe Wi-Fi/LAN 2.0 dongles from stalling their single TCP session slot.
    """
    sem = asyncio.Semaphore(concurrency)
    open_ips = []
    # Standard GoodWe Modbus/TCP read device info header (Unit 0xF7, FC 0x03, Reg 35000, Len 33)
    modbus_probe = bytes.fromhex("000100000006f70388b80021")

    async def _probe(ip_str):
        async with sem:
            writer = None
            try:
                reader, writer = await asyncio.wait_for(
                    asyncio.open_connection(ip_str, port),
                    timeout=timeout,
                )
                writer.write(modbus_probe)
                await writer.drain()
                try:
                    await asyncio.wait_for(reader.read(256), timeout=2.0)
                except Exception:
                    pass
                open_ips.append(ip_str)
            except Exception:
                pass
            finally:
                if writer is not None:
                    writer.close()
                    try:
                        await writer.wait_closed()
                    except Exception:
                        pass

    await asyncio.gather(*(_probe(ip) for ip in ips))
    return open_ips


async def _scan_udp_8899_hosts(ips, timeout=1.5, concurrency=64):
    """Fallback scan for older GoodWe inverters using UDP port 8899 AA55 discovery."""
    sem = asyncio.Semaphore(concurrency)
    matched = []

    async def _probe(ip_str):
        async with sem:
            try:
                proto = goodwe.UdpInverterProtocol(ip_str, goodwe.GOODWE_UDP_PORT, timeout, 0)
                resp = await goodwe.DISCOVERY_COMMAND.execute(proto)
                await proto.close()
                if resp is not None:
                    matched.append(ip_str)
            except Exception:
                pass

    await asyncio.gather(*(_probe(ip) for ip in ips))
    return matched


async def discover_inverter(
    hint_host="auto",
    port=DEFAULT_PORT,
    target_serial="",
    target_mac="",
    skip_hint=False,
):
    """
    4-tier GoodWe inverter auto-discovery:
      1. Explicit host hint (if provided) + persisted last-known endpoint cache
      2. Kernel ARP neighbor table (exact MAC match first, then active LAN neighbors)
      3. Directed subnet UDP 48899 broadcast (WIFIKIT-214028-READ)
      4. Concurrent primary LAN /24 TCP:502 scan (+ UDP:8899 fallback)
    Returns (inv, resolved_ip, resolved_port, updated_cache) or (None, None, None, cache).
    """
    cache = load_endpoint_cache()
    cached_ip = cache.get("ip", "")
    cached_port = int(cache.get("port", port) or port)
    cached_family = cache.get("family") or None
    known_mac = normalize_mac(target_mac) or normalize_mac(cache.get("mac", ""))
    preferred_serial = target_serial or cache.get("serial", "")

    ports_to_try = [port] if port == goodwe.GOODWE_UDP_PORT else [port, goodwe.GOODWE_UDP_PORT]
    tried = set()

    # Tier 1a: Explicit concrete host hint
    has_concrete_hint = bool(hint_host and hint_host.strip().lower() not in ("", "auto", "detect", "0.0.0.0"))
    if has_concrete_hint and not skip_hint:
        h = hint_host.strip()
        fam_hint = cached_family if h == cached_ip else None
        tried.add((h, port))
        inv = await try_connect_inverter(h, port, family=fam_hint, target_serial=target_serial, target_mac=target_mac)
        if inv:
            new_cache = save_endpoint_cache(h, port, inv, cache)
            return inv, h, port, new_cache

    # Tier 1b: Cached last-known working IP
    if cached_ip and (cached_ip, cached_port) not in tried:
        tried.add((cached_ip, cached_port))
        inv = await try_connect_inverter(
            cached_ip, cached_port, family=cached_family, target_serial=target_serial, target_mac=target_mac
        )
        if inv:
            logger.info(f"Reconnected via cached endpoint {cached_ip}:{cached_port}")
            new_cache = save_endpoint_cache(cached_ip, cached_port, inv, cache)
            return inv, cached_ip, cached_port, new_cache

    # Tier 2: Kernel ARP table (exact MAC match first, then active neighbors)
    arp_entries = read_arp_neighbors()
    if known_mac:
        for arp_ip, arp_mac, _dev in arp_entries:
            if arp_mac == known_mac:
                for p in ports_to_try:
                    if (arp_ip, p) in tried:
                        continue
                    tried.add((arp_ip, p))
                    logger.info(f"Found inverter MAC {known_mac} at {arp_ip} in ARP table; probing port {p}...")
                    inv = await try_connect_inverter(
                        arp_ip, p, family=cached_family, target_serial=target_serial, target_mac=target_mac
                    )
                    if inv:
                        new_cache = save_endpoint_cache(arp_ip, p, inv, cache)
                        return inv, arp_ip, p, new_cache

    neighbor_ips = [ip_s for ip_s, _m, _d in arp_entries if (ip_s, port) not in tried]
    if neighbor_ips:
        open_neighbors = await _scan_tcp_open_hosts(neighbor_ips, port, timeout=2.5, concurrency=32)
        for cand_ip in open_neighbors:
            tried.add((cand_ip, port))
            inv = await try_connect_inverter(
                cand_ip, port, family=cached_family, target_serial=target_serial, target_mac=target_mac
            )
            if inv:
                logger.info(f"Auto-discovered inverter among active ARP neighbors at {cand_ip}:{port}")
                new_cache = save_endpoint_cache(cand_ip, port, inv, cache)
                return inv, cand_ip, port, new_cache

    # Tier 3: Legacy WIFIKIT UDP 48899 subnet broadcast
    subnets = detect_lan_subnets()
    loop = asyncio.get_running_loop()
    bcast_ips = await loop.run_in_executor(None, _probe_udp_48899_broadcast, subnets, 0.9)
    for cand_ip in bcast_ips:
        for p in ports_to_try:
            if (cand_ip, p) in tried:
                continue
            tried.add((cand_ip, p))
            inv = await try_connect_inverter(
                cand_ip, p, family=cached_family, target_serial=target_serial, target_mac=target_mac
            )
            if inv:
                logger.info(f"Auto-discovered inverter via UDP broadcast at {cand_ip}:{p}")
                new_cache = save_endpoint_cache(cand_ip, p, inv, cache)
                return inv, cand_ip, p, new_cache

    # Tier 4: Full primary LAN /24 scan (TCP Modbus port 502 pre-filter, then UDP 8899 fallback)
    for net, self_ip in subnets:
        host_ips = [str(h) for h in net.hosts() if str(h) != self_ip]
        logger.info(f"Scanning subnet {net} ({len(host_ips)} hosts) on TCP port {port}...")
        open_ips = await _scan_tcp_open_hosts(host_ips, port, timeout=2.5, concurrency=128)

        fallback_match = None
        for cand_ip in open_ips:
            if (cand_ip, port) in tried:
                continue
            tried.add((cand_ip, port))
            inv = await try_connect_inverter(
                cand_ip, port, family=cached_family, target_serial=target_serial, target_mac=target_mac
            )
            if inv:
                serial = str(getattr(inv, "serial_number", "") or "")
                if not preferred_serial or serial == preferred_serial:
                    logger.info(f"Auto-discovered GoodWe inverter at {cand_ip}:{port} (S/N: {serial})")
                    new_cache = save_endpoint_cache(cand_ip, port, inv, cache)
                    return inv, cand_ip, port, new_cache
                if fallback_match is None:
                    fallback_match = (inv, cand_ip, port)

        if fallback_match is not None:
            inv, cand_ip, found_port = fallback_match
            logger.info(f"Auto-discovered GoodWe inverter at {cand_ip}:{found_port} (S/N: {inv.serial_number})")
            new_cache = save_endpoint_cache(cand_ip, found_port, inv, cache)
            return inv, cand_ip, found_port, new_cache

        if port != goodwe.GOODWE_UDP_PORT:
            udp_ips = await _scan_udp_8899_hosts(host_ips, timeout=1.5, concurrency=64)
            for cand_ip in udp_ips:
                if (cand_ip, goodwe.GOODWE_UDP_PORT) in tried:
                    continue
                tried.add((cand_ip, goodwe.GOODWE_UDP_PORT))
                inv = await try_connect_inverter(
                    cand_ip,
                    goodwe.GOODWE_UDP_PORT,
                    family=cached_family,
                    target_serial=target_serial,
                    target_mac=target_mac,
                )
                if inv:
                    logger.info(
                        f"Auto-discovered GoodWe inverter via UDP {goodwe.GOODWE_UDP_PORT} at {cand_ip} "
                        f"(S/N: {inv.serial_number})"
                    )
                    new_cache = save_endpoint_cache(cand_ip, goodwe.GOODWE_UDP_PORT, inv, cache)
                    return inv, cand_ip, goodwe.GOODWE_UDP_PORT, new_cache

    return None, None, None, cache


def maybe_upgrade_legacy_user_service(old_host):
    """
    If ~/.config/systemd/user/goodwe-solar.service has a stale hardcoded '--host <old_ip>'
    or 'GOODWE_INVERTER_IP=<old_ip>', automatically update it to '--host auto' and daemon-reload
    so future boots/restarts never revert to the stale IP.
    """
    if not old_host or old_host.lower() == "auto":
        return
    unit_path = Path.home() / ".config" / "systemd" / "user" / "goodwe-solar.service"
    if not unit_path.is_file():
        return
    try:
        content = unit_path.read_text()
        updated = content
        updated = re.sub(rf"(--host\s+){re.escape(old_host)}\b", r"\1auto", updated)
        updated = re.sub(rf"(GOODWE_INVERTER_IP=){re.escape(old_host)}\b", r"\1auto", updated)
        if updated != content:
            unit_path.write_text(updated)
            systemctl = shutil.which("systemctl")
            if systemctl:
                subprocess.run([systemctl, "--user", "daemon-reload"], capture_output=True, timeout=5)
            logger.info(f"Updated {unit_path} from hardcoded host '{old_host}' to 'auto'.")
    except Exception as e:
        logger.debug(f"Could not auto-update systemd user unit: {e}")


def install_systemd_user_service(host, port, interval, output_file):
    """Install/update and start ~/.config/systemd/user/goodwe-solar.service."""
    unit_dir = Path.home() / ".config" / "systemd" / "user"
    unit_dir.mkdir(parents=True, exist_ok=True)
    unit_path = unit_dir / "goodwe-solar.service"

    py_exec = Path(sys.executable).resolve()
    script_path = Path(__file__).resolve()
    work_dir = script_path.parent
    eff_host = host if (host and host.strip()) else "auto"

    cmd_parts = [
        str(py_exec),
        str(script_path),
        "--host", eff_host,
        "--port", str(port),
        "--interval", str(interval),
    ]
    if output_file != DEFAULT_OUTPUT_FILE:
        cmd_parts.extend(["--output", str(output_file)])

    unit_text = (
        "[Unit]\n"
        "Description=GoodWe Solar Inverter Local Poller Daemon\n"
        "After=network-online.target\n"
        "Wants=network-online.target\n\n"
        "[Service]\n"
        "Type=simple\n"
        f"WorkingDirectory={work_dir}\n"
        f"ExecStart={' '.join(cmd_parts)}\n"
        "Restart=always\n"
        "RestartSec=5s\n\n"
        "[Install]\n"
        "WantedBy=default.target\n"
    )
    unit_path.write_text(unit_text)
    logger.info(f"Wrote systemd user service: {unit_path}")

    systemctl = shutil.which("systemctl")
    if systemctl:
        subprocess.run([systemctl, "--user", "daemon-reload"], check=True)
        subprocess.run([systemctl, "--user", "enable", "--now", "goodwe-solar.service"], check=True)
        subprocess.run([systemctl, "--user", "restart", "goodwe-solar.service"], check=True)
        logger.info("Enabled and started goodwe-solar.service")


def load_history(legacy_ui_history_path=None):
    """Load persistent daily history and power samples, migrating legacy history if needed."""
    p = Path(HISTORY_FILE)
    if p.exists():
        try:
            with open(p, "r") as f:
                data = json.load(f)
                if isinstance(data, dict) and ("days" in data or "today_samples" in data):
                    return data
        except Exception:
            pass

    # Seamless migration from legacy v1.0/v1.1 poller where raw 'days' lived in goodwe_solar_history.json
    cand_legacy = Path(legacy_ui_history_path) if legacy_ui_history_path else (_cache_dir / "goodwe_solar_history.json")
    if cand_legacy.exists():
        try:
            with open(cand_legacy, "r") as f:
                legacy = json.load(f)
                if isinstance(legacy, dict) and isinstance(legacy.get("days"), dict):
                    migrated = {
                        "days": legacy.get("days", {}),
                        "today_samples": legacy.get("today_samples", []),
                    }
                    save_history(migrated)
                    logger.info(f"Migrated {len(migrated['days'])} historical days into {p}")
                    return migrated
        except Exception:
            pass

    return {
        "days": {},
        "today_samples": [],
    }


def save_history(history):
    """Save persistent history atomically."""
    dest_path = Path(HISTORY_FILE)
    dest_path.parent.mkdir(parents=True, exist_ok=True)
    temp_file = tempfile.NamedTemporaryFile("w", dir=dest_path.parent, delete=False)
    try:
        json.dump(history, temp_file, indent=2)
        temp_file.flush()
        os.fsync(temp_file.fileno())
        temp_file.close()
        os.replace(temp_file.name, dest_path)
    except Exception as e:
        if os.path.exists(temp_file.name):
            os.remove(temp_file.name)
        logger.warning(f"Could not save history: {e}")


def update_history(history, today_str, time_str, ppv, pgrid, house_load, battery_soc, battery_power, e_day, e_day_exp, e_load_day):
    """Record day totals and downsampled intra-day time points."""
    days = history.setdefault("days", {})
    day_entry = days.setdefault(today_str, {
        "pv_kwh": 0.0,
        "exp_kwh": 0.0,
        "load_kwh": 0.0,
        "peak_pv_w": 0
    })
    day_entry["pv_kwh"] = round(max(day_entry["pv_kwh"], float(e_day)), 2)
    day_entry["exp_kwh"] = round(max(day_entry["exp_kwh"], float(e_day_exp)), 2)
    day_entry["load_kwh"] = round(max(day_entry["load_kwh"], float(e_load_day)), 2)
    day_entry["peak_pv_w"] = max(day_entry["peak_pv_w"], int(ppv))

    if len(days) > 30:
        sorted_keys = sorted(days.keys())
        for old_k in sorted_keys[:-30]:
            del days[old_k]

    samples = history.setdefault("today_samples", [])
    now_ts = int(time.time())

    should_add = False
    if not samples:
        should_add = True
    else:
        last_s = samples[-1]
        if last_s.get("day") != today_str:
            samples.clear()
            should_add = True
        elif now_ts - last_s.get("ts", 0) >= 60:
            should_add = True

    if should_add:
        samples.append({
            "day": today_str,
            "ts": now_ts,
            "time": time_str,
            "pv_w": int(ppv),
            "load_w": int(house_load),
            "grid_w": int(pgrid),
            "bat_w": int(battery_power),
            "soc": int(battery_soc)
        })
        if len(samples) > 1440:
            samples.pop(0)

    return should_add


def parse_inverter_data(inv, runtime, history, inverter_ip="", inverter_port=DEFAULT_PORT):
    """Normalize raw sensor dictionary into a clean, UI-ready payload."""
    ppv = clean_val(runtime.get("ppv") or runtime.get("ppv_total") or runtime.get("ppv1"), 0)
    ppv1 = clean_val(runtime.get("ppv1"), 0)
    ppv2 = clean_val(runtime.get("ppv2"), 0)

    # In GoodWe Modbus: pbattery1 is negative when charging, positive when discharging.
    # UI convention: positive indicates charging, negative indicates discharging.
    raw_pbattery = clean_val(runtime.get("pbattery1"), 0)
    bat_charge_w = int(abs(raw_pbattery)) if raw_pbattery < 0 else 0
    bat_discharge_w = int(raw_pbattery) if raw_pbattery > 0 else 0
    signed_battery_power_w = bat_charge_w if bat_charge_w > 0 else (-bat_discharge_w)

    battery_soc = clean_val(runtime.get("battery_soc"), 0)
    battery_soh = clean_val(runtime.get("battery_soh"), 100)
    battery_mode_label = str(runtime.get("battery_mode_label") or "Idle").strip()
    battery_temp = clean_val(runtime.get("battery_temperature"), 0.0)
    vbattery = clean_val(runtime.get("vbattery1"), 0.0)
    ibattery = clean_val(runtime.get("ibattery1"), 0.0)

    # Grid metrics: positive indicates export to grid, negative indicates import from grid.
    active_power = clean_val(runtime.get("active_power"), None)
    if active_power is not None:
        signed_grid_w = int(active_power)
    else:
        raw_pgrid = clean_val(runtime.get("pgrid"), 0)
        signed_grid_w = int(raw_pgrid)

    grid_export_w = signed_grid_w if signed_grid_w > 0 else 0
    grid_import_w = abs(signed_grid_w) if signed_grid_w < 0 else 0

    grid_mode_label = str(runtime.get("grid_mode_label") or "Connected to grid").strip()
    vgrid = clean_val(runtime.get("vgrid"), 0.0)
    fgrid = clean_val(runtime.get("fgrid"), 50.0)

    house_consumption = clean_val(runtime.get("house_consumption") or runtime.get("load_ptotal") or runtime.get("load_p1"), 0)
    backup_ptotal = clean_val(runtime.get("backup_ptotal"), 0)

    e_day = clean_val(runtime.get("e_day"), 0.0)
    e_total = clean_val(runtime.get("e_total"), 0.0)
    e_day_exp = clean_val(runtime.get("e_day_exp"), 0.0)
    e_day_imp = clean_val(runtime.get("e_day_imp"), 0.0)
    e_bat_charge_day = clean_val(runtime.get("e_bat_charge_day"), 0.0)
    e_bat_discharge_day = clean_val(runtime.get("e_bat_discharge_day"), 0.0)
    e_load_day = clean_val(runtime.get("e_load_day"), 0.0)

    error_codes = clean_val(runtime.get("error_codes"), 0)
    errors_str = str(runtime.get("errors") or "").strip()
    warning_code = clean_val(runtime.get("warning_code"), 0)
    battery_error = str(runtime.get("battery_error") or "").strip()
    battery_warning = str(runtime.get("battery_warning") or "").strip()

    has_fault = bool(error_codes != 0 or errors_str or battery_error)
    has_warning = bool(warning_code != 0 or battery_warning)

    fault_messages = []
    if errors_str:
        fault_messages.append(errors_str)
    if error_codes != 0 and not errors_str:
        fault_messages.append(f"Inverter Error Code: {error_codes}")
    if battery_error:
        fault_messages.append(f"Battery: {battery_error}")
    if battery_warning:
        fault_messages.append(f"Battery Warn: {battery_warning}")

    work_mode_label = str(runtime.get("work_mode_label") or "Normal").strip()
    temp_air = clean_val(runtime.get("temperature_air"), 0.0)
    temp_inverter = clean_val(runtime.get("temperature"), 0.0)

    now_t = time.localtime()
    today_str = time.strftime("%Y-%m-%d", now_t)
    time_str = time.strftime("%H:%M", now_t)

    sample_added = update_history(
        history, today_str, time_str, ppv, signed_grid_w, house_consumption,
        battery_soc, signed_battery_power_w, e_day, e_day_exp, e_load_day
    )

    status_data = {
        "online": True,
        "timestamp": int(time.time()),
        "last_updated": time.strftime("%Y-%m-%d %H:%M:%S"),
        "inverter_ip": inverter_ip,
        "inverter_port": int(inverter_port),
        "model": clean_model_name(inv),
        "serial": str(inv.serial_number or ""),
        "firmware": str(inv.firmware or ""),
        "work_mode": work_mode_label,

        "pv_power_w": int(ppv),
        "pv1_power_w": int(ppv1),
        "pv2_power_w": int(ppv2),
        "battery_power_w": signed_battery_power_w,
        "battery_charge_w": bat_charge_w,
        "battery_discharge_w": bat_discharge_w,
        "house_consumption_w": int(house_consumption),
        "grid_power_w": signed_grid_w,
        "grid_export_w": grid_export_w,
        "grid_import_w": grid_import_w,
        "backup_power_w": int(backup_ptotal),

        "battery_soc": int(battery_soc),
        "battery_soh": int(battery_soh),
        "battery_mode": battery_mode_label,
        "battery_voltage": round(float(vbattery), 1),
        "battery_current": round(float(ibattery), 1),
        "battery_temp": round(float(battery_temp), 1),

        "grid_voltage": round(float(vgrid), 1),
        "grid_frequency": round(float(fgrid), 2),
        "grid_mode": grid_mode_label,

        "temp_air": round(float(temp_air), 1),
        "temp_inverter": round(float(temp_inverter), 1),

        "e_day_pv_kwh": round(float(e_day), 2),
        "e_total_pv_kwh": round(float(e_total), 1),
        "e_day_exp_kwh": round(float(e_day_exp), 2),
        "e_day_imp_kwh": round(float(e_day_imp), 2),
        "e_day_load_kwh": round(float(e_load_day), 2),
        "e_day_charge_kwh": round(float(e_bat_charge_day), 2),
        "e_day_discharge_kwh": round(float(e_bat_discharge_day), 2),

        "has_fault": has_fault,
        "has_warning": has_warning,
        "error_codes": int(error_codes),
        "warning_code": int(warning_code),
        "fault_summary": ", ".join(fault_messages) if fault_messages else "System Normal",
        "fault_messages": fault_messages,
    }
    return status_data, sample_added


def write_atomic_json(filepath, data, compact=True):
    """Write JSON file atomically to prevent reading half-written files."""
    dest_path = Path(filepath)
    dest_path.parent.mkdir(parents=True, exist_ok=True)
    temp_file = tempfile.NamedTemporaryFile("w", dir=dest_path.parent, delete=False)
    try:
        if compact:
            json.dump(data, temp_file, separators=(",", ":"))
        else:
            json.dump(data, temp_file, indent=2)
        temp_file.flush()
        os.fsync(temp_file.fileno())
        temp_file.close()
        os.replace(temp_file.name, dest_path)
    except Exception as e:
        if os.path.exists(temp_file.name):
            os.remove(temp_file.name)
        raise e


def export_history_payload(history):
    """Format history time-series and recent days for the UI."""
    today_samples = history.get("today_samples", [])
    days_dict = history.get("days", {})
    recent_days = []
    for d in sorted(days_dict.keys())[-7:]:
        item = days_dict[d].copy()
        item["date"] = d
        item["day_name"] = time.strftime("%a", time.strptime(d, "%Y-%m-%d"))
        recent_days.append(item)

    return {
        "timestamp": int(time.time()),
        "history_pv": [s.get("pv_w", 0) for s in today_samples],
        "history_load": [s.get("load_w", 0) for s in today_samples],
        "history_grid": [s.get("grid_w", 0) for s in today_samples],
        "history_soc": [s.get("soc", 0) for s in today_samples],
        "history_battery": [s.get("bat_w", 0) for s in today_samples],
        "history_times": [s.get("time", "") for s in today_samples],
        "recent_days": recent_days,
    }


def write_offline_status(dest_path, message="Inverter Unreachable", inverter_ip=""):
    """Write an offline status snapshot so UI immediately reflects disconnection."""
    data = {
        "online": False,
        "timestamp": int(time.time()),
        "last_updated": time.strftime("%Y-%m-%d %H:%M:%S"),
        "inverter_ip": inverter_ip,
        "has_fault": True,
        "fault_summary": message,
        "fault_messages": [message],
        "pv_power_w": 0,
        "battery_power_w": 0,
        "battery_charge_w": 0,
        "battery_discharge_w": 0,
        "grid_power_w": 0,
        "grid_export_w": 0,
        "grid_import_w": 0,
        "house_consumption_w": 0,
    }
    try:
        write_atomic_json(dest_path, data)
    except Exception as e:
        logger.warning(f"Failed to write offline state: {e}")


async def run_poller(host, port, interval, output_file, target_serial="", target_mac="", strict_host=False):
    dest_path = Path(output_file)
    history_out_path = dest_path.parent / "goodwe_solar_history.json"
    history = load_history(legacy_ui_history_path=history_out_path)
    last_hist_save = 0.0

    is_auto_mode = (not host) or (host.strip().lower() in ("auto", "detect", "0.0.0.0"))
    active_host = "" if is_auto_mode else host.strip()
    active_port = int(port)
    active_family = load_endpoint_cache().get("family") or None
    consecutive_conn_failures = 0

    while True:
        inv = None
        try:
            # Direct connect when we have a working active_host and haven't failed repeatedly
            if active_host and (strict_host or consecutive_conn_failures < 2):
                logger.info(f"Connecting to GoodWe inverter at {active_host}:{active_port}...")
                inv = await try_connect_inverter(
                    active_host,
                    active_port,
                    family=active_family,
                    target_serial=target_serial,
                    target_mac=target_mac,
                    timeout=3,
                    retries=2,
                )
                if inv is None:
                    raise goodwe.InverterError(f"No valid response from {active_host}:{active_port}")
                cache = save_endpoint_cache(active_host, active_port, inv, load_endpoint_cache())
                active_family = cache.get("family") or active_family
            else:
                if not strict_host:
                    if active_host and consecutive_conn_failures >= 2:
                        logger.warning(
                            f"Host {active_host}:{active_port} unreachable ({consecutive_conn_failures} attempts); "
                            "triggering LAN auto-discovery..."
                        )
                    else:
                        logger.info("Starting GoodWe inverter LAN auto-discovery...")

                    # Try fast cached reconnect before writing offline "Searching LAN..." status
                    cache_prev = load_endpoint_cache()
                    cached_ip = cache_prev.get("ip", "")
                    cached_port = int(cache_prev.get("port", port) or port)
                    cached_fam = cache_prev.get("family") or None
                    if cached_ip and (cached_ip != host.strip() or is_auto_mode):
                        inv = await try_connect_inverter(
                            cached_ip,
                            cached_port,
                            family=cached_fam,
                            target_serial=target_serial,
                            target_mac=target_mac,
                            timeout=3,
                            retries=2,
                        )
                        if inv is not None:
                            found_ip, found_port = cached_ip, cached_port
                            cache = save_endpoint_cache(found_ip, found_port, inv, cache_prev)

                    if inv is None:
                        write_offline_status(dest_path, "Searching LAN for GoodWe inverter...", active_host)
                        inv, found_ip, found_port, cache = await discover_inverter(
                            hint_host=host,
                            port=port,
                            target_serial=target_serial,
                            target_mac=target_mac,
                            skip_hint=(consecutive_conn_failures >= 2),
                        )
                    if inv is None:
                        raise goodwe.InverterError("No GoodWe inverter discovered on local network")

                    if not is_auto_mode and host.strip() != found_ip:
                        logger.info(f"Inverter IP changed: {host.strip()} -> {found_ip}")
                        maybe_upgrade_legacy_user_service(host.strip())
                        is_auto_mode = True
                        host = "auto"

                    active_host = found_ip
                    active_port = found_port
                    active_family = cache.get("family") or None

            # Ensure generous retries/timeout on the connected protocol for high-RTT Wi-Fi dongles
            if hasattr(inv, "_protocol") and inv._protocol is not None:
                inv._protocol.timeout = 3
                inv._protocol.retries = 3

            consecutive_conn_failures = 0
            logger.info(
                f"Connected to inverter: {clean_model_name(inv)} "
                f"(Serial: {inv.serial_number}) at {active_host}:{active_port}"
            )

            consecutive_read_errors = 0
            while True:
                try:
                    # 12s ceiling accommodates 4 register blocks x retries over ~1s Wi-Fi RTT
                    runtime = await asyncio.wait_for(inv.read_runtime_data(), timeout=12.0)
                    consecutive_read_errors = 0

                    data, sample_added = parse_inverter_data(
                        inv, runtime, history, inverter_ip=active_host, inverter_port=active_port
                    )
                    write_atomic_json(dest_path, data)

                    now_cur = time.time()
                    if sample_added or (now_cur - last_hist_save >= 60):
                        save_history(history)
                        write_atomic_json(history_out_path, export_history_payload(history))
                        last_hist_save = now_cur

                except asyncio.TimeoutError:
                    consecutive_read_errors += 1
                    logger.warning(f"Read runtime data timeout ({consecutive_read_errors}/3) at {active_host}")
                    if consecutive_read_errors >= 3:
                        write_offline_status(dest_path, "Inverter Read Timeout — Reconnecting...", active_host)
                        consecutive_conn_failures = 2  # Trigger discovery check immediately if IP moved
                        break
                except Exception as e:
                    consecutive_read_errors += 1
                    logger.warning(f"Error reading inverter runtime ({consecutive_read_errors}/3): {e}")
                    if consecutive_read_errors >= 3:
                        write_offline_status(dest_path, f"Runtime Read Error: {e}", active_host)
                        consecutive_conn_failures = 2
                        break

                await asyncio.sleep(interval)

        except Exception as conn_err:
            consecutive_conn_failures += 1
            retry_delay = 5 if consecutive_conn_failures < 3 else 10
            logger.error(f"Inverter connection error: {conn_err}. Retrying in {retry_delay} seconds...")
            write_offline_status(dest_path, f"Connection Failed: {conn_err}", active_host)
            await asyncio.sleep(retry_delay)


def main():
    parser = argparse.ArgumentParser(description="GoodWe Solar Modbus/UDP Poller with Auto-Discovery")
    parser.add_argument(
        "--host",
        default=DEFAULT_HOST,
        help=f"Inverter IP address or 'auto' for LAN auto-discovery (default: {DEFAULT_HOST})",
    )
    parser.add_argument("--port", type=int, default=DEFAULT_PORT, help=f"Modbus/UDP port (default: {DEFAULT_PORT})")
    parser.add_argument(
        "--interval", type=float, default=DEFAULT_INTERVAL, help=f"Poll interval in seconds (default: {DEFAULT_INTERVAL})"
    )
    parser.add_argument("--output", default=DEFAULT_OUTPUT_FILE, help=f"Output JSON path (default: {DEFAULT_OUTPUT_FILE})")
    parser.add_argument("--serial", default=DEFAULT_SERIAL, help="Optional GoodWe serial number filter")
    parser.add_argument("--mac", default=DEFAULT_MAC, help="Optional inverter MAC address filter (e.g. b4:bf:e9:xx:xx:xx)")
    parser.add_argument(
        "--strict-host",
        action="store_true",
        default=STRICT_HOST,
        help="Disable fallback LAN auto-discovery when --host is unreachable",
    )
    parser.add_argument(
        "--auto-venv",
        action="store_true",
        help="Automatically create ~/.cache/goodwe-solar-venv and install 'goodwe' if missing",
    )
    parser.add_argument(
        "--install-service",
        action="store_true",
        help="Install/update and enable ~/.config/systemd/user/goodwe-solar.service with auto-discovery",
    )
    parser.add_argument("--discover", action="store_true", help="Discover inverter IP on LAN, print JSON, and exit")
    parser.add_argument("--once", action="store_true", help="Fetch telemetry once and exit")

    args = parser.parse_args()

    if args.install_service:
        install_systemd_user_service(args.host, args.port, args.interval, args.output)
        return

    if args.discover:
        async def _do_discover():
            inv, ip_str, found_port, cache = await discover_inverter(
                hint_host=args.host,
                port=args.port,
                target_serial=args.serial,
                target_mac=args.mac,
            )
            if not inv:
                print(json.dumps({"found": False}, indent=2))
                sys.exit(1)
            print(json.dumps({"found": True, **cache}, indent=2))
        asyncio.run(_do_discover())
        return

    if args.once:
        async def _once():
            dest_path = Path(args.output)
            history_out = dest_path.parent / "goodwe_solar_history.json"
            history = load_history(legacy_ui_history_path=history_out)
            inv, ip_str, found_port, _cache = await discover_inverter(
                hint_host=args.host,
                port=args.port,
                target_serial=args.serial,
                target_mac=args.mac,
            )
            if not inv:
                raise goodwe.InverterError("Unable to locate or connect to GoodWe inverter on LAN")
            runtime = await asyncio.wait_for(inv.read_runtime_data(), timeout=8.0)
            data, _sample_added = parse_inverter_data(
                inv, runtime, history, inverter_ip=ip_str, inverter_port=found_port
            )
            save_history(history)
            write_atomic_json(args.output, data)
            write_atomic_json(history_out, export_history_payload(history))
            print(json.dumps(data, indent=2))
        asyncio.run(_once())
        return

    if not acquire_single_instance_lock():
        logger.info("Another GoodWe poller instance is already running; exiting cleanly.")
        return

    try:
        asyncio.run(
            run_poller(
                args.host,
                args.port,
                args.interval,
                args.output,
                target_serial=args.serial,
                target_mac=args.mac,
                strict_host=args.strict_host,
            )
        )
    except KeyboardInterrupt:
        logger.info("Poller stopped by user.")


if __name__ == "__main__":
    main()
