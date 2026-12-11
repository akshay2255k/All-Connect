import re
import socket
import time
from zeroconf import IPVersion, ServiceBrowser, ServiceInfo, ServiceListener, Zeroconf
from zeroconf.asyncio import AsyncZeroconf

from security import SecurityManager

SERVICE_TYPE = "_allconnect._tcp.local."
DEFAULT_WS_PORT = 8765


def get_local_ip() -> str:
    """ലാപ്ടോപ്പിന്റെ ഇപ്പോഴത്തെ വൈഫൈ ഐ.പി അഡ്രസ്സ് കണ്ടുപിടിക്കുന്നു."""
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
            print(f"കണ്ടെത്തിയ ഡിവൈസ്: {props.get('name')} ({props.get('id')})")
            print(f"ഐ.പി & പോർട്ട്: {addresses[0] if addresses else 'unknown'}:{info.port}")
            print(f"ഫിംഗർപ്രിന്റ്: {props.get('fp')}")
            self.found = True

    def remove_service(self, zc: Zeroconf, type_: str, name: str) -> None:
        pass

    def update_service(self, zc: Zeroconf, type_: str, name: str) -> None:
        pass


if __name__ == "__main__":
    sec = SecurityManager()
    discovery = DiscoveryService(sec)
    print(f"ലോക്കൽ വൈഫൈ ഐ.പി: {discovery.local_ip}")
    print("വൈഫൈ നെറ്റ്‌വർക്കിൽ All Connect ബ്രോഡ്കാസ്റ്റ് തുടങ്ങുന്നു...")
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
        print("ഓട്ടോ ഡിസ്കവറി സെൽഫ്-ടെസ്റ്റ് 100% വിജയം!")
    else:
        print("ബ്രോഡ്കാസ്റ്റ് തുടങ്ങി, പക്ഷേ ലോക്കൽ സ്കാനിൽ കണ്ടില്ല. വിൻഡോസ് ഫയർവാൾ ചെക്ക് ചെയ്യുക.")