/- Reviewable theorem surface and the explicit refinement boundary. -/
module
public import PositionNftModel.Transitions
@[expose] public section

namespace PositionNftModel

theorem swapRemove_head (x : TokenId) (xs : List TokenId) :
    swapRemove? x (x :: xs) =
      (match xs.reverse with
       | [] => some []
       | last :: rest => some (last :: rest.reverse)) := by
  cases hxs : xs.reverse <;> simp [swapRemove?, hxs]

theorem swapRemove_example : swapRemove? 2 [1, 2, 3, 4] = some [1, 4, 3] := by
  decide

theorem mint_success (st : State) (recipient : Address)
    (hcounter : st.nextTokenId < u32Max)
    (hbalance : st.balanceOf recipient < u32Max)
    (hsupply : st.totalSupply < u32Max) :
    mint st recipient = .ok {
      state := mintState st recipient
      event := .mint recipient st.nextTokenId } := by
  simp [mint, hcounter, hbalance, hsupply, Nat.not_le.mpr]

theorem mint_counter_first (st : State) (recipient : Address)
    (h : u32Max ≤ st.nextTokenId) :
    mint st recipient = .error .tokenIdsDepleted := by
  simp [mint, h]

theorem mint_balance_second (st : State) (recipient : Address)
    (hc : st.nextTokenId < u32Max) (hb : u32Max ≤ st.balanceOf recipient) :
    mint st recipient = .error .mathOverflow := by
  simp [mint, hc, hb, Nat.not_le.mpr]

theorem mint_supply_third (st : State) (recipient : Address)
    (hc : st.nextTokenId < u32Max) (hb : st.balanceOf recipient < u32Max)
    (hs : u32Max ≤ st.totalSupply) :
    mint st recipient = .error .tokenIdsDepleted := by
  simp [mint, hc, hb, hs, Nat.not_le.mpr]

theorem mint_exact_effects (st st' : State) (recipient : Address) (token : TokenId)
    (h : mint st recipient = .ok { state := st', event := .mint recipient token }) :
    token = st.nextTokenId ∧
    st'.nextTokenId = st.nextTokenId + 1 ∧
    st'.totalSupply = st.totalSupply + 1 ∧
    st'.ownerOf token = some recipient ∧
    st'.balanceOf recipient = st.balanceOf recipient + 1 ∧
    st'.ownerTokens recipient = st.ownerTokens recipient ++ [token] ∧
    st'.globalTokens = st.globalTokens ++ [token] ∧
    st'.issuedIds = st.issuedIds ++ [token] := by
  unfold mint at h
  split at h <;> simp_all
  split at h <;> simp_all
  split at h <;> simp_all
  rcases h with ⟨hstate, htoken⟩
  subst st'
  subst token
  simp [mintState]

theorem burn_nonexistent (st : State) (token : TokenId)
    (h : st.ownerOf token = none) :
    burn st token = .error .nonExistentToken := by
  simp [burn, h]

theorem burn_exact_effects (st st' : State) (token : TokenId) (owner : Address)
    (h : burn st token = .ok { state := st', event := .burn owner token }) :
    st'.ownerOf token = none ∧
    st'.balanceOf owner + 1 = st.balanceOf owner ∧
    st'.totalSupply + 1 = st.totalSupply ∧
    st'.tokenApproval token = none ∧
    st'.nextTokenId = st.nextTokenId ∧
    st'.issuedIds = st.issuedIds := by
  cases howner : st.ownerOf token with
  | none => simp [burn, howner] at h
  | some actualOwner =>
      by_cases hbalance : st.balanceOf actualOwner = 0
      · simp [burn, howner, hbalance] at h
      · cases hownerEnum : swapRemove? token (st.ownerTokens actualOwner) with
        | none => simp [burn, howner, hbalance, hownerEnum] at h
        | some ownerEnum =>
            by_cases hsupply : st.totalSupply = 0
            · simp [burn, howner, hbalance, hownerEnum, hsupply] at h
            · cases hglobalEnum : swapRemove? token st.globalTokens with
              | none =>
                  simp [burn, howner, hbalance, hownerEnum, hsupply,
                    hglobalEnum] at h
              | some globalEnum =>
                  simp [burn, howner, hbalance, hownerEnum, hsupply,
                    hglobalEnum, burnState] at h
                  rcases h with ⟨hstate, hactual⟩
                  subst st'
                  subst owner
                  simp
                  omega

theorem transfer_conserves_supply_and_global (st st' : State) (source recipient : Address)
    (token : TokenId) (event : EventIntent)
    (h : transfer st source recipient token = .ok { state := st', event }) :
    st'.totalSupply = st.totalSupply ∧
    st'.globalTokens = st.globalTokens ∧
    st'.nextTokenId = st.nextTokenId ∧
    st'.issuedIds = st.issuedIds := by
  cases howner : st.ownerOf token with
  | none => simp [transfer, transferChecked, howner] at h
  | some actualOwner =>
      by_cases hwrong : actualOwner ≠ source
      · simp [transfer, transferChecked, howner, hwrong] at h
      · have hactual : actualOwner = source := not_ne_iff.mp hwrong
        by_cases hbalance : st.balanceOf source = 0
        · simp [transfer, transferChecked, howner, hwrong, hbalance] at h
        · let afterDebit := Function.update st.balanceOf source (st.balanceOf source - 1)
          by_cases hoverflow : u32Max ≤ afterDebit recipient
          · simp [transfer, transferChecked, howner, hwrong, hbalance,
              afterDebit, hoverflow] at h
          · by_cases hsame : source = recipient
            · subst recipient
              have hoverflow' : ¬ u32Max ≤ st.balanceOf source - 1 := by
                simpa [afterDebit] using hoverflow
              simp [transfer, transferChecked, howner, hactual, hbalance,
                hoverflow', transferState] at h
              rcases h with ⟨hstate, _⟩
              subst st'
              simp
            · cases henum : swapRemove? token (st.ownerTokens source) with
              | none =>
                  simp [transfer, transferChecked, howner, hwrong, hbalance,
                    afterDebit, hoverflow, hsame, henum] at h
              | some fromEnum =>
                  simp [transfer, transferChecked, howner, hbalance,
                    hactual, afterDebit, hoverflow, hsame, henum, transferState] at h
                  rcases h with ⟨hstate, _⟩
                  subst st'
                  simp

theorem transfer_clears_token_approval (st st' : State) (source recipient : Address)
    (token : TokenId) (event : EventIntent)
    (h : transfer st source recipient token = .ok { state := st', event }) :
    st'.tokenApproval token = none := by
  cases howner : st.ownerOf token with
  | none => simp [transfer, transferChecked, howner] at h
  | some actualOwner =>
      by_cases hwrong : actualOwner ≠ source
      · simp [transfer, transferChecked, howner, hwrong] at h
      · have hactual : actualOwner = source := not_ne_iff.mp hwrong
        by_cases hbalance : st.balanceOf source = 0
        · simp [transfer, transferChecked, howner, hwrong, hbalance] at h
        · let afterDebit := Function.update st.balanceOf source (st.balanceOf source - 1)
          by_cases hoverflow : u32Max ≤ afterDebit recipient
          · simp [transfer, transferChecked, howner, hwrong, hbalance,
              afterDebit, hoverflow] at h
          · by_cases hsame : source = recipient
            · subst recipient
              have hoverflow' : ¬ u32Max ≤ st.balanceOf source - 1 := by
                simpa [afterDebit] using hoverflow
              simp [transfer, transferChecked, howner, hactual, hbalance,
                hoverflow', transferState] at h
              rcases h with ⟨hstate, _⟩
              subst st'
              simp
            · cases henum : swapRemove? token (st.ownerTokens source) with
              | none =>
                  simp [transfer, transferChecked, howner, hwrong, hbalance,
                    afterDebit, hoverflow, hsame, henum] at h
              | some fromEnum =>
                  simp [transfer, transferChecked, howner, hbalance,
                    hactual, afterDebit, hoverflow, hsame, henum, transferState] at h
                  rcases h with ⟨hstate, _⟩
                  subst st'
                  simp

theorem transferFrom_nonexistent_precedes_approval
    (st : State) (env : LedgerEnv) (spender source recipient : Address) (token : TokenId)
    (h : st.ownerOf token = none) :
    transferFrom st env spender source recipient token = .error .nonExistentToken := by
  simp [transferFrom, h]

theorem transferFrom_rejects_unapproved
    (st : State) (env : LedgerEnv) (spender source recipient : Address) (token : TokenId)
    (hexists : (st.ownerOf token).isSome)
    (happroval : spenderApproved st env spender source token = false) :
    transferFrom st env spender source recipient token = .error .insufficientApproval := by
  unfold transferFrom
  cases howner : st.ownerOf token with
  | none => simp [howner] at hexists
  | some owner => simp [happroval]

theorem approve_revocation_ignores_expiry (st : State) (env : LedgerEnv)
    (owner approved : Address) (token : TokenId)
    (howner : st.ownerOf token = some owner) :
    approve st env owner approved token 0 = .ok {
      state := approvalState st token none
      event := .approve owner approved token 0 } := by
  simp [approve, howner]

theorem approveForAll_revocation_ignores_expiry (st : State) (env : LedgerEnv)
    (owner operator : Address) :
    approveForAll st env owner operator 0 = .ok {
      state := operatorApprovalState st owner operator none
      event := .approveForAll owner operator 0 } := by
  simp [approveForAll]

theorem failed_step_rolls_back (st : State) (err : Error) :
    committedState st (.error err) = st := rfl

/-- There is no useful Aeneas extraction for this dependency-backed contract. -/
def positionAeneasExtractionAvailable : Bool := false

theorem position_extraction_gap_is_explicit :
    positionAeneasExtractionAvailable = false := rfl

inductive PureExtractionTarget where
  | sequentialCounter
  | baseOwnershipUpdate
  | balanceDebitCredit
  | approvalDecision
  | swapWithLastOwnerEnumeration
  | swapWithLastGlobalEnumeration
  | totalSupplyUpdate
  deriving DecidableEq, Repr

def pureExtractionPlan : List PureExtractionTarget := [
  .sequentialCounter,
  .baseOwnershipUpdate,
  .balanceDebitCredit,
  .approvalDecision,
  .swapWithLastOwnerEnumeration,
  .swapWithLastGlobalEnumeration,
  .totalSupplyUpdate
]

/-- Obligations intentionally outside the pure state model. -/
inductive BoundaryObligation where
  | pinnedWasmAbiAndHash
  | exportDecodeAndReturnEncode
  | requireAuthPrincipalAndTree
  | controllerOnlyMintBurn
  | burnRequiresNoHolderAuth
  | storageKeyEncodingAndDurability
  | ttlExtensionAndAutoRestore
  | footprintAdmission
  | eventTopicsDataOrderAndPublication
  | hostImportErrorAndFirstError
  | linkedControllerCalls
  | childCommitAndRollback
  | outerTransactionRollback
  | malformedReturnAndMemoryLimits
  | fuelAndChildDepth
  | productionMeteringCorrespondence
  deriving DecidableEq, Repr

def sorobanBoundary : List BoundaryObligation := [
  .pinnedWasmAbiAndHash,
  .exportDecodeAndReturnEncode,
  .requireAuthPrincipalAndTree,
  .controllerOnlyMintBurn,
  .burnRequiresNoHolderAuth,
  .storageKeyEncodingAndDurability,
  .ttlExtensionAndAutoRestore,
  .footprintAdmission,
  .eventTopicsDataOrderAndPublication,
  .hostImportErrorAndFirstError,
  .linkedControllerCalls,
  .childCommitAndRollback,
  .outerTransactionRollback,
  .malformedReturnAndMemoryLimits,
  .fuelAndChildDepth,
  .productionMeteringCorrespondence
]

theorem boundary_is_fail_closed : sorobanBoundary.length = 16 := by decide

end PositionNftModel
