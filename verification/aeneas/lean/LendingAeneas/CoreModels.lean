module
public import Aeneas
@[expose] public section

open Aeneas Aeneas.Std Result

/-! # Shared external models for the Rust core library

The extraction libraries use these definitions at the same names. Each model
describes a Rust core operation that the pinned Aeneas standard library leaves
external.
-/

/-- `i128::checked_pow`: the exact power when it fits `i128`, else `None`. -/
def core.num.I128.checked_pow (x : Std.I128) (e : Std.U32) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 (x.val ^ e.val))

/-- `u32::abs_diff`: `|a - b|`, which always fits. -/
def core.num.U32.abs_diff (a b : Std.U32) : Result Std.U32 :=
  UScalar.tryMk .U32 (if b.val ≤ a.val then a.val - b.val else b.val - a.val)

/-- `impl From<u32> for i128`: the same integer (always fits). -/
def I128.Insts.CoreConvertFromU32.from (x : Std.U32) : Result Std.I128 :=
  IScalar.tryMk .I128 (x.val : Int)

def core.option.Option.unwrap_or_else {T : Type _} {F : Type _}
    (inst : core.ops.function.FnOnce F Unit T) (o : Option T) (f : F) : Result T :=
  match o with
  | some x => ok x
  | none => inst.call_once f ()

def core.option.Option.map_or {T : Type _} {U : Type _} {F : Type _}
    (inst : core.ops.function.FnOnce F T U) (o : Option T) (default : U) (f : F) : Result U :=
  match o with
  | some x => inst.call_once f x
  | none => ok default

def core.option.Option.and_then {T : Type _} {U : Type _} {F : Type _}
    (inst : core.ops.function.FnOnce F T (Option U)) (o : Option T) (f : F) :
    Result (Option U) :=
  match o with
  | some x => inst.call_once f x
  | none => ok none

/-- The `?` operator on `Option`: continue with the value, or break with `None`. -/
def core.option.Option.Insts.CoreOpsTry_traitTry.branch {T : Type _} (o : Option T) :
    Result (core.ops.control_flow.ControlFlow (Option Never) T) :=
  match o with
  | some x => ok (.Continue x)
  | none => ok (.Break none)

def core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual
    (T : Type _) (_ : Option Never) : Result (Option T) :=
  ok none
