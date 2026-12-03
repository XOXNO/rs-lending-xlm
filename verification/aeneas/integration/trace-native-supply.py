#!/usr/bin/env python3
"""Capture actual SDK Host calls and ordered charge attempts for Pool and linked Controller Supply."""

import argparse
import hashlib
import os
import pathlib
import re
import shutil
import subprocess
import tarfile
import tempfile
import tomllib

ROOT = pathlib.Path(__file__).resolve().parents[3]
FIXTURE = "test_pool_mutation_renews_instance_and_market_ttls"
CEILING_FIXTURE = "test_supply_rolls_back_accrual_ceiling_event"


def replace_once(path, old, new):
    contents = path.read_text()
    if contents.count(old) != 1:
        raise RuntimeError(f"instrumentation site changed in {path}")
    path.write_text(contents.replace(old, new))


def instrument_charges_and_host_calls(host):
    budget = host / "src/budget.rs"
    replace_once(budget, """        let tracker = self
            .tracker
            .cost_trackers
            .get_mut(ty as usize)""", """        let shadow = self.is_in_shadow_mode;
        let result = (|| {
        let tracker = self
            .tracker
            .cost_trackers
            .get_mut(ty as usize)""")
    replace_once(budget, """        self.mem_bytes
            .check_budget_limit(IsShadowMode(self.is_in_shadow_mode))
    }

    fn get_wasmi_fuel_remaining""", """        self.mem_bytes
            .check_budget_limit(IsShadowMode(self.is_in_shadow_mode))
        })();
        eprintln!("SUPPLY_TRACE charge {} {} {:?} {} {:?}",
            ty as u32, iterations, input, shadow, result.as_ref().map_err(|err| err.error));
        result
    }

    fn get_wasmi_fuel_remaining""")
    trace = host / "src/host.rs"
    replace_once(trace, "            Ok(hook) => hook.is_some(),",
                 "            Ok(_) => true,")
    replace_once(trace, "        match &*self.try_borrow_trace_hook()? {",
                 '        eprintln!("SUPPLY_TRACE host {:?}", event);\n'
                 "        match &*self.try_borrow_trace_hook()? {")


def instrument_ceiling_fixture(work):
    fixture = work / "contracts/pool/tests/flows.rs"
    replace_once(fixture, """    t.advance_time(20 * MILLISECONDS_PER_YEAR / MS_PER_SECOND);
    let before = t.env.to_ledger_snapshot().ledger_entries;
    let rejected = t.client().try_supply(&t.sup(0, 1));""", """    t.advance_time(20 * MILLISECONDS_PER_YEAR / MS_PER_SECOND);
    let wasm = std::fs::read(std::env::var("LENDING_CEILING_WASM").unwrap()).unwrap();
    let hash = t.env.deployer().upload_contract_wasm(Bytes::from_slice(&t.env, &wasm));
    t.env.as_contract(&t.pool, || {
        t.env.deployer().update_current_contract(soroban_sdk::ContractExecutable::Wasm(hash));
    });
    let before = t.env.to_ledger_snapshot().ledger_entries;
    let pool_address = soroban_sdk::xdr::ScAddress::from(&t.pool);
    let (_, (instance, _)) = before.iter().find(|(key, _)| {
        matches!(key.as_ref(), soroban_sdk::xdr::LedgerKey::ContractData(data)
            if data.contract == pool_address && data.key == ScVal::LedgerKeyContractInstance)
    }).expect("Pool contract-instance row");
    let bytes = soroban_sdk::xdr::WriteXdr::to_xdr(instance.as_ref(), soroban_sdk::xdr::Limits::none()).unwrap();
    let hex: std::string::String = bytes.iter().map(|b| std::format!("{b:02x}")).collect();
    std::eprintln!("SUPPLY_TRACE xdr pool-instance {hex}");
    std::eprintln!("CEILING_BEGIN");
    let rejected = t.client().try_supply(&t.sup(0, 1));
    std::eprintln!("CEILING_END");""")


def ordered_normal_host_charges(segment):
    rows = []
    for row in segment.splitlines():
        if not row.startswith("SUPPLY_TRACE charge "):
            continue
        charge = row.removeprefix("SUPPLY_TRACE charge ")
        if charge.startswith("0 "):
            continue  # Guest instruction fuel depends on the compiled artifact.
        if not re.fullmatch(r"\d+ 1 (None|Some\(\d+\)) false Ok\(\(\)\)", charge):
            raise RuntimeError(f"unexpected normal Host charge: {charge}")
        rows.append(f"charge {charge}")
    if not rows:
        raise RuntimeError("missing normal Host charges")
    return rows


def extract_ceiling(log):
    _, inside = log.split("\nCEILING_BEGIN\n")
    invocation, _ = inside.split("\nCEILING_END\n")
    returned = 'SUPPLY_TRACE host TraceEvent::EnvRet("contract_event", Ok(Void))'
    before_return, _ = invocation.split(returned)
    start = 'SUPPLY_TRACE host TraceEvent::EnvCall("symbol_new_from_linear_memory",'
    prefix, found, event = before_return.rpartition(start)
    if not found or 'EnvCall("contract_event",' in prefix:
        raise RuntimeError("could not isolate ceiling event publication")
    calls = re.findall(r'TraceEvent::EnvCall\("([^"]+)"', found + event)
    if calls != ["symbol_new_from_linear_memory", "vec_new_from_linear_memory",
                 "map_new_from_linear_memory", "contract_event", "bytes_new_from_slice"]:
        raise RuntimeError(f"ceiling event Host calls changed: {calls}")
    before_auth, _, _ = invocation.partition('SUPPLY_TRACE host TraceEvent::EnvCall("require_auth",')
    _, owner_start, owner = before_auth.rpartition('SUPPLY_TRACE host TraceEvent::EnvCall("vec_new_from_linear_memory",')
    owner_calls = re.findall(r'TraceEvent::EnvCall\("([^"]+)"', owner_start + owner)
    if owner_calls != ["vec_new_from_linear_memory", "has_contract_data", "obj_cmp", "get_contract_data", "obj_cmp"]:
        raise RuntimeError(f"Pool Owner Host calls changed: {owner_calls}")
    pool_instance, = re.findall(r"^SUPPLY_TRACE xdr pool-instance ([0-9a-f]+)$", log, re.MULTILINE)
    return {"pool-owner": [f"xdr pool-instance {pool_instance}", *ordered_normal_host_charges(owner)],
            "ceiling-event": ordered_normal_host_charges(event)}


def extract_pool_owner_authorization(traces):
    result = {}
    for label, rows in traces.items():
        [child] = (i for i, row in enumerate(rows) if
                   row.startswith('host TraceEvent::EnvCall("call",') and 'Symbol(supply)' in row)
        frame = "\n".join(rows[child:])
        _, start, rest = frame.partition('host TraceEvent::EnvCall("require_auth",')
        authorization, end, _ = rest.partition('host TraceEvent::EnvRet("require_auth", Ok(Void))')
        calls = re.findall(r'TraceEvent::EnvCall\("([^"]+)"', start + authorization)
        if not end or calls != ["require_auth", "obj_cmp"] or 'TraceEvent::EnvRet("obj_cmp", Ok(0))' not in authorization:
            raise RuntimeError(f"{label}: expected direct Controller authorization of the Pool child")
        result[label] = ordered_normal_host_charges("\n".join(
            f"SUPPLY_TRACE {row}" for row in authorization.splitlines()))
    return result


def instrument_executable_ttl(host):
    replace_once(host / "src/host/metered_map.rs",
                 "    pub fn iter(&self, ctx: &Ctx) -> Result<impl Iterator<Item = &(K, V)>, HostError> {",
                 """    pub(crate) fn supply_trace_rows(&self) -> impl Iterator<Item = &(K, V)> {
        self.map.iter()
    }

    pub fn iter(&self, ctx: &Ctx) -> Result<impl Iterator<Item = &(K, V)>, HostError> {""")
    replace_once(host / "src/storage.rs", '        let _span = tracy_span!("extend key");',
                 """        let _span = tracy_span!("extend key");
        if matches!(key.as_ref(), LedgerKey::ContractCode(_)) ||
            matches!(key.as_ref(), LedgerKey::ContractData(d) if d.key == ScVal::LedgerKeyContractInstance)
        {
            crate::host::supply_trace_xdr("executable-ttl-key", key.as_ref());
            eprintln!("SUPPLY_TRACE executable-ttl-enforcing {}", matches!(self.mode, FootprintMode::Enforcing));
            let _ = host.with_ledger_info(|li| {
                eprintln!("SUPPLY_TRACE executable-ttl-clock {} {}", li.sequence_number, li.max_entry_ttl);
                Ok(())
            });
            for (key, access) in self.footprint.0.supply_trace_rows() {
                crate::host::supply_trace_xdr("executable-ttl-footprint", key.as_ref());
                eprintln!("SUPPLY_TRACE executable-ttl-access {}", *access == AccessType::ReadWrite);
            }
            for (key, entry) in self.map.supply_trace_rows() {
                crate::host::supply_trace_xdr("executable-ttl-ledger", key.as_ref());
                eprintln!("SUPPLY_TRACE executable-ttl-live {} {:?}", entry.is_some(), entry.as_ref().and_then(|e| e.1));
            }
        }""")
    replace_once(host / "src/storage.rs", """        #[cfg(any(test, feature = "recording_mode"))]
        self.handle_maybe_expired_entry(key, host)?;

        // Extending deleted/non-existing/out-of-footprint entries""", """        #[cfg(any(test, feature = "recording_mode"))]
        {
            eprintln!("SUPPLY_TRACE executable-ttl-test-precheck begin");
            self.handle_maybe_expired_entry(key, host)?;
            eprintln!("SUPPLY_TRACE executable-ttl-test-precheck end");
        }

        // Extending deleted/non-existing/out-of-footprint entries""")
    replace_once(host / "src/host/data_helper.rs", "        self.extract_contract_instance_from_ledger_entry(&entry)",
                 """        crate::host::supply_trace_xdr("executable-ttl-instance", entry.as_ref());
        self.extract_contract_instance_from_ledger_entry(&entry)""")


def extract_pool_executable_ttl(traces):
    result = {}
    for label, rows in traces.items():
        [child] = (i for i, row in enumerate(rows) if
                   row.startswith('host TraceEvent::EnvCall("call",') and 'Symbol(supply)' in row)
        frame = "\n".join(rows[child:])
        _, start, rest = frame.partition('host TraceEvent::EnvCall("extend_current_contract_instance_and_code_ttl",')
        renewal, end, _ = rest.partition('host TraceEvent::EnvRet("extend_current_contract_instance_and_code_ttl", Ok(Void))')
        if not start or not end or renewal.count("xdr executable-ttl-key ") != 2:
            raise RuntimeError(f"{label}: expected a combined Wasm executable renewal")
        result[label] = [row for row in rows if row.startswith("xdr storage-clock ")]
        result[label].extend(row for row in renewal.splitlines()
                             if row.startswith(("xdr executable-ttl-", "executable-ttl-")))
        production = re.sub(r'^executable-ttl-test-precheck begin\n.*?^executable-ttl-test-precheck end\n',
                            '', renewal, flags=re.MULTILINE | re.DOTALL)
        result[label].extend(ordered_normal_host_charges("\n".join(
            f"SUPPLY_TRACE {row}" for row in production.splitlines())))
    return result


def instrument(host, work, signed):
    instrument_charges_and_host_calls(host)
    budget = host / "src/budget.rs"
    trace = host / "src/host.rs"
    trace.write_text(trace.read_text() + """
pub(crate) fn supply_trace_xdr(label: &str, value: &impl crate::xdr::WriteXdr) {
    let bytes = value.to_xdr(crate::xdr::Limits::none()).expect("fixture XDR");
    let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
    eprintln!("SUPPLY_TRACE xdr {label} {hex}");
}
""")
    replace_once(trace, "                    LedgerEntryData::ContractData(e) => Ok(self.to_valid_host_val(&e.val)?),",
                 """                    LedgerEntryData::ContractData(e) => {
                        supply_trace_xdr("read-key", &e.key);
                        supply_trace_xdr("read-value", &e.val);
                        Ok(self.to_valid_host_val(&e.val)?)
                    },""")
    replace_once(trace, "        self.with_ledger_info(|li| Ok(U64Val::try_from_val(self, &li.timestamp)?))",
                 """        self.with_ledger_info(|li| {
            eprintln!("SUPPLY_TRACE timestamp {}", li.timestamp);
            Ok(U64Val::try_from_val(self, &li.timestamp)?)
        })""")
    storage = host / "src/host/data_helper.rs"
    replace_once(storage, "                    entry.val = self.from_host_val(v)?;",
                 """                    eprintln!("SUPPLY_TRACE replacement-conversion-begin");
                    entry.val = self.from_host_val(v)?;
                    crate::host::supply_trace_xdr("write-key", &entry.key);
                    crate::host::supply_trace_xdr("write-value", &entry.val);""")
    events = host / "src/events/internal.rs"
    replace_once(events, "        let data = host.from_host_val(self.data)?;",
                 """        let data = host.from_host_val(self.data)?;
        for topic in topics.iter() {
            crate::host::supply_trace_xdr("event-topic", topic);
        }
        crate::host::supply_trace_xdr("event-data", &data);""")
    dimension = host / "src/budget/dimension.rs"
    replace_once(dimension, "        let amount = cm.evaluate(iterations, input)?;",
                 """        let (constant, linear) = (cm.const_term, cm.lin_term.0);
        let amount = cm.evaluate(iterations, input)?;
        let (limit, before, peak) = if is_shadow.0 {
            (self.shadow_limit, self.shadow_net_count, self.shadow_net_count)
        } else {
            (self.limit, self.net_count, self.peak_count)
        };""")
    replace_once(dimension, """        Ok(amount)
    }""", """        let (after, after_peak) = if is_shadow.0 {
            (self.shadow_net_count, self.shadow_net_count)
        } else {
            (self.net_count, self.peak_count)
        };
        let input = input.map_or("-".to_owned(), |n| n.to_string());
        eprintln!("SUPPLY_TRACE dimension {} {} {} {} {} {} {input} {limit} {before} {peak} {amount} {after} {after_peak}",
            ty as u32, u8::from(_is_cpu.0), u8::from(is_shadow.0), constant, linear, iterations);
        Ok(amount)
    }""")
    replace_once(budget, '        self.0.try_borrow_mut_or_err()?.mem_bytes.refund(amount);',
                 """        let mut budget = self.0.try_borrow_mut_or_err()?;
        let memory = &mut budget.mem_bytes;
        let before = memory.net_count;
        memory.refund(amount);
        eprintln!("SUPPLY_TRACE refund {amount} {before} {} {}", memory.net_count, memory.peak_count);""")
    replace_once(host / "src/budget/util.rs", "            b.cpu_insns.reset_count();",
                 '            eprintln!("SUPPLY_TRACE reset");\n            b.cpu_insns.reset_count();')
    if signed:
        instrument_frame_memory(host)
        auth = host / "src/auth.rs"
        replace_once(auth, """        let sc_addr = host.scaddress_from_address(self.address)?;
        // TODO: there should also be a mode where a dummy payload is used""",
                     """        eprintln!("SUPPLY_TRACE auth-payload-begin");
        let sc_addr = host.scaddress_from_address(self.address)?;
        // TODO: there should also be a mode where a dummy payload is used""")
        replace_once(auth, "        host.metered_hash_xdr(&payload_preimage)",
                     """        let digest = host.metered_hash_xdr(&payload_preimage)?;
        let hex: String = digest.iter().map(|b| format!("{b:02x}")).collect();
        eprintln!("SUPPLY_TRACE auth-digest {hex}");
        Ok(digest)""")
        replace_once(auth, """            storage.put(
                &nonce_key,
                &Rc::metered_new(entry, self)?,
                Some(live_until_ledger),
                self,
                None,
            )
""", """            storage.put(
                &nonce_key,
                &Rc::metered_new(entry, self)?,
                Some(live_until_ledger),
                self,
                None,
            )?;
            eprintln!("SUPPLY_TRACE nonce-put {nonce} {live_until_ledger}");
            Ok(())
""")
        return
    fixture = work / "contracts/pool/tests/flows.rs"
    for label, call in [
        ("rejected", "let rejected = t.client().try_supply(&twice(t.sup(0, 10_000_000_000)));"),
        ("accepted", "t.client().supply(&t.sup(0, 10_000_000_000));"),
    ]:
        replace_once(fixture, "    " + call,
                     f'    std::eprintln!("SUPPLY_TRACE begin {label}");\n'
                     f'    {call}\n    std::eprintln!("SUPPLY_TRACE end {label}");')
    # Cut CPU after the accepted fixture's storage write and before its event.
    # Only the temporary fixture uses this artificial resource limit.
    replace_once(fixture, '    std::eprintln!("SUPPLY_TRACE begin accepted");',
                 """    let budget_entries = t.sup(0, 10_000_000_000);
    t.env.mock_auths(&[soroban_sdk::testutils::MockAuth {
        address: &t.admin,
        invoke: &soroban_sdk::testutils::MockAuthInvoke {
            contract: &t.pool,
            fn_name: "supply",
            args: (budget_entries.clone(),).into_val(&t.env),
            sub_invokes: &[],
        },
    }]);
    t.env.cost_estimate().budget().reset_limits(259_000, 41_943_040);
    std::eprintln!("SUPPLY_TRACE begin exhausted");
    let exhausted = std::panic::catch_unwind(std::panic::AssertUnwindSafe(
        || t.client().try_supply(&budget_entries),
    ));
    std::eprintln!("SUPPLY_TRACE end exhausted");
    t.env.cost_estimate().budget().reset_default();
    assert!(matches!(exhausted, Err(_) | Ok(Err(_))), "native Supply must fail");
    assert_eq!(count_topic(&t.env.events().all(), "market", "batch_state_update"), 0);
    assert_eq!(remaining_ttls(), before_ttls);
    assert_pool_state_eq(&t.state_snapshot(), &before);
    t.env.mock_all_auths();
    std::eprintln!("SUPPLY_TRACE begin accepted");""")


def instrument_sac_receipts(host):
    sac = host / "src/builtin_contracts/stellar_asset_contract/contract.rs"
    replace_once(sac, """        read_balance(e, addr)
    }""", """        let balance = read_balance(e, addr)?;
        eprintln!("SUPPLY_TRACE sac-balance {balance}");
        Ok(balance)
    }""")


ISOLATION = "enforcing-controller-isolation"
WARM_CONTROLLER = "enforcing-controller-warm-writeback"
WARM_WRITE_CUT = f"{WARM_CONTROLLER}-cut"
WARM_ACCOUNT_READ_CUT = f"{WARM_CONTROLLER}-account-read-cut"
WARM_USAGE_READ_CUT = f"{WARM_CONTROLLER}-usage-read-cut"
WARM_USAGE_TTL_CUT = f"{WARM_CONTROLLER}-usage-ttl-cut"
WARM_META_TTL_CUT = f"{WARM_CONTROLLER}-meta-ttl-cut"
WARM_MANAGER_TTL_CUT = f"{WARM_CONTROLLER}-manager-ttl-cut"
WARM_GRANT_TTL_CUT = f"{WARM_CONTROLLER}-grant-ttl-cut"
WARM_NFT_OWNER_TTL_CUT = f"{WARM_CONTROLLER}-nft-owner-ttl-cut"
WARM_NFT_GROWTH_CUT = f"{WARM_CONTROLLER}-nft-growth"
WARM_NFT_CODE_CUT = f"{WARM_CONTROLLER}-nft-code-deser-cut"
WARM_NFT_INSTANCE_CUT = f"{WARM_CONTROLLER}-nft-instance-deser-cut"
WARM_NFT_PROTOCOL_REJECTION = f"{WARM_CONTROLLER}-nft-protocol-rejection"
WARM_NFT_RESUMED_DISPATCH_CUT = f"{WARM_NFT_PROTOCOL_REJECTION}-dispatch-cut"
WARM_NFT_RESUMED_FUEL_CUT = f"{WARM_NFT_PROTOCOL_REJECTION}-fuel-cut"
WARM_NFT_OWNER_FAILURES = tuple(f"{WARM_CONTROLLER}-nft-owner-{kind}" for kind in ("missing", "malformed"))
ISOLATION_CUTS = (f"{ISOLATION}-params-cut", f"{ISOLATION}-state-cut")
POOL_WRITE_CUT = f"{ISOLATION}-pool-write-cut"
POOL_EVENT_CUT = f"{ISOLATION}-pool-event-cut"
CONTROLLER_CONVERSION_CUT = f"{ISOLATION}-controller-conversion-cut"
CONTROLLER_WRITE_CUT = f"{ISOLATION}-controller-write-cut"
CONTROLLER_EVENT_CUT = f"{ISOLATION}-controller-event-cut"


def val_deser_limits(rows):
    def reached(dimension):
        charge, = (row.split() for row in rows if row.startswith(f"dimension 7 {dimension} 0 "))
        limit, before, after = map(int, (charge[8], charge[9], charge[12]))
        if not 0 <= before < after <= limit < 2**64:
            raise RuntimeError("invalid normal ValDeser counters in baseline")
        return limit, after - 1

    cpu_limit, cpu_cut = reached(1)
    mem_limit, mem_cut = reached(0)
    return cpu_limit, cpu_cut, mem_limit, mem_cut


def controller_read_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    _, child = (i for i in range(start, stop) if rows[i] == "dispatch supply")
    returned = next(i for i in range(child, stop) if rows[i].startswith('host TraceEvent::EnvRet("call"'))
    cuts = []
    for first, last, tag, length, expected_reads, label in [
        (start, child, b"SupplyPositions", 2, 1, WARM_ACCOUNT_READ_CUT),
        (returned, stop, b"SpokeUsage", 3, 2, WARM_USAGE_READ_CUT),
    ]:
        prefix = ("0000001000000001" + length.to_bytes(4, "big").hex() + "0000000f"
                  + (len(tag).to_bytes(4, "big") + tag).hex())
        reads = [i for i in range(first, last) if rows[i].startswith(f"xdr cold-read-key {prefix}")]
        if len(reads) != expected_reads:
            raise RuntimeError(f"unexpected cold Controller reads for {tag!r}")
        read = reads[0]
        done = rows.index("lazy-read-decoded", read + 1, last)
        _, cpu_cut, memory_limit, _ = val_deser_limits(rows[read:done])
        cuts.append((label, cpu_cut, memory_limit))
    return tuple(cuts)


def controller_read_ttl_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    _, child = (i for i in range(start, stop) if rows[i] == "dispatch supply")
    returned = next(i for i in range(child, stop) if rows[i].startswith('host TraceEvent::EnvRet("call"'))
    owner = rows.index("dispatch owner_of", start + 1, child)
    cuts = []
    for lower, upper, ttl, label in [
        (start, owner, 2073600, WARM_META_TTL_CUT),
        (returned, stop, 3110400, WARM_USAGE_TTL_CUT),
    ]:
        first = next(i for i in range(lower, upper)
                     if rows[i].startswith('host TraceEvent::EnvCall("extend_contract_data_ttl",'))
        if not rows[first].endswith(f"Persistent, U32(518400), U32({ttl})])"):
            raise RuntimeError(f"unexpected Controller renewal for {label}")
        end = rows.index('host TraceEvent::EnvRet("extend_contract_data_ttl", Ok(Void))', first + 1, upper)
        cuts.append(import_cpu_limit(rows[first:end], "extend_contract_data_ttl", label))
    return tuple(cuts)


def controller_delegate_ttl_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    _, child = (i for i in range(start, stop) if rows[i] == "dispatch supply")
    owner = rows.index("dispatch owner_of", start + 1, child)
    cuts = []
    for tag, ttl, label in [
        (b"PositionManager", 3110400, WARM_MANAGER_TTL_CUT),
        (b"Delegates", 2073600, WARM_GRANT_TTL_CUT),
    ]:
        prefix = "0000001000000001000000020000000f" + (len(tag).to_bytes(4, "big") + tag).hex()
        read, = (i for i in range(owner, child) if rows[i].startswith(f"xdr cold-read-key {prefix}"))
        first = next(i for i in range(read, child)
                     if rows[i].startswith('host TraceEvent::EnvCall("extend_contract_data_ttl",'))
        if not rows[first].endswith(f"Persistent, U32(518400), U32({ttl})])"):
            raise RuntimeError(f"unexpected Controller renewal for {label}")
        end = rows.index('host TraceEvent::EnvRet("extend_contract_data_ttl", Ok(Void))', first + 1, child)
        cuts.append(import_cpu_limit(rows[first:end], "extend_contract_data_ttl", label))
    return tuple(cuts)


def nft_owner_ttl_cut(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    owner = rows.index("dispatch owner_of", start + 1, stop)
    reply = next(i for i in range(owner, stop) if rows[i].startswith('host TraceEvent::EnvRet("try_call"'))
    first, = (i for i in range(owner, reply)
              if rows[i].startswith('host TraceEvent::EnvCall("extend_contract_data_ttl",'))
    if not rows[first].endswith("Persistent, U32(501120), U32(518400)])"):
        raise RuntimeError("unexpected NFT owner renewal window")
    renewed = rows.index('host TraceEvent::EnvRet("extend_contract_data_ttl", Ok(Void))', first + 1, reply)
    return import_cpu_limit(rows[first:renewed], "extend_contract_data_ttl", WARM_NFT_OWNER_TTL_CUT)


def nft_growth_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    owner = rows.index("dispatch owner_of", start + 1, stop)
    entered = next(i for i in range(owner, stop) if rows[i].startswith("frame-push "))
    request, = (i for i in range(owner, entered) if rows[i].startswith("memory-growth "))
    _, current, desired, _, remaining = rows[request].split()
    delta = max(0, int(desired) - int(current))
    cpu, memory, charge, attributed, result = rows[request + 1:request + 6]
    cpu, memory = cpu.split(), memory.split()
    if (cpu[:4] != ["dimension", "1", "1", "0"] or memory[:4] != ["dimension", "1", "0", "0"]
            or cpu[6:8] != ["1", str(delta)] or memory[6:8] != cpu[6:8]
            or charge != f"charge 1 1 Some({delta}) false Ok(())"
            or attributed != f"frame-grow {memory[11]}" or result != "memory-growth-end Ok(true)"):
        raise RuntimeError("expected a successful normal MemAlloc with NFT frame attribution")
    cpu_limit, cpu_before, cpu_after = (int(cpu[i]) for i in (8, 9, 12))
    mem_limit, mem_before, mem_after = (int(memory[i]) for i in (8, 9, 12))
    threshold = mem_before + delta
    if not (cpu_before < cpu_after <= cpu_limit and 0 < delta and
            mem_limit - mem_before == int(remaining) and threshold < mem_after <= mem_limit):
        raise RuntimeError("NFT growth baseline does not distinguish raw size and metered cost")
    return (
        (f"{WARM_NFT_GROWTH_CUT}-guard-cut", cpu_limit, threshold - 1),
        (f"{WARM_NFT_GROWTH_CUT}-cpu-cut", cpu_after - 1, mem_limit),
        (f"{WARM_NFT_GROWTH_CUT}-memory-cut", cpu_limit, threshold),
    )


def nft_import_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    owner = rows.index("dispatch owner_of", start + 1, stop)
    growth = next(i for i in range(owner, stop) if rows[i].startswith("memory-growth "))
    first, second = (i for i in range(owner, growth) if rows[i] == "vm-imports begin")
    cuts = []
    for phase, begin in (("register", first), ("protocol", second)):
        end = rows.index("vm-imports end Ok(())", begin + 1, growth)
        dimensions = [row.split() for row in rows[begin:end] if row.startswith("dimension ")]
        cpu = [row for row in dimensions if row[2:4] == ["1", "0"]]
        memory_limit, = {int(row[8]) for row in dimensions if row[2:4] == ["0", "0"]}
        if [row[1] for row in cpu] != ["2", "1", "2"]:
            raise RuntimeError(f"unexpected NFT {phase} import charge order")
        for index, row in enumerate(cpu):
            if not int(row[9]) < int(row[12]) <= int(row[8]):
                raise RuntimeError(f"cannot cut NFT {phase} import charge {index + 1}")
            cuts.append((f"{WARM_CONTROLLER}-nft-import-{phase}-{index + 1}-cut",
                         int(row[12]) - 1, memory_limit))
    return tuple(cuts)


def nft_resumed_dispatch_cut(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_NFT_PROTOCOL_REJECTION}")
    stop = rows.index(f"end {WARM_NFT_PROTOCOL_REJECTION}", start + 1)
    resumed = rows.index("import-fuel-reset fail_with_error", start + 1, stop)
    returned = next(i for i in range(resumed, stop)
                    if rows[i].startswith('host TraceEvent::EnvRet("fail_with_error"'))
    return import_cpu_limit(rows[resumed:returned], "fail_with_error",
                            WARM_NFT_RESUMED_DISPATCH_CUT, ("4", "-"))


def nft_resumed_fuel_cuts(baseline):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_NFT_PROTOCOL_REJECTION}")
    stop = rows.index(f"end {WARM_NFT_PROTOCOL_REJECTION}", start + 1)
    resumed = next(i for i in range(start, stop)
                   if rows[i].startswith("import-success-refill try_call "))
    settled = rows.index("import-fuel-reset fail_with_error", resumed + 1, stop)
    window = rows[resumed:settled]
    legacy = import_cpu_limit(window, "resumed Wasmi fuel", WARM_NFT_RESUMED_FUEL_CUT)
    probes = [row.split() for row in window if row.startswith("vm-fuel-block ")]
    if not probes:
        return (legacy,)
    cpu, = (row.split() for row in window if row.startswith("dimension 0 1 0 "))
    cpu_before = int(cpu[9])
    unit_cost = max(1, int(cpu[4]))
    required = 0
    cuts = []
    for _, _, delta, total, remaining, accepted in probes:
        if accepted != "true":
            raise RuntimeError("resumed Wasmi baseline contains a rejected fuel block")
        frontier = int(total) - int(remaining) + int(delta)
        if frontier > required:
            required = frontier
            cuts.append((f"{WARM_NFT_RESUMED_FUEL_CUT}-{len(cuts) + 1}",
                         cpu_before + unit_cost * required - 1, legacy[2]))
    if not cuts or cuts[-1][1] > legacy[1]:
        raise RuntimeError("resumed Wasmi baseline has an inconsistent fuel threshold")
    return tuple(cuts)


def nft_ledger_deser_cut(baseline, part, label):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {WARM_CONTROLLER}")
    stop = rows.index(f"end {WARM_CONTROLLER}", start + 1)
    owner = rows.index("dispatch owner_of", start + 1, stop)
    key = next(i for i in range(owner, stop) if rows[i].startswith(f"xdr vm-{part}-key "))
    row = next(i for i in range(key, stop) if rows[i].startswith(f"xdr vm-{part}-row "))
    size = len(bytes.fromhex(rows[row].split()[2]))
    deser, = (i for i in range(key, row) if rows[i] == f"charge 7 1 Some({size}) false Ok(())")
    return import_cpu_limit(rows[key + 1:deser + 1], f"NFT {part} ValDeser",
                            label, ("7", str(size)))


def isolation_deser_limits(baseline, include_memory=False):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {ISOLATION}")
    stop = rows.index(f"end {ISOLATION}", start + 1)
    calls = [i for i in range(start, stop) if rows[i] == "dispatch get_sync_data"]
    if len(calls) != 2:
        raise RuntimeError("expected two isolation calls in the successful baseline")
    stop = next(i for i in range(calls[1], stop)
                if rows[i].startswith('host TraceEvent::EnvRet("call"'))
    second_market = rows[calls[1]:stop]
    limits = []
    for label, tag in zip(ISOLATION_CUTS, (b"Params", b"State"), strict=True):
        # A present ScVec of two values whose first item is a symbol.
        encoded_tag = "0000001000000001000000020000000f" + (len(tag).to_bytes(4, "big") + tag).hex()
        start, = (i for i, row in enumerate(second_market)
                  if row.startswith(f"xdr cold-read-key {encoded_tag}"))
        stop = second_market.index("lazy-read-decoded", start + 1)
        cpu_limit, cpu_cut, mem_limit, mem_cut = val_deser_limits(second_market[start:stop])
        limits.append((label, cpu_cut, mem_limit))
        if include_memory:
            limits.append((label.replace("-cut", "-memory-cut"), cpu_limit, mem_cut))
    return tuple(limits)


def supply_stage_cpu_limit(baseline, function, count, label, last_charge=None, *,
                           controller=False, stop_marker=None, scope=ISOLATION):
    rows = baseline.read_text().splitlines()
    start = rows.index(f"begin {scope}")
    stop = rows.index(f"end {scope}", start + 1)
    _, child = (i for i in range(start, stop) if rows[i] == "dispatch supply")
    returned = next(i for i in range(child, stop) if rows[i].startswith('host TraceEvent::EnvRet("call"'))
    first, last = (returned + 1, stop) if controller else (child, returned)
    calls = [i for i in range(first, last)
             if rows[i].startswith(f'host TraceEvent::EnvCall("{function}",')]
    if len(calls) != count:
        raise RuntimeError(f"expected {count} calls to {function} in {label}")
    end = rows.index(f'host TraceEvent::EnvRet("{function}", Ok(Void))', calls[-1], last)
    if stop_marker is not None:
        end = next(i for i in range(calls[-1], end) if rows[i].startswith(stop_marker))
    return import_cpu_limit(rows[calls[-1]:end], function, label, last_charge)


def import_cpu_limit(rows, function, label, last_charge=None):
    dimensions = [line.split() for line in rows if line.startswith("dimension ")]
    cpu = [row for row in dimensions if row[2:4] == ["1", "0"] and int(row[9]) < int(row[12])]
    memory_limits = {int(row[8]) for row in dimensions if row[2:4] == ["0", "0"]}
    if not cpu or len(memory_limits) != 1 or (last_charge and (cpu[-1][1], cpu[-1][7]) != last_charge):
        raise RuntimeError(f"unexpected charge at the end of {function}")
    limit, consumed = map(int, (cpu[-1][8], cpu[-1][12]))
    if not 0 < consumed <= limit < 2**64:
        raise RuntimeError(f"invalid normal CPU counters in {function}")
    return label, consumed - 1, memory_limits.pop()


def instrument_vm_setup(host):
    module = host / "src/vm/parsed_module.rs"
    replace_once(module, """        Self::check_max_args(context, &module)?;
        let interface_version = Self::check_meta_section(context, curr_ledger_protocol, &module)?;""",
                 """        eprintln!("SUPPLY_TRACE vm-module-ledger {curr_ledger_protocol}");
        let exports = Self::check_max_args(context, &module);
        if let Err(error) = &exports {
            eprintln!("SUPPLY_TRACE vm-module-rejected exports {:?}", error.error);
        }
        exports?;
        let metadata = Self::check_meta_section(context, curr_ledger_protocol, &module);
        match &metadata {
            Ok(_) => eprintln!("SUPPLY_TRACE vm-module-accepted"),
            Err(error) => eprintln!("SUPPLY_TRACE vm-module-rejected metadata {:?}", error.error),
        }
        let interface_version = metadata?;""")
    replace_once(module, "                    if f.results().len() > Vm::MAX_VM_ARGS {",
                 """                    eprintln!("SUPPLY_TRACE vm-module-export {} {}", f.params().len(), f.results().len());
                    if f.results().len() > Vm::MAX_VM_ARGS {""")
    replace_once(module, """                let ScEnvMetaEntry::ScEnvMetaKindInterfaceVersion(v) =
                    context.map_err(env_meta_entry)?;""",
                 """                match &env_meta_entry {
                    Ok(ScEnvMetaEntry::ScEnvMetaKindInterfaceVersion(v)) =>
                        eprintln!("SUPPLY_TRACE vm-module-meta decoded {} {}", v.protocol, v.pre_release),
                    Err(crate::xdr::Error::DepthLimitExceeded | crate::xdr::Error::LengthLimitExceeded) =>
                        eprintln!("SUPPLY_TRACE vm-module-meta xdr-limit"),
                    Err(_) => eprintln!("SUPPLY_TRACE vm-module-meta invalid-xdr"),
                }
                let ScEnvMetaEntry::ScEnvMetaKindInterfaceVersion(v) =
                    context.map_err(env_meta_entry)?;""")
    for reason, message in (("missing-entry", "contract missing environment interface version"),
                            ("missing-section", "contract missing metadata section")):
        source = module.read_text()
        pattern = rf'(?m)^( +)Err\(context.error\(\n( +)\(ScErrorType::WasmVm, ScErrorCode::InvalidInput\).into\(\),\n( +)"{message}",'
        def metadata_error(match):
            return (f'{match[1]}eprintln!("SUPPLY_TRACE vm-module-meta {reason}");\n' + match[0])
        instrumented, count = re.subn(pattern, metadata_error, source)
        if count != 1:
            raise RuntimeError(f"VM metadata error site changed: {reason}")
        module.write_text(instrumented)
    replace_once(module, "        const SYM_LEN_LIMIT: usize = 10;",
                 """        const SYM_LEN_LIMIT: usize = 10;
        eprintln!("SUPPLY_TRACE vm-imports begin");""")
    replace_once(module, "                if i.ty().func().is_some() {",
                 """                let is_function = i.ty().func().is_some();
                let hex = |name: &str| {
                    if name.is_empty() { return "-".to_owned(); }
                    name.bytes().map(|byte| format!("{byte:02x}")).collect::<Vec<_>>().join("")
                };
                let signature = i.ty().func().map_or_else(|| "-".to_owned(), |ty| {
                    use wasmi::core::ValueType::I64;
                    format!("{}:{}:{}", ty.params().len(),
                        u8::from(ty.params().iter().all(|ty| *ty == I64)),
                        u8::from(ty.results() == &[I64]))
                });
                eprintln!("SUPPLY_TRACE vm-import {} {} {} {signature}", u8::from(is_function),
                    hex(i.module()), hex(i.name()));
                if is_function {""")
    replace_once(module, "        Vec::<(&str, &str)>::charge_bulk_init_cpy(symbols.len() as u64, host)?;",
                 """        let paid = Vec::<(&str, &str)>::charge_bulk_init_cpy(symbols.len() as u64, host);
        eprintln!("SUPPLY_TRACE vm-imports end {paid:?}");
        paid?;""")
    replace_once(module, "        self.with_import_symbols(host, |module_symbols| {",
                 """        self.with_import_symbols(host, |module_symbols| {
                let bound = |word: Option<u32>| word.map_or("-".to_owned(), |value| value.to_string());
                let rows = HOST_FUNCTIONS.iter()
                    .filter(|hf| hf.min_proto.is_some() || hf.max_proto.is_some())
                    .map(|hf| format!("{}:{}:{}:{}", hf.mod_str, hf.fn_str,
                        bound(hf.min_proto), bound(hf.max_proto)))
                    .collect::<Vec<_>>().join(" ");
                eprintln!("SUPPLY_TRACE vm-protocol-bounds {rows}");
                let abi = HOST_FUNCTIONS.iter()
                    .map(|hf| format!("{}:{}:{}", hf.mod_str, hf.fn_str, hf.arity))
                    .collect::<Vec<_>>().join(" ");
                eprintln!("SUPPLY_TRACE vm-link-abi {abi}");
                eprintln!("SUPPLY_TRACE vm-protocol {} {ledger_proto}", self.proto_version);""")
    for field, op, reason in (("min", "<", "too-early"), ("max", ">", "too-late")):
        condition = f"                        if self.proto_version {op} {field}_proto || ledger_proto {op} {field}_proto {{"
        replace_once(module, condition, condition + f'\n                            eprintln!("SUPPLY_TRACE vm-protocol-end {reason}");')
    replace_once(module, """                Ok(())
            })?;
        Ok(())
    }""", """                eprintln!("SUPPLY_TRACE vm-protocol-end ok");
                Ok(())
            })?;
        Ok(())
    }""")
    replace_once(module, "impl VersionedContractCodeCostInputs {", """impl VersionedContractCodeCostInputs {
    pub(crate) fn supply_trace_vm_costs(&self, phase: &str) {
        match self {
            Self::V0 { wasm_bytes } => eprintln!("SUPPLY_TRACE vm-costs {phase} v0 {wasm_bytes}"),
            Self::V1(c) => eprintln!("SUPPLY_TRACE vm-costs {phase} v1 {} {} {} {} {} {} {} {} {} {}",
                c.n_instructions, c.n_functions, c.n_globals, c.n_table_entries, c.n_types,
                c.n_data_segments, c.n_elem_segments, c.n_imports, c.n_exports, c.n_data_segment_bytes),
        }
    }
""")
    for phase in ("parsing", "instantiation"):
        source = module.read_text()
        pattern = rf"(    pub fn charge_for_{phase}\([^\n]*\{{)(.*?)(\n    \}})"
        def bracket(match):
            head, body, tail = match.groups()
            return (head + f'\n        self.supply_trace_vm_costs("{phase}");'
                    + "\n        let result: Result<(), HostError> = (|| {" + body
                    + f'\n        }})();\n        eprintln!("SUPPLY_TRACE vm-costs-end {phase} {{result:?}}");'
                    + "\n        result" + tail)
        instrumented, count = re.subn(pattern, bracket, source, flags=re.S)
        if count != 1:
            raise RuntimeError(f"VM {phase} instrumentation site changed")
        module.write_text(instrumented)
    replace_once(host / "src/vm.rs",
                 "            host.map_err(wasmi_linker.instantiate(&mut store, &parsed_module.wasmi_module))?",
                 """            let result = wasmi_linker.instantiate(&mut store, &parsed_module.wasmi_module);
            let segment_failure = match &result {
                Err(wasmi::Error::Memory(wasmi::errors::MemoryError::OutOfBoundsAccess) |
                    wasmi::Error::Instantiation(wasmi::errors::InstantiationError::Memory(
                    wasmi::errors::MemoryError::OutOfBoundsAccess))) => Some("data"),
                Err(wasmi::Error::Instantiation(wasmi::errors::InstantiationError::ElementSegmentDoesNotFit { .. }))
                    => Some("elements"),
                _ => None,
            };
            match &result {
                Ok(_) => eprintln!("SUPPLY_TRACE vm-link instantiated"),
                Err(wasmi::Error::Linker(error)) => eprintln!("SUPPLY_TRACE vm-link rejected {error:?}"),
                Err(_) => eprintln!("SUPPLY_TRACE vm-link instantiation-error"),
            }
            let result = host.map_err(result);
            if let (Some(stage), Err(error)) = (segment_failure, &result) {
                eprintln!("SUPPLY_TRACE vm-instance-rejected {stage} {:?}", error.error);
            }
            result?""")
    replace_once(host / "src/vm.rs",
                 """        let instance = host.map_err(
            not_started_instance
                .ensure_no_start(&mut store)
                .map_err(|ie| wasmi::Error::Instantiation(ie)),
        )?;""",
                 """        let checked = not_started_instance.ensure_no_start(&mut store);
        let start = match &checked {
            Err(wasmi::errors::InstantiationError::FoundStartFn { index }) => Some(*index),
            _ => None,
        };
        let instance = host.map_err(checked.map_err(wasmi::Error::Instantiation));
        if let (Some(index), Err(error)) = (start, &instance) {
            eprintln!("SUPPLY_TRACE vm-instance-start {index}");
            eprintln!("SUPPLY_TRACE vm-instance-rejected start {:?}", error.error);
        } else if instance.is_ok() {
            eprintln!("SUPPLY_TRACE vm-instance-ready");
        }
        let instance = instance?;""")
    replace_once(host / "src/host/frame.rs",
                 "        Vm::new_with_cost_inputs(self, contract_id, code.as_slice(), costs)",
                 """        costs.supply_trace_vm_costs("from-ledger");
        Vm::new_with_cost_inputs(self, contract_id, code.as_slice(), costs)""")
    helper = host / "src/host/data_helper.rs"
    replace_once(helper, """        let entry = self.try_borrow_storage_mut()?.get(key, self, None)?;
        self.extract_contract_instance_from_ledger_entry(&entry)""",
                 """        crate::host::supply_trace_xdr("vm-instance-key", key.as_ref());
        let entry = self.try_borrow_storage_mut()?.get(key, self, None)?;
        crate::host::supply_trace_xdr("vm-instance-row", entry.as_ref());
        self.extract_contract_instance_from_ledger_entry(&entry)""")
    replace_once(helper, """        match &self.try_borrow_storage_mut()?.get(&key, self, None)?.data {
            LedgerEntryData::ContractCode(e) => {
                let code = e.code.metered_clone(self)?;""",
                 """        crate::host::supply_trace_xdr("vm-code-key", key.as_ref());
        let selected = self.try_borrow_storage_mut()?.get(&key, self, None)?;
        match &selected.data {
            LedgerEntryData::ContractCode(e) => {
                crate::host::supply_trace_xdr("vm-code-row", selected.as_ref());
                let code = e.code.metered_clone(self)?;""")


def instrument_frame_memory(host):
    instrument_vm_setup(host)
    limiter = host / "src/budget/wasmi_helper.rs"
    replace_once(limiter, '        if allow {\n            #[cfg(any(test, feature = "testutils", feature = "bench"))]',
                 """        eprintln!("SUPPLY_TRACE memory-growth {current} {desired} {maximum:?} {host_limit}");
        let growth: Result<bool, errors::MemoryError> = (|| {
        if allow {
            #[cfg(any(test, feature = "testutils", feature = "bench"))]""")
    replace_once(limiter, """            Err(errors::MemoryError::OutOfBoundsGrowth)
        }
    }""", """            Err(errors::MemoryError::OutOfBoundsGrowth)
        }
        })();
        eprintln!("SUPPLY_TRACE memory-growth-end {growth:?}");
        growth
    }""")
    frame = host / "src/host/frame.rs"
    replace_once(frame, "            ctx.linear_mem_charged = ctx.linear_mem_charged.saturating_add(amount);",
                 """            ctx.linear_mem_charged = ctx.linear_mem_charged.saturating_add(amount);
            eprintln!("SUPPLY_TRACE frame-grow {amount}");""")
    replace_once(frame, "        let caller_mark = self.current_frame_linear_mem_charged()?;",
                 """        let caller_mark = self.current_frame_linear_mem_charged()?;
        eprintln!("SUPPLY_TRACE frame-mark {caller_mark}");""")
    replace_once(frame, """        eprintln!("SUPPLY_TRACE frame-mark {caller_mark}");
        let vm = self.instantiate_vm(contract_id, wasm_hash)?;""",
                 """        eprintln!("SUPPLY_TRACE frame-mark {caller_mark}");
        let vm = self.instantiate_vm(contract_id, wasm_hash).map_err(|error| {
            eprintln!("SUPPLY_TRACE frame-abandon {caller_mark}");
            error
        })?;""")
    replace_once(frame, "        let vm_linear_mem = self.reclaim_frame_linear_mem_since(caller_mark)?;",
                 """        let vm_linear_mem = self.reclaim_frame_linear_mem_since(caller_mark)?;
        eprintln!("SUPPLY_TRACE frame-reclaim {vm_linear_mem}");""")
    replace_once(frame, "        let rp = self.push_context(ctx)?;",
                 """        let rp = self.push_context(ctx)?;
        eprintln!("SUPPLY_TRACE frame-push {linear_mem_charged}");""")
    replace_once(frame, "        if ctx.linear_mem_charged != 0 {",
                 """        eprintln!("SUPPLY_TRACE frame-pop {}", ctx.linear_mem_charged);
        if ctx.linear_mem_charged != 0 {""")


def instrument_fuel_edges(host, owner_success=False):
    dispatch = host / "src/vm/dispatch.rs"
    replace_once(dispatch,
                 "                    FuelRefillable::return_fuel_to_host(&mut caller, &host).map_err(|he| Trap::from(he))?;",
                 """                    FuelRefillable::return_fuel_to_host(&mut caller, &host).map_err(|he| Trap::from(he))?;
                    eprintln!("SUPPLY_TRACE import-fuel-reset {}", stringify!($fn_id));""")
    replace_once(dispatch,
                 "                    FuelRefillable::add_fuel_to_vm(caller, &host).map_err(|he| Trap::from(he))?;",
                 """                    FuelRefillable::add_fuel_to_vm(caller, &host).map_err(|he| Trap::from(he))?;
                    if res.is_err() {
                        eprintln!("SUPPLY_TRACE import-error-refill {} {:?} {:?}", stringify!($fn_id),
                            FuelRefillable::fuel_consumed(&*caller).ok(),
                            FuelRefillable::fuel_total(&*caller).ok());
                    } else if stringify!($fn_id) == "try_call" {
                        eprintln!("SUPPLY_TRACE import-success-refill try_call {:?} {:?}",
                            FuelRefillable::fuel_consumed(&*caller).ok(),
                            FuelRefillable::fuel_total(&*caller).ok());
                    }""")
    if owner_success:
        replace_once(dispatch, """                    } else if stringify!($fn_id) == "try_call" {""",
                     """                    } else if stringify!($fn_id) == "try_call"
                        || matches!(stringify!($fn_id), "vec_new_from_linear_memory" | "has_contract_data"
                            | "get_contract_data" | "extend_contract_data_ttl")
                    {""")
        replace_once(dispatch, 'eprintln!("SUPPLY_TRACE import-success-refill try_call {:?} {:?}",',
                     'eprintln!("SUPPLY_TRACE import-success-refill {} {:?} {:?}", stringify!($fn_id),')
    vm = host / "src/vm.rs"
    replace_once(vm, """        self.wasmi_store
            .try_borrow_mut_or_err()?
            .return_fuel_to_host(host)?;""", """        {
            let mut store = self.wasmi_store.try_borrow_mut_or_err()?;
            if res.is_err() {
                eprintln!("SUPPLY_TRACE vm-error-fuel {:?} {:?}",
                    FuelRefillable::fuel_consumed(&*store).ok(),
                    FuelRefillable::fuel_total(&*store).ok());
            }
            store.return_fuel_to_host(host)?;
        }""")
    if owner_success:
        replace_once(vm, """            .add_fuel_to_vm(host)?;
        // Metering:""", """            .add_fuel_to_vm(host)?;
        {
            let store = self.wasmi_store.try_borrow_or_err()?;
            eprintln!("SUPPLY_TRACE vm-entry-fuel {:?} {:?}",
                FuelRefillable::fuel_consumed(&*store).ok(),
                FuelRefillable::fuel_total(&*store).ok());
        }
        // Metering:""")
        replace_once(vm, """                    FuelRefillable::fuel_total(&*store).ok());
            }
            store.return_fuel_to_host""", """                    FuelRefillable::fuel_total(&*store).ok());
            } else {
                eprintln!("SUPPLY_TRACE vm-success-fuel {:?} {:?}",
                    FuelRefillable::fuel_consumed(&*store).ok(),
                    FuelRefillable::fuel_total(&*store).ok());
            }
            store.return_fuel_to_host""")


def instrument_resumed_wasmi_fuel(host, wasmi):
    lib = wasmi / "src/lib.rs"
    replace_once(lib, "mod store;", """mod store;
#[cfg(feature = "std")]
pub use store::set_supply_fuel_trace;""")
    store = wasmi / "src/store.rs"
    replace_once(store, "impl StoreInner {", """#[cfg(feature = "std")]
std::thread_local! {
    static SUPPLY_FUEL_TRACE: core::cell::Cell<bool> = const { core::cell::Cell::new(false) };
}

/// Enable the test recorder for the current thread and return its previous setting.
#[cfg(feature = "std")]
pub fn set_supply_fuel_trace(enabled: bool) -> bool {
    SUPPLY_FUEL_TRACE.with(|trace| trace.replace(enabled))
}

impl StoreInner {""")
    for method, result, probe, body in (
        ("consume_fuel", "u64", "consume", """        self.remaining = self
            .remaining
            .checked_sub(delta)
            .ok_or(TrapCode::OutOfFuel)?;
        Ok(self.remaining)"""),
        ("sufficient_fuel", "()", "check", """        self.remaining
            .checked_sub(delta)
            .map(|_| ())
            .ok_or(TrapCode::OutOfFuel)"""),
    ):
        receiver = "&mut self" if method == "consume_fuel" else "&self"
        signature = f"    pub fn {method}({receiver}, delta: u64) -> Result<{result}, TrapCode> {{"
        replace_once(store, f"{signature}\n{body}\n    }}", signature + f"""
        #[cfg(feature = "std")]
        let before = self.remaining;
        let result: Result<{result}, TrapCode> = (|| {{
{body}
        }})();
        #[cfg(feature = "std")]
        SUPPLY_FUEL_TRACE.with(|trace| {{
            if trace.get() {{
                eprintln!("SUPPLY_TRACE vm-fuel-block {probe} {{delta}} {{}} {{}} {{}}",
                    self.total, before, result.is_ok());
            }}
        }});
        result
    }}""")
    dispatch = host / "src/vm/dispatch.rs"
    replace_once(dispatch, "                    let host = caller.data().clone();",
                 """                    wasmi::set_supply_fuel_trace(false);
                    let host = caller.data().clone();""")
    replace_once(dispatch, '                        eprintln!("SUPPLY_TRACE import-success-refill',
                 """                        if stringify!($fn_id) == "try_call" {
                        let recovered = crate::Error::from_type_and_code(
                            crate::xdr::ScErrorType::Context, crate::xdr::ScErrorCode::InvalidAction);
                        wasmi::set_supply_fuel_trace(matches!(&res, Ok((word,))
                            if *word as u64 == recovered.to_val().get_payload()));
                        }
                        eprintln!("SUPPLY_TRACE import-success-refill""")
    vm = host / "src/vm.rs"
    replace_once(vm, """            &mut wasm_ret,
        );""", """            &mut wasm_ret,
        );
        if wasmi::set_supply_fuel_trace(false)
            && matches!(&res, Err(wasmi::Error::Trap(trap))
                if matches!(trap.trap_code(), Some(wasmi::core::TrapCode::OutOfFuel)))
        {
            eprintln!("SUPPLY_TRACE vm-resume-out-of-fuel");
        }""")


def instrument_wasmi_initializers(wasmi):
    source = wasmi / "src/module/instantiate/mod.rs"
    replace_once(source, """                let len_items = element.size(&context);
                dst_index""",
                 """                let len_items = element.size(&context);
                eprintln!("SUPPLY_TRACE vm-instance-elements {dst_index} {len_items} {len_table}");
                dst_index""")
    replace_once(source, "                memory.write(&mut *context, offset, bytes)?;",
                 """                eprintln!("SUPPLY_TRACE vm-instance-data {offset} {} {}",
                    bytes.len(), memory.data(context.as_context()).len());
                memory.write(&mut *context, offset, bytes)?;""")


def instrument_nft_protocol_fixture(enforcing, original, replacement, fixture_label):
    """Replace the NFT executable with a Host import-rejection test module."""
    def array(data):
        return "[" + ", ".join(str(byte) for byte in data) + "]"

    original_hash = array(hashlib.sha256(original.read_bytes()).digest())
    code = replacement.read_bytes()
    retired_hash = array(hashlib.sha256(code).digest())
    replace_once(enforcing, '    let enforced = invoke_host_function(\n        budget,',
                 """    let mut trace_entries = entries.clone();
    let mut trace_resources = recorded.resources.clone();
    if label == "PROTOCOL_LABEL" || label == "DISPATCH_LABEL" || label.starts_with("FUEL_LABEL") {
        let updated_hash = xdr::Hash(RETIRED_HASH);
        let mut rewired = 0;
        let mut expiry = None;
        for (entry, meta) in &mut trace_entries {
            let Some(bytes) = entry else { continue };
            let mut row = xdr::LedgerEntry::from_xdr(&*bytes, limits.clone()).unwrap();
            let xdr::LedgerEntryData::ContractData(data) = &mut row.data else { continue };
            let xdr::ScVal::ContractInstance(instance) = &mut data.val else { continue };
            if instance.executable == xdr::ContractExecutable::Wasm(xdr::Hash(ORIGINAL_HASH)) {
                instance.executable = xdr::ContractExecutable::Wasm(updated_hash.clone());
                *bytes = row.to_xdr(limits.clone()).unwrap();
                expiry = meta.as_ref().map(|meta| meta.live_until_ledger);
                rewired += 1;
            }
        }
        assert_eq!(rewired, 1, "resolve one Position NFT executable");
        let key = xdr::LedgerKey::ContractCode(xdr::LedgerKeyContractCode { hash: updated_hash.clone() });
        let mut reads = trace_resources.footprint.read_only.to_vec();
        let index = reads.iter().position(|other| other > &key).unwrap_or(reads.len());
        reads.insert(index, key);
        trace_resources.footprint.read_only = reads.try_into().unwrap();
        let code = xdr::LedgerEntry {
            last_modified_ledger_seq: 0,
            data: xdr::LedgerEntryData::ContractCode(xdr::ContractCodeEntry {
                ext: xdr::ContractCodeEntryExt::V0,
                hash: updated_hash,
                code: CODE.to_vec().try_into().unwrap(),
            }),
            ext: xdr::LedgerEntryExt::V0,
        }.to_xdr(limits.clone()).unwrap();
        let size = code.len().try_into().unwrap();
        trace_entries.insert(index, (Some(code), Some(TtlLedgerEntryMeta {
            live_until_ledger: expiry.expect("Position NFT instance TTL"),
            entry_size_for_rent: size,
        })));
    }
    let enforced = invoke_host_function(
        budget,""".replace("PROTOCOL_LABEL", fixture_label)
                 .replace("DISPATCH_LABEL", WARM_NFT_RESUMED_DISPATCH_CUT)
                 .replace("FUEL_LABEL", WARM_NFT_RESUMED_FUEL_CUT)
                 .replace("ORIGINAL_HASH", original_hash).replace("RETIRED_HASH", retired_hash)
                 .replace("code: CODE.", f"code: {array(code)}."))
    replace_once(enforcing, "        recorded\n            .resources\n            .to_xdr(limits.clone())",
                 "        trace_resources.to_xdr(limits.clone())")
    replace_once(enforcing, "        entries.iter().cloned(),", "        trace_entries.into_iter(),")
    replace_once(enforcing, "    let enforced = run_enforcing(label, &Budget::default())",
                 f"""    if label == "{WARM_CONTROLLER}" {{
        let rejected = run_enforcing("{fixture_label}", &Budget::default()).unwrap();
        assert_eq!(rejected.encoded_invoke_result.unwrap_err().error,
            Error::from_contract_error(24));
    }}
    let enforced = run_enforcing(label, &Budget::default())""")


def instrument_nft_owner_errors(host, enforcing, executable_fixture):
    child_error = host / "src/host.rs"
    replace_once(child_error, """            Err(e) => {
                self.error(
                    e.error,
                    "contract try_call failed",""", """            Err(e) => {
                eprintln!("SUPPLY_TRACE try-call-child-error {:?}", e.error);
                self.error(
                    e.error,
                    "contract try_call failed",""")
    incoming = "trace_entries" if executable_fixture else "entries.clone()"
    replace_once(enforcing, "    let enforced = invoke_host_function(\n        budget,",
                 """    let mut owner_entries = INCOMING;
    if matches!(label, "MISSING" | "MALFORMED") {
        let Some(xdr::ScVal::U64(account_id)) = call.args.get(1) else {
            panic!("expected an existing Supply account");
        };
        let mut keys = footprint.read_only.iter().chain(footprint.read_write.iter()).enumerate()
            .filter_map(|(index, key)| match key {
                xdr::LedgerKey::ContractData(data) if matches!(&data.key,
                    xdr::ScVal::Vec(Some(fields)) if matches!(fields.as_slice(),
                        [xdr::ScVal::Symbol(symbol), xdr::ScVal::U32(token_id)]
                        if symbol.0.as_slice() == b"Owner" && u64::from(*token_id) == *account_id)) => Some(index),
                _ => None,
            });
        let index = keys.next().expect("expected Position NFT Owner row in the footprint");
        assert!(keys.next().is_none());
        if label == "MISSING" {
            assert!(owner_entries[index].0.is_some());
            owner_entries[index] = (None, None);
        } else {
            let (entry, ttl) = &mut owner_entries[index];
            let old = entry.as_mut().expect("expected existing NFT Owner row");
            let mut row = xdr::LedgerEntry::from_xdr(&*old, limits.clone()).unwrap();
            let xdr::LedgerEntryData::ContractData(data) = &mut row.data else {
                panic!("expected NFT Owner contract data");
            };
            data.val = xdr::ScVal::U32(7);
            *old = row.to_xdr(limits.clone()).unwrap();
            ttl.as_mut().unwrap().entry_size_for_rent = old.len().try_into().unwrap();
        }
    }
    let enforced = invoke_host_function(
        budget,""".replace("INCOMING", incoming).replace("MISSING", WARM_NFT_OWNER_FAILURES[0])
                 .replace("MALFORMED", WARM_NFT_OWNER_FAILURES[1]))
    iterator = "trace_entries.into_iter()" if executable_fixture else "entries.iter().cloned()"
    replace_once(enforcing, f"        {iterator},", "        owner_entries.into_iter(),")
    replace_once(enforcing, "    let enforced = run_enforcing(label, &Budget::default())",
                 f"""    if label == "{WARM_CONTROLLER}" {{
        for label in ["{WARM_NFT_OWNER_FAILURES[0]}", "{WARM_NFT_OWNER_FAILURES[1]}"] {{
            let rejected = run_enforcing(label, &Budget::default()).unwrap();
            assert_eq!(rejected.encoded_invoke_result.unwrap_err().error,
                Error::from_contract_error(24));
        }}
    }}
    let enforced = run_enforcing(label, &Budget::default())""")


def instrument_linked_isolation(host, work, cuts=(), protocol_fixture=None, owner_success=False, owner_errors=False):
    instrument_sac_receipts(host)
    frame = host / "src/host/frame.rs"
    replace_once(frame, """            && SymbolStr::try_from_val(self, &func)?
                .to_string()
                .as_str()
                .starts_with(RESERVED_CONTRACT_FN_PREFIX)""", """            && {
                let name = SymbolStr::try_from_val(self, &func)?.to_string();
                eprintln!("SUPPLY_TRACE dispatch {name}");
                crate::host::supply_trace_xdr("dispatch-contract", &ScVal::Address(ScAddress::Contract(id.clone())));
                name.as_str().starts_with(RESERVED_CONTRACT_FN_PREFIX)
            }""")
    storage = host / "src/storage.rs"
    replace_once(storage, """                let decoded = entry.decoded(host.budget_ref())?;
                if !was_decoded {""", """                let traced = matches!(key.as_ref(), LedgerKey::ContractData(data)
                    if data.durability == crate::xdr::ContractDataDurability::Persistent
                        && matches!(&data.key, crate::xdr::ScVal::Vec(_)));
                if let LedgerKey::ContractData(data) = key.as_ref() {
                    if traced {
                        let label = if was_decoded { "warm-read-key" } else { "cold-read-key" };
                        crate::host::supply_trace_xdr(label, &data.key);
                    }
                }
                let decoded = entry.decoded(host.budget_ref())?;
                if traced {
                    eprintln!("SUPPLY_TRACE lazy-read-decoded");
                }
                if !was_decoded {""")
    conversion = host / "src/host/conversion.rs"
    replace_once(conversion, """        let key_scval = self.from_host_val_for_storage(k)?;
        self.storage_key_from_scval(key_scval, durability)""", """        eprintln!("SUPPLY_TRACE storage-key-begin");
        let key_scval = self.from_host_val_for_storage(k)?;
        crate::host::supply_trace_xdr("converted-storage-key", &key_scval);
        let key = self.storage_key_from_scval(key_scval, durability)?;
        eprintln!("SUPPLY_TRACE storage-key-ready");
        Ok(key)""")
    data_helper = host / "src/host/data_helper.rs"
    replace_once(data_helper, """        } else {
            let data = ContractDataEntry {
                contract: ScAddress::Contract(self.get_current_contract_id_internal()?),
                key: self.from_host_val(k)?,""", """        } else {
            eprintln!("SUPPLY_TRACE fresh-conversion-begin");
            let data = ContractDataEntry {
                contract: ScAddress::Contract(self.get_current_contract_id_internal()?),
                key: self.from_host_val(k)?,""")
    replace_once(data_helper, """            self.try_borrow_storage_mut()?.put(
                &key,
                &Host::new_contract_data(self, data)?,""", """            crate::host::supply_trace_xdr("insert-key", &data.key);
            crate::host::supply_trace_xdr("insert-value", &data.val);
            self.try_borrow_storage_mut()?.put(
                &key,
                &Host::new_contract_data(self, data)?,""")
    if cuts or protocol_fixture or owner_success or owner_errors:
        instrument_fuel_edges(host, owner_success)
        events = host / "src/events/internal.rs"
        replace_once(events, "                    metered_external_event_push(c.to_xdr(host)?, status)?;",
                     """                    eprintln!("SUPPLY_TRACE finalizer-topics {status:?}");
                    metered_external_event_push(c.to_xdr(host)?, status)?;""")
        invoke = host / "src/e2e_invoke.rs"
        replace_once(invoke, """    if have_trace_hook {
        host.set_trace_hook(None)?;
    }
    let (storage, events) = host.try_finish()?;""", """    if have_trace_hook {
        host.set_trace_hook(None)?;
    }
    if let Err(error) = &result {
        let storage = host.try_borrow_storage()?;
        let initial = (&init_storage_map).into_iter();
        let reached = (&storage.map).into_iter();
        assert_eq!(initial.len(), reached.len(), "rollback ledger length");
        for ((key, old), (next_key, new)) in initial.zip(reached) {
            assert_eq!(key, next_key, "rollback ledger key");
            match (old, new) {
                (Some((entry, ttl)), Some((next_entry, next_ttl))) => {
                    assert!(Rc::ptr_eq(entry, next_entry), "rollback ledger value at {key:?}");
                    assert_eq!(ttl, next_ttl, "rollback ledger TTL at {key:?}");
                }
                (None, None) => {}
                _ => panic!("rollback ledger presence at {key:?}"),
            }
        }
        for (event, status) in &host.try_borrow_events()?.vec {
            use crate::events::{EventError, InternalEvent};
            match event {
                InternalEvent::Contract(_) => {
                    assert_eq!(*status, EventError::FromFailedCall, "failed invocation committed an event");
                    eprintln!("SUPPLY_TRACE final-event contract {status:?}");
                }
                InternalEvent::Diagnostic(_) => eprintln!("SUPPLY_TRACE final-event diagnostic"),
            }
        }
        eprintln!("SUPPLY_TRACE invocation-error {:?}", error.error);
        eprintln!("SUPPLY_TRACE rollback restored");
    }
    let (storage, events) = host.try_finish()?;""")
    enforcing = work / "tests/test-harness/src/wasm/linked_wasm/enforcing.rs"
    replace_once(enforcing, """    let enforced = invoke_host_function(
        &Budget::default(),""", """    let run_enforcing = |label: &str, budget: &Budget| {
    eprintln!("SUPPLY_TRACE begin {label}");
    let xdr::HostFunction::InvokeContract(call) = function else {
        panic!("expected a Supply invocation");
    };
    let args = xdr::ScVal::Vec(Some(xdr::ScVec(call.args.clone())));
    let args = args.to_xdr(limits.clone()).expect("encode Supply fixture args");
    let hex: String = args.iter().map(|b| format!("{b:02x}")).collect();
    eprintln!("SUPPLY_TRACE xdr controller-arguments {hex}");
    let enforced = invoke_host_function(
        budget,""")
    replace_once(enforcing, "        entries.into_iter(),", "        entries.iter().cloned(),")
    configured_cuts = ", ".join(f'("{label}", {cpu}u64, {mem}u64)' for label, cpu, mem in cuts)
    replace_once(enforcing, '    .expect("enforcing native integration");',
                 '''    ;
    match &enforced {
        Ok(done) => match &done.encoded_invoke_result {
            Ok(output) => {
                let hex: String = output.iter().map(|b| format!("{b:02x}")).collect();
                eprintln!("SUPPLY_TRACE xdr controller-return {hex}");
            }
            Err(error) => {
                eprintln!("SUPPLY_TRACE result {:?}", error.error);
                assert!(done.ledger_changes.is_empty());
                assert!(done.encoded_contract_events.is_empty());
                eprintln!("SUPPLY_TRACE committed ledger=0 events=0");
            }
        },
        Err(error) => eprintln!("SUPPLY_TRACE finalization-error {:?}", error.error),
    }
    eprintln!("SUPPLY_TRACE end {label}");
    enforced
    };
    let label = match function {
        xdr::HostFunction::InvokeContract(call) if matches!(call.args.get(1), Some(xdr::ScVal::U64(id)) if *id != 0)
            => "enforcing-controller-warm-writeback",
        _ => "enforcing-controller-isolation",
    };
    let cuts: &[(&str, u64, u64)] = &[CUTS];
    for &(cut_label, cpu, mem) in cuts {
        if cut_label.starts_with("enforcing-controller-warm-writeback") != (label == "enforcing-controller-warm-writeback") {
            continue;
        }
        let budget = Budget::default();
        budget.reset_limits(cpu, mem).unwrap();
        let rejected = run_enforcing(cut_label, &budget);
        let error = match rejected {
            Ok(done) => done.encoded_invoke_result.unwrap_err(),
            Err(error) => error,
        };
        assert_eq!(error.error,
            Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit));
    }
    let enforced = run_enforcing(label, &Budget::default()).expect("enforcing native integration");'''
                 .replace("CUTS", configured_cuts))
    if protocol_fixture:
        instrument_nft_protocol_fixture(enforcing, *protocol_fixture)
    if owner_errors:
        instrument_nft_owner_errors(host, enforcing, protocol_fixture is not None)


def instrument_linked_delegate(work):
    fixture = work / "tests/test-harness/tests/supply_linked_wasm.rs"
    source = fixture.read_text()
    start = source.index("fn check_two_market_supply(existing_account: bool)")
    end = source.index("\n#[test]", start)
    body = source[start:end]
    seeded = "        seed_trustline(setup, asset, &source, 100);"
    admit = "    let old_positions = (account_id != 0).then(|| client.get_account_positions(&account_id).0);"
    if body.count(seeded) != 1 or body.count(admit) != 1:
        raise RuntimeError("unexpected warm Supply fixture")
    body = body.replace(seeded, seeded + "\n        seed_trustline(setup, asset, &account(73), 100);")
    body = body.replace(admit, """    let manager = account(73);
    let manager_address = address(&env, &manager);
    env.as_contract(&controller, || {
        let storage = env.storage().persistent();
        storage.set(
            &common::types::ControllerKey::PositionManager(manager_address.clone()),
            &common::types::PositionManagerConfig { is_active: true },
        );
        storage.set(
            &common::types::ControllerKey::Delegates(account_id),
            &common::types::DelegateGrant {
                granted_by: address(&env, &source),
                delegates: Vec::from_array(&env, [manager_address]),
            },
        );
    });
    let source = manager;
""" + admit)
    fixture.write_text(source[:start] + body + source[end:])


PAUSE = "enforcing-controller-pause"


def pause_cpu_limits(path, has_cuts=False):
    rows = path.read_text().splitlines()
    start = rows.index(f"begin {PAUSE}")
    stop = rows.index(f"end {PAUSE}", start)
    invocation = rows[start + 1:stop]
    memory_limits = {int(parts[8]) for row in invocation
                     if (parts := row.split(" "))[:1] == ["dimension"] and parts[2:4] == ["0", "0"]}
    if len(memory_limits) != 1:
        raise ValueError("pause calibration requires a fixed normal memory limit")
    memory_limit, = memory_limits
    phases = [("get", "pause-map get ", "pause-get Ok(1)")]
    if has_cuts:
        phases.insert(0, ("has", "pause-key has ", "pause-has Ok(true)"))
    cuts = []
    for phase, marker, returned in phases:
        reads = [index for index, row in enumerate(invocation) if row.startswith(marker)]
        if len(reads) != 1 or invocation.count(returned) != 1:
            raise ValueError(f"pause calibration requires a successful native {phase}")
        stop = invocation.index(returned, reads[0])
        bounds = [(int(parts[9]), int(parts[12])) for row in invocation[reads[0] + 1:stop]
                  if (parts := row.split(" "))[:1] == ["dimension"] and parts[2:4] == ["1", "0"]]
        if not bounds or any(not 0 <= before < after < 2**64 for before, after in bounds):
            raise ValueError(f"each native {phase} checkpoint must spend positive CPU")
        if any(left[1] != right[0] for left, right in zip(bounds, bounds[1:])):
            raise ValueError(f"native {phase} CPU counters are discontinuous")
        cuts.extend((f"{PAUSE}-{phase}-cut-{index}", after - 1, memory_limit)
                    for index, (_, after) in enumerate(bounds, start=1))
    return tuple(cuts)


def instrument_linked_pause(host, work, cuts=()):
    if cuts:
        instrument_fuel_edges(host)
    source = host / "src/host.rs"
    # Inspect the borrowed object table directly. Converting the key through
    # the public Host codec would add charges to the observed invocation.
    source.write_text(source.read_text() + """
impl Host {
    fn supply_trace_is_pause_key(&self, key: Val) -> bool {
        let Ok(object) = Object::try_from(key) else { return false };
        let Ok(objects) = self.try_borrow_objects() else { return false };
        let handle = object.get_handle();
        if crate::host_object::is_relative_object_handle(handle) { return false; }
        let Some(HostObject::Vec(args)) = objects.get(crate::host_object::handle_to_index(handle)) else {
            return false;
        };
        let [word] = args.as_slice() else { return false };
        SymbolSmall::try_from(*word).is_ok_and(|symbol| AsRef::<[u8]>::as_ref(&symbol.to_str()) == b"Paused")
    }
}
""")
    replace_once(source, """                self.with_instance_storage(|s| Ok(s.map.get(&k, self)?.is_some()))?""",
                 """                let trace = self.supply_trace_is_pause_key(k);
                if trace { eprintln!("SUPPLY_TRACE pause-key has {}", k.get_payload()); }
                let result = self.with_instance_storage(|s| {
                    if trace { eprintln!("SUPPLY_TRACE pause-map has {} {}", s.map.len(), s.is_modified); }
                    Ok(s.map.get(&k, self)?.is_some())
                });
                if trace { eprintln!("SUPPLY_TRACE pause-has {:?}", result.as_ref().map_err(|e| e.error)); }
                result?""")
    replace_once(source, """            StorageType::Instance => self.with_instance_storage(|s| {
                s.map
                    .get(&k, self)?
                    .ok_or_else(|| {
                        self.err(
                            ScErrorType::Storage,
                            ScErrorCode::MissingValue,
                            "key is missing from instance storage",
                            &[k],
                        )
                    })
                    .copied()
            }),""", """            StorageType::Instance => {
                let trace = self.supply_trace_is_pause_key(k);
                if trace { eprintln!("SUPPLY_TRACE pause-key get {}", k.get_payload()); }
                let result = self.with_instance_storage(|s| {
                    if trace { eprintln!("SUPPLY_TRACE pause-map get {} {}", s.map.len(), s.is_modified); }
                    s.map.get(&k, self)?.ok_or_else(|| {
                        self.err(
                            ScErrorType::Storage, ScErrorCode::MissingValue,
                            "key is missing from instance storage", &[k],
                        )
                    }).copied()
                });
                if trace {
                    eprintln!("SUPPLY_TRACE pause-get {:?}",
                        result.as_ref().map(|value| value.get_payload()).map_err(|e| e.error));
                }
                result
            },""")
    frame = host / "src/host/data_helper.rs"
    replace_once(frame, """        self.with_current_context_mut(|ctx| {
            self.maybe_init_instance_storage(ctx)?;
            f(ctx.storage.as_ref().ok_or_else(|| {""", """        self.with_current_context_mut(|ctx| {
            eprintln!("SUPPLY_TRACE instance-read-cache {}", ctx.storage.is_some());
            self.maybe_init_instance_storage(ctx)?;
            f(ctx.storage.as_ref().ok_or_else(|| {""")
    enforcing = work / "tests/test-harness/src/wasm/linked_wasm/enforcing.rs"
    replace_once(enforcing, "    let enforced = invoke_host_function(",
                 """    let run_pause = |label: &str, budget: &Budget| {
    eprintln!("SUPPLY_TRACE begin {label}");
    let enforced = invoke_host_function(""")
    replace_once(enforcing, "    let enforced = invoke_host_function(\n        &Budget::default(),",
                 "    let enforced = invoke_host_function(\n        budget,")
    replace_once(enforcing, "        entries.into_iter(),", "        entries.iter().cloned(),")
    configured_cuts = ", ".join(f'("{label}", {cpu}u64, {mem}u64)' for label, cpu, mem in cuts)
    replace_once(enforcing, '    .expect("enforcing native integration");',
                 """    .expect("enforcing native integration");
    if let Err(error) = &enforced.encoded_invoke_result {
        eprintln!("SUPPLY_TRACE result {:?}", error.error);
        assert!(enforced.ledger_changes.is_empty());
        assert!(enforced.encoded_contract_events.is_empty());
        eprintln!("SUPPLY_TRACE committed ledger=0 events=0");
    }
    eprintln!("SUPPLY_TRACE end {label}");
    enforced
    };
    let cuts: &[(&str, u64, u64)] = &[CUTS];
    for &(label, cpu, memory) in cuts {
        let budget = Budget::default();
        budget.reset_limits(cpu, memory).unwrap();
        assert_eq!(run_pause(label, &budget).encoded_invoke_result.unwrap_err().error,
            soroban_sdk::Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit));
    }
    let enforced = run_pause("enforcing-controller-pause", &Budget::default());""".replace("CUTS", configured_cuts))


def instrument_linked_controller(host, work, cpu_limit):
    instrument_sac_receipts(host)
    replace_once(host / "src/host/data_helper.rs", """        self.with_mut_storage(|storage| match &storage.get(&acc, self, None)?.data {
            LedgerEntryData::Account(ae) => ae.metered_clone(self),
            e => Err(err!(
                self,
                (ScErrorType::Storage, ScErrorCode::InternalError),
                "ledger entry is not account",
                e.name()
            )),
        })""", """        self.with_mut_storage(|storage| {
            let entry = storage.get(&acc, self, None)?;
            match &entry.data {
                LedgerEntryData::Account(ae) => {
                    crate::host::supply_trace_xdr("classic-account-clone", entry.as_ref());
                    let result = ae.metered_clone(self);
                    eprintln!("SUPPLY_TRACE classic-account-clone-end");
                    result
                }
                e => Err(err!(
                    self,
                    (ScErrorType::Storage, ScErrorCode::InternalError),
                    "ledger entry is not account",
                    e.name()
                )),
            }
        })""")
    fixture = work / "tests/test-harness/tests/supply_authorization_linked_wasm.rs"
    replace_once(fixture, "let invoke = |amount: i128| {", "let invoke = |amount: i128, label: &str, cpu_limit: Option<u64>| {")
    replace_once(fixture, "invoke(4),", 'invoke(4, "signed-controller-rejected", None),')
    replace_once(fixture, "invoke(3)", 'invoke(3, "signed-controller-accepted", None)')
    if cpu_limit is not None:
        instrument_fuel_edges(host)
        # Diagnostic tracing charges the shadow lanes. Let diagnostic rendering
        # complete without changing the CPU or memory limits of the invocation.
        replace_once(host / "src/budget/util.rs", """            b.cpu_insns.reset(cpu);
            b.mem_bytes.reset(mem);""", """            b.cpu_insns.reset(cpu);
            b.mem_bytes.reset(mem);
            b.cpu_insns.shadow_limit = u64::MAX;
            b.mem_bytes.shadow_limit = u64::MAX;""")
        accepted_call = '    assert_eq!(invoke(3, "signed-controller-accepted", None), Ok(xdr::ScVal::U64(1)));'
        replace_once(fixture, accepted_call, f"""    let exhausted_cursor = event_cursor(&env);
    assert_eq!(
        invoke(4, "signed-controller-exhausted", Some({cpu_limit})),
        Err(Error::from_type_and_code(xdr::ScErrorType::Budget, xdr::ScErrorCode::ExceededLimit))
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, exhausted_cursor).0.is_empty());
{accepted_call}""")
    replace_once(fixture, "        test_harness::wasm::linked_wasm::invoke_enforcing(&env, &source, auth, 0)",
                 """        use soroban_sdk::testutils::Ledger as _;
        let trace_root = auth.root_invocation.clone();
        let xdr::SorobanAuthorizedFunction::ContractFn(call) = &trace_root.function else {
            panic!("expected signed Supply");
        };
        let call = call.clone();
        env.host().set_source_account(source).unwrap();
        env.set_auths(&[auth]);
        let report_xdr = |kind, value: &xdr::ScVal| {
            let bytes = value.to_xdr(xdr::Limits::none()).unwrap();
            let hex: String = bytes.iter().map(|b| format!("{b:02x}")).collect();
            eprintln!("SUPPLY_TRACE xdr {label} {kind} {hex}");
        };
        let xdr::SorobanAuthorizedFunction::ContractFn(transfer) = &trace_root.sub_invocations[0].function else {
            panic!("expected signed token transfer");
        };
        report_xdr("controller-arguments", &xdr::ScVal::Vec(Some(xdr::ScVec(call.args.clone()))));
        report_xdr("transfer-arguments", &xdr::ScVal::Vec(Some(xdr::ScVec(transfer.args.clone()))));
        report_xdr("token-contract", &xdr::ScVal::Address(transfer.contract_address.clone()));
        report_xdr("controller-contract", &xdr::ScVal::Address(call.contract_address.clone()));
        report_xdr("position-nft-contract", &xdr::ScVal::Address(xdr::ScAddress::from(&fixture.position_nft)));
        report_xdr("pool-contract", &xdr::ScVal::Address(xdr::ScAddress::from(&pool)));
        report_xdr("signed-owner", &xdr::ScVal::Address(payer_xdr.clone()));
        report_xdr("network", &xdr::ScVal::Bytes(env.ledger().network_id().to_array().to_vec().try_into().unwrap()));
        report_xdr("signatures", &signatures.try_into_val(&env).unwrap());
        let report_rows = |kind, snapshot: &std::collections::BTreeMap<xdr::LedgerKey, (xdr::LedgerEntry, Option<u32>)>| {
            for (key, (entry, ttl)) in snapshot {
                let xdr::LedgerKey::ContractData(key) = key else { continue };
                if key.durability != xdr::ContractDataDurability::Persistent { continue; }
                let xdr::LedgerEntryData::ContractData(entry) = &entry.data else { continue };
                let xdr::ScVal::Vec(Some(parts)) = &key.key else { continue };
                let Some(xdr::ScVal::Symbol(tag)) = parts.0.first() else { continue };
                let selected = if key.contract == xdr::ScAddress::from(&controller) {
                    matches!(tag.0.to_string().as_str(), "AccountMeta" | "SupplyPositions" | "SpokeUsage" | "SpokeAsset")
                } else if key.contract == xdr::ScAddress::from(&fixture.position_nft) {
                    tag.0.to_string() == "Owner"
                } else if key.contract == xdr::ScAddress::from(&pool) {
                    matches!(tag.0.to_string().as_str(), "Params" | "State")
                } else {
                    false
                };
                if selected {
                    report_xdr(kind, &xdr::ScVal::Vec(Some(xdr::ScVec(vec![
                        xdr::ScVal::Address(key.contract.clone()),
                        key.key.clone(),
                        entry.val.clone(),
                        ttl.map(xdr::ScVal::U32).unwrap_or(xdr::ScVal::Void),
                    ].try_into().unwrap()))));
                }
            }
        };
        if label == "signed-controller-accepted" || label == "signed-controller-rejected" {
            report_rows("ledger-before", &ledger(&env));
        }
        let ledger_info = env.ledger().get();
        report_xdr("storage-clock", &xdr::ScVal::Vec(Some(xdr::ScVec(vec![
            xdr::ScVal::U32(ledger_info.sequence_number),
            xdr::ScVal::U32(ledger_info.max_entry_ttl),
            xdr::ScVal::U32(ledger_info.min_persistent_entry_ttl),
        ].try_into().unwrap()))));
        eprintln!("SUPPLY_TRACE credential {label} {nonce} {expiration} {} {} {}",
            ledger_info.sequence_number, ledger_info.max_entry_ttl, ledger_info.min_temp_entry_ttl);
        if let Some(cpu) = cpu_limit {
            env.cost_estimate().budget().reset_limits(cpu, 41_943_040);
        }
        eprintln!("SUPPLY_TRACE begin {label}");
        let result = env.host().invoke_function(xdr::HostFunction::InvokeContract(call)).map_err(|error| error.error);
        eprintln!("SUPPLY_TRACE end {label}");
        if cpu_limit.is_some() {
            env.cost_estimate().budget().reset_unlimited();
        }
        match &result {
            Ok(value) => report_xdr("controller-return", value),
            Err(error) => eprintln!("SUPPLY_TRACE result {label} {error:?}"),
        }
        let snapshot = ledger(&env);
        if label == "signed-controller-accepted" || label == "signed-controller-rejected" {
            report_rows("ledger-after", &snapshot);
        }
        let status = snapshot.get(&nonce_key).and_then(|(_, ttl)| *ttl)
            .map(|ttl| ttl.to_string()).unwrap_or_else(|| "absent".into());
        eprintln!("SUPPLY_TRACE nonce {label} {nonce} {status}");
        result""")


def extract(log, signed, linked_controller=False, linked_controller_exhaustion=False,
            linked_isolation=False, isolation_cuts=(), linked_pause=False, pause_cuts=(), warm_controller=False,
            protocol_label=None, owner_errors=False):
    traces = {}
    current = None
    observations = {}
    for line in log.splitlines():
        if "SUPPLY_TRACE " not in line:
            continue
        row = line.split("SUPPLY_TRACE ", 1)[1]
        if row.startswith("begin "):
            if current is not None or row[6:] in traces:
                raise RuntimeError("unexpected nested or duplicate trace")
            current = row[6:]
            traces[current] = []
        elif row.startswith("end "):
            if row[4:] != current:
                raise RuntimeError("trace boundaries do not match")
            current = None
        elif current is not None:
            traces[current].append(row)
        elif row.startswith(("nonce ", "xdr ", "credential ", "result ")):
            parts = row.split(" ")
            if parts[1].startswith("signed-"):
                observations.setdefault(parts[1], []).append(" ".join([parts[0], *parts[2:]]))
    labels = (
        {"signed-accepted", "signed-rejected", "signed-replayed", "signed-expired",
         "signed-bad-signature", "signed-exhausted"}
        if signed else {"accepted", "rejected", "exhausted"}
    )
    if linked_isolation:
        labels = {ISOLATION, *(label for label, _, _ in isolation_cuts)}
        if warm_controller:
            labels.add(WARM_CONTROLLER)
        if protocol_label:
            labels.add(protocol_label)
        if owner_errors:
            labels.update(WARM_NFT_OWNER_FAILURES)
    elif linked_pause:
        labels = {PAUSE, *(label for label, _, _ in pause_cuts)}
    elif linked_controller:
        labels = {"signed-controller-accepted", "signed-controller-rejected"}
        if linked_controller_exhaustion:
            labels.add("signed-controller-exhausted")
    if current is not None or set(traces) != labels:
        raise RuntimeError("fixture did not produce complete invocations")
    if signed or linked_controller:
        for label, rows in traces.items():
            rows.extend(observations.get(label, []))
        return traces
    renew_pair_and_write = ["extend_contract_data_ttl", "extend_contract_data_ttl",
                            "put_contract_data"]
    entry = ["require_auth", "extend_current_contract_instance_and_code_ttl"]
    expected = {
        "accepted": entry + renew_pair_and_write + ["contract_event"],
        "rejected": entry + renew_pair_and_write * 2 + ["fail_with_error"],
        "exhausted": entry + renew_pair_and_write,
    }
    relevant = {name for names in expected.values() for name in names}
    call_prefix = 'host TraceEvent::EnvCall("'
    for label, rows in traces.items():
        calls = [row[len(call_prefix):].split('"', 1)[0]
                 for row in rows if row.startswith(call_prefix)]
        effects = [call for call in calls if call in relevant]
        if effects != expected[label]:
            raise RuntimeError(f"{label} fixture Host effects changed: {effects}")
        if label == "exhausted" and not any("Error(Budget, ExceededLimit)" in row for row in rows):
            raise RuntimeError("native budget fixture did not report ExceededLimit")
        if not any(row.startswith("charge ") for row in rows):
            raise RuntimeError(f"{label} fixture did not produce metering records")
    return traces


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host-crate", type=pathlib.Path, required=True,
                        help="Cargo registry archive for the pinned soroban-env-host")
    parser.add_argument("--output", type=pathlib.Path, required=True)
    fixture = parser.add_mutually_exclusive_group()
    fixture.add_argument("--signed-wasm", type=pathlib.Path,
                        help="Freshly built Pool Wasm for classic-account auth and VM refunds")
    fixture.add_argument("--ceiling-wasm", type=pathlib.Path,
                        help="Freshly built Pool Wasm for the accrual ceiling event trace")
    fixture.add_argument("--linked-controller-wasm-dir", type=pathlib.Path,
                         help="Directory of release Wasm artifacts for the signed Controller fixture")
    parser.add_argument("--linked-controller-cpu-limit", type=int,
                        help="Also test a signed Controller CPU cut in the payload stage or after the Pool returns")
    parser.add_argument("--pool-owner-auth", action="store_true",
                        help="Keep the direct Pool owner authorization charges in the signed Controller fixtures")
    parser.add_argument("--pool-executable-ttl", action="store_true",
                        help="Keep the Pool executable TTL storage rows and charges in a linked Controller fixture")
    parser.add_argument("--linked-isolation", action="store_true",
                        help="Trace the enforcing Controller two-market isolation fixture")
    parser.add_argument("--linked-controller-warm", action="store_true",
                        help="Also trace a second Supply into the same existing positions and usage rows")
    parser.add_argument("--linked-controller-delegate", action="store_true",
                        help="Use an active delegate for the second linked Supply")
    parser.add_argument("--linked-controller-delegate-ttl-baseline", type=pathlib.Path,
                        help="Cut manager and grant TTL renewals from a successful delegate trace")
    parser.add_argument("--linked-nft-owner-ttl-baseline", type=pathlib.Path,
                        help="Cut the Position NFT owner TTL renewal in a successful warm trace")
    parser.add_argument("--linked-nft-growth-baseline", type=pathlib.Path,
                        help="Cut NFT VM admission and both MemAlloc lanes using a warm growth trace")
    parser.add_argument("--linked-nft-import-baseline", type=pathlib.Path,
                        help="Cut each import-symbol charge before registration and protocol admission")
    parser.add_argument("--linked-nft-protocol-fixture", type=pathlib.Path,
                        help="Replace the NFT executable in an extra warm run with a Host import-rejection test module")
    parser.add_argument("--linked-nft-link-error", choices=("missing", "signature"),
                        help="Expected Wasmi link rejection of the replacement NFT module")
    parser.add_argument("--linked-nft-admission-error", choices=("metadata", "export-limit"),
                        help="Expected Host module admission rejection of the replacement NFT")
    parser.add_argument("--linked-nft-instantiation-error", choices=("start", "data", "elements"),
                        help="Expected rejection after the replacement NFT's initial memory growth")
    parser.add_argument("--linked-nft-protocol-baseline", type=pathlib.Path,
                        help="Cut the Controller's resumed panic import dispatch using a retired-import baseline")
    parser.add_argument("--linked-nft-wasmi-crate", type=pathlib.Path,
                        help="Record typed resumed VM fuel blocks from the pinned Wasmi archive and run the fuel cut")
    parser.add_argument("--linked-nft-owner-success", action="store_true",
                        help="Record entry and exit fuel around a successful Position NFT lookup")
    parser.add_argument("--linked-nft-owner-errors", action="store_true",
                        help="Exercise missing and malformed Owner rows on the warm linked Supply path")
    parser.add_argument("--linked-nft-code-baseline", type=pathlib.Path,
                        help="Cut deserialization of the selected NFT code row in a warm trace")
    parser.add_argument("--linked-nft-instance-baseline", type=pathlib.Path,
                        help="Cut deserialization of the NFT instance row in a warm trace")
    parser.add_argument("--linked-controller-warm-baseline", type=pathlib.Path,
                        help="Cut the final value copy in the existing Controller position-map write")
    parser.add_argument("--linked-controller-read-baseline", type=pathlib.Path,
                        help="Cut existing SupplyPositions and the first SpokeUsage cold read")
    parser.add_argument("--linked-controller-read-ttl-baseline", type=pathlib.Path,
                        help="Cut the AccountMeta and first SpokeUsage TTL imports in the warm fixture")
    parser.add_argument("--linked-pause", action="store_true",
                        help="Trace the enforcing Controller's cold has and warm get of Paused")
    parser.add_argument("--linked-pause-baseline", type=pathlib.Path,
                        help="Use a complete pause trace to calibrate a CPU cut at each warm get charge")
    parser.add_argument("--linked-pause-has-cuts", action="store_true",
                        help="Also cut CPU at every charge in cold has, including initialization")
    parser.add_argument("--linked-isolation-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to calibrate second-market ValDeser cuts")
    parser.add_argument("--linked-isolation-memory-cuts", action="store_true",
                        help="Also cut the normal memory budget at both second-market ValDeser charges")
    parser.add_argument("--linked-pool-write-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to calibrate a CPU cut in the second Pool write")
    parser.add_argument("--linked-pool-event-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to cut the final Pool event buffer copy")
    parser.add_argument("--linked-controller-conversion-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to cut the final scalar copy of the position-map conversion")
    parser.add_argument("--linked-controller-write-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to cut the final comparison in the Controller map write")
    parser.add_argument("--linked-controller-event-baseline", type=pathlib.Path,
                        help="Use a successful isolation trace to cut the final Controller event buffer copy")
    args = parser.parse_args()
    if args.pool_owner_auth and (args.linked_controller_wasm_dir is None or args.linked_controller_cpu_limit is not None
                                 or args.linked_isolation or args.linked_pause):
        parser.error("--pool-owner-auth requires the signed Controller fixtures")
    if args.pool_executable_ttl and (args.linked_controller_wasm_dir is None or args.linked_controller_cpu_limit is not None
                                     or args.linked_isolation_baseline or args.linked_pool_write_baseline or args.linked_pool_event_baseline
                                     or args.linked_controller_conversion_baseline or args.linked_controller_write_baseline
                                     or args.linked_controller_event_baseline or args.linked_pause or args.pool_owner_auth):
        parser.error("--pool-executable-ttl requires an uncut linked Controller fixture")
    if args.linked_pause_baseline is not None and not args.linked_pause:
        parser.error("--linked-pause-baseline requires --linked-pause")
    if args.linked_pause_has_cuts and args.linked_pause_baseline is None:
        parser.error("--linked-pause-has-cuts requires --linked-pause-baseline")
    pause_cuts = (pause_cpu_limits(args.linked_pause_baseline, args.linked_pause_has_cuts)
                  if args.linked_pause_baseline else ())
    if args.linked_pause and (args.linked_controller_wasm_dir is None or
                              args.linked_controller_cpu_limit is not None or args.linked_isolation):
        parser.error("--linked-pause requires linked Controller artifacts and its own fixture")
    if args.linked_isolation_baseline is not None and not args.linked_isolation:
        parser.error("--linked-isolation-baseline requires --linked-isolation")
    if args.linked_isolation_memory_cuts and args.linked_isolation_baseline is None:
        parser.error("--linked-isolation-memory-cuts requires --linked-isolation-baseline")
    if args.linked_pool_write_baseline is not None and not args.linked_isolation:
        parser.error("--linked-pool-write-baseline requires --linked-isolation")
    if args.linked_pool_event_baseline is not None and not args.linked_isolation:
        parser.error("--linked-pool-event-baseline requires --linked-isolation")
    if args.linked_controller_conversion_baseline is not None and not args.linked_isolation:
        parser.error("--linked-controller-conversion-baseline requires --linked-isolation")
    if args.linked_controller_write_baseline is not None and not args.linked_isolation:
        parser.error("--linked-controller-write-baseline requires --linked-isolation")
    if args.linked_controller_event_baseline is not None and not args.linked_isolation:
        parser.error("--linked-controller-event-baseline requires --linked-isolation")
    isolation_cuts = (isolation_deser_limits(args.linked_isolation_baseline, args.linked_isolation_memory_cuts)
                      if args.linked_isolation_baseline else ())
    if args.linked_pool_write_baseline:
        isolation_cuts += (supply_stage_cpu_limit(
            args.linked_pool_write_baseline, "put_contract_data", 2, POOL_WRITE_CUT),)
    if args.linked_pool_event_baseline:
        isolation_cuts += (supply_stage_cpu_limit(
            args.linked_pool_event_baseline, "contract_event", 1, POOL_EVENT_CUT, ("2", "49")),)
    if args.linked_controller_conversion_baseline:
        isolation_cuts += (supply_stage_cpu_limit(
            args.linked_controller_conversion_baseline, "put_contract_data", 3, CONTROLLER_CONVERSION_CUT,
            ("2", "16"), controller=True, stop_marker="xdr insert-key "),)
    if args.linked_controller_write_baseline:
        isolation_cuts += (supply_stage_cpu_limit(args.linked_controller_write_baseline, "put_contract_data", 3,
                                                CONTROLLER_WRITE_CUT, ("3", "36"), controller=True),)
    if args.linked_controller_event_baseline:
        isolation_cuts += (supply_stage_cpu_limit(args.linked_controller_event_baseline, "contract_event", 1,
                                                CONTROLLER_EVENT_CUT, ("2", "49"), controller=True),)
    if args.linked_controller_warm and (not args.linked_isolation or isolation_cuts):
        parser.error("--linked-controller-warm requires --linked-isolation and its own cut baseline")
    if args.linked_controller_warm_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-controller-warm-baseline requires --linked-controller-warm")
        isolation_cuts += (supply_stage_cpu_limit(
            args.linked_controller_warm_baseline, "put_contract_data", 3, WARM_WRITE_CUT,
            ("2", "16"), controller=True, stop_marker="xdr write-key ", scope=WARM_CONTROLLER),)
    if args.linked_controller_read_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-controller-read-baseline requires --linked-controller-warm")
        isolation_cuts += controller_read_cuts(args.linked_controller_read_baseline)
    if args.linked_controller_read_ttl_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-controller-read-ttl-baseline requires --linked-controller-warm")
        isolation_cuts += controller_read_ttl_cuts(args.linked_controller_read_ttl_baseline)
    if args.linked_controller_delegate and not args.linked_controller_warm:
        parser.error("--linked-controller-delegate requires --linked-controller-warm")
    if args.linked_controller_delegate_ttl_baseline:
        if not args.linked_controller_delegate:
            parser.error("--linked-controller-delegate-ttl-baseline requires --linked-controller-delegate")
        isolation_cuts += controller_delegate_ttl_cuts(args.linked_controller_delegate_ttl_baseline)
    if args.linked_nft_owner_ttl_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-nft-owner-ttl-baseline requires --linked-controller-warm")
        isolation_cuts += (nft_owner_ttl_cut(args.linked_nft_owner_ttl_baseline),)
    if args.linked_nft_growth_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-nft-growth-baseline requires --linked-controller-warm")
        isolation_cuts += nft_growth_cuts(args.linked_nft_growth_baseline)
    if args.linked_nft_import_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-nft-import-baseline requires --linked-controller-warm")
        isolation_cuts += nft_import_cuts(args.linked_nft_import_baseline)
    if args.linked_nft_protocol_fixture and not args.linked_controller_warm:
        parser.error("--linked-nft-protocol-fixture requires --linked-controller-warm")
    fixture_label = None
    rejection = [(stage, value) for stage, value in (
        ("link", args.linked_nft_link_error), ("module", args.linked_nft_admission_error),
        ("instance", args.linked_nft_instantiation_error),
    ) if value]
    if len(rejection) > 1:
        parser.error("select only one NFT rejection stage")
    if args.linked_nft_instantiation_error in ("data", "elements") and not args.linked_nft_wasmi_crate:
        parser.error("segment rejection requires the pinned Wasmi archive for the typed trace")
    if rejection:
        if not args.linked_nft_protocol_fixture or args.linked_nft_protocol_baseline:
            parser.error("the expected NFT rejection requires a fixture and a standalone run")
        (stage, kind), = rejection
        fixture_label = f"{WARM_CONTROLLER}-nft-{stage}-{kind}"
    elif args.linked_nft_protocol_fixture:
        fixture_label = WARM_NFT_PROTOCOL_REJECTION
    if args.linked_nft_protocol_baseline:
        if not args.linked_nft_protocol_fixture:
            parser.error("--linked-nft-protocol-baseline requires --linked-nft-protocol-fixture")
        isolation_cuts += (nft_resumed_dispatch_cut(args.linked_nft_protocol_baseline),)
        if args.linked_nft_wasmi_crate:
            isolation_cuts += nft_resumed_fuel_cuts(args.linked_nft_protocol_baseline)
    if args.linked_nft_wasmi_crate and not args.linked_nft_protocol_fixture:
        parser.error("--linked-nft-wasmi-crate requires --linked-nft-protocol-fixture")
    if (args.linked_nft_owner_success or args.linked_nft_owner_errors) and not args.linked_controller_warm:
        parser.error("linked NFT owner traces require --linked-controller-warm")
    if args.linked_nft_code_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-nft-code-baseline requires --linked-controller-warm")
        isolation_cuts += (nft_ledger_deser_cut(args.linked_nft_code_baseline, "code", WARM_NFT_CODE_CUT),)
    if args.linked_nft_instance_baseline:
        if not args.linked_controller_warm:
            parser.error("--linked-nft-instance-baseline requires --linked-controller-warm")
        isolation_cuts += (nft_ledger_deser_cut(args.linked_nft_instance_baseline, "instance", WARM_NFT_INSTANCE_CUT),)
    if args.linked_isolation and (args.linked_controller_wasm_dir is None or
                                  args.linked_controller_cpu_limit is not None):
        parser.error("--linked-isolation requires linked Controller artifacts and no CPU cut")
    if args.linked_controller_cpu_limit is not None and (
        args.linked_controller_wasm_dir is None or not 0 < args.linked_controller_cpu_limit < 2**64
    ):
        parser.error("--linked-controller-cpu-limit requires linked Controller artifacts and a positive u64")
    lock = tomllib.loads((ROOT / "Cargo.lock").read_text())
    pin, = (pkg for pkg in lock["package"] if pkg["name"] == "soroban-env-host")
    if hashlib.file_digest(args.host_crate.open("rb"), "sha256").hexdigest() != pin["checksum"]:
        raise RuntimeError("Host archive differs from Cargo.lock")
    with tempfile.TemporaryDirectory(prefix="lending-native-trace-") as directory:
        temp = pathlib.Path(directory)
        with tarfile.open(args.host_crate) as archive:
            archive.extractall(temp, filter="data")
        host = temp / f"soroban-env-host-{pin['version']}"
        work = temp / "lending"
        files = subprocess.check_output(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=ROOT)
        for name in files.decode().split("\0"):
            if name and (ROOT / name).is_file():
                dest = work / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / name, dest)
        linked_controller = args.linked_controller_wasm_dir is not None
        if args.ceiling_wasm:
            instrument_charges_and_host_calls(host)
            instrument_ceiling_fixture(work)
        else:
            instrument(host, work, args.signed_wasm is not None or linked_controller)
        command = ["cargo", "--config", f'patch.crates-io.soroban-env-host.path="{host}"',
                   "test", "--offline", "--target-dir", str(ROOT / "target")]
        if args.linked_nft_wasmi_crate:
            wasmi_pin, = (pkg for pkg in lock["package"] if pkg["name"] == "soroban-wasmi")
            with args.linked_nft_wasmi_crate.open("rb") as archive_file:
                if hashlib.file_digest(archive_file, "sha256").hexdigest() != wasmi_pin["checksum"]:
                    raise RuntimeError("Wasmi archive differs from Cargo.lock")
            with tarfile.open(args.linked_nft_wasmi_crate) as archive:
                archive.extractall(temp, filter="data")
            wasmi = temp / f"soroban-wasmi-{wasmi_pin['version']}"
            command[1:1] = ["--config", f'patch.crates-io.soroban-wasmi.path="{wasmi}"']
        env = os.environ.copy()
        if linked_controller:
            if args.linked_isolation:
                protocol_fixture = ((args.linked_controller_wasm_dir / "position_nft.wasm",
                                     args.linked_nft_protocol_fixture, fixture_label)
                                    if fixture_label else None)
                instrument_linked_isolation(host, work, isolation_cuts, protocol_fixture,
                                            args.linked_nft_owner_success, args.linked_nft_owner_errors)
                if args.linked_nft_wasmi_crate:
                    instrument_resumed_wasmi_fuel(host, wasmi)
                    instrument_wasmi_initializers(wasmi)
                if args.linked_controller_delegate:
                    instrument_linked_delegate(work)
                command += ["-p", "test-harness", "--test", "supply_linked_wasm",
                            ("supply_two_existing_markets_after_isolation_reads" if args.linked_controller_warm
                             else "supply_two_markets_after_isolation_reads")]
            elif args.linked_pause:
                instrument_linked_pause(host, work, pause_cuts)
                command += ["-p", "test-harness", "--test", "supply_linked_wasm",
                            "supply_compiled_pause_precedes_authorization_and_payment_validation"]
            else:
                instrument_linked_controller(host, work, args.linked_controller_cpu_limit)
                command += ["-p", "test-harness", "--test", "supply_authorization_linked_wasm",
                            "signed_supply_restores_nonce_on_late_rejection_then_commits"]
            if args.pool_executable_ttl:
                instrument_executable_ttl(host)
            env["LENDING_PROOF_WASM_DIR"] = str(args.linked_controller_wasm_dir.resolve(strict=True))
            env["POOL_WASM_PATH"] = str(pathlib.Path(env["LENDING_PROOF_WASM_DIR"]) / "pool.wasm")
        elif args.signed_wasm is not None:
            command += ["-p", "pool", "--lib", "test_supply_signed_owner_vm_nonce_rollback"]
            env["LENDING_SIGNED_POOL_WASM"] = str(args.signed_wasm.resolve(strict=True))
        elif args.ceiling_wasm:
            command += ["-p", "pool", "--lib", CEILING_FIXTURE]
            env["LENDING_CEILING_WASM"] = str(args.ceiling_wasm.resolve(strict=True))
        else:
            command += ["-p", "pool", "--lib", FIXTURE]
        command += ["--", "--nocapture", "--test-threads=1"]
        if args.signed_wasm is not None or linked_controller:
            command.append("--ignored")
        execution = subprocess.run(command, cwd=work, stdout=subprocess.PIPE, env=env,
                                   stderr=subprocess.STDOUT, text=True)
        args.output.write_text(execution.stdout)
        execution.check_returncode()
        if args.ceiling_wasm:
            traces = extract_ceiling(execution.stdout)
        else:
            traces = extract(execution.stdout, args.signed_wasm is not None, linked_controller,
                             args.linked_controller_cpu_limit is not None, args.linked_isolation, isolation_cuts,
                             args.linked_pause, pause_cuts, args.linked_controller_warm,
                             fixture_label, args.linked_nft_owner_errors)
            if args.pool_owner_auth:
                traces = extract_pool_owner_authorization(traces)
            elif args.pool_executable_ttl:
                traces = extract_pool_executable_ttl(traces)
        args.output.write_text("".join(
            f"begin {label}\n" + "\n".join(rows) + f"\nend {label}\n"
            for label, rows in traces.items()
        ))
        for label, rows in traces.items():
            print(f"{label}: {sum(row.startswith('charge ') for row in rows)} charge attempts")


if __name__ == "__main__":
    main()
