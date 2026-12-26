"""Settings, profile and secrets, read fresh so edits apply without a restart."""
import os
from pathlib import Path

import yaml

ROOT = Path(os.environ.get("JOBMANAGER_ROOT", Path(__file__).resolve().parent.parent))


def settings() -> dict:
    return yaml.safe_load((ROOT / "config/settings.yaml").read_text())


def profile() -> dict:
    return yaml.safe_load((ROOT / "config/profile.yaml").read_text())


def data_dir() -> Path:
    path = Path(os.environ.get("JOBMANAGER_DATA", ROOT / "data"))
    path.mkdir(parents=True, exist_ok=True)
    return path


def secret(name: str) -> str:
    if os.environ.get(name):
        return os.environ[name]
    env = ROOT / ".env"
    if env.exists():
        for line in env.read_text().splitlines():
            key, sep, value = line.partition("=")
            if sep and key.strip() == name:
                return value.strip().strip("\"'")
    return ""


def mail_password(name="GMAIL_APP_PASSWORD") -> str:
    """The Gmail app password, or "" if what's saved isn't one. A normal password is never sent anywhere."""
    text = "".join(secret(name).split())  # Google shows it in groups of four
    return text if len(text) == 16 and text.isascii() and text.isalpha() else ""


def mail_ready() -> bool:
    return bool(secret("GMAIL_ADDRESS") and mail_password())


def alerts_mail():
    """A second Gmail that is only read for job alerts: its address and app password, or None."""
    address, password = secret("ALERTS_GMAIL_ADDRESS"), mail_password("ALERTS_GMAIL_APP_PASSWORD")
    return (address, password) if address and password else None
