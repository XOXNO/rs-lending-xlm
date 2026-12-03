#!/usr/bin/env python3
"""Fail-closed gate for the Aeneas-first endpoint refinement plan.

The plan describes useful source-level arithmetic while every endpoint and
production credit remains unconditionally false. Completed branch inventories,
linked theorem types, Host obligations and same-hash replays must be registered
through the separate enforcing endpoint gate or a reviewed schema upgrade.
"""

import argparse
import hashlib
import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[3]
DEFAULT_MANIFEST = Path(__file__).with_name("aeneas-endpoint-plan.json")
SOROBAN_LEAN = "681b149eb63acc88f7688628dc5cf112d15c0900"
AENEAS = "0d21a9ec7bbbb110110cacc14464a47fd71c8705"
CHARON = "454586e"
ARTIFACTS = {
    "controller": "53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b",
    "pool": "808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928",
    "position_nft": "74ff76ca61f8e62de42fc3fdf5fd68fe969b6974fa362081ae1f4ffef5e2cffb",
    "price_aggregator": "a250d43bfca2867965910abdb39308a7b16173699edb12e6c9116eddd7c33542",
}
BRANCH_FILES = {
    "controller": ROOT / "verification/soroban/controller-endpoints/branches.json",
    "pool": ROOT / "verification/soroban/pool-endpoints/branches.json",
    "position_nft": ROOT / "verification/soroban/position-nft/branches.json",
    "price_aggregator": ROOT / "verification/soroban/price-aggregator/branches.json",
}
FLOW_ORDER = [
    "supply", "borrow", "repay", "withdraw", "liquidate", "flash_loan",
    "flash_position", "multiply", "swap_debt", "swap_collateral",
    "repay_debt_with_collateral", "migrate_from_blend",
]
EXPECTED_COMMON_OBLIGATIONS = [
    "public_dispatch_and_decode", "authorization_tree", "host_effects",
    "first_error_and_success", "outer_commit_and_rollback",
    "source_to_wasm_refinement", "same_hash_replay",
]
EXPECTED_BINDINGS = {
    "supply": {("controller", "supply"), ("pool", "supply"), ("position_nft", "mint")},
    "borrow": {("controller", "borrow"), ("pool", "borrow"), ("price_aggregator", "prices")},
    "repay": {("controller", "repay"), ("pool", "repay")},
    "withdraw": {("controller", "withdraw"), ("pool", "withdraw"),
                 ("price_aggregator", "prices")},
    "liquidate": {("controller", "liquidate"), ("pool", "repay"),
                  ("pool", "seize_positions"), ("position_nft", "mint"),
                  ("position_nft", "burn"),
                  ("price_aggregator", "prices")},
    "flash_loan": {("controller", "flash_loan"), ("pool", "flash_loan")},
    "flash_position": {("controller", "flash_position"), ("pool", "create_strategy"),
                       ("pool", "supply"), ("position_nft", "mint"),
                       ("price_aggregator", "prices")},
    "multiply": {("controller", "multiply"), ("pool", "create_strategy"),
                 ("pool", "supply"), ("position_nft", "mint"),
                 ("price_aggregator", "prices")},
    "swap_debt": {("controller", "swap_debt"), ("pool", "create_strategy"),
                  ("pool", "repay"), ("price_aggregator", "prices")},
    "swap_collateral": {("controller", "swap_collateral"), ("pool", "withdraw"),
                        ("pool", "supply"), ("price_aggregator", "prices")},
    "repay_debt_with_collateral": {
        ("controller", "repay_debt_with_collateral"), ("pool", "withdraw"),
        ("pool", "repay"), ("pool", "net_settle"), ("price_aggregator", "prices"),
    },
    "migrate_from_blend": {
        ("controller", "migrate_from_blend"), ("pool", "create_strategy"),
        ("pool", "supply"), ("pool", "repay"), ("position_nft", "mint"),
        ("position_nft", "burn"), ("price_aggregator", "prices"),
    },
}
EXPECTED_OPAQUE_ASSUMPTIONS = {
    "supply": ["pool_load_commit_storage", "controller_payment_transfer_and_aggregation",
               "account_creation_and_nft_mint"],
    "borrow": ["pool_load_commit_and_transfer_out", "controller_risk_and_oracle_calls",
               "controller_position_and_usage_persistence"],
    "repay": ["measured_sac_transfer", "batch_refund_transfer", "debt_usage_and_event_persistence"],
    "withdraw": ["pool_token_transfer_out", "controller_risk_and_oracle_calls",
                 "position_close_and_account_persistence"],
    "liquidate": ["plan_builder_totality_and_health_gate", "pool_repay_and_seizure_calls",
                  "credit_transfer_and_storage_effects", "oracle_prices_and_risk_context"],
    "flash_loan": ["principal_transfer_and_callback", "allowance_and_recovery_transfer",
                   "fee_revenue_persistence"],
    "flash_position": ["controller_callback_and_measurement", "pool_strategy_transfer_out",
                       "collateral_supply_and_debt_persistence"],
    "multiply": ["router_swap_execution", "measured_output_and_minimum",
                 "controller_debt_and_collateral_persistence"],
    "swap_debt": ["router_swap_and_measured_receipt", "pool_strategy_and_repay_effects",
                  "controller_position_and_risk_persistence"],
    "swap_collateral": ["router_swap_and_measured_receipt", "pool_withdraw_and_supply_effects",
                        "controller_position_and_risk_persistence"],
    "repay_debt_with_collateral": ["router_swap_and_measured_receipt",
                                   "pool_withdraw_repay_and_net_settlement_effects",
                                   "controller_position_and_risk_persistence"],
    "migrate_from_blend": ["blend_pool_interface_and_prices", "blend_withdraw_and_position_import",
                           "controller_account_mint_and_persistence"],
}
EXPECTED_ADDITIONAL_OBLIGATIONS = {
    "supply": ["third_party_existing_account", "new_account_owner_and_mint", "rounding_and_entry_ceiling"],
    "borrow": ["owner_or_delegate", "recipient_guards", "post_borrow_solvency", "debt_cash_conservation"],
    "repay": ["third_party_repay", "overpayment_refund", "full_close", "cash_debt_conservation"],
    "withdraw": ["full_close_and_partial", "owner_or_delegate", "late_solvency_rollback", "cash_share_conservation"],
    "liquidate": ["transfer_and_credit_modes", "existing_same_spoke_credit", "wrong_spoke_rejection",
                  "seizure_not_more_than_held", "bad_debt_and_account_burn"],
    "flash_loan": ["callback_auth_tree", "balance_and_allowance_checks", "fee_rounding_and_overflow",
                   "principal_fee_conservation"],
    "flash_position": ["callback_auth_tree", "collateral_minimum", "post_callback_solvency",
                       "fee_debt_collateral_conservation"],
    "multiply": ["router_auth_tree", "borrow_swap_supply_sequence", "minimum_output", "solvency_and_rollback"],
    "swap_debt": ["full_and_partial_repayment", "signed_settlement", "minimum_output", "post_swap_solvency"],
    "swap_collateral": ["withdraw_swap_supply_sequence", "minimum_output", "signed_settlement",
                        "post_swap_solvency"],
    "repay_debt_with_collateral": ["collateral_withdraw_swap_repay", "partial_and_full_close",
                                   "minimum_output", "post_repay_solvency"],
    "migrate_from_blend": ["approved_blend_pool", "exact_external_auth_tree",
                           "imported_supply_and_debt_conservation", "new_account_owner_and_nft_mint"],
}
EXPECTED_THEOREMS = {
    "supply": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/Legs.lean",
         "ee3986ebb7a7757b50cc09ea77828310c969688241643f8baec25cfea55a6ea7"):
            ("PoolAeneas.Proofs.supply_apply_spec",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/Summaries.lean",
         "1f23089c33c943335d4f4670d22bc8b1ec6aeba5238236690ba68e1cc648dec0"):
            ("PoolAeneas.Proofs.supply_summary_holds",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/SupplyVertical.lean",
         "f5eb43a8fbadb0505fd0890e521b0a44d3d7d908237efdd53280593b5fed28be"):
            ("PoolAeneas.Proofs.supply_accounting_vertical_spec",
             "PoolAeneas.Proofs.supply_rejects_negative_amount_first",
             "PoolAeneas.Proofs.supply_rejects_negative_position_first",
             "PoolAeneas.Proofs.supply_propagates_backed_market_failure_after_load",
             "PoolAeneas.Proofs.supply_positive_receipt_cannot_round_to_zero",
             "PoolAeneas.Proofs.supply_rounding_direction_negative_control"),
    },
    "borrow": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/Legs.lean",
         "ee3986ebb7a7757b50cc09ea77828310c969688241643f8baec25cfea55a6ea7"):
            ("PoolAeneas.Proofs.borrow_accounting_spec",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/Summaries.lean",
         "1f23089c33c943335d4f4670d22bc8b1ec6aeba5238236690ba68e1cc648dec0"):
            ("PoolAeneas.Proofs.borrow_summary_holds",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/BorrowVertical.lean",
         "dd2cbd890e422d39d3f8a0f0f5434022f994587ba9df92ed9c93078cb5288121"):
            ("PoolAeneas.Proofs.borrow_accounting_spec_nofit",
             "PoolAeneas.Proofs.borrow_summary_holds_nofit",
             "PoolAeneas.Proofs.borrow_keeps_ceiling_nofit",
             "PoolAeneas.Proofs.borrow_rejects_negative_amount_first",
             "PoolAeneas.Proofs.borrow_rejects_negative_position_first",
             "PoolAeneas.Proofs.borrow_rejects_zero_amount_after_load",
             "PoolAeneas.Proofs.mint_debt_rejects_insufficient_reserves_first",
             "PoolAeneas.Proofs.mint_debt_propagates_liquidation_buffer_failure",
             "PoolAeneas.Proofs.borrow_rounding_direction_negative_control"),
    },
    "repay": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/Legs.lean",
         "ee3986ebb7a7757b50cc09ea77828310c969688241643f8baec25cfea55a6ea7"):
            ("PoolAeneas.Proofs.repay_accounting_spec",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/NoFit.lean",
         "0061fc85307d19632267125ae2167a4cd196ec65436d503ac6d213373c66eff5"):
            ("PoolAeneas.Proofs.repay_summary_holds_nofit",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/RepayVertical.lean",
         "f8f1b7e918bf4a80413d509184bea9ee3b10c0d1fbc80c2ee3be3a54508aaa1c"):
            ("PoolAeneas.Proofs.repay_accounting_summary_nofit",),
    },
    "withdraw": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/Legs.lean",
         "ee3986ebb7a7757b50cc09ea77828310c969688241643f8baec25cfea55a6ea7"):
            ("PoolAeneas.Proofs.withdraw_accounting_spec",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/NoFit.lean",
         "0061fc85307d19632267125ae2167a4cd196ec65436d503ac6d213373c66eff5"):
            ("PoolAeneas.Proofs.withdraw_summary_partial_nofit",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/Withdrawal.lean",
         "83265239417887d241420f7537868f7723e5f2cc2cfbbfb27a403dfe5eff8151"):
            ("PoolAeneas.Proofs.resolve_withdrawal_spec",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/WithdrawSourceSummary.lean",
         "adefb0e989681536c99177ebe113026f30452ce09be6a4f380dd535a3e0f6c9d"):
            ("PoolAeneas.Proofs.withdraw_source_spec",
             "PoolAeneas.Proofs.withdraw_source_path_complete",
             "PoolAeneas.Proofs.withdraw_source_zero_dust_closes"),
    },
    "liquidate": {
        ("verification/aeneas/lean/ControllerAeneas/Proofs/Estimate.lean",
         "17f81a0e5bb080470edd2e59f4ee5b9536920f195138b167bb053fd25e68ec6a"):
            ("ControllerAeneas.Proofs.estimate_liquidation_amount_contract",),
        ("verification/aeneas/lean/ControllerAeneas/Proofs/Plan.lean",
         "c83cddb727b963353170a36557b5f7bbf4a6fbc5d8450aacd0daa6da255e6ed4"):
            ("ControllerAeneas.Proofs.build_liquidation_plan_seized_le_held",),
        ("verification/aeneas/lean/ControllerAeneas/Proofs/Apply.lean",
         "cfb170361b2504812c496eec0af77c42fdfc4a9c20bff122ffccb4124fd9dde6"):
            ("ControllerAeneas.Proofs.applied_share_credit_requires_same_spoke",
             "ControllerAeneas.Proofs.apply_liquidation_repayments_eq",
             "ControllerAeneas.Proofs.underdelivery_scales_seizures"),
        ("verification/aeneas/lean/ControllerAeneas/Proofs/HealthAfter.lean",
         "e77f2565d97d7961df6151c58a8ac862ac9ac32a9d404077c4fc95aa77204549"):
            ("ControllerAeneas.Proofs.health_after_hf_preserving",
             "ControllerAeneas.Proofs.health_after_target"),
        ("verification/aeneas/lean/ControllerAeneas/Proofs/LiquidationVertical.lean",
         "2260dd84055d601894bea5abe40b2acf86f878eb7325e4253b1610498126058e"):
            ("ControllerAeneas.Proofs.liquidation_estimate_vertical_spec",
             "ControllerAeneas.Proofs.liquidation_plan_vertical_spec",
             "ControllerAeneas.Proofs.liquidation_measured_repayment_vertical_spec",
             "ControllerAeneas.Proofs.liquidation_credit_success_requires_same_spoke",
             "ControllerAeneas.Proofs.liquidation_credit_rejects_wrong_spoke_after_leg_checks",
             "ControllerAeneas.Proofs.liquidation_credit_fee_vertical_spec",
             "ControllerAeneas.Proofs.liquidation_bad_debt_vertical_eq",
             "ControllerAeneas.Proofs.liquidation_hf_preserving_rate_vertical"),
    },
    "flash_loan": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/Flash.lean",
         "81ae2cc2bcc07e8483bc9e9072682615cb5584806e0fc4502bab951a8b3689c0"):
            ("PoolAeneas.Proofs.terms_spec", "PoolAeneas.Proofs.book_fee_spec"),
        ("verification/aeneas/lean/PoolAeneas/Proofs/FlashTermsOutcome.lean",
         "aa3adf1525a82b203df808331f1c1baa9fb1d9c78803da409375eb7ccb52fef8"):
            ("PoolAeneas.Proofs.flash_terms_exact_or_overflow",
             "PoolAeneas.Proofs.flash_finalize_from_terms_exact"),
        ("verification/aeneas/lean/PoolAeneas/Proofs/FlashVertical.lean",
         "5902c67d9bc3e3d255de4e5ff4b62a787950e27e4b9c5e0f220e17cc3cdd726c"):
            ("PoolAeneas.Proofs.flash_terms_finalize_vertical_spec",
             "PoolAeneas.Proofs.flash_positive_rate_charges_positive_fee",
             "PoolAeneas.Proofs.flash_zero_rate_stays_zero"),
    },
    "flash_position": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyOrigination.lean",
         "1d50dfd196f68b8f9273b4670a540bb59c63f811e2b88ae3fbc4f1efe972f274"):
            ("PoolAeneas.Proofs.strategy_origination_fee_and_shares_exact",
             "PoolAeneas.Proofs.strategy_success_amount_fits"),
    },
    "multiply": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyOrigination.lean",
         "1d50dfd196f68b8f9273b4670a540bb59c63f811e2b88ae3fbc4f1efe972f274"):
            ("PoolAeneas.Proofs.strategy_origination_fee_and_shares_exact",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyVertical.lean",
         "eb5f7fe8fb6320c72ac7870df69777a94591ecafe561b105399299a4240640c7"):
            ("PoolAeneas.Proofs.strategy_origination_vertical_spec",
             "PoolAeneas.Proofs.strategy_rejects_negative_amount_first",
             "PoolAeneas.Proofs.strategy_rejects_negative_position_first",
             "PoolAeneas.Proofs.strategy_propagates_renewal_failure_after_validation",
             "PoolAeneas.Proofs.strategy_propagates_fee_failure_after_renewal",
             "PoolAeneas.Proofs.strategy_compute_fee_free_exact",
             "PoolAeneas.Proofs.strategy_propagates_mint_failure",
             "PoolAeneas.Proofs.strategy_fee_free_rejects_zero_after_sync",
             "PoolAeneas.Proofs.strategy_fee_rounding_negative_control"),
    },
    "swap_debt": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategySwap.lean",
         "59d07d8a36e2e657a900b98c3e5cece894854c395aeada586176130b30fde3f1"):
            ("PoolAeneas.Proofs.swap_debt_accounting_conserves_both_assets",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyVertical.lean",
         "eb5f7fe8fb6320c72ac7870df69777a94591ecafe561b105399299a4240640c7"):
            ("PoolAeneas.Proofs.swap_debt_vertical_spec_nofit",),
    },
    "swap_collateral": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategySwap.lean",
         "59d07d8a36e2e657a900b98c3e5cece894854c395aeada586176130b30fde3f1"):
            ("PoolAeneas.Proofs.swap_collateral_accounting_conserves_both_assets",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyVertical.lean",
         "eb5f7fe8fb6320c72ac7870df69777a94591ecafe561b105399299a4240640c7"):
            ("PoolAeneas.Proofs.swap_collateral_vertical_spec_nofit",),
    },
    "repay_debt_with_collateral": {
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategySwap.lean",
         "59d07d8a36e2e657a900b98c3e5cece894854c395aeada586176130b30fde3f1"):
            ("PoolAeneas.Proofs.collateral_repayment_accounting_conserves_both_assets",),
        ("verification/aeneas/lean/PoolAeneas/Proofs/StrategyVertical.lean",
         "eb5f7fe8fb6320c72ac7870df69777a94591ecafe561b105399299a4240640c7"):
            ("PoolAeneas.Proofs.repay_debt_with_collateral_vertical_spec_nofit",
             "PoolAeneas.Proofs.same_asset_net_settlement_vertical_spec"),
    },
    "migrate_from_blend": {},
}
EXPECTED_NEGATIVE_CONTROLS = {
    "supply": ("PoolAeneas.Proofs.supply_rounding_direction_negative_control",),
    "borrow": ("PoolAeneas.Proofs.borrow_rounding_direction_negative_control",),
    "multiply": ("PoolAeneas.Proofs.strategy_fee_rounding_negative_control",),
}
DIGEST = re.compile(r"[0-9a-f]{64}")
LEAN_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_']*(?:\.[A-Za-z_][A-Za-z0-9_']*)+")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def digest_bytes(data):
    return hashlib.sha256(data).hexdigest()


def reviewed_file(reference, label):
    require(isinstance(reference, dict) and set(reference) == {"path", "sha256"},
            f"{label}: invalid file reference")
    relative = Path(reference["path"])
    require(not relative.is_absolute() and ".." not in relative.parts,
            f"{label}: invalid path")
    require(DIGEST.fullmatch(reference["sha256"]) is not None,
            f"{label}: invalid digest")
    path = ROOT / relative
    require(path.is_file(), f"{label}: missing file")
    require(digest_bytes(path.read_bytes()) == reference["sha256"],
            f"{label}: stale reviewed file")
    return path


def export_names(contract):
    document = json.loads(BRANCH_FILES[contract].read_text())
    return set(document["exports"])


def validate_theorem_set(flow_id, theorem_set):
    path = reviewed_file(
        {"path": theorem_set["path"], "sha256": theorem_set["sha256"]},
        f"{flow_id}.aeneas_theorems",
    )
    declarations = theorem_set["declarations"]
    require(isinstance(declarations, list) and declarations
            and len(declarations) == len(set(declarations)),
            f"{flow_id}: empty or duplicate Aeneas declarations")
    source = path.read_text()
    for declaration in declarations:
        require(LEAN_NAME.fullmatch(declaration) is not None,
                f"{flow_id}: invalid Lean declaration {declaration}")
        short = re.escape(declaration.rsplit(".", 1)[1])
        require(re.search(rf"(?m)^\s*(?:private\s+)?theorem\s+{short}\b", source) is not None,
                f"{flow_id}: stale Aeneas theorem type {declaration}")
    return len(declarations)


def main(manifest_path=DEFAULT_MANIFEST):
    document = json.loads(Path(manifest_path).read_text())
    require(document["schema_version"] == 1 and document["release"] == "v2.1.0"
            and document["protocol"] == 28,
            "stale release plan")
    require(document["soroban_lean_commit"] == SOROBAN_LEAN
            and document["aeneas_commit"] == AENEAS
            and document["charon_commit"] == CHARON,
            "stale verification toolchain pin")
    require(document["artifacts"] == ARTIFACTS, "stale release artifact hashes")

    policy = document["credit_policy"]
    require(policy == {
        "aeneas_only_credit": False,
        "offset_only_credit": False,
        "fixture_only_credit": False,
        "production_credit_requires_metered_correspondence": True,
    }, "unsafe endpoint credit policy")

    common = document["common_soroban_obligations"]
    common_ids = [item["id"] for item in common]
    require(common_ids == EXPECTED_COMMON_OBLIGATIONS
            and all(item["description"].strip() for item in common),
            "reviewed common Soroban obligation map drift")
    require(document["flow_order"] == FLOW_ORDER, "priority flow order drift")

    flows = document["flows"]
    require([flow["id"] for flow in flows] == FLOW_ORDER, "priority flow inventory drift")
    theorem_count = 0
    endpoint_credits = 0
    production_credits = 0
    open_assumptions = 0
    open_obligations = 0
    for flow in flows:
        flow_id = flow["id"]
        bindings = flow["artifact_exports"]
        require(isinstance(bindings, list) and bindings, f"{flow_id}: missing artifact exports")
        seen_bindings = set()
        for binding in bindings:
            require(set(binding) == {"contract", "export"},
                    f"{flow_id}: invalid artifact export binding")
            contract, export = binding["contract"], binding["export"]
            require(contract in ARTIFACTS and export in export_names(contract),
                    f"{flow_id}: unknown pinned export {contract}.{export}")
            require((contract, export) not in seen_bindings,
                    f"{flow_id}: duplicate pinned export {contract}.{export}")
            seen_bindings.add((contract, export))
        require(seen_bindings == EXPECTED_BINDINGS[flow_id],
                f"{flow_id}: reviewed linked-export set drift")

        aeneas = flow["aeneas"]
        require(aeneas["status"] in {
            "reviewed_source_math_only", "missing_source_endpoint_theorem"
        }, f"{flow_id}: unsupported Aeneas status")
        theorem_sets = aeneas["theorem_sets"]
        if aeneas["status"] == "missing_source_endpoint_theorem":
            require(theorem_sets == [], f"{flow_id}: contradictory missing Aeneas status")
        else:
            require(theorem_sets, f"{flow_id}: missing Aeneas theorem inventory")
        actual_theorems = {
            (item["path"], item["sha256"]): tuple(item["declarations"])
            for item in theorem_sets
        }
        require(actual_theorems == EXPECTED_THEOREMS[flow_id],
                f"{flow_id}: reviewed Aeneas theorem map drift")
        for theorem_set in theorem_sets:
            theorem_count += validate_theorem_set(flow_id, theorem_set)
        negative_controls = tuple(aeneas.get("negative_controls", []))
        require(negative_controls == EXPECTED_NEGATIVE_CONTROLS.get(flow_id, ()),
                f"{flow_id}: reviewed Aeneas negative-control classification drift")
        declared_theorems = {
            declaration
            for theorem_set in theorem_sets
            for declaration in theorem_set["declarations"]
        }
        require(all(declaration in declared_theorems for declaration in negative_controls),
                f"{flow_id}: unpinned Aeneas negative control")

        assumptions = aeneas["opaque_assumptions"]
        assumption_ids = [item["id"] for item in assumptions]
        require(assumption_ids == EXPECTED_OPAQUE_ASSUMPTIONS[flow_id],
                f"{flow_id}: reviewed opaque-assumption map drift")
        require(all(item["status"] == "open" and item.get("evidence") is None
                    for item in assumptions),
                f"{flow_id}: planning gate cannot discharge opaque assumptions")
        open_assumptions += len(assumptions)

        additional = flow["additional_soroban_obligations"]
        require(additional == EXPECTED_ADDITIONAL_OBLIGATIONS[flow_id],
                f"{flow_id}: reviewed flow Soroban obligation map drift")
        obligation_evidence = flow["soroban_obligation_evidence"]
        require(obligation_evidence == {},
                f"{flow_id}: planning gate cannot accept Soroban obligation evidence")
        required_obligations = set(common_ids + additional)
        open_obligations += len(required_obligations)
        final = flow["final_linked_theorem"]
        expected_target = f"LendingVerification.EndpointRefinement.{flow_id}_refines"
        require(isinstance(final, dict)
                and set(final) == {"target_declaration", "evidence"}
                and final["target_declaration"] == expected_target
                and final["evidence"] is None,
                f"{flow_id}: planning gate cannot accept a final linked theorem")
        require(flow["branch_inventory_review"] is None,
                f"{flow_id}: planning gate cannot accept branch-review credit")
        require(flow["enforcing_replay"] is None,
                f"{flow_id}: planning gate cannot accept replay credit")

        credit = flow["endpoint_credit"]
        require(credit is False,
                f"{flow_id}: planning gate always grants zero endpoint credit")

        production = flow["production_correspondence"]
        require(production == {"status": "not_established", "evidence": None},
                f"{flow_id}: planning gate always grants zero production credit")

    print(f"Checked {len(flows)} prioritized flows and {theorem_count} pinned Aeneas theorem declarations; "
          f"{endpoint_credits} endpoint credits and {production_credits} production credits; "
          f"{open_assumptions} opaque assumptions and {open_obligations} Soroban obligations remain open.")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    args = parser.parse_args()
    try:
        sys.exit(main(args.manifest))
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
        sys.exit(f"Aeneas endpoint gate: {error}")
