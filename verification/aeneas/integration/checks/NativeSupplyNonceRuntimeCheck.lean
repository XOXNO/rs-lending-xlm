import NativeSupplyNonceRuntime

namespace LendingVerification.NativeSupplyNonceRuntimeCheck

open Aeneas.Std SorobanLean.Host SorobanLean.Host.Budget NativeStorageProtocol28.NativeStorageHas
open NativeSupplyNonceRuntime

private def schedule : Schedule := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨1, 0⟩⟩

private def meter (cpuLimit memoryLimit : UInt64) : Meter :=
  { normal := ⟨⟨cpuLimit, 0, 0⟩, ⟨memoryLimit, 0, 0⟩⟩
    shadowCpu := ⟨1000, 0⟩
    shadowMemory := ⟨1000, 0⟩ }

private def clock : Clock := ⟨50#u32, 500#u32, 10#u32⟩
private def nonce : AuthNonce.Key := ⟨.account 7, BitVec.ofInt 64 (-17)⟩
private def nonceKey := NativeSupplyNonce.nativeNonceKey nonce
private def emptyRows : StorageMutation.LedgerRows := #[(nonceKey, none)]
private def freshValue := writeValue nonce 59#u32

private def run (rows : StorageMutation.LedgerRows) (cpuLimit memoryLimit : UInt64) :=
  consume schedule 100 (fun _ _ charged => (.error Bridge.internalError, charged))
    clock #[(nonceKey, true)] rows nonce 52#u32 (meter cpuLimit memoryLimit)

#guard match run emptyRows 1000 1000 with
  | ⟨.ok (), rows, _⟩ =>
    match rows.toList with
    | [(_, some (payload, some ttl))] => payload == freshValue.entry.1 && ttl.val == 59
    | _ => false
  | _ => false

#guard match run #[(nonceKey, some freshValue.entry)] 1000 1000 with
  | ⟨.error ⟨9, 4⟩, rows, reached⟩ =>
    reached.normal.cpu.consumed < (run emptyRows 1000 1000).meter.normal.cpu.consumed &&
      rows.toList.length == 1
  | _ => false

private def failedBeforeCommit (cpuLimit memoryLimit : UInt64) : Bool :=
  match run emptyRows cpuLimit memoryLimit with
  | ⟨.error ⟨7, 5⟩, rows, _⟩ =>
    match rows.toList with
    | [(_, none)] => true
    | _ => false
  | _ => false

-- Each charge costs one unit in both lanes. Exhaust either resource at each
-- possible cutoff and require the fresh nonce slot to remain absent.
#guard (let final := (run emptyRows 1000 1000).meter
  final.normal.cpu.consumed > 0 &&
    (List.range final.normal.cpu.consumed.toNat).all (fun n => failedBeforeCommit (UInt64.ofNat n) 1000) &&
    (List.range final.normal.memory.consumed.toNat).all (fun n => failedBeforeCommit 1000 (UInt64.ofNat n)))

end LendingVerification.NativeSupplyNonceRuntimeCheck
