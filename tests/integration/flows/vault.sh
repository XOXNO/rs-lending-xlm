VLT_UNIT=10000000
# One minute is the timelock floor of the `short-timelock` vault build.
VLT_DELAY=60
# Shares have six more decimals than the asset.
VLT_SHARES_PER_UNIT=1000000

_vlt_view() { view "$1" "$VAULT" -- "${@:2}" | tr -d '"' | tr -d '[:space:]'; }

assert_vlt_eq() {
    local label="$1" want="$2"; shift 2
    local got; got=$(_vlt_view "$label" "$@")
    [ "$got" = "$want" ] || _assert_fail "$label" "got '$got' want '$want'"
}

vlt_market() { jq -nc --argjson h "$PRIMARY_HUB_ID" --argjson s "$PRIMARY_SPOKE_ID" '{hub_id:$h,spoke_id:$s}'; }

vlt_raise_cap() { jq -nc --argjson m "$(vlt_market)" --arg cap "$1" '{RaiseCap:[$m,$cap]}'; }

vlt_leg() { jq -nc --argjson m "$(vlt_market)" --arg delta "$1" '[{market:$m,delta:$delta}]'; }

# The token's own `authorized(id)` decides who may enter: it admits an account
# with an authorized trustline and fails for any other account.
vlt_gate_config() {
    jq -nc --arg admin "$ADMIN_ADDR" --arg token "$SAC_VLT" '{
        admin: $admin,
        checks: [{contract:$token, wasm_hash:null, function:"authorized", args:[], account_index:0, returns:true}]
    }'
}

vlt_factory_config() {
    jq -nc --arg admin "$ADMIN_ADDR" --arg hash "$VAULT_HASH" --arg controller "$CONTROLLER" '{
        admin: $admin,
        vault_wasm_hash: $hash,
        protocol: {controller:$controller, admin:$admin, fee:{share_bps:0, perf_floor_bps:0, recipient:$admin}}
    }'
}

vlt_params() {
    jq -nc --arg asset "$SAC_VLT" --arg owner "$ADMIN_ADDR" --arg curator "$DAVE_ADDR" \
        --arg guardian "$BOB_ADDR" --arg allocator "$CAROL_ADDR" --arg gate "$VAULT_GATE" \
        --argjson delay "$VLT_DELAY" '{
        name: "E2E Vault", symbol: "e2eVLT", asset: $asset, decimals_offset: 6,
        owner: $owner, curator: $curator, guardian: $guardian, allocators: [$allocator],
        fees: {
            mgmt_fee_bps: 0, perf_fee_bps: 0, hurdle_rate_bps: 0, mgmt_partner_bps: 0,
            perf_partner_bps: 0, exit_fee_bps: 0,
            curator_recipient: $curator, partner_recipient: $curator
        },
        settings: {
            tvl_cap: "0", min_idle_reserve: "0", deposit_limit: {cap:"0", window_secs:0},
            whitelist_enabled: false
        },
        withdraw_limit: {bps:0, floor:"0"},
        gate: $gate,
        timelock_delay: $delay
    }'
}

# Uploads or deploys a fixture and saves its hash or contract id in `var`.
vlt_deploy() {
    local label="$1" var="$2" verb="$3" wasm="$4"; shift 4
    [ -n "${!var:-}" ] && return 0
    local out_f="$LOG_DIR/$label.out" err_f="$LOG_DIR/$label.err" id
    [ -f "$FIXTURE_WASM_DIR/$wasm" ] || { _assert_fail "$label" "$wasm missing (run make integration-wasm)"; return 1; }
    run_deploy "$out_f" "$err_f" -- stellar contract "$verb" --wasm "$FIXTURE_WASM_DIR/$wasm" \
        --source "$ADMIN" "${NET_ARGS[@]}" "$@" \
        || { _assert_fail "$label" "$wasm $verb failed: $(tail_err_note "$err_f" 200)"; return 1; }
    id=$(sanitize_output "$out_f")
    is_contract_id "$id" || is_wasm_hash "$id" || { _assert_fail "$label" "$wasm $verb returned '$id'"; return 1; }
    save_state "$var" "$id"
    # The orchestrator installs every fixture first, so an upload finds its Wasm
    # on the ledger and submits no transaction. `vlt_code` proves the bytes.
    if [ "$verb" = upload ]; then
        record "$label" ok upload "$(extract_signing_hash "$err_f")" "" "" "" "" "$id"
        return
    fi
    record "$label" ok "$verb" "$(extract_signing_hash "$err_f")" "$RES_INSTR" "$RES_READ" "$RES_WRITE" "$RES_FEE" "$id" deployment "$id"
}

# The vault must emit exactly the expected SEP-41 mint or burn and the SEP-56
# deposit or withdraw, in that order, in the transaction of `tx_label`.
assert_vault_events() {
    local label="$1" tx_label="$2" expected="$3" hash
    hash=$(extract_signing_hash "$LOG_DIR/$tx_label.err")
    if ! python3 - "$INTEG_DIR" "$LOG_DIR/$hash.receipt.json" "$VAULT" "$expected" <<'PYVLTEVENTS'
import json,sys
from pathlib import Path
sys.path.insert(0,sys.argv[1])
from receipts import decode
receipt,vault,expected=json.loads(Path(sys.argv[2]).read_text()),sys.argv[3],json.loads(sys.argv[4])
def sc(v):
    kind,value=next(iter(v.items()))
    if kind=='map': return {sc(p['key']):sc(p['val']) for p in value}
    if kind in ('i128','symbol','address'): return str(value)
    raise AssertionError(f'unsupported vault event value: {kind}')
meta=decode('TransactionMeta',receipt['result']['resultMetaXdr'])
events=[e for op in meta['v4']['operations'] for e in op['events']] if 'v4' in meta else meta['v3']['soroban_meta']['events']
found=[]
for event in events:
    if event['type']!='contract' or event['contract_id']!=vault: continue
    body=event['body']['v0']
    if body['topics'][0].get('symbol') in ('mint','burn','deposit','withdraw'):
        found.append([[sc(t) for t in body['topics']],sc(body['data'])])
assert found==expected, f'{found} != {expected}'
PYVLTEVENTS
    then
        _assert_fail "$label" "vault events of $tx_label differ from SEP-41 and SEP-56"
        return 1
    fi
    record "$label" ok assert "" "" "" "" "" "exact SEP-41 and SEP-56 events"
}

deploy_vault() {
    vlt_deploy upload_vault VAULT_HASH upload xoxno_vault_e2e.wasm || return 1
    vlt_deploy deploy_vault_gate VAULT_GATE deploy xoxno_vault_gate.wasm -- --config "$(vlt_gate_config)" || return 1
    vlt_deploy deploy_vault_factory VAULT_FACTORY deploy xoxno_vault_factory.wasm -- --config "$(vlt_factory_config)" || return 1
    if [ -z "${VAULT:-}" ]; then
        local id salt
        salt=$(printf '%064x' 1)
        id=$(inv vlt_factory_deploy "$DAVE" "$VAULT_FACTORY" -- deploy_vault --deployer "$DAVE_ADDR" \
            --salt "$salt" --params "$(vlt_params)" | tr -d '"[:space:]') || return 1
        is_contract_id "$id" || { _assert_fail vlt_factory_deploy "factory returned '$id'"; return 1; }
        save_state VAULT "$id"
    fi
    verify_candidate_contract vlt_code "$VAULT" xoxno_vault "$FIXTURE_WASM_DIR/xoxno_vault_e2e.wasm"
}

flow_vault() {
    phase vault

    deploy_mock_reflector
    issue_sac SAC_VLT VLT || return 1
    trustline "$ALICE" VLT "$ADMIN_ADDR" || return 1
    mint_to "$SAC_VLT" VLT "$ALICE_ADDR" "$((10000 * VLT_UNIT))" || return 1
    set_mock_price "$SAC_VLT" "$WAD" px_init_VLT || return 1
    create_market VLT "$PRIMARY_HUB_ID" "$SAC_VLT" 7 "$(oracle_cfg_mock_single "$SAC_VLT")" \
        "$(asset_config_json 7000 7500 800)" || return 1
    deploy_vault || return 1

    # Entry. CAROL has no trustline, so the token does not authorize the account.
    local deposit=$((1000 * VLT_UNIT)) shares payer pool_before
    shares=$((deposit * VLT_SHARES_PER_UNIT))
    assert_vlt_eq vlt_asset "$SAC_VLT" query_asset || return 1
    assert_vlt_eq vlt_max_deposit_refused 0 max_deposit --receiver "$CAROL_ADDR" || return 1
    xfail vlt_deposit_zero 'Error\(Contract, #903\)' "$ALICE" "$VAULT" -- deposit --assets 0 \
        --receiver "$ALICE_ADDR" --from "$ALICE_ADDR" --operator "$ALICE_ADDR" || return 1
    xfail vlt_deposit_refused 'Error\(Contract, #907\)' "$ALICE" "$VAULT" -- deposit --assets "$deposit" \
        --receiver "$CAROL_ADDR" --from "$ALICE_ADDR" --operator "$ALICE_ADDR" || return 1
    assert_vlt_eq vlt_preview_deposit "$shares" preview_deposit --assets "$deposit" || return 1
    payer=$(balance "$SAC_VLT" "$ALICE_ADDR") || return 1
    inv vlt_deposit "$ALICE" "$VAULT" -- deposit --assets "$deposit" --receiver "$ALICE_ADDR" \
        --from "$ALICE_ADDR" --operator "$ALICE_ADDR" >/dev/null || return 1
    assert_vault_events vlt_deposit_events vlt_deposit "$(jq -nc --arg u "$ALICE_ADDR" --arg a "$deposit" --arg s "$shares" \
        '[[["mint",$u],{amount:$s}],[["deposit",$u,$u,$u],{assets:$a,shares:$s}]]')" || return 1
    assert_vlt_eq vlt_shares "$shares" balance --account "$ALICE_ADDR" || return 1
    assert_delta vlt_deposit_payer "$payer" "$(balance "$SAC_VLT" "$ALICE_ADDR")" "-$deposit" || return 1
    xfail vlt_transfer_refused 'Error\(Contract, #907\)' "$ALICE" "$VAULT" -- transfer \
        --from "$ALICE_ADDR" --to "$CAROL_ADDR" --amount 1 || return 1

    # Listing. A cap raise waits for the timelock, and the guardian can veto it.
    local supplied=$((600 * VLT_UNIT)) action vetoed
    xfail vlt_submit_unauthorized 'Error\(Contract, #901\)' "$ALICE" "$VAULT" -- submit_action \
        --caller "$ALICE_ADDR" --action "$(vlt_raise_cap "$supplied")" || return 1
    action=$(inv vlt_submit_cap "$DAVE" "$VAULT" -- submit_action --caller "$DAVE_ADDR" \
        --action "$(vlt_raise_cap "$supplied")" | tr -d '"[:space:]') || return 1
    xfail vlt_execute_early 'Error\(Contract, #918\)' "$ALICE" "$VAULT" -- execute_action --action_id "$action" || return 1
    vetoed=$(inv vlt_submit_vetoed "$DAVE" "$VAULT" -- submit_action --caller "$DAVE_ADDR" \
        --action "$(vlt_raise_cap "$((2 * supplied))")" | tr -d '"[:space:]') || return 1
    inv vlt_veto "$BOB" "$VAULT" -- veto_action --caller "$BOB_ADDR" --action_id "$vetoed" >/dev/null || return 1
    sleep "$((VLT_DELAY + 20))"
    xfail vlt_execute_vetoed 'Error\(Contract, #917\)' "$ALICE" "$VAULT" -- execute_action --action_id "$vetoed" || return 1
    inv vlt_execute_cap "$ALICE" "$VAULT" -- execute_action --action_id "$action" >/dev/null || return 1

    # Allocation to the live controller and pool. Nobody borrows VLT, so the
    # supply index is exactly RAY and every amount below is exact.
    xfail vlt_reallocate_unauthorized 'Error\(Contract, #901\)' "$BOB" "$VAULT" -- reallocate \
        --caller "$BOB_ADDR" --allocations "$(vlt_leg "$supplied")" || return 1
    pool_before=$(balance "$SAC_VLT" "$POOL") || return 1
    inv vlt_reallocate "$CAROL" "$VAULT" -- reallocate --caller "$CAROL_ADDR" \
        --allocations "$(vlt_leg "$supplied")" >/dev/null || return 1
    assert_delta vlt_supply_pool "$pool_before" "$(balance "$SAC_VLT" "$POOL")" "$supplied" || return 1
    assert_vlt_eq vlt_assets_after_supply "$deposit" total_assets || return 1
    # Nobody borrows and the vault has no fees, so both rates are zero.
    local apr
    apr=$(view vlt_apr "$VAULT" -- get_apr | jq -c '[.before_fees,.after_fees|tostring]') || return 1
    [ "$apr" = '["0","0"]' ] || { _assert_fail vlt_apr "rates are $apr"; return 1; }
    xfail vlt_reallocate_over_cap 'Error\(Contract, #913\)' "$CAROL" "$VAULT" -- reallocate \
        --caller "$CAROL_ADDR" --allocations "$(vlt_leg 1)" || return 1

    # A pause stops both directions until the owner reopens them.
    inv vlt_pause "$BOB" "$VAULT" -- set_paused --caller "$BOB_ADDR" --deposits true --withdrawals true >/dev/null || return 1
    xfail vlt_deposit_paused 'Error\(Contract, #905\)' "$ALICE" "$VAULT" -- deposit --assets "$VLT_UNIT" \
        --receiver "$ALICE_ADDR" --from "$ALICE_ADDR" --operator "$ALICE_ADDR" || return 1
    xfail vlt_withdraw_paused 'Error\(Contract, #906\)' "$ALICE" "$VAULT" -- withdraw --assets "$VLT_UNIT" \
        --receiver "$ALICE_ADDR" --owner "$ALICE_ADDR" --operator "$ALICE_ADDR" || return 1
    inv vlt_unpause "$ADMIN" "$VAULT" -- set_paused --caller "$ADMIN_ADDR" --deposits false --withdrawals false >/dev/null || return 1

    # Exit. The first withdrawal needs 300 from the pool. The second takes the
    # rest and closes the vault's account.
    local part=$((700 * VLT_UNIT)) burned rest
    burned=$((part * VLT_SHARES_PER_UNIT))
    rest=$((deposit - part))
    pool_before=$(balance "$SAC_VLT" "$POOL") || return 1
    payer=$(balance "$SAC_VLT" "$ALICE_ADDR") || return 1
    inv vlt_withdraw "$ALICE" "$VAULT" -- withdraw --assets "$part" --receiver "$ALICE_ADDR" \
        --owner "$ALICE_ADDR" --operator "$ALICE_ADDR" >/dev/null || return 1
    assert_vault_events vlt_withdraw_events vlt_withdraw "$(jq -nc --arg u "$ALICE_ADDR" --arg a "$part" --arg s "$burned" \
        '[[["burn",$u],{amount:$s}],[["withdraw",$u,$u,$u],{assets:$a,shares:$s}]]')" || return 1
    assert_delta vlt_withdraw_receiver "$payer" "$(balance "$SAC_VLT" "$ALICE_ADDR")" "$part" || return 1
    assert_delta vlt_withdraw_pool "$pool_before" "$(balance "$SAC_VLT" "$POOL")" "-$((part - deposit + supplied))" || return 1
    assert_vlt_eq vlt_max_redeem "$((shares - burned))" max_redeem --owner "$ALICE_ADDR" || return 1
    inv vlt_redeem "$ALICE" "$VAULT" -- redeem --shares "$((shares - burned))" --receiver "$ALICE_ADDR" \
        --owner "$ALICE_ADDR" --operator "$ALICE_ADDR" >/dev/null || return 1
    assert_delta vlt_redeem_receiver "$(raw_add "$payer" "$part")" "$(balance "$SAC_VLT" "$ALICE_ADDR")" "$rest" || return 1
    assert_vlt_eq vlt_supply_closed 0 total_supply || return 1
    assert_vlt_eq vlt_assets_closed 0 total_assets || return 1
    local accounts
    accounts=$(view vlt_state_closed "$VAULT" -- get_state | jq -c '.accounts') || return 1
    [ "$accounts" = '{}' ] || { _assert_fail vlt_accounts_closed "vault still tracks accounts $accounts"; return 1; }
    record vlt_accounts_closed ok assert "" "" "" "" "" "the vault closed its controller account"
}
