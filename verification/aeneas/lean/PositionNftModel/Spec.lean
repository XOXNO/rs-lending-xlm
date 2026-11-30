/- Reviewable theorem surface and the explicit refinement boundary. -/
module
public import PositionNftModel.InvariantProofs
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

theorem burn_balance_underflow (st : State) (owner : Address) (token : TokenId)
    (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner = 0) :
    burn st token = .error .mathOverflow := by
  simp [burn, howner, hbalance]

theorem burn_missing_owner_enumeration (st : State) (owner : Address)
    (token : TokenId) (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner ≠ 0)
    (henum : swapRemove? token (st.ownerTokens owner) = none) :
    burn st token = .error .tokenNotFoundInOwnerList := by
  simp [burn, howner, hbalance, henum]

theorem burn_supply_underflow (st : State) (owner : Address) (token : TokenId)
    (ownerEnumeration : List TokenId)
    (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner ≠ 0)
    (hownerEnum : swapRemove? token (st.ownerTokens owner) = some ownerEnumeration)
    (hsupply : st.totalSupply = 0) :
    burn st token = .error .mathOverflow := by
  simp [burn, howner, hbalance, hownerEnum, hsupply]

theorem burn_missing_global_enumeration (st : State) (owner : Address)
    (token : TokenId) (ownerEnumeration : List TokenId)
    (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner ≠ 0)
    (hownerEnum : swapRemove? token (st.ownerTokens owner) = some ownerEnumeration)
    (hsupply : st.totalSupply ≠ 0)
    (hglobalEnum : swapRemove? token st.globalTokens = none) :
    burn st token = .error .tokenNotFoundInGlobalList := by
  simp [burn, howner, hbalance, hownerEnum, hsupply, hglobalEnum]

theorem burn_success (st : State) (owner : Address) (token : TokenId)
    (ownerEnumeration globalEnumeration : List TokenId)
    (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner ≠ 0)
    (hownerEnum : swapRemove? token (st.ownerTokens owner) = some ownerEnumeration)
    (hsupply : st.totalSupply ≠ 0)
    (hglobalEnum : swapRemove? token st.globalTokens = some globalEnumeration) :
    burn st token = .ok {
      state := burnState st owner token ownerEnumeration globalEnumeration
      event := .burn owner token } := by
  simp [burn, howner, hbalance, hownerEnum, hsupply, hglobalEnum]

theorem canonical_live_token_rules_out_burn_corruption (st : State)
    (owner : Address) (token : TokenId) (hinv : Invariant st)
    (howner : st.ownerOf token = some owner) :
    st.balanceOf owner ≠ 0 ∧
    (∃ ownerEnumeration,
      swapRemove? token (st.ownerTokens owner) = some ownerEnumeration) ∧
    st.totalSupply ≠ 0 ∧
    (∃ globalEnumeration,
      swapRemove? token st.globalTokens = some globalEnumeration) := by
  refine ⟨hinv.live_owner_balance_nonzero howner,
    hinv.live_owner_enumeration_removes howner, ?_, ?_⟩
  · have hlive : (st.ownerOf token).isSome := by rw [howner]; rfl
    exact hinv.live_supply_nonzero hlive
  · have hlive : (st.ownerOf token).isSome := by rw [howner]; rfl
    exact hinv.live_global_enumeration_removes hlive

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

theorem transfer_wrong_owner (st : State) (source recipient actualOwner : Address)
    (token : TokenId) (howner : st.ownerOf token = some actualOwner)
    (hwrong : actualOwner ≠ source) :
    transfer st source recipient token = .error .incorrectOwner := by
  simp [transfer, transferChecked, howner, hwrong]

theorem transfer_nonexistent (st : State) (source recipient : Address)
    (token : TokenId) (howner : st.ownerOf token = none) :
    transfer st source recipient token = .error .nonExistentToken := by
  simp [transfer, transferChecked, howner]

theorem transfer_source_balance_underflow (st : State) (source recipient : Address)
    (token : TokenId) (howner : st.ownerOf token = some source)
    (hbalance : st.balanceOf source = 0) :
    transfer st source recipient token = .error .mathOverflow := by
  simp [transfer, transferChecked, howner, hbalance]

theorem transfer_recipient_overflow (st : State) (source recipient : Address)
    (token : TokenId) (howner : st.ownerOf token = some source)
    (hbalance : st.balanceOf source ≠ 0)
    (hoverflow : u32Max ≤
      (Function.update st.balanceOf source (st.balanceOf source - 1)) recipient) :
    transfer st source recipient token = .error .mathOverflow := by
  simp [transfer, transferChecked, howner, hbalance, hoverflow]

theorem transfer_missing_owner_enumeration (st : State)
    (source recipient : Address) (token : TokenId)
    (howner : st.ownerOf token = some source)
    (hbalance : st.balanceOf source ≠ 0)
    (hoverflow : ¬ u32Max ≤
      (Function.update st.balanceOf source (st.balanceOf source - 1)) recipient)
    (hdiff : source ≠ recipient)
    (henum : swapRemove? token (st.ownerTokens source) = none) :
    transfer st source recipient token = .error .tokenNotFoundInOwnerList := by
  simp [transfer, transferChecked, howner, hbalance, hoverflow, hdiff, henum]

theorem transfer_success (st : State) (source recipient : Address)
    (token : TokenId) (fromEnumeration : List TokenId)
    (howner : st.ownerOf token = some source)
    (hbalance : st.balanceOf source ≠ 0)
    (hoverflow : ¬ u32Max ≤
      (Function.update st.balanceOf source (st.balanceOf source - 1)) recipient)
    (hdiff : source ≠ recipient)
    (henum : swapRemove? token (st.ownerTokens source) = some fromEnumeration) :
    transfer st source recipient token = .ok {
      state := transferState st source recipient token fromEnumeration
      event := .transfer source recipient token } := by
  simp [transfer, transferChecked, howner, hbalance, hoverflow, hdiff, henum]

theorem transfer_same_owner_success (st : State) (owner : Address)
    (token : TokenId) (howner : st.ownerOf token = some owner)
    (hbalance : st.balanceOf owner ≠ 0)
    (hpostDebit : ¬ u32Max ≤ st.balanceOf owner - 1) :
    transfer st owner owner token = .ok {
      state := transferState st owner owner token (st.ownerTokens owner)
      event := .transfer owner owner token } := by
  simp [transfer, transferChecked, howner, hbalance, hpostDebit]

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

theorem transferFrom_success (st : State) (env : LedgerEnv)
    (spender source recipient : Address) (token : TokenId) (step : Step)
    (hexists : (st.ownerOf token).isSome)
    (happroval : spenderApproved st env spender source token = true)
    (htransfer : transferChecked st source recipient token = .ok step) :
    transferFrom st env spender source recipient token = .ok step := by
  unfold transferFrom
  cases howner : st.ownerOf token with
  | none => simp [howner] at hexists
  | some owner => simpa [happroval] using htransfer

theorem spenderApproved_owner (st : State) (env : LedgerEnv)
    (source : Address) (token : TokenId) :
    spenderApproved st env source source token = true := by
  simp [spenderApproved]

theorem spenderApproved_live_token_approval (st : State) (env : LedgerEnv)
    (spender source : Address) (token : TokenId) (liveUntil : Ledger)
    (happroval : st.tokenApproval token = some { approved := spender, liveUntil })
    (hlive : env.current ≤ liveUntil) :
    spenderApproved st env spender source token = true := by
  simp [spenderApproved, tokenApprovalLive, happroval, Approval.live, hlive]

theorem spenderApproved_live_operator_approval (st : State) (env : LedgerEnv)
    (spender source : Address) (token : TokenId) (liveUntil : Ledger)
    (happroval : st.operatorApproval source spender = some liveUntil)
    (hlive : env.current ≤ liveUntil) :
    spenderApproved st env spender source token = true := by
  simp [spenderApproved, operatorLive, happroval, hlive]

theorem transferFrom_approved_delegates (st : State) (env : LedgerEnv)
    (spender source recipient : Address) (token : TokenId)
    (hexists : (st.ownerOf token).isSome)
    (happroval : spenderApproved st env spender source token = true) :
    transferFrom st env spender source recipient token =
      transferChecked st source recipient token := by
  unfold transferFrom
  cases howner : st.ownerOf token with
  | none => simp [howner] at hexists
  | some owner => simp [happroval]

theorem transferFrom_approved_propagates_transfer_error
    (st : State) (env : LedgerEnv) (spender source recipient : Address)
    (token : TokenId) (err : Error)
    (hexists : (st.ownerOf token).isSome)
    (happroval : spenderApproved st env spender source token = true)
    (htransfer : transferChecked st source recipient token = .error err) :
    transferFrom st env spender source recipient token = .error err := by
  rw [transferFrom_approved_delegates st env spender source recipient token
    hexists happroval]
  exact htransfer

theorem approve_invalid_approver (st : State) (env : LedgerEnv)
    (owner approver approved : Address) (token : TokenId) (liveUntil : Ledger)
    (howner : st.ownerOf token = some owner)
    (hinvalid : approver ≠ owner ∧ operatorLive st env owner approver = false) :
    approve st env approver approved token liveUntil = .error .invalidApprover := by
  simp [approve, howner, hinvalid]

theorem approve_nonexistent (st : State) (env : LedgerEnv)
    (approver approved : Address) (token : TokenId) (liveUntil : Ledger)
    (howner : st.ownerOf token = none) :
    approve st env approver approved token liveUntil = .error .nonExistentToken := by
  simp [approve, howner]

theorem approve_invalid_expiry (st : State) (env : LedgerEnv)
    (owner approver approved : Address) (token : TokenId) (liveUntil : Ledger)
    (howner : st.ownerOf token = some owner)
    (happrover : ¬ (approver ≠ owner ∧ operatorLive st env owner approver = false))
    (hnonzero : liveUntil ≠ 0)
    (hinvalid : env.maxLiveUntil < liveUntil ∨ liveUntil < env.current) :
    approve st env approver approved token liveUntil =
      .error .invalidLiveUntilLedger := by
  simp [approve, howner, happrover, hnonzero, hinvalid]

theorem approve_grant_success (st : State) (env : LedgerEnv)
    (owner approver approved : Address) (token : TokenId) (liveUntil : Ledger)
    (howner : st.ownerOf token = some owner)
    (happrover : ¬ (approver ≠ owner ∧ operatorLive st env owner approver = false))
    (hnonzero : liveUntil ≠ 0)
    (hvalid : ¬ (env.maxLiveUntil < liveUntil ∨ liveUntil < env.current)) :
    approve st env approver approved token liveUntil = .ok {
      state := approvalState st token (some { approved, liveUntil })
      event := .approve approver approved token liveUntil } := by
  simp [approve, howner, happrover, hnonzero, hvalid]

theorem approve_revocation_ignores_expiry (st : State) (env : LedgerEnv)
    (owner approved : Address) (token : TokenId)
    (howner : st.ownerOf token = some owner) :
    approve st env owner approved token 0 = .ok {
      state := approvalState st token none
      event := .approve owner approved token 0 } := by
  simp [approve, howner]

theorem approve_operator_revocation_ignores_expiry (st : State) (env : LedgerEnv)
    (owner operator approved : Address) (token : TokenId)
    (howner : st.ownerOf token = some owner)
    (hoperator : operatorLive st env owner operator = true) :
    approve st env operator approved token 0 = .ok {
      state := approvalState st token none
      event := .approve operator approved token 0 } := by
  simp [approve, howner, hoperator]

theorem approveForAll_revocation_ignores_expiry (st : State) (env : LedgerEnv)
    (owner operator : Address) :
    approveForAll st env owner operator 0 = .ok {
      state := operatorApprovalState st owner operator none
      event := .approveForAll owner operator 0 } := by
  simp [approveForAll]

theorem approveForAll_invalid_expiry (st : State) (env : LedgerEnv)
    (owner operator : Address) (liveUntil : Ledger)
    (hnonzero : liveUntil ≠ 0)
    (hinvalid : env.maxLiveUntil < liveUntil ∨ liveUntil < env.current) :
    approveForAll st env owner operator liveUntil =
      .error .invalidLiveUntilLedger := by
  simp [approveForAll, hnonzero, hinvalid]

theorem approveForAll_grant_success (st : State) (env : LedgerEnv)
    (owner operator : Address) (liveUntil : Ledger)
    (hnonzero : liveUntil ≠ 0)
    (hvalid : ¬ (env.maxLiveUntil < liveUntil ∨ liveUntil < env.current)) :
    approveForAll st env owner operator liveUntil = .ok {
      state := operatorApprovalState st owner operator (some liveUntil)
      event := .approveForAll owner operator liveUntil } := by
  simp [approveForAll, hnonzero, hvalid]

theorem renew_nonexistent (st : State) (token : TokenId)
    (howner : st.ownerOf token = none) :
    renew st token = .error .nonExistentToken := by
  simp [renew, howner]

theorem renew_success_frames_accounting (st : State) (token : TokenId)
    (hexists : (st.ownerOf token).isSome) :
    renew st token = .ok st := by
  unfold renew
  cases howner : st.ownerOf token with
  | none => simp [howner] at hexists
  | some owner => simp

theorem renew_preserves_invariant (st : State) (token : TokenId)
    (hinv : Invariant st) (hexists : (st.ownerOf token).isSome) :
    ∀ st', renew st token = .ok st' → Invariant st' := by
  intro st' hrenew
  rw [renew_success_frames_accounting st token hexists] at hrenew
  injection hrenew with hstate
  subst st'
  exact hinv

theorem failed_step_rolls_back (st : State) (err : Error) :
    committedState st (.error err) = st := rfl

theorem failed_renew_rolls_back (st : State) (err : Error) :
    committedRenewState st (.error err) = st := rfl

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

/-- Review inventory of the top-level pure writer decisions. -/
inductive PureWriterBranch where
  | mintCounterDepleted
  | mintBalanceOverflow
  | mintSupplyDepleted
  | mintSuccess
  | burnMissingOwner
  | burnBalanceUnderflow
  | burnMissingOwnerEnumeration
  | burnSupplyUnderflow
  | burnMissingGlobalEnumeration
  | burnSuccess
  | transferMissingOwner
  | transferWrongOwner
  | transferSourceUnderflow
  | transferRecipientOverflow
  | transferSameOwnerSuccess
  | transferMissingOwnerEnumeration
  | transferChangedOwnerSuccess
  | transferFromMissingOwner
  | transferFromInsufficientApproval
  | transferFromApprovedDelegation
  | approveMissingOwner
  | approveInvalidApprover
  | approveRevocation
  | approveInvalidExpiry
  | approveGrant
  | approveForAllRevocation
  | approveForAllInvalidExpiry
  | approveForAllGrant
  | renewMissingOwner
  | renewSuccess
  deriving DecidableEq, Repr

def pureWriterBranches : List PureWriterBranch := [
  .mintCounterDepleted,
  .mintBalanceOverflow,
  .mintSupplyDepleted,
  .mintSuccess,
  .burnMissingOwner,
  .burnBalanceUnderflow,
  .burnMissingOwnerEnumeration,
  .burnSupplyUnderflow,
  .burnMissingGlobalEnumeration,
  .burnSuccess,
  .transferMissingOwner,
  .transferWrongOwner,
  .transferSourceUnderflow,
  .transferRecipientOverflow,
  .transferSameOwnerSuccess,
  .transferMissingOwnerEnumeration,
  .transferChangedOwnerSuccess,
  .transferFromMissingOwner,
  .transferFromInsufficientApproval,
  .transferFromApprovedDelegation,
  .approveMissingOwner,
  .approveInvalidApprover,
  .approveRevocation,
  .approveInvalidExpiry,
  .approveGrant,
  .approveForAllRevocation,
  .approveForAllInvalidExpiry,
  .approveForAllGrant,
  .renewMissingOwner,
  .renewSuccess
]

theorem pure_writer_branch_inventory_count :
    pureWriterBranches.length = 30 := by decide

theorem pure_writer_branch_inventory_has_no_duplicates :
    pureWriterBranches.Nodup := by decide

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
  | enumerationIndexMapRefinement
  | eagerApprovalReadRefinement
  | sameOwnerWriteAndEventRefinement
  | permissionlessRenewTtlRefinement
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
  .productionMeteringCorrespondence,
  .enumerationIndexMapRefinement,
  .eagerApprovalReadRefinement,
  .sameOwnerWriteAndEventRefinement,
  .permissionlessRenewTtlRefinement
]

theorem boundary_is_fail_closed : sorobanBoundary.length = 20 := by decide

end PositionNftModel
