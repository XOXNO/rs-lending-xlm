#!/usr/bin/env python3
"""Checks the hand-written stand-ins of the extraction crates against production.

Most production code reaches Lean through `#[path]` includes, so `run.sh`
notices any change to it (the regenerated Lean differs). The items below are
the exception: production code that an extraction crate carries as a copy,
because the file it lives in cannot be included whole. A change to the
production item would leave the copy, the generated Lean and every proof
untouched. This script closes that gap. It needs only Python and runs first
in `run.sh`.

Three kinds of check, all on the source text with comments, attributes and
whitespace removed:

* VERBATIM: the stand-in item equals the production item.
* SUBSET: every field / variant of the stand-in item is one of the production
  item's (the stand-in documents which ones it leaves out).
* PINNED: the stand-in is an adaptation, so the production item's text is
  pinned by hash. When production changes, the check fails; re-read the
  stand-in against the new production code, then update the hash (the failure
  message prints it).

Usage: ./check_standins.py     (exit status 1 on any mismatch)
"""
import hashlib
import pathlib
import re
import sys
import tomllib

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent

TYPES = [f"common/src/types/{f}.rs" for f in ("controller", "oracle", "pool", "shared")]
CTRL = "verification/aeneas/controller/src"
PROD_CTRL = "contracts/controller/src"

# For each paused wrapper, check the operation's typed boundary as well as
# the macro attribute and the complete entry body.
PAUSED_ENTRIES = {
    "borrow": ("positions/debt", "process_borrow", None),
    "flash_loan": ("strategies/flash_loan", "process_flash_loan", None),
    "flash_position": ("strategies/flash_position", "process_flash_position", "FlashPositionParams"),
    "multiply": ("strategies/multiply", "process_multiply", "MultiplyParams"),
    "swap_debt": ("strategies/swap_debt", "process_swap_debt", "SwapDebtParams"),
    "swap_collateral": ("strategies/swap_collateral", "process_swap_collateral", "SwapCollateralParams"),
    "repay_debt_with_collateral": (
        "strategies/repay_debt_with_collateral", "process_repay_debt_with_collateral", "RepayWithCollateralParams"
    ),
    "migrate_from_blend": ("strategies/migrate_blend", "process_migrate_blend", "MigrateBlendParams"),
    "update_account_threshold": ("risk/params", "update_account_threshold", None),
}

# (stand-in file, production file(s), item selectors)
VERBATIM = [
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/strategies/repay_debt_with_collateral.rs"],
     ["fn process_repay_debt_with_collateral"]),
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/strategies/swap_debt.rs"],
     ["fn process_swap_debt"]),
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/strategies/swap_collateral.rs"],
     ["fn process_swap_collateral"]),
    (f"{CTRL}/routed_swap_effects.rs", [f"{PROD_CTRL}/strategies/legs.rs"],
     ["struct StrategyWithdraw", "fn withdraw_and_swap_from_supply"]),
    (f"{CTRL}/routed_swap_effects.rs", TYPES, ["type StrategySwap"]),
    (f"{CTRL}/repay_collateral_routes.rs", [f"{PROD_CTRL}/strategies/repay_debt_with_collateral.rs"],
     ["fn settle_collateral_debt", "fn close_repaid_position", "fn repay_via_collateral_swap"]),
    (f"{CTRL}/migration_inputs.rs", [f"{PROD_CTRL}/strategies/migrate_blend.rs"],
     ["fn validate_migration_request", "fn require_unique_debt_assets"]),
    (f"{CTRL}/routed_strategy.rs", [f"{PROD_CTRL}/strategies/swap.rs"],
     ["fn swap_tokens_or_passthrough"]),
    (f"{CTRL}/routed_strategy.rs", TYPES, ["type StrategySwap"]),
    (f"{CTRL}/strategies.rs", [f"{PROD_CTRL}/strategies/legs.rs"], [
        "struct StrategyRepay", "fn repay_debt_from_controller",
    ]),
    (f"{CTRL}/positions/repay_prefunded.rs", [f"{PROD_CTRL}/positions/debt.rs"], [
        "struct RepaymentRequest", "fn repay_prefunded_position",
    ]),
    (f"{CTRL}/positions/repay_entry.rs", [f"{PROD_CTRL}/positions/debt.rs"],
     ["fn process_repay", "fn settle_repay"]),
    (f"{CTRL}/types.rs", TYPES, [
        "struct SpokeConfig", "struct HubConfig", "struct SpokeAssetConfig", "struct SpokeUsageRaw",
        "struct PositionLimits", "struct PositionManagerConfig", "enum SeizeMode", "struct AccountMeta",
        "struct HubAssetKey", "type HubPayment", "type AggregatedPayments",
        "enum AccountPositionType", "enum PositionMode", "struct PriceFeedRaw", "struct PriceFeed",
        "impl PriceFeed :: fn usd_value_wad",
        "impl From<&PriceFeedRaw> for PriceFeed", "impl From<&PriceFeed> for PriceFeedRaw",
        "struct MarketIndexRaw", "struct MarketIndex", "struct InterestRateModel", "struct MarketParamsRaw",
        "impl From<&MarketIndexRaw> for MarketIndex", "impl From<&MarketIndex> for MarketIndexRaw",
        "struct AccountPositionRaw", "struct AccountPosition",
        "impl From<&AccountPositionRaw> for AccountPosition",
        "impl From<&AccountPosition> for AccountPositionRaw",
        "struct ScaledPositionRaw",
        "impl From<&AccountPosition> for ScaledPositionRaw",
        "impl From<&DebtPosition> for ScaledPositionRaw",
        "struct PoolAmountMutation", "struct PoolAction", "struct PoolBorrowEntry", "struct PoolSupplyEntry", "struct PoolWithdrawEntry", "struct PoolSeizeEntry", "struct PoolPositionMutation",
        "struct AssetConfig", "struct DebtPositionRaw", "struct DebtPosition",
        "impl From<&SpokeAssetConfig> for AssetConfig",
        "impl From<&DebtPositionRaw> for DebtPosition",
        "impl From<&DebtPosition> for DebtPositionRaw",
        "struct PaymentTuple", "struct SeizeEntry", "struct RepayEntry", "struct LiquidationResult",
        "impl Account :: fn get_or_create_supply_position", "impl Account :: fn get_or_create_debt_position", "impl Account :: fn debt_free",
        "impl Account :: fn is_empty",
    ]),
    (f"{CTRL}/context.rs", [f"{PROD_CTRL}/context.rs"], [
        "impl Context :: fn cached_price", "impl Context :: fn put_market_index",
        "impl Context :: fn new", "impl Context :: fn require_listed_active_config",
        "impl Context :: fn active_spoke", "impl Context :: fn env",
    ]),
    (f"{CTRL}/storage.rs", [f"{PROD_CTRL}/storage/account.rs"], [
        "fn get_account", "fn try_get_account", "fn get_account_borrow_only",
        "fn account_owner", "fn try_account_owner", "fn get_account_meta",
    ]),
    (f"{CTRL}/external/position_nft.rs", [f"{PROD_CTRL}/external/position_nft.rs"], [
        "fn nft_try_owner_of_call", "fn nft_mint_call",
    ]),
    (f"{CTRL}/storage.rs", [f"{PROD_CTRL}/storage/protocol.rs"], ["fn get_position_nft", "fn get_pool"]),
    (f"{CTRL}/account_store.rs", [f"{PROD_CTRL}/account.rs"], [
        "enum AccountGuard", "enum SpokeAdmission", "fn load_or_create_account",
        "fn create_account", "fn require_spoke_match",
    ]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/config.rs"], [
        "struct EventSpoke", "impl EventSpoke :: fn new", "struct UpdateSpokeEvent",
        "struct CreateHubEvent",
    ]),
    (f"{CTRL}/markets.rs", [f"{PROD_CTRL}/markets.rs"], [
        "fn claim_revenue", "fn claim_revenue_for_asset", "fn update_indexes", "fn recapitalize",
        "fn create_liquidity_pool", "fn upgrade_liquidity_pool_params",
    ]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/mod.rs"], ["struct ClaimRevenueEvent", "struct CleanBadDebtEvent", "struct LiquidationEvent", "struct FlashLoanEvent", "struct BlendMigrationEvent"]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/market.rs"], [
        "struct CreateMarketEvent", "struct UpdateMarketParamsEvent",
        "impl CreateMarketEvent :: fn from_params", "impl UpdateMarketParamsEvent :: fn from_rate_model",
    ]),
    (f"{CTRL}/ownable.rs", ["verification/aeneas/pool/src/ownable.rs"], [
        "enum OwnableStorageKey", "enum OwnableError", "fn get_owner", "fn enforce_owner_auth",
    ]),
    (f"{CTRL}/strategies.rs", [f"{PROD_CTRL}/strategies/mod.rs"],
     ["fn prefetch_strategy_prices", "fn strategy_finalize"]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/mod.rs"], ["struct FlashPositionEvent", "struct InitialMultiplyPaymentEvent"]),
    (f"{CTRL}/market_admin_entry.rs", [f"{PROD_CTRL}/lib.rs"], ["macro_rules! renew_then"]),
    (f"{CTRL}/payment_legs.rs", [f"{PROD_CTRL}/payments.rs"], [
        "fn aggregate_positive_payments", "fn aggregate_payment_amount",
        "fn snapshot_balances", "fn refund_controller_balance_delta",
    ]),
    (f"{CTRL}/account_store.rs", [f"{PROD_CTRL}/account.rs"], [
        "fn require_owner_or_delegate", "fn is_owner_or_delegate", "fn remove_account_and_burn_nft",
    ]),
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/positions/debt.rs"], ["fn process_borrow", "fn settle_borrow"]),
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/risk/params.rs"], [
        "fn sync_account_thresholds",
    ]),
    (f"{CTRL}/paused_entry.rs", [f"{PROD_CTRL}/strategies/flash_loan.rs"], ["fn process_flash_loan"]),
    (f"{CTRL}/storage.rs", [f"{PROD_CTRL}/storage/account.rs"], ["fn with_flash_guard"]),
    (f"{CTRL}/positions/liquidation/mod.rs", [f"{PROD_CTRL}/positions/liquidation/mod.rs"], [
        "fn process_clean_bad_debt", "enum BadDebtGate", "fn socialize_bad_debt",
        "fn clean_bad_debt_standalone", "fn process_force_socialize_bad_debt",
        "fn admit_liquidation", "fn process_liquidation", "fn resolve_seize_receiver",
    ]),
    (f"{CTRL}/positions/recipient.rs", [f"{PROD_CTRL}/positions/mod.rs"], ["fn require_external_recipient"]),
    (f"{CTRL}/positions/mod.rs", [f"{PROD_CTRL}/positions/mod.rs", f"{PROD_CTRL}/positions/supply.rs"], [
        "enum FreezePolicy", "enum WithdrawKind", "fn make_pool_action",
        "fn get_supply_position_or_panic", "fn get_debt_position_or_panic",
        "struct LegOutcome", "impl From<&PoolPositionMutation> for LegOutcome",
        "enum LegDirection", "fn apply_leg_usage",
        "fn validate_position_entry_gates", "fn require_can_supply", "fn require_can_borrow",
        "fn require_listed_unhalted_config", "fn enforce_spoke_asset_flags",
        "fn enforce_post_pool_solvency",
    ]),
    (f"{CTRL}/positions/withdraw_entry.rs", [f"{PROD_CTRL}/positions/supply.rs"], [
        "fn process_withdraw", "fn settle_withdraw",
    ]),
    (f"{CTRL}/validation.rs", ["common/src/validation.rs"], [
        "fn require_positive_amount", "fn require_nonneg_amount", "fn expect_invariant", "fn require_non_empty_payments", "fn require_wasm_receiver", "fn require_wasm_executable",
    ]),
    (f"{CTRL}/risk/validation.rs", [f"{PROD_CTRL}/risk/validation.rs"], [
        "fn validate_bulk_position_limits",
        "fn require_whole_unit_isolation",
        "fn require_post_pool_risk_gates",
        "fn require_whole_unit_collateral_floor",
    ]),
    (f"{CTRL}/collections.rs", ["common/src/collections.rs"], ["fn push_unique_address"]),
    ("verification/aeneas/pool/src/types.rs", ["common/src/types/oracle.rs"], ["struct OracleTolerance"]),
    ("verification/aeneas/pool/src/oracle.rs", ["common/src/oracle/observation.rs"], [
        "const MAX_TWAP_RECORDS", "const MAX_SINGLE_SOURCE_SANITY_BAND_BPS",
        "const MAX_LP_SANITY_BAND_BPS",
    ]),
]

SUBSET = [
    # `Account` without `mode` (no included function reads it).
    (f"{CTRL}/types.rs", TYPES, ["struct Account"]),
    (f"{CTRL}/types.rs", TYPES, ["struct PoolSyncData"]),
    (f"{CTRL}/errors.rs", ["common/src/errors.rs"], [
        "enum GenericError", "enum CollateralError", "enum OracleError", "enum SpokeError",
        "enum FlashLoanError", "enum StrategyError",
    ]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/mod.rs"], ["enum PositionAction"]),
    ("verification/aeneas/src/types.rs", ["common/src/types/pool.rs"], ["struct MarketParams"]),
    ("verification/aeneas/src/errors.rs", ["common/src/errors.rs"], ["enum GenericError"]),
    ("verification/aeneas/oracle/src/errors.rs", ["common/src/errors.rs"], [
        "enum GenericError", "enum OracleError",
    ]),
]

# Production items whose stand-in is an adaptation (see the stand-in's doc
# comment). The hash is of the production item's normalised text.
PINNED = [
    (f"{PROD_CTRL}/storage/protocol.rs", "fn is_blend_pool_approved", "af327b4071265942"),
    # Account effects called by the extracted existing/new account split.
    (f"{PROD_CTRL}/storage/account.rs", "fn account_from_parts", "db6e8da0930b530c"),
    (f"{PROD_CTRL}/storage/account.rs", "fn try_get_account_meta", "761044c16e1b5be5"),
    (f"{PROD_CTRL}/storage/account.rs", "fn get_supply_positions", "290f10a3f262338e"),
    (f"{PROD_CTRL}/storage/account.rs", "fn get_debt_positions", "3a15666b8dc0e3e3"),
    # Creation follows the production body and projects only the in-memory Account.mode.
    (f"{PROD_CTRL}/account.rs", "fn create_account_with", "166e5d47f8e3f7aa"),
    (f"{PROD_CTRL}/storage/account.rs", "fn set_account_meta", "1ee1c81ffc42c6d8"),
    (f"{PROD_CTRL}/account.rs", "fn require_mode_match", "5f1b35b3128cf036"),
    # The full source-linked Flash Position calls a typed strategy mint/merge boundary.
    (f"{PROD_CTRL}/positions/debt.rs", "fn borrow_into_controller", "d83491e0fb650cc1"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn is_blend_pool_approved", "af327b4071265942"),
    # Controller revenue host observations and child call.
    (f"{PROD_CTRL}/payments.rs", "fn balance_delta_since", "4a53692468da03ad"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn try_get_accumulator", "e1211a9e25043cb5"),
    (f"{PROD_CTRL}/external/pool.rs", "fn pool_claim_revenue_call", "6fceb38244767d11"),
    (f"{PROD_CTRL}/external/pool.rs", "fn pool_update_indexes_call", "7cb172aa8c008299"),
    (f"{PROD_CTRL}/external/pool.rs", "fn pool_recapitalize_call", "bfa2509ba2453315"),
    (f"{PROD_CTRL}/storage/hub.rs", "fn get_hub", "0630c476d47f261b"),
    # Stand-in folds `cached_pool_address` + `fetch_pool_bulk_indexes` into one opaque fetch.
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_market_index", "dcef54937de712b4"),
    # Stand-ins build the same items into a vector (no `impl Iterator` / `map`).
    (f"{PROD_CTRL}/storage/account.rs", "fn iter_typed_positions", "5e086d852c330973"),
    (f"{PROD_CTRL}/storage/account.rs", "fn iter_debt_positions", "97f5df0076f209d3"),
    # Native Supply models the Controller's temporary session flag read and writes.
    (f"{PROD_CTRL}/storage/account.rs", "fn is_flash_loan_ongoing", "c7b1e876fe8f7d42"),
    (f"{PROD_CTRL}/storage/account.rs", "fn set_flash_loan_ongoing", "ff978e753bee6b37"),
    (f"{PROD_CTRL}/storage/account.rs", "fn with_flash_guard", "537832d7ad93763d"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn load_markets", "7f2e1de9f7b6649e"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_pool_address", "68daa0e72560d46e"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn new_view", "21ee53a208e29d04"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn reset_spoke_context", "029deadfdae84bac"),
    # Entry-gate extraction projects out the verified-hub cache and leaves the
    # position-limit and Pool sync reads at their explicit typed boundaries.
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_spoke_asset", "02a22bb4779f4298"),
    ("common/src/types/controller.rs", "impl From<&SpokeAssetConfig> for AssetConfig", "5b0ebf7e3d05dd2f"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn require_hub_active", "c2fb0becc1b0b124"),
    (f"{PROD_CTRL}/config/spoke.rs", "fn require_hub_active", "7575fa4014d8e8f7"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_pool_sync_data", "f3e89517915134d6"),
    # Stand-in is opaque: the stored spoke config, or an abort (mismatch / missing spoke).
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn spoke_config", "31d96480b6bcf4ff"),
    # Storage effects implemented in the linked spoke administration and planner model.
    (f"{PROD_CTRL}/storage/spoke.rs", "fn get_spoke", "2286cccb28d91180"),
    (f"{PROD_CTRL}/storage/spoke.rs", "fn try_get_spoke", "0ee824256bf29299"),
    (f"{PROD_CTRL}/storage/spoke.rs", "fn set_spoke", "81e215d3928cbb3e"),
    (f"{PROD_CTRL}/storage/spoke.rs", "fn increment_spoke_id", "83f19604e8d8844d"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn get_shared", "cb2ec48b0bcb93a1"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn set_shared", "db2b8b4be1163bce"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn increment_counter", "5213f68d3f5a6237"),
    # Controller lifecycle projections that preserve the stored-spoke invariant.
    (f"{PROD_CTRL}/governance.rs", "fn init", "3ae46d1e5d0913e9"),
    (f"{PROD_CTRL}/governance.rs", "fn upgrade", "8fd890759b9eea8a"),
    (f"{PROD_CTRL}/governance.rs", "fn migrate", "9630d2ba9b3e3ed7"),
    (f"{PROD_CTRL}/config/registry.rs", "fn set_position_limits", "e6b3bc86a1d88165"),
    (f"{PROD_CTRL}/config/registry.rs", "fn set_min_borrow_collateral_usd", "bcddb58e79e69e57"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn set_position_limits", "355652d44bd653f7"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn get_position_limits", "89a7a18079404569"),
    (f"{PROD_CTRL}/storage/protocol.rs", "fn set_min_borrow_collateral_usd_wad", "625ce30fc2ad9d89"),
    (f"{PROD_CTRL}/constants.rs", "const INITIAL_APP_VERSION", "6aa6dc90353bbc94"),
    ("common/src/constants/shared.rs", "const POSITION_LIMIT_MAX", "0e21e339a217a8c8"),
    ("common/src/constants/shared.rs", "const DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD", "ed73c79009e7963e"),
    (f"{PROD_CTRL}/positions/mod.rs", "fn enforce_spoke_asset_flags", "a1b19ed5c2e2e027"),
    ("common/src/token.rs", "fn transfer_amount_measured", "cb87b87e98f42a0c"),
    ("contracts/pool/src/storage.rs", "fn read_state", "5c04601e269733a7"),
    ("contracts/pool/src/storage.rs", "fn load_state", "defc0809734a8d02"),
    ("contracts/pool/src/storage.rs", "fn write_state", "829dc8ceb238ec55"),
]


def strip(text: str, *, keep_attributes: bool = False) -> str:
    """Removes comments and, by default, attributes; keeps string literals intact."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if text.startswith("//", i):
            i = text.find("\n", i)
            i = n if i < 0 else i
        elif text.startswith("/*", i):
            i = text.find("*/", i) + 2
        elif c == '"':
            j = i + 1
            while text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            out.append(text[i : j + 1])
            i = j + 1
        elif text.startswith("#[", i):
            depth, j = 0, i + 1
            while True:
                depth += text[j] == "["
                depth -= text[j] == "]"
                j += 1
                if depth == 0:
                    break
            if keep_attributes:
                out.append(text[i:j])
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def squash(text: str) -> str:
    return re.sub(r"\s+", "", text)


def block(text: str, start: int) -> str:
    """The item starting at `start`: up to its matching `}` or a top-level `;`."""
    depth, i = 0, start
    while True:
        c = text[i]
        if c == '"':
            i += 1
            while text[i] != '"':
                i += 2 if text[i] == "\\" else 1
        elif c in "{([":
            depth += 1
        elif c in "})]":
            depth -= 1
            if depth == 0 and c == "}":
                return text[start : i + 1]
        elif c == ";" and depth == 0:
            return text[start : i + 1]
        i += 1


def find(text: str, selector: str):
    """Locates an item in comment-stripped text. `impl H :: fn f` selects a method."""
    if " :: " in selector:
        outer, inner = selector.split(" :: ")
        body = find(text, outer)
        return None if body is None else find(body[body.index("{") + 1 :], inner)
    kind, name = selector.split(" ", 1)
    if kind == "macro_rules!":
        pattern = rf"\bmacro_rules!\s+{re.escape(name)}\b"
    elif kind == "impl":
        tokens = re.findall(r"\w+|[^\w\s]", name)
        pattern = r"\bimpl\s+" + r"\s*".join(re.escape(t) for t in tokens) + r"\s*\{"
    else:
        pattern = rf"\b{kind}\s+{re.escape(name)}\b"
    hits = [m.start() for m in re.finditer(pattern, text)]
    return block(text, hits[0]) if len(hits) == 1 else None


def load(path: str) -> str:
    return strip((ROOT / path).read_text())


def production(paths, selector):
    found = [(p, item) for p in paths if (item := find(load(p), selector)) is not None]
    return found[0] if len(found) == 1 else (None, None)


def members(item: str):
    """Fields / variants of a struct or enum body, normalised, without visibility."""
    body = item[item.index("{") + 1 : item.rindex("}")]
    parts, depth, cur = [], 0, []
    for c in body:
        depth += c in "<([{"
        depth -= c in ">)]}"
        if c == "," and depth == 0:
            parts.append("".join(cur))
            cur = []
        else:
            cur.append(c)
    parts.append("".join(cur))
    return {re.sub(r"^pub(\([a-z]+\))?", "", squash(p)) for p in parts if squash(p)}


def attributed_entry(path: str, name: str, attribute: str):
    """Match the production attribute, signature and body as one unit."""
    text = strip((ROOT / path).read_text(), keep_attributes=True)
    marker = rf"#\[\s*{attribute}\s*\]\s*(?P<entry>fn\s+{name}\b)"
    matches = list(re.finditer(marker, text))
    if len(matches) == 1:
        return squash(block(text, matches[0].start("entry")))
    return None


def check_migration_observations(errors, production_file):
    migration = f"{CTRL}/migrate_blend.rs"
    expected = squash(load(production_file))
    actual = squash(load(migration)).replace(
        "usecrate::migration_observations::{balance_delta_since,snapshot_balances,BalanceStage};",
        "usecrate::payments::{balance_delta_since,snapshot_balances};",
    )
    # Each tag is bound to the exact corresponding source read. No other
    # changes to the migration operation or its loop bodies are permitted.
    sites = {
        "withdraw_assets.iter(),BalanceStage::BeforeWithdraw)": "withdraw_assets.iter())",
        "debt_caps.iter().map(|(asset,_)|asset),BalanceStage::BeforeDebt,": "debt_caps.iter().map(|(asset,_)|asset),",
        "&asset,&controller,prev,BalanceStage::AfterWithdraw)": "&asset,&controller,prev)",
        "&debt_asset,&controller,prev,BalanceStage::AfterDebt)": "&debt_asset,&controller,prev)",
    }
    for tagged, original in sites.items():
        if actual.count(tagged) != 1:
            errors.append(f"{migration}: missing unique migration observation {tagged}")
        actual = actual.replace(tagged, original)
    if actual != expected:
        errors.append(f"{migration}: operation differs from production ({production_file})")

    observations = f"{CTRL}/migration_observations.rs"
    payments = f"{PROD_CTRL}/payments.rs"
    for helper, asset in (("balance_delta_since", "asset"), ("snapshot_balances", "&asset")):
        actual = squash(find(load(observations), f"fn {helper}") or "")
        expected = squash(find(load(payments), f"fn {helper}") or "")
        actual = actual.replace(",stage:BalanceStage,", ",").replace(
            f"observe_balance(env,{asset},holder,stage)",
            f"token::Client::new(env,{asset}).balance(holder)",
        )
        if not actual or actual != expected:
            errors.append(f"{observations}: `{helper}` differs from production ({payments})")

    for name in ("blend_repay_all", "blend_sweep_all"):
        actual = find(load(f"{CTRL}/external/blend.rs"), f"fn {name}")
        expected = find(load(f"{PROD_CTRL}/external/blend.rs"), f"fn {name}")
        if actual is None or expected is None or squash(actual.split("{", 1)[0]) != squash(expected.split("{", 1)[0]):
            errors.append(f"Blend typed boundary `{name}` differs from production")
    return 5

def main() -> int:
    errors, checked = [], 0
    for table, subset in ((VERBATIM, False), (SUBSET, True)):
        for standin, prods, selectors in table:
            mine_text = load(standin)
            for sel in selectors:
                checked += 1
                mine = find(mine_text, sel)
                where, theirs = production(prods, sel)
                if mine is None:
                    errors.append(f"{standin}: `{sel}` not found (or not unique) in the stand-in")
                elif theirs is None:
                    errors.append(f"{standin}: `{sel}` not found (or not unique) in {', '.join(prods)}")
                elif subset:
                    extra = members(mine) - members(theirs)
                    if extra:
                        errors.append(
                            f"{standin}: `{sel}` has members production ({where}) lacks: {sorted(extra)}"
                        )
                elif squash(mine) != squash(theirs):
                    errors.append(f"{standin}: `{sel}` differs from production ({where})")
    for name in ("update_indexes", "claim_revenue", *PAUSED_ENTRIES):
        checked += 1
        wrapper = f"{CTRL}/{'paused_entry' if name in PAUSED_ENTRIES else 'market_entry'}.rs"
        prod = f"{PROD_CTRL}/lib.rs"
        wrapped = attributed_entry(wrapper, name, "when_not_paused")
        if wrapped is None or wrapped != attributed_entry(prod, name, "when_not_paused"):
            errors.append(f"{wrapper}: paused entry `{name}` differs from production ({prod})")
    wrapper = f"{CTRL}/market_admin_entry.rs"
    for name in ("create_liquidity_pool", "upgrade_liquidity_pool_params", "force_socialize_bad_debt"):
        checked += 1
        wrapped = attributed_entry(wrapper, name, "only_owner")
        if wrapped is None or wrapped != attributed_entry(prod, name, "only_owner"):
            errors.append(f"{wrapper}: owner entry `{name}` differs from production ({prod})")
    wrapper = f"{CTRL}/external/pool.rs"
    for name in ("pool_create_market_call", "pool_update_params_call", "pool_flash_loan_call"):
        checked += 1
        production_file = f"{PROD_CTRL}/external/pool.rs"
        selector = f"fn {name}"
        actual = find(load(wrapper), selector)
        expected = find(load(production_file), selector)
        if actual is None or expected is None or squash(actual.split("{", 1)[0]) != squash(expected.split("{", 1)[0]):
            errors.append(f"{wrapper}: signature of `{name}` differs from production ({production_file})")
    wrapper = f"{CTRL}/paused_entry.rs"
    wrapper_text = load(wrapper)
    operations = find(wrapper_text, "mod operations") or ""
    for file, operation, params in PAUSED_ENTRIES.values():
        prod = f"{PROD_CTRL}/{file}.rs"
        prod_text = load(prod)
        checked += 1
        if operation in ("process_flash_position", "process_multiply"):
            module = operation.removeprefix("process_")
            reexport = f"use crate::{module}::{{{operation}, {params}}};"
            source_include = f'#[path = "../../../../{prod}"]\npub(crate) mod {module};'
            if reexport not in operations or source_include not in (ROOT / f"{CTRL}/lib.rs").read_text():
                errors.append(f"{wrapper}: expected a direct include of `{operation}`")
            continue
        if operation == "process_migrate_blend":
            if "pub(crate) use crate::migrate_blend;" not in operations:
                errors.append(f"{wrapper}: expected the checked migration operation")
            checked += check_migration_observations(errors, prod)
            continue
        signature = find(operations, f"fn {operation}")
        expected = find(prod_text, f"fn {operation}")
        if signature is None or expected is None or (
            squash(signature.split("{", 1)[0]).replace(",)", ")")
            != squash(expected.split("{", 1)[0]).replace(",)", ")")
        ):
            errors.append(f"{wrapper}: signature of `{operation}` differs from production ({prod})")
        if params:
            checked += 1
            actual_params = find(operations, f"struct {params}")
            expected_params = find(prod_text, f"struct {params}")
            if actual_params is None or expected_params is None or squash(actual_params) != squash(expected_params):
                errors.append(f"{wrapper}: `{params}` differs from production ({prod})")
    checked += 1
    production_file = f"{PROD_CTRL}/risk/params.rs"
    actual = find(operations, "fn update_account_threshold")
    expected = find(load(production_file), "fn update_account_threshold")
    if actual is None or expected is None or squash(actual) != squash(expected):
        errors.append(f"{wrapper}: threshold refresh body differs from production ({production_file})")
    checked += 1
    prod = "common/src/types/shared.rs"
    swap_alias = find(wrapper_text, "type StrategySwap")
    if swap_alias is None or squash(swap_alias) != squash(find(load(prod), "type StrategySwap") or ""):
        errors.append(f"{wrapper}: `StrategySwap` differs from production ({prod})")
    checked += 1
    lockfiles = ("Cargo.lock", "verification/aeneas/controller/Cargo.lock")
    macro_pins = [
        [package for package in tomllib.loads((ROOT / lockfile).read_text())["package"]
         if package["name"] == "stellar-macros"]
        for lockfile in lockfiles
    ]
    if len(macro_pins[0]) != 1 or macro_pins[0] != macro_pins[1]:
        errors.append("Controller extraction and production must resolve the same stellar-macros dependency")
    for prod, sel, pinned in PINNED:
        checked += 1
        item = find(load(prod), sel)
        if item is None:
            errors.append(f"{prod}: `{sel}` not found (or not unique)")
            continue
        digest = hashlib.sha256(squash(item).encode()).hexdigest()[:16]
        if digest != pinned:
            errors.append(
                f"{prod}: `{sel}` changed (hash {digest}, pinned {pinned or 'none'}). Re-read its "
                f"stand-in against the new production code, then pin {digest} in PINNED."
            )
    for e in errors:
        print(f"check_standins: {e}", file=sys.stderr)
    print(f"check_standins: {checked} items checked, {len(errors)} mismatches")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
