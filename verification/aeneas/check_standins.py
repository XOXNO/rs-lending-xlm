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
* PINNED: a stand-in adaptation or Lean source projection depends on a
  production item's text. When production changes, the check fails; review
  the model against the new code, then update the hash.

Usage: ./check_standins.py     (exit status 1 on any mismatch)
"""
import hashlib
import pathlib
import re
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent

TYPES = [f"common/src/types/{f}.rs" for f in ("controller", "oracle", "pool", "shared")]
CTRL = "verification/aeneas/controller/src"
ENTR = "verification/aeneas/entrypoints/ctrl-strat/src"
PROD_CTRL = "contracts/controller/src"

# (stand-in file, production file(s), item selectors)
VERBATIM = [
    (f"{CTRL}/types.rs", TYPES, [
        "struct SpokeConfig", "struct HubAssetKey", "type HubPayment", "type AggregatedPayments",
        "enum AccountPositionType", "struct PriceFeedRaw", "struct PriceFeed",
        "impl PriceFeed :: fn usd_value_wad",
        "impl From<&PriceFeedRaw> for PriceFeed", "impl From<&PriceFeed> for PriceFeedRaw",
        "struct MarketIndexRaw", "struct MarketIndex",
        "impl From<&MarketIndexRaw> for MarketIndex", "impl From<&MarketIndex> for MarketIndexRaw",
        "struct AccountPositionRaw", "struct AccountPosition",
        "impl From<&AccountPositionRaw> for AccountPosition",
        "impl From<&AccountPosition> for AccountPositionRaw",
        "struct ScaledPositionRaw",
        "impl From<&AccountPosition> for ScaledPositionRaw",
        "impl From<&DebtPosition> for ScaledPositionRaw",
        "struct PoolAction", "struct PoolWithdrawEntry", "struct PoolSeizeEntry",
        "struct AssetConfig", "struct DebtPositionRaw", "struct DebtPosition",
        "impl From<&DebtPositionRaw> for DebtPosition",
        "struct PaymentTuple", "struct SeizeEntry", "struct RepayEntry", "struct LiquidationResult",
        "impl Account :: fn get_or_create_supply_position",
    ]),
    (f"{CTRL}/context.rs", [f"{PROD_CTRL}/context.rs"], ["impl Context :: fn cached_price"]),
    (f"{CTRL}/payment_legs.rs", [f"{PROD_CTRL}/payments.rs"], [
        "fn aggregate_positive_payments", "fn aggregate_payment_amount",
    ]),
    (f"{CTRL}/positions/mod.rs", [f"{PROD_CTRL}/positions/mod.rs", f"{PROD_CTRL}/positions/supply.rs"], [
        "enum FreezePolicy", "enum WithdrawKind", "fn make_pool_action",
        "fn get_supply_position_or_panic",
    ]),
    (f"{CTRL}/validation.rs", ["common/src/validation.rs"], [
        "fn require_positive_amount", "fn expect_invariant", "fn require_non_empty_payments",
    ]),
    (f"{CTRL}/collections.rs", ["common/src/collections.rs"], ["fn push_unique_address"]),
    (f"{CTRL}/spoke_usage.rs", [f"{PROD_CTRL}/spoke_usage.rs"], ["enum UsageSide"]),
    ("verification/aeneas/pool/src/types.rs", ["common/src/types/oracle.rs"], ["struct OracleTolerance"]),
    ("verification/aeneas/pool/src/oracle.rs", ["common/src/oracle/observation.rs"], [
        "const MAX_TWAP_RECORDS", "const MAX_SINGLE_SOURCE_SANITY_BAND_BPS",
        "const MAX_LP_SANITY_BAND_BPS",
    ]),
    (f"{ENTR}/account.rs", [f"{PROD_CTRL}/account.rs"], [
        "enum AccountGuard", "fn update_or_remove_supply_position",
        "fn update_or_remove_debt_position",
    ]),
    (f"{ENTR}/positions.rs", [f"{PROD_CTRL}/positions/mod.rs", f"{PROD_CTRL}/positions/supply.rs", f"{PROD_CTRL}/positions/debt.rs"], [
        "struct LegOutcome", "enum LegDirection", "enum PositionSides", "enum FreezePolicy",
        "fn get_supply_position_or_panic", "fn get_debt_position_or_panic",
        "fn make_pool_action",
        "enum WithdrawKind", "struct WithdrawalRequest", "struct RepaymentRequest",
    ]),
    (f"{ENTR}/positions.rs", [f"{PROD_CTRL}/positions/mod.rs"], [
        "fn persist_account_positions", "fn finalize_position_flow",
    ]),
    (f"{ENTR}/risk.rs", [f"{PROD_CTRL}/risk/validation.rs"], [
        "fn require_authorized_caller", "fn require_not_flash_loaning",
    ]),
    (f"{ENTR}/storage.rs", [f"{PROD_CTRL}/storage/account.rs"], [
        "fn with_flash_guard", "fn set_supply_positions", "fn set_debt_positions",
    ]),
]

SUBSET = [
    # `Account` without `mode` (no included function reads it).
    (f"{CTRL}/types.rs", TYPES, ["struct Account"]),
    (f"{CTRL}/errors.rs", ["common/src/errors.rs"], [
        "enum GenericError", "enum CollateralError", "enum OracleError", "enum SpokeError",
    ]),
    (f"{CTRL}/events.rs", [f"{PROD_CTRL}/events/mod.rs"], ["enum PositionAction"]),
    ("verification/aeneas/src/types.rs", ["common/src/types/pool.rs"], ["struct MarketParams"]),
    ("verification/aeneas/src/errors.rs", ["common/src/errors.rs"], ["enum GenericError"]),
    ("verification/aeneas/oracle/src/errors.rs", ["common/src/errors.rs"], [
        "enum GenericError", "enum OracleError",
    ]),
]

# Production items used by stand-in adaptations or Lean source projections.
# The hash is of the production item's normalised text.
PINNED = [
    # Full-account-book proof uses the u64 domain of both controller position slots.
    ("common/src/types/controller.rs", "enum ControllerKey", "d5508b28a5a8e02b"),
    # ControllerAeneas.FunsExternal models this in-memory receiver-map update.
    (f"{PROD_CTRL}/account.rs", "fn update_or_remove_supply_position", "c7ea79792feeedfb"),
    # Stand-in folds `cached_pool_address` + `fetch_pool_bulk_indexes` into one opaque fetch.
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_market_index", "dcef54937de712b4"),
    # Stand-ins build the same items into a vector (no `impl Iterator` / `map`).
    (f"{PROD_CTRL}/storage/account.rs", "fn iter_typed_positions", "5e086d852c330973"),
    (f"{PROD_CTRL}/storage/account.rs", "fn iter_debt_positions", "97f5df0076f209d3"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn load_markets", "7f2e1de9f7b6649e"),
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn cached_pool_address", "68daa0e72560d46e"),
    # Stand-in is opaque: the stored spoke config, or an abort (mismatch / missing spoke).
    (f"{PROD_CTRL}/context.rs", "impl Context :: fn spoke_config", "31d96480b6bcf4ff"),
    (f"{PROD_CTRL}/positions/mod.rs", "fn enforce_spoke_asset_flags", "a1b19ed5c2e2e027"),
    ("common/src/token.rs", "fn transfer_amount_measured", "6497c79e99147c6a"),
    ("contracts/pool/src/storage.rs", "fn read_state", "5c04601e269733a7"),
    ("contracts/pool/src/storage.rs", "fn load_state", "defc0809734a8d02"),
    ("contracts/pool/src/storage.rs", "fn write_state", "829dc8ceb238ec55"),
    # Host cache reconstruction and the timestamp bridge follow this loader.
    ("contracts/pool/src/cache/mod.rs", "fn load", "ba5f03f7bb8b207a"),
    ("contracts/pool/src/cache/mod.rs", "fn commit", "38e1af2b532d9e82"),
    # Transfer liquidation commits repayment before refund and seizure before
    # payout. Source-order cash-gate proofs must be reviewed on any drift.
    ("contracts/pool/src/ops/repay.rs", "fn apply", "6556c450907d1be9"),
    ("contracts/pool/src/ops/repay.rs", "fn accounting", "ca4e0b53693c38f5"),
    ("contracts/pool/src/ops/withdraw.rs", "fn apply", "6d5c7a3df058ea8a"),
    ("contracts/pool/src/ops/withdraw.rs", "fn accounting", "593d4ed0979aa017"),
    ("contracts/pool/src/cache/cash.rs", "fn transfer_out", "3b1d247aaf234e46"),
    ("contracts/pool/src/cache/report.rs", "fn snapshot", "9ebd1e8608aa4c86"),
    # SorobanBridge.NetSettlement projects these controller map reads, writes,
    # merge updates, and finalization. Recheck that projection on source drift.
    (f"{PROD_CTRL}/storage/account.rs", "fn write_side_map", "7d4feccd2d357c85"),
    (f"{PROD_CTRL}/storage/account.rs", "fn get_supply_positions", "290f10a3f262338e"),
    (f"{PROD_CTRL}/storage/account.rs", "fn get_debt_positions", "3a15666b8dc0e3e3"),
    (f"{PROD_CTRL}/account.rs", "fn upsert_or_remove_position", "eef29110c7c1ceb4"),
    (f"{PROD_CTRL}/positions/mod.rs", "fn persist_account_positions", "55b7a8e4d7a7aee5"),
    (f"{PROD_CTRL}/positions/mod.rs", "fn finalize_position_flow", "1f9cd9a231f9dd5b"),
    (f"{PROD_CTRL}/positions/supply.rs", "fn merge_withdraw_leg", "4c0adf0c1c46f2e8"),
    (f"{PROD_CTRL}/positions/debt.rs", "fn merge_debt_leg", "d4b8bf47de32f9a0"),
    # AllLegs and the credit-mode book theorem rely on these currently modeled
    # controller routes. A hash change demands renewed source correspondence.
    (f"{PROD_CTRL}/positions/liquidation/apply.rs", "fn apply_liquidation_share_credit", "1c08833a19940c83"),
    (f"{PROD_CTRL}/positions/liquidation/apply.rs", "fn apply_liquidation_seizures", "1592d7e0e79fbaf0"),
    (f"{PROD_CTRL}/positions/liquidation/apply.rs", "fn apply_liquidation_repayments", "96ed5b9468bf54d3"),
    (f"{PROD_CTRL}/positions/liquidation/mod.rs", "fn process_liquidation", "7e45bbfc4d03dfdc"),
    # Bad-debt batch proof projects these source loops, pool commit order,
    # and final map removal. A drift requires renewed source correspondence.
    (f"{PROD_CTRL}/positions/liquidation/bad_debt.rs", "fn execute_bad_debt_cleanup", "1e3785ed7f7172ec"),
    (f"{PROD_CTRL}/storage/account.rs", "fn try_get_account", "943592f8eb8a6065"),
    (f"{PROD_CTRL}/storage/account.rs", "fn remove_account_entry", "033945c08514725f"),
    ("contracts/pool/src/ops/mod.rs", "fn run_batch", "e4461c63dd87f5c7"),
    ("contracts/pool/src/ops/seize.rs", "fn apply", "a0a6a3c6075b122d"),
    # Accrual-before-settlement order and the committed cache projection.
    ("contracts/pool/src/ops/net_settle.rs", "fn apply", "6940d5ee65c55f20"),
    ("contracts/pool/src/events.rs", "fn emit_market_state_batch", "1b347c85e4f41d41"),
    ("contracts/pool/src/lib.rs", "fn seize_positions", "e8b5d0e3209ba524"),
    (f"{PROD_CTRL}/markets.rs", "fn claim_revenue_for_asset", "7d9575ca526cdcb4"),
    (f"{PROD_CTRL}/markets.rs", "fn update_indexes", "caadc084e1350555"),
]


def strip(text: str) -> str:
    """Removes comments and attributes; keeps string literals intact."""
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
    if kind == "impl":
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
    for prod, sel, pinned in PINNED:
        checked += 1
        item = find(load(prod), sel)
        if item is None:
            errors.append(f"{prod}: `{sel}` not found (or not unique)")
            continue
        digest = hashlib.sha256(squash(item).encode()).hexdigest()[:16]
        if digest != pinned:
            errors.append(
                f"{prod}: `{sel}` changed (hash {digest}, pinned {pinned or 'none'}). Review its "
                f"stand-in or Lean projection against the new production code, then pin {digest} in PINNED."
            )
    for e in errors:
        print(f"check_standins: {e}", file=sys.stderr)
    print(f"check_standins: {checked} items checked, {len(errors)} mismatches")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
