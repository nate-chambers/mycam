"""Restrict MyCam to loopback and one iOS node on the PC's Wi-Fi network."""
import asyncio
import ipaddress
import json
import os
from pathlib import Path
import subprocess
import time

import psutil

PORT = 9443
HOST = f"127.0.0.1:{PORT}"
PC = f"http://{HOST}"
HOME = Path(os.environ["LOCALAPPDATA"]) / "MyCam"
PAIR = HOME / "phone.txt"
TAILSCALE = Path(os.environ["ProgramFiles"]) / "Tailscale" / "tailscale.exe"


def command(*args):
    result = subprocess.run([TAILSCALE, *args], encoding="utf8", capture_output=True,
                            timeout=8, creationflags=subprocess.CREATE_NO_WINDOW)
    if result.returncode:
        raise RuntimeError(result.stderr.strip() or "Start Tailscale and sign in on this PC.")
    return json.loads(result.stdout)


def ios_peers(status):
    return {peer["ID"]: peer for peer in status.get("Peer", {}).values()
            if peer.get("OS") == "iOS" and not peer.get("Expired")}


def load_phone(status):
    peers = ios_peers(status)
    if PAIR.exists():
        node = PAIR.read_text().strip()
        if node in peers:
            return node
    elif len(peers) == 1:
        node = next(iter(peers))
        PAIR.write_text(node)
        return node
    raise RuntimeError("Connect your iPhone to Tailscale, then run Pair iPhone.cmd in the MyCam folder.")


def pair():
    peers = ios_peers(command("status", "--json"))
    if not peers:
        raise RuntimeError("Connect your iPhone to the same Tailscale account first.")
    options = list(peers.values())
    for i, peer in enumerate(options, 1):
        print(f"{i}. {peer['HostName']}  {peer['TailscaleIPs'][0]}  "
              f"({'online' if peer.get('Online') else 'offline'})")
    choice = input("Enter the number for your iPhone, or press Enter to cancel: ")
    if choice.isdecimal() and 1 <= int(choice) <= len(options):
        PAIR.write_text(options[int(choice) - 1]["ID"])
        print("Paired. Quit and relaunch MyCam to use this iPhone.")


def wifi_networks():
    for name, interfaces in psutil.net_if_addrs().items():
        if name != "Wi-Fi":
            continue
        for interface in interfaces:
            if interface.netmask:
                address = interface.address.split("%")[0]
                try:
                    yield ipaddress.ip_interface(f"{address}/{interface.netmask}").network
                except ValueError:
                    continue


def same_wifi(endpoint, networks):
    # CurAddr is the direct WireGuard endpoint (ip:port), not the 100.x address.
    # Missing endpoints, relays, our public NAT address and VPN adapters fail closed.
    try:
        address = ipaddress.ip_address(endpoint.rsplit(":", 1)[0].strip("[]").split("%")[0])
    except (ValueError, AttributeError):
        return False
    return any(address in network for network in networks)


class LocalOnly:
    """USB needs only the local PC viewer."""
    url = host = ""
    process = None

    def role(self, headers):
        if headers.get("Host") == HOST and not any(
            key.lower().startswith(("x-forwarded-", "tailscale-")) for key in headers
        ):
            return "pc"
        return None

    def close(self):
        pass


class Network:
    @classmethod
    def start(cls):
        network = cls()
        try:
            network.serve()
        except Exception:
            network.close()
            raise
        return network

    def __init__(self):
        status = command("status", "--json")
        if status.get("BackendState") != "Running":
            raise RuntimeError("Turn on Tailscale on this PC and relaunch MyCam.")
        self.node = load_phone(status)
        self.ips = set(ios_peers(status)[self.node]["TailscaleIPs"])
        self.host = status["Self"]["DNSName"].rstrip(".").lower() + f":{PORT}"
        self.url = f"https://{self.host}"
        self.process = None
        self.checked = 0
        self.local = False
        self.lock = asyncio.Lock()

    def role(self, headers):
        if headers.get("Tailscale-Funnel-Request") is not None:
            return None
        if any(k.lower().startswith(("x-forwarded-", "tailscale-")) for k in headers):
            if (headers.get("X-Forwarded-Proto") == "https"
                    and headers.get("X-Forwarded-Host", "").lower() == self.host
                    and headers.get("X-Forwarded-For") in self.ips):
                return "phone"
            return None
        if headers.get("Host") == HOST:
            return "pc"
        return None

    def check_path(self):
        status = command("status", "--json")
        device = ios_peers(status).get(self.node)
        return bool(device and set(device["TailscaleIPs"]) == self.ips and
                    same_wifi(device.get("CurAddr"), wifi_networks()))

    async def on_wifi(self):
        async with self.lock:
            if time.monotonic() - self.checked >= (2 if self.local else 0.65):
                try:
                    self.local = await asyncio.to_thread(self.check_path)
                except (OSError, RuntimeError, ValueError, subprocess.TimeoutExpired):
                    self.local = False
                self.checked = time.monotonic()
            return self.local

    def serve(self):
        # Foreground Serve is scoped to this child. Never reset or edit other routes.
        config = command("serve", "status", "--json") or {}
        routes = [config, *(config.get("Foreground") or {}).values()]
        if any(str(PORT) in (route.get("TCP") or {}) or (route.get("AllowFunnel") or {}).get(self.host)
               for route in routes):
            raise RuntimeError(f"Tailscale port {PORT} is already in use. No routes were changed.")
        self.process = subprocess.Popen(
            [TAILSCALE, "serve", "--https", str(PORT), "--yes", PC],
            stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
            encoding="utf8", creationflags=subprocess.CREATE_NO_WINDOW)
        try:
            self.process.wait(timeout=0.8)
        except subprocess.TimeoutExpired:
            return
        raise RuntimeError(self.process.stderr.read().strip() or "Tailscale Serve did not start.")

    def close(self):
        if self.process and self.process.poll() is None:
            self.process.terminate()
            self.process.wait(timeout=5)
