/- Executable, atomic pure transitions for financially relevant Position NFT writers. -/
module
public import PositionNftModel.State
@[expose] public section

namespace PositionNftModel

inductive Error where
  | nonExistentToken
  | incorrectOwner
  | mathOverflow
  | tokenIdsDepleted
  | invalidApprover
  | invalidLiveUntilLedger
  | insufficientApproval
  | tokenNotFoundInOwnerList
  | tokenNotFoundInGlobalList
  deriving DecidableEq, Repr

inductive EventIntent where
  | mint (recipient : Address) (token : TokenId)
  | burn (source : Address) (token : TokenId)
  | transfer (source recipient : Address) (token : TokenId)
  | approve (approver approved : Address) (token : TokenId) (liveUntil : Ledger)
  | approveForAll (owner operator : Address) (liveUntil : Ledger)
  deriving DecidableEq, Repr

/-- A successful pure transition plus the event the Host must publish. -/
structure Step where
  state : State
  event : EventIntent

abbrev Result := Except Error Step

/-- `renew` has no contract event; its pure effect is an existence check and a frame. -/
abbrev RenewResult := Except Error State

def setOperatorApproval (st : State) (owner operator : Address)
    (value : Option Ledger) : Address → Address → Option Ledger :=
  Function.update st.operatorApproval owner
    (Function.update (st.operatorApproval owner) operator value)

def mintState (st : State) (recipient : Address) : State :=
  let token := st.nextTokenId
  { st with
    nextTokenId := token + 1
    totalSupply := st.totalSupply + 1
    ownerOf := Function.update st.ownerOf token (some recipient)
    balanceOf := Function.update st.balanceOf recipient (st.balanceOf recipient + 1)
    ownerTokens := Function.update st.ownerTokens recipient (st.ownerTokens recipient ++ [token])
    globalTokens := st.globalTokens ++ [token]
    issuedIds := st.issuedIds ++ [token] }

/--
`increment_token_id`, `Base::update`, owner enumeration, then total supply.
The model returns atomically, so every later error rolls the earlier writes and
event intent back.
-/
def mint (st : State) (recipient : Address) : Result :=
  if u32Max ≤ st.nextTokenId then
    .error .tokenIdsDepleted
  else if u32Max ≤ st.balanceOf recipient then
    .error .mathOverflow
  else if u32Max ≤ st.totalSupply then
    .error .tokenIdsDepleted
  else
    .ok { state := mintState st recipient, event := .mint recipient st.nextTokenId }

def burnState (st : State) (owner : Address) (token : TokenId)
    (ownerEnumeration globalEnumeration : List TokenId) : State :=
  { st with
    totalSupply := st.totalSupply - 1
    ownerOf := Function.update st.ownerOf token none
    balanceOf := Function.update st.balanceOf owner (st.balanceOf owner - 1)
    tokenApproval := Function.update st.tokenApproval token none
    ownerTokens := Function.update st.ownerTokens owner ownerEnumeration
    globalTokens := globalEnumeration }

/--
Controller-authorized production order after auth: owner lookup, balance
decrement/approval clear/owner delete, burn event, owner enumeration removal,
supply decrement, then global enumeration removal.
-/
def burn (st : State) (token : TokenId) : Result :=
  match st.ownerOf token with
  | none => .error .nonExistentToken
  | some owner =>
      if st.balanceOf owner = 0 then
        .error .mathOverflow
      else
        match swapRemove? token (st.ownerTokens owner) with
        | none => .error .tokenNotFoundInOwnerList
        | some ownerEnumeration =>
            if st.totalSupply = 0 then
              .error .mathOverflow
            else
              match swapRemove? token st.globalTokens with
              | none => .error .tokenNotFoundInGlobalList
              | some globalEnumeration =>
                  .ok {
                    state := burnState st owner token ownerEnumeration globalEnumeration
                    event := .burn owner token }

def transferBalances (st : State) (source recipient : Address) : Address → Nat :=
  let afterDebit := Function.update st.balanceOf source (st.balanceOf source - 1)
  Function.update afterDebit recipient (afterDebit recipient + 1)

def transferState (st : State) (source recipient : Address) (token : TokenId)
    (fromEnumeration : List TokenId) : State :=
  let balances := transferBalances st source recipient
  if source = recipient then
    { st with
      balanceOf := balances
      tokenApproval := Function.update st.tokenApproval token none }
  else
    let afterRemove := Function.update st.ownerTokens source fromEnumeration
    { st with
      ownerOf := Function.update st.ownerOf token (some recipient)
      balanceOf := balances
      tokenApproval := Function.update st.tokenApproval token none
      ownerTokens := Function.update afterRemove recipient (afterRemove recipient ++ [token]) }

/-- Base update and enumerable owner-list update, excluding Host auth. -/
def transferChecked (st : State) (source recipient : Address) (token : TokenId) : Result :=
  match st.ownerOf token with
  | none => .error .nonExistentToken
  | some actualOwner =>
      if actualOwner ≠ source then
        .error .incorrectOwner
      else if st.balanceOf source = 0 then
        .error .mathOverflow
      else
        let afterDebit := Function.update st.balanceOf source (st.balanceOf source - 1)
        if u32Max ≤ afterDebit recipient then
          .error .mathOverflow
        else if source = recipient then
          .ok {
            state := transferState st source recipient token (st.ownerTokens source)
            event := .transfer source recipient token }
        else
          match swapRemove? token (st.ownerTokens source) with
          | none => .error .tokenNotFoundInOwnerList
          | some fromEnumeration =>
              .ok {
                state := transferState st source recipient token fromEnumeration
                event := .transfer source recipient token }

/-- Direct `transfer`; `from.require_auth()` is a boundary obligation. -/
def transfer (st : State) (source recipient : Address) (token : TokenId) : Result :=
  transferChecked st source recipient token

def tokenApprovalLive (st : State) (env : LedgerEnv) (spender : Address)
    (token : TokenId) : Bool :=
  match st.tokenApproval token with
  | none => false
  | some approval => approval.approved = spender && approval.live env

def spenderApproved (st : State) (env : LedgerEnv) (spender source : Address)
    (token : TokenId) : Bool :=
  spender = source || tokenApprovalLive st env spender token || operatorLive st env source spender

/--
Delegated transfer checks token existence through `get_approved`, then the
spender decision, before `Base::update` checks the supplied `from` owner.
-/
def transferFrom (st : State) (env : LedgerEnv) (spender source recipient : Address)
    (token : TokenId) : Result :=
  match st.ownerOf token with
  | none => .error .nonExistentToken
  | some _ =>
      if spenderApproved st env spender source token then
        transferChecked st source recipient token
      else
        .error .insufficientApproval

def approvalState (st : State) (token : TokenId) (value : Option Approval) : State :=
  { st with tokenApproval := Function.update st.tokenApproval token value }

/-- Exact owner/operator and expiry branch order for per-token approval. -/
def approve (st : State) (env : LedgerEnv) (approver approved : Address)
    (token : TokenId) (liveUntil : Ledger) : Result :=
  match st.ownerOf token with
  | none => .error .nonExistentToken
  | some owner =>
      if approver ≠ owner && !operatorLive st env owner approver then
        .error .invalidApprover
      else if liveUntil = 0 then
        .ok {
          state := approvalState st token none
          event := .approve approver approved token liveUntil }
      else if env.maxLiveUntil < liveUntil || liveUntil < env.current then
        .error .invalidLiveUntilLedger
      else
        .ok {
          state := approvalState st token (some { approved, liveUntil })
          event := .approve approver approved token liveUntil }

def operatorApprovalState (st : State) (owner operator : Address)
    (value : Option Ledger) : State :=
  { st with operatorApproval := setOperatorApproval st owner operator value }

/-- Exact revoke-before-validation branch order for blanket approval. -/
def approveForAll (st : State) (env : LedgerEnv) (owner operator : Address)
    (liveUntil : Ledger) : Result :=
  if liveUntil = 0 then
    .ok {
      state := operatorApprovalState st owner operator none
      event := .approveForAll owner operator liveUntil }
  else if env.maxLiveUntil < liveUntil || liveUntil < env.current then
    .error .invalidLiveUntilLedger
  else
    .ok {
      state := operatorApprovalState st owner operator (some liveUntil)
      event := .approveForAll owner operator liveUntil }

/--
Pure projection of permissionless `renew`: reject a missing token with the
standard NFT error and preserve every accounting field on success. TTL writes,
their order, and failure behavior remain linked-Host obligations.
-/
def renew (st : State) (token : TokenId) : RenewResult :=
  match st.ownerOf token with
  | none => .error .nonExistentToken
  | some _ => .ok st

/-- Atomic interpretation: failed pure steps expose no committed state. -/
def committedState (before : State) : Result → State
  | .error _ => before
  | .ok step => step.state

/-- Atomic interpretation for the event-free `renew` projection. -/
def committedRenewState (before : State) : RenewResult → State
  | .error _ => before
  | .ok after => after

end PositionNftModel
