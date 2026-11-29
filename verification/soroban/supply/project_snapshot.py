"""Project the supply test ledger into SorobanLean definitions."""

import argparse
import base64
import hashlib
import json
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("initial", type=Path)
parser.add_argument("artifacts", type=Path)
parser.add_argument("extra_contracts", nargs="*")
parser.add_argument("--position-nft-only", action="store_true")
parser.add_argument("--after", nargs=2, metavar=("LEAN_NAME", "SNAPSHOT"), action="append", default=[])
args = parser.parse_args()
initial = json.loads(args.initial.read_text())
if args.position_nft_only and args.extra_contracts:
    parser.error("--position-nft-only cannot be combined with extra contracts")
contract_names = (("position_nft",) if args.position_nft_only else
                  ("controller", "pool", "position_nft", "price_aggregator", *args.extra_contracts))
entry_contract = "position_nft" if args.position_nft_only else "controller"
hash_to_name = {
    hashlib.sha256((args.artifacts / (name + ".wasm")).read_bytes()).hexdigest(): name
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

def project(snapshot):
    rows = [(row["entry"]["data"], row["live_until"]) for row in snapshot["ledger_entries"]]
    chosen, ids = {}, {}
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
            ids[hash_to_name[h]] = ident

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
    if set(ids) != set(contract_names):
        raise ValueError("snapshot does not bind each lending artifact")
    return ids, asset_ids, (storage, lifecycle, accounts, trustlines)


def print_projection(name, entries):
    fields = ("storage", "lifecycle", "accounts", "trustlines")
    print(f"def {name} : SupplyLedgerProjection where")
    for field, rows in zip(fields, entries, strict=True):
        print(f"  {field} := [")
        print(",\n".join(f"    {row}" for row in rows))
        print("  ]")


def print_events(name, entries):
    print(f"def {name}Events : GuestEvents.Buffer := #[")
    events = []
    for entry in entries:
        event = entry["event"]
        if entry["failed_call"] or event["type"] not in ("contract", "system"):
            raise ValueError(f"expected a committed event: {entry}")
        _, contract_id = address(event["contract_id"])
        body = event["body"]["v0"]
        topics = ", ".join(map(runtime, body["topics"]))
        is_system = str(event["type"] == "system").lower()
        events.append(f"  ⟨{contract_id}, [{topics}], {runtime(body['data'])}, {is_system}⟩")
    print(",\n".join(events))
    print("]")


ids, asset_ids, initial_entries = project(initial)
if initial["network_id"] != "00" * 32:
    raise ValueError("expected the supply fixture's network id")
for name, ident in ids.items():
    print(f"def {name}Id : Auth.ContractId := {ident}")
if not args.position_nft_only:
    print(f"def usdcId : Auth.ContractId := {asset_ids[9]}")
    print(f"def alternateId : Auth.ContractId := {asset_ids[10]}")
if "mock_oracle" in ids and 11 in asset_ids:
    print(f"def freshLegId : Auth.ContractId := {asset_ids[11]}")

print_projection("nativeInitial", initial_entries)
for name, path in args.after:
    path = Path(path)
    snapshot = json.loads(path.read_text())
    for field in ("protocol_version", "sequence_number", "timestamp", "network_id"):
        if snapshot[field] != initial[field]:
            raise ValueError(f"{path}: unexpected change to ledger metadata {field}")
    after_ids, after_assets, entries = project(snapshot)
    if after_ids != ids or after_assets != asset_ids:
        raise ValueError(f"{path}: unexpected change to fixture contract identities")
    print_projection(name, entries)
    print_events(name, json.loads(path.with_suffix(".events.json").read_text()))

print(f"""
def sourceOwner : SacClassic.AccountId := 0x{'48' * 32}
def sourceDonor : SacClassic.AccountId := 0x{'49' * 32}

def initial := nativeInitial.toLedger
def fixtureProtocol : UInt32 := {initial['protocol_version']}

def openStorage (id : α) : Storage.Context α κ :=
  {{ currentContract := id, footprint := fun _ => some .readWrite,
    temporaryMinLiveUntil := {initial['sequence_number']+initial['min_temp_entry_ttl']-1},
    persistentMinLiveUntil := {initial['sequence_number']+initial['min_persistent_entry_ttl']-1} }}

def context (source : SacClassic.AccountId) : GuestLedger.Context :=
  let info : LedgerContext.Info := {{
    protocolVersion := {initial['protocol_version']}, sequence := {initial['sequence_number']},
    timestamp := {initial['timestamp']}, networkId := Vector.replicate 32 0, maxEntryTtl := {initial['max_entry_ttl']}
  }}
  {{ storage := openStorage {entry_contract}Id
    time := ⟨{initial['sequence_number']}, {initial['sequence_number']+initial['max_entry_ttl']-1}⟩
    source
    ttlContext := openStorage ()
    ledgerInfo := some info
    classic := some {{ footprint := fun _ => some .readWrite, baseReserve := {initial['base_reserve']}, sequence := {initial['sequence_number']} }} }}
""")
