#!/usr/bin/env python3
"""Negative controls for the Aeneas-first endpoint gate."""

import copy
import json
from pathlib import Path
import tempfile
import unittest

import aeneas_endpoint_gate as gate


HERE = Path(__file__).resolve().parent
BASE = json.loads((HERE / "aeneas-endpoint-plan.json").read_text())


class AeneasEndpointGateTests(unittest.TestCase):
    def run_document(self, document):
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
            json.dump(document, handle)
            path = Path(handle.name)
        try:
            return gate.main(path)
        finally:
            path.unlink()

    def rejected(self, mutate):
        document = copy.deepcopy(BASE)
        mutate(document)
        with self.assertRaises(ValueError):
            self.run_document(document)

    def test_baseline_is_valid_and_fail_closed(self):
        self.assertEqual(self.run_document(copy.deepcopy(BASE)), 0)
        self.assertTrue(all(not flow["endpoint_credit"] for flow in BASE["flows"]))

    def test_aeneas_only_endpoint_credit_is_rejected(self):
        self.rejected(lambda document: document["flows"][0].__setitem__("endpoint_credit", True))

    def test_offset_only_policy_is_rejected(self):
        self.rejected(lambda document: document["credit_policy"].__setitem__("offset_only_credit", True))

    def test_stale_aeneas_source_hash_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["theorem_sets"][0]
                      .__setitem__("sha256", "0" * 64))

    def test_missing_aeneas_declaration_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["theorem_sets"][0]
                      ["declarations"].__setitem__(0, "PoolAeneas.Proofs.not_a_theorem"))

    def test_namespace_substitution_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["theorem_sets"][0]
                      ["declarations"].__setitem__(0, "Fake.Proofs.supply_apply_spec"))

    def test_vertical_summary_hash_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][1]["aeneas"]["theorem_sets"][2]
                      .__setitem__("sha256", "0" * 64))

    def test_vertical_summary_declaration_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][1]["aeneas"]["theorem_sets"][2]
                      ["declarations"].__setitem__(0, "PoolAeneas.Proofs.borrow_accounting_spec"))

    def test_supply_vertical_hash_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["theorem_sets"][2]
                      .__setitem__("sha256", "0" * 64))

    def test_supply_vertical_declaration_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["theorem_sets"][2]
                      ["declarations"].__setitem__(0, "PoolAeneas.Proofs.supply_apply_spec"))

    def test_supply_negative_control_reclassification_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]
                      .__setitem__("negative_controls", []))

    def test_strategy_vertical_hash_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][7]["aeneas"]["theorem_sets"][1]
                      .__setitem__("sha256", "0" * 64))

    def test_strategy_negative_control_reclassification_is_rejected(self):
        self.rejected(lambda document: document["flows"][7]["aeneas"]
                      .__setitem__("negative_controls", []))

    def test_liquidation_vertical_hash_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][4]["aeneas"]["theorem_sets"][4]
                      .__setitem__("sha256", "0" * 64))

    def test_liquidation_vertical_declaration_drift_is_rejected(self):
        self.rejected(lambda document: document["flows"][4]["aeneas"]["theorem_sets"][4]
                      ["declarations"].__setitem__(0,
                          "ControllerAeneas.Proofs.estimate_liquidation_amount_contract"))

    def test_wrong_artifact_hash_is_rejected(self):
        self.rejected(lambda document: document["artifacts"].__setitem__("controller", "0" * 64))

    def test_production_claim_without_metered_evidence_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["production_correspondence"]
                      .__setitem__("status", "established"))

    def test_unknown_soroban_obligation_evidence_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["soroban_obligation_evidence"]
                      .__setitem__("invented_obligation", {
                          "path": "verification/soroban/ASSURANCE-PLAN.md",
                          "sha256": "0" * 64,
                      }))

    def test_discharged_opaque_assumption_without_evidence_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["opaque_assumptions"][0]
                      .__setitem__("status", "discharged"))

    def test_missing_prioritized_flow_is_rejected(self):
        self.rejected(lambda document: document["flows"].pop())

    def test_changed_child_export_binding_is_rejected(self):
        self.rejected(lambda document: document["flows"][8]["artifact_exports"].pop())

    def test_removed_required_obligation_is_rejected(self):
        self.rejected(lambda document: document["flows"][4]["additional_soroban_obligations"].pop())

    def test_removed_opaque_assumption_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["aeneas"]["opaque_assumptions"].pop())

    def test_changed_final_target_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["final_linked_theorem"]
                      .__setitem__("target_declaration", "Fake.Target.theorem"))

    def test_arbitrary_final_theorem_evidence_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]["final_linked_theorem"]
                      .__setitem__("evidence", {}))

    def test_fake_replay_claim_is_rejected(self):
        self.rejected(lambda document: document["flows"][0]
                      .__setitem__("enforcing_replay", {"result": "passed"}))


if __name__ == "__main__":
    unittest.main()
