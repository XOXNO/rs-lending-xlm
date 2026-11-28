"""Project the supply test ledger into SorobanLean definitions."""

import base64
import hashlib
import json
import sys
from pathlib import Path

snapshot_path, artifacts = map(Path, sys.argv[1:3])
s = json.loads(snapshot_path.read_text())
contract_names = ("controller", "pool", "position_nft", "price_aggregator", *sys.argv[3:])
hash_to_name = {
    hashlib.sha256((artifacts / (name + ".wasm")).read_bytes()).hexdigest(): name
    for name in contract_names
}

def address(encoded):
    raw = base64.b32decode(encoded + "=" * (-len(encoded) % 8))
    if len(raw) != 35 or raw[0] not in (16, 48):
        raise ValueError(f"unsupported fixture address {encoded}")
    return (".address" if raw[0] == 48 else ".contractAddress", "0x" + raw[1:33].hex())

def runtime(x):
    (kind, v), = x.items()
    if kind == "bool":
        return f"(.bool {str(v).lower()})"
    if kind in ("u32", "u64"):
        return f"(.{kind} {v})"
    if kind == "i128":
        return f"(.int128 .signed (BitVec.ofInt 128 ({v})))"
    if kind in ("symbol", "string"):
        # Stellar JSON escapes the trailing zero in the four-byte asset code.
        if v.endswith(r"\0"):
            raw = v[:-2].encode("ascii") + bytes([0])
            return f"(.{kind} ⟨#[" + ", ".join(map(str, raw)) + "]⟩)"
        if not v.isascii() or "\\" in v:
            raise ValueError(f"unsupported escaped fixture text {v!r}")
        return f"(.{kind} {json.dumps(v)}.toUTF8)"
    if kind == "bytes":
        return "(.bytes ⟨#[" + ", ".join(str(b) for b in bytes.fromhex(v)) + "]⟩)"
    if kind == "address":
        ctor, val = address(v)
        return f"({ctor} {val})"
    if kind == "vec":
        return "(.vector [" + ", ".join(map(runtime, v)) + "])"
    if kind == "map":
        return "(.map [" + ", ".join(f"({runtime(entry['key'])}, {runtime(entry['val'])})" for entry in v) + "])"
    raise ValueError(x)

rows = [(row["entry"]["data"], row["live_until"]) for row in s["ledger_entries"]]
chosen, IDs = {}, {}
for data, ttl in rows:
    cd = data.get("contract_data")
    if cd is None or cd["key"] != "ledger_key_contract_instance":
        continue
    _, ident = address(cd["contract"])
    executable = cd["val"]["contract_instance"]["executable"]
    if executable == "stellar_asset":
        chosen[cd["contract"]] = ".stellarAsset"
    elif executable["wasm"] in hash_to_name:
        h = executable["wasm"]
        chosen[cd["contract"]] = f".wasm 0x{h}"
        IDs[hash_to_name[h]] = ident

storage, lifecycle, accounts, trustlines = [], [], [], []
asset_ids = {}
for data, ttl in rows:
    if (cd := data.get("contract_data")) is not None and cd["contract"] in chosen:
        _, ident = address(cd["contract"])
        if cd["key"] == "ledger_key_contract_instance":
            lifecycle.append(f"(.instance {ident}, .instance ({chosen[cd['contract']]}), {ttl})")
            for entry in cd["val"]["contract_instance"]["storage"] or []:
                storage.append(f"(⟨{ident}, .instance, {runtime(entry['key'])}⟩, ⟨{runtime(entry['val'])}, none⟩)")
                if entry["key"] == {"vec": [{"symbol": "AssetInfo"}]}:
                    contents = entry["val"]["vec"][1]["map"]
                    issuer = next(e["val"]["bytes"] for e in contents if e["key"] == {"symbol": "issuer"})
                    asset_ids[int(issuer, 16)] = ident
        else:
            storage.append(f"(⟨{ident}, .{cd['durability']}, {runtime(cd['key'])}⟩, ⟨{runtime(cd['val'])}, some {ttl}⟩)")
    if (code := data.get("contract_code")) is not None and code["hash"] in hash_to_name:
        lifecycle.append(f"(.code 0x{code['hash']}, .wasmCode, {ttl})")
    if (a := data.get("account")) is not None:
        if a["ext"] != "v0" or a["signers"]:
            raise ValueError("unsupported classic account in supply snapshot")
        _, ident = address(a["account_id"])
        thresholds = bytes.fromhex(a["thresholds"])
        accounts.append(f"({ident}, {{ balance := {a['balance']}, flags := {a['flags']}, sequence := {a['seq_num']}, subentries := {a['num_sub_entries']}, masterWeight := {thresholds[0]}, mediumThreshold := {thresholds[2]} }})")
    if (t := data.get("trustline")) is not None:
        _, ident = address(t["account_id"])
        kind, asset = next(iter(t["asset"].items()))
        if kind != "credit_alphanum4" or t["ext"] != "v0":
            raise ValueError("unsupported trustline in supply snapshot")
        _, issuer = address(asset["issuer"])
        code = asset["asset_code"].encode().ljust(4, b"\0").hex()
        trustlines.append(f"(.credit4 0x{code} {issuer}, {ident}, {{ balance := {t['balance']}, limit := {t['limit']}, flags := {t['flags']} }})")

if set(IDs) != set(contract_names):
    raise ValueError("snapshot does not bind each lending artifact")
if s["network_id"] != "00" * 32:
    raise ValueError("expected the supply fixture's network id")
print("import SorobanLean.Host.LinkedArtifact\n\nopen SorobanLean.Host SorobanLean.Wasm")
print("set_option maxRecDepth 12000\nset_option maxHeartbeats 0")
for name, ident in IDs.items():
    print(f"def {name}Id : Auth.ContractId := {ident}")
print(f"def usdcId : Auth.ContractId := {asset_ids[9]}")
print(f"def alternateId : Auth.ContractId := {asset_ids[10]}")
if "mock_oracle" in IDs:
    print(f"def freshLegId : Auth.ContractId := {asset_ids[11]}")
for name, lean_type, entries in [
    ("initialStorage", "List (Storage.Slot Auth.ContractId RuntimeVal × Storage.Entry RuntimeVal)", storage),
    ("initialLifecycle", "List (ContractTtl.Key × ContractTtl.Payload × UInt32)", lifecycle),
    ("initialAccounts", "List (SacClassic.AccountId × SacClassic.Account)", accounts),
    ("initialTrustlines", "List (ContractId.Asset × SacClassic.AccountId × SacClassic.Trustline)", trustlines),
]:
    print(f"def {name} : {lean_type} := [")
    print(",\n".join(f"  {entry}" for entry in entries))
    print("]")
print(f"""
def sourceOwner : SacClassic.AccountId := 0x{'48' * 32}
def sourceDonor : SacClassic.AccountId := 0x{'49' * 32}

def initial : GuestLedger.LedgerState :=
  let store : GuestLedger.Store := fun _ => none
  let lifecycle : ContractTtl.State := fun _ => none
  let classic : SacClassic.State := {{}}
  {{ store := initialStorage.foldl (fun st (key, value) => Storage.updateSlot st key (some value)) store
    contractTtl := initialLifecycle.foldl
      (fun st (key, value, ttl) => Storage.updateSlot st (ContractTtl.slot key) (some ⟨value, some ttl⟩)) lifecycle
    classic := initialTrustlines.foldl (fun st (asset, id, value) => st.putTrustline asset id value)
      (initialAccounts.foldl (fun st (id, value) => st.putAccount id value) classic) }}

def openStorage (id : α) : Storage.Context α κ :=
  {{ currentContract := id, footprint := fun _ => some .readWrite,
    temporaryMinLiveUntil := {s['sequence_number']+s['min_temp_entry_ttl']-1},
    persistentMinLiveUntil := {s['sequence_number']+s['min_persistent_entry_ttl']-1} }}

def context (source : SacClassic.AccountId) : GuestLedger.Context :=
  let info : LedgerContext.Info := {{
    protocolVersion := {s['protocol_version']}, sequence := {s['sequence_number']},
    timestamp := {s['timestamp']}, networkId := Vector.replicate 32 0, maxEntryTtl := {s['max_entry_ttl']}
  }}
  {{ storage := openStorage controllerId
    time := ⟨{s['sequence_number']}, {s['sequence_number']+s['max_entry_ttl']-1}⟩
    source
    ttlContext := openStorage ()
    ledgerInfo := some info
    classic := some {{ footprint := fun _ => some .readWrite, baseReserve := {s['base_reserve']}, sequence := {s['sequence_number']} }} }}
""")
