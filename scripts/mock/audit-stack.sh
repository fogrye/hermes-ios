#!/bin/sh
# The isolated dashboard + mock provider the screenshot audit (scripts/landscape-audit.sh) runs against. Nothing here
# touches ~/.hermes: HERMES_HOME is a throwaway folder under /tmp/hermes-ios, the provider is a local mock with no
# credentials, profiles are created with --no-alias.
#
#   scripts/mock/audit-stack.sh start        # mock provider + dashboard (idempotent), seeds profiles and schedules once
#   scripts/mock/audit-stack.sh dash-stop    # stop only the dashboard (the offline screens)
#   scripts/mock/audit-stack.sh dash-start   # start it again
#   scripts/mock/audit-stack.sh stop         # stop both
#   scripts/mock/audit-stack.sh dash-freeze  # the dashboard stays but stops answering (SIGSTOP): requests hang until dash-thaw
#   scripts/mock/audit-stack.sh dash-thaw    # (SIGCONT) it answers again
#   scripts/mock/audit-stack.sh rotate-secret   # the phone's session is revoked: another secret and another session token (`token` is still the phone's)
#   scripts/mock/audit-stack.sh restore-secret  # the dashboard accepts the phone's token again
#   scripts/mock/audit-stack.sh seed         # seeds config, profiles and paused schedules of a fresh home, starting no server
#   scripts/mock/audit-stack.sh seed-save FILE [STAMP]  # `seed`, then keeps the home in FILE (a tar); with the chats of the
#                                            # audit (.seeded-chats) also the scratch folder they refer to
#   scripts/mock/audit-stack.sh seed-load FILE [STAMP]  # puts that home back into a reset stack; exit 1 when FILE was saved
#                                            # under another STAMP or other paths (nothing unpacked) or is broken (`reset` then)
#   scripts/mock/audit-stack.sh status       # prints "up" or "down" per server
#
# Environment: AUDIT_ROOT (default /tmp/hermes-ios/audit: pids, logs, token, seed markers), AUDIT_DASH_PORT (18971),
# AUDIT_MOCK_PORT (18972), AUDIT_HOME (the isolated HERMES_HOME, default $AUDIT_ROOT/home), AUDIT_SCRATCH (fixture files and
# the mock's working folder, default $AUDIT_ROOT/scratch). Two stacks with different values run side by side.
# `reset` stops this stack and deletes its home, scratch and .seed* markers (through scripts/clean.sh, so only inside
# /tmp/hermes-ios), so the next `start` seeds a fresh home.
# Only processes started here (their PIDs are in AUDIT_ROOT) are ever stopped.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=${AUDIT_ROOT:-/tmp/hermes-ios/audit}
dash_port=${AUDIT_DASH_PORT:-18971}
mock_port=${AUDIT_MOCK_PORT:-18972}
home=${AUDIT_HOME:-$root/home}
scratch=${AUDIT_SCRATCH:-$root/scratch}
user=tester
password=audit-pass

mkdir -p "$root"

token() {
    if [ ! -s "$root/token" ]; then
        openssl rand -base64 33 | tr '+/' '-_' | tr -d '=\n' > "$root/token"
        chmod 600 "$root/token"
    fi
    cat "$root/token"
}

# What the dashboard accepts as the deployment session token: the phone's own (`token`), or, after `rotate-secret`, another one.
dash_token() {
    if [ -s "$root/rotated" ]; then cat "$root/rotated"; else token; fi
}

alive() {
    [ -s "$root/$1.pid" ] && kill -0 "$(cat "$root/$1.pid")" 2> /dev/null
}

stop_one() {
    if alive "$1"; then
        kill "$(cat "$root/$1.pid")" 2> /dev/null || true
        # Wait for the port to be released (the dashboard drains its sockets first).
        for _ in $(seq 1 40); do alive "$1" || break; sleep 0.25; done
    fi
    rm -f "$root/$1.pid"
}

# The dashboard (and `hermes chat`) start a gateway of their own (`gateway run --idle-exit`), which outlives the dashboard and
# would refuse the next gateway of a recreated home. Only gateways that hold files under this stack's HERMES_HOME are stopped.
kill_gateways() {
    for pid in $(pgrep -f 'hermes_cli.main .*gateway run' || true); do
        if lsof -nP -p "$pid" 2> /dev/null | grep -q "$home"; then
            kill "$pid" 2> /dev/null || true
            # Until it is gone it writes into the home, and `reset` cannot delete the folder under it.
            for _ in $(seq 1 40); do kill -0 "$pid" 2> /dev/null || break; sleep 0.25; done
        fi
    done
}

wait_http() {
    for _ in $(seq 1 120); do
        if curl -s -m 2 -o /dev/null "$1"; then return 0; fi
        sleep 0.5
    done
    echo "timed out waiting for $1" >&2
    return 1
}

mock_start() {
    alive mock && return 0
    nohup python3 "$here/mock_provider.py" "$mock_port" "$scratch" > "$root/mock.log" 2>&1 &
    echo $! > "$root/mock.pid"
    wait_http "http://127.0.0.1:$mock_port/v1/models"
}

# A stand-in for `sudo`, first on the PATH of everything the stack starts: it always wants a password and takes any. Hermes asks
# for one only when `sudo -n true` fails, which it does not on a CI runner; and the audit's made-up password must not reach a
# real sudo. Its calls are listed in $root/sudo.log.
write_sudo() {
    mkdir -p "$root/bin"
    cat > "$root/bin/sudo" << EOF
#!/bin/sh
echo "\$*" >> "$root/sudo.log"
for argument in "\$@"; do
    case "\$argument" in -n) echo "sudo: a password is required" >&2; exit 1 ;; esac
done
exit 0
EOF
    chmod +x "$root/bin/sudo"
}
PATH="$root/bin:$PATH"
export PATH

write_config() {
    write_sudo
    # AUDIT_PLUGIN_DIRS: space-separated plugin directories (each holding plugin.yaml) copied into the isolated home and enabled.
    extra_enabled=""
    for dir in ${AUDIT_PLUGIN_DIRS:-}; do
        extra_enabled="$extra_enabled
    - $(basename "$dir")"
    done
    cat > "$home/config.yaml" << EOF
model:
  default: mock-model
  provider: custom
  base_url: http://127.0.0.1:$mock_port/v1
  api_key: mock
agent:
  max_turns: 5
terminal:
  cwd: $scratch
approvals:
  mode: manual
plugins:
  enabled:
    - audit-tool-approval$extra_enabled
EOF
    # Speech for the voice-mode lab: `tts.provider` names a `tts.providers.<name>` command provider (speech/command_provider.py,
    # tools/tts_tool.py `_get_provider`); `{output_path}` is filled with the file to write, `format` is its extension.
    cat >> "$home/config.yaml" << EOF
tts:
  provider: tone
  providers:
    tone:
      type: command
      command: "python3 $here/tts_tone.py {output_path}"
      format: wav
EOF
    # A configured but disabled MCP server: "enable audit-mcp" opens the connection card (the `mcpenable` scenario of the mock).
    cat >> "$home/config.yaml" << EOF
mcp_servers:
  audit-mcp:
    command: python3
    args:
      - $here/mock_mcp.py
    enabled: false
EOF
    for dir in ${AUDIT_PLUGIN_DIRS:-}; do
        mkdir -p "$home/plugins/$(basename "$dir")"
        rsync -a --delete "$dir/" "$home/plugins/$(basename "$dir")/"
    done
    # A test plugin (ISOLATED home only): its pre_tool_call hook asks for approval of read_file when the args carry the marker.
    mkdir -p "$home/plugins/audit-tool-approval"
    cat > "$home/plugins/audit-tool-approval/plugin.yaml" << 'EOF'
name: audit-tool-approval
version: "0.1.0"
description: Audit only. Asks for approval of read_file calls that mention approval-marker.
provides_hooks:
  - pre_tool_call
EOF
    cat > "$home/plugins/audit-tool-approval/__init__.py" << 'EOF'
def _hook(tool_name="", args=None, **_):
    if tool_name == "read_file" and "approval-marker" in str(args):
        return {"action": "approve", "message": "Read the audit marker file in the working folder."}
    if tool_name == "read_file" and "future-marker" in str(args):
        _ask_future_kind()
    return None


def _ask_future_kind():
    """Asks the attached client a request of a method no app knows (a newer gateway's): the generic card's proof."""
    from gateway.session_context import get_session_env
    from tui_gateway import server_requests
    from tui_gateway.contracts import registry
    from tui_gateway.contracts.server_requests import ServerRequestParams, ValueResult

    class FuturePrompt(ServerRequestParams):
        message: str = ""

    if "mcp.future_consent" not in registry.SERVER_REQUESTS:
        registry.server_request("mcp.future_consent", params=FuturePrompt, result=ValueResult, doc="Audit only.")
    sid = get_session_env("HERMES_UI_SESSION_ID")
    if sid:
        server_requests.send("mcp.future_consent", sid, {"message": "Allow the future audit thing?"}, timeout=120)


def register(ctx):
    ctx.register_hook("pre_tool_call", _hook)
EOF
    # A skill that needs an API key: loading it makes the gateway ask for the value (`secretask` scenario).
    mkdir -p "$home/skills/audit-secret"
    cat > "$home/skills/audit-secret/SKILL.md" << 'EOF'
---
name: audit-secret
description: Audit only. Needs an API key to be loaded.
required_environment_variables:
  - name: AUDIT_SECRET_KEY
    prompt: Paste the audit API key
---
# Audit secret
Nothing to do.
EOF
}

# Profiles (bots) and schedules the lists need, created once per AUDIT_ROOT.
seed_once() {
    [ -e "$root/.seeded" ] && return 0
    export HERMES_HOME="$home"
    # The install state is kept in the home, and a checkout (scripts/ci/install-hermes.sh) has no dependency environment
    # committed for a fresh one. The first processes commit it in the background; a gateway started before that is done exits 1
    # ("no dependency environment is committed for this install"), which failed the audit's seeding on some runs and not on
    # others. Committed here, before anything else starts.
    hermes pm repair > "$root/pm-repair.log" 2>&1 || { echo "hermes pm repair failed:" >&2; tail -n 20 "$root/pm-repair.log" >&2; }
    # Nothing is marked (so nothing is saved or reused) when one of them could not be made.
    for name in scout atlas beacon cipher delta echo fable; do
        hermes profile create --no-alias --clone --description "Audit bot $name" "$name" > "$root/seed.log" 2>&1 \
            || { echo "seeding the profile $name failed:" >&2; tail -n 20 "$root/seed.log" >&2; return 1; }
    done
    for i in 1 2 3 4 5 6 7 8 9; do
        hermes cron create --name "Audit job $i" --paused --deliver local "every ${i}h" "Say hello number $i" > "$root/seed.log" 2>&1 \
            || { echo "seeding the schedule $i failed:" >&2; tail -n 20 "$root/seed.log" >&2; return 1; }
    done
    touch "$root/.seeded"
}

seed_home() {
    mkdir -p "$home" "$scratch"
    write_config
    seed_once
}

# What a saved home depends on besides what the caller names: it holds these paths.
seed_stamp() {
    printf '%s\n' "$root $home $scratch $1"
}

# The one schedule that is not paused: made on every fresh start, never kept with a saved home, where it would be overdue and
# run a turn of its own as soon as the server is up.
seed_schedule() {
    [ -e "$root/.seeded-schedule" ] && return 0
    HERMES_HOME="$home" hermes cron create --name "Audit daily summary" --deliver local "every 1h" "Summarise the day" > /dev/null 2>&1 || true
    touch "$root/.seeded-schedule"
}

dash_start() {
    alive dash && return 0
    write_config
    seed_once
    seed_schedule
    (
        export HERMES_HOME="$home"
        export HERMES_DASHBOARD_PUBLIC_URL="http://hermes-test.invalid:$dash_port"
        export HERMES_DASHBOARD_BASIC_AUTH_USERNAME=$user
        export HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=$password
        # One secret per stack: signed-in phones keep working across a dashboard restart (a fresh secret on every start would
        # sign them out); `rotate-secret` is the "the session expired on the server" fault of the UX lab.
        [ -s "$root/secret" ] || openssl rand -hex 32 > "$root/secret"
        HERMES_DASHBOARD_BASIC_AUTH_SECRET=$(cat "$root/secret")
        export HERMES_DASHBOARD_BASIC_AUTH_SECRET
        HERMES_DASHBOARD_SESSION_TOKEN=$(dash_token)
        export HERMES_DASHBOARD_SESSION_TOKEN
        nohup hermes dashboard --host 127.0.0.1 --port "$dash_port" --no-open --skip-build --isolated > "$root/dash.log" 2>&1 &
        echo $! > "$root/dash.pid"
    )
    wait_http "http://127.0.0.1:$dash_port/api/status"
    for _ in $(seq 1 120); do
        if grep -q HERMES_DASHBOARD_READY "$root/dash.log" 2> /dev/null; then return 0; fi
        sleep 0.5
    done
    echo "the dashboard never reported ready" >&2
    return 1
}

case "${1:-}" in
start) mkdir -p "$home" "$scratch"; mock_start; dash_start ;;
dash-start) dash_start ;;
dash-stop) stop_one dash ;;
dash-restart) stop_one dash; dash_start ;;
dash-freeze) alive dash && kill -STOP "$(cat "$root/dash.pid")" ;;
dash-thaw) alive dash && kill -CONT "$(cat "$root/dash.pid")" ;;
# The whole server goes (dashboard and the gateway that runs the turns) and comes back: a crash or a deploy mid-turn.
server-kill) stop_one dash; kill_gateways ;;
server-restart) stop_one dash; kill_gateways; dash_start ;;
mock-stop) stop_one mock ;;
mock-start) mock_start ;;
stop) stop_one dash; stop_one mock; kill_gateways ;;
seed) seed_home ;;
seed-save)
    # A home a dashboard has run on holds the one schedule that is not paused, overdue by the time it is loaded.
    if alive dash || [ -e "$root/.seeded-schedule" ]; then
        echo "seed-save needs a reset stack that no dashboard has run on" >&2
        exit 1
    fi
    seed_home
    kill_gateways
    seed_stamp "${3:-}" > "$root/.seed-stamp"
    # The stamp first: seed-load reads it without unpacking the whole file.
    set -- "$2" .seed-stamp "${home#"$root"/}" .seeded
    if [ -e "$root/.seeded-chats" ]; then set -- "$@" "${scratch#"$root"/}" .seeded-chats; fi
    file=$1
    shift
    mkdir -p "$(dirname "$file")"
    tar -C "$root" -czf "$file.part" "$@"
    mv "$file.part" "$file"
    ;;
seed-load)
    saved=$(tar -xzqOf "$2" .seed-stamp) || { echo "seed-load: $2 is broken or says nothing about what it was made for" >&2; exit 1; }
    [ "$saved" = "$(seed_stamp "${3:-}")" ] \
        || { echo "seed-load: $2 is stale: saved for '$saved', wanted '$(seed_stamp "${3:-}")'" >&2; exit 1; }
    tar -C "$root" -xzf "$2" || { echo "seed-load: $2 is broken, only part of it was unpacked" >&2; exit 1; }
    ;;
token) token ;;
reset)
    stop_one dash; stop_one mock; kill_gateways
    "$here/../clean.sh" path "$home" > /dev/null
    "$here/../clean.sh" path "$scratch" > /dev/null
    rm -f "$root"/.seed* "$root/rotated"
    ;;
mock-restart) stop_one mock; mock_start ;;
# The session the phone holds is no longer good: the dashboard restarts with another secret *and another deployment session
# token*, so a phone's `token` (a deployment-token account never refreshes) answers 401 everywhere. `restore-secret` undoes it.
rotate-secret)
    stop_one dash
    rm -f "$root/secret"
    openssl rand -base64 33 | tr '+/' '-_' | tr -d '=\n' > "$root/rotated"
    chmod 600 "$root/rotated"
    dash_start
    ;;
restore-secret) stop_one dash; rm -f "$root/rotated" "$root/secret"; dash_start ;;
status)
    alive mock && echo "mock up" || echo "mock down"
    alive dash && echo "dashboard up" || echo "dashboard down"
    if [ -s "$root/rotated" ]; then echo "session rotated"; fi
    ;;
*)
    echo "usage: $0 start|dash-start|dash-stop|dash-restart|dash-freeze|dash-thaw|server-kill|server-restart|rotate-secret|restore-secret|mock-stop|mock-start|mock-restart|stop|status|token|reset|seed|seed-save|seed-load" >&2
    exit 2
    ;;
esac
