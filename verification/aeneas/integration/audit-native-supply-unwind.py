#!/usr/bin/env python3
"""Reproduce the reviewed Protocol 28 Supply unwind LLBC."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tomllib
import tempfile


HOST_REVISION = "5061e9c40ce6fc74ade9b9b3b49465b0cf7fdccb"
EVENT_WRAPPER = """
#[allow(dead_code)]
pub(crate) fn native_finish_probe(host: Host) -> Result<(Storage, Events), HostError> {
    host.try_finish()
}
"""
EVENT_INCLUDE = (
    "host::native_finish_probe", "host::_::try_finish",
    "events::internal::_::externalize", "events::internal::_::to_xdr",
    "events::internal::InternalEventsBuffer", "events::internal::InternalContractEvent",
    "events::internal::InternalEvent", "events::internal::EventError",
    "events::internal::_::rollback", "host::_::with_debug_mode",
    "host::_::with_debug_mode_allowing_new_objects",
    "host::conversion::_::vecobject_to_scval_vec", "host_object::_::visit_obj",
    "host_object::_::visit_obj_untyped", "host::_::charge_budget",
)
EVENT_DECLARATIONS = {
    "native_finish_probe": "0562a296d4d53d19583ae9dd6b5ed39456d06069f59809d2539d3661980f834b",
    "try_finish": "3a62090402d50cdcbd035b5fc031b5b117b886c2aa2b3b10f9572c0a78f7e90b",
    "externalize": "21fdb16c97233064a161ab322d3efc06dd986882888512bfd145ac1cd3266a51",
    "soroban_env_host::events::internal::{InternalContractEvent}::to_xdr":
        "b97c8e6a089c5e5d9402926cbc6ed185ec917912fe5cf2039b40724a79d6b876",
    "vecobject_to_scval_vec": "d62003973c08300d0e0157632d55df74de2c6c2116b8e325ce96318910ff572a",
    "visit_obj": "b07a8ba2a39e6b126f35c3241e9dd5cd7173a8b06a397a74d4cf931c874d0cbb",
    "visit_obj_untyped": "7dd6646e893bcca32e3bccce64bdec78d4c38e41ed5d507849d7bce906c37754",
    "charge_budget": "c4be0c206331b64f3f013a0510c5531bb2615646572debaf11b6a6368cfdf886",
    "with_debug_mode": "9a426a3111a010cf4a8b21efd867ae34345f45056cd390a3f1738ec884384f81",
    "with_debug_mode_allowing_new_objects": "5756436dc896ae585d8afb509364ed8fdab8813c1482c39fc81fd20ef8e7e26e",
}
MINT_METER_SOURCES = {
    "conversion.rs": "f37900ebd42eec74d4bed2303c6d031799d42eca21f392ffb66ae376064c3af0",
    "declared_size.rs": "9d4398a093cbe85806ce7b327b8837502c229fde3051ff303176255f822071f0",
    "metered_map.rs": "f81c4b76b8487f4f6d849751cd26353bf8778ecf0916266cf2e5fb09fd2e5b5c",
    "metered_clone.rs": "e987eab2736380414d73d6d353743c42410751fac027630a9172fd6e812c1469",
}
FRAME_WRAPPER = """
#[allow(dead_code)]
pub(crate) fn native_frame_memory_probe(
    host: &mut Host, current: usize, desired: usize, maximum: Option<usize>, frame: Frame,
) -> Result<Val, HostError> {
    let mark = host.current_frame_linear_mem_charged()?;
    let _ = wasmi::ResourceLimiter::memory_growing(host, current, desired, maximum);
    let initial = host.reclaim_frame_linear_mem_since(mark)?;
    host.with_frame_and_initial_mem_charge(initial, frame, || Ok(Val::VOID.into()))
}

#[allow(dead_code)]
pub(crate) fn native_frame_dispatch_probe(
    host: &Host, contract: &ContractId, function: &Symbol, args: &[Val],
) -> Result<Val, HostError> {
    host.call_contract_fn(contract, function, args, false)
}
"""
FRAME_ROOTS = ("host::frame::native_frame_memory_probe", "host::frame::native_frame_dispatch_probe")
FRAME_INCLUDE = (
    *FRAME_ROOTS, "host::frame::_::call_contract_fn",
    "host::frame::_::current_frame_linear_mem_charged",
    "host::frame::_::reclaim_frame_linear_mem_since",
    "host::frame::_::charge_current_frame_linear_mem",
    "host::frame::_::with_frame_and_initial_mem_charge",
    "host::frame::_::push_context", "host::frame::_::pop_context",
    "host::frame::Context", "host::frame::Frame",
    "budget::wasmi_helper::_::memory_growing", "budget::_::refund_mem_bytes",
)
FRAME_DECLARATIONS = {
    "native_frame_memory_probe": "a15986bee87bea6aaed7855c24ab239c8e77f0030d768fd528ceb98fc1759705",
    "native_frame_dispatch_probe": "eb517f0d5e16784c612e354cedbf493646eb39b34860ea67bc5170dd29009ae0",
    "call_contract_fn": "911402f1ae06023403ecd53eb618bf6c07f1e1aa7cb86848a6431175f257b5aa",
    "current_frame_linear_mem_charged": "3c7d06add1849365527ed3c11e17168569dedbbe68eeb42324fc310ead2aa38c",
    "reclaim_frame_linear_mem_since": "c66790669215314381d0e318efd10b8d7ba77668791fec4f385000f1072d0f88",
    "charge_current_frame_linear_mem": "7531bb46eab1f3a261feb4a767b6efbbd406c50f7f928a274897a79102d44eb0",
    "with_frame_and_initial_mem_charge": "4db01b38580b1fce94f5dda902157df287b6b3197b8ccdaf902777e30527fa8c",
    "push_context": "78bdadaa085add522a8bbc0942ccc9c2045859a0aacfbd5c638bf49ecde86104",
    "pop_context": "c5a121962a93634015bb7ec7026daaca23a645f6bf2b2686f40860e463de8ea0",
    "memory_growing": "f937d568a3c33ca5e18c467d91665614d578232ee38496be989cc8143073ca3d",
    "refund_mem_bytes": "e4b28bdabcb902a74429ad1ee5dc1e5f6c3f815c3551824ce980975cfeb05aa5",
}
IMPORT_ROOTS = ("vm::dispatch::get_contract_data", "vm::dispatch::call",
                "vm::dispatch::try_call", "vm::dispatch::fail_with_error")
IMPORT_DECLARATIONS = {
    "soroban_env_host::vm::dispatch::get_contract_data":
        "cddd23344e805cf302d2a648b5ee9c93c99b4f7d3faa101f2ab6aaca7432f38b",
    "soroban_env_host::vm::dispatch::call":
        "d147b4a6f5612be2e38d9c3a228102ea977f194c0184c944df47d3dabba109f3",
    "soroban_env_host::vm::dispatch::try_call":
        "efe3feb9489c14819b33bece3c9f3fdad6b407fd9afbe6ecd8c1d7e95a3d0c88",
    "soroban_env_host::vm::dispatch::fail_with_error":
        "b91173cbdc4befa556437c960bf7c5445c0995ec1ac045fe29372657126047ba",
}


VM_FIELDS = ("n_instructions", "n_functions", "n_globals", "n_table_entries", "n_types",
             "n_data_segments", "n_elem_segments", "n_imports", "n_exports", "n_data_segment_bytes")
VM_COSTS = {
    "VmInstantiation": 11, "VmCachedInstantiation": 12,
    **{f"{phase}Wasm{name}": start + i
       for phase, start in (("Parse", 23), ("Instantiate", 33))
       for i, name in enumerate(("Instructions", "Functions", "Globals", "TableEntries", "Types",
                                 "DataSegments", "ElemSegments", "Imports", "Exports", "DataSegmentBytes"))},
}


def project_vm_setup(host):
    """Project the exact ordered charge calls from the two pinned Rust methods."""
    parsed = (host / "vm/parsed_module.rs").read_text()
    parsed = re.sub(r"(?m)//[^\n]*", "", parsed)
    roots = {}
    for phase in ("parsing", "instantiation"):
        methods = re.findall(
            rf"pub fn charge_for_{phase}\([^\n]*\{{(.*?)\n    \}}", parsed, re.S)
        if len(methods) != 1:
            raise ValueError(f"reviewed native VM {phase} method changed")
        versioned = re.fullmatch(
            r"\s*(?:let budget = budget\.as_budget\(\);\s*)?match self \{\s*"
            r"Self::V0 \{ wasm_bytes \} => \{(.*?)\}\s*Self::V1\(inputs\) => \{(.*?)\}\s*"
            r"\}\s*Ok\(\(\)\)\s*", methods[0], re.S)
        if versioned is None:
            raise ValueError(f"unexpected control flow in native VM {phase}")
        calls = r"(?:budget\.charge|_host\.charge_budget)\(\s*ContractCostType::(\w+),\s*" \
                r"(None|Some\((?:\*wasm_bytes|inputs\.\w+) as u64\)),?\s*\)\?;"
        for version, body in enumerate(versioned.groups()):
            ordered = re.findall(calls, body)
            if len(ordered) != (1 if version == 0 else len(VM_FIELDS)) or re.sub(calls, "", body).strip():
                raise ValueError(f"unexpected VM {phase} V{version} charge body")
            fields = ", ".join(VM_FIELDS)
            args = "wasm_bytes: u64" if version == 0 else "inputs: [u64; 10]"
            for name, argument in ordered:
                if name not in VM_COSTS or (
                    argument.startswith("Some(inputs.") and argument.split(".")[1].split()[0] not in VM_FIELDS
                ):
                    raise ValueError(f"unrecognized VM cost input {name} {argument}; expected fields {fields}")
            entries = []
            for name, argument in ordered:
                value = argument.replace("*wasm_bytes as u64", "wasm_bytes")
                for i, field in enumerate(VM_FIELDS):
                    value = value.replace(f"inputs.{field} as u64", f"inputs[{i}]")
                entries.append(f"({VM_COSTS[name]}, {value})")
            root = f"{phase}_v{version}"
            roots[root] = (f"pub fn {root}({args}) -> [(u64, Option<u64>); {len(entries)}] {{\n"
                           f"    [{', '.join(entries)}]\n}}\n")
    return roots


def audit_host_import_abi(source, checked):
    """Check the ordered Lean ABI table against the Host macro input."""
    common = source / "soroban-env-common"
    checked('generate_call_macro_with_all_host_functions!("env.json");', (common / "src/env.rs").read_text())
    macro = (source / "soroban-env-macros/src/call_macro_with_all_host_functions.rs").read_text()
    checked("""let min_proto = f.min_supported_protocol;
            let max_proto = f.max_supported_protocol;""", macro)
    if macro.count("{ #export, #min_proto, #max_proto, fn #name(#(#args),*) -> #r#return }") != 2:
        raise ValueError("Host function macro no longer preserves protocol bounds")
    host_info = (source / "soroban-env-host/src/vm/func_info.rs").read_text()
    checked("call_macro_with_all_host_functions! { generate_host_function_infos }", host_info)
    checked("host_function_info_helper!{$mod_str, $fn_id, $args, $func_id, $($min_proto)?, $($max_proto)?},", host_info)
    if host_info.count("wrap: |linker| linker.func_wrap($mod_str, $fn_id, dispatch::$func_id),") != 4:
        raise ValueError("Host import wrapper changed")
    dispatch = (source / "soroban-env-host/src/vm/dispatch.rs").read_text()
    checked("""pub(crate) fn $fn_id(mut caller: wasmi::Caller<Host>, $($arg:i64),*) ->
                    Result<(i64,), Trap>""", dispatch)
    modules = []
    seen = set()

    def option(value):
        return "none" if value is None else f"some {value}"

    for module in json.loads((common / "env.json").read_text())["modules"]:
        rows = []
        for function in module["functions"]:
            symbol = module["export"], function["export"]
            if symbol in seen:
                raise ValueError(f"duplicate Host import symbol {symbol}")
            seen.add(symbol)
            lower = option(function.get("min_supported_protocol"))
            upper = option(function.get("max_supported_protocol"))
            rows.append(f"({json.dumps(symbol[1])}, {len(function['args'])}, {lower}, {upper})")
        groups = [", ".join(rows[i:i + 4]) for i in range(0, len(rows), 4)]
        modules.append(f"({json.dumps(module['export'])},\n      [" + ",\n       ".join(groups) + "])")
    lean = Path(__file__).with_name("NativeVmSetup.lean").read_text()
    table = re.findall(r"-- BEGIN PINNED HOST ABI\n(.*?)\n  -- END PINNED HOST ABI", lean, re.S)
    if table != ["  [ " + ",\n    ".join(modules) + " ]"]:
        raise ValueError("Lean Host ABI differs from pinned env.json")


def pinned_crate_archive(package_name, archive=None):
    lock = (Path(__file__).resolve().parents[3] / "Cargo.lock").read_text()
    package, = (row for row in tomllib.loads(lock)["package"] if row["name"] == package_name)
    version = package["version"]
    if archive is None:
        cargo = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
        archive = next(cargo.glob(f"registry/cache/*/{package_name}-{version}.crate"), None)
    if archive is None:
        raise ValueError(f"missing Cargo.lock archive for {package_name}-{version}")
    with archive.open("rb") as stream:
        if hashlib.file_digest(stream, "sha256").hexdigest() != package["checksum"]:
            raise ValueError(f"the {package_name} archive differs from Cargo.lock")
    return archive, f"{package_name}-{version}"


def project_wasmi_imports(archive, checked):
    """Project the decision order of the pinned Wasmi Linker::process_import."""
    archive, root = pinned_crate_archive("soroban-wasmi", archive)
    with tarfile.open(archive) as source:
        linker = source.extractfile(f"{root}/src/linker.rs").read().decode()
        signatures = source.extractfile(f"{root}/src/func/into_func.rs").read().decode()
        instantiate = source.extractfile(f"{root}/src/module/instantiate/mod.rs").read().decode()
        pre = source.extractfile(f"{root}/src/module/instantiate/pre.rs").read().decode()
        memory = source.extractfile(f"{root}/src/memory/mod.rs").read().decode()
    checked("type i64 = I64;", signatures)
    checked("""let signature = FuncType::new(
                    <Self::Params as WasmTypeList>::types(),
                    <Self::Results as WasmTypeList>::types(),
                );""", signatures)
    checked("""let func = HostFuncTrampolineEntity::wrap(&self.engine, func);
        let key = self.import_key(module, name);
        self.insert(key, Definition::HostFunc(func))?;""", linker)
    checked("return Err(LinkerError::DuplicateDefinition { import_name });", linker)
    checked(""".map(|import| self.process_import(&mut context, import))
            .collect::<Result<Vec<Extern>, Error>>()?;
        module.instantiate(context, externals)""", linker)
    checked(""".ok_or_else(|| LinkerError::missing_definition(&import))?;
        let invalid_type = || LinkerError::invalid_type_definition(&import, &resolved.ty(&context));
        match import.ty() {""", linker)
    checked("""if &found_type != expected_type {
                    return Err(LinkerError::func_type_mismatch(""", linker)
    for kind in ("table", "memory", "global"):
        checked(f".and_then(Extern::into_{kind})\n                    .ok_or_else(invalid_type)?;", linker)
    checked("""self.initialize_table_elements(&mut context, &mut builder)?;
        self.initialize_memory_data(&mut context, &mut builder)?;""", instantiate)
    checked("""dst_index
                    .checked_add(len_items)
                    .filter(|&max_index| max_index <= len_table)
                    .ok_or(InstantiationError::ElementSegmentDoesNotFit {""", instantiate)
    checked("memory.write(&mut *context, offset, bytes)?;", instantiate)
    checked(""".get_mut(offset..(offset + len_buffer))
            .ok_or(MemoryError::OutOfBoundsAccess)?;""", memory)
    checked("""if let Some(index) = self.start_fn() {
            return Err(InstantiationError::FoundStartFn { index });
        }""", pre)
    return {
        "import_link_error": """pub fn import_link_error(known: bool, is_function: bool, matches: bool) -> u64 {
    if !known { return 1; }
    if !is_function { return 2; }
    if !matches { return 3; }
    0
}
""",
        "initialization_range_fits": """pub fn initialization_range_fits(end: Option<u64>, limit: u64) -> bool {
    match end {
        Some(end) => end <= limit,
        None => false,
    }
}
""",
        "initialization_error": """pub fn initialization_error(elements_fit: bool, data_fits: bool, has_start: bool) -> u64 {
    if !elements_fit { return 1; }
    if !data_fits { return 2; }
    if has_start { return 3; }
    0
}
""",
    }


def project_module_admission(source, checked):
    """Project ordered checks on typed parser outputs in a production Host."""
    host = source / "soroban-env-host/src"
    parsed = (host / "vm/parsed_module.rs").read_text()
    checked("""Self::check_max_args(context, &module)?;
        let interface_version = Self::check_meta_section(context, curr_ledger_protocol, &module)?;""", parsed)
    checked("""let ScEnvMetaEntry::ScEnvMetaKindInterfaceVersion(v) =
                    context.map_err(env_meta_entry)?;
                Self::check_contract_interface_version(context, curr_ledger_protocol, &v)?;""", parsed)
    checked("ScEnvMetaEntry::read_xdr_iter(&mut cursor).next()", parsed)
    checked("host.get_ledger_protocol_version()?,", parsed)
    checked("pub const MAX_VM_ARGS: usize = 32;", (host / "vm.rs").read_text())
    checked("""#[cfg(not(feature = "next"))]
soroban_env_macros::generate_env_meta_consts!(
    ledger_protocol_version: 28,
    pre_release_version: 0,
);""", (source / "soroban-env-common/src/meta.rs").read_text())
    export = checked("""if f.results().len() > Vm::MAX_VM_ARGS {""", parsed)
    if parsed.index(export) >= parsed.index(checked("if f.params().len() > Vm::MAX_VM_ARGS {", parsed)):
        raise ValueError("Host export check order changed")
    for branch in ("if curr_ledger_protocol <= env_proto {", "if got_proto < want_proto {",
                   "if got_pre != 0 {", "} else if got_proto == want_proto {", "if want_pre != got_pre {"):
        checked(branch, parsed)
    for kind, code, message in (
        ("Context", "InternalError", "ledger protocol number is ahead of supported env protocol number"),
        *(("WasmVm", "InvalidInput", message) for message in (
            "contract pre-release number for old protocol is nonzero",
            "contract pre-release number for current protocol does not match host",
            "contract protocol number is newer than host",
            "contract missing environment interface version", "contract missing metadata section",
            "Too many return values in Wasm export", "Too many arguments Wasm export",
        )),
    ):
        raw_error = re.escape(f"(ScErrorType::{kind}, ScErrorCode::{code}).into(),")
        pattern = raw_error + rf'\s*"{re.escape(message)}",'
        if len(re.findall(pattern, parsed)) != 1:
            raise ValueError(f"reviewed native module error changed: {message}")
    common_error = (source / "soroban-env-common/src/error.rs").read_text()
    checked("""crate::xdr::Error::DepthLimitExceeded | crate::xdr::Error::LengthLimitExceeded => {
                Error::from_type_and_code(ScErrorType::Context, ScErrorCode::ExceededLimit)
            }
            _ => Error::from_type_and_code(ScErrorType::Value, ScErrorCode::InvalidInput),""", common_error)
    return {
        "export_limit": """pub fn export_limit(parameters: u64, results: u64) -> u64 {
    if results > 32 { return 1; }
    if parameters > 32 { return 2; }
    0
}
""",
        "interface_version_error": """pub fn interface_version_error(
    env_proto: u32, want_pre: u32, curr_ledger_protocol: u32, got_proto: u32, got_pre: u32,
) -> u64 {
    let want_proto = if curr_ledger_protocol <= env_proto { curr_ledger_protocol } else { return 1; };
    if got_proto < want_proto {
        if got_pre != 0 { return 2; }
    } else if got_proto == want_proto {
        if want_pre != got_pre { return 3; }
    } else { return 4; }
    0
}
""",
    }


def project_position_nft_owner(checked):
    """Project the OZ owner branch behind the production Position NFT trait."""
    lending = Path(__file__).resolve().parents[3]
    contract = (lending / "contracts/position-nft/src/contract.rs").read_text()
    checked("""#[contractimpl(contracttrait)]
impl NonFungibleToken for PositionNft {
    type ContractType = Enumerable;""", contract)
    if re.search(r"\bfn owner_of\(", contract):
        raise ValueError("PositionNft overrides the pinned owner method")

    archive, root = pinned_crate_archive("stellar-tokens")
    with tarfile.open(archive) as source:
        def read(path):
            return source.extractfile(f"{root}/src/non_fungible/{path}.rs").read().decode()
        trait = read("mod")
        overrides = read("overrides")
        storage = read("storage")
        enumerable = read("extensions/enumerable/storage")
    checked("Self::ContractType::owner_of(e, token_id)", trait)
    checked("Base::owner_of(e, token_id)", overrides)
    selected = enumerable.split("impl ContractOverrides for Enumerable {", 1)[1].split("\n}\n", 1)[0]
    if "owner_of" in selected:
        raise ValueError("Enumerable overrides the pinned owner method")
    checked("""let key = NFTStorageKey::Owner(token_id);
        if let Some(owner) = e.storage().persistent().get::<_, Address>(&key) {
            e.storage().persistent().extend_ttl(&key, OWNER_TTL_THRESHOLD, OWNER_EXTEND_AMOUNT);
            owner
        } else {
            // existing tokens always have an owner
            panic_with_error!(e, NonFungibleTokenError::NonExistentToken);
        }""", storage)
    checked("Owner(u32),", storage)
    constants = (
        "const DAY_IN_LEDGERS: u32 = 17280;",
        "pub const OWNER_EXTEND_AMOUNT: u32 = 30 * DAY_IN_LEDGERS;",
        "pub const OWNER_TTL_THRESHOLD: u32 = OWNER_EXTEND_AMOUNT - DAY_IN_LEDGERS;",
    )
    for declaration in (*constants, "NonExistentToken = 200,"):
        checked(declaration, trait)

    archive, root = pinned_crate_archive("soroban-sdk")
    with tarfile.open(archive) as source:
        sdk_storage = source.extractfile(f"{root}/src/storage.rs").read().decode()
        unwrap = source.extractfile(f"{root}/src/unwrap.rs").read().decode()
    checked("""self.storage.get(key, StorageType::Persistent)""", sdk_storage)
    checked("""if self.has_internal(key, storage_type) {
            let rv = self.get_internal(key, storage_type);
            Some(V::try_from_val(&self.env, &rv).unwrap_optimized())""", sdk_storage)
    result_unwrap = unwrap.split("impl<T, E: core::fmt::Debug> UnwrapOptimized for Result<T, E>", 1)[1]
    checked("Err(_) => core::arch::wasm32::unreachable(),", result_unwrap.split("fn expect_optimized", 1)[0])

    day = int(constants[0].removesuffix(";").rsplit(" ", 1)[1])
    window = 30 * day
    threshold = window - day
    return f"""
pub fn position_nft_owner_plan<Owner>(decoded: Option<Owner>) -> Result<(Owner, u32, u32), u32> {{
    if let Some(owner) = decoded {{
        Ok((owner, {threshold}, {window}))
    }} else {{
        Err(200)
    }}
}}
"""



def extract_frame_memory_projection(args, source, output):
    """Translate memory admission and balance operations from the pinned Host."""
    host = source / "soroban-env-host/src"
    frame = (host / "host/frame.rs").read_text()

    def checked(snippet, body=frame):
        if body.count(snippet) != 1:
            raise ValueError(f"reviewed native frame projection changed: {snippet}")
        return snippet

    charge = checked("""if let Some(ctx) = stack.last_mut() {
            ctx.linear_mem_charged = ctx.linear_mem_charged.saturating_add(amount);
        }""").replace("stack.last_mut()", "&mut top").replace("Some(ctx)", "Some(balance)")
    charge = charge.replace("ctx.linear_mem_charged = ctx.linear_mem_charged", "*balance = balance")
    transfer = checked("""match stack.last_mut() {
            Some(ctx) => {
                let delta = ctx.linear_mem_charged.saturating_sub(mark);
                ctx.linear_mem_charged = mark;
                delta
            }
            None => 0,
        }""").replace("stack.last_mut()", "&mut top").replace("Some(ctx)", "Some(balance)")
    transfer = transfer.replace("ctx.linear_mem_charged.saturating_sub", "balance.saturating_sub")
    transfer = transfer.replace("ctx.linear_mem_charged = mark", "*balance = mark")
    refund_test = checked("if ctx.linear_mem_charged != 0 {").replace("ctx.linear_mem_charged", "balance")
    checked("self.as_budget().refund_mem_bytes(ctx.linear_mem_charged)?;")
    limiter = (host / "budget/wasmi_helper.rs").read_text()
    growth = checked("""let delta = (desired as u64).saturating_sub(current as u64);
        let allow = if delta > host_limit {
            false
        } else {
            match maximum {
                Some(max) => desired <= max,
                None => true,
            }
        };""", limiter)
    remaining = checked("self.limit.saturating_sub(self.net_count)",
                        (host / "budget/dimension.rs").read_text())
    budget = (host / "budget.rs").read_text()
    checked("Ok(self.0.try_borrow_or_err()?.mem_bytes.get_remaining())", budget)
    checked("self.0.try_borrow_mut_or_err()?.charge(ty, 1, input)", budget)
    checked("Ok(self.0.try_borrow_or_err()?.is_in_shadow_mode)", budget)
    common_error = (source / "soroban-env-common/src/error.rs").read_text()
    wasmi_error = common_error.split("impl From<wasmi::Error> for Error {", 1)[1].split("\n}\n", 1)[0]
    if "wasmi::Error::Linker" in wasmi_error:
        raise ValueError("Wasmi linker errors no longer use the default Host error conversion")
    if "FoundStartFn" in wasmi_error or "ElementSegmentDoesNotFit" in wasmi_error:
        raise ValueError("Wasmi start or element errors no longer use the default Host error conversion")
    checked("""const INDEX_BOUND: Error =
            Error::from_type_and_code(ScErrorType::WasmVm, ScErrorCode::IndexBounds);""", wasmi_error)
    if wasmi_error.count("wasmi::errors::MemoryError::OutOfBoundsAccess => return INDEX_BOUND,") != 2:
        raise ValueError("Wasmi memory initialization error mapping changed")
    checked("""_ => (),
        }

        Error::from_type_and_code(ScErrorType::WasmVm, ScErrorCode::InvalidAction)""", wasmi_error)
    checked("""const EXCEEDED_LIMIT: Error =
            Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit);""", common_error)
    checked("""| wasmi::core::TrapCode::OutOfFuel
            | wasmi::core::TrapCode::GrowthOperationLimited => {
                return Error::from_type_and_code(ScErrorType::Budget, ScErrorCode::ExceededLimit)
            }""", common_error)
    checked("wasmi::core::TrapCode::UnreachableCodeReached => ScErrorCode::InvalidAction,", common_error)
    checked("""wasmi::Error::Instantiation(e) => match e {
                wasmi::errors::InstantiationError::Memory(me) => match me {
                    wasmi::errors::MemoryError::OutOfBoundsAllocation
                    | wasmi::errors::MemoryError::OutOfBoundsGrowth => return EXCEEDED_LIMIT,""", common_error)
    data_helper = (host / "host/data_helper.rs").read_text()
    checked("""let wasm_hash = wasm_hash.metered_clone(self)?;
        Rc::metered_new(
            LedgerKey::ContractCode(LedgerKeyContractCode { hash: wasm_hash }),
            self,
        )""", data_helper)
    checked("""let contract_id = contract_id.metered_clone(self)?;
        Rc::metered_new(
            LedgerKey::ContractData(LedgerKeyContractData {
                key: ScVal::LedgerKeyContractInstance,
                durability: ContractDataDurability::Persistent,
                contract: ScAddress::Contract(contract_id),
            }),
            self,
        )""", data_helper)
    checked("""let entry = self.try_borrow_storage_mut()?.get(key, self, None)?;
        self.extract_contract_instance_from_ledger_entry(&entry)""", data_helper)
    checked("ScVal::ContractInstance(instance) => instance.metered_clone(self),", data_helper)
    checked("""let storage_key = self.contract_instance_ledger_key(contract_id)?;
        let instance = self.retrieve_contract_instance_from_storage(&storage_key)?;
        Vec::<Val>::charge_bulk_init_cpy(args.len() as u64, self.as_budget())?;""")
    checked("""let key = self.contract_code_ledger_key(wasm_hash)?;
        match &self.try_borrow_storage_mut()?.get(&key, self, None)?.data {
            LedgerEntryData::ContractCode(e) => {
                let code = e.code.metered_clone(self)?;""", data_helper)
    checked("""let costs = match &e.ext {
                    crate::xdr::ContractCodeEntryExt::V0 => VersionedContractCodeCostInputs::V0 {
                        wasm_bytes: code.len(),
                    },
                    crate::xdr::ContractCodeEntryExt::V1(v1) => {
                        VersionedContractCodeCostInputs::V1(
                            v1.cost_inputs.metered_clone(self.as_budget())?,
                        )
                    }
                };""", data_helper)
    sizes = (host / "host/declared_size.rs").read_text()
    for kind, size in (("Hash", 32), ("LedgerKey", 152), ("LedgerKeyContractCode", 36),
                       ("LedgerEntry", 288), ("u8", 1), ("ContractCodeCostInputs", 40),
                       ("ContractId", 32), ("ScAddress", 48), ("ScVal", 96),
                       ("ScContractInstance", 96), ("ScMapEntry", 192), ("Val", 8)):
        checked(f"impl_declared_size_type!({kind}, {size});", sizes)
    checked("""impl<const C: u32> DeclaredSizeForMetering for BytesM<C> {
    const DECLARED_SIZE: u64 = 24;
}""", sizes)
    parsed = (host / "vm/parsed_module.rs").read_text()
    checked("const SYM_LEN_LIMIT: usize = 10;", parsed)
    eligibility = checked("mod_str.len() < SYM_LEN_LIMIT && fn_str.len() < SYM_LEN_LIMIT", parsed)
    checked("if i.ty().func().is_some() {", parsed)
    checked("let symbols: BTreeSet<(&str, &str)>", parsed)
    checked("Vec::<(&str, &str)>::charge_bulk_init_cpy(symbols.len() as u64, host)?;", parsed)
    checked("self.with_import_symbols(host, |symbols| {", parsed)
    checked("""let ledger_proto = host.with_ledger_info(|li| Ok(li.protocol_version))?;
        self.with_import_symbols(host, |module_symbols| {""", parsed)
    checked("""for hf in HOST_FUNCTIONS {
                    if !module_symbols.contains(&(hf.mod_str, hf.fn_str)) {
                        continue;
                    }""", parsed)
    audit_host_import_abi(source, checked)
    protocol = []
    native_checks = []
    for order, (field, comparison, message) in enumerate((
        ("min", "<", "not yet supported by current protocol"),
        ("max", ">", "no longer supported in the current protocol"),
    ), 1):
        condition = f"self.proto_version {comparison} {field}_proto || ledger_proto {comparison} {field}_proto"
        native_checks.append(checked(f"""if let Some({field}_proto) = hf.{field}_proto {{
                        if {condition} {{
                            return Err(host.err(
                                ScErrorType::WasmVm,
                                ScErrorCode::InvalidAction,
                                "contract calls a host function {message}",
                                &[],
                            ));
                        }}
                    }}""", parsed))
        protocol.append(f"""    if let Some({field}_proto) = {field}imum {{
        if {condition.replace("self.proto_version", "contract_proto")} {{
            return {order};
        }}
    }}""")
    checked("\n                    ".join(native_checks), parsed)
    vm = (host / "vm.rs").read_text()
    checked("""let parsed_module = ParsedModule::new_with_isolated_engine(host, wasm, cost_inputs)?;
        let wasmi_linker = parsed_module.make_wasmi_linker(host)?;""", vm)
    checked("""parsed_module.cost_inputs.charge_for_instantiation(host)?;
        store.limiter(|host| host);
        parsed_module.check_contract_imports_match_host_protocol(host)?;""", vm)
    checked("""host.map_err(wasmi_linker.instantiate(&mut store, &parsed_module.wasmi_module))?
        };

        let instance = host.map_err(
            not_started_instance
                .ensure_no_start(&mut store)
                .map_err(|ie| wasmi::Error::Instantiation(ie)),
        )?;""", vm)
    checked("""let caller_mark = self.current_frame_linear_mem_charged()?;
        let vm = self.instantiate_vm(contract_id, wasm_hash)?;
        let vm_linear_mem = self.reclaim_frame_linear_mem_since(caller_mark)?;""")
    checked("""self.wasmi_store
            .try_borrow_mut_or_err()?
            .add_fuel_to_vm(host)?;""", vm)
    checked("""self.wasmi_store
            .try_borrow_mut_or_err()?
            .return_fuel_to_host(host)?;

        if let Err(e) = res {""", vm)
    checked("impl_declared_size_type!(&str, 16);", sizes)
    checked("""const DECLARED_SIZE: u64 = <K as DeclaredSizeForMetering>::DECLARED_SIZE
        .saturating_add(<V as DeclaredSizeForMetering>::DECLARED_SIZE)
        .saturating_add(8);""", sizes)
    checked("""impl<C> DeclaredSizeForMetering for Vec<C> {
    const DECLARED_SIZE: u64 = 24;
}""", sizes)
    metered_clone = (host / "host/metered_clone.rs").read_text()
    checked("""charge_shallow_copy::<Self>(1, budget.clone())?;
        charge_heap_alloc::<Self::Item>(len, budget.clone())?;
        charge_shallow_copy::<Self::Item>(len, budget)""", metered_clone)
    for kind in ("MemCpy", "MemAlloc"):
        checked(f"""ContractCostType::{kind},
        Some(n_elts.saturating_mul(T::DECLARED_SIZE)),""", metered_clone)
    setup_roots = project_vm_setup(host)
    setup_roots.update(project_wasmi_imports(getattr(args, "wasmi_crate", None), checked))
    setup_roots.update(project_module_admission(source, checked))
    setup_roots["position_nft_owner_plan"] = project_position_nft_owner(checked)
    eligibility = eligibility.replace("mod_str.len()", "module_bytes").replace("fn_str.len()", "function_bytes")
    setup_roots["import_symbol_eligible"] = f"""pub fn import_symbol_eligible(
    is_function: bool, module_bytes: u64, function_bytes: u64,
) -> bool {{
    const SYM_LEN_LIMIT: u64 = 10;
    is_function && {eligibility}
}}
"""
    # Aeneas maps checked_mul but leaves saturating_mul opaque on this pin.
    setup_roots["import_symbol_charges"] = """pub fn import_symbol_charges(count: u64) -> [(u64, Option<u64>); 3] {
    let bytes = match count.checked_mul(40) {
        Some(bytes) => bytes,
        None => u64::MAX,
    };
    [(2, Some(24)), (1, Some(bytes)), (2, Some(bytes))]
}
"""
    setup_roots["import_protocol_rejection"] = """pub fn import_protocol_rejection(
    contract_proto: u32, ledger_proto: u32, minimum: Option<u32>, maximum: Option<u32>,
) -> u64 {
""" + "\n".join(protocol) + "\n    0\n}\n"
    rust = f"""pub fn attribute(mut top: Option<u64>, amount: u64) -> Option<u64> {{
    {charge}
    top
}}

pub fn reclaim(mut top: Option<u64>, mark: u64) -> (u64, Option<u64>) {{
    let delta = {transfer};
    (delta, top)
}}

pub fn pop_refund(balance: u64) -> Option<u64> {{
    {refund_test}
        Some(balance)
    }} else {{
        None
    }}
}}

// Project usize onto its full word width on the audited x86_64 target.
pub fn growth(current: u64, desired: u64, maximum: Option<u64>, host_limit: u64) -> (u64, bool) {{
    {growth}
    (delta, allow)
}}

pub fn remaining(limit: u64, net_count: u64) -> u64 {{
    {remaining.replace("self.", "")}
}}
"""
    crate = output / "frame-memory-projection"
    (crate / "src").mkdir(parents=True)
    (crate / "Cargo.toml").write_text(
        '[package]\nname = "native_frame_memory"\nversion = "0.0.0"\nedition = "2021"\n')
    (crate / "src/lib.rs").write_text(rust + "\n".join(setup_roots.values()))
    llbc = output / "frame-memory-projection.llbc"
    subprocess.run([
        args.charon.resolve(), "cargo", "--preset=aeneas", "--sysroot", "default",
        "--dest-file", llbc, "--start-from", "crate::attribute", "--start-from", "crate::reclaim",
        "--start-from", "crate::pop_refund", "--start-from", "crate::growth",
        "--start-from", "crate::remaining",
        *(arg for root in setup_roots for arg in ("--start-from", f"crate::{root}")), "--", "--lib",
    ], cwd=crate, check=True)
    if json.loads(llbc.read_bytes())["has_errors"]:
        raise ValueError("Charon reported errors in the native frame-memory projection")
    proof = output / "proof"
    subprocess.run([
        args.aeneas.resolve(), "-backend", "lean", "-dest", proof, "-namespace", "NativeFrameMemory.Code",
        "-subdir", "NativeFrameMemory/Code", "-use-lean-modules", "false", "-split-files",
        "-abort-on-error", llbc,
    ], check=True)


def extract_publication(args, source, output):
    sys.path.insert(0, str(args.soroban_lean.resolve() / "scripts"))
    from extract import scope_generated_discriminants
    from test_native_invoke_publication import EXAMPLE, NAME, project

    rust, evidence = project(args, source)
    crate = output / "projection"
    (crate / "src").mkdir(parents=True)
    (crate / "Cargo.toml").write_text(
        '[package]\nname = "native_invoke_publication"\nversion = "0.0.0"\nedition = "2021"\n')
    (crate / "src/lib.rs").write_text(rust)
    llbc = output / "publication.llbc"
    proof = output / "proof"
    proof.mkdir()
    subprocess.run([
        args.charon.resolve(), "cargo", "--preset=aeneas", "--sysroot", "default",
        "--dest-file", llbc, "--start-from", "crate::publish",
        "--start-from", "crate::ledger_row", "--", "--lib",
    ], cwd=crate, check=True)
    if json.loads(llbc.read_bytes())["has_errors"]:
        raise ValueError("Charon reported errors in the publication projection")
    subprocess.run([
        args.aeneas.resolve(), "-backend", "lean", "-dest", proof, "-namespace", f"{NAME}.Code",
        "-subdir", f"{NAME}/Code", "-use-lean-modules", "false", "-split-files",
        "-abort-on-error", llbc,
    ], check=True)
    evidence["discriminant_qualification"] = scope_generated_discriminants(
        proof / NAME / "Code/Types.lean", f"{NAME}.Code"
    )
    shutil.copyfile(EXAMPLE / "Bridge.lean", proof / NAME / "Bridge.lean")
    evidence["host_revision"] = HOST_REVISION
    evidence["projection_sha256"] = hashlib.sha256(rust.encode()).hexdigest()
    (output / "publication.json").write_text(json.dumps(evidence, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("host", "charon", "output"):
        parser.add_argument(f"--{arg}", type=Path, required=True)
    parser.add_argument("--scope", choices=("events", "frame-memory", "imports", "publication"), required=True)
    parser.add_argument("--aeneas", type=Path)
    parser.add_argument("--wasmi-crate", type=Path)
    parser.add_argument("--soroban-lean", type=Path)
    args = parser.parse_args()
    if args.scope == "publication" and (args.aeneas is None or args.soroban_lean is None):
        parser.error("publication requires --aeneas and --soroban-lean")
    if args.scope == "events":
        entry_path = "host.rs"
        wrapper, roots = EVENT_WRAPPER, ("host::native_finish_probe",)
        paths, reviewed_declarations = EVENT_INCLUDE, EVENT_DECLARATIONS
    elif args.scope == "frame-memory":
        entry_path = "host/frame.rs"
        wrapper, roots = FRAME_WRAPPER, FRAME_ROOTS
        paths, reviewed_declarations = FRAME_INCLUDE, FRAME_DECLARATIONS
    else:
        entry_path = None
        roots = paths = IMPORT_ROOTS
        reviewed_declarations = IMPORT_DECLARATIONS

    output = args.output.resolve()
    source = output / "source"
    source.mkdir(parents=True)
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["git", "-C", args.host, "archive", HOST_REVISION],
                       stdout=archive, check=True)
        archive.seek(0)
        subprocess.run(["tar", "-xf", "-", "-C", source], stdin=archive, check=True)
    if args.scope == "publication":
        extract_publication(args, source, output)
        return
    if args.scope == "events":
        for path, digest in MINT_METER_SOURCES.items():
            contents = (source / "soroban-env-host/src/host" / path).read_bytes()
            if hashlib.sha256(contents).hexdigest() != digest:
                raise ValueError(f"reviewed mint-metering source changed: {path}")
    if entry_path is not None:
        with (source / "soroban-env-host/src" / entry_path).open("a") as entry:
            entry.write(wrapper)

    charon = args.charon.resolve()
    llbc = output / f"{args.scope}.llbc"
    start = [arg for path in roots for arg in ("--start-from", f"crate::{path}")]
    include = [arg for path in paths for arg in ("--include", f"crate::{path}")]
    subprocess.run([
        charon, "cargo", "--precise-drops", "--sysroot", "default", "--dest-file", llbc,
        *start, "--opaque", "crate", *include,
        "--", "-p", "soroban-env-host", "--lib", "--locked",
    ], cwd=source, env={**os.environ, "GIT_REVISION": HOST_REVISION}, check=True)
    if json.loads(llbc.read_bytes())["has_errors"]:
        raise ValueError("Charon reported extraction errors")
    pretty = subprocess.check_output([
        charon, "pretty-print", "--include-safety", "--hide-storage-statements", llbc,
    ], text=True)
    llbc.with_suffix(".llbc.txt").write_text(pretty)
    for name, reviewed in reviewed_declarations.items():
        declarations = list(re.finditer(rf"(?m)^(?:pub )?fn {re.escape(name)}[<(]", pretty))
        if len(declarations) != 1:
            raise ValueError(f"reviewed declaration is absent or ambiguous: {name}")
        start = declarations[0].start()
        end = pretty.index("\n}\n", start) + 2
        if hashlib.sha256(pretty[start:end].encode()).hexdigest() != reviewed:
            raise ValueError(f"reviewed declaration changed: {name}")
    print(f"Matched {len(reviewed_declarations)} reviewed Protocol 28 {args.scope} declarations")
    if args.scope == "frame-memory" and args.aeneas is not None:
        extract_frame_memory_projection(args, source, output)


if __name__ == "__main__":
    main()
