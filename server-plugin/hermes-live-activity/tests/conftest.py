from __future__ import annotations

import sys
from pathlib import Path

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

ROOT = Path(__file__).resolve().parent.parent
for path in (ROOT, Path(__file__).resolve().parent):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

from hermes_la.config import Config  # noqa: E402


class Clock:
    def __init__(self, now: float = 1_800_000_000.0) -> None:
        self.now = now

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> float:
        self.now += seconds
        return self.now


@pytest.fixture
def clock() -> Clock:
    return Clock()


@pytest.fixture
def key_path(tmp_path: Path) -> Path:
    """A throwaway `AuthKey_<id>.p8` (PKCS#8 EC P-256), the format developer.apple.com hands out."""
    key = ec.generate_private_key(ec.SECP256R1())
    path = tmp_path / "AuthKey_ABC123DEFG.p8"
    path.write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    path.chmod(0o600)
    path.with_suffix(".pub").write_bytes(key.public_key().public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo))
    return path


@pytest.fixture
def config(key_path: Path) -> Config:
    return Config(key_id="ABC123DEFG", team_id="TEAM123456", key_path=str(key_path), bundle_id="xyz.kuvshynov.hermes", transport="httpx")


@pytest.fixture(autouse=True)
def isolated_data(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    directory = tmp_path / "plugin-data"
    monkeypatch.setenv("HERMES_LA_DATA_DIR", str(directory))
    for name in ("KEY_ID", "TEAM_ID", "KEY_PATH", "BUNDLE_ID", "TRANSPORT", "APNS_BASE_URL", "CA_BUNDLE"):
        monkeypatch.delenv(f"HERMES_LA_{name}", raising=False)
    return directory
