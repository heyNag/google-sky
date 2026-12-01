#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"
PROVISION="$REPO_ROOT/infra/tailscale/provision-us-west1.sh"
STARTUP="$REPO_ROOT/infra/tailscale/startup.sh"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gsky-exit-test.XXXXXX")"
cleanup() {
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

PASS=0
FAIL=0

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $msg" >&2
    echo "  expected substring: $needle" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_not_contains() {
  local haystack="$1"
  local needle="$2"
  local msg="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $msg" >&2
    echo "  unexpected substring: $needle" >&2
    FAIL=$((FAIL + 1))
  fi
}

assert_eq() {
  local actual="$1"
  local expected="$2"
  local msg="$3"
  if [[ "$actual" == "$expected" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: $msg (expected '$expected', got '$actual')" >&2
    FAIL=$((FAIL + 1))
  fi
}

setup_mock_env() {
  local case_dir="$1"
  mkdir -p "$case_dir/bin" "$case_dir/config"
  cat > "$case_dir/config/config.env" <<'EOF'
GSKY_BILLING_ACCOUNT="000000-111111-222222"
GSKY_CURRENCY="INR"
GSKY_BUDGET_ID="budget-001"
GSKY_INFRA_PROJECT="demo-infra"
GSKY_PROJECTS="demo-infra,demo-ai,demo-apps,demo-lab"
GSKY_REGION="asia-south1"
GSKY_INFRA_CUTOFF_MULTIPLIER="1.2"
EOF

  cat > "$case_dir/bin/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail

scenario="${MOCK_SCENARIO:?}"
log_file="${MOCK_LOG:?}"
state_dir="${MOCK_STATE_DIR:?}"

printf '%s\n' "$*" >> "$log_file"

cmd="${1:-} ${2:-} ${3:-}"
tab=$'\t'

zones=""
for arg in "$@"; do
  case "$arg" in
    --zones=*) zones="${arg#--zones=}" ;;
  esac
done

case "$scenario" in
  provision_fresh|provision_authkey)
    case "$cmd" in
      "services list "*)
        exit 0
        ;;
      "services enable "*)
        exit 0
        ;;
      "compute firewall-rules describe")
        exit 1
        ;;
      "compute firewall-rules create")
        exit 0
        ;;
      "compute instances describe")
        exit 1
        ;;
      "compute instances create")
        exit 0
        ;;
      "compute ssh "*)
        stdin_data="$(cat)"
        printf '%s' "$stdin_data" > "$state_dir/ssh_stdin.txt"
        count=0
        if [[ -f "$state_dir/ssh_attempts" ]]; then
          count="$(cat "$state_dir/ssh_attempts")"
        fi
        count=$((count + 1))
        printf '%s' "$count" > "$state_dir/ssh_attempts"
        # Simulate transient SSH startup failure on first attempt
        if [[ "$count" -eq 1 ]]; then
          echo "ERROR: (gcloud.compute.ssh) Connection refused" >&2
          exit 255
        fi
        echo "Tailscale up OK"
        exit 0
        ;;
    esac
    ;;

  provision_existing)
    case "$cmd" in
      "services list "*)
        echo "compute.googleapis.com"
        exit 0
        ;;
      "compute firewall-rules describe")
        exit 0
        ;;
      "compute instances describe")
        exit 0
        ;;
    esac
    ;;

  exit_list_mixed)
    case "$cmd" in
      "compute instances list")
        printf 'ts-exit-us-west1%sus-west1-b%se2-micro%sRUNNING%s34.1.2.3\n' "$tab" "$tab" "$tab" "$tab"
        printf 'ts-exit-backup%sus-central1-a%se2-micro%sTERMINATED%s\n' "$tab" "$tab" "$tab" "$tab"
        exit 0
        ;;
    esac
    ;;

  exit_list_empty)
    case "$cmd" in
      "compute instances list")
        echo "Listed 0 items." >&2
        exit 0
        ;;
    esac
    ;;

  exit_compute_disabled)
    case "$cmd" in
      "compute instances list")
        echo "ERROR: Compute Engine API has not been used in project demo-infra before or it is disabled." >&2
        echo "  reason: SERVICE_DISABLED" >&2
        exit 1
        ;;
    esac
    ;;

  exit_stopped)
    case "$cmd" in
      "compute instances list")
        printf 'us-west1-b%sTERMINATED\n' "$tab"
        exit 0
        ;;
      "compute instances start")
        exit 0
        ;;
    esac
    ;;

  exit_running)
    case "$cmd" in
      "compute instances list")
        printf 'us-west1-b%sRUNNING\n' "$tab"
        exit 0
        ;;
      "compute instances stop")
        exit 0
        ;;
    esac
    ;;

  exit_not_found)
    case "$cmd" in
      "compute instances list")
        exit 0
        ;;
    esac
    ;;

  exit_duplicate)
    case "$cmd" in
      "compute instances list")
        if [[ "$zones" == "us-west1-b" ]]; then
          printf 'us-west1-b%sRUNNING\n' "$tab"
        else
          printf 'us-west1-b%sRUNNING\n' "$tab"
          printf 'us-central1-a%sRUNNING\n' "$tab"
        fi
        exit 0
        ;;
      "compute instances stop")
        exit 0
        ;;
    esac
    ;;
esac
MOCK
  chmod +x "$case_dir/bin/gcloud"
}

run_cmd() {
  local name="$1"
  local scenario="$2"
  shift 2
  local case_dir="$TMP_ROOT/$name"
  setup_mock_env "$case_dir"
  mkdir -p "$case_dir/state"

  local out_file="$case_dir/stdout.txt"
  local err_file="$case_dir/stderr.txt"
  local log_file="$case_dir/gcloud.log"
  : > "$log_file"

  local rc=0
  PATH="$case_dir/bin:$PATH" \
    GSKY_CONFIG_DIR="$case_dir/config" \
    MOCK_SCENARIO="$scenario" \
    MOCK_LOG="$log_file" \
    MOCK_STATE_DIR="$case_dir/state" \
    "$@" >"$out_file" 2>"$err_file" || rc=$?

  LAST_RC="$rc"
  LAST_OUT="$(cat "$out_file")"
  LAST_ERR="$(cat "$err_file")"
  LAST_LOG="$(cat "$log_file")"
  LAST_STATE_DIR="$case_dir/state"
}

# --- Startup script sanity checks ---
startup_src="$(cat "$STARTUP")"
assert_contains "$startup_src" "net.ipv4.ip_forward = 1" "startup: enables IPv4 forwarding"
assert_contains "$startup_src" "net.ipv6.conf.all.forwarding = 1" "startup: enables IPv6 forwarding"
assert_contains "$startup_src" "https://tailscale.com/install.sh" "startup: installs Tailscale"
assert_contains "$startup_src" "systemctl enable --now tailscaled" "startup: enables tailscaled"
assert_not_contains "$startup_src" "TS_AUTHKEY" "startup: never embeds TS_AUTHKEY in VM metadata"

# --- Provisioning: fresh Always Free US exit node (interactive default) ---
run_cmd "provision_fresh" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION"
assert_eq "$LAST_RC" "0" "provision_fresh: exit code 0"
assert_eq "$LAST_ERR" "" "provision_fresh: empty stderr"
assert_contains "$LAST_LOG" "services enable compute.googleapis.com --project=demo-infra" "provision_fresh: enables Compute Engine API"
assert_contains "$LAST_LOG" "compute firewall-rules create allow-tailscale-udp --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=ALLOW --rules=udp:41641 --source-ranges=0.0.0.0/0 --priority=1000" "provision_fresh: creates UDP 41641 firewall rule"
assert_contains "$LAST_LOG" "compute firewall-rules create allow-tailscale-iap-ssh --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=ALLOW --rules=tcp:22 --source-ranges=35.235.240.0/20 --priority=1000" "provision_fresh: creates IAP-only TCP 22 firewall rule"
assert_contains "$LAST_LOG" "compute firewall-rules create deny-tailscale-public-ssh --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=DENY --rules=tcp:22 --source-ranges=0.0.0.0/0 --priority=1100" "provision_fresh: blocks public TCP 22 on tailscale-exit"
assert_contains "$LAST_LOG" "compute instances create ts-exit-us-west1" "provision_fresh: creates ts-exit-us-west1"
assert_contains "$LAST_LOG" "--project=demo-infra" "provision_fresh: targets GSKY_INFRA_PROJECT"
assert_contains "$LAST_LOG" "--zone=us-west1-b" "provision_fresh: uses us-west1-b"
assert_contains "$LAST_LOG" "--machine-type=e2-micro" "provision_fresh: uses e2-micro"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "provision_fresh: non-preemptible STANDARD model"
assert_contains "$LAST_LOG" "--boot-disk-type=pd-standard" "provision_fresh: pd-standard boot disk"
assert_contains "$LAST_LOG" "--boot-disk-size=30GB" "provision_fresh: 30GB boot disk"
assert_contains "$LAST_LOG" "--network-tier=STANDARD" "provision_fresh: STANDARD network tier"
assert_contains "$LAST_LOG" "--can-ip-forward" "provision_fresh: enables IP forwarding on VM"
assert_contains "$LAST_LOG" "--tags=tailscale-exit" "provision_fresh: attaches tailscale-exit tag"
assert_contains "$LAST_LOG" "--labels=service=tailscale" "provision_fresh: attaches service=tailscale label"
assert_contains "$LAST_LOG" "--no-service-account --no-scopes" "provision_fresh: least-privilege no SA/scopes"
assert_contains "$LAST_LOG" "--metadata-from-file=startup-script=$STARTUP" "provision_fresh: uses startup.sh"
assert_not_contains "$LAST_LOG" "--preemptible" "provision_fresh: never preemptible"
assert_not_contains "$LAST_LOG" "--address" "provision_fresh: uses ephemeral external IP (no static IP)"
assert_not_contains "$LAST_LOG" "compute ssh" "provision_fresh: default interactive mode does not SSH automatically"
assert_contains "$LAST_OUT" 'gcloud compute ssh ts-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_fresh: prints exact interactive IAP SSH command"

# --- Provisioning: idempotent re-run ---
run_cmd "provision_existing" "provision_existing" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION"
assert_eq "$LAST_RC" "0" "provision_existing: exit code 0"
assert_not_contains "$LAST_LOG" "services enable" "provision_existing: skips enabling Compute API"
assert_not_contains "$LAST_LOG" "firewall-rules create" "provision_existing: skips existing firewall rules"
assert_not_contains "$LAST_LOG" "instances create" "provision_existing: skips existing VM"
assert_contains "$LAST_OUT" 'gcloud compute ssh ts-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_existing: still prints manual enrollment command"

# --- Provisioning: optional TS_AUTHKEY automated enrollment ---
run_cmd "provision_authkey" "provision_authkey" env -u GSKY_INFRA_PROJECT TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=3 "$PROVISION"
assert_eq "$LAST_RC" "0" "provision_authkey: exit code 0 after retry"
assert_contains "$LAST_LOG" "compute ssh ts-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap" "provision_authkey: enrolls via IAP SSH"
assert_not_contains "$LAST_LOG" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY never leaks into gcloud argv"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY streamed over stdin"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_attempts")" "2" "provision_authkey: retried after transient SSH failure"

# --- Provisioning: missing config/project fails cleanly ---
missing_rc=0
missing_err="$(env -u GSKY_INFRA_PROJECT GSKY_CONFIG_DIR="$TMP_ROOT/nonexistent" "$PROVISION" 2>&1 >/dev/null)" || missing_rc=$?
assert_eq "$missing_rc" "1" "provision_missing_config: exits 1"
assert_contains "$missing_err" "GSKY_INFRA_PROJECT is not set" "provision_missing_config: prints clear error"

# --- gsky exit-node list ---
run_cmd "exit_list_mixed" "exit_list_mixed" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_list_mixed: exit code 0"
assert_contains "$LAST_LOG" "compute instances list --project=demo-infra --filter=labels.service=tailscale" "exit_list_mixed: filters by service=tailscale"
assert_contains "$LAST_OUT" "NAME" "exit_list_mixed: prints table header"
assert_contains "$LAST_OUT" "ts-exit-us-west1" "exit_list_mixed: shows running node"
assert_contains "$LAST_OUT" "34.1.2.3" "exit_list_mixed: shows external IP"
assert_contains "$LAST_OUT" "ts-exit-backup" "exit_list_mixed: shows stopped node"
assert_contains "$LAST_OUT" "TERMINATED" "exit_list_mixed: shows stopped status"

run_cmd "exit_list_empty" "exit_list_empty" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_list_empty: exit code 0"
assert_eq "$LAST_ERR" "" "exit_list_empty: suppresses Listed 0 items stderr"
assert_contains "$LAST_OUT" "No Tailscale exit nodes found in demo-infra." "exit_list_empty: prints empty message"

run_cmd "exit_compute_disabled" "exit_compute_disabled" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_compute_disabled: exit code 0"
assert_eq "$LAST_ERR" "" "exit_compute_disabled: empty stderr"
assert_contains "$LAST_OUT" "compute.googleapis.com is not enabled in demo-infra" "exit_compute_disabled: clean message"

# --- gsky exit-node start / stop ---
run_cmd "exit_start_stopped" "exit_stopped" "$GSKY" exit-node start ts-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_start_stopped: exit code 0"
assert_contains "$LAST_LOG" "compute instances start ts-exit-us-west1 --project=demo-infra --zone=us-west1-b --quiet" "exit_start_stopped: auto-resolves zone and starts VM"

run_cmd "exit_start_already_running" "exit_running" "$GSKY" exit-node start ts-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_start_already_running: exit code 0"
assert_not_contains "$LAST_LOG" "compute instances start" "exit_start_already_running: idempotent no-op"
assert_contains "$LAST_OUT" "already RUNNING" "exit_start_already_running: reports already RUNNING"

run_cmd "exit_stop_running" "exit_running" "$GSKY" exit-node stop ts-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_stop_running: exit code 0"
assert_contains "$LAST_LOG" "compute instances stop ts-exit-us-west1 --project=demo-infra --zone=us-west1-b --quiet" "exit_stop_running: auto-resolves zone and stops VM"

run_cmd "exit_stop_already_stopped" "exit_stopped" "$GSKY" exit-node stop ts-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_stop_already_stopped: exit code 0"
assert_not_contains "$LAST_LOG" "compute instances stop" "exit_stop_already_stopped: idempotent no-op"
assert_contains "$LAST_OUT" "already stopped (TERMINATED)" "exit_stop_already_stopped: reports already stopped"

# --- gsky exit-node error cases & --zone disambiguation ---
run_cmd "exit_not_found" "exit_not_found" "$GSKY" exit-node stop missing-node
assert_eq "$LAST_RC" "1" "exit_not_found: exits 1"
assert_contains "$LAST_ERR" "not found in demo-infra" "exit_not_found: prints clear error"
assert_not_contains "$LAST_LOG" "compute instances stop" "exit_not_found: does not attempt stop"

run_cmd "exit_missing_name" "exit_running" "$GSKY" exit-node start
assert_eq "$LAST_RC" "1" "exit_missing_name: exits 1"
assert_contains "$LAST_ERR" "Missing exit-node instance name" "exit_missing_name: reports missing name"

run_cmd "exit_invalid_name" "exit_running" "$GSKY" exit-node stop "INVALID_NAME!"
assert_eq "$LAST_RC" "1" "exit_invalid_name: exits 1"
assert_contains "$LAST_ERR" "Invalid Compute Engine instance name" "exit_invalid_name: rejects invalid name"

run_cmd "exit_duplicate_ambiguous" "exit_duplicate" "$GSKY" exit-node stop dup-node
assert_eq "$LAST_RC" "1" "exit_duplicate_ambiguous: exits 1 when name exists in multiple zones"
assert_contains "$LAST_ERR" "re-run with --zone=<zone>" "exit_duplicate_ambiguous: prompts for --zone"

run_cmd "exit_duplicate_with_zone" "exit_duplicate" "$GSKY" exit-node stop dup-node --zone=us-west1-b
assert_eq "$LAST_RC" "0" "exit_duplicate_with_zone: exits 0 with explicit --zone"
assert_contains "$LAST_LOG" "compute instances stop dup-node --project=demo-infra --zone=us-west1-b --quiet" "exit_duplicate_with_zone: stops exact zone"

run_cmd "exit_unknown_subcmd" "exit_running" "$GSKY" exit-node restart
assert_eq "$LAST_RC" "1" "exit_unknown_subcmd: exits 1"
assert_contains "$LAST_ERR" "Unknown exit-node subcommand: restart" "exit_unknown_subcmd: prints error"

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
