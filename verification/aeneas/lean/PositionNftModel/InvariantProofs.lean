/- Structural facts needed to lift exact transitions to collection invariants. -/
module
public import PositionNftModel.Transitions
@[expose] public section

namespace PositionNftModel

theorem swapRemove?_success_mem {needle : TokenId} {xs ys : List TokenId}
    (h : swapRemove? needle xs = some ys) : needle ∈ xs := by
  induction xs generalizing ys with
  | nil => simp [swapRemove?] at h
  | cons x xs ih =>
      by_cases hx : x = needle
      · simp [hx]
      · rw [swapRemove?, ite_eq_right hx] at h
        cases hrec : swapRemove? needle xs with
        | none => simp [hrec] at h
        | some zs =>
            have hm : needle ∈ xs := ih hrec
            simp [hm]

theorem swapRemove?_exists_of_mem {needle : TokenId} {xs : List TokenId}
    (hmem : needle ∈ xs) : ∃ ys, swapRemove? needle xs = some ys := by
  induction xs with
  | nil => simp at hmem
  | cons x xs ih =>
      by_cases hx : x = needle
      · subst x
        cases hrev : xs.reverse with
        | nil => exact ⟨[], by simp [swapRemove?, hrev]⟩
        | cons last reversedInit =>
            exact ⟨last :: reversedInit.reverse, by simp [swapRemove?, hrev]⟩
      · have htail : needle ∈ xs :=
          (List.mem_cons.mp hmem).resolve_left (Ne.symm hx)
        obtain ⟨ys, hys⟩ := ih htail
        exact ⟨x :: ys, by simp [swapRemove?, hx, hys]⟩

theorem swapRemove?_perm_erase {needle : TokenId} {xs ys : List TokenId}
    (h : swapRemove? needle xs = some ys) : List.Perm ys (xs.erase needle) := by
  induction xs generalizing ys with
  | nil => simp [swapRemove?] at h
  | cons x xs ih =>
      by_cases hx : x = needle
      · subst x
        rw [swapRemove?, ite_eq_left rfl] at h
        cases hrev : xs.reverse with
        | nil =>
            simp only [hrev, Option.some.injEq] at h
            subst ys
            have hnil : xs = [] := by simpa using hrev
            simp [hnil]
        | cons last reversedInit =>
            simp only [hrev, Option.some.injEq] at h
            subst ys
            have hxs : xs = reversedInit.reverse ++ [last] := by
              calc
                xs = xs.reverse.reverse := by simp
                _ = (last :: reversedInit).reverse := by rw [hrev]
                _ = reversedInit.reverse ++ [last] := by simp
            simp only [List.erase_cons_head]
            rw [hxs]
            exact (List.perm_append_singleton last reversedInit.reverse).symm
      · rw [swapRemove?, ite_eq_right hx] at h
        cases hrec : swapRemove? needle xs with
        | none => simp [hrec] at h
        | some zs =>
            simp only [hrec, Option.some.injEq] at h
            subst ys
            simpa [hx] using (ih hrec).cons x

theorem swapRemove?_length {needle : TokenId} {xs ys : List TokenId}
    (h : swapRemove? needle xs = some ys) :
    ys.length + 1 = xs.length := by
  calc
    ys.length + 1 = (xs.erase needle).length + 1 := by
      rw [(swapRemove?_perm_erase h).length_eq]
    _ = xs.length := List.length_erase_add_one (swapRemove?_success_mem h)

theorem swapRemove?_mem {needle token : TokenId} {xs ys : List TokenId}
    (hnodup : xs.Nodup) (h : swapRemove? needle xs = some ys) :
    token ∈ ys ↔ token ∈ xs ∧ token ≠ needle := by
  calc
    token ∈ ys ↔ token ∈ xs.erase needle := (swapRemove?_perm_erase h).mem_iff
    _ ↔ token ≠ needle ∧ token ∈ xs := hnodup.mem_erase_iff
    _ ↔ token ∈ xs ∧ token ≠ needle := and_comm

theorem swapRemove?_nodup {needle : TokenId} {xs ys : List TokenId}
    (hnodup : xs.Nodup) (h : swapRemove? needle xs = some ys) :
    ys.Nodup :=
  (swapRemove?_perm_erase h).nodup_iff.mpr (hnodup.erase needle)

theorem Invariant.owner_none_of_not_issued {st : State} (hinv : Invariant st)
    {token : TokenId} (hnotIssued : token ∉ st.issuedIds) :
    st.ownerOf token = none := by
  cases howner : st.ownerOf token with
  | none => rfl
  | some owner =>
      exact (hnotIssued (hinv.liveTokenIssued token (by simp [howner]))).elim

theorem Invariant.next_owner_none {st : State} (hinv : Invariant st) :
    st.ownerOf st.nextTokenId = none :=
  hinv.owner_none_of_not_issued hinv.nextUnissued

theorem Invariant.live_owner_balance_nonzero {st : State} (hinv : Invariant st)
    {token : TokenId} {owner : Address} (howner : st.ownerOf token = some owner) :
    st.balanceOf owner ≠ 0 := by
  have hmem : token ∈ st.ownerTokens owner :=
    (hinv.ownerEnumeration token owner).mp howner
  rw [hinv.balanceExact owner]
  exact Nat.ne_of_gt (List.length_pos_of_mem hmem)

theorem Invariant.live_owner_enumeration_removes {st : State}
    (hinv : Invariant st) {token : TokenId} {owner : Address}
    (howner : st.ownerOf token = some owner) :
    ∃ ownerEnumeration,
      swapRemove? token (st.ownerTokens owner) = some ownerEnumeration := by
  exact swapRemove?_exists_of_mem ((hinv.ownerEnumeration token owner).mp howner)

theorem Invariant.live_supply_nonzero {st : State} (hinv : Invariant st)
    {token : TokenId} (hlive : (st.ownerOf token).isSome) :
    st.totalSupply ≠ 0 := by
  have hmem : token ∈ st.globalTokens := (hinv.globalEnumeration token).mpr hlive
  rw [hinv.supplyExact]
  exact Nat.ne_of_gt (List.length_pos_of_mem hmem)

theorem Invariant.live_global_enumeration_removes {st : State}
    (hinv : Invariant st) {token : TokenId} (hlive : (st.ownerOf token).isSome) :
    ∃ globalEnumeration, swapRemove? token st.globalTokens = some globalEnumeration := by
  exact swapRemove?_exists_of_mem ((hinv.globalEnumeration token).mpr hlive)

theorem mintState_invariant {st : State} (recipient : Address)
    (hinv : Invariant st)
    (hcounter : st.nextTokenId < u32Max)
    (hbalance : st.balanceOf recipient < u32Max)
    (hsupply : st.totalSupply < u32Max) :
    Invariant (mintState st recipient) := by
  have hownerNone := hinv.next_owner_none
  have hnextNotGlobal : st.nextTokenId ∉ st.globalTokens := by
    intro hmem
    have := (hinv.globalEnumeration st.nextTokenId).mp hmem
    simp [hownerNone] at this
  have hnextNotOwner : ∀ owner, st.nextTokenId ∉ st.ownerTokens owner := by
    intro owner hmem
    have := (hinv.ownerEnumeration st.nextTokenId owner).mpr hmem
    simp [hownerNone] at this
  constructor
  · simp [mintState, FitsU32]
    omega
  · simp [mintState, FitsU32]
    omega
  · intro owner
    by_cases howner : owner = recipient
    · subst owner
      simp [mintState, FitsU32]
      omega
    · simpa [mintState, howner] using hinv.balanceFits owner
  · simp only [mintState]
    exact hinv.globalNoDup.append (by simp)
      (List.disjoint_singleton.mpr hnextNotGlobal)
  · intro owner
    by_cases howner : owner = recipient
    · subst owner
      simp only [mintState, Function.update_self]
      exact (hinv.ownerNoDup recipient).append (by simp)
        (List.disjoint_singleton.mpr (hnextNotOwner recipient))
    · simpa [mintState, howner] using hinv.ownerNoDup owner
  · intro token owner
    by_cases htoken : token = st.nextTokenId
    · subst token
      by_cases howner : owner = recipient
      · subst owner
        simp [mintState, hnextNotOwner]
      · simp [mintState, howner, Ne.symm howner, hnextNotOwner]
    · by_cases howner : owner = recipient
      · subst owner
        simp [mintState, htoken, hinv.ownerEnumeration token recipient]
      · simp [mintState, htoken, howner, hinv.ownerEnumeration token owner]
  · intro token
    by_cases htoken : token = st.nextTokenId
    · subst token
      simp [mintState]
    · simp [mintState, htoken, hinv.globalEnumeration token]
  · intro owner
    by_cases howner : owner = recipient
    · subst owner
      simp [mintState, hinv.balanceExact recipient]
    · simpa [mintState, howner] using hinv.balanceExact owner
  · simp [mintState, hinv.supplyExact]
  · simp only [mintState]
    exact hinv.issuedNoDup.append (by simp)
      (List.disjoint_singleton.mpr hinv.nextUnissued)
  · intro token hmem
    simp only [mintState, List.mem_append, List.mem_singleton] at hmem
    rcases hmem with hmem | rfl
    · exact Nat.lt_succ_of_lt (hinv.issuedBeforeCounter token hmem)
    · exact Nat.lt_succ_self st.nextTokenId
  · simp only [mintState, List.mem_append, List.mem_singleton]
    intro hmem
    rcases hmem with hmem | heq
    · have hlt := hinv.issuedBeforeCounter (st.nextTokenId + 1) hmem
      exact (Nat.lt_asymm hlt (Nat.lt_succ_self st.nextTokenId)).elim
    · exact (Nat.ne_of_lt (Nat.lt_succ_self st.nextTokenId)) heq.symm
  · intro token howner
    by_cases htoken : token = st.nextTokenId
    · subst token
      simp [mintState]
    · have hold : (st.ownerOf token).isSome := by
        simpa [mintState, htoken] using howner
      have hissued := hinv.liveTokenIssued token hold
      simp [mintState, hissued]
  · intro token approval happroval
    have hold := hinv.approvalHasToken token approval (by
      simpa [mintState] using happroval)
    by_cases htoken : token = st.nextTokenId
    · subst token
      simp [mintState]
    · simpa [mintState, htoken] using hold

theorem mint_preserves_invariant {st st' : State} {recipient : Address}
    {event : EventIntent} (hinv : Invariant st)
    (h : mint st recipient = .ok { state := st', event }) :
    Invariant st' := by
  unfold mint at h
  split at h <;> simp_all
  split at h <;> simp_all
  split at h <;> simp_all
  rcases h with ⟨hstate, _⟩
  subst st'
  apply mintState_invariant recipient hinv <;> omega

theorem burnState_invariant {st : State} {owner : Address} {token : TokenId}
    {ownerEnumeration globalEnumeration : List TokenId}
    (hinv : Invariant st)
    (howner : st.ownerOf token = some owner)
    (hownerEnum : swapRemove? token (st.ownerTokens owner) = some ownerEnumeration)
    (hglobalEnum : swapRemove? token st.globalTokens = some globalEnumeration) :
    Invariant (burnState st owner token ownerEnumeration globalEnumeration) := by
  have hownerMem : token ∈ st.ownerTokens owner :=
    (hinv.ownerEnumeration token owner).mp howner
  have hglobalMem : token ∈ st.globalTokens :=
    (hinv.globalEnumeration token).mpr (by simp [howner])
  have hownerMemIff (otherToken : TokenId) :=
    swapRemove?_mem (token := otherToken) (hinv.ownerNoDup owner) hownerEnum
  have hglobalMemIff (otherToken : TokenId) :=
    swapRemove?_mem (token := otherToken) hinv.globalNoDup hglobalEnum
  have hownerLength := swapRemove?_length hownerEnum
  have hglobalLength := swapRemove?_length hglobalEnum
  constructor
  · simpa [burnState] using hinv.nextFits
  · have hfit := hinv.supplyFits
    simp only [burnState, FitsU32] at hfit ⊢
    omega
  · intro account
    by_cases haccount : account = owner
    · subst account
      have hfit := hinv.balanceFits owner
      simp only [burnState, Function.update_self, FitsU32] at hfit ⊢
      omega
    · simpa [burnState, haccount] using hinv.balanceFits account
  · exact swapRemove?_nodup hinv.globalNoDup hglobalEnum
  · intro account
    by_cases haccount : account = owner
    · subst account
      simpa [burnState] using
        swapRemove?_nodup (hinv.ownerNoDup owner) hownerEnum
    · simpa [burnState, haccount] using hinv.ownerNoDup account
  · intro otherToken account
    by_cases htoken : otherToken = token
    · subst otherToken
      by_cases haccount : account = owner
      · subst account
        simp [burnState, hownerMemIff]
      · have hnotMem : token ∉ st.ownerTokens account := by
          intro hmem
          have heq := (hinv.ownerEnumeration token account).mpr hmem
          rw [howner] at heq
          exact haccount (Option.some.inj heq).symm
        simp [burnState, haccount, hnotMem]
    · by_cases haccount : account = owner
      · subst account
        simp [burnState, htoken, hownerMemIff otherToken,
          hinv.ownerEnumeration otherToken owner]
      · simpa [burnState, htoken, haccount] using
          hinv.ownerEnumeration otherToken account
  · intro otherToken
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [burnState, hglobalMemIff]
    · simp [burnState, htoken, hglobalMemIff otherToken,
        hinv.globalEnumeration otherToken]
  · intro account
    by_cases haccount : account = owner
    · subst account
      have hbalanceExact := hinv.balanceExact owner
      simp only [burnState, Function.update_self]
      omega
    · simpa [burnState, haccount] using hinv.balanceExact account
  · have hsupplyExact := hinv.supplyExact
    simp only [burnState]
    omega
  · simpa [burnState] using hinv.issuedNoDup
  · intro otherToken hissued
    exact hinv.issuedBeforeCounter otherToken (by simpa [burnState] using hissued)
  · simpa [burnState] using hinv.nextUnissued
  · intro otherToken hownerSome
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [burnState] at hownerSome
    · apply hinv.liveTokenIssued otherToken
      simpa [burnState, htoken] using hownerSome
  · intro otherToken approval happroval
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [burnState] at happroval
    · have hold := hinv.approvalHasToken otherToken approval (by
        simpa [burnState, htoken] using happroval)
      simpa [burnState, htoken] using hold

theorem burn_preserves_invariant {st st' : State} {token : TokenId}
    {event : EventIntent} (hinv : Invariant st)
    (h : burn st token = .ok { state := st', event }) :
    Invariant st' := by
  cases howner : st.ownerOf token with
  | none => simp [burn, howner] at h
  | some owner =>
      by_cases hbalance : st.balanceOf owner = 0
      · simp [burn, howner, hbalance] at h
      · cases hownerEnum : swapRemove? token (st.ownerTokens owner) with
        | none => simp [burn, howner, hbalance, hownerEnum] at h
        | some ownerEnumeration =>
            by_cases hsupply : st.totalSupply = 0
            · simp [burn, howner, hbalance, hownerEnum, hsupply] at h
            · cases hglobalEnum : swapRemove? token st.globalTokens with
              | none =>
                  simp [burn, howner, hbalance, hownerEnum, hsupply,
                    hglobalEnum] at h
              | some globalEnumeration =>
                  simp [burn, howner, hbalance, hownerEnum, hsupply,
                    hglobalEnum] at h
                  rcases h with ⟨hstate, _⟩
                  subst st'
                  exact burnState_invariant hinv howner hownerEnum hglobalEnum

def clearTokenApprovalState (st : State) (token : TokenId) : State :=
  { st with tokenApproval := Function.update st.tokenApproval token none }

theorem clearTokenApprovalState_invariant {st : State} (token : TokenId)
    (hinv : Invariant st) :
    Invariant (clearTokenApprovalState st token) := by
  constructor
  · simpa [clearTokenApprovalState] using hinv.nextFits
  · simpa [clearTokenApprovalState] using hinv.supplyFits
  · simpa [clearTokenApprovalState] using hinv.balanceFits
  · simpa [clearTokenApprovalState] using hinv.globalNoDup
  · simpa [clearTokenApprovalState] using hinv.ownerNoDup
  · simpa [clearTokenApprovalState] using hinv.ownerEnumeration
  · simpa [clearTokenApprovalState] using hinv.globalEnumeration
  · simpa [clearTokenApprovalState] using hinv.balanceExact
  · simpa [clearTokenApprovalState] using hinv.supplyExact
  · simpa [clearTokenApprovalState] using hinv.issuedNoDup
  · simpa [clearTokenApprovalState] using hinv.issuedBeforeCounter
  · simpa [clearTokenApprovalState] using hinv.nextUnissued
  · simpa [clearTokenApprovalState] using hinv.liveTokenIssued
  · intro otherToken approval happroval
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [clearTokenApprovalState] at happroval
    · apply hinv.approvalHasToken otherToken approval
      simpa [clearTokenApprovalState, htoken] using happroval

theorem transferBalances_same {st : State} {owner : Address}
    (hbalance : st.balanceOf owner ≠ 0) :
    transferBalances st owner owner = st.balanceOf := by
  funext account
  by_cases haccount : account = owner
  · subst account
    simp [transferBalances, Nat.sub_add_cancel (Nat.one_le_iff_ne_zero.mpr hbalance)]
  · simp [transferBalances, haccount]

theorem transferState_same_invariant {st : State} {owner : Address} {token : TokenId}
    (fromEnumeration : List TokenId) (hinv : Invariant st)
    (hbalance : st.balanceOf owner ≠ 0) :
    Invariant (transferState st owner owner token fromEnumeration) := by
  have hbalances := transferBalances_same (st := st) hbalance
  have hstate : transferState st owner owner token fromEnumeration =
      clearTokenApprovalState st token := by
    simp [transferState, clearTokenApprovalState, hbalances]
  rw [hstate]
  exact clearTokenApprovalState_invariant token hinv

def transferDiffState (st : State) (source recipient : Address) (token : TokenId)
    (fromEnumeration : List TokenId) : State :=
  let balances := transferBalances st source recipient
  let afterRemove := Function.update st.ownerTokens source fromEnumeration
  { st with
    ownerOf := Function.update st.ownerOf token (some recipient)
    balanceOf := balances
    tokenApproval := Function.update st.tokenApproval token none
    ownerTokens := Function.update afterRemove recipient (afterRemove recipient ++ [token]) }

theorem transferState_diff_eq {st : State} {source recipient : Address}
    {token : TokenId} {fromEnumeration : List TokenId}
    (hdiff : source ≠ recipient) :
    transferState st source recipient token fromEnumeration =
      transferDiffState st source recipient token fromEnumeration := by
  simp [transferState, transferDiffState, hdiff]

theorem transferState_diff_invariant {st : State} {source recipient : Address}
    {token : TokenId} {fromEnumeration : List TokenId}
    (hinv : Invariant st)
    (howner : st.ownerOf token = some source)
    (hdiff : source ≠ recipient)
    (hfromEnum : swapRemove? token (st.ownerTokens source) = some fromEnumeration)
    (hrecipientBalance : st.balanceOf recipient < u32Max) :
    Invariant (transferState st source recipient token fromEnumeration) := by
  rw [transferState_diff_eq hdiff]
  have hsourceMem : token ∈ st.ownerTokens source :=
    (hinv.ownerEnumeration token source).mp howner
  have hrecipientNotMem : token ∉ st.ownerTokens recipient := by
    intro hmem
    have hrecipientOwner := (hinv.ownerEnumeration token recipient).mpr hmem
    rw [howner] at hrecipientOwner
    exact hdiff (Option.some.inj hrecipientOwner)
  have hfromMemIff (otherToken : TokenId) :=
    swapRemove?_mem (token := otherToken) (hinv.ownerNoDup source) hfromEnum
  have hfromLength := swapRemove?_length hfromEnum
  have hafterRecipient :
      (Function.update st.ownerTokens source fromEnumeration) recipient =
        st.ownerTokens recipient := by
    simp [Ne.symm hdiff]
  constructor
  · simpa [transferDiffState] using hinv.nextFits
  · simpa [transferDiffState] using hinv.supplyFits
  · intro account
    by_cases hsource : account = source
    · subst account
      have hfit := hinv.balanceFits source
      simp [transferDiffState, transferBalances, hdiff, Ne.symm hdiff, FitsU32] at hfit ⊢
      omega
    · by_cases hrecipient : account = recipient
      · subst account
        simp [transferDiffState, transferBalances, Ne.symm hdiff, FitsU32]
        omega
      · simpa [transferDiffState, transferBalances, hsource, hrecipient] using
          hinv.balanceFits account
  · simpa [transferDiffState] using hinv.globalNoDup
  · intro account
    by_cases hsource : account = source
    · subst account
      simpa [transferDiffState, hdiff] using
        swapRemove?_nodup (hinv.ownerNoDup source) hfromEnum
    · by_cases hrecipient : account = recipient
      · subst account
        simp [transferDiffState, hafterRecipient]
        exact (hinv.ownerNoDup recipient).append (by simp)
          (List.disjoint_singleton.mpr hrecipientNotMem)
      · simpa [transferDiffState, hdiff, hsource, hrecipient] using
          hinv.ownerNoDup account
  · intro otherToken account
    by_cases htoken : otherToken = token
    · subst otherToken
      by_cases haccountRecipient : account = recipient
      · subst account
        simp [transferDiffState]
      · by_cases haccountSource : account = source
        · subst account
          simp [transferDiffState, hdiff, Ne.symm hdiff, hfromMemIff token]
        · have hnotMem : token ∉ st.ownerTokens account := by
            intro hmem
            have haccountOwner := (hinv.ownerEnumeration token account).mpr hmem
            rw [howner] at haccountOwner
            exact haccountSource (Option.some.inj haccountOwner).symm
          simp [transferDiffState, haccountRecipient, haccountSource, hnotMem,
            Ne.symm haccountRecipient]
    · by_cases haccountSource : account = source
      · subst account
        simp [transferDiffState, hdiff, htoken, hfromMemIff otherToken,
          hinv.ownerEnumeration otherToken source]
      · by_cases haccountRecipient : account = recipient
        · subst account
          simp [transferDiffState, Ne.symm hdiff, htoken,
            hinv.ownerEnumeration otherToken recipient]
        · simpa [transferDiffState, hdiff, htoken, haccountSource, haccountRecipient,
            Ne.symm haccountSource, Ne.symm haccountRecipient] using
            hinv.ownerEnumeration otherToken account
  · intro otherToken
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [transferDiffState,
        (hinv.globalEnumeration token).mpr (by simp [howner])]
    · simpa [transferDiffState, hdiff, htoken] using hinv.globalEnumeration otherToken
  · intro account
    by_cases hsource : account = source
    · subst account
      have hbalanceExact := hinv.balanceExact source
      simp [transferDiffState, transferBalances, hdiff, Ne.symm hdiff]
      omega
    · by_cases hrecipient : account = recipient
      · subst account
        simp [transferDiffState, transferBalances, Ne.symm hdiff,
          hinv.balanceExact recipient]
      · simpa [transferDiffState, transferBalances, hsource, hrecipient] using
          hinv.balanceExact account
  · simpa [transferDiffState] using hinv.supplyExact
  · simpa [transferDiffState] using hinv.issuedNoDup
  · intro otherToken hissued
    exact hinv.issuedBeforeCounter otherToken (by
      simpa [transferDiffState] using hissued)
  · simpa [transferDiffState] using hinv.nextUnissued
  · intro otherToken hownerSome
    by_cases htoken : otherToken = token
    · subst otherToken
      exact hinv.liveTokenIssued token (by simp [howner])
    · apply hinv.liveTokenIssued otherToken
      simpa [transferDiffState, htoken] using hownerSome
  · intro otherToken approval happroval
    by_cases htoken : otherToken = token
    · subst otherToken
      simp [transferDiffState] at happroval
    · have hold := hinv.approvalHasToken otherToken approval (by
        simpa [transferDiffState, htoken] using happroval)
      simpa [transferDiffState, htoken] using hold

theorem transferChecked_preserves_invariant {st st' : State}
    {source recipient : Address} {token : TokenId} {event : EventIntent}
    (hinv : Invariant st)
    (h : transferChecked st source recipient token = .ok { state := st', event }) :
    Invariant st' := by
  cases howner : st.ownerOf token with
  | none => simp [transferChecked, howner] at h
  | some actualOwner =>
      by_cases hwrong : actualOwner ≠ source
      · simp [transferChecked, howner, hwrong] at h
      · have hactual : actualOwner = source := not_ne_iff.mp hwrong
        by_cases hbalance : st.balanceOf source = 0
        · simp [transferChecked, howner, hwrong, hbalance] at h
        · let afterDebit := Function.update st.balanceOf source (st.balanceOf source - 1)
          by_cases hoverflow : u32Max ≤ afterDebit recipient
          · simp [transferChecked, howner, hwrong, hbalance, afterDebit,
              hoverflow] at h
          · by_cases hsame : source = recipient
            · subst recipient
              have hoverflow' : ¬ u32Max ≤ st.balanceOf source - 1 := by
                simpa [afterDebit] using hoverflow
              simp [transferChecked, howner, hactual, hbalance, hoverflow'] at h
              rcases h with ⟨hstate, _⟩
              subst st'
              exact transferState_same_invariant (st.ownerTokens source) hinv hbalance
            · cases henum : swapRemove? token (st.ownerTokens source) with
              | none =>
                  simp [transferChecked, howner, hactual, hbalance, afterDebit,
                    hoverflow, hsame, henum] at h
              | some fromEnumeration =>
                  simp [transferChecked, howner, hactual, hbalance, afterDebit,
                    hoverflow, hsame, henum] at h
                  rcases h with ⟨hstate, _⟩
                  subst st'
                  have hrecipientBalance : st.balanceOf recipient < u32Max := by
                    have hlt : afterDebit recipient < u32Max := Nat.lt_of_not_ge hoverflow
                    simpa [afterDebit, Ne.symm hsame] using hlt
                  exact transferState_diff_invariant hinv (by simpa [hactual] using howner)
                    hsame henum hrecipientBalance

theorem transfer_preserves_invariant {st st' : State}
    {source recipient : Address} {token : TokenId} {event : EventIntent}
    (hinv : Invariant st)
    (h : transfer st source recipient token = .ok { state := st', event }) :
    Invariant st' := by
  exact transferChecked_preserves_invariant hinv (by simpa [transfer] using h)

theorem transferFrom_preserves_invariant {st st' : State} {env : LedgerEnv}
    {spender source recipient : Address} {token : TokenId} {event : EventIntent}
    (hinv : Invariant st)
    (h : transferFrom st env spender source recipient token =
      .ok { state := st', event }) :
    Invariant st' := by
  cases howner : st.ownerOf token with
  | none => simp [transferFrom, howner] at h
  | some owner =>
      by_cases happroved : spenderApproved st env spender source token = true
      · apply transferChecked_preserves_invariant hinv
        simpa [transferFrom, howner, happroved] using h
      · simp [transferFrom, howner, happroved] at h

theorem approvalState_invariant {st : State} {token : TokenId}
    {value : Option Approval} (hinv : Invariant st)
    (hexists : (st.ownerOf token).isSome) :
    Invariant (approvalState st token value) := by
  constructor
  · simpa [approvalState] using hinv.nextFits
  · simpa [approvalState] using hinv.supplyFits
  · simpa [approvalState] using hinv.balanceFits
  · simpa [approvalState] using hinv.globalNoDup
  · simpa [approvalState] using hinv.ownerNoDup
  · simpa [approvalState] using hinv.ownerEnumeration
  · simpa [approvalState] using hinv.globalEnumeration
  · simpa [approvalState] using hinv.balanceExact
  · simpa [approvalState] using hinv.supplyExact
  · simpa [approvalState] using hinv.issuedNoDup
  · simpa [approvalState] using hinv.issuedBeforeCounter
  · simpa [approvalState] using hinv.nextUnissued
  · simpa [approvalState] using hinv.liveTokenIssued
  · intro otherToken approval happroval
    by_cases htoken : otherToken = token
    · subst otherToken
      exact hexists
    · apply hinv.approvalHasToken otherToken approval
      simpa [approvalState, htoken] using happroval

theorem approve_preserves_invariant {st st' : State} {env : LedgerEnv}
    {approver approved : Address} {token : TokenId} {liveUntil : Ledger}
    {event : EventIntent} (hinv : Invariant st)
    (h : approve st env approver approved token liveUntil =
      .ok { state := st', event }) :
    Invariant st' := by
  cases howner : st.ownerOf token with
  | none => simp [approve, howner] at h
  | some owner =>
      unfold approve at h
      simp only [howner] at h
      split at h
      · simp at h
      · split at h
        · simp at h
          rcases h with ⟨hstate, _⟩
          subst st'
          exact approvalState_invariant hinv (by simp [howner])
        · split at h
          · simp at h
          · simp at h
            rcases h with ⟨hstate, _⟩
            subst st'
            exact approvalState_invariant hinv (by simp [howner])

theorem operatorApprovalState_invariant {st : State} {owner operator : Address}
    {value : Option Ledger} (hinv : Invariant st) :
    Invariant (operatorApprovalState st owner operator value) := by
  constructor
  · simpa [operatorApprovalState] using hinv.nextFits
  · simpa [operatorApprovalState] using hinv.supplyFits
  · simpa [operatorApprovalState] using hinv.balanceFits
  · simpa [operatorApprovalState] using hinv.globalNoDup
  · simpa [operatorApprovalState] using hinv.ownerNoDup
  · simpa [operatorApprovalState] using hinv.ownerEnumeration
  · simpa [operatorApprovalState] using hinv.globalEnumeration
  · simpa [operatorApprovalState] using hinv.balanceExact
  · simpa [operatorApprovalState] using hinv.supplyExact
  · simpa [operatorApprovalState] using hinv.issuedNoDup
  · simpa [operatorApprovalState] using hinv.issuedBeforeCounter
  · simpa [operatorApprovalState] using hinv.nextUnissued
  · simpa [operatorApprovalState] using hinv.liveTokenIssued
  · simpa [operatorApprovalState] using hinv.approvalHasToken

theorem approveForAll_preserves_invariant {st st' : State} {env : LedgerEnv}
    {owner operator : Address} {liveUntil : Ledger} {event : EventIntent}
    (hinv : Invariant st)
    (h : approveForAll st env owner operator liveUntil =
      .ok { state := st', event }) :
    Invariant st' := by
  by_cases hrevoke : liveUntil = 0
  · simp [approveForAll, hrevoke] at h
    rcases h with ⟨hstate, _⟩
    subst st'
    exact operatorApprovalState_invariant hinv
  · by_cases hinvalidExpiry :
        env.maxLiveUntil < liveUntil || liveUntil < env.current
    · simp [approveForAll, hrevoke, hinvalidExpiry] at h
    · simp [approveForAll, hrevoke, hinvalidExpiry] at h
      rcases h with ⟨hstate, _⟩
      subst st'
      exact operatorApprovalState_invariant hinv

end PositionNftModel
