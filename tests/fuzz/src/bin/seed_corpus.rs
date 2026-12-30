use common::constants::{BPS, MAX_BORROW_RATE_RAY, MILLISECONDS_PER_YEAR, RAY};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fs;
use std::path::{Path, PathBuf};

#[derive(Debug, Default)]
struct ExtractedFields {
    i128s: Vec<i128>,
    u64s: Vec<u64>,
    u32s: Vec<u32>,

    market_params: Vec<MarketParamsFields>,
    market_states: Vec<MarketStateFields>,
    position_amounts: Vec<i128>,
}

#[derive(Debug, Clone, Default)]
struct MarketParamsFields {
    base_borrow_rate: Option<i128>,
    slope1: Option<i128>,
    slope2: Option<i128>,
    slope3: Option<i128>,
    mid_utilization: Option<i128>,
    optimal_utilization: Option<i128>,
    max_borrow_rate: Option<i128>,
    reserve_factor: Option<i128>,
    asset_decimals: Option<u32>,
}

#[derive(Debug, Clone, Default)]
struct MarketStateFields {
    supply_index: Option<i128>,
    borrow_index: Option<i128>,
    supplied: Option<i128>,
    borrowed: Option<i128>,
    revenue: Option<i128>,
    last_timestamp: Option<u64>,
}

fn walk_snapshots(root: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    walk_dir(root, &mut out);
    out.sort();
    out
}

fn walk_dir(dir: &Path, out: &mut Vec<PathBuf>) {
    let entries = match fs::read_dir(dir) {
        Ok(e) => e,
        Err(_) => return,
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");

        if name.starts_with('.') || name == "target" || name == "node_modules" {
            continue;
        }
        if path.is_dir() {
            walk_dir(&path, out);
        } else if path
            .extension()
            .and_then(|e| e.to_str())
            .map(|e| e == "json")
            .unwrap_or(false)
        {
            if path.components().any(|c| c.as_os_str() == "test_snapshots") {
                out.push(path);
            }
        }
    }
}

fn extract_i128(val: &Value) -> Option<i128> {
    let inner = val.get("i128")?;
    match inner {
        Value::String(s) => s.parse::<i128>().ok(),
        Value::Number(n) => n.as_i64().map(|i| i as i128),
        Value::Object(map) => {
            let lo = map.get("lo")?;
            let hi = map.get("hi")?;
            let lo_u64 = match lo {
                Value::String(s) => s.parse::<u64>().ok()?,
                Value::Number(n) => n.as_u64()?,
                _ => return None,
            };
            let hi_i64 = match hi {
                Value::String(s) => s.parse::<i64>().ok()?,
                Value::Number(n) => n.as_i64()?,
                _ => return None,
            };
            Some(((hi_i64 as i128) << 64) | (lo_u64 as i128))
        }
        _ => None,
    }
}

fn extract_u64(val: &Value) -> Option<u64> {
    let inner = val.get("u64")?;
    match inner {
        Value::String(s) => s.parse::<u64>().ok(),
        Value::Number(n) => n.as_u64(),
        _ => None,
    }
}

fn extract_u32(val: &Value) -> Option<u32> {
    let inner = val.get("u32")?;
    match inner {
        Value::Number(n) => n.as_u64().map(|x| x as u32),
        Value::String(s) => s.parse::<u32>().ok(),
        _ => None,
    }
}

fn harvest_numeric_rec(val: &Value, out: &mut ExtractedFields) {
    match val {
        Value::Object(map) => {
            if let Some(v) = extract_i128(val) {
                out.i128s.push(v);
            }
            if let Some(v) = extract_u64(val) {
                out.u64s.push(v);
            }
            if let Some(v) = extract_u32(val) {
                out.u32s.push(v);
            }
            for (_, v) in map.iter() {
                harvest_numeric_rec(v, out);
            }
        }
        Value::Array(arr) => {
            for v in arr {
                harvest_numeric_rec(v, out);
            }
        }
        _ => {}
    }
}

fn soroban_map_entries(val: &Value) -> Vec<(String, &Value)> {
    let mut out = Vec::new();
    let Some(map_arr) = val.get("map").and_then(|v| v.as_array()) else {
        return out;
    };
    for kv in map_arr {
        let k = kv.get("key");
        let v = kv.get("val");
        if let (Some(k), Some(v)) = (k, v) {
            if let Some(sym) = k.get("symbol").and_then(|s| s.as_str()) {
                out.push((sym.to_string(), v));
            }
        }
    }
    out
}

fn is_symbol_key(key_val: &Value, symbol: &str) -> bool {
    if let Some(vec) = key_val.get("vec").and_then(|v| v.as_array()) {
        if let Some(first) = vec.first() {
            if let Some(s) = first.get("symbol").and_then(|s| s.as_str()) {
                return s == symbol;
            }
        }
    }
    false
}

fn harvest_structured(val: &Value, out: &mut ExtractedFields) {
    match val {
        Value::Object(map) => {
            if let (Some(key), Some(value)) = (map.get("key"), map.get("val")) {
                if is_symbol_key(key, "Params") {
                    out.market_params.push(extract_market_params(value));
                } else if is_symbol_key(key, "State") {
                    out.market_states.push(extract_market_state(value));
                }
            }

            if let Some(ci) = map.get("contract_instance") {
                if let Some(storage) = ci.get("storage").and_then(|v| v.as_array()) {
                    for kv in storage {
                        let key = kv.get("key");
                        let inner_val = kv.get("val");
                        if let (Some(k), Some(v)) = (key, inner_val) {
                            if is_symbol_key(k, "Params") {
                                out.market_params.push(extract_market_params(v));
                            } else if is_symbol_key(k, "State") {
                                out.market_states.push(extract_market_state(v));
                            }
                        }
                    }
                }
            }

            let entries = soroban_map_entries(val);
            for (sym, v) in &entries {
                if matches!(
                    sym.as_str(),
                    "amount" | "scaled_amount" | "supplied" | "borrowed" | "debt" | "collateral"
                ) {
                    if let Some(x) = extract_i128(v) {
                        if x > 0 {
                            out.position_amounts.push(x);
                        }
                    }
                }
            }

            for (_, v) in map.iter() {
                harvest_structured(v, out);
            }
        }
        Value::Array(arr) => {
            for v in arr {
                harvest_structured(v, out);
            }
        }
        _ => {}
    }
}

fn extract_market_params(val: &Value) -> MarketParamsFields {
    let mut p = MarketParamsFields::default();
    for (sym, v) in soroban_map_entries(val) {
        match sym.as_str() {
            "base_borrow_rate" => p.base_borrow_rate = extract_i128(v),
            "slope1" => p.slope1 = extract_i128(v),
            "slope2" => p.slope2 = extract_i128(v),
            "slope3" => p.slope3 = extract_i128(v),
            "mid_utilization" => p.mid_utilization = extract_i128(v),
            "optimal_utilization" => p.optimal_utilization = extract_i128(v),
            "max_borrow_rate" => p.max_borrow_rate = extract_i128(v),
            "reserve_factor" => p.reserve_factor = extract_i128(v),
            "asset_decimals" => p.asset_decimals = extract_u32(v),
            _ => {}
        }
    }
    p
}

fn extract_market_state(val: &Value) -> MarketStateFields {
    let mut s = MarketStateFields::default();
    for (sym, v) in soroban_map_entries(val) {
        match sym.as_str() {
            "supply_index" => s.supply_index = extract_i128(v),
            "borrow_index" => s.borrow_index = extract_i128(v),
            "supplied" => s.supplied = extract_i128(v),
            "borrowed" => s.borrowed = extract_i128(v),
            "revenue" => s.revenue = extract_i128(v),
            "last_timestamp" => s.last_timestamp = extract_u64(v),
            _ => {}
        }
    }
    s
}

fn extract_snapshot(path: &Path) -> Option<ExtractedFields> {
    let data = fs::read_to_string(path).ok()?;
    let json: Value = match serde_json::from_str(&data) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("warn: skipping {} ({})", path.display(), e);
            return None;
        }
    };

    let ledger_entries = json.get("ledger").and_then(|l| l.get("ledger_entries"))?;

    let mut fields = ExtractedFields::default();
    harvest_numeric_rec(ledger_entries, &mut fields);
    harvest_structured(ledger_entries, &mut fields);
    Some(fields)
}

fn pack_fp_math(f: &ExtractedFields) -> Vec<Vec<u8>> {
    let mut out = Vec::new();

    let push = |out: &mut Vec<Vec<u8>>, kind: u8, a: i128, b: i128, choice: u8, extra: u8| {
        let mut buf = Vec::with_capacity(35);
        buf.push(kind);
        buf.extend_from_slice(&a.to_le_bytes());
        buf.extend_from_slice(&b.to_le_bytes());
        buf.push(choice);
        buf.push(extra);
        out.push(buf);
    };

    let mut pairs: Vec<(i128, i128)> = Vec::new();
    for s in &f.market_states {
        if let (Some(a), Some(b)) = (s.supply_index, s.borrow_index) {
            pairs.push((a, b));
        }
    }
    for chunk in f.i128s.chunks(2).take(128) {
        if chunk.len() == 2 {
            pairs.push((chunk[0], chunk[1]));
        }
    }
    for (a, b) in pairs.iter().take(128) {
        for d in 0u8..3 {
            push(&mut out, 0, *a, *b, d, 0);
        }
    }

    for chunk in f.i128s.chunks(2).take(128) {
        if chunk.len() < 2 {
            continue;
        }
        let (a, b) = (chunk[0], chunk[1]);
        if b <= 0 {
            continue;
        }
        push(&mut out, 1, a, b, 0, 0);
    }

    let transitions: [(u8, u8); 8] = [
        (27, 18),
        (18, 27),
        (18, 7),
        (7, 18),
        (18, 6),
        (6, 18),
        (27, 4),
        (4, 27),
    ];
    for &a in f.i128s.iter().take(64) {
        for &(from, to) in &transitions {
            push(&mut out, 2, a, 0, from, to);
        }
    }

    out
}

fn pack_fp_ops(f: &ExtractedFields) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    let mut mags: BTreeSet<u64> = BTreeSet::new();
    for &v in f.i128s.iter().chain(f.position_amounts.iter()) {
        mags.insert(v.unsigned_abs().min(u64::MAX as u128) as u64);
    }
    for v in [0, 1, 10_000_000, 1_000_000_000_000_000_000, u64::MAX / 2] {
        mags.insert(v);
    }

    let mags: Vec<u64> = mags.into_iter().take(8).collect();
    for (idx, &a) in mags.iter().enumerate() {
        for &b in mags.iter().skip(idx).take(3) {
            for bps in [0u16, 1, 5_000, 10_000, 15_000] {
                for decimals in [0u8, 6, 7, 18, 27] {
                    let mut buf = Vec::with_capacity(94);
                    buf.extend_from_slice(&a.to_le_bytes());
                    buf.extend_from_slice(&b.to_le_bytes());
                    buf.extend_from_slice(&bps.to_le_bytes());
                    buf.push(decimals);
                    buf.extend_from_slice(&((a.min(i64::MAX as u64) as i64) / 10).to_le_bytes());
                    buf.resize(94, 0);
                    out.push(buf);
                }
            }
        }
    }
    out
}

fn pack_rates_and_index(f: &ExtractedFields) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    const MS_PER_YEAR: i128 = MILLISECONDS_PER_YEAR as i128;

    let mut deltas: BTreeSet<u64> = BTreeSet::new();
    for s in &f.market_states {
        if let Some(t) = s.last_timestamp {
            deltas.insert(t);
        }
    }
    for &t in &f.u64s {
        if t > 0 && t < 1_000 * MS_PER_YEAR as u64 {
            deltas.insert(t);
        }
    }
    for d in [
        0u64,
        1_000,
        60_000,
        3_600_000,
        86_400_000,
        MS_PER_YEAR as u64,
        10 * MS_PER_YEAR as u64,
    ] {
        deltas.insert(d);
    }
    let delta_samples: Vec<u64> = deltas.iter().copied().take(4).collect();

    let mut borroweds: BTreeSet<u64> = BTreeSet::new();
    for &a in &f.position_amounts {
        let v = a.clamp(0, u64::MAX as i128) as u64;
        borroweds.insert(v);
    }
    for b in [1_000u64, 1_000_000, 100_000_000_000, 1_000_000_000_000_000] {
        borroweds.insert(b);
    }
    let borrowed_samples: Vec<u64> = borroweds.iter().copied().take(4).collect();

    const CAP: i128 = MAX_BORROW_RATE_RAY;
    let fallback = MarketParamsFields {
        base_borrow_rate: Some(RAY / 100),
        slope1: Some(RAY * 4 / 100),
        slope2: Some(RAY * 10 / 100),
        slope3: Some(RAY * 150 / 100),
        mid_utilization: Some(RAY / 2),
        optimal_utilization: Some(RAY * 80 / 100),
        max_borrow_rate: Some(MAX_BORROW_RATE_RAY),
        reserve_factor: Some(BPS / 10),
        asset_decimals: Some(7),
    };
    let params = if f.market_params.is_empty() {
        std::slice::from_ref(&fallback)
    } else {
        &f.market_params
    };

    for p in params.iter().take(12) {
        let pick = |v: Option<i128>| v.unwrap_or(0).max(0);

        let base_r = pick(p.base_borrow_rate).min(CAP);
        let base_pct = (base_r * 1_024 / CAP).clamp(0, 255) as u8;
        let dbase = CAP * base_pct as i128 / 1_024;

        let s1_r = pick(p.slope1).clamp(dbase, CAP);
        let s1_pct = ((s1_r - dbase) * 256 / (CAP - dbase).max(1)).clamp(0, 255) as u8;
        let ds1 = dbase + (CAP - dbase) * s1_pct as i128 / 256;

        let s2_r = pick(p.slope2).clamp(ds1, CAP);
        let s2_pct = ((s2_r - ds1) * 256 / (CAP - ds1).max(1)).clamp(0, 255) as u8;
        let ds2 = ds1 + (CAP - ds1) * s2_pct as i128 / 256;

        let s3_r = pick(p.slope3).clamp(ds2, CAP);
        let s3_pct = ((s3_r - ds2) * 65_536 / (CAP - ds2).max(1)).clamp(0, 65_535) as u16;
        let ds3 = ds2 + (CAP - ds2) * s3_pct as i128 / 65_536;

        let max_r = pick(p.max_borrow_rate).clamp(ds3, CAP);
        let max_pct = ((max_r - ds3) * 65_536 / (CAP - ds3).max(1)).clamp(0, 65_535) as u16;

        let mid_p = (pick(p.mid_utilization) * 100 / RAY).clamp(1, 98);
        let mid_pct = (mid_p - 1) as u8;
        let dmid = RAY * mid_p / 100;
        let opt_frac =
            (101 * (pick(p.optimal_utilization) - dmid).max(0) / (RAY - dmid).max(1)).clamp(1, 99);
        let opt_pct = (opt_frac - 1) as u8;

        let reserve_pct =
            (pick(p.reserve_factor).clamp(0, BPS - 1) * 255 / (BPS - 1)).clamp(0, 255) as u8;

        for util in [0u16, 5000, 9500, 10000] {
            for max_util_pct in [128u8, 230u8] {
                for &delta_ms in &delta_samples {
                    for &borrowed_units in &borrowed_samples {
                        let mut buf = Vec::with_capacity(110);
                        buf.extend_from_slice(&util.to_le_bytes());
                        buf.push(base_pct);
                        buf.push(s1_pct);
                        buf.push(s2_pct);
                        buf.extend_from_slice(&s3_pct.to_le_bytes());
                        buf.push(mid_pct);
                        buf.push(opt_pct);
                        buf.extend_from_slice(&max_pct.to_le_bytes());
                        buf.push(max_util_pct);
                        buf.push(reserve_pct);
                        buf.extend_from_slice(&delta_ms.to_le_bytes());
                        buf.extend_from_slice(&borrowed_units.to_le_bytes());

                        buf.extend_from_slice(&borrowed_units.to_le_bytes());
                        buf.extend_from_slice(&delta_ms.to_le_bytes());
                        buf.extend_from_slice(&0u64.to_le_bytes());
                        buf.extend_from_slice(&u64::MAX.to_le_bytes());
                        buf.resize(110, 0);
                        out.push(buf);
                    }
                }
            }
        }
    }
    out
}

fn pack_pool_native(f: &ExtractedFields) -> Vec<Vec<u8>> {
    let mut out = Vec::new();
    let mut params = Vec::new();

    let to_pct = |v: Option<i128>, default: i128| -> u8 {
        v.map(|r| r * 100 / RAY)
            .unwrap_or(default)
            .clamp(0, u8::MAX as i128) as u8
    };

    for p in f.market_params.iter().take(12) {
        params.push((
            to_pct(p.base_borrow_rate, 1),
            to_pct(p.slope1, 4),
            to_pct(p.slope2, 10),
            to_pct(p.slope3, 150) as u16,
            to_pct(p.mid_utilization, 50),
            to_pct(p.optimal_utilization, 80),
            to_pct(p.max_borrow_rate, 200) as u16,
            p.reserve_factor
                .map(|r| (r / 100).clamp(0, 50) as u8)
                .unwrap_or(10),
        ));
    }

    if params.is_empty() {
        params.push((1, 4, 10, 150, 50, 80, 200, 10));
        params.push((0, 20, 75, 200, 30, 70, 200, 0));
    }

    let op_sets: [[(u32, u32, u8); 8]; 4] = [
        [
            (2_000, 0, 0),
            (3_000, 1, 1),
            (4_000, 60, 2),
            (5_000, 3_600, 3),
            (6_000, 3_600, 4),
            (7_000, 86_400, 5),
            (8_000, 86_400, 6),
            (9_000, 0, 7),
        ],
        [
            (1_000, 0, 8),
            (1_000, 3_600, 8),
            (1_000, 7_200, 9),
            (1_000, 604_800, 10),
            (1_000, 1, 0),
            (1_000, 1, 1),
            (1_000, 1, 2),
            (1_000, 1, 3),
        ],
        [
            (10, 8_640_000, 0),
            (100, 8_640_000, 1),
            (1_000, 8_640_000, 2),
            (10_000, 8_640_000, 3),
            (100_000, 8_640_000, 4),
            (1_000_000, 8_640_000, 5),
            (1_000_000, 8_640_000, 6),
            (1_000_000, 0, 7),
        ],
        [
            (500, 0, 10),
            (750, 120, 0),
            (1_250, 240, 1),
            (1_500, 360, 2),
            (1_750, 480, 3),
            (2_000, 600, 4),
            (2_250, 720, 5),
            (2_500, 840, 6),
        ],
    ];

    for (base, s1, s2, s3, mid, opt, flash_fee_raw, reserve) in params {
        for ops in op_sets {
            let mut buf = Vec::with_capacity(90);
            buf.push(base);
            buf.push(s1);
            buf.push(s2);
            buf.extend_from_slice(&s3.to_le_bytes());
            buf.push(mid);
            buf.push(opt);
            buf.extend_from_slice(&flash_fee_raw.to_le_bytes());
            buf.push(reserve);
            for (price, dt, kind) in ops {
                buf.extend_from_slice(&price.to_le_bytes());
                buf.extend_from_slice(&dt.to_le_bytes());
                buf.push(kind);
            }
            buf.extend_from_slice(&0u64.to_le_bytes());
            out.push(buf);
        }
    }
    out
}

fn flow_op(op: u8, a: u8, b: u8, c: u8, d: u8) -> [u8; 5] {
    [op, a, b, c, d]
}

fn flow_seq(ops: &[[u8; 5]]) -> Vec<u8> {
    ops.iter().flatten().copied().collect()
}

fn pack_flow_e2e(_f: &ExtractedFields) -> Vec<Vec<u8>> {
    vec![
        flow_seq(&[flow_op(0, 0, 0, 128, 0)]),
        flow_seq(&[flow_op(1, 0, 2, 96, 0)]),
        flow_seq(&[flow_op(3, 0, 2, 128, 0)]),
        flow_seq(&[flow_op(2, 0, 0, 96, 0)]),
        flow_seq(&[flow_op(2, 1, 1, 0, 1)]),
        flow_seq(&[flow_op(1, 0, 2, 220, 0), flow_op(4, 0, 2, 192, 1)]),
        flow_seq(&[flow_op(5, 0, 0, 96, 0)]),
        flow_seq(&[flow_op(5, 0, 0, 96, 1)]),
        flow_seq(&[
            flow_op(8, 0, 0, 192, 0),
            flow_op(7, 0, 0, 12, 0),
            flow_op(9, 0, 0, 0, 0),
        ]),
        flow_seq(&[flow_op(6, 0, 0, 200, 0), flow_op(1, 0, 2, 64, 0)]),
        flow_seq(&[flow_op(10, 1, 0, 0, 0)]),
    ]
}

fn pack_flow_strategy(_f: &ExtractedFields) -> Vec<Vec<u8>> {
    vec![
        flow_seq(&[flow_op(0, 0, 1, 96, 0)]),
        flow_seq(&[flow_op(1, 2, 0, 96, 0)]),
        flow_seq(&[flow_op(2, 0, 1, 96, 0)]),
        flow_seq(&[flow_op(3, 0, 2, 96, 0)]),
        flow_seq(&[flow_op(3, 0, 2, 255, 1)]),
        flow_seq(&[flow_op(4, 0, 0, 8, 0)]),
        flow_seq(&[
            flow_op(0, 0, 1, 64, 1),
            flow_op(1, 2, 0, 128, 0),
            flow_op(2, 0, 1, 128, 0),
            flow_op(3, 1, 0, 192, 0),
        ]),
    ]
}

/// Each input is one configuration chunk and then 4-byte vault operations.
fn pack_vault(_f: &ExtractedFields) -> Vec<Vec<u8>> {
    let seq = |chunks: &[[u8; 4]]| chunks.concat();
    vec![
        include_bytes!("../../seeds/vault/shares").to_vec(),
        include_bytes!("../../seeds/vault/governance").to_vec(),
        include_bytes!("../../seeds/vault/relist").to_vec(),
        // Every operation, with every fee.
        seq(&[
            [0x7f, 30, 0x30, 0],
            [0, 0, 1, 7],
            [2, 1, 2, 9],
            [5, 0, 3, 1],
            [6, 1, 4, 2],
            [7, 0, 40, 0],
            [8, 0, 5, 5],
            [9, 0, 0, 0],
            [11, 0, 0, 40],
            [3, 0, 6, 6],
            [4, 1, 7, 7],
            [10, 3, 0, 0],
            [1, 2, 8, 8],
        ]),
        // Every entry and exit limit.
        seq(&[
            [0, 0, 0x3f, 0x09],
            [0, 0, 1, 1],
            [0, 1, 2, 2],
            [5, 1, 9, 9],
            [7, 0, 90, 1],
            [3, 0, 3, 3],
            [11, 0, 0, 9],
            [4, 1, 4, 4],
            [5, 2, 5, 5],
        ]),
        // The largest exit fee, paid to the partner in shares.
        seq(&[
            [0x32, 100, 0x70, 0x03],
            [0, 0, 0, 3],
            [8, 0, 0, 9],
            [1, 1, 1, 4],
            [11, 1, 1, 1],
            [4, 0, 2, 2],
            [2, 2, 3, 3],
            [3, 1, 4, 1],
        ]),
    ]
}

fn write_corpus(target: &str, inputs: Vec<Vec<u8>>, out_dir: &Path) -> std::io::Result<usize> {
    let target_dir = out_dir.join(target);
    fs::create_dir_all(&target_dir)?;
    let mut written = 0;
    let mut seen: BTreeSet<[u8; 8]> = BTreeSet::new();
    for bytes in inputs {
        if bytes.is_empty() {
            continue;
        }
        let mut hasher = Sha256::new();
        hasher.update(&bytes);
        let full = hasher.finalize();
        let mut short = [0u8; 8];
        short.copy_from_slice(&full[..8]);
        if !seen.insert(short) {
            continue;
        }
        let name: String = short.iter().map(|b| format!("{:02x}", b)).collect();
        let path = target_dir.join(&name);
        if !path.exists() {
            fs::write(&path, &bytes)?;
        }
        written += 1;
    }
    Ok(written)
}

fn parse_args() -> PathBuf {
    let mut args = std::env::args().skip(1);
    let mut out = PathBuf::from("corpus");
    while let Some(a) = args.next() {
        match a.as_str() {
            "--output" | "-o" => {
                if let Some(v) = args.next() {
                    out = PathBuf::from(v);
                }
            }
            _ => {}
        }
    }
    out
}

fn main() -> std::io::Result<()> {
    let out_dir = parse_args();
    fs::create_dir_all(&out_dir)?;

    let cwd = std::env::current_dir()?;
    let search_root = if cwd.ends_with("fuzz") {
        cwd.parent()
            .and_then(|p| p.parent())
            .unwrap_or(&cwd)
            .to_path_buf()
    } else {
        cwd.clone()
    };

    eprintln!("seed_corpus: scanning {}", search_root.display());
    let snapshots = walk_snapshots(&search_root);
    eprintln!("seed_corpus: found {} snapshot files", snapshots.len());

    let mut merged = ExtractedFields::default();
    let mut parsed = 0usize;
    let mut skipped = 0usize;

    for path in &snapshots {
        match extract_snapshot(path) {
            Some(f) => {
                parsed += 1;
                merged.i128s.extend(f.i128s);
                merged.u64s.extend(f.u64s);
                merged.u32s.extend(f.u32s);
                merged.market_params.extend(f.market_params);
                merged.market_states.extend(f.market_states);
                merged.position_amounts.extend(f.position_amounts);
            }
            None => skipped += 1,
        }
    }

    merged.i128s.sort_unstable();
    merged.i128s.dedup();
    merged.u64s.sort_unstable();
    merged.u64s.dedup();
    merged.u32s.sort_unstable();
    merged.u32s.dedup();
    merged.position_amounts.sort_unstable();
    merged.position_amounts.dedup();

    eprintln!(
        "seed_corpus: parsed={} skipped={} | i128s={} u64s={} market_params={} market_states={} positions={}",
        parsed,
        skipped,
        merged.i128s.len(),
        merged.u64s.len(),
        merged.market_params.len(),
        merged.market_states.len(),
        merged.position_amounts.len(),
    );

    let targets: Vec<(&str, Vec<Vec<u8>>)> = vec![
        ("fp_math", pack_fp_math(&merged)),
        ("fp_ops", pack_fp_ops(&merged)),
        ("rates_and_index", pack_rates_and_index(&merged)),
        ("flow_e2e", pack_flow_e2e(&merged)),
        ("flow_strategy", pack_flow_strategy(&merged)),
        ("vault", pack_vault(&merged)),
        ("pool_native", pack_pool_native(&merged)),
    ];

    for (target, inputs) in targets {
        if inputs.is_empty() {
            eprintln!("seed_corpus: {}: no inputs packed -- skipping", target);
            continue;
        }
        let n = write_corpus(target, inputs, &out_dir)?;
        eprintln!("seed_corpus: {}: wrote {} files", target, n);
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use arbitrary::{Arbitrary, Unstructured};

    fn layout(source: &str, expected: &str) {
        let fields = source
            .split_once("struct In {")
            .unwrap()
            .1
            .split('}')
            .next()
            .unwrap();
        let actual: String = fields
            .lines()
            .map(|line| line.split("//").next().unwrap())
            .flat_map(str::chars)
            .filter(|c| !c.is_whitespace())
            .collect();
        assert_eq!(actual, expected);
    }

    fn decode<'a, T: Arbitrary<'a>>(bytes: &'a [u8]) -> T {
        assert_eq!(bytes.len(), T::size_hint(0).0);
        let mut input = Unstructured::new(bytes);
        let value = T::arbitrary(&mut input).unwrap();
        assert!(input.is_empty());
        value
    }

    #[test]
    fn current_target_layouts() {
        layout(
            include_str!("../../fuzz_targets/fp_math.rs"),
            "kind:u8,a:i128,b:i128,choice:u8,extra:u8,",
        );
        layout(
            include_str!("../../fuzz_targets/fp_ops.rs"),
            concat!(
                "a_raw:u64,b_raw:u64,bps:u16,decimals:u8,token_amount:u64,",
                "x_raw:u64,y_raw:u64,d_raw:u64,shift:u8,scaled_raw:u64,scaled_shift:u8,",
                "index_raw:u64,price_raw:u64,price_shift:u8,amount_raw:u64,debt_raw:u64,"
            ),
        );
        layout(include_str!("../../fuzz_targets/rates_and_index.rs"), concat!(
            "util_bps:u16,base_pct:u8,s1_pct:u8,s2_pct:u8,s3_pct:u16,mid_pct:u8,opt_pct:u8,",
            "max_pct:u16,max_util_pct:u8,reserve_pct:u8,delta_ms:u64,borrowed_units:u64,",
            "supplied_units:u64,chunk_units:u64,borrow_index_units:u64,supply_index_units:u64,",
            "dust_supplied_units:u64,dust_old_index_units:u64,dust_reward_hi:u64,dust_reward_lo:u64,",
            "partition_count:u8,partition_weights:[u16;PARTITION_MAX],"));
        assert!(include_str!("../../fuzz_targets/rates_and_index.rs")
            .contains("const PARTITION_MAX: usize = 8;"));
        layout(
            include_str!("../../fuzz_targets/pool_native.rs"),
            concat!(
                "base_pct:u8,s1_pct:u8,s2_pct:u8,s3_pct:u16,mid_pct:u8,opt_pct:u8,",
                "flash_fee_raw:u16,reserve_pct:u8,ops:[(u32,u32,u8);8],pin_raw:u64,"
            ),
        );
    }

    #[test]
    fn generated_inputs_decode_without_implicit_zero_fill() {
        let fields = ExtractedFields {
            i128s: vec![1, 2],
            ..Default::default()
        };
        assert_eq!(
            decode::<(u8, i128, i128, u8, u8)>(&pack_fp_math(&fields)[0]),
            (0, 1, 2, 0, 0)
        );
        let fp_ops: Vec<_> = pack_fp_ops(&fields)
            .iter()
            .map(|b| decode::<(u64, u64, u16, u8, u64, [u8; 67])>(b))
            .collect();
        assert!(fp_ops.contains(&(1, 2, 10_000, 7, 0, [0; 67])));
        let rates: Vec<_> = pack_rates_and_index(&fields)
            .iter()
            .map(|b| decode::<([u8; 13], [u64; 6], [u64; 4], u8, [u16; 8])>(b))
            .collect();
        assert_eq!(rates[0].1, [0, 1_000, 1_000, 0, 0, u64::MAX]);
        assert!(rates
            .iter()
            .all(|i| i.2 == [0; 4] && i.3 == 0 && i.4 == [0; 8]));
        let pool: Vec<_> = pack_pool_native(&fields)
            .iter()
            .map(|b| decode::<([u8; 10], [(u32, u32, u8); 8], u64)>(b))
            .collect();
        assert_eq!(pool[0].0, [1, 4, 10, 150, 0, 50, 80, 200, 0, 10]);
        assert_eq!(pool[0].1[0], (2_000, 0, 0));
        assert_eq!(pool[0].1[7], (9_000, 0, 7));
        assert!(pool.iter().all(|i| i.2 == 0));
        for (source, inputs) in [
            (
                include_str!("../../fuzz_targets/flow_e2e.rs"),
                pack_flow_e2e(&fields),
            ),
            (
                include_str!("../../fuzz_targets/flow_strategy.rs"),
                pack_flow_strategy(&fields),
            ),
        ] {
            assert!(source.contains("const OP_WIDTH: usize = 5;"));
            assert!(inputs.iter().all(|b| !b.is_empty() && b.len() % 5 == 0));
        }
        assert!(include_str!("../../fuzz_targets/vault.rs").contains("const OP_WIDTH: usize = 4;"));
        assert!(pack_vault(&fields)
            .iter()
            .all(|b| b.len() > 4 && b.len() % 4 == 0));
    }

    #[test]
    fn committed_structured_seeds_match_generator() {
        let fields = ExtractedFields::default();
        for (inputs, seed) in [
            (
                pack_fp_ops(&fields),
                include_bytes!("../../seeds/fp_ops/structured").as_slice(),
            ),
            (
                pack_rates_and_index(&fields),
                include_bytes!("../../seeds/rates_and_index/structured").as_slice(),
            ),
            (
                pack_pool_native(&fields),
                include_bytes!("../../seeds/pool_native/structured").as_slice(),
            ),
            (
                pack_vault(&fields),
                include_bytes!("../../seeds/vault/all_ops").as_slice(),
            ),
            (
                pack_vault(&fields),
                include_bytes!("../../seeds/vault/entry_exit_limits").as_slice(),
            ),
            (
                pack_vault(&fields),
                include_bytes!("../../seeds/vault/partner_exit_fee").as_slice(),
            ),
        ] {
            assert!(inputs.iter().any(|bytes| bytes == seed));
        }
    }
}
