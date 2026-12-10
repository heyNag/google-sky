#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"
PROVISION="$REPO_ROOT/infra/tailscale/provision.sh"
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

  provision_authkey_all_fail|provision_authkey_startup_failed)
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
        count=0
        if [[ -f "$state_dir/ssh_attempts" ]]; then
          count="$(cat "$state_dir/ssh_attempts")"
        fi
        count=$((count + 1))
        printf '%s' "$count" > "$state_dir/ssh_attempts"
        if [[ "$scenario" == "provision_authkey_startup_failed" ]]; then
          echo "Startup script finished (state: failed) without installing tailscale. Last 10 journal lines:" >&2
          echo "Dec 01 15:00:00 gc-exit-bangkok startup-script[412]: curl: (28) Connection timed out" >&2
          exit 42
        fi
        echo "ERROR: (gcloud.compute.ssh) Connection refused" >&2
        exit 255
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
        echo "RUNNING"
        exit 0
        ;;
      "compute ssh "*)
        # Not yet registered in Tailscale -> exit 10
        exit 10
        ;;
    esac
    ;;

  provision_existing_registered)
    case "$cmd" in
      "services list "*)
        echo "compute.googleapis.com"
        exit 0
        ;;
      "compute firewall-rules describe")
        exit 0
        ;;
      "compute instances describe")
        echo "RUNNING"
        exit 0
        ;;
      "compute ssh "*)
        if [[ "$*" == *"tailscale status"* ]]; then
          exit 0
        fi
        exit 1
        ;;
    esac
    ;;

  provision_existing_stopped_registered)
    case "$cmd" in
      "services list "*)
        echo "compute.googleapis.com"
        exit 0
        ;;
      "compute firewall-rules describe")
        exit 0
        ;;
      "compute instances describe")
        echo "TERMINATED"
        exit 0
        ;;
      "compute instances start")
        exit 0
        ;;
      "compute ssh "*)
        if [[ "$*" == *"tailscale status"* ]]; then
          exit 0
        fi
        exit 1
        ;;
    esac
    ;;

  provision_existing_stopped_unregistered)
    case "$cmd" in
      "services list "*)
        echo "compute.googleapis.com"
        exit 0
        ;;
      "compute firewall-rules describe")
        exit 0
        ;;
      "compute instances describe")
        echo "TERMINATED"
        exit 0
        ;;
      "compute instances start")
        exit 0
        ;;
      "compute ssh "*)
        if [[ "$*" == *"tailscale status"* ]]; then
          exit 10
        fi
        stdin_data="$(cat)"
        printf '%s' "$stdin_data" > "$state_dir/ssh_stdin.txt"
        echo "Tailscale up OK"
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

  exit_delete_interactive)
    case "$cmd" in
      "compute instances list")
        printf 'gc-exit-delhi%sasia-south2-a%se2-micro%sSTANDARD%sTERMINATED\n' "$tab" "$tab" "$tab" "$tab"
        printf 'gc-exit-finland%seurope-north1-a%se2-micro%sSPOT%sRUNNING\n' "$tab" "$tab" "$tab" "$tab"
        printf 'gc-exit-us-west1%sus-west1-b%se2-micro%s%sRUNNING\n' "$tab" "$tab" "$tab" "$tab"
        exit 0
        ;;
      "compute ssh "*|"compute instances delete")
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
    GSKY_TS_AUTHKEY_OP_REF="" \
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

run_cmd_pty() {
  local name="$1"
  local scenario="$2"
  local steps_spec="$3"
  shift 3
  local case_dir="$TMP_ROOT/$name"
  setup_mock_env "$case_dir"
  mkdir -p "$case_dir/state"

  local out_file="$case_dir/pty.txt"
  local log_file="$case_dir/gcloud.log"
  : > "$log_file"

  local rc=0
  PATH="$case_dir/bin:$PATH" \
    GSKY_CONFIG_DIR="$case_dir/config" \
    GSKY_TS_AUTHKEY_OP_REF="" \
    MOCK_SCENARIO="$scenario" \
    MOCK_LOG="$log_file" \
    MOCK_STATE_DIR="$case_dir/state" \
    PTY_STEPS="$steps_spec" \
    PTY_OUT="$out_file" \
    python3 - "$@" <<'PY' || rc=$?
import errno
import os
import pty
import select
import sys
import termios
import time

cmd = sys.argv[1:]
raw_steps = os.environ.get("PTY_STEPS", "")
steps = []
for line in raw_steps.splitlines():
    if not line:
        continue
    silent = False
    if line.startswith("SILENT:"):
        silent = True
        line = line[len("SILENT:"):]
    prompt, resp = line.split("|", 1)
    steps.append((prompt, resp, silent))

pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)

buf = bytearray()
scan_offset = 0
step_idx = 0

while True:
    r, _, _ = select.select([fd], [], [], 10.0)
    if not r:
        break
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            break
        raise
    if not chunk:
        break
    buf.extend(chunk)
    while step_idx < len(steps):
        prompt, resp, silent = steps[step_idx]
        text_since = buf[scan_offset:].decode("utf-8", errors="replace")
        pos = text_since.find(prompt)
        if pos != -1:
            scan_offset += len(text_since[: pos + len(prompt)].encode("utf-8"))
            if silent:
                deadline = time.monotonic() + 2.0
                while time.monotonic() < deadline:
                    if not (termios.tcgetattr(fd)[3] & termios.ECHO):
                        break
                    time.sleep(0.01)
            os.write(fd, (resp + "\n").encode("utf-8"))
            step_idx += 1
        else:
            break

os.close(fd)
_, status = os.waitpid(pid, 0)
with open(os.environ["PTY_OUT"], "wb") as f:
    f.write(buf)
sys.exit(os.waitstatus_to_exitcode(status))
PY

  LAST_RC="$rc"
  LAST_OUT="$(cat "$out_file")"
  LAST_ERR=""
  LAST_LOG="$(cat "$log_file")"
  LAST_STATE_DIR="$case_dir/state"
}

# --- Legacy convenience wrappers removed (clean single provisioner) ---
for legacy in provision-us-west1.sh provision-mumbai.sh provision-delhi.sh; do
  if [[ ! -e "$REPO_ROOT/infra/tailscale/$legacy" ]]; then
    PASS=$((PASS + 1))
  else
    echo "FAIL: legacy wrapper should be removed: $legacy" >&2
    FAIL=$((FAIL + 1))
  fi
done

# --- Startup script sanity checks ---
startup_src="$(cat "$STARTUP")"
assert_contains "$startup_src" "net.ipv4.ip_forward = 1" "startup: enables IPv4 forwarding"
assert_contains "$startup_src" "net.ipv6.conf.all.forwarding = 1" "startup: enables IPv6 forwarding"
assert_contains "$startup_src" "curl -4 -fsSL --connect-timeout 15 --retry 5 --retry-delay 3 --retry-all-errors https://tailscale.com/install.sh | sh" "startup: hardened IPv4 curl download with timeout and retries"
assert_contains "$startup_src" "systemctl enable --now tailscaled" "startup: enables tailscaled"
assert_contains "$startup_src" "apt-get install -y -qq ethtool" "startup: installs ethtool best-effort on first boot"
assert_contains "$startup_src" "rx-udp-gro-forwarding on rx-gro-list off" "startup: configures UDP GRO forwarding"
assert_not_contains "$startup_src" "TS_AUTHKEY" "startup: never embeds TS_AUTHKEY in VM metadata"
ts_line="$(grep -n 'systemctl enable --now tailscaled' "$STARTUP" | cut -d: -f1)"
ethtool_line="$(grep -n 'apt-get install -y -qq ethtool' "$STARTUP" | cut -d: -f1)"
assert_eq "$((ts_line < ethtool_line))" "1" "startup: installs ethtool after tailscaled is enabled"

# --- Help output surfaces new flags ---
help_out="$("$GSKY" exit-node --help)"
assert_contains "$help_out" "--advertise-tags=TAGS" "exit-node help: documents --advertise-tags"
assert_contains "$help_out" "--tailscale-hostname=NAME" "exit-node help: documents --tailscale-hostname"

# --- Provisioning: fresh Always Free US exit node (interactive default) ---
run_cmd "provision_fresh" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" us-west1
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
run_cmd "provision_us_spot_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION" us-west1 --spot
assert_eq "$LAST_RC" "1" "provision_us_spot_rejected: exits 1"
assert_contains "$LAST_ERR" "--spot is not allowed for us-west1" "provision_us_spot_rejected: explains Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_spot_rejected: makes no gcloud calls"

run_cmd "provision_us_mt_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION" us-west1 --machine-type=n4-highcpu-2
assert_eq "$LAST_RC" "1" "provision_us_mt_rejected: exits 1"
assert_contains "$LAST_ERR" "--machine-type=n4-highcpu-2 is not allowed for us-west1" "provision_us_mt_rejected: enforces e2-micro Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_mt_rejected: makes no gcloud calls"

run_cmd "provision_us_dt_rejected" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION" us-west1 --disk-type=hyperdisk-balanced
assert_eq "$LAST_RC" "1" "provision_us_dt_rejected: exits 1"
assert_contains "$LAST_ERR" "--disk-type=hyperdisk-balanced is not allowed for us-west1" "provision_us_dt_rejected: enforces pd-standard Always Free rule"
assert_eq "$LAST_LOG" "" "provision_us_dt_rejected: makes no gcloud calls"

# --- Provisioning: Mumbai on-demand (standard & --spot) ---
run_cmd "provision_mumbai_std" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" mumbai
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

run_cmd "provision_mumbai_spot" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$PROVISION" mumbai --spot
assert_eq "$LAST_RC" "0" "provision_mumbai_spot: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-mumbai" "provision_mumbai_spot: creates gc-exit-mumbai"
assert_contains "$LAST_LOG" "--zone=asia-south1-b" "provision_mumbai_spot: uses asia-south1-b"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "provision_mumbai_spot: uses SPOT provisioning model"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "provision_mumbai_spot: stops VM on preemption"
assert_contains "$LAST_LOG" "--boot-disk-size=10GB" "provision_mumbai_spot: 10GB boot disk"

# --- Provisioning: Delhi on-demand (standard & --spot, plus --region flag & TS_AUTHKEY) ---
run_cmd "provision_delhi_std" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" delhi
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

run_cmd "provision_existing" "provision_existing" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" us-west1
assert_eq "$LAST_RC" "0" "provision_existing: exit code 0"
assert_not_contains "$LAST_LOG" "services enable" "provision_existing: skips enabling Compute API"
assert_not_contains "$LAST_LOG" "firewall-rules create" "provision_existing: skips existing firewall rules"
assert_not_contains "$LAST_LOG" "instances create" "provision_existing: skips existing VM"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_existing: still prints manual enrollment command"

# --- Provisioning: optional TS_AUTHKEY retry behavior & fail-fast startup check ---
run_cmd "provision_authkey" "provision_authkey" env -u GSKY_INFRA_PROJECT -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=3 "$PROVISION" us-west1
assert_eq "$LAST_RC" "0" "provision_authkey: exit code 0 after retry"
assert_eq "$LAST_ERR" "" "provision_authkey: suppresses gcloud compute ssh stderr during normal boot retries"
assert_contains "$LAST_OUT" "Waiting for gc-exit-us-west1 to finish booting SSH (attempt 1/3)..." "provision_authkey: prints clean single-line boot wait status"
assert_contains "$LAST_LOG" "compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap" "provision_authkey: enrolls via IAP SSH"
assert_contains "$LAST_LOG" "google-startup-scripts.service" "provision_authkey: remote check inspects google-startup-scripts.service"
assert_contains "$LAST_LOG" "sudo journalctl -u google-startup-scripts.service --no-pager -n 10" "provision_authkey: remote check prints last 10 journal lines on startup failure"
assert_not_contains "$LAST_LOG" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY never leaks into gcloud argv"
# shellcheck disable=SC2016
assert_contains "$LAST_LOG" '--auth-key="file:$key_file"' "provision_authkey: passes auth key via file: path instead of process argv"
# shellcheck disable=SC2016
assert_not_contains "$LAST_LOG" '$(cat "$key_file")' "provision_authkey: avoids command-substituting raw auth key into argv"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-mock-secret" "provision_authkey: TS_AUTHKEY streamed over stdin"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_attempts")" "2" "provision_authkey: retried after transient SSH failure"

# --- Provisioning: optional --advertise-tags / TS_TAGS / GSKY_TAILSCALE_TAGS & --tailscale-hostname / TS_HOSTNAME ---
run_cmd "provision_advertise_tags_manual" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" us-west1 --advertise-tags=tag:exit-node
assert_eq "$LAST_RC" "0" "provision_advertise_tags_manual: exit code 0"
assert_contains "$LAST_OUT" 'gcloud compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node --advertise-tags=tag:exit-node"' "provision_advertise_tags_manual: prints --advertise-tags in manual enrollment command"

run_cmd "provision_advertise_tags_authkey" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=2 "$PROVISION" us-west1 --advertise-tags=tag:exit-node
assert_eq "$LAST_RC" "0" "provision_advertise_tags_authkey: exit code 0"
# shellcheck disable=SC2016
assert_contains "$LAST_LOG" 'sudo tailscale up --advertise-exit-node --advertise-tags=tag:exit-node --auth-key="file:$key_file"' "provision_advertise_tags_authkey: passes --advertise-tags and file: auth key over IAP SSH"

run_cmd "create_ts_tags_env_normalized" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_TAGS="exit-node,us" "$GSKY" exit-node create us-west1
assert_eq "$LAST_RC" "0" "create_ts_tags_env_normalized: exit code 0"
assert_contains "$LAST_OUT" '--command="sudo tailscale up --advertise-exit-node --advertise-tags=tag:exit-node,tag:us"' "create_ts_tags_env_normalized: normalizes TS_TAGS entries with tag: prefix"

run_cmd "provision_bad_advertise_tags" "provision_fresh" env -u GSKY_INFRA_PROJECT -u TS_TAGS "$PROVISION" us-west1 --advertise-tags="tag:bad;id"
assert_eq "$LAST_RC" "1" "provision_bad_advertise_tags: exits 1"
assert_contains "$LAST_ERR" "Invalid --advertise-tags value" "provision_bad_advertise_tags: rejects invalid tag characters"

run_cmd "create_ts_hostname_and_tags_manual" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$GSKY" exit-node create us-west1 --tailscale-hostname=gc-us-west1 --advertise-tags=tag:exit-node
assert_eq "$LAST_RC" "0" "create_ts_hostname_and_tags_manual: exit code 0"
assert_contains "$LAST_OUT" '--command="sudo tailscale up --advertise-exit-node --hostname=gc-us-west1 --advertise-tags=tag:exit-node"' "create_ts_hostname_and_tags_manual: includes --hostname and --advertise-tags"

run_cmd "create_ts_hostname_space_authkey" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_TAGS -u GSKY_TAILSCALE_TAGS TS_HOSTNAME="gc-ignored" TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 "$GSKY" exit-node create mumbai --tailscale-hostname gc-mumbai --advertise-tags=tag:exit-node
assert_eq "$LAST_RC" "0" "create_ts_hostname_space_authkey: exit code 0"
# shellcheck disable=SC2016
assert_contains "$LAST_LOG" 'sudo tailscale up --advertise-exit-node --hostname=gc-mumbai --advertise-tags=tag:exit-node --auth-key="file:$key_file"' "create_ts_hostname_space_authkey: CLI --tailscale-hostname beats TS_HOSTNAME over IAP SSH"

run_cmd "create_ts_hostname_env_fallback" "provision_reuse_fw" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u GSKY_TAILSCALE_TAGS TS_HOSTNAME="gc-delhi" "$GSKY" exit-node create delhi
assert_eq "$LAST_RC" "0" "create_ts_hostname_env_fallback: exit code 0"
assert_contains "$LAST_OUT" '--command="sudo tailscale up --advertise-exit-node --hostname=gc-delhi"' "create_ts_hostname_env_fallback: uses TS_HOSTNAME fallback"

run_cmd "provision_bad_ts_hostname" "provision_fresh" env -u GSKY_INFRA_PROJECT "$PROVISION" us-west1 --tailscale-hostname="BAD_HOST!"
assert_eq "$LAST_RC" "1" "provision_bad_ts_hostname: exits 1"
assert_contains "$LAST_ERR" "Invalid --tailscale-hostname value" "provision_bad_ts_hostname: rejects invalid hostname"

# Verify config.env GSKY_TAILSCALE_TAGS loads even when GSKY_INFRA_PROJECT is exported in env,
# and verify precedence (--advertise-tags > TS_TAGS > GSKY_TAILSCALE_TAGS) and explicit opt-out.
cfg_tags_dir="$TMP_ROOT/config_tags_precedence"
setup_mock_env "$cfg_tags_dir"
mkdir -p "$cfg_tags_dir/state"
echo 'GSKY_TAILSCALE_TAGS="tag:exit-node"' >> "$cfg_tags_dir/config/config.env"

cfg_out="$(PATH="$cfg_tags_dir/bin:$PATH" GSKY_CONFIG_DIR="$cfg_tags_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$cfg_tags_dir/gcloud.log" MOCK_STATE_DIR="$cfg_tags_dir/state" env -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS GSKY_INFRA_PROJECT="override-infra" "$PROVISION" us-west1)"
assert_contains "$cfg_out" "--project=override-infra" "config_tags_env_infra: preserves exported GSKY_INFRA_PROJECT"
assert_contains "$cfg_out" '--command="sudo tailscale up --advertise-exit-node --advertise-tags=tag:exit-node"' "config_tags_env_infra: still loads GSKY_TAILSCALE_TAGS from config.env when GSKY_INFRA_PROJECT is exported"

cfg_env_clear_out="$(PATH="$cfg_tags_dir/bin:$PATH" GSKY_CONFIG_DIR="$cfg_tags_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$cfg_tags_dir/gcloud.log" MOCK_STATE_DIR="$cfg_tags_dir/state" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_TAGS="" "$PROVISION" us-west1)"
assert_not_contains "$cfg_env_clear_out" "--advertise-tags" "config_tags_clear_env: empty TS_TAGS clears GSKY_TAILSCALE_TAGS"

cfg_cli_clear_out="$(PATH="$cfg_tags_dir/bin:$PATH" GSKY_CONFIG_DIR="$cfg_tags_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$cfg_tags_dir/gcloud.log" MOCK_STATE_DIR="$cfg_tags_dir/state" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$PROVISION" us-west1 --advertise-tags="")"
assert_not_contains "$cfg_cli_clear_out" "--advertise-tags" "config_tags_clear_cli: empty --advertise-tags clears GSKY_TAILSCALE_TAGS"

cfg_cli_win_out="$(PATH="$cfg_tags_dir/bin:$PATH" GSKY_CONFIG_DIR="$cfg_tags_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$cfg_tags_dir/gcloud.log" MOCK_STATE_DIR="$cfg_tags_dir/state" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_TAGS="tag:from-env" "$PROVISION" us-west1 --advertise-tags=tag:from-cli)"
assert_contains "$cfg_cli_win_out" "--advertise-tags=tag:from-cli" "config_tags_precedence: --advertise-tags beats TS_TAGS and GSKY_TAILSCALE_TAGS"

# --- Provisioning: optional 1Password CLI reference (GSKY_TS_AUTHKEY_OP_REF) ---
op_dir="$TMP_ROOT/op_authkey"
setup_mock_env "$op_dir"
mkdir -p "$op_dir/state"
echo 'GSKY_TS_AUTHKEY_OP_REF="op://Personal/Tailscale/credential"' >> "$op_dir/config/config.env"
cat > "$op_dir/bin/op" <<'MOCKOP'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${MOCK_OP_LOG:?}"
if [[ "${MOCK_OP_FAIL:-0}" -eq 1 ]]; then
  echo "[ERROR] biometric authentication cancelled" >&2
  exit 1
fi
if [[ "${1:-}" == "read" && "${2:-}" == "op://Personal/Tailscale/credential" ]]; then
  printf 'tskey-auth-from-1password\n'
  exit 0
fi
echo "[ERROR] unexpected op args: $*" >&2
exit 2
MOCKOP
chmod +x "$op_dir/bin/op"

# 1. Reads from config.env GSKY_TS_AUTHKEY_OP_REF via op read and streams via stdin
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
op_rc=0
op_out="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" GSKY_SSH_RETRY_DELAY=0 env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS -u GSKY_TS_AUTHKEY_OP_REF "$PROVISION" mumbai --spot --tailscale-hostname=gc-mumbai 2>"$op_dir/op.err")" || op_rc=$?
assert_eq "$op_rc" "0" "op_ref_success: exits 0"
assert_eq "$(cat "$op_dir/op.log")" "read op://Personal/Tailscale/credential" "op_ref_success: calls op read with configured ref"
assert_eq "$(cat "$op_dir/state/ssh_stdin.txt")" "tskey-auth-from-1password" "op_ref_success: streams resolved key over IAP SSH stdin"
assert_not_contains "$op_out" "tskey-auth-from-1password" "op_ref_success: never prints secret to stdout"
assert_not_contains "$(cat "$op_dir/op.err")" "tskey-auth-from-1password" "op_ref_success: never prints secret to stderr"
assert_not_contains "$(cat "$op_dir/gcloud.log")" "tskey-auth-from-1password" "op_ref_success: never leaks secret into gcloud argv"

# 2. Explicit TS_AUTHKEY in env takes precedence over GSKY_TS_AUTHKEY_OP_REF (op not called)
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
op_env_rc=0
PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" GSKY_SSH_RETRY_DELAY=0 env -u GSKY_INFRA_PROJECT -u GSKY_TS_AUTHKEY_OP_REF TS_AUTHKEY="tskey-auth-direct-env" "$PROVISION" mumbai >/dev/null 2>&1 || op_env_rc=$?
assert_eq "$op_env_rc" "0" "op_ref_ts_authkey_precedence: exits 0"
assert_eq "$(cat "$op_dir/op.log")" "" "op_ref_ts_authkey_precedence: skips op when TS_AUTHKEY is set"
assert_eq "$(cat "$op_dir/state/ssh_stdin.txt")" "tskey-auth-direct-env" "op_ref_ts_authkey_precedence: uses direct TS_AUTHKEY"

# 3. Empty GSKY_TS_AUTHKEY_OP_REF="" in env opts out of config.env ref -> manual enrollment
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
op_optout_out="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY GSKY_TS_AUTHKEY_OP_REF="" "$PROVISION" mumbai)"
assert_eq "$(cat "$op_dir/op.log")" "" "op_ref_opt_out: skips op when GSKY_TS_AUTHKEY_OP_REF is empty in env"
assert_contains "$op_optout_out" 'gcloud compute ssh gc-exit-mumbai' "op_ref_opt_out: falls back to manual enrollment"

# 4. Invalid GSKY_TS_AUTHKEY_OP_REF (missing op:// prefix) fails fast with zero gcloud calls
: > "$op_dir/gcloud.log"
op_bad_rc=0
op_bad_err="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_fresh" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY GSKY_TS_AUTHKEY_OP_REF="not-an-op-ref" "$PROVISION" mumbai 2>&1 >/dev/null)" || op_bad_rc=$?
assert_eq "$op_bad_rc" "1" "op_ref_invalid: exits 1"
assert_contains "$op_bad_err" "Invalid GSKY_TS_AUTHKEY_OP_REF" "op_ref_invalid: explains op:// requirement"
assert_eq "$(cat "$op_dir/gcloud.log")" "" "op_ref_invalid: makes no gcloud calls"

# 5. Failed op read (e.g. cancelled Touch ID) exits 1 and prints manual fallback command
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
op_fail_rc=0
op_fail_err="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_reuse_fw" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" MOCK_OP_FAIL=1 env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u GSKY_TS_AUTHKEY_OP_REF "$PROVISION" mumbai 2>&1 >/dev/null)" || op_fail_rc=$?
assert_eq "$op_fail_rc" "1" "op_ref_read_fail: exits 1"
assert_contains "$op_fail_err" "Failed to read Tailscale auth key from 1Password" "op_ref_read_fail: reports 1Password failure"
assert_contains "$op_fail_err" "biometric authentication cancelled" "op_ref_read_fail: surfaces op stderr"
assert_contains "$op_fail_err" 'gcloud compute ssh gc-exit-mumbai' "op_ref_read_fail: prints manual enrollment fallback"

# 6. Interactive PTY picker skips silent authkey prompt when GSKY_TS_AUTHKEY_OP_REF is configured
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
op_pty_rc=0
PATH="$op_dir/bin:$PATH" \
  GSKY_CONFIG_DIR="$op_dir/config" \
  MOCK_SCENARIO="provision_reuse_fw" \
  MOCK_LOG="$op_dir/gcloud.log" \
  MOCK_STATE_DIR="$op_dir/state" \
  MOCK_OP_LOG="$op_dir/op.log" \
  GSKY_SSH_RETRY_DELAY=0 \
  PTY_STEPS=$'Location [1-10, q to cancel]:|2\n[1] Standard, [2] Spot [default: 1]:|2\nOptional Tailscale hostname|gc-mumbai\nOptional Tailscale ACL tags|tag:exit-node' \
  PTY_OUT="$op_dir/pty.txt" \
  python3 - env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS -u GSKY_TS_AUTHKEY_OP_REF "$GSKY" exit-node create <<'PY' || op_pty_rc=$?
import errno, os, pty, select, sys
cmd = sys.argv[1:]
steps = [line.split("|", 1) for line in os.environ["PTY_STEPS"].splitlines() if line]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
buf = bytearray()
scan_offset = 0
step_idx = 0
while True:
    r, _, _ = select.select([fd], [], [], 10.0)
    if not r:
        break
    try:
        chunk = os.read(fd, 4096)
    except OSError as exc:
        if exc.errno == errno.EIO:
            break
        raise
    if not chunk:
        break
    buf.extend(chunk)
    while step_idx < len(steps):
        prompt, resp = steps[step_idx]
        text_since = buf[scan_offset:].decode("utf-8", errors="replace")
        pos = text_since.find(prompt)
        if pos != -1:
            scan_offset += len(text_since[: pos + len(prompt)].encode("utf-8"))
            os.write(fd, (resp + "\n").encode("utf-8"))
            step_idx += 1
        else:
            break
os.close(fd)
_, status = os.waitpid(pid, 0)
with open(os.environ["PTY_OUT"], "wb") as f:
    f.write(buf)
sys.exit(os.waitstatus_to_exitcode(status))
PY
op_pty_out="$(cat "$op_dir/pty.txt")"
assert_eq "$op_pty_rc" "0" "pty_op_ref: exits 0"
assert_not_contains "$op_pty_out" "Optional Tailscale auth key" "pty_op_ref: skips manual authkey prompt when GSKY_TS_AUTHKEY_OP_REF set"
assert_contains "$op_pty_out" "Using 1Password auth-key reference" "pty_op_ref: informs user 1Password ref will be used"
assert_eq "$(cat "$op_dir/state/ssh_stdin.txt")" "tskey-auth-from-1password" "pty_op_ref: enrolls using key from mock op"

# --- Provisioning: existing VM wake-up and already-registered short-circuit ---
# 1. Existing RUNNING VM already registered in Tailscale -> skips op read and tailscale up
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
exist_reg_rc=0
exist_reg_out="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_existing_registered" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" GSKY_SSH_RETRY_DELAY=0 env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u GSKY_TS_AUTHKEY_OP_REF "$PROVISION" us-west1)" || exist_reg_rc=$?
assert_eq "$exist_reg_rc" "0" "existing_registered: exits 0"
assert_eq "$(cat "$op_dir/op.log")" "" "existing_registered: does not invoke op read"
assert_not_contains "$(cat "$op_dir/gcloud.log")" "instances create" "existing_registered: skips VM create"
assert_not_contains "$(cat "$op_dir/gcloud.log")" "instances start" "existing_registered: skips VM start"
assert_not_contains "$(cat "$op_dir/gcloud.log")" "tailscale up" "existing_registered: skips tailscale up"
assert_contains "$exist_reg_out" "already running and registered in Tailscale — nothing more to do." "existing_registered: prints nothing-more-to-do message"

# 2. Existing TERMINATED VM already registered after wake-up -> starts VM, skips op read
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
stopped_reg_rc=0
stopped_reg_out="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_existing_stopped_registered" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" GSKY_SSH_RETRY_DELAY=0 env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u GSKY_TS_AUTHKEY_OP_REF "$PROVISION" mumbai --spot --tailscale-hostname=gc-mumbai)" || stopped_reg_rc=$?
assert_eq "$stopped_reg_rc" "0" "stopped_registered: exits 0"
assert_contains "$(cat "$op_dir/gcloud.log")" "compute instances start gc-exit-mumbai --project=demo-infra --zone=asia-south1-b --quiet" "stopped_registered: wakes up stopped VM"
assert_eq "$(cat "$op_dir/op.log")" "" "stopped_registered: skips op read when already registered"
assert_contains "$stopped_reg_out" "Started 'gc-exit-mumbai' (asia-south1-b); it is already registered in Tailscale — nothing more to do." "stopped_registered: reports started and already registered"

# 3. Existing TERMINATED VM NOT registered after wake-up -> starts VM, reads op, enrolls
: > "$op_dir/gcloud.log"
: > "$op_dir/op.log"
: > "$op_dir/state/ssh_stdin.txt"
stopped_unreg_rc=0
stopped_unreg_out="$(PATH="$op_dir/bin:$PATH" GSKY_CONFIG_DIR="$op_dir/config" MOCK_SCENARIO="provision_existing_stopped_unregistered" MOCK_LOG="$op_dir/gcloud.log" MOCK_STATE_DIR="$op_dir/state" MOCK_OP_LOG="$op_dir/op.log" GSKY_SSH_RETRY_DELAY=0 env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u GSKY_TS_AUTHKEY_OP_REF "$PROVISION" mumbai --spot --tailscale-hostname=gc-mumbai)" || stopped_unreg_rc=$?
assert_eq "$stopped_unreg_rc" "0" "stopped_unregistered: exits 0"
assert_contains "$(cat "$op_dir/gcloud.log")" "compute instances start gc-exit-mumbai --project=demo-infra --zone=asia-south1-b --quiet" "stopped_unregistered: wakes up stopped VM"
assert_eq "$(cat "$op_dir/op.log")" "read op://Personal/Tailscale/credential" "stopped_unregistered: reads auth key from 1Password"
assert_eq "$(cat "$op_dir/state/ssh_stdin.txt")" "tskey-auth-from-1password" "stopped_unregistered: enrolls woken VM over IAP SSH"
assert_contains "$stopped_unreg_out" "Automated Tailscale enrollment succeeded for gc-exit-mumbai." "stopped_unregistered: reports enrollment success"

run_cmd "provision_authkey_all_fail" "provision_authkey_all_fail" env -u GSKY_INFRA_PROJECT -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=3 "$PROVISION" us-west1
assert_eq "$LAST_RC" "1" "provision_authkey_all_fail: exits 1 after exhausting retries"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_attempts")" "3" "provision_authkey_all_fail: attempted all 3 retries"
assert_contains "$LAST_OUT" "Waiting for gc-exit-us-west1 to finish booting SSH (attempt 1/3)..." "provision_authkey_all_fail: printed clean status for attempt 1"
assert_contains "$LAST_OUT" "Waiting for gc-exit-us-west1 to finish booting SSH (attempt 2/3)..." "provision_authkey_all_fail: printed clean status for attempt 2"
assert_contains "$LAST_ERR" "Automatic enrollment failed after 3 attempts." "provision_authkey_all_fail: reports failure count"
assert_contains "$LAST_ERR" "ERROR: (gcloud.compute.ssh) Connection refused" "provision_authkey_all_fail: dumps captured stderr only after all retries fail"
assert_contains "$LAST_ERR" 'gcloud compute ssh gc-exit-us-west1 --project=demo-infra --zone=us-west1-b --tunnel-through-iap --command="sudo tailscale up --advertise-exit-node"' "provision_authkey_all_fail: prints manual fallback command"

run_cmd "provision_authkey_startup_failed" "provision_authkey_startup_failed" env -u GSKY_INFRA_PROJECT TS_AUTHKEY="tskey-auth-mock-secret" GSKY_SSH_RETRY_DELAY=0 GSKY_SSH_RETRY_ATTEMPTS=10 "$PROVISION" bangkok --spot
assert_eq "$LAST_RC" "1" "provision_authkey_startup_failed: exits 1 immediately on exit 42"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_attempts")" "1" "provision_authkey_startup_failed: fails fast on attempt 1 without retrying"
assert_not_contains "$LAST_OUT" "finish booting SSH" "provision_authkey_startup_failed: does not print boot retry status"
assert_contains "$LAST_ERR" "Startup script on gc-exit-bangkok failed to install Tailscale; aborting enrollment." "provision_authkey_startup_failed: prints fail-fast error"
assert_contains "$LAST_ERR" "curl: (28) Connection timed out" "provision_authkey_startup_failed: prints captured startup journal lines"

# --- Provisioning: missing config/project fails cleanly ---
missing_rc=0
missing_err="$(env -u GSKY_INFRA_PROJECT GSKY_CONFIG_DIR="$TMP_ROOT/nonexistent" "$PROVISION" us-west1 2>&1 >/dev/null)" || missing_rc=$?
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

# --- Non-TTY behavior when no args are passed ---
run_cmd_stdin "create_non_tty_no_args" "provision_reuse_fw" "" env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create
assert_eq "$LAST_RC" "1" "create_non_tty_no_args: exits 1 without TTY"
assert_contains "$LAST_ERR" "Missing exit-node target" "create_non_tty_no_args: returns non-interactive error"
assert_not_contains "$LAST_OUT" "Select an exit-node location:" "create_non_tty_no_args: does not launch interactive menu"

run_cmd_stdin "delete_non_tty_no_args" "exit_delete_interactive" "" "$GSKY" exit-node delete
assert_eq "$LAST_RC" "1" "delete_non_tty_no_args: exits 1 without TTY"
assert_contains "$LAST_ERR" "Missing exit-node instance name" "delete_non_tty_no_args: returns non-interactive error"
assert_not_contains "$LAST_OUT" "Select an exit node to delete" "delete_non_tty_no_args: does not launch interactive menu"

# --- Interactive TTY picker: gsky exit-node create ---
run_cmd_pty "pty_create_us_west1" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|1\nOptional Tailscale hostname|\nOptional Tailscale ACL tags|\nOptional Tailscale auth key|' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_us_west1: exit code 0"
assert_contains "$LAST_OUT" "1) us-west1" "pty_create_us_west1: shows us-west1"
assert_contains "$LAST_OUT" "5) bangkok" "pty_create_us_west1: shows bangkok"
assert_contains "$LAST_OUT" "10) custom" "pty_create_us_west1: shows custom option"
assert_not_contains "$LAST_OUT" "Provisioning model" "pty_create_us_west1: skips Spot prompt for Always Free us-west1"
assert_contains "$LAST_LOG" "compute instances create gc-exit-us-west1" "pty_create_us_west1: creates gc-exit-us-west1"
assert_contains "$LAST_LOG" "--boot-disk-size=30GB" "pty_create_us_west1: uses 30GB Always Free disk"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "pty_create_us_west1: uses STANDARD model"
assert_not_contains "$LAST_LOG" "compute ssh" "pty_create_us_west1: skips authkey SSH when user presses Enter"

run_cmd_pty "pty_create_bangkok_default_spot_silent_key" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]: |5\nSpot (recommended) [default: 2]: |\nOptional Tailscale hostname|gc-bangkok\nOptional Tailscale ACL tags|tag:exit-node\nSILENT:browser login): |tskey-auth-pty-secret' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS GSKY_SSH_RETRY_DELAY=0 "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_bangkok_default_spot_silent_key: exit code 0"
assert_contains "$LAST_OUT" "[default: 2]" "pty_create_bangkok_default_spot_silent_key: explicitly displays [default: 2]"
assert_contains "$LAST_LOG" "compute instances create gc-exit-bangkok" "pty_create_bangkok_default_spot_silent_key: creates gc-exit-bangkok"
assert_contains "$LAST_LOG" "--zone=asia-southeast3-a" "pty_create_bangkok_default_spot_silent_key: uses asia-southeast3-a"
assert_contains "$LAST_LOG" "--machine-type=n4-highcpu-2" "pty_create_bangkok_default_spot_silent_key: uses n4-highcpu-2"
assert_contains "$LAST_LOG" "--boot-disk-type=hyperdisk-balanced" "pty_create_bangkok_default_spot_silent_key: uses hyperdisk-balanced"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "pty_create_bangkok_default_spot_silent_key: defaults bangkok to Spot on Enter"
assert_contains "$LAST_LOG" "--instance-termination-action=STOP" "pty_create_bangkok_default_spot_silent_key: sets STOP on preemption"
assert_contains "$LAST_LOG" "--hostname=gc-bangkok --advertise-tags=tag:exit-node" "pty_create_bangkok_default_spot_silent_key: passes prompted hostname and tags"
assert_not_contains "$LAST_OUT" "tskey-auth-pty-secret" "pty_create_bangkok_default_spot_silent_key: read -rs does not echo auth key to PTY"
assert_not_contains "$LAST_LOG" "tskey-auth-pty-secret" "pty_create_bangkok_default_spot_silent_key: auth key never leaks to gcloud argv"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-pty-secret" "pty_create_bangkok_default_spot_silent_key: passes prompted auth key to provision.sh"

run_cmd_pty "pty_create_mumbai_default_std_env_key" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|2\n[1] Standard, [2] Spot [default: 1]:|' \
  env -u GSKY_INFRA_PROJECT -u GSKY_TAILSCALE_TAGS TS_HOSTNAME="gc-mumbai" TS_TAGS="tag:exit-node" TS_AUTHKEY="tskey-auth-env-preset" GSKY_SSH_RETRY_DELAY=0 "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_mumbai_default_std_env_key: exit code 0"
assert_contains "$LAST_OUT" "[default: 1]" "pty_create_mumbai_default_std_env_key: explicitly displays [default: 1]"
assert_contains "$LAST_LOG" "compute instances create gc-exit-mumbai" "pty_create_mumbai_default_std_env_key: creates gc-exit-mumbai"
assert_contains "$LAST_LOG" "--provisioning-model=STANDARD" "pty_create_mumbai_default_std_env_key: defaults e2-micro region to Standard on Enter"
assert_not_contains "$LAST_OUT" "Optional Tailscale hostname" "pty_create_mumbai_default_std_env_key: skips hostname prompt when TS_HOSTNAME set"
assert_not_contains "$LAST_OUT" "Tailscale ACL tags" "pty_create_mumbai_default_std_env_key: skips tags prompt when TS_TAGS set"
assert_not_contains "$LAST_OUT" "Optional Tailscale auth key" "pty_create_mumbai_default_std_env_key: skips authkey prompt when TS_AUTHKEY already set in env"
assert_contains "$LAST_LOG" "--hostname=gc-mumbai --advertise-tags=tag:exit-node" "pty_create_mumbai_default_std_env_key: uses env TS_HOSTNAME and TS_TAGS"
assert_eq "$(cat "$LAST_STATE_DIR/ssh_stdin.txt")" "tskey-auth-env-preset" "pty_create_mumbai_default_std_env_key: uses env TS_AUTHKEY"

run_cmd_pty "pty_create_default_config_tags_keep" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|1\nOptional Tailscale hostname|gc-us-west1\n[default: tag:exit-node, Enter to keep|\nOptional Tailscale auth key|' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME GSKY_TAILSCALE_TAGS="tag:exit-node" "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_default_config_tags_keep: exit code 0"
assert_contains "$LAST_OUT" '--command="sudo tailscale up --advertise-exit-node --hostname=gc-us-west1 --advertise-tags=tag:exit-node"' "pty_create_default_config_tags_keep: keeps default GSKY_TAILSCALE_TAGS on Enter"

run_cmd_pty "pty_create_default_config_tags_opt_out" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|1\nOptional Tailscale hostname|\n[default: tag:exit-node, Enter to keep|-\nOptional Tailscale auth key|' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME GSKY_TAILSCALE_TAGS="tag:exit-node" "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_default_config_tags_opt_out: exit code 0"
assert_not_contains "$LAST_OUT" "--advertise-tags" "pty_create_default_config_tags_opt_out: '-' opts out of GSKY_TAILSCALE_TAGS"

run_cmd_pty "pty_create_custom_zone" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|10\nGCP zone|europe-north1-a\nOptional city/name slug|finland\n[1] Standard, [2] Spot [default: 1]:|2\nOptional Tailscale hostname|\nOptional Tailscale ACL tags|\nOptional Tailscale auth key|' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY -u TS_TAGS -u TS_HOSTNAME -u GSKY_TAILSCALE_TAGS "$GSKY" exit-node create
assert_eq "$LAST_RC" "0" "pty_create_custom_zone: exit code 0"
assert_contains "$LAST_LOG" "compute instances create gc-exit-finland" "pty_create_custom_zone: creates gc-exit-finland"
assert_contains "$LAST_LOG" "--zone=europe-north1-a" "pty_create_custom_zone: uses europe-north1-a"
assert_contains "$LAST_LOG" "--provisioning-model=SPOT" "pty_create_custom_zone: selects Spot"
assert_not_contains "$LAST_LOG" "compute ssh" "pty_create_custom_zone: uses browser login when authkey skipped"

run_cmd_pty "pty_create_cancel" "provision_reuse_fw" \
  $'Location [1-10, q to cancel]:|q' \
  env -u GSKY_INFRA_PROJECT -u TS_AUTHKEY "$GSKY" exit-node create
assert_eq "$LAST_RC" "1" "pty_create_cancel: exits 1 on q"
assert_contains "$LAST_OUT" "Aborted." "pty_create_cancel: prints Aborted"
assert_eq "$LAST_LOG" "" "pty_create_cancel: makes no gcloud calls"

# --- Interactive TTY picker: gsky exit-node delete ---
run_cmd_pty "pty_delete_pick_running" "exit_delete_interactive" \
  $'Delete which node? [1-3, q to cancel]:|2\n[y/N]:|y' \
  "$GSKY" exit-node delete
assert_eq "$LAST_RC" "0" "pty_delete_pick_running: exit code 0"
assert_contains "$LAST_OUT" "1)" "pty_delete_pick_running: lists numbered nodes"
assert_contains "$LAST_OUT" "gc-exit-finland" "pty_delete_pick_running: shows gc-exit-finland"
assert_contains "$LAST_LOG" "compute ssh gc-exit-finland --project=demo-infra --zone=europe-north1-a --tunnel-through-iap --quiet --command=sudo tailscale logout || true" "pty_delete_pick_running: runs best-effort logout on picked RUNNING node"
assert_contains "$LAST_LOG" "compute instances delete gc-exit-finland --project=demo-infra --zone=europe-north1-a --delete-disks=boot --quiet" "pty_delete_pick_running: deletes picked node and boot disk"

run_cmd_pty "pty_delete_pick_abort_confirm" "exit_delete_interactive" \
  $'Delete which node? [1-3, q to cancel]:|1\n[y/N]:|n' \
  "$GSKY" exit-node delete
assert_eq "$LAST_RC" "1" "pty_delete_pick_abort_confirm: exits 1 when confirmation declined"
assert_contains "$LAST_OUT" "Aborted." "pty_delete_pick_abort_confirm: prints Aborted"
assert_not_contains "$LAST_LOG" "compute instances delete" "pty_delete_pick_abort_confirm: does not delete VM"

run_cmd_pty "pty_delete_cancel" "exit_delete_interactive" \
  $'Delete which node? [1-3, q to cancel]:|q' \
  "$GSKY" exit-node delete
assert_eq "$LAST_RC" "1" "pty_delete_cancel: exits 1 on q"
assert_contains "$LAST_OUT" "Aborted." "pty_delete_cancel: prints Aborted"
assert_not_contains "$LAST_LOG" "compute instances delete" "pty_delete_cancel: does not delete VM"

run_cmd_pty "pty_delete_empty" "exit_list_empty" "" "$GSKY" exit-node delete
assert_eq "$LAST_RC" "0" "pty_delete_empty: exits 0 when no nodes exist"
assert_contains "$LAST_OUT" "No Tailscale exit nodes found in demo-infra." "pty_delete_empty: prints empty message"

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
