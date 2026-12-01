#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"
PROVISION="$REPO_ROOT/infra/tailscale/provision.sh"
PROVISION_US="$REPO_ROOT/infra/tailscale/provision-us-west1.sh"
PROVISION_MUMBAI="$REPO_ROOT/infra/tailscale/provision-mumbai.sh"
PROVISION_DELHI="$REPO_ROOT/infra/tailscale/provision-delhi.sh"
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
filter=""
for arg in "$@"; do
  case "$arg" in
    --zones=*) zones="${arg#--zones=}" ;;
    --filter=*) filter="${arg#--filter=}" ;;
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

  provision_reuse_fw)
    case "$cmd" in
      "services list "*)
        echo "compute.googleapis.com"
        exit 0
        ;;
      "compute firewall-rules describe")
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

  exit_list_multiregion)
    case "$cmd" in
      "compute instances list")
        printf 'gc-exit-delhi%sasia-south2-a%se2-micro%sSTANDARD%sTERMINATED%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
        printf 'gc-exit-finland%seurope-north1-a%se2-micro%sSPOT%sRUNNING%s35.228.1.2\n' "$tab" "$tab" "$tab" "$tab" "$tab"
        printf 'gc-exit-mumbai%sasia-south1-b%se2-micro%sSPOT%sRUNNING%s34.93.10.20\n' "$tab" "$tab" "$tab" "$tab" "$tab"
        printf 'gc-exit-us-west1%sus-west1-b%se2-micro%s%sRUNNING%s34.1.2.3\n' "$tab" "$tab" "$tab" "$tab" "$tab"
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

  exit_multiregion_power)
    case "$cmd" in
      "compute instances list")
        case "$filter" in
          *"name=gc-exit-us-west1 "*)
            printf 'gc-exit-us-west1%sus-west1-b%sRUNNING\n' "$tab" "$tab"
            ;;
          *"name=gc-exit-mumbai "*)
            # Include a prefix-similar name to verify exact-match filtering in awk
            printf 'gc-exit-mumbai%sasia-south1-b%sTERMINATED\n' "$tab" "$tab"
            printf 'gc-exit-mumbai-2%sasia-south1-b%sRUNNING\n' "$tab" "$tab"
            ;;
          *"name=gc-exit-delhi "*)
            printf 'gc-exit-delhi%sasia-south2-a%sRUNNING\n' "$tab" "$tab"
            ;;
          *"name=gc-exit-finland "*)
            printf 'gc-exit-finland%seurope-north1-a%sRUNNING\n' "$tab" "$tab"
            ;;
        esac
        exit 0
        ;;
      "compute instances start"|"compute instances stop"|"compute instances delete"|"compute ssh "*)
        exit 0
        ;;
    esac
    ;;

  exit_delete_ssh_fail)
    case "$cmd" in
      "compute instances list")
        printf 'gc-exit-bangkok%sasia-southeast3-a%sRUNNING\n' "$tab" "$tab"
        exit 0
        ;;
      "compute ssh "*)
        echo "ERROR: (gcloud.compute.ssh) Connection refused" >&2
        exit 255
        ;;
      "compute instances delete")
        exit 0
        ;;
    esac
    ;;

  exit_stopped)
    case "$cmd" in
      "compute instances list")
        printf 'gc-exit-us-west1%sus-west1-b%sTERMINATED\n' "$tab" "$tab"
        exit 0
        ;;
      "compute instances start"|"compute instances delete")
        exit 0
        ;;
    esac
    ;;

  exit_running)
    case "$cmd" in
      "compute instances list")
        printf 'gc-exit-us-west1%sus-west1-b%sRUNNING\n' "$tab" "$tab"
        exit 0
        ;;
      "compute instances stop"|"compute instances delete")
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
          printf 'dup-node%sus-west1-b%sRUNNING\n' "$tab" "$tab"
        elif [[ "$zones" == "asia-south1-b" ]]; then
          printf 'dup-node%sasia-south1-b%sTERMINATED\n' "$tab" "$tab"
        else
          printf 'dup-node%sus-west1-b%sRUNNING\n' "$tab" "$tab"
          printf 'dup-node%sasia-south1-b%sTERMINATED\n' "$tab" "$tab"
        fi
        exit 0
        ;;
      "compute instances stop"|"compute instances delete")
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

run_cmd_stdin() {
  local name="$1"
  local scenario="$2"
  local stdin_text="$3"
  shift 3
  local case_dir="$TMP_ROOT/$name"
  setup_mock_env "$case_dir"
  mkdir -p "$case_dir/state"

  local out_file="$case_dir/stdout.txt"
  local err_file="$case_dir/stderr.txt"
  local log_file="$case_dir/gcloud.log"
  : > "$log_file"

  local rc=0
  printf '%s' "$stdin_text" | PATH="$case_dir/bin:$PATH" \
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
run_cmd "provision_fresh" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_US"
assert_eq "$LAST_RC" "0" "provision_fresh: exit code 0"
assert_eq "$LAST_ERR" "" "provision_fresh: empty stderr"
assert_contains "$LAST_LOG" "services enable compute.googleapis.com --project=demo-infra" "provision_fresh: enables Compute Engine API"
assert_contains "$LAST_LOG" "compute firewall-rules create allow-tailscale-udp --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=ALLOW --rules=udp:41641 --source-ranges=0.0.0.0/0 --priority=1000" "provision_fresh: creates UDP 41641 firewall rule"
assert_contains "$LAST_LOG" "compute firewall-rules create allow-tailscale-iap-ssh --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=ALLOW --rules=tcp:22 --source-ranges=35.235.240.0/20 --priority=1000" "provision_fresh: creates IAP-only TCP 22 firewall rule"
assert_contains "$LAST_LOG" "compute firewall-rules create deny-tailscale-public-ssh --project=demo-infra --network=default --direction=INGRESS --target-tags=tailscale-exit --action=DENY --rules=tcp:22 --source-ranges=0.0.0.0/0 --priority=1100" "provision_fresh: blocks public TCP 22 on tailscale-exit"
assert_contains "$LAST_LOG" "compute instances create gc-exit-us-west1" "provision_fresh: creates gc-exit-us-west1"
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
assert_not_contains "$LAST_LOG" "--instance-termination-action" "provision_fresh: no spot termination action"
assert_not_contains "$LAST_LOG" "--address" "provision_fresh: uses ephemeral external IP (no static IP)"
assert_not_contains "$LAST_LOG" "compute ssh" "provision_fresh: default interactive mode does not SSH automatically"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_fresh: prints exact interactive IAP SSH command"
assert_not_contains "$LAST_OUT" "stop or delete it" "provision_fresh: Always Free US node does not print on-demand cost reminder"

# --- Provisioning: US node rejects --spot and non-Always-Free overrides ---
run_cmd "provision_us_spot_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_US" --spot
assert_eq "$LAST_RC" "1" "provision_us_spot_rejected: exits 1"
assert_contains "$LAST_ERR" "--spot is not allowed for us-west1" "provision_us_spot_rejected: explains Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_spot_rejected: makes no gcloud calls"

run_cmd "provision_us_mt_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_US" --machine-type=n4-highcpu-2
assert_eq "$LAST_RC" "1" "provision_us_mt_rejected: exits 1"
assert_contains "$LAST_ERR" "--machine-type=n4-highcpu-2 is not allowed for us-west1" "provision_us_mt_rejected: enforces e2-micro Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_mt_rejected: makes no gcloud calls"

run_cmd "provision_us_dt_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_US" --disk-type=hyperdisk-balanced
assert_eq "$LAST_RC" "1" "provision_us_dt_rejected: exits 1"
assert_contains "$LAST_ERR" "--disk-type=hyperdisk-balanced is not allowed for us-west1" "provision_us_dt_rejected: enforces pd-standard Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_dt_rejected: makes no gcloud calls"

# --- Provisioning: Mumbai on-demand (standard & --spot) ---
run_cmd "provision_mumbai_std" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_MUMBAI"
assert_eq "$LAST_RC" "0" "provision_mumbai_std: exit code 0"
assert_eq "$LAST_ERR" "" "provision_mumbai_std: empty stderr"
assert_not_contains "$LAST_LOG" "firewall-rules create" "provision_mumbai_std: reuses existing tailscale-exit firewall rules"
assert_contains "$LAST_LOG" "compute instances create gc-exit-mumbai" "provision_mumbai_std: creates gc-exit-mumbai"
assert_contains "$LAST_LOG" "--zone=asia-south1-b" "provision_mumbai_std: uses asia-south1-b"
assert_contains "$LAST_LOG" "--machine-type=e2-micro" "provision_mumbai_std: uses e2-micro"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "provision_mumbai_std: defaults to STANDARD"
assert_contains "$LAST_LOG" "--boot-disk-type=pd-standard" "provision_mumbai_std: pd-standard boot disk"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "provision_mumbai_std: 10GB boot disk"
assert_contains "$LAST_LOG" "--network-tier=STANDARD" "provision_mumbai_std: STANDARD network tier"
assert_contains "$LAST_LOG" "--tags=tailscale-exit" "provision_mumbai_std: reuses tailscale-exit tag"
assert_contains "$LAST_LOG" "--labels=service=tailscale" "provision_mumbai_std: attaches service=tailscale label"
assert_contains "$LAST_LOG" "--no-service-account --no-scopes" "provision_mumbai_std: least-privilege no SA/scopes"
assert_not_contains "$LAST_LOG" "--instance-termination-action" "provision_mumbai_std: no spot flag in standard mode"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-mumbai --project=demo-infra --zone=asia-south1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_mumbai_std: prints exact IAP SSH command"
assert_contains "$LAST_OUT" "gsky exit-node stop gc-exit-mumbai" "provision_mumbai_std: prints stop reminder"
assert_contains "$LAST_OUT" "gsky exit-node delete gc-exit-mumbai" "provision_mumbai_std: prints delete reminder"

run_cmd "provision_mumbai_spot" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_MUMBAI" --spot
assert_eq "$LAST_RC" "0" "provision_mumbai_spot: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-mumbai" "provision_mumbai_spot: creates gc-exit-mumbai"
assert_contains "$LAST_LOG" "--zone=asia-south1-b" "provision_mumbai_spot: uses asia-south1-b"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "provision_mumbai_spot: uses SPOT provisioning model"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "provision_mumbai_spot: stops VM on preemption"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "provision_mumbai_spot: 10GB boot disk"

# --- Provisioning: Delhi on-demand (standard & --spot, plus --region flag & TS_AUTHKEY) ---
run_cmd "provision_delhi_std" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_DELHI"
assert_eq "$LAST_RC" "0" "provision_delhi_std: exit code 0"
assert_eq "$LAST_ERR" "" "provision_delhi_std: empty stderr"
assert_contains "$LAST_LOG" "compute instances create gc-exit-delhi" "provision_delhi_std: creates gc-exit-delhi"
assert_contains "$LAST_LOG" "--zone=asia-south2-a" "provision_delhi_std: uses asia-south2-a"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "provision_delhi_std: 10GB boot disk"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-delhi --project=demo-infra --zone=asia-south2-a --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_delhi_std: prints exact IAP SSH command"

run_cmd "provision_delhi_region_spot_authkey" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT TS_AUTHKEY="tskey-auth-delhi-secret" GSKY_SSH_RETRY_DELAY=0 "$PROVISION" --region=asia-south2 --spot
assert_eq "$LAST_RC" "0" "provision_delhi_region_spot_authkey: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-delhi" "provision_delhi_region_spot_authkey: asia-south2 alias maps to gc-exit-delhi"
assert_contains "$LAST_LOG" "--zone=asia-south2-a" "provision_delhi_region_spot_authkey: uses asia-south2-a"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "provision_delhi_region_spot_authkey: uses SPOT"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "provision_delhi_region_spot_authkey: sets STOP on preemption"
assert_contains "$LAST_LOG" "compute ssh gc-exit-delhi --project=demo-infra --zone=asia-south2-a --tunnel-through-iap" "provision_delhi_region_spot_authkey: enrolls via IAP SSH"
assert_not_contains "$LAST_LOG" "tskey-auth-delhi-secret" "provision_delhi_region_spot_authkey: TS_AUTHKEY never leaks into gcloud argv"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-delhi-secret" "provision_delhi_region_spot_authkey: TS_AUTHKEY streamed over stdin"

# --- Provisioning: city aliases, arbitrary --zone=<zone>, and --name=<slug> via gsky exit-node create ---
run_cmd "create_tokyo_alias" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create tokyo
assert_eq "$LAST_RC" "0" "create_tokyo_alias: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-tokyo" "create_tokyo_alias: maps tokyo -> gc-exit-tokyo"
assert_contains "$LAST_LOG" "--zone=asia-northeast1-a" "create_tokyo_alias: uses asia-northeast1-a"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "create_tokyo_alias: 10GB pd-standard"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "create_tokyo_alias: STANDARD default"

run_cmd "create_singapore_spot" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create singapore --spot
assert_eq "$LAST_RC" "0" "create_singapore_spot: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-singapore" "create_singapore_spot: maps singapore -> gc-exit-singapore"
assert_contains "$LAST_LOG" "--zone=asia-southeast1-b" "create_singapore_spot: uses asia-southeast1-b"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "create_singapore_spot: SPOT model"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "create_singapore_spot: STOP on preemption"

run_cmd "create_bangkok_alias" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create bangkok
assert_eq "$LAST_RC" "0" "create_bangkok_alias: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-bangkok" "create_bangkok_alias: maps bangkok -> gc-exit-bangkok"
assert_contains "$LAST_LOG" "--zone=asia-southeast3-a" "create_bangkok_alias: uses asia-southeast3-a"
assert_contains "$LAST_LOG" "--machine-type=n4-highcpu-2" "create_bangkok_alias: applies asia-southeast3 n4-highcpu-2 override"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "create_bangkok_alias: applies asia-southeast3 hyperdisk-balanced override"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "create_bangkok_alias: 10GB hyperdisk-balanced"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "create_bangkok_alias: STANDARD default"
assert_contains "$LAST_OUT" "Prefer --spot and delete when finished" "create_bangkok_alias: prints non-e2-micro cost note"

run_cmd "create_bkk_spot" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create bkk --spot
assert_eq "$LAST_RC" "0" "create_bkk_spot: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-bangkok" "create_bkk_spot: maps bkk -> gc-exit-bangkok"
assert_contains "$LAST_LOG" "--zone=asia-southeast3-a" "create_bkk_spot: uses asia-southeast3-a"
assert_contains "$LAST_LOG" "--machine-type=n4-highcpu-2" "create_bkk_spot: uses n4-highcpu-2"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "create_bkk_spot: uses hyperdisk-balanced"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "create_bkk_spot: SPOT model"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "create_bkk_spot: STOP on preemption"

run_cmd "create_zone_bangkok_mapped" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=asia-southeast3-b
assert_eq "$LAST_RC" "0" "create_zone_bangkok_mapped: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-bangkok" "create_zone_bangkok_mapped: maps asia-southeast3-b -> gc-exit-bangkok"
assert_contains "$LAST_LOG" "--zone=asia-southeast3-b" "create_zone_bangkok_mapped: honors exact requested zone"
assert_contains "$LAST_LOG" "--machine-type=n4-highcpu-2" "create_zone_bangkok_mapped: applies asia-southeast3 machine override via --zone"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "create_zone_bangkok_mapped: applies asia-southeast3 disk override via --zone"

run_cmd "create_custom_4thgen_overrides" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=me-central2-a --name=dammam --machine-type=n4-highcpu-2 --disk-type=hyperdisk-balanced --spot
assert_eq "$LAST_RC" "0" "create_custom_4thgen_overrides: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-dammam" "create_custom_4thgen_overrides: uses --name=dammam -> gc-exit-dammam"
assert_contains "$LAST_LOG" "--zone=me-central2-a" "create_custom_4thgen_overrides: uses me-central2-a"
assert_contains "$LAST_LOG" "--machine-type=n4-highcpu-2" "create_custom_4thgen_overrides: passes --machine-type through gsky"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "create_custom_4thgen_overrides: passes --disk-type through gsky"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "create_custom_4thgen_overrides: applies --spot"
assert_contains "$LAST_OUT" "Prefer --spot and delete when finished" "create_custom_4thgen_overrides: prints non-e2-micro cost note"

run_cmd "create_space_flag_overrides" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create tokyo --machine-type c4-highcpu-2 --disk-type hyperdisk-balanced
assert_eq "$LAST_RC" "0" "create_space_flag_overrides: exit code 0"
assert_contains "$LAST_LOG" "--machine-type=c4-highcpu-2" "create_space_flag_overrides: supports space-separated --machine-type"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "create_space_flag_overrides: supports space-separated --disk-type"

run_cmd "create_bad_machine_type" "provision_fresh" env -u GSKY_INFRA_PROJECT "$GSKY" exit-node create tokyo --machine-type="BAD_MT!"
assert_eq "$LAST_RC" "1" "create_bad_machine_type: exits 1"
assert_contains "$LAST_ERR" "Invalid --machine-type value" "create_bad_machine_type: rejects malformed machine type"

run_cmd "create_bad_disk_type" "provision_fresh" env -u GSKY_INFRA_PROJECT "$GSKY" exit-node create tokyo --disk-type="BAD_DT!"
assert_eq "$LAST_RC" "1" "create_bad_disk_type: exits 1"
assert_contains "$LAST_ERR" "Invalid --disk-type value" "create_bad_disk_type: rejects malformed disk type"

run_cmd "create_london_region" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create europe-west2
assert_eq "$LAST_RC" "0" "create_london_region: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-london" "create_london_region: maps europe-west2 -> gc-exit-london"
assert_contains "$LAST_LOG" "--zone=europe-west2-a" "create_london_region: uses europe-west2-a"

run_cmd "create_zone_mapped_city" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=asia-northeast1-b
assert_eq "$LAST_RC" "0" "create_zone_mapped_city: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-tokyo" "create_zone_mapped_city: maps asia-northeast1-b -> gc-exit-tokyo"
assert_contains "$LAST_LOG" "--zone=asia-northeast1-b" "create_zone_mapped_city: honors exact requested zone"

run_cmd "create_zone_unmapped_fallback" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=europe-north1-a
assert_eq "$LAST_RC" "0" "create_zone_unmapped_fallback: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-europe-north1" "create_zone_unmapped_fallback: falls back to gc-exit-<region>"
assert_contains "$LAST_LOG" "--zone=europe-north1-a" "create_zone_unmapped_fallback: uses europe-north1-a"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "create_zone_unmapped_fallback: defaults to 10GB pd-standard"
assert_contains "$LAST_LOG" "--tags=tailscale-exit" "create_zone_unmapped_fallback: reuses tailscale-exit tag"
assert_contains "$LAST_LOG" "--labels=service=tailscale" "create_zone_unmapped_fallback: sets service=tailscale label"
assert_contains "$LAST_LOG" "--no-service-account --no-scopes" "create_zone_unmapped_fallback: no SA/scopes"

run_cmd "create_zone_custom_name_spot" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=europe-north1-a --name=finland --spot
assert_eq "$LAST_RC" "0" "create_zone_custom_name_spot: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-finland" "create_zone_custom_name_spot: applies --name=finland -> gc-exit-finland"
assert_contains "$LAST_LOG" "--zone=europe-north1-a" "create_zone_custom_name_spot: uses europe-north1-a"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "create_zone_custom_name_spot: applies --spot"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "create_zone_custom_name_spot: sets STOP on preemption"

run_cmd "create_zone_prefixed_name" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create --zone=asia-northeast1-a --name=gc-exit-jp-alt
assert_eq "$LAST_RC" "0" "create_zone_prefixed_name: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-jp-alt" "create_zone_prefixed_name: avoids double gc-exit- prefix"

# --- Provisioning: validation errors & idempotency ---
run_cmd "provision_conflict_profile_zone" "provision_fresh" env -u GSKY_INFRA_PROJECT "$PROVISION" tokyo --zone=asia-northeast1-a
assert_eq "$LAST_RC" "1" "provision_conflict_profile_zone: exits 1"
assert_contains "$LAST_ERR" "Cannot combine" "provision_conflict_profile_zone: rejects mixing profile and --zone"

run_cmd "provision_bad_zone" "provision_fresh" env -u GSKY_INFRA_PROJECT "$PROVISION" --zone=not_a_zone
assert_eq "$LAST_RC" "1" "provision_bad_zone: exits 1"
assert_contains "$LAST_ERR" "Invalid GCP zone" "provision_bad_zone: rejects malformed zone"

run_cmd "provision_bad_name" "provision_fresh" env -u GSKY_INFRA_PROJECT "$PROVISION" --zone=europe-north1-a --name="BAD_NAME!"
assert_eq "$LAST_RC" "1" "provision_bad_name: exits 1"
assert_contains "$LAST_ERR" "Invalid --name slug" "provision_bad_name: rejects malformed name slug"

run_cmd "provision_bad_profile" "provision_fresh" env -u GSKY_INFRA_PROJECT "$PROVISION" atlantis
assert_eq "$LAST_RC" "1" "provision_bad_profile: exits 1"
assert_contains "$LAST_ERR" "Unknown exit-node profile: atlantis" "provision_bad_profile: prints clear error"

run_cmd "provision_existing" "provision_existing" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION_US"
assert_eq "$LAST_RC" "0" "provision_existing: exit code 0"
assert_not_contains "$LAST_LOG" "services enable" "provision_existing: skips enabling Compute API"
assert_not_contains "$LAST_LOG" "firewall-rules create" "provision_existing: skips existing firewall rules"
assert_not_contains "$LAST_LOG" "instances create" "provision_existing: skips existing VM"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_existing: still prints manual enrollment command"

# --- Provisioning: optional TS_AUTHKEY retry behavior ---
run_cmd "provision_authkey" "provision_authkey" env -u GSKY_INFRA_PROJECT TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=3 "$PROVISION_US"
assert_eq "$LAST_RC" "0" "provision_authkey: exit code 0 after retry"
assert_contains "$LAST_LOG" "compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap" "provision_authkey: enrolls via IAP SSH"
assert_not_contains "$LAST_LOG" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY never leaks into gcloud argv"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY streamed over stdin"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_attempts")" "2" "provision_authkey: retried after transient SSH failure"

# --- Provisioning: missing config/project fails cleanly ---
missing_rc=0
missing_err="$(env -u GSKY_INFRA_PROJECT GSKY_CONFIG_DIR="$TMP_ROOT/nonexistent" "$PROVISION_US" 2>&1 >/dev/null)" || missing_rc=$?
assert_eq "$missing_rc" "1" "provision_missing_config: exits 1"
assert_contains "$missing_err" "GSKY_INFRA_PROJECT is not set" "provision_missing_config: prints clear error"

# --- gsky exit-node list across arbitrary zones ---
run_cmd "exit_list_multiregion" "exit_list_multiregion" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_list_multiregion: exit code 0"
assert_contains "$LAST_LOG" "compute instances list --project=demo-infra --filter=labels.service=tailscale --sort-by=name" "exit_list_multiregion: lists all zones filtered by service=tailscale"
assert_contains "$LAST_OUT" "MODEL" "exit_list_multiregion: prints MODEL column"
assert_contains "$LAST_OUT" "gc-exit-us-west1" "exit_list_multiregion: shows US node"
assert_contains "$LAST_OUT" "gc-exit-mumbai" "exit_list_multiregion: shows Mumbai node"
assert_contains "$LAST_OUT" "gc-exit-delhi" "exit_list_multiregion: shows Delhi node"
assert_contains "$LAST_OUT" "gc-exit-finland" "exit_list_multiregion: shows arbitrary-zone node"
assert_contains "$LAST_OUT" "europe-north1-a" "exit_list_multiregion: shows europe-north1-a"
assert_contains "$LAST_OUT" "SPOT" "exit_list_multiregion: shows SPOT model"
assert_contains "$LAST_OUT" "STANDARD" "exit_list_multiregion: defaults empty model to STANDARD"

run_cmd "exit_list_empty" "exit_list_empty" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_list_empty: exit code 0"
assert_eq "$LAST_ERR" "" "exit_list_empty: suppresses Listed 0 items stderr"
assert_contains "$LAST_OUT" "No Tailscale exit nodes found in demo-infra." "exit_list_empty: prints empty message"

run_cmd "exit_compute_disabled" "exit_compute_disabled" "$GSKY" exit-node list
assert_eq "$LAST_RC" "0" "exit_compute_disabled: exit code 0"
assert_eq "$LAST_ERR" "" "exit_compute_disabled: empty stderr"
assert_contains "$LAST_OUT" "compute.googleapis.com is not enabled in demo-infra" "exit_compute_disabled: clean message"

# --- gsky exit-node start / stop across arbitrary zones ---
run_cmd "exit_start_mumbai" "exit_multiregion_power" "$GSKY" exit-node start gc-exit-mumbai
assert_eq "$LAST_RC" "0" "exit_start_mumbai: exit code 0 (exact match ignores gc-exit-mumbai-2)"
assert_contains "$LAST_LOG" "compute instances start gc-exit-mumbai --project=demo-infra --zone=asia-south1-b --quiet" "exit_start_mumbai: resolves asia-south1-b and starts VM"

run_cmd "exit_stop_delhi" "exit_multiregion_power" "$GSKY" exit-node stop gc-exit-delhi
assert_eq "$LAST_RC" "0" "exit_stop_delhi: exit code 0"
assert_contains "$LAST_LOG" "compute instances stop gc-exit-delhi --project=demo-infra --zone=asia-south2-a --quiet" "exit_stop_delhi: resolves asia-south2-a and stops VM"

run_cmd "exit_stop_finland" "exit_multiregion_power" "$GSKY" exit-node stop gc-exit-finland
assert_eq "$LAST_RC" "0" "exit_stop_finland: exit code 0"
assert_contains "$LAST_LOG" "compute instances stop gc-exit-finland --project=demo-infra --zone=europe-north1-a --quiet" "exit_stop_finland: resolves arbitrary zone europe-north1-a"

run_cmd "exit_start_stopped" "exit_stopped" "$GSKY" exit-node start gc-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_start_stopped: exit code 0"
assert_contains "$LAST_LOG" "compute instances start gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --quiet" "exit_start_stopped: auto-resolves zone and starts VM"

run_cmd "exit_start_already_running" "exit_running" "$GSKY" exit-node start gc-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_start_already_running: exit code 0"
assert_not_contains "$LAST_LOG" "compute instances start" "exit_start_already_running: idempotent no-op"
assert_contains "$LAST_OUT" "already RUNNING" "exit_start_already_running: reports already RUNNING"

run_cmd "exit_stop_already_stopped" "exit_stopped" "$GSKY" exit-node stop gc-exit-us-west1
assert_eq "$LAST_RC" "0" "exit_stop_already_stopped: exit code 0"
assert_not_contains "$LAST_LOG" "compute instances stop" "exit_stop_already_stopped: idempotent no-op"
assert_contains "$LAST_OUT" "already stopped (TERMINATED)" "exit_stop_already_stopped: reports already stopped"

# --- gsky exit-node delete (arbitrary zone, best-effort logout, --yes, interactive confirm/abort, firewall intact) ---
run_cmd "exit_delete_yes" "exit_multiregion_power" "$GSKY" exit-node delete gc-exit-finland --yes
assert_eq "$LAST_RC" "0" "exit_delete_yes: exit code 0"
assert_contains "$LAST_LOG" "compute ssh gc-exit-finland --project=demo-infra --zone=europe-north1-a --tunnel-through-iap --quiet --command=sudo tailscale logout || true" "exit_delete_yes: runs best-effort tailscale logout over IAP SSH on RUNNING VM"
assert_contains "$LAST_LOG" "compute instances delete gc-exit-finland --project=demo-infra --zone=europe-north1-a --delete-disks=boot --quiet" "exit_delete_yes: dynamically resolves europe-north1-a and deletes VM + boot disk"
ssh_line="$(printf '%s\n' "$LAST_LOG" | grep -n '^compute ssh ' | cut -d: -f1)"
del_line="$(printf '%s\n' "$LAST_LOG" | grep -n '^compute instances delete ' | cut -d: -f1)"
assert_eq "$((ssh_line < del_line))" "1" "exit_delete_yes: runs tailscale logout before VM deletion"
assert_not_contains "$LAST_LOG" "firewall-rules delete" "exit_delete_yes: leaves shared tailscale-exit firewall rules intact"
assert_contains "$LAST_OUT" "firewall rules remain intact" "exit_delete_yes: confirms firewall rules kept"
assert_contains "$LAST_OUT" "https://login.tailscale.com/admin/machines" "exit_delete_yes: prints Tailscale Admin Console URL"

run_cmd "exit_delete_ssh_fail_still_deletes" "exit_delete_ssh_fail" "$GSKY" exit-node delete gc-exit-bangkok --yes
assert_eq "$LAST_RC" "0" "exit_delete_ssh_fail_still_deletes: ignores SSH failure and exits 0"
assert_contains "$LAST_LOG" "compute ssh gc-exit-bangkok --project=demo-infra --zone=asia-southeast3-a --tunnel-through-iap --quiet --command=sudo tailscale logout || true" "exit_delete_ssh_fail_still_deletes: attempted best-effort logout"
assert_contains "$LAST_ERR" "best-effort Tailscale logout failed" "exit_delete_ssh_fail_still_deletes: warns on stderr"
assert_contains "$LAST_LOG" "compute instances delete gc-exit-bangkok --project=demo-infra --zone=asia-southeast3-a --delete-disks=boot --quiet" "exit_delete_ssh_fail_still_deletes: still deletes VM + boot disk"
assert_contains "$LAST_OUT" "remove 'gc-exit-bangkok' from the Tailscale Admin Console" "exit_delete_ssh_fail_still_deletes: prints manual Admin Console removal reminder"

run_cmd "exit_delete_stopped_skips_ssh" "exit_stopped" "$GSKY" exit-node delete gc-exit-us-west1 --yes
assert_eq "$LAST_RC" "0" "exit_delete_stopped_skips_ssh: exit code 0"
assert_not_contains "$LAST_LOG" "compute ssh" "exit_delete_stopped_skips_ssh: skips SSH logout on TERMINATED VM"
assert_contains "$LAST_LOG" "compute instances delete gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --delete-disks=boot --quiet" "exit_delete_stopped_skips_ssh: deletes stopped VM + boot disk"
assert_contains "$LAST_OUT" "remove 'gc-exit-us-west1' from the Tailscale Admin Console" "exit_delete_stopped_skips_ssh: prints manual Admin Console removal reminder"

run_cmd_stdin "exit_delete_confirm_yes" "exit_multiregion_power" $'y\n' "$GSKY" exit-node delete gc-exit-delhi
assert_eq "$LAST_RC" "0" "exit_delete_confirm_yes: proceeds on interactive y"
assert_contains "$LAST_LOG" "compute ssh gc-exit-delhi --project=demo-infra --zone=asia-south2-a --tunnel-through-iap --quiet --command=sudo tailscale logout || true" "exit_delete_confirm_yes: attempts logout on RUNNING VM after confirmation"
assert_contains "$LAST_LOG" "compute instances delete gc-exit-delhi --project=demo-infra --zone=asia-south2-a --delete-disks=boot --quiet" "exit_delete_confirm_yes: deletes gc-exit-delhi"

run_cmd_stdin "exit_delete_confirm_no" "exit_multiregion_power" $'n\n' "$GSKY" exit-node delete gc-exit-delhi
assert_eq "$LAST_RC" "1" "exit_delete_confirm_no: aborts with exit 1 on n"
assert_contains "$LAST_OUT" "Aborted." "exit_delete_confirm_no: prints Aborted"
assert_not_contains "$LAST_LOG" "compute ssh" "exit_delete_confirm_no: does not run logout on abort"
assert_not_contains "$LAST_LOG" "compute instances delete" "exit_delete_confirm_no: does not call delete"

run_cmd_stdin "exit_delete_confirm_eof" "exit_multiregion_power" "" "$GSKY" exit-node delete gc-exit-delhi
assert_eq "$LAST_RC" "1" "exit_delete_confirm_eof: aborts cleanly on empty/EOF"
assert_not_contains "$LAST_LOG" "compute ssh" "exit_delete_confirm_eof: does not run logout on abort"
assert_not_contains "$LAST_LOG" "compute instances delete" "exit_delete_confirm_eof: does not call delete"

run_cmd "exit_delete_not_found" "exit_not_found" "$GSKY" exit-node delete missing-node --yes
assert_eq "$LAST_RC" "1" "exit_delete_not_found: exits 1"
assert_contains "$LAST_ERR" "not found in demo-infra" "exit_delete_not_found: prints clear error"
assert_not_contains "$LAST_LOG" "compute instances delete" "exit_delete_not_found: does not attempt delete"

run_cmd "exit_delete_duplicate_with_zone" "exit_duplicate" "$GSKY" exit-node delete dup-node --zone=asia-south1-b --yes
assert_eq "$LAST_RC" "0" "exit_delete_duplicate_with_zone: exits 0 with explicit --zone"
assert_not_contains "$LAST_LOG" "compute ssh" "exit_delete_duplicate_with_zone: skips SSH on TERMINATED dup-node"
assert_contains "$LAST_LOG" "compute instances delete dup-node --project=demo-infra --zone=asia-south1-b --delete-disks=boot --quiet" "exit_delete_duplicate_with_zone: deletes exact zone"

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
