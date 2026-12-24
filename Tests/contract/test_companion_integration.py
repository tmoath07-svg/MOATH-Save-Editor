"""Static contract checks for the Companion Server integration.

These tests guard route/client/UI invariants. They do not claim an iOS build
or a mounted upstream Save Garage engine; server and live-client tests cover
runtime behavior separately.
"""

from pathlib import Path
import plistlib
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]

EXPECTED_ROUTES = {
    "/health",
    "/api/v1/engine/status",
    "/api/v1/save-garage/inspect",
    "/api/v1/save-garage/money/patch",
    "/api/v1/save-garage/savedit/apply",
    "/api/v1/save-garage/checklist/read",
    "/api/v1/save-garage/checklist/apply",
    "/api/v1/save-garage/garage/read",
    "/api/v1/save-garage/garage/apply",
    "/api/v1/save-garage/share/vehicle/read",
    "/api/v1/save-garage/share/outfit/read",
    "/api/v1/saves/inspect",
    "/api/v1/saves/edit",
    "/api/v1/jobs/edit",
    "/api/v1/jobs/{job_id}",
    "/api/v1/saves/{backup_id}/download",
    "/api/v1/backups",
}


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


class CompanionIntegrationContractTests(unittest.TestCase):
    def test_client_and_server_are_integrated(self) -> None:
        self.assertTrue((ROOT / "App/Integration/SaveServerClient.swift").is_file())
        self.assertTrue((ROOT / "Server/app/main.py").is_file())
        self.assertTrue((ROOT / "API/contract.md").is_file())
        self.assertIn("- path: App", read("project.yml"))

    def test_server_is_disabled_by_default(self) -> None:
        content = read("App/ContentView.swift")
        self.assertIn(
            '@AppStorage("companionServer.enabled") private var companionServerEnabled = false',
            content,
        )
        self.assertIn(
            '@AppStorage("companionServer.baseURL") private var companionServerBaseURL = ""',
            content,
        )

    def test_no_fixed_localhost_default(self) -> None:
        combined = read("App/ContentView.swift") + read(
            "App/Integration/SaveServerClient.swift"
        )
        self.assertNotIn('baseURLString: "http://localhost', combined)
        self.assertNotIn('companionServerBaseURL = "http://localhost', combined)

    def test_all_real_routes_exist_in_server_client_and_contract(self) -> None:
        server = read("Server/app/main.py")
        client = read("App/Integration/SaveServerClient.swift")
        contract = read("API/contract.md")
        server_routes = set(re.findall(r'@app\.(?:get|post)\(\s*"([^"]+)"', server))
        self.assertEqual(server_routes, EXPECTED_ROUTES)
        for route in EXPECTED_ROUTES:
            self.assertIn(route, contract)
            if "{" not in route:
                self.assertIn(f'"{route}"', client)
        self.assertIn('"/api/v1/jobs/\\(safeID)"', client)

    def test_uploads_require_explicit_consent(self) -> None:
        client = read("App/Integration/SaveServerClient.swift")
        content = read("App/ContentView.swift")
        self.assertIn("case consentRequired", client)
        self.assertGreaterEqual(client.count("try requireUploadConsent(userApprovedUpload)"), 9)
        self.assertIn("confirmationDialog", content)
        self.assertIn("userApprovedUpload: true", content)
        self.assertNotIn("userApprovedUpload: false", content)

    def test_api_key_uses_keychain_not_appstorage(self) -> None:
        content = read("App/ContentView.swift")
        client = read("App/Integration/SaveServerClient.swift")
        self.assertIn("CompanionKeychain", content)
        self.assertIn("kSecClassGenericPassword", content)
        self.assertNotIn('@AppStorage("companionServer.apiKey")', content)
        self.assertIn('"X-API-Key"', client)

    def test_client_refuses_requests_when_disabled(self) -> None:
        client = read("App/Integration/SaveServerClient.swift")
        self.assertIn("guard configuration.isEnabled else", client)
        self.assertIn("throw SaveServerError.disabled", client)

    def test_modified_copy_is_separate_and_checksum_checked(self) -> None:
        client = read("App/Integration/SaveServerClient.swift")
        self.assertIn('"CompanionServer"', client)
        self.assertIn("fileExists(atPath: candidate.path)", client)
        self.assertIn("try verifySHA256(data, expected: expectedSHA256)", client)
        self.assertIn('"x-save-sha256"', client)
        self.assertIn("checksumMismatch", client)

    def test_local_network_ats_is_narrow(self) -> None:
        with (ROOT / "Support/Info.plist").open("rb") as handle:
            plist = plistlib.load(handle)
        self.assertIn("NSLocalNetworkUsageDescription", plist)
        ats = plist["NSAppTransportSecurity"]
        self.assertIs(ats["NSAllowsLocalNetworking"], True)
        self.assertNotIn("NSAllowsArbitraryLoads", ats)
        self.assertIn("INFOPLIST_FILE: Support/Info.plist", read("project.yml"))

    def test_unit_test_target_and_ci_are_wired(self) -> None:
        project = read("project.yml")
        self.assertIn("MOATHSaveEditorTests:", project)
        self.assertIn("type: bundle.unit-test", project)
        self.assertIn("- path: Tests/Unit", project)
        ios_workflow = read(".github/workflows/ios-unsigned.yml")
        self.assertIn("Tests/contract", ios_workflow)
        self.assertIn("xcodebuild", ios_workflow)
        server_workflow = read(".github/workflows/server-ci.yml")
        self.assertIn("integration/companion-server", server_workflow)
        self.assertIn("python -m unittest discover -s Tests -v", server_workflow)
        self.assertIn("repository: NotHGM/save-garage", server_workflow)
        self.assertIn("ref: v1.68.0", server_workflow)
        self.assertTrue((ROOT / "scripts/mount-save-garage.sh").is_file())
        self.assertTrue((ROOT / "THIRD_PARTY_NOTICES.md").is_file())
        self.assertIn("SaveGarage/", read(".gitignore"))
        self.assertTrue((ROOT / "Tests/fixtures/synthetic_save_v3.jsav.b64").is_file())

    def test_local_editor_export_remains_present(self) -> None:
        content = read("App/ContentView.swift")
        self.assertIn("تصدير حزمة ZIP محليًا", content)
        self.assertIn("writeExportPackage", content)
        self.assertIn("Documents/Exports", content)

    def test_no_embedded_secret_markers_in_integration(self) -> None:
        combined = read("App/Integration/SaveServerClient.swift") + read(
            "docs/COMPANION_SERVER_INTEGRATION.md"
        )
        for marker in ("BEGIN PRIVATE KEY", "ghp_", "github_pat_", "AKIA"):
            self.assertNotIn(marker, combined)
        self.assertIn("Server/.env", read(".gitignore"))


if __name__ == "__main__":
    unittest.main()
