import json
import os
from dataclasses import dataclass, asdict
from pathlib import Path

from app_paths import get_data_dir

CONFIG_FILE = get_data_dir() / "all_connect_settings.json"


@dataclass
class FeatureToggles:
    clipboard_sync: bool = True
    file_sharing: bool = True
    wireless_mouse_keyboard: bool = True
    media_volume_control: bool = True
    power_lock_control: bool = False # 
    notifications_sync: bool = True
    auto_otp_copy: bool = True
    link_handoff: bool = True
    find_my_phone: bool = True
    battery_alerts: bool = True
    macro_deck: bool = True
    sms_sync: bool = True
    universal_input: bool = True
    proximity_auto_lock: bool = False # 
    remote_pc_on_phone: bool = False # 
    remote_phone_on_pc: bool = False # 
    phone_camera: bool = True               # All Connect Virtual Camera (Windows 11 MF)
    vlc_cinema_mode: bool = True            # VLC Direct 4K Cinema Stream (Local Wi-Fi)
    remote_pc_unlock: bool = False # (Session 0 Biometric Unlock)
    companion_side_panel: bool = True       # Desktop Companion Mini Side Panel (Ctrl+Alt+A)


class SettingsManager:
    def __init__(self, config_path: Path = CONFIG_FILE):
        self.config_path = config_path
        self.toggles = self.load()

    def load(self) -> FeatureToggles:
        if not self.config_path.exists():
            default_toggles = FeatureToggles()
            self.save(default_toggles)
            return default_toggles
        try:
            with open(self.config_path, "r", encoding="utf-8") as f:
                data = json.load(f)
            if not isinstance(data, dict):
                raise ValueError("Invalid settings JSON")
            valid_fields = {
                k: v for k, v in data.items()
                if k in FeatureToggles.__dataclass_fields__
            }
            return FeatureToggles(**valid_fields)
        except Exception:
            default_toggles = FeatureToggles()
            self.save(default_toggles)
            return default_toggles

    def save(self, toggles: FeatureToggles | None = None) -> None:
        target = toggles if toggles is not None else self.toggles
        self.config_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.config_path.with_suffix(".tmp")
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(asdict(target), f, indent=4)
        os.replace(tmp, self.config_path)

    def set_feature(self, feature_name: str, enabled: bool) -> bool:
        if not hasattr(self.toggles, feature_name):
            return False
        setattr(self.toggles, feature_name, bool(enabled))
        self.save()
        return True

    def is_enabled(self, feature_name: str) -> bool:
        return bool(getattr(self.toggles, feature_name, False))


if __name__ == "__main__":
    manager = SettingsManager()
    print("All Connect !")
    for name, state in asdict(manager.toggles).items():
        status = "ON" if state else "OFF"
        print(f" - {name}: {status}")
