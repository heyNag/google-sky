#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"
DNS_PROVISION="$REPO_ROOT/infra/dns/provision-zone.sh"
BACKUP_PROVISION="$REPO_ROOT/infra/backups/provision-bucket.sh"
BACKUP_LIFECYCLE="$REPO_ROOT/infra/backups/lifecycle.json"
COLAB_HELPER="$REPO_ROOT/infra/lab/colab-bucket.sh"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gsky-infra-test.XXXXXX")"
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
  mkdir -p "$case_dir/bin" "$case_dir/config" "$case_dir/state"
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

# Capture any --lifecycle-file contents for test assertions
for arg in "$@"; do
  case "$arg" in
    --lifecycle-file=*)
      lf="${arg#--lifecycle-file=}"
      if [[ -f "$lf" ]]; then
        cp "$lf" "$state_dir/last_lifecycle.json"
      fi
      ;;
  esac
done

cmd="${1:-} ${2:-} ${3:-}"
tab=$'\t'

case "$scenario" in
  dns_fresh)
    case "$cmd" in
      "services list "*) exit 0 ;;
      "services enable "*) exit 0 ;;
      "dns managed-zones describe")
        if [[ -f "$state_dir/zone_created" ]]; then
          printf 'ns-cloud-a1.googledomains.com.\nns-cloud-a2.googledomains.com.\n'
          exit 0
        fi
        exit 1
        ;;
      "dns managed-zones create")
        : > "$state_dir/zone_created"
        exit 0
        ;;
    esac
    ;;

  dns_existing)
    case "$cmd" in
      "services list "*) echo "dns.googleapis.com"; exit 0 ;;
      "dns managed-zones describe")
        printf 'ns-cloud-a1.googledomains.com.\nns-cloud-a2.googledomains.com.\n'
        exit 0
        ;;
    esac
    ;;

  backup_fresh|colab_fresh)
    case "$cmd" in
      "services list "*) exit 0 ;;
      "services enable "*) exit 0 ;;
      "storage buckets describe") exit 1 ;;
      "storage buckets create") exit 0 ;;
      "storage buckets update") exit 0 ;;
    esac
    ;;

  backup_existing|colab_existing)
    case "$cmd" in
      "services list "*) echo "storage.googleapis.com"; exit 0 ;;
      "storage buckets describe") exit 0 ;;
      "storage buckets update") exit 0 ;;
      "storage rm "*) exit 0 ;;
    esac
    ;;

  colab_clean_empty)
    case "$cmd" in
      "storage buckets describe") exit 0 ;;
      "storage rm "*)
        echo "ERROR: (gcloud.storage.rm) The following URLs matched no objects or files: gs://exp-colab-demo-lab/**" >&2
        exit 1
        ;;
    esac
    ;;

  colab_list_populated)
    case "$cmd" in
      "storage buckets list")
        printf 'exp-colab-demo-lab%sUS-WEST1%sregion%sSTANDARD%scolab\n' "$tab" "$tab" "$tab" "$tab"
        printf 'exp-vision-demo-lab%sUS-CENTRAL1%sregion%sSTANDARD%svision\n' "$tab" "$tab" "$tab" "$tab"
        exit 0
        ;;
    esac
    ;;

  colab_list_empty)
    case "$cmd" in
      "storage buckets list") exit 0 ;;
    esac
    ;;

  colab_not_found)
    case "$cmd" in
      "storage buckets describe") exit 1 ;;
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

# =============================================================================
# Cloud DNS (infra/dns/provision-zone.sh)
# =============================================================================

run_cmd "dns_fresh" "dns_fresh" env -u GSKY_INFRA_PROJECT -u GSKY_DNS_DOMAIN "$DNS_PROVISION" --domain=Example.COM.
assert_eq "$LAST_RC" "0" "dns_fresh: exit code 0"
assert_eq "$LAST_ERR" "" "dns_fresh: empty stderr"
assert_contains "$LAST_LOG" "services enable dns.googleapis.com --project=demo-infra" "dns_fresh: enables Cloud DNS API"
assert_contains "$LAST_LOG" "dns managed-zones create example-com --project=demo-infra --dns-name=example.com. --visibility=public --labels=service=dns" "dns_fresh: normalizes domain and creates public zone with service=dns"
assert_not_contains "$LAST_LOG" "--dnssec-state=on" "dns_fresh: DNSSEC off by default"
assert_contains "$LAST_OUT" "ns-cloud-a1.googledomains.com." "dns_fresh: prints authoritative NS records"

run_cmd "dns_dnssec_custom_zone" "dns_fresh" env -u GSKY_INFRA_PROJECT GSKY_DNS_DOMAIN="sub.example.org" "$DNS_PROVISION" --zone-name=custom-zone --dnssec
assert_eq "$LAST_RC" "0" "dns_dnssec_custom_zone: exit code 0"
assert_contains "$LAST_LOG" "dns managed-zones create custom-zone --project=demo-infra --dns-name=sub.example.org." "dns_dnssec_custom_zone: honors GSKY_DNS_DOMAIN and --zone-name"
assert_contains "$LAST_LOG" "--dnssec-state=on" "dns_dnssec_custom_zone: enables DNSSEC"

run_cmd "dns_existing" "dns_existing" env -u GSKY_INFRA_PROJECT "$DNS_PROVISION" --domain=example.com
assert_eq "$LAST_RC" "0" "dns_existing: exit code 0"
assert_not_contains "$LAST_LOG" "services enable" "dns_existing: skips enabling API"
assert_not_contains "$LAST_LOG" "dns managed-zones create" "dns_existing: idempotently skips existing zone"
assert_contains "$LAST_OUT" "ns-cloud-a1.googledomains.com." "dns_existing: still prints NS records"

run_cmd "dns_bad_domain" "dns_fresh" env -u GSKY_INFRA_PROJECT "$DNS_PROVISION" --domain=not_a_domain
assert_eq "$LAST_RC" "1" "dns_bad_domain: exits 1"
assert_contains "$LAST_ERR" "Invalid domain name" "dns_bad_domain: rejects invalid domain"

run_cmd "dns_missing_domain" "dns_fresh" env -u GSKY_INFRA_PROJECT -u GSKY_DNS_DOMAIN "$DNS_PROVISION"
assert_eq "$LAST_RC" "1" "dns_missing_domain: exits 1"
assert_contains "$LAST_ERR" "Missing domain" "dns_missing_domain: reports missing domain"

# =============================================================================
# Coldline/Archive Backups (infra/backups/)
# =============================================================================

json_rc=0
python3 -m json.tool "$BACKUP_LIFECYCLE" >/dev/null || json_rc=$?
assert_eq "$json_rc" "0" "backup_lifecycle: valid JSON"
lifecycle_src="$(cat "$BACKUP_LIFECYCLE")"
assert_contains "$lifecycle_src" '"storageClass": "ARCHIVE"' "backup_lifecycle: transitions old backups to ARCHIVE"
assert_contains "$lifecycle_src" '"AbortIncompleteMultipartUpload"' "backup_lifecycle: cleans up incomplete multipart uploads"

run_cmd "backup_fresh_default" "backup_fresh" env -u GSKY_INFRA_PROJECT -u GSKY_REGION -u GSKY_BACKUP_BUCKET "$BACKUP_PROVISION"
assert_eq "$LAST_RC" "0" "backup_fresh_default: exit code 0"
assert_eq "$LAST_ERR" "" "backup_fresh_default: empty stderr"
assert_contains "$LAST_LOG" "services enable storage.googleapis.com --project=demo-infra" "backup_fresh_default: enables Storage API"
assert_contains "$LAST_LOG" "storage buckets create gs://demo-infra-backups --project=demo-infra --location=asia-south1 --default-storage-class=COLDLINE --uniform-bucket-level-access --public-access-prevention --labels=service=backups" "backup_fresh_default: creates Coldline bucket with service=backups"
assert_contains "$LAST_LOG" "storage buckets update gs://demo-infra-backups --project=demo-infra --update-labels=service=backups --lifecycle-file=$BACKUP_LIFECYCLE --uniform-bucket-level-access --public-access-prevention --quiet --versioning" "backup_fresh_default: applies lifecycle policy and versioning"

run_cmd "backup_archive_custom" "backup_fresh" env -u GSKY_INFRA_PROJECT "$BACKUP_PROVISION" --bucket=gs://custom-vault/ --location=US-WEST1 --storage-class=archive --no-versioning
assert_eq "$LAST_RC" "0" "backup_archive_custom: exit code 0"
assert_contains "$LAST_LOG" "storage buckets create gs://custom-vault --project=demo-infra --location=us-west1 --default-storage-class=ARCHIVE" "backup_archive_custom: normalizes bucket/location/storage class"
assert_contains "$LAST_LOG" "--no-versioning" "backup_archive_custom: supports --no-versioning"

run_cmd "backup_existing_idempotent" "backup_existing" env -u GSKY_INFRA_PROJECT "$BACKUP_PROVISION"
assert_eq "$LAST_RC" "0" "backup_existing_idempotent: exit code 0"
assert_not_contains "$LAST_LOG" "services enable" "backup_existing_idempotent: skips enabling API"
assert_not_contains "$LAST_LOG" "storage buckets create" "backup_existing_idempotent: skips recreating bucket"
assert_contains "$LAST_LOG" "storage buckets update gs://demo-infra-backups" "backup_existing_idempotent: syncs lifecycle and labels"

run_cmd "backup_bad_class" "backup_fresh" env -u GSKY_INFRA_PROJECT "$BACKUP_PROVISION" --storage-class=STANDARD
assert_eq "$LAST_RC" "1" "backup_bad_class: exits 1"
assert_contains "$LAST_ERR" "Invalid --storage-class" "backup_bad_class: enforces COLDLINE or ARCHIVE"

# =============================================================================
# Colab Dataset Buckets (infra/lab/colab-bucket.sh + gsky lab-bucket)
# =============================================================================

run_cmd "colab_create_default" "colab_fresh" env -u GSKY_LAB_PROJECT -u GSKY_PROJECTS "$GSKY" lab-bucket create
assert_eq "$LAST_RC" "0" "colab_create_default: exit code 0"
assert_eq "$LAST_ERR" "" "colab_create_default: empty stderr"
assert_contains "$LAST_LOG" "storage buckets create gs://exp-colab-demo-lab --project=demo-lab --location=us-west1 --default-storage-class=STANDARD --uniform-bucket-level-access --public-access-prevention --soft-delete-duration=0 --labels=service=colab,experiment=colab" "colab_create_default: auto-detects demo-lab and creates Always Free US bucket with soft-delete=0"
assert_contains "$LAST_LOG" "storage buckets update gs://exp-colab-demo-lab --project=demo-lab --update-labels=service=colab,experiment=colab" "colab_create_default: applies lifecycle policy"
assert_contains "$(cat "$LAST_STATE_DIR/last_lifecycle.json")" '"age": 30' "colab_create_default: sets 30-day default expiry"
assert_contains "$LAST_OUT" "from google.colab import auth" "colab_create_default: prints Colab snippet"

run_cmd "colab_create_experiment" "colab_fresh" env -u GSKY_LAB_PROJECT "$GSKY" lab-bucket create vision --location=us-central1 --expire-days=14
assert_eq "$LAST_RC" "0" "colab_create_experiment: exit code 0"
assert_contains "$LAST_LOG" "storage buckets create gs://exp-vision-demo-lab --project=demo-lab --location=us-central1 --default-storage-class=STANDARD" "colab_create_experiment: names bucket exp-vision-demo-lab in us-central1"
assert_contains "$(cat "$LAST_STATE_DIR/last_lifecycle.json")" '"age": 14' "colab_create_experiment: sets custom 14-day expiry"

run_cmd "colab_create_no_expire" "colab_fresh" env GSKY_LAB_PROJECT="custom-lab" "$COLAB_HELPER" create llm --no-expire
assert_eq "$LAST_RC" "0" "colab_create_no_expire: exit code 0"
assert_contains "$LAST_LOG" "storage buckets create gs://exp-llm-custom-lab --project=custom-lab" "colab_create_no_expire: honors GSKY_LAB_PROJECT"
assert_not_contains "$(cat "$LAST_STATE_DIR/last_lifecycle.json")" '"type": "Delete"' "colab_create_no_expire: omits object deletion rule"

run_cmd "colab_reject_paid_region" "colab_fresh" "$GSKY" lab-bucket create --location=asia-south1
assert_eq "$LAST_RC" "1" "colab_reject_paid_region: exits 1"
assert_contains "$LAST_ERR" "outside the US Always Free regions" "colab_reject_paid_region: protects US Always Free tier"
assert_eq "$LAST_LOG" "" "colab_reject_paid_region: makes no gcloud calls"

run_cmd "colab_allow_paid_region" "colab_fresh" "$GSKY" lab-bucket create --location=asia-south1 --allow-paid-region
assert_eq "$LAST_RC" "0" "colab_allow_paid_region: succeeds when explicitly overridden"
assert_contains "$LAST_LOG" "--location=asia-south1" "colab_allow_paid_region: honors explicit region"

run_cmd "colab_list_populated" "colab_list_populated" "$GSKY" lab-bucket list
assert_eq "$LAST_RC" "0" "colab_list_populated: exit code 0"
assert_contains "$LAST_LOG" "storage buckets list --project=demo-lab --filter=labels.service=colab" "colab_list_populated: filters by service=colab"
assert_contains "$LAST_OUT" "exp-colab-demo-lab" "colab_list_populated: shows default bucket"
assert_contains "$LAST_OUT" "exp-vision-demo-lab" "colab_list_populated: shows vision bucket"

run_cmd "colab_list_empty" "colab_list_empty" "$GSKY" lab-bucket list
assert_eq "$LAST_RC" "0" "colab_list_empty: exit code 0"
assert_contains "$LAST_OUT" "No Colab buckets found in demo-lab" "colab_list_empty: prints empty message"

run_cmd "colab_clean_yes" "colab_existing" "$GSKY" lab-bucket clean vision --yes
assert_eq "$LAST_RC" "0" "colab_clean_yes: exit code 0"
assert_contains "$LAST_LOG" "storage rm --recursive --all-versions gs://exp-vision-demo-lab/** --project=demo-lab --quiet" "colab_clean_yes: removes objects while keeping bucket"

run_cmd "colab_clean_already_empty" "colab_clean_empty" "$GSKY" lab-bucket clean --yes
assert_eq "$LAST_RC" "0" "colab_clean_already_empty: exits 0 cleanly when bucket already empty"
assert_contains "$LAST_OUT" "already empty" "colab_clean_already_empty: reports already empty"

run_cmd_stdin "colab_clean_abort" "colab_existing" $'n\n' "$GSKY" lab-bucket clean vision
assert_eq "$LAST_RC" "1" "colab_clean_abort: exits 1 on n"
assert_not_contains "$LAST_LOG" "storage rm" "colab_clean_abort: does not remove objects"

run_cmd "colab_delete_yes" "colab_existing" "$GSKY" lab-bucket delete vision --yes
assert_eq "$LAST_RC" "0" "colab_delete_yes: exit code 0"
assert_contains "$LAST_LOG" "storage rm --recursive --all-versions gs://exp-vision-demo-lab --project=demo-lab --quiet" "colab_delete_yes: deletes bucket and all objects"

run_cmd_stdin "colab_delete_confirm_y" "colab_existing" $'y\n' "$GSKY" lab-bucket delete
assert_eq "$LAST_RC" "0" "colab_delete_confirm_y: deletes default bucket on y"
assert_contains "$LAST_LOG" "storage rm --recursive --all-versions gs://exp-colab-demo-lab --project=demo-lab --quiet" "colab_delete_confirm_y: targets default exp-colab-demo-lab"

run_cmd "colab_extra_positional_arg" "colab_fresh" "$GSKY" lab-bucket create vision extra
assert_eq "$LAST_RC" "1" "colab_extra_positional_arg: exits 1 on extra positional arg"
assert_contains "$LAST_ERR" "Unexpected argument: extra" "colab_extra_positional_arg: reports unexpected argument"

run_cmd "colab_delete_not_found" "colab_not_found" "$GSKY" lab-bucket delete ghost --yes
assert_eq "$LAST_RC" "1" "colab_delete_not_found: exits 1"
assert_contains "$LAST_ERR" "not found in demo-lab" "colab_delete_not_found: reports missing bucket"

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
