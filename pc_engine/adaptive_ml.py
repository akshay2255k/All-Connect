"""
10 lightweight, 100% offline, pure-Python on-device ML algorithms for All Connect.
ZERO external ML dependencies (no numpy/torch/onnx/sklearn required).
Persists learned parameters compactly in JSON inside app data dir.
"""

from __future__ import annotations

from collections import deque
import hashlib
import json
import math
from pathlib import Path
import re
import threading
import time
from typing import Any

from app_paths import get_data_dir

ADAPTIVE_ML_STATE_FILE = get_data_dir() / "adaptive_ml_state.json"


# ---------------------------------------------------------------------------
# 1. BatteryEtaRegressor (Online RLS / EWMA Linear Rate Regression)
# ---------------------------------------------------------------------------
class BatteryEtaRegressor:
    """Learns live Phone & Laptop charge/drain rate (%/min) with thermal adjustment."""

    def __init__(self) -> None:
        self._samples: dict[str, list[dict[str, float]]] = {"phone": [], "laptop": []}
        self._ewma_rate: dict[str, dict[str, float]] = {
            "phone": {"charge": 1.15, "drain": 0.22},
            "laptop": {"charge": 1.05, "drain": 0.35},
        }
        self._last_pct: dict[str, float | None] = {"phone": None, "laptop": None}
        self._last_ts: dict[str, float | None] = {"phone": None, "laptop": None}
        self._last_chg: dict[str, bool | None] = {"phone": None, "laptop": None}
        self._last_temp: dict[str, float] = {"phone": 32.0, "laptop": 38.0}

    def observe(
        self,
        device: str,
        percent: float,
        is_charging: bool,
        *,
        temp_c: float | None = None,
        ts: float | None = None,
    ) -> dict[str, Any]:
        dev = "phone" if device == "phone" else "laptop"
        now = float(ts if ts is not None else time.time())
        pct = max(0.0, min(100.0, float(percent)))
        if temp_c is not None and 0.0 < float(temp_c) < 120.0:
            self._last_temp[dev] = float(temp_c)

        prev_pct = self._last_pct[dev]
        prev_ts = self._last_ts[dev]
        prev_chg = self._last_chg[dev]

        if prev_pct is not None and prev_ts is not None and prev_chg == is_charging:
            dt_min = (now - prev_ts) / 60.0
            dp = pct - prev_pct
            if dt_min >= 0.05 and abs(dp) >= 0.25:
                inst_rate = abs(dp) / dt_min
                if 0.01 <= inst_rate <= 12.0:
                    # Thermal factor: hot batteries (>38C) taper charging slightly
                    t_c = self._last_temp[dev]
                    thermal_adj = 1.0
                    if is_charging and t_c > 38.0:
                        thermal_adj = max(0.65, 1.0 - (t_c - 38.0) * 0.03)
                    mode_key = "charge" if is_charging else "drain"
                    if (is_charging and dp > 0) or ((not is_charging) and dp < 0):
                        # Online EWMA/RLS blend
                        alpha = 0.28
                        adj_rate = inst_rate / max(0.5, thermal_adj) if is_charging else inst_rate
                        self._ewma_rate[dev][mode_key] = (
                            (1.0 - alpha) * self._ewma_rate[dev][mode_key] + alpha * adj_rate
                        )
                        buf = self._samples[dev]
                        buf.append({"t": now, "p": pct, "r": inst_rate, "c": 1.0 if is_charging else 0.0})
                        if len(buf) > 40:
                            del buf[:-40]

        self._last_pct[dev] = pct
        self._last_ts[dev] = now
        self._last_chg[dev] = bool(is_charging)
        return self.predict(dev)

    def predict(self, device: str) -> dict[str, Any]:
        dev = "phone" if device == "phone" else "laptop"
        pct = self._last_pct[dev]
        chg = bool(self._last_chg[dev]) if self._last_chg[dev] is not None else False
        temp_c = self._last_temp[dev]
        c_rate = max(0.05, self._ewma_rate[dev]["charge"])
        d_rate = max(0.03, self._ewma_rate[dev]["drain"])
        if temp_c > 38.0:
            c_rate *= max(0.65, 1.0 - (temp_c - 38.0) * 0.03)
        if pct is None:
            return {
                f"{dev}_rate_pct_per_min": 0.0,
                f"{dev}_eta_to_80_min": None,
                f"{dev}_eta_to_100_min": None,
                f"{dev}_eta_to_20_min": None,
            }
        eta_80 = round(max(0.0, (80.0 - pct) / c_rate), 1) if chg and pct < 80.0 else (0.0 if chg else None)
        eta_100 = round(max(0.0, (100.0 - pct) / c_rate), 1) if chg and pct < 100.0 else (0.0 if chg else None)
        eta_20 = round(max(0.0, (pct - 20.0) / d_rate), 1) if (not chg) and pct > 20.0 else (0.0 if not chg else None)
        return {
            f"{dev}_rate_pct_per_min": round(c_rate if chg else -d_rate, 3),
            f"{dev}_eta_to_80_min": eta_80,
            f"{dev}_eta_to_100_min": eta_100,
            f"{dev}_eta_to_20_min": eta_20,
            f"{dev}_temp_c": round(temp_c, 1),
        }

    def summary(self) -> dict[str, Any]:
        out: dict[str, Any] = {}
        out.update(self.predict("phone"))
        out.update(self.predict("laptop"))
        return out

    def to_dict(self) -> dict[str, Any]:
        return {"ewma_rate": self._ewma_rate}

    def load_dict(self, data: dict[str, Any]) -> None:
        rates = data.get("ewma_rate")
        if isinstance(rates, dict):
            for dev in ("phone", "laptop"):
                d = rates.get(dev)
                if isinstance(d, dict):
                    self._ewma_rate[dev]["charge"] = max(0.05, float(d.get("charge", 1.1)))
                    self._ewma_rate[dev]["drain"] = max(0.03, float(d.get("drain", 0.25)))


# ---------------------------------------------------------------------------
# 2. NetworkDropPredictor (EWMA + Welford Z-Score Anomaly Detector)
# ---------------------------------------------------------------------------
class NetworkDropPredictor:
    """Tracks ping RTT, jitter & packet loss to predict disconnects before they happen."""

    def __init__(self, window: int = 30) -> None:
        self._rtts: deque[float] = deque(maxlen=window)
        self._loss: deque[float] = deque(maxlen=window)
        self._ewma_rtt = 0.0
        self._ewma_jitter = 0.0
        self._last_rtt: float | None = None
        self._last_risk = 0.0
        self._last_reason = "Stable"

    def observe(self, rtt_ms: float, packet_loss: float = 0.0) -> dict[str, Any]:
        rtt = max(0.0, float(rtt_ms))
        loss = max(0.0, min(1.0, float(packet_loss)))
        self._rtts.append(rtt)
        self._loss.append(loss)

        jitter = abs(rtt - self._last_rtt) if self._last_rtt is not None else 0.0
        self._last_rtt = rtt

        if len(self._rtts) == 1:
            self._ewma_rtt = rtt
            self._ewma_jitter = jitter
        else:
            self._ewma_rtt = 0.78 * self._ewma_rtt + 0.22 * rtt
            self._ewma_jitter = 0.72 * self._ewma_jitter + 0.28 * jitter

        mean = sum(self._rtts) / len(self._rtts)
        var = sum((x - mean) ** 2 for x in self._rtts) / max(1, len(self._rtts) - 1)
        std = max(5.0, math.sqrt(var))
        z_rtt = max(0.0, (rtt - mean) / std) if len(self._rtts) >= 4 else 0.0
        avg_loss = sum(self._loss) / max(1, len(self._loss))

        # Blend z-score spike, sustained jitter, and packet loss into [0.0, 1.0].
        risk = 0.0
        reasons: list[str] = []
        if z_rtt > 2.2:
            risk += min(0.45, (z_rtt - 1.5) * 0.16)
            reasons.append(f"RTT spike ({rtt:.0f}ms)")
        if self._ewma_jitter > 45.0:
            risk += min(0.28, (self._ewma_jitter - 45.0) / 220.0)
            reasons.append(f"Jitter {self._ewma_jitter:.0f}ms")
        if loss > 0.05 or avg_loss > 0.03:
            risk += min(0.55, max(loss, avg_loss) * 1.4)
            reasons.append(f"Loss {max(loss, avg_loss) * 100:.0f}%")
        if rtt > 350.0:
            risk += 0.22
            reasons.append("High latency")

        self._last_risk = round(max(0.0, min(1.0, risk)), 3)
        self._last_reason = ", ".join(reasons) if reasons else "Stable"
        return self.summary()

    def summary(self) -> dict[str, Any]:
        return {
            "drop_risk_score": self._last_risk,
            "prearm_backup": self._last_risk >= 0.55,
            "ewma_rtt_ms": round(self._ewma_rtt, 1),
            "ewma_jitter_ms": round(self._ewma_jitter, 1),
            "reason": self._last_reason,
        }


# ---------------------------------------------------------------------------
# 3. NotificationImportanceLearner (Online Multinomial Naive Bayes)
# ---------------------------------------------------------------------------
class NotificationImportanceLearner:
    """Learns urgent/important vs noise locally from user replies & dismissals."""

    _TOKEN_RE = re.compile(r"[a-zA-Z0-9\u0D00-\u0D7F\u0900-\u097F]{2,}")
    _URGENT_HINTS = frozenset(
        {"otp", "code", "verification", "verify", "bank", "upi", "debit", "credit", "alert", "call", "missed", "urgent", "security"}
    )

    def __init__(self) -> None:
        self._doc_counts: dict[str, int] = {"important": 1, "noise": 1}
        self._word_counts: dict[str, dict[str, int]] = {"important": {}, "noise": {}}
        self._total_words: dict[str, int] = {"important": 0, "noise": 0}
        self._vocab: set[str] = set()

    @classmethod
    def _tokenize(cls, app: str, sender: str, text: str) -> list[str]:
        tokens: list[str] = []
        app_tok = re.sub(r"[^a-z0-9]", "", (app or "").lower())
        if app_tok:
            tokens.append(f"__app_{app_tok}")
        sender_tok = re.sub(r"[^a-z0-9]", "", (sender or "").lower())
        if sender_tok:
            tokens.append(f"__snd_{sender_tok}")
        for m in cls._TOKEN_RE.findall((text or "").lower()):
            tokens.append(m[:24])
        return tokens[:48]

    def record_feedback(self, app: str, sender: str, text: str, label: str) -> None:
        cls_label = "important" if str(label).lower() in ("important", "urgent", "reply", "open") else "noise"
        toks = self._tokenize(app, sender, text)
        self._doc_counts[cls_label] = self._doc_counts.get(cls_label, 0) + 1
        bucket = self._word_counts.setdefault(cls_label, {})
        for t in toks:
            bucket[t] = bucket.get(t, 0) + 1
            self._total_words[cls_label] = self._total_words.get(cls_label, 0) + 1
            self._vocab.add(t)

    def predict(self, app: str, sender: str, title: str, text: str) -> dict[str, Any]:
        combined = f"{title} {text}".strip()
        toks = self._tokenize(app, sender, combined)
        app_low = (app or "").lower()
        if "call" in app_low or "phone" in app_low or any(h in toks for h in self._URGENT_HINTS):
            return {"priority": "urgent", "confidence": 0.96, "model": "nb_plus_rule"}

        vocab_size = max(1, len(self._vocab))
        total_docs = max(1, self._doc_counts["important"] + self._doc_counts["noise"])
        scores: dict[str, float] = {}
        for c in ("important", "noise"):
            log_p = math.log((self._doc_counts[c] + 1.0) / (total_docs + 2.0))
            denom = self._total_words[c] + vocab_size
            wc = self._word_counts[c]
            for t in toks:
                log_p += math.log((wc.get(t, 0) + 1.0) / denom)
            scores[c] = log_p

        diff = scores["important"] - scores["noise"]
        # Softmax probability of "important"
        p_imp = 1.0 / (1.0 + math.exp(-max(-18.0, min(18.0, diff))))
        if p_imp >= 0.62:
            priority = "important"
            conf = p_imp
        elif p_imp <= 0.36:
            priority = "noise"
            conf = 1.0 - p_imp
        else:
            priority = "important"
            conf = 0.55
        return {
            "priority": priority,
            "p_important": round(p_imp, 3),
            "confidence": round(conf, 3),
            "model": "multinomial_nb",
        }

    def summary(self) -> dict[str, Any]:
        return {
            "important_samples": self._doc_counts["important"] - 1,
            "noise_samples": self._doc_counts["noise"] - 1,
            "vocab_size": len(self._vocab),
        }

    def to_dict(self) -> dict[str, Any]:
        return {
            "doc_counts": self._doc_counts,
            "word_counts": self._word_counts,
            "total_words": self._total_words,
        }

    def load_dict(self, data: dict[str, Any]) -> None:
        if isinstance(data.get("doc_counts"), dict):
            self._doc_counts = {
                "important": max(1, int(data["doc_counts"].get("important", 1))),
                "noise": max(1, int(data["doc_counts"].get("noise", 1))),
            }
        if isinstance(data.get("word_counts"), dict):
            for c in ("important", "noise"):
                raw = data["word_counts"].get(c)
                if isinstance(raw, dict):
                    self._word_counts[c] = {str(k): int(v) for k, v in raw.items()}
                    self._vocab.update(self._word_counts[c].keys())
        if isinstance(data.get("total_words"), dict):
            for c in ("important", "noise"):
                self._total_words[c] = int(
                    data["total_words"].get(c, sum(self._word_counts[c].values()))
                )


# ---------------------------------------------------------------------------
# 4. ClipboardIntentClassifier (Feature/Token Classifier + Auto-Privacy Guard)
# ---------------------------------------------------------------------------
class ClipboardIntentClassifier:
    """Classifies clipboard text and flags OTP / secrets for 60-second auto-clear."""

    _RE_URL = re.compile(r"^https?://\S+$", re.IGNORECASE)
    _RE_PHONE = re.compile(r"^\+?[0-9][0-9\-\s()]{7,18}[0-9]$")
    _RE_OTP_EXACT = re.compile(r"^\d{4,8}$")
    _RE_OTP_CTX = re.compile(r"\b(?:otp|one[\s-]?time|verification\s+code|login\s+code|pin)\b.{0,24}\b(\d{4,8})\b", re.IGNORECASE)
    _RE_UPI = re.compile(r"\b[a-zA-Z0-9._-]{2,}@[a-zA-Z]{2,}\b|\b(?:upi|ifsc|gpay|phonepe|paytm|neft|imps|rtgs)\b", re.IGNORECASE)
    _RE_SECRET = re.compile(
        r"(?:\b(?:sk|pk|ghp|gho|xoxb|AIza)[A-Za-z0-9_\-]{12,}\b|-----BEGIN [A-Z ]+PRIVATE KEY-----|(?i:(?:password|passwd|api[_\s-]?key|secret|bearer)\s*[:=]\s*\S{6,}))"
    )
    _RE_CODE = re.compile(r"\b(?:def |class |function |const |let |import |from |SELECT |public class |#include |return\s+|=>|[{};]{2,})")

    def classify(self, text: str) -> dict[str, Any]:
        clean = (text or "").strip()
        if not clean:
            return {"intent": "plain", "confidence": 1.0, "is_sensitive": False, "auto_clear_sec": 0, "suggestion": ""}

        # Strong secret / password token check
        if self._RE_SECRET.search(clean) or (
            len(clean) >= 12
            and len(clean) <= 64
            and " " not in clean
            and any(c.isupper() for c in clean)
            and any(c.islower() for c in clean)
            and any(c.isdigit() for c in clean)
            and any(not c.isalnum() for c in clean)
            and not self._RE_URL.match(clean)
        ):
            return {
                "intent": "password_secret",
                "confidence": 0.94,
                "is_sensitive": True,
                "auto_clear_sec": 60,
                "suggestion": "Sensitive secret detected — clipboard auto-clears in 60s",
            }

        if self._RE_OTP_EXACT.match(clean) or self._RE_OTP_CTX.search(clean):
            return {
                "intent": "otp",
                "confidence": 0.95 if self._RE_OTP_CTX.search(clean) else 0.86,
                "is_sensitive": True,
                "auto_clear_sec": 60,
                "suggestion": "OTP detected — clipboard auto-clears in 60s",
            }

        if self._RE_URL.match(clean):
            return {
                "intent": "url",
                "confidence": 0.98,
                "is_sensitive": False,
                "auto_clear_sec": 0,
                "suggestion": "Open link on Phone or PC browser",
            }

        if self._RE_UPI.search(clean):
            return {
                "intent": "upi_bank",
                "confidence": 0.89,
                "is_sensitive": False,
                "auto_clear_sec": 0,
                "suggestion": "UPI / Banking info detected",
            }

        if self._RE_PHONE.match(clean):
            return {
                "intent": "phone_number",
                "confidence": 0.90,
                "is_sensitive": False,
                "auto_clear_sec": 0,
                "suggestion": "Call or SMS this number from laptop",
            }

        if self._RE_CODE.search(clean) or ("\n" in clean and ("{" in clean or "    " in clean)):
            return {
                "intent": "code",
                "confidence": 0.82,
                "is_sensitive": False,
                "auto_clear_sec": 0,
                "suggestion": "Code snippet detected",
            }

        return {
            "intent": "plain",
            "confidence": 0.80,
            "is_sensitive": False,
            "auto_clear_sec": 0,
            "suggestion": "",
        }


# ---------------------------------------------------------------------------
# 5. FeaturePrewarmerMarkov (1st-Order Markov Chain + Time-Bucket Prior)
# ---------------------------------------------------------------------------
class FeaturePrewarmerMarkov:
    """Predicts next likely feature from transitions + time-of-day habit prior."""

    FEATURES: tuple[str, ...] = ("mirror", "files", "media", "calls", "apps")

    def __init__(self) -> None:
        self._transitions: dict[str, dict[str, int]] = {}
        self._time_priors: dict[str, dict[str, int]] = {
            "morning": {},
            "afternoon": {},
            "evening": {},
            "night": {},
        }
        self._last_feature: str | None = None

    @staticmethod
    def _bucket(hour: int | None = None) -> str:
        h = int(hour if hour is not None else time.localtime().tm_hour)
        if 6 <= h < 12:
            return "morning"
        if 12 <= h < 17:
            return "afternoon"
        if 17 <= h < 22:
            return "evening"
        return "night"

    def record_use(self, feature: str, *, hour: int | None = None) -> None:
        f = str(feature or "").strip().lower()
        if f not in self.FEATURES:
            return
        b = self._bucket(hour)
        self._time_priors[b][f] = self._time_priors[b].get(f, 0) + 1
        if self._last_feature is not None:
            row = self._transitions.setdefault(self._last_feature, {})
            row[f] = row.get(f, 0) + 1
        self._last_feature = f

    def predict_next(self, current_feature: str | None = None, *, hour: int | None = None) -> dict[str, Any]:
        cur = str(current_feature or self._last_feature or "").strip().lower()
        b = self._bucket(hour)
        trans_row = self._transitions.get(cur, {})
        prior_row = self._time_priors.get(b, {})

        t_total = sum(trans_row.values())
        p_total = sum(prior_row.values())
        scores: dict[str, float] = {}
        for f in self.FEATURES:
            t_prob = (trans_row.get(f, 0) + 0.5) / (t_total + 0.5 * len(self.FEATURES))
            p_prob = (prior_row.get(f, 0) + 0.5) / (p_total + 0.5 * len(self.FEATURES))
            # Weight Markov transition stronger once observations exist
            w_t = 0.7 if t_total > 0 else 0.25
            scores[f] = w_t * t_prob + (1.0 - w_t) * p_prob

        norm = sum(scores.values()) or 1.0
        ranked = sorted(
            ({"feature": f, "probability": round(v / norm, 3)} for f, v in scores.items()),
            key=lambda x: x["probability"],
            reverse=True,
        )
        return {
            "current": cur or "none",
            "time_bucket": b,
            "predicted_feature": ranked[0]["feature"],
            "probability": ranked[0]["probability"],
            "ranked": ranked,
        }

    def to_dict(self) -> dict[str, Any]:
        return {"transitions": self._transitions, "time_priors": self._time_priors}

    def load_dict(self, data: dict[str, Any]) -> None:
        if isinstance(data.get("transitions"), dict):
            self._transitions = {
                str(k): {str(fk): int(fv) for fk, fv in v.items()}
                for k, v in data["transitions"].items()
                if isinstance(v, dict)
            }
        if isinstance(data.get("time_priors"), dict):
            for b in ("morning", "afternoon", "evening", "night"):
                raw = data["time_priors"].get(b)
                if isinstance(raw, dict):
                    self._time_priors[b] = {str(k): int(v) for k, v in raw.items()}


# ---------------------------------------------------------------------------
# 6. MirrorQualityBandit (UCB1 Multi-Armed Bandit RL)
# ---------------------------------------------------------------------------
class MirrorQualityBandit:
    """Chooses optimal bitrate/FPS/resolution arm per network profile using UCB1."""

    ARMS: tuple[dict[str, Any], ...] = (
        {"arm_id": "ultra_4k_60", "max_width": 2560, "fps": 60, "bitrate_mbps": 18, "quality": 90},
        {"arm_id": "hd_1080_60", "max_width": 1920, "fps": 60, "bitrate_mbps": 12, "quality": 84},
        {"arm_id": "bal_1080_45", "max_width": 1440, "fps": 45, "bitrate_mbps": 8, "quality": 78},
        {"arm_id": "smooth_720_30", "max_width": 1024, "fps": 30, "bitrate_mbps": 4, "quality": 66},
        {"arm_id": "eco_540_24", "max_width": 800, "fps": 24, "bitrate_mbps": 2, "quality": 55},
    )

    def __init__(self) -> None:
        self._stats: dict[str, dict[str, dict[str, float]]] = {}

    def _profile_map(self, profile: str) -> dict[str, dict[str, float]]:
        p = profile if profile in ("lan", "hotspot", "usb", "cloud") else "lan"
        return self._stats.setdefault(
            p,
            {arm["arm_id"]: {"pulls": 0.0, "reward_sum": 0.0} for arm in self.ARMS},
        )

    def select_arm(self, profile: str = "lan") -> dict[str, Any]:
        pm = self._profile_map(profile)
        total_pulls = sum(v["pulls"] for v in pm.values())
        # Explore unpulled arms first, favoring profile-appropriate baseline
        order = list(self.ARMS)
        if profile == "cloud":
            order = [self.ARMS[2], self.ARMS[3], self.ARMS[4], self.ARMS[1], self.ARMS[0]]
        elif profile == "hotspot":
            order = [self.ARMS[1], self.ARMS[2], self.ARMS[3], self.ARMS[0], self.ARMS[4]]

        for arm in order:
            if pm[arm["arm_id"]]["pulls"] < 1.0:
                return {**arm, "profile": profile, "ucb_score": 1.0}

        best_arm = order[0]
        best_score = -1.0
        for arm in order:
            st = pm[arm["arm_id"]]
            mean = st["reward_sum"] / max(1.0, st["pulls"])
            bonus = math.sqrt(2.0 * math.log(max(2.0, total_pulls)) / max(1.0, st["pulls"])) * 0.35
            score = mean + bonus
            if score > best_score:
                best_score = score
                best_arm = arm
        return {**best_arm, "profile": profile, "ucb_score": round(best_score, 3)}

    def update_reward(
        self,
        profile: str,
        arm_id: str,
        *,
        latency_ms: float,
        drop_rate: float = 0.0,
    ) -> dict[str, Any]:
        pm = self._profile_map(profile)
        if arm_id not in pm:
            return {"ok": False}
        arm_meta = next((a for a in self.ARMS if a["arm_id"] == arm_id), self.ARMS[2])
        clarity_bonus = arm_meta["bitrate_mbps"] / 18.0
        lat_pen = min(0.75, max(0.0, float(latency_ms) - 18.0) / 180.0)
        drop_pen = min(1.0, max(0.0, float(drop_rate)) * 3.0)
        reward = max(0.0, min(1.0, 0.55 + 0.45 * clarity_bonus - lat_pen - drop_pen))
        st = pm[arm_id]
        st["pulls"] += 1.0
        st["reward_sum"] += reward
        return {
            "ok": True,
            "profile": profile,
            "arm_id": arm_id,
            "reward": round(reward, 3),
            "mean_reward": round(st["reward_sum"] / st["pulls"], 3),
            "pulls": int(st["pulls"]),
        }

    def summary(self) -> dict[str, Any]:
        return {
            p: self.select_arm(p)["arm_id"]
            for p in ("lan", "hotspot", "usb", "cloud")
        }

    def to_dict(self) -> dict[str, Any]:
        return {"stats": self._stats}

    def load_dict(self, data: dict[str, Any]) -> None:
        raw = data.get("stats")
        if isinstance(raw, dict):
            self._stats = raw


# ---------------------------------------------------------------------------
# 7. ThermalSlopeGuard (Rolling Linear Regression dT/dt)
# ---------------------------------------------------------------------------
class ThermalSlopeGuard:
    """Estimates dT/dt (°C/min) + CPU trend to trim load before thermal throttling."""

    def __init__(self, window: int = 24, throttle_c: float = 43.0) -> None:
        self._samples: deque[tuple[float, float, float]] = deque(maxlen=window)
        self._throttle_c = throttle_c
        self._last_result: dict[str, Any] = {
            "slope_c_per_min": 0.0,
            "cpu_slope_per_min": 0.0,
            "current_temp_c": 0.0,
            "time_to_throttle_min": None,
            "trim_recommended": False,
        }

    def observe(self, temp_c: float, cpu_percent: float = 0.0, *, ts: float | None = None) -> dict[str, Any]:
        now = float(ts if ts is not None else time.time())
        t_c = float(temp_c)
        cpu = max(0.0, min(100.0, float(cpu_percent)))
        self._samples.append((now, t_c, cpu))

        if len(self._samples) < 2:
            self._last_result = {
                "slope_c_per_min": 0.0,
                "cpu_slope_per_min": 0.0,
                "current_temp_c": round(t_c, 1),
                "time_to_throttle_min": None,
                "trim_recommended": t_c >= self._throttle_c,
            }
            return dict(self._last_result)

        t0 = self._samples[0][0]
        xs = [(s[0] - t0) / 60.0 for s in self._samples]
        ys = [s[1] for s in self._samples]
        cs = [s[2] for s in self._samples]
        x_mean = sum(xs) / len(xs)
        denom = sum((x - x_mean) ** 2 for x in xs)
        if denom > 1e-6:
            y_mean = sum(ys) / len(ys)
            c_mean = sum(cs) / len(cs)
            slope_t = sum((x - x_mean) * (y - y_mean) for x, y in zip(xs, ys)) / denom
            slope_c = sum((x - x_mean) * (c - c_mean) for x, c in zip(xs, cs)) / denom
        else:
            slope_t = 0.0
            slope_c = 0.0

        eta_throttle: float | None = None
        if t_c >= self._throttle_c:
            eta_throttle = 0.0
        elif slope_t > 0.15:
            eta_throttle = round((self._throttle_c - t_c) / slope_t, 1)

        trim = t_c >= (self._throttle_c - 2.0) or (eta_throttle is not None and eta_throttle <= 8.0) or (slope_t >= 1.2 and cpu >= 75.0)
        self._last_result = {
            "slope_c_per_min": round(slope_t, 3),
            "cpu_slope_per_min": round(slope_c, 2),
            "current_temp_c": round(t_c, 1),
            "time_to_throttle_min": eta_throttle,
            "trim_recommended": bool(trim),
        }
        return dict(self._last_result)

    def summary(self) -> dict[str, Any]:
        return dict(self._last_result)


# ---------------------------------------------------------------------------
# 8. SmartFileAutoSorter (Rule + Token Classifier + Duplicate Guard)
# ---------------------------------------------------------------------------
class SmartFileAutoSorter:
    """Classifies incoming phone files into neat folders & detects exact duplicates."""

    _IMG_EXT = {".jpg", ".jpeg", ".png", ".webp", ".heic", ".heif", ".bmp", ".gif", ".raw", ".dng"}
    _VID_EXT = {".mp4", ".mkv", ".mov", ".avi", ".webm", ".3gp", ".m4v"}
    _CODE_EXT = {".py", ".dart", ".kt", ".java", ".js", ".ts", ".cpp", ".c", ".h", ".hpp", ".cs", ".rs", ".go", ".json", ".yaml", ".yml", ".xml", ".html", ".css", ".sql", ".sh", ".ps1"}
    _ARCH_EXT = {".zip", ".rar", ".7z", ".tar", ".gz", ".bz2", ".xz", ".apk"}
    _DOC_EXT = {".doc", ".docx", ".txt", ".rtf", ".odt", ".csv", ".xls", ".xlsx", ".ppt", ".pptx", ".md"}

    def __init__(self) -> None:
        self._seen_hashes: dict[str, str] = {}

    def classify(self, filename: str, *, size_bytes: int = 0) -> str:
        name = Path(filename or "file").name
        low = name.lower()
        ext = Path(low).suffix

        if ext == ".pdf" or any(tok in low for tok in ("note", "lecture", "syllabus", "assignment", "exam", "slides", "receipt", "invoice")):
            if ext in (".pdf", ".doc", ".docx", ".ppt", ".pptx", ".txt", ".md"):
                return "Notes_PDF"
        if any(tok in low for tok in ("screenshot", "screen_shot", "screen-", "scrn_", "captured")) and ext in self._IMG_EXT:
            return "Screenshots"
        if ext in self._IMG_EXT:
            return "Photos"
        if ext in self._VID_EXT:
            return "Videos"
        if ext in self._CODE_EXT:
            return "Code"
        if ext in self._ARCH_EXT:
            return "Archives"
        if ext in self._DOC_EXT or ext == ".pdf":
            return "Documents"
        return "Documents"

    @staticmethod
    def _fingerprint_file(file_path: Path) -> str:
        h = hashlib.sha256()
        sz = file_path.stat().st_size
        h.update(str(sz).encode("ascii"))
        with file_path.open("rb") as fh:
            if sz <= 2 * 1024 * 1024:
                while chunk := fh.read(65536):
                    h.update(chunk)
            else:
                h.update(fh.read(262144))
                fh.seek(max(0, sz - 262144))
                h.update(fh.read(262144))
        return h.hexdigest()

    def check_duplicate(self, file_path: Path) -> tuple[bool, str, str]:
        """Returns (is_duplicate, existing_path_if_any, fingerprint)."""
        fp = self._fingerprint_file(file_path)
        existing = self._seen_hashes.get(fp)
        if existing is not None:
            return True, existing, fp
        return False, "", fp

    def register_file(self, file_path: Path) -> tuple[bool, str, str]:
        is_dup, existing, fp = self.check_duplicate(file_path)
        if not is_dup:
            self._seen_hashes[fp] = str(file_path)
            if len(self._seen_hashes) > 400:
                first_key = next(iter(self._seen_hashes))
                self._seen_hashes.pop(first_key, None)
        return is_dup, existing, fp

    def to_dict(self) -> dict[str, Any]:
        return {"seen_hashes": dict(list(self._seen_hashes.items())[-200:])}

    def load_dict(self, data: dict[str, Any]) -> None:
        raw = data.get("seen_hashes")
        if isinstance(raw, dict):
            self._seen_hashes = {str(k): str(v) for k, v in raw.items()}


# ---------------------------------------------------------------------------
# 9. BehavioralIntrusionScorer (Online Welford Z-Score Anomaly Scorer)
# ---------------------------------------------------------------------------
class BehavioralIntrusionScorer:
    """Detects abnormal IPC request bursts, suspicious pairing hours, and failed auth spikes."""

    def __init__(self) -> None:
        self._rates: deque[float] = deque(maxlen=60)
        self._hour_hist: list[int] = [0] * 24
        self._recent_events: deque[float] = deque(maxlen=200)
        self._failed_auth_ts: deque[float] = deque(maxlen=50)
        self._last_risk = 0.0
        self._last_reason = "Normal"

    def record_event(
        self,
        event_type: str = "ipc",
        *,
        failed_auth: bool = False,
        rate_per_min: float | None = None,
        hour: int | None = None,
        ts: float | None = None,
    ) -> dict[str, Any]:
        now = float(ts if ts is not None else time.time())
        hr = int(hour if hour is not None else time.localtime(now).tm_hour) % 24
        self._recent_events.append(now)
        if failed_auth:
            self._failed_auth_ts.append(now)

        # Compute live rate/min in last 60 seconds if not supplied directly
        if rate_per_min is None:
            cutoff = now - 60.0
            while self._recent_events and self._recent_events[0] < cutoff:
                self._recent_events.popleft()
            live_rate = float(len(self._recent_events))
        else:
            live_rate = max(0.0, float(rate_per_min))

        prev_mean = (sum(self._rates) / len(self._rates)) if self._rates else 12.0
        prev_var = (
            sum((x - prev_mean) ** 2 for x in self._rates) / max(1, len(self._rates) - 1)
            if len(self._rates) >= 5
            else 100.0
        )
        prev_std = max(4.0, math.sqrt(prev_var))
        z_rate = (live_rate - prev_mean) / prev_std if len(self._rates) >= 5 else 0.0
        # Only update normal baseline when not in an auth-failure burst (prevents poisoning)
        if not failed_auth and z_rate < 2.8:
            self._rates.append(live_rate)

        cutoff_auth = now - 120.0
        while self._failed_auth_ts and self._failed_auth_ts[0] < cutoff_auth:
            self._failed_auth_ts.popleft()
        auth_burst = len(self._failed_auth_ts)

        total_hist = sum(self._hour_hist)
        unusual_hour = (
            event_type == "pair"
            and total_hist >= 10
            and (self._hour_hist[hr] / max(1, total_hist)) < 0.02
        )
        self._hour_hist[hr] += 1

        risk = 0.0
        reasons: list[str] = []
        if z_rate > 3.0 and live_rate > 30.0:
            risk += min(0.55, (z_rate - 2.0) * 0.14)
            reasons.append(f"Request burst ({live_rate:.0f}/min)")
        if auth_burst >= 3:
            risk += min(0.85, 0.36 + (auth_burst - 2) * 0.24)
            reasons.append(f"{auth_burst} failed auth attempts")
        if unusual_hour:
            risk += 0.25
            reasons.append(f"Unusual pairing hour ({hr:02d}:00)")

        self._last_risk = round(max(0.0, min(1.0, risk)), 3)
        self._last_reason = ", ".join(reasons) if reasons else "Normal"
        return {
            "risk_score": self._last_risk,
            "flagged": self._last_risk >= 0.60,
            "reason": self._last_reason,
            "failed_auth_recent": auth_burst,
        }

    def summary(self) -> dict[str, Any]:
        return {
            "risk_score": self._last_risk,
            "flagged": self._last_risk >= 0.60,
            "reason": self._last_reason,
        }

    def to_dict(self) -> dict[str, Any]:
        return {"hour_hist": self._hour_hist}

    def load_dict(self, data: dict[str, Any]) -> None:
        hh = data.get("hour_hist")
        if isinstance(hh, list) and len(hh) == 24:
            self._hour_hist = [max(0, int(x)) for x in hh]


# ---------------------------------------------------------------------------
# 10. FalseTriggerInputFilter (Keystroke / Activity Cadence Classifier)
# ---------------------------------------------------------------------------
class FalseTriggerInputFilter:
    """Suppresses accidental hotkey misfires during rapid typing/gaming & <3s glitches."""

    def __init__(self, debounce_disconnect_sec: float = 3.0) -> None:
        self._key_times: deque[float] = deque(maxlen=20)
        self._debounce_disconnect_sec = float(debounce_disconnect_sec)
        self._suppressed_count = 0

    def record_keystroke(self, ts: float | None = None) -> None:
        now = float(ts if ts is not None else time.monotonic())
        self._key_times.append(now)

    def should_suppress_hotkey(
        self,
        shortcut: str,
        *,
        game_mode_active: bool = False,
        ts: float | None = None,
    ) -> tuple[bool, str]:
        now = float(ts if ts is not None else time.monotonic())
        recent = [t for t in self._key_times if (now - t) <= 0.8]
        is_rapid_typing = False
        if len(recent) >= 6:
            gaps = [recent[i] - recent[i - 1] for i in range(1, len(recent))]
            avg_gap = sum(gaps) / len(gaps)
            is_rapid_typing = avg_gap <= 0.11

        sc = (shortcut or "").lower()
        if game_mode_active and sc in ("ctrl+alt+p", "ctrl+alt+a"):
            self._suppressed_count += 1
            return True, f"Suppressed {shortcut} during Auto Game Mode"
        if is_rapid_typing and sc in ("ctrl+alt+p", "ctrl+alt+a"):
            self._suppressed_count += 1
            return True, f"Suppressed {shortcut} during rapid typing burst"
        return False, "Allowed"

    def should_suppress_disconnect_popup(self, disconnect_duration_sec: float) -> bool:
        if float(disconnect_duration_sec) < self._debounce_disconnect_sec:
            self._suppressed_count += 1
            return True
        return False

    def summary(self) -> dict[str, Any]:
        return {
            "suppressed_count": self._suppressed_count,
            "debounce_disconnect_sec": self._debounce_disconnect_sec,
        }


# ---------------------------------------------------------------------------
# CallerRiskLearner (Unknown / Possible Spam Call Scorer)
# ---------------------------------------------------------------------------
class CallerRiskLearner:
    """Lightweight offline spam/unknown caller risk scorer based on patterns & declines."""

    def __init__(self) -> None:
        self._declined_counts: dict[str, int] = {}

    @staticmethod
    def _norm(number: str) -> str:
        return "".join(ch for ch in str(number or "") if ch.isdigit())[-10:]

    def record_decline(self, number: str) -> None:
        key = self._norm(number)
        if key:
            self._declined_counts[key] = self._declined_counts.get(key, 0) + 1

    def score_caller(self, name: str, number: str) -> dict[str, Any]:
        clean_name = str(name or "").strip()
        clean_num = str(number or "").strip()
        digits = "".join(ch for ch in clean_num if ch.isdigit())
        is_saved = bool(
            clean_name
            and clean_name.lower() not in ("incoming call", "outgoing call", "active call", "unknown")
            and "".join(ch for ch in clean_name if ch.isdigit()) != digits
        )
        if is_saved:
            return {"risk": 0.0, "is_spam_likely": False, "tag": ""}

        risk = 0.0
        # Classic Indian/global telemarketer / toll-free / short repeated spam heuristics
        if digits.startswith(("140", "160", "1800", "1860")):
            risk += 0.55
        if len(digits) >= 8 and len(set(digits[-6:])) <= 2:
            risk += 0.35
        key = self._norm(clean_num)
        declines = self._declined_counts.get(key, 0) if key else 0
        if declines >= 2:
            risk += 0.45
        elif declines == 1:
            risk += 0.25

        risk = min(1.0, risk)
        spam_likely = risk >= 0.5
        tag = "Unknown • Possible Spam" if spam_likely else ("Unknown Caller" if clean_num else "")
        return {"risk": round(risk, 2), "is_spam_likely": spam_likely, "tag": tag}

    def to_dict(self) -> dict[str, Any]:
        return {"declined_counts": dict(self._declined_counts)}

    def load_dict(self, data: dict[str, Any]) -> None:
        raw = data.get("declined_counts")
        if isinstance(raw, dict):
            self._declined_counts = {str(k): int(v) for k, v in raw.items()}


# ---------------------------------------------------------------------------
# Unified Facade
# ---------------------------------------------------------------------------
class AdaptiveMlEngine:
    """Thread-safe container uniting all 10 offline ML modules + CallerRiskLearner."""

    def __init__(self, state_path: Path = ADAPTIVE_ML_STATE_FILE) -> None:
        self.state_path = state_path
        self._lock = threading.RLock()
        self.battery_eta = BatteryEtaRegressor()
        self.network_drop = NetworkDropPredictor()
        self.notif_importance = NotificationImportanceLearner()
        self.clipboard_intent = ClipboardIntentClassifier()
        self.feature_prewarmer = FeaturePrewarmerMarkov()
        self.mirror_bandit = MirrorQualityBandit()
        self.thermal_slope = ThermalSlopeGuard()
        self.file_sorter = SmartFileAutoSorter()
        self.intrusion_scorer = BehavioralIntrusionScorer()
        self.input_filter = FalseTriggerInputFilter()
        self.caller_risk = CallerRiskLearner()
        self._last_save_ts = 0.0
        self.load()

    def load(self) -> None:
        with self._lock:
            try:
                if self.state_path.is_file():
                    raw = json.loads(self.state_path.read_text(encoding="utf-8"))
                    if isinstance(raw, dict):
                        self.battery_eta.load_dict(raw.get("battery_eta") or {})
                        self.notif_importance.load_dict(raw.get("notif_importance") or {})
                        self.feature_prewarmer.load_dict(raw.get("feature_prewarmer") or {})
                        self.mirror_bandit.load_dict(raw.get("mirror_bandit") or {})
                        self.file_sorter.load_dict(raw.get("file_sorter") or {})
                        self.intrusion_scorer.load_dict(raw.get("intrusion_scorer") or {})
                        self.caller_risk.load_dict(raw.get("caller_risk") or {})
            except Exception:
                pass

    def save(self, *, force: bool = False) -> None:
        with self._lock:
            now = time.monotonic()
            if not force and (now - self._last_save_ts) < 20.0:
                return
            self._last_save_ts = now
            payload = {
                "version": 1,
                "saved_at": int(time.time()),
                "battery_eta": self.battery_eta.to_dict(),
                "notif_importance": self.notif_importance.to_dict(),
                "feature_prewarmer": self.feature_prewarmer.to_dict(),
                "mirror_bandit": self.mirror_bandit.to_dict(),
                "file_sorter": self.file_sorter.to_dict(),
                "intrusion_scorer": self.intrusion_scorer.to_dict(),
                "caller_risk": self.caller_risk.to_dict(),
            }
            try:
                self.state_path.parent.mkdir(parents=True, exist_ok=True)
                self.state_path.write_text(
                    json.dumps(payload, ensure_ascii=False),
                    encoding="utf-8",
                )
            except OSError:
                pass

    def summary(self) -> dict[str, Any]:
        with self._lock:
            return {
                "module_count": 10,
                "battery_eta": self.battery_eta.summary(),
                "network_drop": self.network_drop.summary(),
                "notif_importance": self.notif_importance.summary(),
                "feature_prewarmer": self.feature_prewarmer.predict_next(),
                "mirror_bandit": self.mirror_bandit.summary(),
                "thermal_slope": self.thermal_slope.summary(),
                "intrusion_scorer": self.intrusion_scorer.summary(),
                "input_filter": self.input_filter.summary(),
            }
