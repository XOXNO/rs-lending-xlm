/-
Pure state used to refine the Position NFT's OpenZeppelin 0.8.0 state
transitions. Host effects are deliberately absent; `Spec.lean` lists every
Soroban obligation that must be discharged around this model.
-/
module
public import Mathlib.Tactic
@[expose] public section

namespace PositionNftModel

abbrev Address := Nat
abbrev TokenId := Nat
abbrev Ledger := Nat

/-- Largest value representable by the contract's `u32` counters. -/
def u32Max : Nat := 2 ^ 32 - 1

def FitsU32 (n : Nat) : Prop := n ≤ u32Max

structure Approval where
  approved : Address
  liveUntil : Ledger
  deriving DecidableEq, Repr

/--
The stored accounting state. Function-valued fields model keyed Soroban
storage, while the lists model the dense enumerable arrays. `issuedIds`
contains the constructor-reserved id `0` and every subsequently returned id;
burn never removes an id from this history.
-/
structure State where
  nextTokenId : TokenId
  totalSupply : Nat
  ownerOf : TokenId → Option Address
  balanceOf : Address → Nat
  tokenApproval : TokenId → Option Approval
  operatorApproval : Address → Address → Option Ledger
  ownerTokens : Address → List TokenId
  globalTokens : List TokenId
  issuedIds : List TokenId

/-- State immediately after the production constructor consumes id `0`. -/
def initial : State where
  nextTokenId := 1
  totalSupply := 0
  ownerOf := fun _ => none
  balanceOf := fun _ => 0
  tokenApproval := fun _ => none
  operatorApproval := fun _ _ => none
  ownerTokens := fun _ => []
  globalTokens := []
  issuedIds := [0]

structure LedgerEnv where
  current : Ledger
  maxLiveUntil : Ledger
  deriving DecidableEq, Repr

def Approval.live (env : LedgerEnv) (approval : Approval) : Bool :=
  decide (env.current ≤ approval.liveUntil)

def operatorLive (st : State) (env : LedgerEnv) (owner operator : Address) : Bool :=
  match st.operatorApproval owner operator with
  | none => false
  | some liveUntil => decide (env.current ≤ liveUntil)

/--
OpenZeppelin enumeration removal is swap-with-last followed by pop. This
recursive definition has the same visible list result: the final element is
moved into the removed element's slot, and relative order otherwise stays.
-/
def swapRemove? (needle : TokenId) : List TokenId → Option (List TokenId)
  | [] => none
  | x :: xs =>
      if x = needle then
        match xs.reverse with
        | [] => some []
        | last :: reversedInit => some (last :: reversedInit.reverse)
      else
        match swapRemove? needle xs with
        | none => none
        | some ys => some (x :: ys)

/-- Core ownership, enumeration, accounting, range and non-reuse invariant. -/
structure Invariant (st : State) : Prop where
  nextFits : FitsU32 st.nextTokenId
  supplyFits : FitsU32 st.totalSupply
  balanceFits : ∀ owner, FitsU32 (st.balanceOf owner)
  globalNoDup : st.globalTokens.Nodup
  ownerNoDup : ∀ owner, (st.ownerTokens owner).Nodup
  ownerEnumeration : ∀ token owner,
    st.ownerOf token = some owner ↔ token ∈ st.ownerTokens owner
  globalEnumeration : ∀ token,
    token ∈ st.globalTokens ↔ (st.ownerOf token).isSome
  balanceExact : ∀ owner, st.balanceOf owner = (st.ownerTokens owner).length
  supplyExact : st.totalSupply = st.globalTokens.length
  issuedNoDup : st.issuedIds.Nodup
  issuedBeforeCounter : ∀ token, token ∈ st.issuedIds → token < st.nextTokenId
  nextUnissued : st.nextTokenId ∉ st.issuedIds
  liveTokenIssued : ∀ token, (st.ownerOf token).isSome → token ∈ st.issuedIds
  approvalHasToken : ∀ token approval,
    st.tokenApproval token = some approval → (st.ownerOf token).isSome

theorem initial_invariant : Invariant initial := by
  constructor <;> simp [initial, FitsU32, u32Max]

end PositionNftModel
