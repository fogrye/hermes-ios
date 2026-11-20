from __future__ import annotations

import json
from dataclasses import asdict

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

from hermes_la import api
from hermes_la.config import data_dir

TOKEN = "ab" * 32
ACTIVITY = {
    "activity_id": "E1B2C3D4-0000-4000-8000-000000000001", "device_id": "dev-1", "session_id": "20261120_101010_abcdef", "profile": "atlas",
    "push_token": TOKEN.upper(), "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes", "show_tools": True,
    "base": {"chatTitle": "Fix the build", "agentName": "Atlas", "avatarFile": "atlas.png", "chatID": "20261120_101010_abcdef", "profile": "atlas"},
}


@pytest.fixture
def client(isolated_data):
    api.reset_diagnosis()
    api._registry = None
    app = FastAPI()
    app.include_router(api.router, prefix="/api/plugins/hermes-live-activity")
    return TestClient(app)


def url(path: str) -> str:
    return f"/api/plugins/hermes-live-activity{path}"


def configure(config, directory) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "config.json").write_text(json.dumps({k: v for k, v in asdict(config).items() if v}), encoding="utf-8")


def test_status_of_an_unconfigured_plugin_names_what_is_missing(client):
    body = client.get(url("/status")).json()
    assert body["plugin"] == "hermes-live-activity" and body["api"] == 1 and body["ready"] is False
    assert "not configured: key_id, team_id, key_path, bundle_id" in body["problems"][0]
    assert body["activities"] == 0


def test_status_of_a_configured_plugin_is_ready(client, config, isolated_data):
    configure(config, isolated_data)
    body = client.get(url("/status")).json()
    assert body["ready"] is True and body["problems"] == [] and body["bundle_id"] == "xyz.kuvshynov.hermes"
    assert body["transport"] in ("httpx", "curl")


def test_registering_an_activity_stores_it_and_is_idempotent(client, isolated_data):
    assert client.post(url("/activities"), json=ACTIVITY).json() == {"ok": True}
    assert client.post(url("/activities"), json={**ACTIVITY, "base": {**ACTIVITY["base"], "chatTitle": "Renamed"}}).status_code == 200
    stored = json.loads((isolated_data / "registry.json").read_text())["activities"]
    assert list(stored) == [ACTIVITY["activity_id"]]
    record = stored[ACTIVITY["activity_id"]]
    assert record["push_token"] == TOKEN  # lower-cased
    assert record["base"]["chatTitle"] == "Renamed" and record["session_id"] == ACTIVITY["session_id"]
    assert (isolated_data / "registry.json").stat().st_mode & 0o777 == 0o600


@pytest.mark.parametrize("change", [
    {"push_token": "not-hex"}, {"push_token": "ab"}, {"environment": "staging"}, {"session_id": ""}, {"activity_id": "../x"},
    {"bundle_id": "bad bundle"}, {"device_id": ""},
])
def test_malformed_registrations_are_refused(client, change):
    assert client.post(url("/activities"), json={**ACTIVITY, **change}).status_code == 422


def test_a_registration_for_another_bundle_is_refused_when_the_plugin_is_configured(client, config, isolated_data):
    configure(config, isolated_data)
    answer = client.post(url("/activities"), json={**ACTIVITY, "bundle_id": "com.example.other"})
    assert answer.status_code == 400 and "xyz.kuvshynov.hermes" in answer.json()["detail"]


def test_unregistering(client):
    client.post(url("/activities"), json=ACTIVITY)
    assert client.delete(url(f"/activities/{ACTIVITY['activity_id']}")).json() == {"ok": True, "removed": True}
    assert client.delete(url(f"/activities/{ACTIVITY['activity_id']}")).json() == {"ok": True, "removed": False}
    assert client.get(url("/status")).json()["activities"] == 0


def test_push_to_start_token_round_trip(client, isolated_data):
    body = {"token": TOKEN, "environment": "production", "bundle_id": "xyz.kuvshynov.hermes"}
    assert client.put(url("/devices/dev-1/push-to-start"), json=body).json() == {"ok": True}
    registry = json.loads((isolated_data / "registry.json").read_text())
    assert registry["devices"]["dev-1"]["push_to_start"]["token"] == TOKEN
    assert client.delete(url("/devices/dev-1/push-to-start")).status_code == 200
    assert "push_to_start" not in json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]


def test_presence_sets_a_lease_and_leaving_asks_for_a_catch_up(client, isolated_data):
    client.post(url("/activities"), json=ACTIVITY)
    before = json.loads((isolated_data / "registry.json").read_text())["activities"][ACTIVITY["activity_id"]]["sync_seq"]
    assert client.post(url("/presence"), json={"device_id": "dev-1", "foreground": True}).status_code == 200
    registry = json.loads((isolated_data / "registry.json").read_text())
    assert registry["devices"]["dev-1"]["foreground_until"] > 0
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": False})
    registry = json.loads((isolated_data / "registry.json").read_text())
    assert registry["devices"]["dev-1"]["foreground_until"] == 0
    assert registry["activities"][ACTIVITY["activity_id"]]["sync_seq"] > before


NOTIFICATIONS = {
    "token": TOKEN.upper(), "environment": "sandbox", "bundle_id": "xyz.kuvshynov.hermes", "profiles": ["atlas", " ", "scout"],
    "prefs": {"finished": False, "schedule": True}, "server": "abc123",
}


def test_status_announces_notifications(client):
    body = client.get(url("/status")).json()
    assert body["notifications"] is True and body["notification_devices"] == 0 and body["api"] == 1


def test_notification_registration_round_trip(client, isolated_data):
    assert client.put(url("/devices/dev-1/notifications"), json=NOTIFICATIONS).json() == {"ok": True}
    stored = json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]["notifications"]
    assert stored["token"] == TOKEN and stored["environment"] == "sandbox" and stored["bundle_id"] == "xyz.kuvshynov.hermes"
    assert stored["profiles"] == ["atlas", "scout"] and stored["server"] == "abc123"
    # A switch that was not sent is on.
    assert stored["prefs"] == {"needs_input": True, "finished": False, "other_client": True, "schedule": True}
    assert client.get(url("/status")).json()["notification_devices"] == 1
    assert client.put(url("/devices/dev-1/notifications"), json={**NOTIFICATIONS, "prefs": {"needs_input": False}}).status_code == 200
    again = json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]["notifications"]
    assert again["prefs"]["needs_input"] is False and again["prefs"]["finished"] is True
    assert client.delete(url("/devices/dev-1/notifications")).json() == {"ok": True}
    assert "notifications" not in json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]
    assert client.get(url("/status")).json()["notification_devices"] == 0


@pytest.mark.parametrize("change", [{"token": "zz"}, {"environment": "beta"}, {"bundle_id": "x y"}, {"prefs": {"finished": "maybe"}}])
def test_malformed_notification_registrations_are_refused(client, change):
    assert client.put(url("/devices/dev-1/notifications"), json={**NOTIFICATIONS, **change}).status_code == 422


def test_a_notification_registration_for_another_bundle_is_refused_when_configured(client, config, isolated_data):
    configure(config, isolated_data)
    answer = client.put(url("/devices/dev-1/notifications"), json={**NOTIFICATIONS, "bundle_id": "com.example.other"})
    assert answer.status_code == 400


def test_presence_names_the_chats_in_front_and_keeps_them_when_the_field_is_left_out(client, isolated_data):
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": True, "open_sessions": ["s1"]})
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": True})
    assert json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]["open_sessions"] == ["s1"]
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": True, "open_sessions": []})
    assert json.loads((isolated_data / "registry.json").read_text())["devices"]["dev-1"]["open_sessions"] == []


def test_a_second_left_announcement_of_one_departure_asks_for_one_catch_up(client, isolated_data):
    client.post(url("/activities"), json=ACTIVITY)
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": False})
    first = json.loads((isolated_data / "registry.json").read_text())["activities"][ACTIVITY["activity_id"]]["sync_seq"]
    client.post(url("/presence"), json={"device_id": "dev-1", "foreground": False})
    assert json.loads((isolated_data / "registry.json").read_text())["activities"][ACTIVITY["activity_id"]]["sync_seq"] == first


def test_the_registry_lives_under_the_root_home_not_a_profiles(monkeypatch, tmp_path):
    from hermes_la import config as cfg

    monkeypatch.delenv("HERMES_LA_DATA_DIR")
    assert cfg.root_home(tmp_path / "profiles" / "atlas") == tmp_path
    assert cfg.root_home(tmp_path) == tmp_path
    assert cfg.profile_name(tmp_path / "profiles" / "atlas") == "atlas" and cfg.profile_name(tmp_path) == ""
