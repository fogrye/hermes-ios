# Hermes Live Activity plugin

Keeps the Hermes iOS app's Lock Screen / Dynamic Island activity updating while the phone is locked and the app is
suspended, by sending ActivityKit pushes through APNs (`apns-push-type: liveactivity`). Without it the activity only
updates while the app runs and shows "Updates paused" after about 30 s. The same plugin, with the same key, also sends
ordinary notifications (`apns-push-type: alert`): approvals and questions you can answer from the notification, finished
replies, messages from other devices and bots, scheduled jobs (see [Notifications](#notifications)).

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
- **Notifications** (`hermes_la/notify.py`): the same hooks queue a notice per event and the dispatcher thread (once a
  second) sends it to every registered device that wants it. REST: `PUT|DELETE devices/{id}/notifications` (token,
  environment, bundle id, agents, four switches, server digest) and `POST presence` (the foreground lease and the chats in
  front of the user, `open_sessions`).

## Install (on the Hermes server)

`hermes plugins install` only takes catalog entries or Git repos, so copy the folder.

**The plugin must be installed in every profile whose turns should update the activity or send notifications** (an
approval, a finished reply, a bot's message of a profile without it is never sent). Hermes loads plugins per profile
(`HERMES_HOME`): the hooks that watch a turn run in the process of the profile the chat belongs to, and a profile without
the plugin sends nothing, however well the default profile is set up (checked: a turn of profile `atlas` produced no push
until the plugin was copied into `profiles/atlas/plugins/` and enabled there). Only the APNs key and the registry are
shared: they live once, under the root home's `plugin-data/hermes-live-activity/`, whatever profile a hook runs for. A scheduled
job's notification comes from the profile the job belongs to.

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
per activity from the app build (development-signed → sandbox, TestFlight/App Store → production). **The same key sends
the notifications** (topic `<bundle id>`; no second key, no second setting): a server that already updates Live Activities
only needs the plugin version with notifications, and the app's Settings → Notifications then shows the switches. The sandbox
or production host of a notification follows the token's own build, as for activities.

Restart the gateway and dashboard, then check `GET /api/plugins/hermes-live-activity/status` (`"ready": true`); the app's
Settings → Chat shows "Background Updates: On (server)".

## Notifications

What the app is sent (each has its own switch in the app: Settings → Notifications; a device registers only the ones on):

| Event | When | Notification |
| --- | --- | --- |
| `needs_input` | something waits for the user: an approval, a question, an MCP server's form, a connection card (enable / install / authorize an MCP server, a plugin or an account), a password, a secret value, a vault prompt, or a prompt kind a newer Hermes adds | time-sensitive, at once (a connection card after `notify_delay`). Approval: Allow Once / Deny. A question with one part and 2-4 choices: one numbered button per choice (a category's buttons are fixed in the app, so the text lists `1 Red · 2 Green · 3 Blue`). A question with one part and no or more than 4 choices: a text reply. Every other kind (several parts, a form, a connection, a password, a secret, an unknown kind): the `hermes.input` category, whose **Open** action (and a tap) opens the chat, where the app shows the card. |
| `finished` | a reply finished and its chat is not in front of the user | first line of the reply, after `notify_delay` (3 s) |
| `other_client` | a turn another client started in a chat (the first line of the message), or a bot's message in a group chat | after `notify_delay`; a group chat's title is "Group chat" |
| `schedule` | a scheduled job finished or failed | start of its output or its error, tap opens the job |

**Prompt notifications never carry sensitive text.** Only an approval, a question, an MCP server's form and a connection card put words of the prompt in the notification: Hermes already redacted the first three, and a connection's words are built here from server, plugin and account names only (`Enable MCP server: linear`; the call's arguments never hold env values or URLs). A password (`sudo`), a secret value (`secret`: its variable name and prompt), a vault prompt (site, backend) and every kind this plugin does not know say a fixed sentence (`Hermes needs a password to continue.` / `Hermes needs your input to continue.`): whatever such a prompt names stays in the chat, and the value the user types is never seen by the plugin (it travels from the phone to the gateway only). A connection call that needs no card (the server was already enabled) finishes within `notify_delay` and sends nothing; an answered or withdrawn prompt cancels its queued notice. Tests: `tests/test_prompts.py`.

**Who gets it.** A device registered for the event, whose agents include the notice's agent (none listed: every agent) and
whose chat is not in front of the user: the app announces the chats it shows with its foreground lease (45 s, renewed every
20 s; `open_sessions`). A message the user typed on that phone and left before the notice was due is not news either. The app
shows a notification itself while it is open (except for the chat in front). Sessions of platform `cron` and `bot_room` (a
group chat's hidden member sessions) and sub-agent sessions never notify as chats. A token belongs to one install: when a
device registers a token another device id still holds (a reinstall), the old id loses it, so the phone gets one push.

**Limits.** 4 KB per push (the text shrinks to fit), expiry ten minutes for an approval or question, six hours for a job,
an hour for the rest; 410 / `BadDeviceToken` drops a registration, 429/5xx are retried 3 times with back-off; the badge is the
number of approvals and questions open right now across all profiles.

**Relay mode.** A server without the `.p8` key can hand pushes to a relay that holds it. Set `relay_url` and `relay_secret`
(and `bundle_id`) in `config.json` instead of `key_id`, `team_id`, `key_path` (the direct key wins when both are set):

```json
{ "relay_url": "https://relay.example.com/push", "relay_secret": "per-server-secret", "bundle_id": "xyz.kuvshynov.hermes" }
```

Every push, Live Activity ones too, is then `POST <relay_url>` with `authorization: Bearer <relay_secret>` and the JSON
`{"device_token", "environment", "topic", "push_type", "priority", "expiration", "collapse_id"?, "payload": {…}}`; the relay
answers with APNs' own status codes and `reason` (a refused secret: 401/403, dropped and logged, nothing retried). Redirects
are not followed. To test without Apple: a relay that runs `xcrun simctl push <udid> <topic> <payload file>` for `alert`
pushes shows them on a Simulator (it cannot receive ActivityKit pushes).

**Status.** `GET /api/plugins/hermes-live-activity/status` answers `plugin`, `version`, `api`, `ready`, `problems`,
`transport` (`direct`, `curl`/`httpx`, or `relay`), `bundle_id`, `push_to_start`, `notifications` (`true` on a plugin that
sends them: the app's feature detection, a 404 or a missing field means none), `notification_devices` (registered devices),
`activities` and `last_push`.

## Tests

`python -m pytest tests` in a venv with `h2 httpx cryptography fastapi pytest` (uses a local fake APNs HTTP/2 server).

Trying it by hand: Simulator cannot be pushed an ActivityKit payload (`xcrun simctl push` accepts only ordinary remote
notifications), so run `python tests/fake_apns.py 19163`, set `"transport": "curl"` and
`"apns_base_url": "http://127.0.0.1:19163"` in `config.json`, and watch the pushes a Simulator app's real activity tokens
receive. The real thing needs the `.p8` key and a device (or a Simulator and `curl` against the APNs sandbox).
