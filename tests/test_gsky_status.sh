#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gsky-test.XXXXXX")"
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
  local projects="$2"
  local scenario="$3"

  mkdir -p "$case_dir/bin" "$case_dir/config"
  cat > "$case_dir/config/config.env" <<EOF
GSKY_BILLING_ACCOUNT="000000-111111-222222"
GSKY_CURRENCY="INR"
GSKY_BUDGET_ID="budget-001"
GSKY_INFRA_PROJECT="demo-infra"
GSKY_PROJECTS="$projects"
GSKY_REGION="asia-south1"
GSKY_INFRA_CUTOFF_MULTIPLIER="1.2"
EOF

  cat > "$case_dir/bin/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail

scenario="${MOCK_SCENARIO:?}"
log_file="${MOCK_LOG:?}"

project=""
filter=""
for arg in "$@"; do
  case "$arg" in
    --project=*) project="${arg#--project=}" ;;
    --filter=*) filter="${arg#--filter=}" ;;
  esac
done

printf '%s\n' "$*" >> "$log_file"

cmd="${1:-} ${2:-} ${3:-}"
tab=$'\t'

case "$cmd" in
  "config list "*)
    echo "account: dev@example.com"
    echo "project: demo-lab"
    exit 0
    ;;
  "billing budgets describe")
    echo "DISPLAY_NAME    UNITS  CURRENCY_CODE"
    echo "Monthly Cap     900    INR"
    exit 0
    ;;
  "billing projects list")
    echo "PROJECT_ID  BILLING_ACCOUNT_ID    BILLING_ENABLED"
    echo "demo-infra  000000-111111-222222  True"
    exit 0
    ;;
  "billing projects link")
    exit 0
    ;;
esac

case "$scenario" in
  mixed)
    case "$cmd" in
      "services list "*)
        case "$project" in
          demo-infra)
            printf '%s\n' compute.googleapis.com run.googleapis.com storage.googleapis.com
            ;;
          demo-ai)
            printf '%s\n' storage.googleapis.com
            ;;
          demo-apps)
            printf '%s\n' run.googleapis.com
            ;;
          demo-lab)
            printf '%s\n' serviceusage.googleapis.com
            ;;
        esac
        ;;
      "compute instances list")
        if [[ -n "$filter" ]]; then
          echo "ERROR: expected no VM status filter, got: $filter" >&2
          exit 2
        fi
        if [[ "$project" == "demo-infra" ]]; then
          printf 'gc-exit-us-west1%sus-west1-b%se2-micro%sRUNNING%s34.1.2.3\n' "$tab" "$tab" "$tab" "$tab"
          printf 'private-node%sasia-south1-a%se2-small%sSTAGING%s\n' "$tab" "$tab" "$tab" "$tab"
          printf 'gc-exit-bangkok%sasia-southeast3-a%sn4-highcpu-2%sTERMINATED%s\n' "$tab" "$tab" "$tab" "$tab"
        fi
        ;;
      "compute disks list")
        if [[ "$project" == "demo-infra" ]]; then
          printf 'gc-exit-us-west1%sus-west1-b%s%s30%spd-standard%sREADY%sgc-exit-us-west1\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'gc-exit-bangkok%sasia-southeast3-a%s%s10%shyperdisk-balanced%sREADY%sgc-exit-bangkok\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'orphan-regional%s%sus-west1%s20%spd-standard%sREADY%s\n' "$tab" "$tab" "$tab" "$tab" "$tab" "$tab"
        fi
        ;;
      "compute addresses list")
        if [[ "$filter" != "addressType=EXTERNAL" ]]; then
          echo "ERROR: unexpected address filter: $filter" >&2
          exit 2
        fi
        if [[ "$project" == "demo-infra" ]]; then
          printf 'unused-ip%s34.10.20.30%sasia-south1%sRESERVED%s\n' "$tab" "$tab" "$tab" "$tab"
          printf 'exit-ip%s34.10.20.31%sus-west1%sIN_USE%sgc-exit-us-west1\n' "$tab" "$tab" "$tab" "$tab"
          printf 'global-ip%s35.200.1.2%s%sRESERVED%s\n' "$tab" "$tab" "$tab" "$tab"
        fi
        ;;
      "run services list")
        if [[ -n "${CLOUDSDK_RUN_REGION:-}" ]]; then
          echo "ERROR: CLOUDSDK_RUN_REGION should be empty" >&2
          exit 2
        fi
        if [[ "$project" == "demo-infra" ]]; then
          printf 'stop-billing%sasia-south1%s%s%s%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'zero-explicit%sasia-south1%s0%s0%s%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'warm-rev%sus-central1%s2%s%s%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'warm-svc%sasia-south1%s%s1%s%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'manual-svc%sus-west1%s%s%smanual%s3\n' "$tab" "$tab" "$tab" "$tab" "$tab"
          printf 'stale-manual%sus-west1%s0%s%sautomatic%s4\n' "$tab" "$tab" "$tab" "$tab" "$tab"
        fi
        ;;
      "storage buckets list")
        if [[ "$project" == "demo-infra" ]]; then
          printf 'demo-backups%sASIA-SOUTH1%sregion%sCOLDLINE\n' "$tab" "$tab" "$tab"
          printf 'demo-sources%sUS-WEST1%sregion%sSTANDARD\n' "$tab" "$tab" "$tab"
        fi
        ;;
    esac
    ;;

  clean)
    case "$cmd" in
      "services list "*)
        case "$project" in
          demo-infra) printf '%s\n' run.googleapis.com storage.googleapis.com ;;
          demo-ai) printf '%s\n' storage.googleapis.com ;;
        esac
        ;;
      "run services list")
        printf 'stop-billing%sasia-south1%s%s%s%s\n' "$tab" "$tab" "$tab" "$tab" "$tab"
        ;;
      "storage buckets list")
        # Empty output, noisy gcloud stderr on 0 items
        echo "Listed 0 items." >&2
        ;;
    esac
    ;;

  serviceusage_disabled)
    case "$cmd" in
      "services list "*)
        echo "ERROR: (gcloud.services.list) PERMISSION_DENIED: Service Usage API has not been used in project $project before or it is disabled." >&2
        echo "  reason: SERVICE_DISABLED" >&2
        exit 1
        ;;
      "compute instances list"|"compute disks list"|"compute addresses list")
        echo "ERROR: Compute Engine API has not been used in project $project before or it is disabled." >&2
        exit 1
        ;;
      "run services list")
        echo "ERROR: API [run.googleapis.com] not enabled on project [$project]." >&2
        exit 1
        ;;
      "storage buckets list")
        printf 'fallback-bucket%sUS-CENTRAL1%sregion%sSTANDARD\n' "$tab" "$tab" "$tab"
        ;;
    esac
    ;;

  billing_disabled_warning)
    case "$cmd" in
      "services list "*)
        if [[ "$project" == "demo-lab" ]]; then
          printf '%s\n' compute.googleapis.com storage.googleapis.com
        else
          printf '%s\n' storage.googleapis.com
        fi
        ;;
      "compute instances list"|"compute addresses list")
        exit 0
        ;;
      "compute disks list")
        if [[ "$project" == "demo-lab" ]]; then
          echo "ERROR: (gcloud.compute.disks.list) The billing account for the owning project is disabled in state closed." >&2
          exit 1
        fi
        ;;
      "storage buckets list")
        if [[ "$project" == "demo-lab" ]]; then
          echo "ERROR: (gcloud.storage.buckets.list) The billing account for the owning project is disabled in state closed." >&2
          exit 1
        else
          printf 'infra-bucket%sASIA-SOUTH1%sregion%sSTANDARD\n' "$tab" "$tab" "$tab"
        fi
        ;;
    esac
    ;;
esac
MOCK
  chmod +x "$case_dir/bin/gcloud"
}

run_case() {
  local name="$1"
  local projects="$2"
  local scenario="$3"
  local case_dir="$TMP_ROOT/$name"
  setup_mock_env "$case_dir" "$projects" "$scenario"

  local out_file="$case_dir/stdout.txt"
  local err_file="$case_dir/stderr.txt"
  local log_file="$case_dir/gcloud.log"
  : > "$log_file"

  local rc=0
  PATH="$case_dir/bin:$PATH" \
    GSKY_CONFIG_DIR="$case_dir/config" \
    MOCK_SCENARIO="$scenario" \
    MOCK_LOG="$log_file" \
    "$GSKY" status >"$out_file" 2>"$err_file" || rc=$?

  LAST_RC="$rc"
  LAST_OUT="$(cat "$out_file")"
  LAST_ERR="$(cat "$err_file")"
  LAST_LOG="$(cat "$log_file")"
}

# Case 1: Mixed resources, deduplication, whitespace trimming, disabled API skipping
run_case "mixed" " demo-infra , demo-ai, demo-apps , demo-lab, demo-ai " "mixed"
assert_eq "$LAST_RC" "0" "mixed: exit code 0"
assert_eq "$LAST_ERR" "" "mixed: empty stderr"
assert_contains "$LAST_OUT" "=== Idle-Resource Audit (4 projects) ===" "mixed: deduplicated project count"
assert_contains "$LAST_OUT" "-- Compute Engine VMs --" "mixed: shows Compute Engine VMs section"
assert_contains "$LAST_OUT" "gc-exit-us-west1" "mixed: running VM shown"
assert_contains "$LAST_OUT" "34.1.2.3" "mixed: VM external IP shown"
assert_contains "$LAST_OUT" "private-node" "mixed: staging VM without IP shown"
assert_contains "$LAST_OUT" "gc-exit-bangkok" "mixed: stopped/preempted TERMINATED VM shown"
assert_contains "$LAST_OUT" "TERMINATED" "mixed: TERMINATED status visible"
assert_contains "$LAST_OUT" "-- Compute Disks --" "mixed: shows Compute Disks section"
assert_contains "$LAST_OUT" "hyperdisk-balanced" "mixed: stopped VM hyperdisk-balanced disk shown"
assert_contains "$LAST_OUT" "orphan-regional" "mixed: unattached regional disk shown"
assert_contains "$LAST_OUT" "ATTACHED_TO" "mixed: Compute Disks header shown"
assert_contains "$LAST_OUT" "warm-rev" "mixed: revision-level minScale > 0 shown"
assert_contains "$LAST_OUT" "warm-svc" "mixed: service-level minScale > 0 shown"
assert_contains "$LAST_OUT" "manual-svc" "mixed: manual scaling > 0 shown"
assert_not_contains "$LAST_OUT" "stop-billing" "mixed: unset minScale excluded"
assert_not_contains "$LAST_OUT" "zero-explicit" "mixed: minScale=0 excluded"
assert_not_contains "$LAST_OUT" "stale-manual" "mixed: automatic mode ignores stale manualInstanceCount"
assert_contains "$LAST_OUT" "unused-ip" "mixed: reserved regional external IP shown"
assert_contains "$LAST_OUT" "exit-ip" "mixed: in-use regional external IP shown"
assert_contains "$LAST_OUT" "global-ip" "mixed: global external IP shown"
assert_contains "$LAST_OUT" "global" "mixed: empty region rendered as global"
assert_contains "$LAST_OUT" "demo-backups" "mixed: storage bucket 1 shown"
assert_contains "$LAST_OUT" "demo-sources" "mixed: storage bucket 2 shown"
assert_not_contains "$LAST_OUT" "-- Audit Warnings --" "mixed: no warnings"
assert_not_contains "$LAST_LOG" "compute instances list --project=demo-ai" "mixed: compute skipped for demo-ai"
assert_not_contains "$LAST_LOG" "compute disks list --project=demo-ai" "mixed: compute disks skipped for demo-ai"
assert_not_contains "$LAST_LOG" "run services list --project=demo-ai" "mixed: run skipped for demo-ai"
assert_not_contains "$LAST_LOG" "storage buckets list --project=demo-apps" "mixed: storage skipped for demo-apps"
assert_not_contains "$LAST_LOG" "storage buckets list --project=demo-lab" "mixed: storage skipped for demo-lab"

# Case 2: Clean account with zero billable/idle resources
run_case "clean" "demo-infra,demo-ai" "clean"
assert_eq "$LAST_RC" "0" "clean: exit code 0"
assert_eq "$LAST_ERR" "" "clean: stderr suppressed (no Listed 0 items noise)"
assert_contains "$LAST_OUT" "-- Compute Disks --"$'\n'"None (compute.googleapis.com disabled on 2/2 projects)" "clean: disks skipped summary"
assert_contains "$LAST_OUT" "None (compute.googleapis.com disabled on 2/2 projects)" "clean: compute skipped summary"
assert_contains "$LAST_OUT" "None (run.googleapis.com disabled on 1/2 projects)" "clean: run skipped summary"
assert_contains "$LAST_OUT" "-- Cloud Storage Buckets --"$'\n'"None" "clean: empty buckets prints None"

# Case 3: serviceusage.googleapis.com disabled fallback
run_case "fallback" "demo-infra" "serviceusage_disabled"
assert_eq "$LAST_RC" "0" "fallback: exit code 0"
assert_eq "$LAST_ERR" "" "fallback: empty stderr"
assert_contains "$LAST_OUT" "=== Idle-Resource Audit (1 project) ===" "fallback: singular project label"
assert_contains "$LAST_OUT" "None (compute.googleapis.com disabled on 1/1 project)" "fallback: compute skipped cleanly"
assert_contains "$LAST_OUT" "None (run.googleapis.com disabled on 1/1 project)" "fallback: run skipped cleanly"
assert_contains "$LAST_OUT" "fallback-bucket" "fallback: storage bucket still discovered"
assert_not_contains "$LAST_OUT" "-- Audit Warnings --" "fallback: disabled APIs produce no warnings"

# Case 4: Real non-disabled-API error (billing disabled on one project)
run_case "billing_warn" "demo-infra,demo-lab" "billing_disabled_warning"
assert_eq "$LAST_RC" "0" "billing_warn: exit code 0 despite single-project error"
assert_contains "$LAST_OUT" "infra-bucket" "billing_warn: healthy project still audited"
assert_contains "$LAST_OUT" "-- Audit Warnings --" "billing_warn: warnings section shown"
assert_contains "$LAST_OUT" "demo-lab (compute disks):" "billing_warn: disk error not swallowed as disabled API"
assert_contains "$LAST_OUT" "demo-lab (storage buckets):" "billing_warn: billing error not swallowed as disabled API"

# Case 5: Empty GSKY_PROJECTS
run_case "empty_projects" "" "clean"
assert_eq "$LAST_RC" "0" "empty_projects: exit code 0"
assert_contains "$LAST_OUT" "No projects configured in GSKY_PROJECTS." "empty_projects: helpful message shown"

# Case 6: gsky relink trims whitespace and handles empty GSKY_PROJECTS cleanly
relink_dir="$TMP_ROOT/relink_trim"
setup_mock_env "$relink_dir" " demo-infra , demo-ai " "clean"
relink_log="$relink_dir/gcloud.log"
: > "$relink_log"
relink_rc=0
relink_out="$(PATH="$relink_dir/bin:$PATH" GSKY_CONFIG_DIR="$relink_dir/config" MOCK_SCENARIO="clean" MOCK_LOG="$relink_log" "$GSKY" relink 2>&1)" || relink_rc=$?
assert_eq "$relink_rc" "0" "relink_trim: exit code 0"
assert_contains "$(cat "$relink_log")" "billing projects link demo-infra --billing-account=000000-111111-222222 --quiet" "relink_trim: links trimmed demo-infra"
assert_contains "$(cat "$relink_log")" "billing projects link demo-ai --billing-account=000000-111111-222222 --quiet" "relink_trim: links trimmed demo-ai"
assert_contains "$relink_out" "Relinking demo-infra" "relink_trim: reports relinking"

relink_empty_dir="$TMP_ROOT/relink_empty"
setup_mock_env "$relink_empty_dir" "" "clean"
relink_empty_log="$relink_empty_dir/gcloud.log"
: > "$relink_empty_log"
relink_empty_rc=0
relink_empty_out="$(PATH="$relink_empty_dir/bin:$PATH" GSKY_CONFIG_DIR="$relink_empty_dir/config" MOCK_SCENARIO="clean" MOCK_LOG="$relink_empty_log" "$GSKY" relink 2>&1)" || relink_empty_rc=$?
assert_eq "$relink_empty_rc" "0" "relink_empty: exit code 0 on empty GSKY_PROJECTS"
assert_contains "$relink_empty_out" "No projects configured in GSKY_PROJECTS." "relink_empty: prints helpful message"
assert_eq "$(cat "$relink_empty_log")" "" "relink_empty: makes no gcloud calls"

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
