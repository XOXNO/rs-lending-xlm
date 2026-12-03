-- Hand-written: meanings for the functions Aeneas leaves abstract. Trusted base.
--
-- * Rust core range checks. The common arithmetic and Option models come
--   from `LendingAeneas.CoreModels`.
-- * The Soroban host's I256 functions, as exact integer arithmetic with the
--   host's traps: add/sub/mul/div trap when the exact result leaves the
--   256-bit range, div and rem_euclid trap on a zero divisor, rem_euclid traps
--   on (MIN, -1) like `checked_rem_euclid`. Division truncates toward zero
--   (`Int.tdiv`); the Euclidean remainder is `Int.emod` (in [0, |d|)).
module
public import Aeneas
public import RatesAeneas.Types
public import LendingAeneas.CoreModels
@[expose] public section
open Aeneas Aeneas.Std Result ControlFlow Error
open rates_aeneas
set_option linter.dupNamespace false
set_option linter.hashCommand false
set_option linter.unusedVariables false
set_option linter.style.whitespace false
set_option linter.style.setOption false
set_option linter.style.longLine false
set_option linter.internalConstructors false

/-! ## Rust core library -/

/-- `Range::contains`: `start <= item && item < end` (short-circuiting). -/
def core.ops.range.Range.contains {Idx : Type _} {U : Type _}
    (_ : core.cmp.PartialOrd Idx Idx) (idxU : core.cmp.PartialOrd Idx U)
    (uIdx : core.cmp.PartialOrd U Idx) (r : core.ops.range.Range Idx) (item : U) :
    Result Bool := do
  let lo ← idxU.le r.start item
  if lo then uIdx.lt item r.«end» else ok false

/-! ## Soroban host -/

def aeneas_soroban_shim.Error.from_contract_error (code : Std.U32) :
    Result aeneas_soroban_shim.Error :=
  ok { code }

namespace aeneas_soroban_shim.I256

/-- Smallest and largest host I256 values. -/
def MIN : Int := -2^255
def MAX : Int := 2^255 - 1

/-- A host arithmetic result: the exact value, or a trap if it leaves the range. -/
def checked (v : Int) : Result aeneas_soroban_shim.I256 :=
  if MIN ≤ v ∧ v ≤ MAX then ok v else fail .integerOverflow

def from_i128 (_ : aeneas_soroban_shim.Env) (i : Std.I128) : Result aeneas_soroban_shim.I256 :=
  ok (i.val : Int)

/-- `Some` exactly when the value fits `i128`. -/
def to_i128 (v : aeneas_soroban_shim.I256) : Result (Option Std.I128) :=
  ok (IScalar.tryMkOpt .I128 v)

def add (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) + b)

def sub (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) - b)

def mul (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  checked ((a : Int) * b)

def div (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero else checked (Int.tdiv a b)

def rem_euclid (a b : aeneas_soroban_shim.I256) : Result aeneas_soroban_shim.I256 :=
  if (b : Int) = 0 then fail .divisionByZero
  else if (a : Int) = MIN ∧ (b : Int) = -1 then fail .integerOverflow
  else ok (Int.emod a b)

def Insts.CoreCmpPartialEqI256.eq (a b : aeneas_soroban_shim.I256) : Result Bool :=
  ok (decide ((a : Int) = b))

def Insts.CoreCmpPartialOrdI256.partial_cmp (a b : aeneas_soroban_shim.I256) :
    Result (Option Ordering) :=
  ok (some (compare (a : Int) b))

end aeneas_soroban_shim.I256
