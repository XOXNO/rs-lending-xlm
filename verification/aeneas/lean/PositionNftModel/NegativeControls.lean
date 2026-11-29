/- Concrete mutations that must be rejected by the executable specification. -/
module
public import PositionNftModel.Spec
@[expose] public section

namespace PositionNftModel

def oneTokenState : State where
  nextTokenId := 2
  totalSupply := 1
  ownerOf := fun token => if token = 1 then some 10 else none
  balanceOf := fun owner => if owner = 10 then 1 else 0
  tokenApproval := fun _ => none
  operatorApproval := fun _ _ => none
  ownerTokens := fun owner => if owner = 10 then [1] else []
  globalTokens := [1]
  issuedIds := [0, 1]

def testEnv : LedgerEnv := { current := 10, maxLiveUntil := 100 }

theorem reject_mint_at_u32_max :
    mint { oneTokenState with nextTokenId := u32Max } 10 =
      .error .tokenIdsDepleted := by
  simp [mint]

theorem reject_burn_nonexistent :
    burn oneTokenState 9 = .error .nonExistentToken := by rfl

theorem reject_transfer_wrong_owner :
    transfer oneTokenState 11 12 1 = .error .incorrectOwner := by rfl

theorem reject_delegated_transfer_without_live_approval :
    transferFrom oneTokenState testEnv 12 10 13 1 =
      .error .insufficientApproval := by rfl

theorem reject_invalid_approval_expiry :
    approve oneTokenState testEnv 10 12 1 9 =
      .error .invalidLiveUntilLedger := by rfl

theorem reject_missing_owner_enumeration :
    burn { oneTokenState with ownerTokens := fun _ => [] } 1 =
      .error .tokenNotFoundInOwnerList := by rfl

theorem reject_missing_global_enumeration :
    burn { oneTokenState with globalTokens := [] } 1 =
      .error .tokenNotFoundInGlobalList := by rfl

theorem reject_balance_underflow :
    burn { oneTokenState with balanceOf := fun _ => 0 } 1 =
      .error .mathOverflow := by rfl

theorem reject_supply_underflow :
    burn { oneTokenState with totalSupply := 0 } 1 =
      .error .mathOverflow := by rfl

theorem reject_recipient_balance_overflow :
    transfer {
      oneTokenState with
      balanceOf := fun owner => if owner = 10 then 1 else if owner = 12 then u32Max else 0
    } 10 12 1 = .error .mathOverflow := by
  simp [transfer, transferChecked, oneTokenState, u32Max]

theorem same_owner_transfer_keeps_balance :
    match transfer oneTokenState 10 10 1 with
    | .ok step => step.state.balanceOf 10 = 1
    | .error _ => False := by rfl

end PositionNftModel
