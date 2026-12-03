import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.AccountLoad

/-- An optional account load reads metadata and the current NFT owner
before projecting either position map. -/
theorem optional_account_in_order (env : aeneas_soroban_shim.Env) (id : U64) :
    storage.try_get_account env id = (do
      let metadata ← storage.try_get_account_meta env id
      match metadata with
      | none => ok none
      | some metadata =>
        let owner ← storage.try_account_owner env id
        match owner with
        | none => ok none
        | some owner =>
          let supply ← storage.get_supply_positions env id
          let debt ← storage.get_debt_positions env id
          ok (some ⟨owner, metadata.spoke_id, supply, debt⟩)) := by
  unfold storage.try_get_account
  congr 1
  funext metadata
  cases metadata with
  | none =>
    simp [core.option.Option.Insts.CoreOpsTry_traitTry.branch,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual]
  | some metadata =>
    simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok]
    congr 1
    funext owner
    cases owner <;>
      simp [core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual,
        storage.account_from_parts]

/-- The SDK client sees the narrowed token ID only after the u64 range
check. Recoverable errors and return-conversion errors produce no owner.
An effect failure, for example budget exhaustion, propagates. -/
theorem nft_owner_query_in_order (env nft id) :
    external.position_nft.nft_try_owner_of_call env nft id =
      if id.val < 2 ^ 32 then
        (do
          let reply ← external.position_nft.PositionNftClient.try_owner_of
            ⟨env, nft⟩ (UScalar.cast .U32 id)
          match reply with
          | .Ok result =>
            match result with
            | .Ok owner => ok (some owner)
            | .Err _ => ok none
          | .Err _ => ok none)
      else ok none := by
  by_cases inRange : id.val < 2 ^ 32
  · rw [ite_eq_left inRange]
    have fits : id.val ≤ UScalar.max .U32 := by
      rw [UScalar.max_UScalarTy_U32_eq, U32.max_eq]
      omega
    simp only [external.position_nft.nft_try_owner_of_call,
      U32.Insts.CoreConvertTryFromU64TryFromIntError.try_from, core.num.tryFromUScalar,
      fits, ite_true, core.result.Result.ok, bind_ok,
      core.option.Option.Insts.CoreOpsTry_traitTry.branch,
      external.position_nft.PositionNftClient.new]
    congr 1
  · rw [ite_eq_right inRange]
    have tooLarge : ¬ id.val ≤ U32.max := by rw [U32.max_eq]; omega
    simp [external.position_nft.nft_try_owner_of_call,
      U32.Insts.CoreConvertTryFromU64TryFromIntError.try_from, core.num.tryFromUScalar,
      tooLarge, core.result.Result.ok,
      core.option.Option.Insts.CoreOpsTry_traitTry.branch,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual]

theorem configured_owner_lookup_in_order (env id) :
    storage.try_account_owner env id = (do
      let configured ← storage.protocol.try_get_position_nft env
      match configured with
      | none => ok none
      | some nft => external.position_nft.nft_try_owner_of_call env nft id) := by
  unfold storage.try_account_owner
  congr 1
  funext configured
  cases configured <;>
    simp [core.option.Option.Insts.CoreOpsTry_traitTry.branch,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual]

variable {env : aeneas_soroban_shim.Env} {id : U64}

theorem mandatory_account_absent
    (missing : storage.try_get_account_meta env id = ok none ∨
      ∃ metadata, storage.try_get_account_meta env id = ok (some metadata) ∧
        storage.try_account_owner env id = ok none) :
    storage.get_account env id = fail .panic := by
  rcases missing with missing | ⟨metadata, read, missing⟩
  · simp [storage.get_account, optional_account_in_order, missing,
      core.option.Option.unwrap_or_else,
      storage.get_account.closure.Insts.CoreOpsFunctionFnOnceTupleAccount.call_once]
  · simp [storage.get_account, optional_account_in_order, read, missing,
      core.option.Option.unwrap_or_else,
      storage.get_account.closure.Insts.CoreOpsFunctionFnOnceTupleAccount.call_once]

/-- At the effect boundary the successful full account is assembled from
exactly the observed NFT owner, metadata spoke and both raw portfolios. -/
theorem mandatory_account_from_observations
    (metadataRead : storage.try_get_account_meta env id = ok (some metadata))
    (ownerRead : storage.try_account_owner env id = ok (some owner))
    (supplyRead : storage.get_supply_positions env id = ok supply)
    (debtRead : storage.get_debt_positions env id = ok debt) :
    storage.get_account env id = ok ⟨owner, metadata.spoke_id, supply, debt⟩ := by
  simp [storage.get_account, optional_account_in_order, metadataRead, ownerRead,
    supplyRead, debtRead, core.option.Option.unwrap_or_else]

theorem borrow_only_metadata_absent (missing : storage.try_get_account_meta env id = ok none) :
    storage.get_account_borrow_only env id = fail .panic := by
  simp [storage.get_account_borrow_only, storage.get_account_meta, missing,
    core.option.Option.unwrap_or_else,
    storage.get_account_meta.closure.Insts.CoreOpsFunctionFnOnceTupleAccountMeta.call_once]

theorem borrow_only_owner_absent
    (read : storage.try_get_account_meta env id = ok (some metadata))
    (missing : storage.try_account_owner env id = ok none) :
    storage.get_account_borrow_only env id = fail .panic := by
  simp [storage.get_account_borrow_only, storage.get_account_meta, storage.account_owner,
    read, missing, core.option.Option.unwrap_or_else,
    storage.account_owner.closure.Insts.CoreOpsFunctionFnOnceTupleAddress.call_once]

end ControllerAeneas.Proofs.AccountLoad
