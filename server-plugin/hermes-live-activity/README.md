# Hermes Live Activity plugin

Keeps the Hermes iOS app's Lock Screen / Dynamic Island activity updating while the phone is locked and the app is
suspended, by sending ActivityKit pushes through APNs (`apns-push-type: liveactivity`). Without it the activity only
updates while the app runs and shows "Updates paused" after about 30 s.

## What it does

- **Hooks** (agent process): `pre_llm_call`, tool, stream, approval, human-input, `post_llm_call`, `on_session_end` keep one
  turn state per stored session and turn it into the app's exact `ContentState` JSON
  (`tests/fixtures/content-state.json` is shared with the app's tests).
- **REST** (dashboard, behind its normal authentication) under `/api/plugins/hermes-live-activity/`:
  `GET status`, `POST activities`, `DELETE activities/{id}`, `PUT|DELETE devices/{id}/push-to-start`, `POST presence`.
  The app registers each activity's push token and identity; a server without the plugin answers 404 and the app keeps
  its local-only behaviour.
- **Sending**: ES256 provider token from your `.p8` key (reused 45 min), priority 5 for routine updates, 10 for approval /
  question / end; routine updates at most one per 4 s per activity (the newest state always follows), keep-alive every
  90 s of a quiet turn, strictly increasing `timestamp`. 410 / `BadDeviceToken` drop the registration, 403 renews the
  token once, 429/5xx are retried with back-off. Nothing secret is logged.
- **Precedence**: while the app is open it updates the activity itself and renews a 45 s lease (every 20 s); the server
  stays silent. When the app leaves (or the lease lapses) the server pushes the current state at once.
- **Push-to-start** (iOS 17.2+): a turn that runs 8 s with no activity (started on another client) opens one on devices
  that registered a push-to-start token.

## Install (on the Hermes server)

`hermes plugins install` only takes catalog entries or Git repos, so copy the folder:

```sh
rsync -a --exclude tests --exclude __pycache__ server-plugin/hermes-live-activity/ ~/.hermes/plugins/hermes-live-activity/
hermes plugins enable hermes-live-activity
# one copy + enable per profile whose turns should update the activity (hooks run per profile):
#   rsync ... ~/.hermes/profiles/<name>/plugins/hermes-live-activity/ ; HERMES_HOME=~/.hermes/profiles/<name> hermes plugins enable hermes-live-activity
```

HTTP/2 for APNs: install `h2` into Hermes' environment (declared in `plugin.yaml`; `hermes plugins install ... --yes-deps`
does it for catalog installs), otherwise the plugin uses the `curl` program (needs HTTP/2 support, standard on macOS/Linux).

Configure `~/.hermes/plugin-data/hermes-live-activity/config.json` (or env `HERMES_LA_KEY_ID`, …):

```json
{ "key_id": "ABC123DEFG", "team_id": "X6MQJZ5R84", "key_path": "/home/you/AuthKey_ABC123DEFG.p8",
  "bundle_id": "xyz.kuvshynov.hermes" }
```

Get the key at developer.apple.com → Certificates, IDs & Profiles → Keys → "+" → Apple Push Notifications service (APNs);
download the `.p8` once, note the Key ID and your Team ID. `chmod 600` it. The APNs host (sandbox / production) is chosen
per activity from the app build (development-signed → sandbox, TestFlight/App Store → production).

Restart the gateway and dashboard, then check `GET /api/plugins/hermes-live-activity/status` (`"ready": true`); the app's
Settings → Chat shows "Background Updates: On (server)".

## Tests

`python -m pytest tests` in a venv with `h2 httpx cryptography fastapi pytest` (uses a local fake APNs HTTP/2 server).
