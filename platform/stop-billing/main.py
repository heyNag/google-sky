import base64
import json
import os
import functions_framework
from googleapiclient import discovery

BILLING_ACCOUNT = os.environ.get("BILLING_ACCOUNT", "")
INFRA_PROJECT = os.environ.get("INFRA_PROJECT", "")
INFRA_MULTIPLIER = float(os.environ.get("INFRA_CUTOFF_MULTIPLIER", "1.2"))


@functions_framework.cloud_event
def stop_billing(cloud_event):
    if not BILLING_ACCOUNT:
        raise RuntimeError("BILLING_ACCOUNT environment variable is not set.")

    raw_data = cloud_event.data["message"]["data"]
    payload = json.loads(base64.b64decode(raw_data).decode("utf-8"))

    cost_amount = float(payload.get("costAmount", 0))
    budget_amount = float(payload.get("budgetAmount", 0))
    budget_name = payload.get("budgetDisplayName", "unknown")

    print(f"Budget '{budget_name}': cost={cost_amount}, budget={budget_amount}")

    if budget_amount <= 0 or cost_amount < budget_amount:
        print("Below 100% threshold; no action taken.")
        return

    include_infra = cost_amount >= (budget_amount * INFRA_MULTIPLIER)
    billing = discovery.build("cloudbilling", "v1", cache_discovery=False)

    # Dynamically discover every project currently linked to the billing account
    linked_projects = []
    request = billing.billingAccounts().projects().list(name=BILLING_ACCOUNT)
    while request is not None:
        response = request.execute()
        for item in response.get("projectBillingInfo", []):
            pid = item.get("projectId")
            if pid and item.get("billingEnabled", False):
                linked_projects.append(pid)
        request = billing.billingAccounts().projects().list_next(request, response)

    targets = [p for p in linked_projects if include_infra or p != INFRA_PROJECT]
    targets.sort(key=lambda p: (p == INFRA_PROJECT, p))

    tier = (
        f"Tier 2 (>={INFRA_MULTIPLIER:.0%}, including {INFRA_PROJECT})"
        if include_infra
        else f"Tier 1 (>=100%, keeping {INFRA_PROJECT} online)"
    )
    print(f"{tier} — unlinking billing from {len(targets)} project(s): {targets}")

    for project_id in targets:
        project_name = f"projects/{project_id}"
        try:
            billing.projects().updateBillingInfo(
                name=project_name,
                body={"billingAccountName": ""},
            ).execute()
            print(f"{project_id}: billing unlinked successfully.")
        except Exception as exc:
            print(f"{project_id}: error unlinking billing: {exc}")
