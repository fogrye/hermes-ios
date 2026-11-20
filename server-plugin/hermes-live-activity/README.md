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
  that registered a push-to-start token, once the app has been away for 12 s (the app starts its own activity 8 s into a
  turn, also when it was just left, and a push-to-start then would show the turn twice). The start push carries the alert
  Apple requires, `attributes-type`, `attributes` and `input-push-token: 1` (iOS 18+: the new activity reports its own push
  token). `startedAt` in the attributes is seconds since 2001-01-01, `Date`'s default coding: ActivityKit decodes push
  payloads with a default `JSONDecoder`, so no other encoding is accepted.

## Install (on the Hermes server)

`hermes plugins install` only takes catalog entries or Git repos, so copy the folder.

**The plugin must be installed in every profile whose turns should update the activity.** Hermes loads plugins per profile
(`HERMES_HOME`): the hooks that watch a turn run in the process of the profile the chat belongs to, and a profile without
the plugin sends nothing, however well the default profile is set up (checked: a turn of profile `atlas` produced no push
until the plugin was copied into `profiles/atlas/plugins/` and enabled there). Only the APNs key and the registry are
shared: they live once, under the root home's `plugin-data/hermes-live-activity/`, whatever profile a hook runs for.

```sh
# the default profile
rsync -a --exclude tests --exclude __pycache__ server-plugin/hermes-live-activity/ ~/.hermes/plugins/hermes-live-activity/
hermes plugins enable hermes-live-activity
# and each other profile (<name> = the profile's folder under ~/.hermes/profiles)
rsync -a --exclude tests --exclude __pycache__ server-plugin/hermes-live-activity/ ~/.hermes/profiles/<name>/plugins/hermes-live-activity/
HERMES_HOME=~/.hermes/profiles/<name> hermes plugins enable hermes-live-activity
```

Install it again in a profile created later, and copy a new plugin version into every profile. Enable the plugin while
Hermes is stopped (or check that the profile's `config.yaml` still lists it afterwards: a running dashboard once wrote
its own copy of a profile's config over the change), then start the gateway and the dashboard again.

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

Trying it by hand: Simulator cannot be pushed an ActivityKit payload (`xcrun simctl push` accepts only ordinary remote
notifications), so run `python tests/fake_apns.py 19163`, set `"transport": "curl"` and
`"apns_base_url": "http://127.0.0.1:19163"` in `config.json`, and watch the pushes a Simulator app's real activity tokens
receive. The real thing needs the `.p8` key and a device (or a Simulator and `curl` against the APNs sandbox).
