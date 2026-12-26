import re
import socket
import time
from zeroconf import IPVersion, ServiceBrowser, ServiceInfo, ServiceListener, Zeroconf
from zeroconf.asyncio import AsyncZeroconf

from security import SecurityManager

SERVICE_TYPE = "_allconnect._tcp.local."
DEFAULT_WS_PORT = 8765


def _is_virtual_iface(name_lower: str) -> bool:
    virtual_markers = (
        "vethernet",
        "wsl",
        "hyper-v",
        "vmware",
        "virtualbox",
        "vbox",
        "docker",
        "bluetooth",
        "npcap",
        "tailscale",
        "zerotier",
        "hamachi",
        "loopback",
        "teredo",
        "isatap",
    )
    return any(m in name_lower for m in virtual_markers)


def get_local_ip() -> str:
    """ Wi-Fi / Hotspot / LAN IPv4 ."""
    try:
        import psutil

        stats = psutil.net_if_stats()
        addrs = psutil.net_if_addrs()
        candidates: list[tuple[int, str]] = []
        for if_name, if_addrs in addrs.items():
            st = stats.get(if_name)
            if st is not None and not st.isup:
                continue
            low = if_name.lower()
            if _is_virtual_iface(low):
                continue
            for addr in if_addrs:
                if addr.family != socket.AF_INET:
                    continue
                ip = (addr.address or "").strip()
                if not ip or ip.startswith("127.") or ip.startswith("169.254."):
                    continue
                if "wi-fi" in low or "wlan" in low or "wireless" in low:
                    rank = 0
                elif "local area connection" in low or "hotspot" in low:
                    rank = 1
                elif "ethernet" in low:
                    rank = 2
                else:
                    rank = 3
                candidates.append((rank, ip))
        if candidates:
            candidates.sort(key=lambda x: x[0])
            # Prefer default-route IP if it matches one of our non-virtual physical interfaces
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                sock.connect(("8.8.8.8", 80))
                route_ip = sock.getsockname()[0]
                if any(c[1] == route_ip for c in candidates):
                    return route_ip
            except OSError:
                pass
            finally:
                sock.close()
            return candidates[0][1]
    except Exception:
        pass

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        ip = sock.getsockname()[0]
        if ip and not ip.startswith("127."):
            return ip
    except OSError:
        pass
    finally:
        sock.close()

    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip:
            return ip
    except OSError:
        pass
    return "127.0.0.1"


def get_all_local_ips() -> list[str]:
    """Returns sorted list of active physical LAN/Hotspot IPv4 addresses."""
    ips: list[str] = []
    primary = get_local_ip()
    if primary and primary != "127.0.0.1":
        ips.append(primary)
    try:
        import psutil

        stats = psutil.net_if_stats()
        addrs = psutil.net_if_addrs()
        for if_name, if_addrs in addrs.items():
            st = stats.get(if_name)
            if st is not None and not st.isup:
                continue
            if _is_virtual_iface(if_name.lower()):
                continue
            for addr in if_addrs:
                if addr.family != socket.AF_INET:
                    continue
                ip = (addr.address or "").strip()
                if ip and not ip.startswith("127.") and not ip.startswith("169.254."):
                    if ip not in ips:
                        ips.append(ip)
    except Exception:
        pass
    return ips or ([primary] if primary else [])


def _safe_label(text: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9-]", "-", text).strip("-")
    return cleaned[:40] or "AllConnectPC"


class DiscoveryService:
    def __init__(self, security_manager: SecurityManager, port: int = DEFAULT_WS_PORT):
        self.security = security_manager
        self.port = port
        self.local_ip = get_local_ip()
        self.zeroconf: Zeroconf | None = None
        self.aiozc: AsyncZeroconf | None = None
        self.service_info: ServiceInfo | None = None

    def _build_service_info(self) -> ServiceInfo:
        self.local_ip = get_local_ip()
        device_id = self.security.identity["device_id"]
        device_name = self.security.identity["device_name"]
        fingerprint = self.security.identity["fingerprint"]

        safe_host = _safe_label(device_name)
        service_name = f"AllConnect-{device_id}.{SERVICE_TYPE}"

        return ServiceInfo(
            type_=SERVICE_TYPE,
            name=service_name,
            addresses=[socket.inet_aton(self.local_ip)],
            port=self.port,
            properties={
                "app": "AllConnect",
                "v": "1",
                "id": device_id,
                "name": device_name,
                "fp": fingerprint,
            },
            server=f"{safe_host}.local.",
        )

    def start(self) -> ServiceInfo:
        self.service_info = self._build_service_info()
        self.zeroconf = Zeroconf(ip_version=IPVersion.V4Only)
        self.zeroconf.register_service(self.service_info)
        return self.service_info

    def stop(self) -> None:
        if self.zeroconf and self.service_info:
            try:
                self.zeroconf.unregister_service(self.service_info)
            finally:
                self.zeroconf.close()
                self.zeroconf = None
                self.service_info = None

    async def async_start(self) -> ServiceInfo:
        self.service_info = self._build_service_info()
        self.aiozc = AsyncZeroconf(ip_version=IPVersion.V4Only)
        await self.aiozc.async_register_service(self.service_info)
        return self.service_info

    async def async_refresh_if_ip_changed(self) -> bool:
        if not self.aiozc or not self.service_info:
            return False
        cur_ip = get_local_ip()
        if cur_ip == self.local_ip:
            return False
        new_info = self._build_service_info()
        try:
            await self.aiozc.async_unregister_service(self.service_info)
        except Exception:
            pass
        self.service_info = new_info
        await self.aiozc.async_register_service(self.service_info)
        return True

    async def async_stop(self) -> None:
        if self.aiozc and self.service_info:
            try:
                await self.aiozc.async_unregister_service(self.service_info)
            finally:
                await self.aiozc.async_close()
                self.aiozc = None
                self.service_info = None


class _SelfTestListener(ServiceListener):
    def __init__(self):
        self.found = False

    def add_service(self, zc: Zeroconf, type_: str, name: str) -> None:
        info = zc.get_service_info(type_, name)
        if info:
            addresses = [socket.inet_ntoa(addr) for addr in info.addresses]
            props = {
                (k.decode("utf-8", errors="ignore") if isinstance(k, bytes) else str(k)): (
                    v.decode("utf-8", errors="ignore") if isinstance(v, bytes) else str(v)
                )
                for k, v in info.properties.items()
                if v is not None
            }
            print(f" : {props.get('name')} ({props.get('id')})")
            print(f". & : {addresses[0] if addresses else 'unknown'}:{info.port}")
            print(f": {props.get('fp')}")
            self.found = True

    def remove_service(self, zc: Zeroconf, type_: str, name: str) -> None:
        pass

    def update_service(self, zc: Zeroconf, type_: str, name: str) -> None:
        pass


if __name__ == "__main__":
    sec = SecurityManager()
    discovery = DiscoveryService(sec)
    print(f" .: {discovery.local_ip}")
    print(" ‌ All Connect ...")
    discovery.start()

    listener = _SelfTestListener()
    browser = ServiceBrowser(discovery.zeroconf, SERVICE_TYPE, listener)

    try:
        for _ in range(50):
            if listener.found:
                break
            time.sleep(0.1)
    finally:
        browser.cancel()
        discovery.stop()

    if listener.found:
        print(" - 100% !")
    else:
        print(" , . .")
