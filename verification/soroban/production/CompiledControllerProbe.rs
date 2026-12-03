use crate::engine::bytecode::{AddressOffset, Instruction};

fn charge_at(at: &impl Fn(usize) -> Instruction, pc: usize) -> u64 {
    let Instruction::ConsumeFuel(block) = at(pc) else {
        panic!("missing fuel charge at instruction {pc}");
    };
    let amount = block.to_u64();
    assert!(amount > 0);
    amount
}

fn local_get(at: &impl Fn(usize) -> Instruction, pc: usize, depth: usize) {
    let Instruction::LocalGet(slot) = at(pc) else {
        panic!("missing local read at instruction {pc}");
    };
    assert_eq!(slot.to_usize(), depth);
}

fn branch_target(pc: usize, offset: i32) -> usize {
    pc.checked_add_signed(offset as isize).unwrap()
}

// Follow the shared decoder only on tags other than U64-small and U64-object.
// Its two output stores write an error discriminant and an unused payload.
fn malformed_u64_fuel(at: impl Fn(usize) -> Instruction) -> [u64; 3] {
    local_get(&at, 1, 3);
    assert_eq!(at(2), Instruction::I32WrapI64);
    assert_eq!(at(3), Instruction::Const32(255_u32.to_ne_bytes()));
    assert_eq!(at(4), Instruction::I32And);
    assert!(matches!(at(5), Instruction::LocalTee(slot) if slot.to_usize() == 3));
    assert_eq!(at(6), Instruction::Const32(64_u32.to_ne_bytes()));
    assert_eq!(at(7), Instruction::I32Ne);
    assert!(matches!(at(8), Instruction::BrIfEqz(_)));
    local_get(&at, 10, 2);
    assert_eq!(at(11), Instruction::Const32(6_u32.to_ne_bytes()));
    assert_eq!(at(12), Instruction::I32Ne);
    assert!(matches!(at(13), Instruction::BrIfEqz(_)));
    assert_eq!(at(15), Instruction::I64Const32(1));
    assert!(matches!(at(16), Instruction::LocalSet(slot) if slot.to_usize() == 1));
    assert!(matches!(at(17), Instruction::ConstRef(_)));
    let Instruction::Br(offset) = at(18) else {
        panic!("missing malformed U64 decoder exit");
    };
    let exit = branch_target(18, offset.to_i32());
    assert!(matches!(at(exit), Instruction::LocalSet(slot) if slot.to_usize() == 3));
    local_get(&at, exit + 1, 4);
    local_get(&at, exit + 2, 2);
    assert_eq!(at(exit + 3), Instruction::I64Store(AddressOffset::from(0)));
    local_get(&at, exit + 4, 4);
    local_get(&at, exit + 5, 4);
    assert_eq!(at(exit + 6), Instruction::I64Store(AddressOffset::from(8)));
    assert!(
        matches!(at(exit + 7), Instruction::Return(values) if values.drop() == 4 && values.keep() == 0)
    );
    [charge_at(&at, 0), charge_at(&at, 9), charge_at(&at, 14)]
}

/// Inspect the engine's initialized code map by public export name.
/// This observer never interprets the input byte stream independently.
pub fn observe_controller_entries(wasm: &[u8], config: &crate::Config) {
    use crate::{core::TrapCode, Linker, Store, Value};

    let engine = Engine::new(config);
    let module = Module::new(&engine, wasm).expect("validated Controller");
    let mut linker = Linker::<()>::new(&engine);
    for import in module.imports() {
        let ExternType::Func(ty) = import.ty() else {
            panic!("unexpected non-function Controller import");
        };
        linker
            .func_new(import.module(), import.name(), ty.clone(), |_, _, _| {
                panic!("unexpected import on rejected Controller prefix")
            })
            .unwrap();
    }
    for (name, args, caller_guard) in [
        ("clean_bad_debt", 2, true),
        ("force_socialize_bad_debt", 1, false),
        ("repay", 3, true),
        ("supply", 4, true),
    ] {
        let Some(ExternIdx::Func(index)) = module.exports.get(name) else {
            panic!("missing Controller entry {name}");
        };
        let index = index.into_u32() as usize;
        let body = module.compiled_funcs[index.checked_sub(module.imports.len_funcs).unwrap()];
        let at = |pc| {
            engine
                .resolve_instr(body, pc)
                .expect("compiled instruction")
        };
        let amount = charge_at(&at, 0);
        let locals = engine.controller_probe_locals(body);
        let ExternType::Func(ty) = module.get_export(name).unwrap() else {
            unreachable!();
        };
        assert_eq!(ty.params(), vec![crate::core::ValueType::I64; args]);
        assert_eq!(ty.results(), [crate::core::ValueType::I64]);

        // Recognize a branch over the original argument zero. Verify its
        // destination through the compiled relative offset.
        if caller_guard || name == "force_socialize_bad_debt" {
            let Instruction::GlobalGet(global) = at(1) else {
                panic!("{name}: expected stack pointer");
            };
            assert_eq!(global.to_u32(), 0);
            assert!(matches!(at(2), Instruction::Const32(_)));
            assert_eq!(at(3), Instruction::I32Sub);
            let Instruction::LocalTee(slot) = at(4) else {
                panic!("{name}: expected frame-pointer local");
            };
            assert!(slot.to_usize() >= 2 && slot.to_usize() <= locals + 1);
            let Instruction::GlobalSet(saved) = at(5) else {
                panic!("{name}: expected frame-pointer store");
            };
            assert_eq!(saved.to_u32(), global.to_u32());
        }
        if caller_guard {
            let Instruction::LocalGet(caller) = at(6) else {
                panic!("{name}: expected caller slot");
            };
            assert_eq!(caller.to_usize(), args + locals);
            assert_eq!(at(7), Instruction::I64Const32(255));
            assert_eq!(at(8), Instruction::I64And);
            assert_eq!(at(9), Instruction::I64Const32(77));
            assert_eq!(at(10), Instruction::I64Ne);
            let Instruction::BrIfNez(offset) = at(11) else {
                panic!("{name}: expected conditional caller rejection");
            };
            assert_eq!(
                at(branch_target(11, offset.to_i32())),
                Instruction::Unreachable
            );
        }

        let account_fuel = match name {
            "clean_bad_debt" | "force_socialize_bad_debt" => {
                let clean = caller_guard;
                let start = if clean { 12 } else { 6 };
                assert_eq!(locals, 1);
                assert!(matches!(at(4), Instruction::LocalTee(slot) if slot.to_usize() == 2));
                local_get(&at, start, 1);
                assert_eq!(at(start + 1), Instruction::Const32(8_u32.to_ne_bytes()));
                assert_eq!(at(start + 2), Instruction::I32Add);
                local_get(&at, start + 3, 3);
                let Instruction::CallInternal(decoder) = at(start + 4) else {
                    panic!("expected internal account decoder");
                };
                assert_eq!(engine.controller_probe_locals(decoder), 2);
                let mut charges = vec![amount];
                charges.extend(malformed_u64_fuel(|pc| {
                    engine.resolve_instr(decoder, pc).unwrap()
                }));
                local_get(&at, start + 5, 1);
                assert_eq!(at(start + 6), Instruction::I64Load(AddressOffset::from(8)));
                assert_eq!(at(start + 7), Instruction::I64Const32(1));
                assert_eq!(at(start + 8), Instruction::I64Eq);
                if clean {
                    let Instruction::BrIfNez(offset) = at(start + 9) else {
                        panic!("expected cleanup error branch");
                    };
                    assert_eq!(
                        at(branch_target(start + 9, offset.to_i32())),
                        Instruction::Unreachable
                    );
                } else {
                    assert!(matches!(at(start + 9), Instruction::BrIfEqz(_)));
                    charges.push(charge_at(&at, start + 10));
                    assert_eq!(at(start + 11), Instruction::Unreachable);
                }
                charges
            }
            _ => Vec::new(),
        };

        // Exercise the real compiled code at the fuel boundary. Any
        // import on these paths fails the observer rather than supplying
        // an arbitrary reply that could affect the result.
        let run = |values: &[Value], fuel, expected, consumed| {
            let mut store = Store::new(&engine, ());
            let instance = linker
                .instantiate(&mut store, &module)
                .unwrap()
                .ensure_no_start(&mut store)
                .unwrap();
            store.add_fuel(fuel).unwrap();
            let error = instance
                .get_func(&store, name)
                .unwrap()
                .call(&mut store, values, &mut [Value::I64(0)])
                .unwrap_err();
            let crate::Error::Trap(trap) = error else {
                panic!("{name}: unexpected non-VM error {error}");
            };
            assert!(
                matches!(
                    (trap.trap_code(), expected),
                    (Some(TrapCode::OutOfFuel), TrapCode::OutOfFuel)
                        | (
                            Some(TrapCode::UnreachableCodeReached),
                            TrapCode::UnreachableCodeReached
                        )
                ),
                "{name}, fuel {fuel}: {trap:?}"
            );
            assert_eq!(store.fuel_consumed(), Some(consumed), "{name}, fuel {fuel}");
        };
        let mut values = vec![Value::I64(0); args];
        run(&values, 0, TrapCode::OutOfFuel, 0);
        run(&values, amount - 1, TrapCode::OutOfFuel, 0);
        if caller_guard {
            for tag in (0..256_u64).filter(|tag| *tag != 77) {
                values[0] = Value::I64((0xdead_beef_ab00_0000 | tag) as i64);
                run(&values, amount, TrapCode::UnreachableCodeReached, amount);
            }
        }
        if !account_fuel.is_empty() {
            if caller_guard {
                values[0] = Value::I64(77);
            }
            for tag in (0..256_u64).filter(|tag| *tag != 6 && *tag != 64) {
                values[args - 1] = Value::I64((0xdead_beef_ab00_0000 | tag) as i64);
                let mut paid = 0;
                for &charge in &account_fuel {
                    run(&values, paid + charge - 1, TrapCode::OutOfFuel, paid);
                    paid += charge;
                }
                run(&values, paid, TrapCode::UnreachableCodeReached, paid);
            }
        }
        print!("{name} {amount} {caller_guard}");
        for charge in account_fuel {
            print!(" {charge}");
        }
        println!();
    }
}
