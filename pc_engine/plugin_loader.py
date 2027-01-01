"""Dynamic runtime plugin loader for SHA-256-verified All Connect feature packs."""

from __future__ import annotations

import asyncio
import importlib.util
import inspect
import json
import re
import sys
import threading
import types
from pathlib import Path
from typing import Any, Callable

from app_paths import get_data_dir

PACK_ID_RE = re.compile(r"^[a-z0-9_]{2,48}$")
ACTION_NAME_RE = re.compile(r"^[a-z][a-z0-9_]{2,64}$")

# Core IPC actions that a dynamically loaded plugin may NEVER override or shadow.
CORE_RESERVED_ACTIONS: frozenset[str] = frozenset(
    {
        "get_status",
        "set_toggle",
        "generate_qr",
        "get_pairing_qr_session",
        "unpair_phone",
        "get_system_setup_status",
        "run_system_setup",
        "get_unlock_setup_status",
        "save_unlock_credentials",
        "clear_unlock_credentials",
        "sync_unlock_metadata",
        "trigger_phone_biometric_enroll",
        "get_additional_packs",
        "install_additional_pack",
        "uninstall_additional_pack",
        "get_dynamic_mounts",
        "plugin_action",
        "get_volume_booster_state",
        "set_volume_booster",
        "setup_volume_booster_engine",
        "get_adaptive_profile",
        "rescan_adaptive_profile",
        "get_adaptive_ai_details",
        "set_performance_mode",
        "set_adaptive_ai_option",
        "record_notification_feedback",
        "clear_ai_timeline",
        "send_files",
        "send_link",
        "send_text",
        "send_clipboard_to_phone",
        "get_notifications",
        "clear_notifications",
        "dismiss_notification",
        "reply_notification",
        "get_calls_data",
        "refresh_calls_data",
        "call_action",
        "phone_control",
        "phone_screen_input",
        "phone_media_control",
        "phone_volume_set",
        "phone_ringer_mode",
        "get_phone_media_state",
        "get_call_audio_devices",
        "set_call_audio_device",
        "get_vcam_status",
        "set_vcam_control",
        "stop_vcam",
        "phone_fs_list",
        "phone_fs_thumb",
        "phone_fs_delete",
        "phone_fs_pull",
        "phone_fs_push",
        "get_sms_threads",
        "get_sms_messages",
        "send_sms",
        "get_favorite_apps",
        "set_favorite_apps",
        "toggle_companion_panel",
        "multi_app_status",
        "multi_app_adb_pair",
        "cleanup_multi_app",
        "open_app_in_window",
        "reconnect_global_tunnel",
        "cancel_proximity_lock",
        "trigger_bt_connect",
        "mark_bt_onboarding_verified",
        "offline_bt_hotspot",
    }
)

WINDOWS_SLOTS: frozenset[str] = frozenset(
    {
        "bottom_bar",
        "top_bar",
        "sidebar_header",
        "sidebar_footer",
        "dashboard_section",
        "settings_section",
        "companion_panel",
        "media_popup",
        "floating_overlay",
        "custom_tab",
    }
)


class PluginContext:
    """Controlled host context handed to each dynamic pack's on_load(ctx)."""

    def __init__(
        self,
        pack_id: str,
        pack_dir: Path,
        data_dir: Path,
        server: Any | None,
        register_cb: Callable[[str, Callable[..., Any]], bool],
        log_cb: Callable[[str], None],
    ) -> None:
        self.pack_id = pack_id
        self.pack_dir = pack_dir
        self.data_dir = data_dir
        self.server = server
        self._register_cb = register_cb
        self._log_cb = log_cb
        self.registered_actions: list[str] = []

    def register_action(self, name: str, handler: Callable[..., Any]) -> bool:
        ok = self._register_cb(name, handler)
        if ok and name not in self.registered_actions:
            self.registered_actions.append(name)
        return ok

    def log(self, message: str) -> None:
        self._log_cb(f"[PLUGIN:{self.pack_id}] {message}")


class _LoadedPluginRecord:
    def __init__(
        self,
        pack_id: str,
        pack_dir: Path,
        module_name: str,
        module: types.ModuleType,
        ctx: PluginContext,
        ui_mounts: list[dict[str, Any]],
        ops: dict[str, Callable[..., Any]],
    ) -> None:
        self.pack_id = pack_id
        self.pack_dir = pack_dir
        self.module_name = module_name
        self.module = module
        self.ctx = ctx
        self.ui_mounts = ui_mounts
        self.ops = ops
        self.direct_actions: list[str] = list(ctx.registered_actions)


class PluginLoader:
    """Loads, routes, inspects UI schemas, and cleanly unloads pack plugins at runtime."""

    def __init__(
        self,
        server: Any | None = None,
        packs_root: Path | None = None,
        log_fn: Callable[[str], None] | None = None,
    ) -> None:
        self._server = server
        self._packs_root = packs_root or (get_data_dir() / "additional_packs")
        self._log_fn = log_fn or (lambda msg: print(msg))
        self._lock = threading.RLock()
        self._plugins: dict[str, _LoadedPluginRecord] = {}
        self._direct_routes: dict[str, tuple[str, Callable[..., Any]]] = {}
        self._ui_schemas: dict[str, list[dict[str, Any]]] = {}

    def _safe_pack_dir(self, pack_id: str) -> Path | None:
        if not PACK_ID_RE.match(pack_id):
            return None
        root_resolved = self._packs_root.resolve()
        candidate = (self._packs_root / pack_id).resolve()
        if not candidate.is_relative_to(root_resolved):
            return None
        return candidate if candidate.is_dir() else None

    def _safe_child_file(self, pack_dir: Path, rel_name: str) -> Path | None:
        if not rel_name or (".." in rel_name.replace("\\", "/").split("/")):
            return None
        candidate = pack_dir / rel_name
        # Check symlink BEFORE calling .resolve() so symlinks pointing outside cannot slip through
        if candidate.is_symlink():
            return None
        root_resolved = pack_dir.resolve()
        target = candidate.resolve()
        if not target.is_relative_to(root_resolved):
            return None
        if target.is_symlink() or not target.is_file():
            return None
        return target

    @staticmethod
    def _normalize_mounts(pack_id: str, raw_mounts: Any) -> list[dict[str, Any]]:
        if not isinstance(raw_mounts, list):
            return []
        out: list[dict[str, Any]] = []
        for idx, entry in enumerate(raw_mounts):
            if not isinstance(entry, dict):
                continue
            slot = str(entry.get("slot", "")).strip()
            if slot not in WINDOWS_SLOTS:
                continue
            item = dict(entry)
            item["pack_id"] = pack_id
            item.setdefault("id", f"{pack_id}_{slot}_{idx}")
            item.setdefault("order", 100 + idx)
            out.append(item)
        return out

    def _read_ui_schema_file(self, pack_id: str, pack_dir: Path) -> list[dict[str, Any]]:
        schema_file = self._safe_child_file(pack_dir, "ui_schema.json")
        if schema_file is None:
            return []
        try:
            data = json.loads(schema_file.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                raw = data.get("pc_mounts") or data.get("mounts") or []
            elif isinstance(data, list):
                raw = data
            else:
                raw = []
            return self._normalize_mounts(pack_id, raw)
        except Exception as exc:
            self._log_fn(f"[PLUGIN:{pack_id}] Invalid ui_schema.json: {exc}")
            return []

    def load_plugin(
        self,
        pack_id: str,
        pack_dir: Path | None = None,
        *,
        verified: bool = True,
    ) -> tuple[bool, str]:
        """Dynamically imports plugin.py + ui_schema.json inside a verified pack directory."""
        if not verified:
            return False, "Refusing to load unverified plugin pack."
        if not PACK_ID_RE.match(pack_id):
            return False, f"Invalid pack_id: {pack_id}"

        with self._lock:
            resolved_dir = (
                pack_dir.resolve() if pack_dir is not None else self._safe_pack_dir(pack_id)
            )
            if resolved_dir is None or not resolved_dir.is_dir():
                return False, f"Pack directory missing for {pack_id}"

            # Unload previous version cleanly before loading new one.
            if pack_id in self._plugins or pack_id in self._ui_schemas:
                self.unload_plugin(pack_id)

            ui_mounts = self._read_ui_schema_file(pack_id, resolved_dir)
            if ui_mounts:
                self._ui_schemas[pack_id] = ui_mounts

            plugin_file = self._safe_child_file(resolved_dir, "plugin.py")
            if plugin_file is None:
                if ui_mounts:
                    return True, f"Loaded declarative UI schema ({len(ui_mounts)} mount(s)) for {pack_id}"
                return True, f"Pack {pack_id} has no plugin.py (UI/native pack only)"

            mod_name = f"allconnect_dyn_plugin_{pack_id}"
            try:
                spec = importlib.util.spec_from_file_location(mod_name, str(plugin_file))
                if spec is None or spec.loader is None:
                    return False, f"Could not create module spec for {pack_id}/plugin.py"
                module = importlib.util.module_from_spec(spec)
                sys.modules[mod_name] = module
                spec.loader.exec_module(module)
            except Exception as exc:
                sys.modules.pop(mod_name, None)
                return False, f"Plugin import failed for {pack_id}: {exc}"

            ops: dict[str, Callable[..., Any]] = {}
            newly_registered: list[str] = []

            def _register_action(name: str, handler: Callable[..., Any]) -> bool:
                clean = str(name or "").strip()
                if not ACTION_NAME_RE.match(clean):
                    self._log_fn(f"[PLUGIN:{pack_id}] Rejected invalid action name '{clean}'")
                    return False
                if clean in CORE_RESERVED_ACTIONS:
                    self._log_fn(
                        f"[PLUGIN:{pack_id}] Blocked core-action collision '{clean}'"
                    )
                    return False
                if not callable(handler):
                    return False
                existing = self._direct_routes.get(clean)
                if existing is not None and existing[0] != pack_id:
                    self._log_fn(
                        f"[PLUGIN:{pack_id}] Blocked collision with plugin '{existing[0]}' on '{clean}'"
                    )
                    return False
                self._direct_routes[clean] = (pack_id, handler)
                ops[clean] = handler
                newly_registered.append(clean)
                return True

            data_dir = resolved_dir / "_plugin_data"
            data_dir.mkdir(parents=True, exist_ok=True)
            ctx = PluginContext(
                pack_id=pack_id,
                pack_dir=resolved_dir,
                data_dir=data_dir,
                server=self._server,
                register_cb=_register_action,
                log_cb=self._log_fn,
            )

            try:
                on_load = getattr(module, "on_load", None)
                if callable(on_load):
                    on_load(ctx)

                # Optional declarative ops map: PLUGIN_ACTIONS = {"op": fn}
                declared_ops = getattr(module, "PLUGIN_ACTIONS", None)
                if isinstance(declared_ops, dict):
                    for op_name, fn in declared_ops.items():
                        if callable(fn) and str(op_name).strip():
                            clean_op = str(op_name).strip()
                            if _register_action(clean_op, fn):
                                ops[clean_op] = fn
            except Exception as exc:
                for act in newly_registered:
                    self._direct_routes.pop(act, None)
                sys.modules.pop(mod_name, None)
                return False, f"Plugin on_load() failed for {pack_id}: {exc}"

            # Check if plugin dynamically exposes extra UI mounts
            mod_mounts = getattr(module, "UI_MOUNTS", None)
            if mod_mounts is not None:
                extra = self._normalize_mounts(pack_id, mod_mounts)
                if extra:
                    seen_ids = {str(m.get("id")) for m in ui_mounts}
                    for m in extra:
                        if str(m.get("id")) not in seen_ids:
                            ui_mounts.append(m)
                            seen_ids.add(str(m.get("id")))
                    self._ui_schemas[pack_id] = ui_mounts

            rec = _LoadedPluginRecord(
                pack_id=pack_id,
                pack_dir=resolved_dir,
                module_name=mod_name,
                module=module,
                ctx=ctx,
                ui_mounts=ui_mounts,
                ops=ops,
            )
            rec.direct_actions = list(dict.fromkeys(newly_registered))
            self._plugins[pack_id] = rec
            self._log_fn(
                f"[PLUGIN:{pack_id}] Loaded ({len(rec.direct_actions)} action(s), {len(ui_mounts)} UI mount(s))"
            )
            return True, f"Loaded plugin {pack_id} ({len(rec.direct_actions)} action(s))"

    def unload_plugin(self, pack_id: str) -> tuple[bool, str]:
        """Calls on_unload(), removes IPC routes, clears sys.modules & UI schema."""
        with self._lock:
            self._ui_schemas.pop(pack_id, None)
            rec = self._plugins.pop(pack_id, None)
            if rec is None:
                return True, f"Plugin {pack_id} was not loaded"

            unload_err = ""
            on_unload = getattr(rec.module, "on_unload", None)
            if callable(on_unload):
                try:
                    on_unload()
                except Exception as exc:
                    unload_err = f" (on_unload warning: {exc})"

            for act in list(rec.direct_actions):
                owner = self._direct_routes.get(act)
                if owner is not None and owner[0] == pack_id:
                    self._direct_routes.pop(act, None)

            sys.modules.pop(rec.module_name, None)
            self._log_fn(f"[PLUGIN:{pack_id}] Unloaded cleanly{unload_err}")
            return True, f"Unloaded plugin {pack_id}{unload_err}"

    def load_all_installed(self, state: dict[str, dict[str, Any]]) -> dict[str, str]:
        results: dict[str, str] = {}
        if not isinstance(state, dict):
            return results
        for pack_id, entry in state.items():
            if not isinstance(entry, dict) or not entry.get("active", True):
                continue
            pack_dir = self._safe_pack_dir(str(pack_id))
            if pack_dir is None:
                continue
            ok, msg = self.load_plugin(
                str(pack_id),
                pack_dir=pack_dir,
                verified=bool(entry.get("sha256_verified", True)),
            )
            results[str(pack_id)] = msg if ok else f"ERROR: {msg}"
        return results

    def has_direct_action(self, action: str) -> bool:
        with self._lock:
            return action in self._direct_routes

    async def dispatch_direct_action(
        self, action: str, req: dict[str, Any]
    ) -> dict[str, Any] | None:
        with self._lock:
            entry = self._direct_routes.get(action)
        if entry is None:
            return None
        pack_id, handler = entry
        return await self._invoke_handler(pack_id, handler, req)

    async def dispatch_plugin_action(
        self, pack_id: str, op: str, req: dict[str, Any]
    ) -> dict[str, Any]:
        with self._lock:
            rec = self._plugins.get(pack_id)
            if rec is None:
                return {"ok": False, "message": f"Plugin '{pack_id}' is not loaded"}
            handler = rec.ops.get(op)
            if handler is None:
                mod_dispatch = getattr(rec.module, "handle_action", None)
                if callable(mod_dispatch):
                    handler = mod_dispatch
        if handler is None:
            return {"ok": False, "message": f"Unknown plugin action '{op}' in '{pack_id}'"}
        payload = dict(req)
        payload.setdefault("op", op)
        payload.setdefault("pack_id", pack_id)
        return await self._invoke_handler(pack_id, handler, payload)

    async def _invoke_handler(
        self,
        pack_id: str,
        handler: Callable[..., Any],
        req: dict[str, Any],
    ) -> dict[str, Any]:
        try:
            if inspect.iscoroutinefunction(handler):
                result = await handler(req)
            else:
                result = await asyncio.to_thread(handler, req)
                if inspect.isawaitable(result):
                    result = await result
            if isinstance(result, dict):
                return result
            return {"ok": True, "result": result}
        except Exception as exc:
            self._log_fn(f"[PLUGIN:{pack_id}] Action error: {exc}")
            return {"ok": False, "message": f"Plugin error ({pack_id}): {exc}"}

    def list_loaded_plugins(self) -> list[dict[str, Any]]:
        with self._lock:
            return [
                {
                    "pack_id": pid,
                    "actions": list(rec.direct_actions),
                    "ui_mounts_count": len(rec.ui_mounts),
                }
                for pid, rec in self._plugins.items()
            ]

    def get_ui_mounts(self, pack_id: str | None = None) -> list[dict[str, Any]]:
        with self._lock:
            if pack_id is not None:
                return [dict(m) for m in self._ui_schemas.get(pack_id, [])]
            all_mounts: list[dict[str, Any]] = []
            for mounts in self._ui_schemas.values():
                for m in mounts:
                    all_mounts.append(dict(m))
            all_mounts.sort(key=lambda x: int(x.get("order", 100)))
            return all_mounts

    def unload_all(self) -> None:
        with self._lock:
            ids = list(self._plugins.keys())
        for pid in ids:
            self.unload_plugin(pid)
