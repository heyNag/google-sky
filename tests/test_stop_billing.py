import base64
import importlib.util
import io
import json
import os
import pathlib
import sys
import types
import unittest
from contextlib import redirect_stderr, redirect_stdout
from unittest import mock


def _load_stop_billing_module():
    # Stub Cloud Functions & Google API client modules so tests run 100% offline
    # using Python stdlib without pip installs.
    ff_stub = types.ModuleType("functions_framework")
    ff_stub.cloud_event = lambda fn: fn

    discovery_stub = types.ModuleType("googleapiclient.discovery")
    discovery_stub.build = lambda *args, **kwargs: None

    gapi_stub = types.ModuleType("googleapiclient")
    gapi_stub.discovery = discovery_stub

    sys.modules["functions_framework"] = ff_stub
    sys.modules["googleapiclient"] = gapi_stub
    sys.modules["googleapiclient.discovery"] = discovery_stub

    main_path = (
        pathlib.Path(__file__).resolve().parent.parent
        / "platform"
        / "stop-billing"
        / "main.py"
    )
    spec = importlib.util.spec_from_file_location("stop_billing_main", main_path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


stop_billing_mod = _load_stop_billing_module()


def _make_cloud_event(payload):
    encoded = base64.b64encode(json.dumps(payload).encode("utf-8")).decode("utf-8")
    return types.SimpleNamespace(data={"message": {"data": encoded}})


class _FakeListRequest:
    def __init__(self, response):
        self._response = response

    def execute(self):
        return self._response


class _FakeUpdateRequest:
    def __init__(self, project_name, body, unlinked, fail_projects):
        self._project_name = project_name
        self._body = body
        self._unlinked = unlinked
        self._fail_projects = fail_projects

    def execute(self):
        project_id = self._project_name.removeprefix("projects/")
        if project_id in self._fail_projects:
            raise RuntimeError(f"API 503 for {project_id}")
        self._unlinked.append((project_id, self._body))
        return {"projectId": project_id, "billingEnabled": False}


class _FakeBillingAccountsProjects:
    def __init__(self, pages):
        self._pages = list(pages)
        self._idx = 0
        self.requested_account = None

    def list(self, name):
        self.requested_account = name
        self._idx = 0
        return _FakeListRequest(self._pages[0]) if self._pages else None

    def list_next(self, previous_request, previous_response):
        self._idx += 1
        if self._idx < len(self._pages):
            return _FakeListRequest(self._pages[self._idx])
        return None


class _FakeBillingClient:
    def __init__(self, pages, fail_projects=None):
        self._ba_projects = _FakeBillingAccountsProjects(pages)
        self.unlinked = []
        self._fail_projects = set(fail_projects or [])

    def billingAccounts(self):
        return types.SimpleNamespace(projects=lambda: self._ba_projects)

    def projects(self):
        def updateBillingInfo(name, body):
            return _FakeUpdateRequest(name, body, self.unlinked, self._fail_projects)

        return types.SimpleNamespace(updateBillingInfo=updateBillingInfo)


class StopBillingTests(unittest.TestCase):
    BASE_ENV = {
        "BILLING_ACCOUNT": "billingAccounts/000000-111111-222222",
        "INFRA_PROJECT": "demo-infra",
        "INFRA_CUTOFF_MULTIPLIER": "1.2",
    }

    def test_missing_billing_account_raises(self):
        event = _make_cloud_event({"costAmount": 1000, "budgetAmount": 900})
        with mock.patch.dict(os.environ, {"BILLING_ACCOUNT": ""}, clear=False):
            with self.assertRaisesRegex(RuntimeError, "BILLING_ACCOUNT"):
                stop_billing_mod.stop_billing(event)

    def test_below_100_percent_takes_no_action(self):
        event = _make_cloud_event(
            {"costAmount": 899.99, "budgetAmount": 900, "budgetDisplayName": "Monthly"}
        )
        with mock.patch.dict(os.environ, self.BASE_ENV, clear=False):
            with mock.patch.object(
                stop_billing_mod.discovery, "build"
            ) as mock_build:
                buf = io.StringIO()
                with redirect_stdout(buf):
                    stop_billing_mod.stop_billing(event)
                mock_build.assert_not_called()
                self.assertIn("Below 100% threshold", buf.getvalue())

    def test_tier1_unlinks_paginated_workloads_and_keeps_infra(self):
        pages = [
            {
                "projectBillingInfo": [
                    {"projectId": "demo-infra", "billingEnabled": True},
                    {"projectId": "demo-ai", "billingEnabled": True},
                    {"projectId": "demo-disabled", "billingEnabled": False},
                ]
            },
            {
                "projectBillingInfo": [
                    {"projectId": "demo-apps", "billingEnabled": True},
                    {"projectId": "demo-lab", "billingEnabled": True},
                ]
            },
        ]
        fake_client = _FakeBillingClient(pages)
        event = _make_cloud_event(
            {"costAmount": 950, "budgetAmount": 900, "budgetDisplayName": "Monthly"}
        )
        with mock.patch.dict(os.environ, self.BASE_ENV, clear=False):
            with mock.patch.object(
                stop_billing_mod.discovery, "build", return_value=fake_client
            ):
                buf = io.StringIO()
                with redirect_stdout(buf):
                    stop_billing_mod.stop_billing(event)

        self.assertEqual(
            [pid for pid, _ in fake_client.unlinked],
            ["demo-ai", "demo-apps", "demo-lab"],
        )
        for _, body in fake_client.unlinked:
            self.assertEqual(body, {"billingAccountName": ""})

    def test_tier2_unlinks_infra_last(self):
        pages = [
            {
                "projectBillingInfo": [
                    {"projectId": "demo-infra", "billingEnabled": True},
                    {"projectId": "demo-lab", "billingEnabled": True},
                    {"projectId": "demo-ai", "billingEnabled": True},
                ]
            }
        ]
        fake_client = _FakeBillingClient(pages)
        event = _make_cloud_event(
            {"costAmount": 1080, "budgetAmount": 900, "budgetDisplayName": "Monthly"}
        )
        with mock.patch.dict(os.environ, self.BASE_ENV, clear=False):
            with mock.patch.object(
                stop_billing_mod.discovery, "build", return_value=fake_client
            ):
                buf = io.StringIO()
                with redirect_stdout(buf):
                    stop_billing_mod.stop_billing(event)

        self.assertEqual(
            [pid for pid, _ in fake_client.unlinked],
            ["demo-ai", "demo-lab", "demo-infra"],
        )

    def test_partial_failure_continues_loop_and_raises_runtime_error(self):
        pages = [
            {
                "projectBillingInfo": [
                    {"projectId": "demo-ai", "billingEnabled": True},
                    {"projectId": "demo-apps", "billingEnabled": True},
                    {"projectId": "demo-lab", "billingEnabled": True},
                    {"projectId": "demo-infra", "billingEnabled": True},
                ]
            }
        ]
        fake_client = _FakeBillingClient(pages, fail_projects={"demo-apps"})
        event = _make_cloud_event(
            {"costAmount": 900, "budgetAmount": 900, "budgetDisplayName": "Monthly"}
        )
        with mock.patch.dict(os.environ, self.BASE_ENV, clear=False):
            with mock.patch.object(
                stop_billing_mod.discovery, "build", return_value=fake_client
            ):
                out_buf = io.StringIO()
                err_buf = io.StringIO()
                with redirect_stdout(out_buf), redirect_stderr(err_buf):
                    with self.assertRaisesRegex(
                        RuntimeError,
                        r"Failed to unlink billing for 1 project\(s\): demo-apps",
                    ):
                        stop_billing_mod.stop_billing(event)

        # Other workload projects still got unlinked despite demo-apps failing.
        self.assertEqual(
            [pid for pid, _ in fake_client.unlinked],
            ["demo-ai", "demo-lab"],
        )
        self.assertIn("demo-apps: error unlinking billing: API 503", err_buf.getvalue())


if __name__ == "__main__":
    unittest.main()
