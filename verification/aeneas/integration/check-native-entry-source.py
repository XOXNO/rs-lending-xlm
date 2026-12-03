#!/usr/bin/env python3
"""Check the pinned native entry, fuel, and rollback source used by the Lean models."""

from pathlib import Path
import re
import runpy
import tarfile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
pinned_archive = runpy.run_path(str(HERE / "audit-native-supply-unwind.py"))["pinned_crate_archive"]


def compact(text):
    return re.sub(r"\s+", "", re.sub(r"//[^\n]*", "", text))


def ordered(text, fragments, label):
    remaining = compact(text)
    for fragment in fragments:
        _, found, remaining = remaining.partition(compact(fragment))
        if not found:
            raise SystemExit(f"{label}: missing or out-of-order source fragment {fragment!r}")


def source(crate, archive_name, path):
    with tarfile.open(crate) as archive:
        return archive.extractfile(f"{archive_name}/{path}").read().decode()


def check(package, path, *fragments):
    archive, name = pinned_archive(package)
    ordered(source(archive, name, path), fragments, f"{package}/{path}")


def main():
    runpy.run_path(str(HERE / "check-repay-native-source.py"))["verify"]()
    check("soroban-sdk-macros", "src/derive_fn.rs", "let ident = format_ident!(\"arg_{}\", i);",
          "unwrap_optimized(", "try_from_val_for_contract_fn(", ".multiunzip();",
          "pub fn #invoke_raw(", "#env_call #(#wrap_calls),*")
    check("soroban-sdk", "src/address.rs", "impl TryFromVal<Env, AddressObject> for Address",
          "Address::unchecked_new(env.clone(), *val)", "impl TryFromVal<Env, Val> for Address",
          "AddressObject::try_from_val(env, val)?")
    check("soroban-env-common", "src/wrapper_macros.rs", "impl TryFrom<$crate::Val> for $T",
          "ValConvert>::try_convert(v)", "fn try_from_val(_env: &E, val: &$crate::Val)",
          "Self::try_from(*val)")
    check("soroban-sdk", "src/unwrap.rs", "impl<T, E: core::fmt::Debug> UnwrapOptimized for Result<T, E>",
          'cfg(target_family = "wasm")', "Err(_) => core::arch::wasm32::unreachable()")
    check("soroban-env-common", "src/val.rs", "U64Small = 6", "U64Object = 64", "AddressObject = 77")
    check("soroban-env-common", "src/convert.rs", "TryFromVal<E, Val> for u64",
          "if let Ok(so) = U64Small::try_from(val)", "let obj = val.try_into()?;",
          "Ok(env.obj_to_u64(obj).map_err(Into::into)?)")
    check("soroban-env-common", "src/error.rs", "TrapCode::UnreachableCodeReached => ScErrorCode::InvalidAction",
          "TrapCode::OutOfFuel", "return Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)",
          "return Error::from_type_and_code(ScErrorType::WasmVm, ec);")
    check("soroban-wasmi", "src/store.rs", "fn sufficient_fuel(&self, delta: u64)",
          ".checked_sub(delta)", ".ok_or(TrapCode::OutOfFuel)",
          "fn consume_fuel(&mut self, delta: u64)", "self.remaining = self.remaining.checked_sub(delta)",
          ".ok_or(TrapCode::OutOfFuel)?;", "Ok(self.remaining)")
    check("soroban-wasmi", "src/engine/executor.rs", "match *self.ip.get()",
          "Instr::BrIfNez(offset) => self.visit_br_if_nez(offset)",
          "Instr::Unreachable => self.visit_unreachable()?",
          "Instr::ConsumeFuel(block_fuel) => self.visit_consume_fuel(block_fuel)?",
          "fn branch_to(&mut self, offset: BranchOffset)", "self.ip.offset(offset.to_i32() as isize)",
          "fn visit_unreachable(&mut self)", "Err(TrapCode::UnreachableCodeReached)",
          "fn visit_consume_fuel(&mut self, block_fuel: BlockFuel)",
          "self.ctx.fuel_mut().consume_fuel(block_fuel.to_u64())?;", "self.try_next_instr()",
          "fn visit_br_if_nez(&mut self, offset: BranchOffset)", "let condition = self.sp.pop_as();",
          "if condition { self.branch_to(offset)", "else { self.next_instr()",
          "fn visit_local_get(&mut self, local_depth: LocalDepth)",
          "let value = self.sp.nth_back(local_depth.to_usize());", "self.sp.push(value);",
          "fn visit_local_tee(&mut self, local_depth: LocalDepth)",
          "let new_value = self.sp.last();", "self.sp.set_nth_back(local_depth.to_usize(), new_value);")
    check("soroban-wasmi", "src/engine/stack/values/mod.rs", "pub fn prepare_wasm_call(",
          "self.reserve(max_stack_height)?;", "let len_locals = header.len_locals();",
          "self.extend_zeros(len_locals);")
    check("soroban-env-host", "src/vm.rs", "fn metered_func_call(",
          ".add_fuel_to_vm(host)?;", "let res = func.call(",
          ".return_fuel_to_host(host)?;", "if let Err(e) = res", "let err = code.into();",
          "return Err(he);")
    check("soroban-env-host", "src/vm/fuel_refillable.rs", "fn add_fuel_to_vm(",
          "let fuel = host.as_budget().get_wasmi_fuel_remaining()?;", "self.add_fuel(fuel)",
          "fn return_fuel_to_host(", "let fuel = self.fuel_consumed()?;",
          ".bulk_charge(ContractCostType::WasmInsnExec, fuel, None)?;", "self.reset_fuel()")
    check("soroban-env-host", "src/vm/dispatch.rs", "host.trace_env_call(",
          "FuelRefillable::return_fuel_to_host(&mut caller, &host)",
          "host.charge_budget(ContractCostType::DispatchHostFunction, None)?;",
          "FuelRefillable::add_fuel_to_vm(caller, &host)")
    check("soroban-env-host", "src/host/frame.rs", "fn pop_context(",
          "self.try_borrow_storage_mut()?.map = rp.storage;",
          "self.try_borrow_events_mut()?.rollback(rp.events)?;",
          ".pop_frame(self, auth_snapshot)?;", "self.as_budget().refund_mem_bytes(ctx.linear_mem_charged)?;",
          "if res.is_err() { self.pop_context(Some(rp))?")
    check("soroban-env-host", "src/e2e_invoke.rs", "host.invoke_function(host_function)",
          "host.try_finish()?", "if encoded_invoke_result.is_ok()",
          "ledger_changes: vec![], encoded_contract_events: vec![]")

    entries = ROOT / "contracts/controller/src/lib.rs"
    ordered(entries.read_text(), (
        "fn supply(", "caller: Address", "account_id: u64", "spoke_id: u32", "assets: Vec<(HubAssetKey, i128)>",
        "positions::supply_entrypoint(env, caller, account_id, spoke_id, assets)",
        "fn clean_bad_debt(env: Env, caller: Address, account_id: u64)",
        "positions::liquidation::process_clean_bad_debt(&env, &caller, account_id);",
        "#[only_owner] fn force_socialize_bad_debt(env: Env, account_id: u64)",
        "positions::liquidation::process_force_socialize_bad_debt(&env, account_id)",
    ), str(entries))
    supply = ROOT / "contracts/controller/src/positions/supply_entry.rs"
    ordered(supply.read_text(), ("#[when_not_paused]", "fn supply(", "process_supply(",
            "validation::require_authorized_caller(env, caller);",
            "payments::aggregate_positive_payments(env, assets);"), str(supply))
    print("Reviewed SDK argument ordering and Protocol 28 fuel, frame rollback, and publication source match Cargo.lock")


if __name__ == "__main__":
    main()
