#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
GSKY="$REPO_ROOT/cli/gsky"

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/gsky-doctor-test.XXXXXX")"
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
  local mode="${2:-600}"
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
  chmod "$mode" "$case_dir/config/config.env"

  cat > "$case_dir/bin/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail

scenario="${MOCK_SCENARIO:?}"
log_file="${MOCK_LOG:?}"

printf '%s\n' "$*" >> "$log_file"

cmd="${1:-} ${2:-} ${3:-}"
tab=$'\t'

case "$scenario" in
  healthy)
    case "$cmd" in
      "services list "*)
        printf '%s\n' \
          cloudbilling.googleapis.com \
          cloudbuild.googleapis.com \
          cloudfunctions.googleapis.com \
          eventarc.googleapis.com \
          run.googleapis.com \
          pubsub.googleapis.com \
          artifactregistry.googleapis.com
        ;;
      "pubsub topics describe")
        echo "projects/demo-infra/topics/billing-alerts"
        ;;
      "iam service-accounts describe")
        echo "billing-killer@demo-infra.iam.gserviceaccount.com"
        ;;
      "billing accounts get-iam-policy")
        printf '%s\n' \
          "user:owner@example.com" \
          "serviceAccount:billing-killer@demo-infra.iam.gserviceaccount.com"
        ;;
      "billing budgets describe")
        printf 'Monthly Guardrail%sprojects/demo-infra/topics/billing-alerts\n' "$tab"
        ;;
      "functions describe stop-billing")
        printf 'ACTIVE%sbilling-killer@demo-infra.iam.gserviceaccount.com%sprojects/demo-infra/topics/billing-alerts\n' "$tab" "$tab"
        ;;
    esac
    ;;

  broken)
    case "$cmd" in
      "services list "*)
        printf '%s\n' cloudbilling.googleapis.com pubsub.googleapis.com
        ;;
      "pubsub topics describe")
        echo "ERROR: (gcloud.pubsub.topics.describe) NOT_FOUND: Resource not found" >&2
        exit 1
        ;;
      "iam service-accounts describe")
        echo "ERROR: (gcloud.iam.service-accounts.describe) NOT_FOUND: Unknown service account" >&2
        exit 1
        ;;
      "billing accounts get-iam-policy")
        printf '%s\n' "user:owner@example.com"
        ;;
      "billing budgets describe")
        printf 'Monthly Guardrail%sprojects/demo-infra/topics/wrong-topic\n' "$tab"
        ;;
      "functions describe stop-billing")
        printf 'FAILED%swrong@demo-infra.iam.gserviceaccount.com%sprojects/demo-infra/topics/other\n' "$tab" "$tab"
        ;;
    esac
    ;;

  warn_iam)
    case "$cmd" in
      "services list "*)
        printf '%s\n' \
          cloudbilling.googleapis.com \
          cloudbuild.googleapis.com \
          cloudfunctions.googleapis.com \
          eventarc.googleapis.com \
          run.googleapis.com \
          pubsub.googleapis.com \
          artifactregistry.googleapis.com
        ;;
      "pubsub topics describe")
        echo "projects/demo-infra/topics/billing-alerts"
        ;;
      "iam service-accounts describe")
        echo "billing-killer@demo-infra.iam.gserviceaccount.com"
        ;;
      "billing accounts get-iam-policy")
        echo "ERROR: (gcloud.billing.accounts.get-iam-policy) PERMISSION_DENIED: caller lacks billing.accounts.getIamPolicy" >&2
        exit 1
        ;;
      "billing budgets describe")
        printf 'Monthly Guardrail%sprojects/demo-infra/topics/billing-alerts\n' "$tab"
        ;;
      "functions describe stop-billing")
        printf 'ACTIVE%sbilling-killer@demo-infra.iam.gserviceaccount.com%sprojects/demo-infra/topics/billing-alerts\n' "$tab" "$tab"
        ;;
    esac
    ;;
esac
MOCK
  chmod +x "$case_dir/bin/gcloud"
}

run_doctor() {
  local name="$1"
  local scenario="$2"
  local mode="${3:-600}"
  local case_dir="$TMP_ROOT/$name"
  setup_mock_env "$case_dir" "$mode"

  local out_file="$case_dir/stdout.txt"
  local err_file="$case_dir/stderr.txt"
  local log_file="$case_dir/gcloud.log"
  : > "$log_file"

  local rc=0
  PATH="$case_dir/bin:$PATH" \
    GSKY_CONFIG_DIR="$case_dir/config" \
    MOCK_SCENARIO="$scenario" \
    MOCK_LOG="$log_file" \
    "$GSKY" doctor >"$out_file" 2>"$err_file" || rc=$?

  LAST_RC="$rc"
  LAST_OUT="$(cat "$out_file")"
  LAST_ERR="$(cat "$err_file")"
  LAST_LOG="$(cat "$log_file")"
}

# Case 1: Healthy full setup -> exits 0, zero warns/fails, strictly read-only
run_doctor "healthy" "healthy" "600"
assert_eq "$LAST_RC" "0" "healthy: exit code 0"
assert_eq "$LAST_ERR" "" "healthy: empty stderr"
assert_contains "$LAST_OUT" "[OK]   Config permissions:" "healthy: mode 600 check OK"
assert_contains "$LAST_OUT" "[OK]   Local config: all required variables set" "healthy: config vars OK"
assert_contains "$LAST_OUT" "[OK]   Infra APIs (demo-infra): all 7 required kill-switch APIs enabled" "healthy: all 7 APIs OK"
assert_contains "$LAST_OUT" "[OK]   Pub/Sub topic: projects/demo-infra/topics/billing-alerts" "healthy: topic OK"
assert_contains "$LAST_OUT" "[OK]   Service account: billing-killer@demo-infra.iam.gserviceaccount.com" "healthy: SA OK"
assert_contains "$LAST_OUT" "[OK]   Billing account IAM: billing-killer@demo-infra.iam.gserviceaccount.com has roles/billing.admin" "healthy: billing IAM OK"
assert_contains "$LAST_OUT" "[OK]   Monthly budget (Monthly Guardrail): linked to projects/demo-infra/topics/billing-alerts" "healthy: budget link OK"
assert_contains "$LAST_OUT" "[OK]   Kill-switch function (stop-billing in asia-south1): ACTIVE" "healthy: function ACTIVE OK"
assert_contains "$LAST_OUT" "Summary: 8 ok, 0 warn, 0 fail" "healthy: summary 8 ok, 0 warn, 0 fail"
assert_not_contains "$LAST_LOG" " create" "healthy: read-only (no create calls)"
assert_not_contains "$LAST_LOG" " deploy" "healthy: read-only (no deploy calls)"
assert_not_contains "$LAST_LOG" " enable" "healthy: read-only (no enable calls)"
assert_not_contains "$LAST_LOG" " add-iam-policy-binding" "healthy: read-only (no IAM mutations)"

# Case 2: Broken setup -> exits 1 and reports every failing check without aborting early
run_doctor "broken" "broken" "600"
assert_eq "$LAST_RC" "1" "broken: exit code 1"
assert_contains "$LAST_OUT" "[FAIL] Infra APIs (demo-infra): missing" "broken: reports missing APIs"
assert_contains "$LAST_OUT" "cloudfunctions.googleapis.com" "broken: lists specific missing API"
assert_contains "$LAST_OUT" "[FAIL] Pub/Sub topic (projects/demo-infra/topics/billing-alerts):" "broken: reports missing topic"
assert_contains "$LAST_OUT" "[FAIL] Service account (billing-killer@demo-infra.iam.gserviceaccount.com):" "broken: reports missing SA"
assert_contains "$LAST_OUT" "[FAIL] Billing account IAM: billing-killer@demo-infra.iam.gserviceaccount.com lacks roles/billing.admin" "broken: reports missing roles/billing.admin"
assert_contains "$LAST_OUT" "[FAIL] Monthly budget (Monthly Guardrail): linked to 'projects/demo-infra/topics/wrong-topic'" "broken: reports mismatched budget topic"
assert_contains "$LAST_OUT" "[FAIL] Kill-switch function (stop-billing in asia-south1): state=FAILED" "broken: reports non-ACTIVE function and mismatches"
assert_contains "$LAST_OUT" "Summary: 2 ok, 0 warn, 6 fail" "broken: summary counts all 6 failures"

# Case 3: Loose config permissions (644) + unreadable billing IAM -> WARN only, exit 0
run_doctor "warn_iam" "warn_iam" "644"
assert_eq "$LAST_RC" "0" "warn_iam: exits 0 when only warnings occur"
assert_contains "$LAST_OUT" "[WARN] Config permissions:" "warn_iam: warns on non-600 config.env"
assert_contains "$LAST_OUT" "[WARN] Billing account IAM (000000-111111-222222): unable to inspect" "warn_iam: warns when billing IAM unreadable"
assert_contains "$LAST_OUT" "Summary: 6 ok, 2 warn, 0 fail" "warn_iam: summary shows 6 ok, 2 warn, 0 fail"

# Case 4: Missing config.env -> exits 1 cleanly with gsky init hint
missing_rc=0
missing_out="$(GSKY_CONFIG_DIR="$TMP_ROOT/nonexistent" "$GSKY" doctor 2>&1)" || missing_rc=$?
assert_eq "$missing_rc" "1" "missing_config: exits 1"
assert_contains "$missing_out" "[FAIL] Local config:" "missing_config: reports missing config"
assert_contains "$missing_out" "gsky init" "missing_config: suggests gsky init"

# Case 5: gsky completion (zsh, bash, unsupported shell)
zsh_comp="$TMP_ROOT/_gsky"
zsh_rc=0
"$GSKY" completion zsh >"$zsh_comp" || zsh_rc=$?
assert_eq "$zsh_rc" "0" "completion_zsh: exits 0"
zsh_src="$(cat "$zsh_comp")"
assert_contains "$zsh_src" "#compdef gsky" "completion_zsh: emits #compdef header"
assert_contains "$zsh_src" "exit-node:" "completion_zsh: includes exit-node command"
assert_contains "$zsh_src" "mumbai:" "completion_zsh: includes mumbai profile"
assert_contains "$zsh_src" "--tailscale-hostname=:" "completion_zsh: includes --tailscale-hostname flag"
if command -v zsh >/dev/null 2>&1; then
  zsh_syntax_rc=0
  zsh -n "$zsh_comp" || zsh_syntax_rc=$?
  assert_eq "$zsh_syntax_rc" "0" "completion_zsh: passes zsh -n syntax check"
fi

bash_comp="$TMP_ROOT/gsky.bash"
bash_rc=0
"$GSKY" completion bash >"$bash_comp" || bash_rc=$?
assert_eq "$bash_rc" "0" "completion_bash: exits 0"
bash_src="$(cat "$bash_comp")"
assert_contains "$bash_src" "complete -F _gsky_completions gsky" "completion_bash: registers bash completion"
assert_contains "$bash_src" "--tailscale-hostname=" "completion_bash: includes --tailscale-hostname flag"
bash_syntax_rc=0
bash -n "$bash_comp" || bash_syntax_rc=$?
assert_eq "$bash_syntax_rc" "0" "completion_bash: passes bash -n syntax check"

bad_shell_rc=0
bad_shell_err="$("$GSKY" completion fish 2>&1 >/dev/null)" || bad_shell_rc=$?
assert_eq "$bad_shell_rc" "1" "completion_bad_shell: exits 1 on unsupported shell"
assert_contains "$bad_shell_err" "Unsupported shell for completion" "completion_bad_shell: prints clear error"

echo "Passed: $PASS, Failed: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  exit 1
fi
