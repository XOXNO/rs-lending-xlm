-- Hand-written: meanings for the functions Aeneas leaves abstract. Trusted base.
--
-- * Rust core library models come from `SorobanLeanAeneas.CoreModels`.
-- * The Soroban host's I256 functions: exact integer arithmetic with the host's
--   traps (add/sub/mul/div trap when the exact result leaves the signed 256-bit
--   range, div and rem_euclid trap on a zero divisor, division truncates,
--   rem_euclid is `Int.emod`).
-- * The Soroban host's U256 functions (soroban-sdk 28.0.0, `src/num.rs`): exact
--   natural-number arithmetic with the host's traps (`add`/`mul` trap above
--   `2^256 - 1`, `sub` traps on underflow, `div` traps on zero and rounds down,
--   `checked_mul` returns `None` instead of trapping, `to_u128` is `Some` below
--   `2^128`, comparisons are the order of the naturals).
module
public import Aeneas
public import OracleAeneas.Types
public import SorobanLeanAeneas.CoreModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open oracle_aeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

/-! ## Soroban host -/

def aeneas_oracle_shim.Error.from_contract_error (code : Std.U32) :
    Result aeneas_oracle_shim.Error :=
  ok { code }

namespace aeneas_oracle_shim.I256

/-- Smallest and largest host I256 values. -/
def MIN : Int := -2^255
def MAX : Int := 2^255 - 1

/-- A host arithmetic result: the exact value, or a trap if it leaves the range. -/
def checked (v : Int) : Result aeneas_oracle_shim.I256 :=
  if MIN ≤ v ∧ v ≤ MAX then ok v else fail .integerOverflow

def from_i128 (_ : aeneas_oracle_shim.Env) (i : Std.I128) : Result aeneas_oracle_shim.I256 :=
  ok (i.val : Int)

/-- `Some` exactly when the value fits `i128`. -/
def to_i128 (v : aeneas_oracle_shim.I256) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 v)

def add (a b : aeneas_oracle_shim.I256) : Result aeneas_oracle_shim.I256 :=
  checked ((a : Int) + b)

def sub (a b : aeneas_oracle_shim.I256) : Result aeneas_oracle_shim.I256 :=
  checked ((a : Int) - b)

def mul (a b : aeneas_oracle_shim.I256) : Result aeneas_oracle_shim.I256 :=
  checked ((a : Int) * b)

def div (a b : aeneas_oracle_shim.I256) : Result aeneas_oracle_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero else checked (Int.tdiv a b)

def rem_euclid (a b : aeneas_oracle_shim.I256) : Result aeneas_oracle_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero
  else if (a : Int) = MIN ∧ (b : Int) = -1 then fail .integerOverflow
  else ok (Int.emod a b)

def Insts.CoreCmpPartialEqI256.eq (a b : aeneas_oracle_shim.I256) : Result Bool :=
  ok (decide ((a : Int) = b))

def Insts.CoreCmpPartialOrdI256.partial_cmp (a b : aeneas_oracle_shim.I256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Int) b))

end aeneas_oracle_shim.I256

namespace aeneas_oracle_shim.U256

/-- Largest host U256 value. -/
def MAX : Nat := 2^256 - 1

/-- A host arithmetic result: the exact value, or a trap if it exceeds `MAX`. -/
def checked (v : Nat) : Result aeneas_oracle_shim.U256 :=
  if v ≤ MAX then ok v else fail .integerOverflow

/-- `Clone`: a copy of the same value. -/
def Insts.CoreCloneClone.clone (a : aeneas_oracle_shim.U256) : Result aeneas_oracle_shim.U256 :=
  ok a

def from_u32 (_ : aeneas_oracle_shim.Env) (u : Std.U32) : Result aeneas_oracle_shim.U256 :=
  ok (u.val : Nat)

def from_u128 (_ : aeneas_oracle_shim.Env) (u : Std.U128) : Result aeneas_oracle_shim.U256 :=
  ok (u.val : Nat)

/-- `Some` exactly when the value fits `u128` (the high 128 bits are zero). -/
def to_u128 (v : aeneas_oracle_shim.U256) : Result (Option Std.U128) :=
  ok (UScalar.tryMkOpt .U128 v)

def add (a b : aeneas_oracle_shim.U256) : Result aeneas_oracle_shim.U256 :=
  checked ((a : Nat) + b)

/-- Unsigned subtraction traps on underflow. -/
def sub (a b : aeneas_oracle_shim.U256) : Result aeneas_oracle_shim.U256 :=
  if (b : Nat) ≤ a then ok ((a : Nat) - b) else fail .integerOverflow

def mul (a b : aeneas_oracle_shim.U256) : Result aeneas_oracle_shim.U256 :=
  checked ((a : Nat) * b)

/-- Division rounds down and traps on a zero divisor. -/
def div (a b : aeneas_oracle_shim.U256) : Result aeneas_oracle_shim.U256 :=
  if (b : Nat) = 0 then fail .divisionByZero else ok ((a : Nat) / b)

/-- `checked_mul`: the exact product, or `None` if it exceeds `MAX`. -/
def checked_mul (a b : aeneas_oracle_shim.U256) : Result (Option aeneas_oracle_shim.U256) :=
  ok (if (a : Nat) * b ≤ MAX then some ((a : Nat) * b) else none)

def Insts.CoreCmpPartialEqU256.eq (a b : aeneas_oracle_shim.U256) : Result Bool :=
  ok (decide ((a : Nat) = b))

def Insts.CoreCmpPartialOrdU256.partial_cmp (a b : aeneas_oracle_shim.U256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Nat) b))

end aeneas_oracle_shim.U256
