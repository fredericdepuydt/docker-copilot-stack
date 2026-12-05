#!/usr/bin/env bash
set -euo pipefail

REPOSITORY=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
LAUNCHER="$REPOSITORY/copilot"
INSTALLER="$REPOSITORY/install"
TEST_ROOT=$(mktemp -d "/tmp/docker copilot linux tests.XXXXXX")
MOCK_BIN="$TEST_ROOT/mock-bin"
MODERN_MOCK_BIN="$TEST_ROOT/modern-mock-bin"
ARGUMENTS_FILE="$TEST_ROOT/docker-arguments"

cleanup() {
    rm -rf -- "$TEST_ROOT"
}
trap cleanup EXIT

fail() {
    echo "Test failed: $*" >&2
    exit 1
}

assert_equal() {
    local expected=$1
    local actual=$2
    local message=$3
    [[ "$expected" == "$actual" ]] ||
        fail "$message Expected '$expected', got '$actual'."
}

assert_contains() {
    local value=$1
    local expected=$2
    local message=$3
    [[ "$value" == *"$expected"* ]] ||
        fail "$message Missing '$expected'."
}

write_workspace() {
    local path=$1
    local root=$2
    local workspace=$3
    local target_setting=${4:-}

    cat >"$path" <<EOF
{
  // Names are mixed-case to verify case-insensitive matching.
  "folders": [
    {
      "name": "rOoT",
      "path": "$root",
    },
    {
      "name": "WORKSPACE",
      "path": "$workspace",
    },
  ],
  "settings": {
    $target_setting
    "url": "https://example.test/path"
  },
}
EOF
}

load_arguments() {
    mapfile -d '' -t DOCKER_ARGUMENTS <"$ARGUMENTS_FILE"
}

argument_after() {
    local name=$1
    local index
    for ((index = 0; index < ${#DOCKER_ARGUMENTS[@]}; index++)); do
        if [[ "${DOCKER_ARGUMENTS[$index]}" == "$name" ]]; then
            printf '%s' "${DOCKER_ARGUMENTS[$((index + 1))]}"
            return
        fi
    done
    fail "Docker argument '$name' was not found."
}

run_launcher() {
    local working_directory=$1
    local input=$2
    shift 2
    (
        cd -- "$working_directory"
        printf '%s' "$input" |
            PATH="$MOCK_BIN:$PATH" \
            COPILOT_TEST_ARGUMENTS="$ARGUMENTS_FILE" \
            "$LAUNCHER" "$@"
    )
}

mkdir -p -- "$MOCK_BIN"
cat >"$MOCK_BIN/docker-compose" <<'EOF'
#!/bin/sh
printf '%s\0' "$@" >"$COPILOT_TEST_ARGUMENTS"
printf '%s' "$COPILOT_BUILD_TARGET" >"$COPILOT_TEST_ARGUMENTS.target"
printf '%s' "$COPILOT_KERBEROS_ENABLED" >"$COPILOT_TEST_ARGUMENTS.kerberos"
printf '%s' "$CONTAINER_VARIANT" >"$COPILOT_TEST_ARGUMENTS.variants"
exit "${COPILOT_TEST_EXIT_CODE:-0}"
EOF
chmod +x -- "$MOCK_BIN/docker-compose"

mkdir -p -- "$MODERN_MOCK_BIN"
cat >"$MODERN_MOCK_BIN/docker" <<'EOF'
#!/bin/sh
if [ "$1" != "compose" ]; then
    echo "Expected docker compose subcommand." >&2
    exit 64
fi
shift
printf '%s\0' "$@" >"$COPILOT_TEST_ARGUMENTS"
printf '%s' "$COPILOT_BUILD_TARGET" >"$COPILOT_TEST_ARGUMENTS.target"
EOF
chmod +x -- "$MODERN_MOCK_BIN/docker"

ROOT_WITH_SPACES="$TEST_ROOT/Root With Spaces"
NESTED_WORKSPACE="$ROOT_WITH_SPACES/Applications/Area/My Application"
mkdir -p -- "$NESTED_WORKSPACE"
write_workspace "$NESTED_WORKSPACE/nested.code-workspace" "../../.." "."
run_launcher "$NESTED_WORKSPACE" "" chat --model test-model >/dev/null
assert_equal base "$(<"$ARGUMENTS_FILE.target")" "Absent setting defaults to base."
assert_equal 0 "$(<"$ARGUMENTS_FILE.kerberos")" "Kerberos is opt-in."
assert_equal base "$(<"$ARGUMENTS_FILE.variants")" "Default image variant."
load_arguments
assert_equal \
    "/workspace/Applications/Area/My Application" \
    "$(argument_after --workdir)" \
    "Nested workspace cwd."
assert_equal \
    "$ROOT_WITH_SPACES:/workspace" \
    "$(argument_after -v)" \
    "Root mount with spaces."
[[ "$(argument_after --name)" =~ ^copilot-nested-[0-9]{8}-[0-9]{6}$ ]] ||
    fail "Unexpected workspace container name: $(argument_after --name)"

environment_arguments=()
for ((index = 0; index < ${#DOCKER_ARGUMENTS[@]}; index++)); do
    if [[ "${DOCKER_ARGUMENTS[$index]}" == "-e" ]]; then
        environment_arguments+=("${DOCKER_ARGUMENTS[$((index + 1))]}")
    fi
done
assert_contains \
    "${environment_arguments[*]}" \
    "COPILOT_CONFIG_DIR=/workspace/Applications/Area/My Application/.copilot" \
    "Workspace config environment."
assert_contains "${environment_arguments[*]}" "PUID=$(id -u)" "PUID mapping."
assert_contains "${environment_arguments[*]}" "PGID=$(id -g)" "PGID mapping."

allow_index=-1
for ((index = 0; index < ${#DOCKER_ARGUMENTS[@]}; index++)); do
    [[ "${DOCKER_ARGUMENTS[$index]}" == "--allow-all-paths" ]] && allow_index=$index
done
((allow_index >= 0)) || fail "--allow-all-paths was not forwarded."
assert_equal "--yolo" "${DOCKER_ARGUMENTS[$((allow_index + 1))]}" "--yolo order."
assert_equal "chat" "${DOCKER_ARGUMENTS[$((allow_index + 2))]}" "First user argument."
assert_equal "--model" "${DOCKER_ARGUMENTS[$((allow_index + 3))]}" "Second user argument."
assert_equal "test-model" "${DOCKER_ARGUMENTS[$((allow_index + 4))]}" "Third user argument."
for argument in "${DOCKER_ARGUMENTS[@]}"; do
    [[ "$argument" != "-it" ]] || fail "Unsupported Compose -it flag was forwarded."
done

run_launcher "$NESTED_WORKSPACE" "" chat --allow-all-paths --yolo >/dev/null
load_arguments
allow_count=0
yolo_count=0
for argument in "${DOCKER_ARGUMENTS[@]}"; do
    [[ "$argument" == --allow-all-paths ]] && ((allow_count += 1))
    [[ "$argument" == --yolo ]] && ((yolo_count += 1))
done
assert_equal "1" "$allow_count" "--allow-all-paths was duplicated."
assert_equal "1" "$yolo_count" "--yolo was duplicated."

run_launcher "$NESTED_WORKSPACE" "" --stack-show-auth >/dev/null
load_arguments
assert_equal "show-auth" "${DOCKER_ARGUMENTS[-1]}" "Stack management command."
assert_equal "copilot" "${DOCKER_ARGUMENTS[-2]}" "Stack management service."
assert_contains "${environment_arguments[*]}" "PUID=$(id -u)" "PUID mapping."

(
    cd -- "$NESTED_WORKSPACE"
    PATH="$MODERN_MOCK_BIN:/usr/bin:/bin" \
        COPILOT_TEST_ARGUMENTS="$ARGUMENTS_FILE" \
        "$LAUNCHER" --help >/dev/null
)
load_arguments
assert_equal "-f" "${DOCKER_ARGUMENTS[0]}" "Modern docker compose invocation."

TARGET_DIRECTORY="$TEST_ROOT/targets"
mkdir -p -- "$TARGET_DIRECTORY"
for setting in '"dotnet"' '"base"' '""' '"   "' null; do
    write_workspace "$TARGET_DIRECTORY/target.code-workspace" "." "." \
        "\"copilot.dockerBuildTarget\": $setting,"
    COPILOT_BUILD_TARGET=dotnet run_launcher "$TARGET_DIRECTORY" "" --help >/dev/null
    expected_target=base
    [[ "$setting" != '"dotnet"' ]] || expected_target=dotnet
    assert_equal "$expected_target" "$(<"$ARGUMENTS_FILE.target")" "Workspace target $setting."
    assert_equal "$expected_target" "$(<"$ARGUMENTS_FILE.variants")" "Image variant for $setting."
done
write_workspace "$TARGET_DIRECTORY/target.code-workspace" "." "."
COPILOT_BUILD_TARGET=dotnet run_launcher "$TARGET_DIRECTORY" "" --help >/dev/null
assert_equal base "$(<"$ARGUMENTS_FILE.target")" "Absent setting overrides inherited target."
for setting in '"unknown"' '"Dotnet"' true 42 '[]' '{}'; do
    write_workspace "$TARGET_DIRECTORY/target.code-workspace" "." "." \
        "\"copilot.dockerBuildTarget\": $setting,"
    rm -f -- "$ARGUMENTS_FILE"
    if target_output=$(run_launcher "$TARGET_DIRECTORY" "" --help 2>&1); then
        fail "Invalid target $setting was accepted."
    fi
    assert_contains "$target_output" "Invalid copilot.dockerBuildTarget" "Invalid target error."
    [[ ! -e "$ARGUMENTS_FILE" ]] || fail "Invalid target invoked Compose."
done

KERBEROS_DIRECTORY="$TEST_ROOT/kerberos with spaces"
mkdir -p -- "$KERBEROS_DIRECTORY/project"
printf '[libdefaults]\n default_realm = EXAMPLE.TEST\n' >"$KERBEROS_DIRECTORY/ad config.conf"
for target in base dotnet; do
    write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "project" \
        "\"copilot.dockerBuildTarget\": \"$target\",
         \"copilot.kerberosEnabled\": true,
         \"copilot.kerberosConfig\": \"ad config.conf\","
    run_launcher "$KERBEROS_DIRECTORY" "" --help >/dev/null
    assert_equal 1 "$(<"$ARGUMENTS_FILE.kerberos")" "Kerberos build argument."
    assert_equal "$target" "$(<"$ARGUMENTS_FILE.target")" "Kerberos preserves SDK selection."
    expected_variant=kerberos
    [[ "$target" != dotnet ]] || expected_variant=kerberos-dotnet
    assert_equal "$expected_variant" "$(<"$ARGUMENTS_FILE.variants")" "Combined image variant."
    load_arguments
    assert_contains "${DOCKER_ARGUMENTS[*]}" \
        "$KERBEROS_DIRECTORY/ad config.conf:/etc/krb5.conf:ro" "Read-only config mount."
    assert_contains "${DOCKER_ARGUMENTS[*]}" \
        "KRB5CCNAME=FILE:/tmp/krb5cc_$(id -u)" "Cache follows mapped UID."
done
write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "." \
    "\"copilot.kerberosEnabled\": true,
     \"copilot.kerberosConfig\": \"$KERBEROS_DIRECTORY/ad config.conf\","
run_launcher "$KERBEROS_DIRECTORY" "" --help >/dev/null
for setting in false null; do
    write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "." \
        "\"copilot.kerberosEnabled\": $setting,"
    CONTAINER_VARIANT=kerberos-dotnet COPILOT_KERBEROS_ENABLED=1 run_launcher "$KERBEROS_DIRECTORY" "" --help >/dev/null
    assert_equal 0 "$(<"$ARGUMENTS_FILE.kerberos")" "Disabled Kerberos overrides inherited setting."
    assert_equal base "$(<"$ARGUMENTS_FILE.variants")" "Disabled Kerberos overrides inherited variant."
    load_arguments
    [[ "${DOCKER_ARGUMENTS[*]}" != *"/etc/krb5.conf"* ]] || fail "Disabled feature mounted config."
done
write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "."
COPILOT_KERBEROS_ENABLED=1 run_launcher "$KERBEROS_DIRECTORY" "" --help >/dev/null
assert_equal 0 "$(<"$ARGUMENTS_FILE.kerberos")" "Absent setting overrides inherited Kerberos."
COPILOT_KERBEROS_ENABLED=1 run_launcher "$KERBEROS_DIRECTORY" "" --stack-show-auth >/dev/null
assert_equal 0 "$(<"$ARGUMENTS_FILE.kerberos")" "Stack commands disable Kerberos."
assert_equal base "$(<"$ARGUMENTS_FILE.variants")" "Stack commands use base variant."
for setting in '"true"' 1 '[]' '{}'; do
    write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "." \
        "\"copilot.kerberosEnabled\": $setting,"
    rm -f -- "$ARGUMENTS_FILE"
    if kerberos_output=$(run_launcher "$KERBEROS_DIRECTORY" "" --help 2>&1); then
        fail "Invalid Kerberos setting $setting was accepted."
    fi
    assert_contains "$kerberos_output" "Invalid copilot.kerberosEnabled" "Invalid boolean error."
    [[ ! -e "$ARGUMENTS_FILE" ]] || fail "Invalid Kerberos setting invoked Compose."
done
for config in 'null' '""' '[]' '"missing.conf"' '"."'; do
    write_workspace "$KERBEROS_DIRECTORY/kerberos.code-workspace" "." "." \
        "\"copilot.kerberosEnabled\": true, \"copilot.kerberosConfig\": $config,"
    rm -f -- "$ARGUMENTS_FILE"
    if kerberos_output=$(run_launcher "$KERBEROS_DIRECTORY" "" --help 2>&1); then
        fail "Invalid Kerberos config $config was accepted."
    fi
    assert_contains "${kerberos_output,,}" "kerberos" "Invalid config error."
    [[ ! -e "$ARGUMENTS_FILE" ]] || fail "Invalid Kerberos config invoked Compose."
done

CREATE_DIRECTORY="$TEST_ROOT/create"
mkdir -p -- "$CREATE_DIRECTORY"
run_launcher "$CREATE_DIRECTORY" $'\n' >/dev/null
[[ -f "$CREATE_DIRECTORY/$(basename -- "$CREATE_DIRECTORY").code-workspace" ]] ||
    fail "Default workspace file was not created."
load_arguments
assert_equal "/workspace" "$(argument_after --workdir)" "Default workspace cwd."
assert_equal "--banner" "${DOCKER_ARGUMENTS[-1]}" "Default Copilot argument."
assert_equal base "$(<"$ARGUMENTS_FILE.target")" "Created workspace defaults to base."

DECLINE_DIRECTORY="$TEST_ROOT/decline"
mkdir -p -- "$DECLINE_DIRECTORY"
decline_output=$(run_launcher "$DECLINE_DIRECTORY" $'n\n')
[[ ! -e "$DECLINE_DIRECTORY/$(basename -- "$DECLINE_DIRECTORY").code-workspace" ]] ||
    fail "Declining workspace creation still created a file."
assert_contains "$decline_output" "<current directory defaults>" "Default workspace display."
assert_equal base "$(<"$ARGUMENTS_FILE.target")" "No workspace defaults to base."

MULTIPLE_DIRECTORY="$TEST_ROOT/multiple"
mkdir -p -- "$MULTIPLE_DIRECTORY/selected"
write_workspace "$MULTIPLE_DIRECTORY/a.code-workspace" "." "."
write_workspace "$MULTIPLE_DIRECTORY/b.code-workspace" "." "selected"
run_launcher "$MULTIPLE_DIRECTORY" $'2\n' >/dev/null
load_arguments
assert_equal "/workspace/selected" "$(argument_after --workdir)" "Workspace selection."

OUTSIDE_DIRECTORY="$TEST_ROOT/outside"
mkdir -p -- "$OUTSIDE_DIRECTORY/root" "$OUTSIDE_DIRECTORY/sibling"
write_workspace "$OUTSIDE_DIRECTORY/outside.code-workspace" "root" "sibling"
if outside_output=$(run_launcher "$OUTSIDE_DIRECTORY" "" 2>&1); then
    fail "Workspace outside Root was accepted."
fi
assert_contains "$outside_output" "is outside Root" "Outside Root error."

INVALID_DIRECTORY="$TEST_ROOT/invalid"
mkdir -p -- "$INVALID_DIRECTORY"
printf '{ "folders": [ }' >"$INVALID_DIRECTORY/invalid.code-workspace"
if invalid_output=$(run_launcher "$INVALID_DIRECTORY" "" 2>&1); then
    fail "Invalid workspace JSON was accepted."
fi
assert_contains \
    "$invalid_output" \
    "Invalid or unreadable workspace JSON" \
    "Invalid JSON error."

FAILURE_DIRECTORY="$TEST_ROOT/failure"
mkdir -p -- "$FAILURE_DIRECTORY"
write_workspace "$FAILURE_DIRECTORY/failure.code-workspace" "." "."
set +e
failure_output=$(
    cd -- "$FAILURE_DIRECTORY"
    PATH="$MOCK_BIN:$PATH" \
        COPILOT_TEST_ARGUMENTS="$ARGUMENTS_FILE" \
        COPILOT_TEST_EXIT_CODE=17 \
        "$LAUNCHER" --help 2>&1
)
failure_status=$?
set -e
assert_equal "17" "$failure_status" "Compose exit code."
assert_contains "$failure_output" "exited with code 17" "Compose failure message."

LEGACY_BIN="$TEST_ROOT/legacy-bin"
mkdir -p -- "$LEGACY_BIN"
ln -s -- "$LAUNCHER" "$LEGACY_BIN/copilot"
(
    cd -- "$NESTED_WORKSPACE"
    PATH="$MOCK_BIN:$PATH" \
        COPILOT_TEST_ARGUMENTS="$ARGUMENTS_FILE" \
        "$LEGACY_BIN/copilot" --help >/dev/null
)
load_arguments
assert_equal \
    "$REPOSITORY/docker-compose.yaml" \
    "$(argument_after -f)" \
    "Legacy symlink Compose path."

INSTALL_HOME="$TEST_ROOT/install-home"
INSTALL_DIRECTORY="$INSTALL_HOME/local bin"
PROFILE="$INSTALL_HOME/.bashrc"
mkdir -p -- "$INSTALL_HOME"
printf 'export EXISTING_SETTING=1\n' >"$PROFILE"
mkdir -p -- "$INSTALL_DIRECTORY"
ln -s -- "$LAUNCHER" "$INSTALL_DIRECTORY/copilot"
for run in 1 2; do
    HOME="$INSTALL_HOME" \
        SHELL=/bin/bash \
        PATH=/usr/bin:/bin \
        COPILOT_INSTALL_DIR="$INSTALL_DIRECTORY" \
        COPILOT_PROFILE="$PROFILE" \
        "$INSTALLER" >/dev/null
done

[[ ! -e "$INSTALL_DIRECTORY/copilot" ]] ||
    fail "Legacy launcher symlink was not removed."
marker_count=$(grep -Fxc "# >>> docker copilot launcher >>>" "$PROFILE")
assert_equal "1" "$marker_count" "Installer idempotency."
assert_contains "$(<"$PROFILE")" "copilot() {" "Installed Copilot function."
assert_contains "$(<"$PROFILE")" "$LAUNCHER" "Installed launcher path."
assert_contains "$(<"$PROFILE")" "EXISTING_SETTING=1" "Existing profile content."

FUNCTION_WORKSPACE="$TEST_ROOT/function-workspace"
mkdir -p -- "$FUNCTION_WORKSPACE"
write_workspace "$FUNCTION_WORKSPACE/function.code-workspace" "." "."
(
    cd -- "$FUNCTION_WORKSPACE"
    PATH="$MOCK_BIN:$PATH"
    COPILOT_TEST_ARGUMENTS="$ARGUMENTS_FILE"
    export PATH COPILOT_TEST_ARGUMENTS
    source "$PROFILE"
    copilot --help >/dev/null
)
load_arguments
assert_equal \
    "$FUNCTION_WORKSPACE:/workspace" \
    "$(argument_after -v)" \
    "Installed function current working directory."

ENTRYPOINT_TEST_ROOT="$TEST_ROOT/entrypoint"
mkdir -p -- "$ENTRYPOINT_TEST_ROOT"
ENTRYPOINT="$REPOSITORY/build/copilot/entrypoint.sh" \
    ENTRYPOINT_TEST_ROOT="$ENTRYPOINT_TEST_ROOT" \
    bash -s <<'BASH'
set -euo pipefail
COPILOT_ENTRYPOINT_LIBRARY_ONLY=1 source "$ENTRYPOINT"

STACK_CONFIG_DIR="$ENTRYPOINT_TEST_ROOT/stack-config"
AUTH_CONFIG_FILE="$STACK_CONFIG_DIR/auth.env"
COPILOT_CONFIG_DIR="$ENTRYPOINT_TEST_ROOT/default-workspace/.copilot"
USER_HOME=

write_values() {
    AUTH_MODE=$1
    AUTH_PROVIDER_TYPE=$2
    AUTH_PROVIDER_BASE_URL=$3
    AUTH_PROVIDER_API_KEY=$4
    AUTH_MODEL=$5
    AUTH_OFFLINE=$6
    write_auth_config
}

# The prompt newline belongs on stderr, never in the captured secret.
captured_secret=$(read_secret_value "Test key: " optional <<<'fixture-key')
[[ "$captured_secret" == fixture-key ]]
captured_secret=$(read_secret_value "Test key: " optional <<<'')
[[ -z "$captured_secret" ]]
captured_secret=$(read_secret_value "Test key: " required <<<' key with spaces ')
[[ "$captured_secret" == ' key with spaces ' ]]

# Retry invalid provider details before asking for a key, then persist the wizard values.
AUTH_MODE=byok
configure_byok_values >/dev/null <<'INPUT'
openai\
openai
litellm.automation:4000/v1
http://litellm.automation:4000/v1
Personal: gpt-5.6-terra
fixture-key
y
INPUT
[[ "$AUTH_PROVIDER_TYPE" == openai ]]
[[ "$AUTH_PROVIDER_BASE_URL" == http://litellm.automation:4000/v1 ]]
[[ "$AUTH_MODEL" == 'Personal: gpt-5.6-terra' ]]
[[ "$AUTH_PROVIDER_API_KEY" == fixture-key && "$AUTH_OFFLINE" == true ]]
write_auth_config
read_auth_config "$AUTH_CONFIG_FILE"
[[ "$AUTH_PROVIDER_API_KEY" == fixture-key && "$AUTH_OFFLINE" == true ]]

write_values github "" "" "" "" false
clear_stack_auth_environment
load_auth >/dev/null
[[ ! -v COPILOT_GITHUB_TOKEN && ! -v COPILOT_PROVIDER_TYPE && ! -v COPILOT_PROVIDER_BASE_URL && ! -v COPILOT_OFFLINE ]]
[[ "$(<"$AUTH_CONFIG_FILE")" != *COPILOT_GITHUB_TOKEN* ]]
[[ "$COPILOT_CONFIG_DIR" != "$STACK_CONFIG_DIR" ]]
printf 'COPILOT_STACK_AUTH_MODE=github\nCOPILOT_PROVIDER_TYPE=openai\nCOPILOT_PROVIDER_BASE_URL=https://stale.example.test/v1\n' >"$STACK_CONFIG_DIR/github-stale.env"
read_auth_config "$STACK_CONFIG_DIR/github-stale.env"
validate_auth_config
[[ -z "$AUTH_PROVIDER_TYPE" && -z "$AUTH_PROVIDER_BASE_URL" && "$AUTH_OFFLINE" == false ]]
printf 'COPILOT_STACK_AUTH_MODE=github\n' >"$STACK_CONFIG_DIR/github-minimal.env"
read_auth_config "$STACK_CONFIG_DIR/github-minimal.env"
validate_auth_config
[[ "$AUTH_MODE" == github && "$AUTH_OFFLINE" == false ]]
is_copilot_login_command copilot --allow-all-paths --yolo login
is_copilot_login_command copilot --model auto login
if is_copilot_login_command copilot --allow-all-paths --yolo chat; then
    echo "A non-login Copilot command bypassed stack authentication." >&2
    exit 1
fi
if is_copilot_login_command copilot --prompt login; then
    echo "A prompt value bypassed stack authentication." >&2
    exit 1
fi
if is_copilot_login_command copilot --prompt=login; then
    echo "An inline prompt value bypassed stack authentication." >&2
    exit 1
fi
printf 'COPILOT_STACK_AUTH_MODE=github\nCOPILOT_GITHUB_TOKEN=legacy-token\nCOPILOT_PROVIDER_TYPE=\nCOPILOT_PROVIDER_BASE_URL=\nCOPILOT_PROVIDER_API_KEY=\nCOPILOT_MODEL=\nCOPILOT_OFFLINE=false\n' >"$STACK_CONFIG_DIR/legacy.env"
read_auth_config "$STACK_CONFIG_DIR/legacy.env"
write_values github "" "" "" "" false
[[ "$(<"$AUTH_CONFIG_FILE")" != *COPILOT_GITHUB_TOKEN* ]]

write_values byok openai http://localhost:11434 "" llama3 true
clear_stack_auth_environment
load_auth >/dev/null
[[ ! -v COPILOT_GITHUB_TOKEN && "${COPILOT_PROVIDER_TYPE:-}" == openai ]]
[[ "${COPILOT_OFFLINE:-}" == true ]]

write_values hybrid openai https://litellm.example.test/v1 provider-key model-alias false
clear_stack_auth_environment
load_auth >/dev/null
[[ ! -v COPILOT_GITHUB_TOKEN ]]
[[ "${COPILOT_PROVIDER_API_KEY:-}" == provider-key ]]
[[ ! -v COPILOT_OFFLINE ]]

summary=$(show_auth)
[[ "$summary" != *provider-key* ]]

before_failure=$(<"$AUTH_CONFIG_FILE")
AUTH_OFFLINE=true
if write_auth_config; then
    echo "Hybrid offline mode was accepted." >&2
    exit 1
fi
[[ "$(<"$AUTH_CONFIG_FILE")" == "$before_failure" ]]

for invalid_mode in invalid byok; do
    AUTH_MODE=$invalid_mode
    AUTH_PROVIDER_TYPE=
    AUTH_PROVIDER_BASE_URL=
    AUTH_PROVIDER_API_KEY=
    AUTH_MODEL=
    AUTH_OFFLINE=false
    if [[ "$invalid_mode" == byok ]]; then
        AUTH_PROVIDER_TYPE=unsupported
        AUTH_PROVIDER_BASE_URL=https://provider.example.test
        AUTH_MODEL=model
    fi
    if validate_auth_config; then
        echo "Invalid authentication configuration was accepted." >&2
        exit 1
    fi
done

AUTH_MODE=byok
AUTH_PROVIDER_TYPE=openai
AUTH_PROVIDER_BASE_URL=
AUTH_PROVIDER_API_KEY=
AUTH_MODEL=
AUTH_OFFLINE=false
if validate_auth_config; then
    echo "Missing provider URL and model were accepted." >&2
    exit 1
fi

printf 'COPILOT_STACK_AUTH_MODE=github\r\n' >"$STACK_CONFIG_DIR/cr.env"
if read_auth_config "$STACK_CONFIG_DIR/cr.env"; then
    echo "CR-containing configuration was accepted." >&2
    exit 1
fi

AUTH_MODE=$'github\ninvalid'
AUTH_PROVIDER_TYPE=
AUTH_PROVIDER_BASE_URL=
AUTH_PROVIDER_API_KEY=
AUTH_MODEL=
AUTH_OFFLINE=false
if validate_auth_config; then
    echo "Line-feed-containing authentication value was accepted." >&2
    exit 1
fi

WORKSPACE="$ENTRYPOINT_TEST_ROOT/workspace"
COPILOT_CONFIG_DIR="$WORKSPACE/.copilot"
mkdir -p -- "$COPILOT_CONFIG_DIR" "$STACK_CONFIG_DIR"

(
    STACK_CONFIG_DIR="$ENTRYPOINT_TEST_ROOT/fresh-stack"
    COPILOT_CONFIG_DIR="$ENTRYPOINT_TEST_ROOT/fresh-workspace/.copilot"
    setup_central_config_link
    [[ -f "$COPILOT_CONFIG_DIR/config.json" && ! -e "$STACK_CONFIG_DIR/config.json" ]]
    node -e 'if (Object.keys(require(process.argv[1])).length) process.exit(1)' "$COPILOT_CONFIG_DIR/config.json"

    # Empty files are uninitialized state; the central file remains untouched.
    : >"$STACK_CONFIG_DIR/config.json"
    : >"$COPILOT_CONFIG_DIR/config.json"
    setup_central_config_link
    [[ ! -s "$STACK_CONFIG_DIR/config.json" ]]
    node -e 'if (Object.keys(require(process.argv[1])).length) process.exit(1)' "$COPILOT_CONFIG_DIR/config.json"

    printf '\357\273\277{"central":"preserved"}\n' >"$STACK_CONFIG_DIR/config.json"
    printf '\357\273\277 \r\n' >"$COPILOT_CONFIG_DIR/config.json"
    cp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"
    setup_central_config_link
    cmp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"
    node -e 'if (require(process.argv[1]).central !== "preserved") process.exit(1)' "$COPILOT_CONFIG_DIR/config.json"

    # Copilot writes a leading comment header to its managed config.json.
    printf '\357\273\277// User settings belong in settings.json.\r\n// This file is managed automatically.\r\n{"central":"preserved"}\n' >"$STACK_CONFIG_DIR/config.json"
    printf '// User settings belong in settings.json.\n// This file is managed automatically.\n{"url":"https://example.test/path//value","central":"old"}\n' >"$COPILOT_CONFIG_DIR/config.json"
    cp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"
    setup_central_config_link
    cmp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"
    node -e '
const config = require(process.argv[1]);
if (config.central !== "preserved" || config.url !== "https://example.test/path//value") process.exit(1);
' "$COPILOT_CONFIG_DIR/config.json"
    link_central_config_for_login
    [[ -L "$COPILOT_CONFIG_DIR/config.json" ]]
    node -e '
const config = require(process.argv[1]);
if (config.central !== "preserved" || JSON.stringify(config.trusted_folders) !== JSON.stringify(["/workspace"])) process.exit(1);
' "$STACK_CONFIG_DIR/config.json"
    setup_central_config_link
    cp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"

    # Invalid nonempty JSON must fail, without rewriting either source file.
    for invalid_config in '{bad-json' '[]' 'null' $'// Managed header\n{bad-json'; do
        printf '%s' "$invalid_config" >"$COPILOT_CONFIG_DIR/config.json"
        if setup_central_config_link 2>"$ENTRYPOINT_TEST_ROOT/config-error"; then
            echo "Invalid workspace config was accepted." >&2
            exit 1
        fi
        [[ "$(<"$COPILOT_CONFIG_DIR/config.json")" == "$invalid_config" ]]
        grep -q 'workspace config.json is unreadable or invalid' "$ENTRYPOINT_TEST_ROOT/config-error"
        cmp -- "$STACK_CONFIG_DIR/config.json" "$STACK_CONFIG_DIR/original.json"
    done
    printf '{}\n' >"$COPILOT_CONFIG_DIR/config.json"
    printf '{bad-json' >"$STACK_CONFIG_DIR/config.json"
    if setup_central_config_link 2>"$ENTRYPOINT_TEST_ROOT/config-error"; then
        echo "Invalid central config was accepted." >&2
        exit 1
    fi
    grep -q 'central config.json is unreadable or invalid' "$ENTRYPOINT_TEST_ROOT/config-error"
    [[ "$(<"$COPILOT_CONFIG_DIR/config.json")" == '{}' ]]
    [[ "$(<"$STACK_CONFIG_DIR/config.json")" == '{bad-json' ]]
    if link_central_config_for_login 2>/dev/null; then
        echo "Login accepted invalid central config." >&2
        exit 1
    fi
    [[ ! -L "$COPILOT_CONFIG_DIR/config.json" ]]
)

printf '{"central":"forced","trusted_folders":["/workspace"]}\n' >"$STACK_CONFIG_DIR/config.json"
printf '{"workspaceOnly":"preserved","central":"workspace-value","trusted_folders":["/workspace/project"]}\n' >"$COPILOT_CONFIG_DIR/config.json"
setup_central_config_link
[[ ! -L "$COPILOT_CONFIG_DIR/config.json" ]]
printf 'workspace-state' >"$COPILOT_CONFIG_DIR/session-store.db"
node -e '
const fs = require("fs");
const central = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
const workspace = JSON.parse(fs.readFileSync(process.argv[2], "utf8"));
if (central.central !== "forced" || central.workspaceOnly || central.trusted_folders[0] !== "/workspace") process.exit(1);
if (workspace.central !== "forced" || workspace.workspaceOnly !== "preserved" || workspace.trusted_folders[0] !== "/workspace") process.exit(1);
' "$STACK_CONFIG_DIR/config.json" "$COPILOT_CONFIG_DIR/config.json"
[[ "$(<"$COPILOT_CONFIG_DIR/session-store.db")" == workspace-state ]]

SECOND_WORKSPACE="$ENTRYPOINT_TEST_ROOT/second-workspace"
COPILOT_CONFIG_DIR="$SECOND_WORKSPACE/.copilot"
mkdir -p -- "$COPILOT_CONFIG_DIR"
printf '{"secondWorkspaceOnly":"preserved","central":"old"}\n' >"$COPILOT_CONFIG_DIR/config.json"
printf 'second-workspace-state' >"$COPILOT_CONFIG_DIR/session-store.db"
setup_central_config_link
[[ ! -L "$COPILOT_CONFIG_DIR/config.json" ]]
[[ "$(<"$COPILOT_CONFIG_DIR/session-store.db")" == second-workspace-state ]]
node -e '
const fs = require("fs");
const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (value.central !== "forced" || value.secondWorkspaceOnly !== "preserved" || value.trusted_folders[0] !== "/workspace") process.exit(1);
' "$COPILOT_CONFIG_DIR/config.json"

link_central_config_for_login
[[ -L "$COPILOT_CONFIG_DIR/config.json" ]]
[[ "$(readlink -- "$COPILOT_CONFIG_DIR/config.json")" == "$STACK_CONFIG_DIR/config.json" ]]
node -e '
const fs = require("fs");
const value = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (value.trusted_folders.length !== 1 || value.trusted_folders[0] !== "/workspace") process.exit(1);
' "$STACK_CONFIG_DIR/config.json"
setup_central_config_link
[[ ! -L "$COPILOT_CONFIG_DIR/config.json" ]]

write_values github "" "" "" "" false
printf 'keep' >"$WORKSPACE/.copilot-state"
reset_auth --yes >/dev/null
[[ ! -e "$AUTH_CONFIG_FILE" ]] || exit 1
[[ -f "$WORKSPACE/.copilot-state" ]]

[[ -x "$ENTRYPOINT" ]]
if grep -q $'\r' "$ENTRYPOINT"; then
    echo "Entrypoint contains CRLF line endings." >&2
    exit 1
fi
BASH

echo "All Linux Copilot launcher tests passed."
