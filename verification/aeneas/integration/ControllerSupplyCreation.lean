import ControllerSupplyMarkets
import PositionNftModel.InvariantProofs

namespace LendingVerification.ControllerSupplyCreation

open Aeneas.Std SorobanLean.Host ControllerSupplyHost ControllerSupplyMarkets
open SorobanLean.Wasm (Trap)
open PoolSupplyHost (PoolRowsPreserved LinkedCallPreservesPoolRows exceptSucceeded exceptUnmap)

private def key (label : String) (fields : List RuntimeVal := []) : RuntimeVal :=
  .vector (.symbol label.toUTF8 :: fields)

private def put (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (durability : Storage.Durability) (slot value : RuntimeVal) : Except Trap GuestLedger.Store :=
  (Storage.putContractData ctx.storage store durability slot value).mapError GuestStorage.errorTrap

private def renew (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (slot : RuntimeVal) (threshold extendTo : UInt32) : Except Trap GuestLedger.Store :=
  (Storage.extendContractDataTtl ctx.storage store ctx.time .persistent
    slot threshold extendTo).mapError GuestStorage.errorTrap

private def readU32 (ctx : GuestLedger.Context) (store : GuestLedger.Store)
    (slot : RuntimeVal) : Except Trap (BitVec 32) :=
  match Storage.getContractData ctx.storage store .instance slot with
  | .error .missingValue => .ok 0
  | .error error => .error (GuestStorage.errorTrap error)
  | .ok (.u32 value) => .ok value
  | .ok _ => .error .typeMismatch

def incrementNftCounter (value : BitVec 32) (code : UInt32) : Except Trap (BitVec 32) :=
  if value.toNat + 1 < 2 ^ 32 then .ok (value + 1) else .error (.hostError 0 code)

theorem increment_nft_counter_exhaustion {value code} (full : value.toNat = 2 ^ 32 - 1) :
    incrementNftCounter value code = .error (.hostError 0 code) := by
  simp [incrementNftCounter, full]

/-- Instance renewal and code renewal share the Host executable-reference model. -/
private def renewNftInstance (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Except Trap GuestLedger.State := do
  let refs := GuestExecutableStorage.effectiveReferences state.store state.contractTtl
  let ttl ← (ContractTtl.extendBoth ctx.ttlContext refs ctx.time ctx.contractId
    518400 3110400).mapError GuestContractTtl.errorTrap
  return { state with
    contractTtl := ttl
    store := GuestExecutableStorage.projectStorage ttl state.store }

private def authorizeNftMint (nft : GuestLedger.Context) (state : GuestLedger.State)
    (recipient : StellarAsset.Address) : Except Trap GuestLedger.State := do
  let auth := state.auth.pushFrame ⟨nft.contractId, "mint", [recipient.value]⟩
  let controller ← instanceValue nft (GuestLedger.commitStorageFrame state.store)
    "Controller" 34
  let authorized ← StellarAsset.authorize { state with auth } (← StellarAsset.address controller)
  renewNftInstance nft authorized

private def decodeNftBalance : Option RuntimeVal → Except Trap (BitVec 32)
  | none => .ok 0
  | some (.u32 value) => .ok value
  | _ => .error .typeMismatch

private def writeNftMint (nft : GuestLedger.Context) (live : GuestLedger.State)
    (recipient : StellarAsset.Address) (token : BitVec 32) : Except Trap GuestLedger.State := do
  let before := GuestLedger.commitStorageFrame live.store
  let counter ← incrementNftCounter token 206
  let withCounter ← put nft before .instance (key "TokenIdCounter") (.u32 counter)
  let balanceKey := key "Balance" [recipient.value]
  let ownerKey := key "Owner" [.u32 token]
  let (oldBalance, withReadBalance) ← readPersistent nft withCounter balanceKey 501120 518400
  let balance ← decodeNftBalance oldBalance
  let bumped ← incrementNftCounter balance 205
  let withBalance ← put nft withReadBalance .persistent balanceKey (.u32 bumped)
  let withOwner ← put nft withBalance .persistent ownerKey recipient.value
  let events := GuestEvents.record live.events nft.contractId
    [.symbol "mint".toUTF8, recipient.value]
    (.map [(.symbol "token_id".toUTF8, .u32 token)])
  -- Enumerable reads the incremented balance once more to place the token.
  let renewedBalance ← renew nft withOwner balanceKey 501120 518400
  let ownerIndex := RuntimeVal.map [(.symbol "index".toUTF8, .u32 balance),
    (.symbol "owner".toUTF8, recipient.value)]
  let ownerList ← put nft renewedBalance .persistent (key "OwnerTokens" [ownerIndex]) (.u32 token)
  let ownerIndices ← put nft ownerList .persistent (key "OwnerTokensIndex" [.u32 token]) (.u32 balance)
  let supply ← readU32 nft ownerIndices (key "TotalSupply")
  let supplyNext ← incrementNftCounter supply 206
  let total ← put nft ownerIndices .instance (key "TotalSupply") (.u32 supplyNext)
  let globalList ← put nft total .persistent (key "GlobalTokens" [.u32 supply]) (.u32 token)
  let globalIndices ← put nft globalList .persistent (key "GlobalTokensIndex" [.u32 token]) (.u32 supply)
  let ownerLive ← renew nft globalIndices ownerKey 518400 2073600
  let final ← renew nft ownerLive balanceKey 518400 2073600
  return { live with
    auth := live.auth.popFrame
    store := GuestLedger.startStorageFrame final
    events := events }

/-- Mint authorizes the Controller in the NFT frame, reads the sequential
ID and commits the owner, balance, enumeration, TTL and event effects. -/
def mintPositionNft (nft : GuestLedger.Context) (state : GuestLedger.State)
    (recipient : StellarAsset.Address) : Except Trap (U32 × GuestLedger.State) := do
  let live ← authorizeNftMint nft state recipient
  let token ← readU32 nft (GuestLedger.commitStorageFrame live.store) (key "TokenIdCounter")
  let after ← writeNftMint nft live recipient token
  return (⟨token⟩, after)

private def deleteNftRow (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (durability : Storage.Durability) (slot : RuntimeVal) : Except Trap GuestLedger.Store :=
  (Storage.delContractData nft.storage store durability slot).mapError GuestStorage.errorTrap

private def readNftPersistent {α : Type} (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (slot : RuntimeVal) (threshold : UInt32) (missing : Except Trap α)
    (decode : RuntimeVal → Except Trap α) : Except Trap (α × GuestLedger.Store) := do
  match Storage.getContractData nft.storage store .persistent slot with
  | .error .missingValue => return (← missing, store)
  | .error error => throw (GuestStorage.errorTrap error)
  | .ok value =>
    let decoded ← decode value
    let next ← renew nft store slot threshold 518400
    return (decoded, next)

private def nftU32 : RuntimeVal → Except Trap (BitVec 32)
  | .u32 value => .ok value
  | _ => .error .typeMismatch

private def decrementNftCount (count : BitVec 32) : Except Trap (BitVec 32) :=
  if count = 0 then .error (.hostError 0 205) else .ok (count - 1)

private def readBurnOwner (nft : GuestLedger.Context) (store : GuestLedger.Store) (token : BitVec 32) :=
  readNftPersistent nft store (key "Owner" [.u32 token]) 501120
    (.error (.hostError 0 200)) StellarAsset.address

private def readBurnBalance (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (owner : StellarAsset.Address) :=
  readNftPersistent nft store (key "Balance" [owner.value]) 501120 (.ok 0) nftU32

private def ownerEnumerationKey (owner : StellarAsset.Address) (index : BitVec 32) : RuntimeVal :=
  key "OwnerTokens" [.map [(.symbol "index".toUTF8, .u32 index),
    (.symbol "owner".toUTF8, owner.value)]]

private def globalEnumerationKey (index : BitVec 32) : RuntimeVal :=
  key "GlobalTokens" [.u32 index]

private def enumerationIndexKey (label : String) (token : BitVec 32) : RuntimeVal :=
  key label [.u32 token]

/-- In both enumerations the tail row goes into the removed token's slot.
The owner list skips the rewrite if the removed token is already at the tail. -/
private def removeEnumerationTail (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (itemKey indexKey : BitVec 32 → RuntimeVal) (token removed tail : BitVec 32)
    (skipSwap : Bool) (missing : UInt32) : Except Trap GuestLedger.Store := do
  let swap : Except Trap GuestLedger.Store := if skipSwap then pure store else do
    let (last, renewed) ← readNftPersistent nft store (itemKey tail) 501120
      (.error (.hostError 0 missing)) nftU32
    let moved ← put nft renewed .persistent (itemKey removed) (.u32 last)
    put nft moved .persistent (indexKey last) (.u32 removed)
  let swapped ← swap
  let noTail ← deleteNftRow nft swapped .persistent (itemKey tail)
  deleteNftRow nft noTail .persistent (indexKey token)

private def burnNftEnumerations (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (owner : StellarAsset.Address) (token : BitVec 32) : Except Trap GuestLedger.Store := do
  let ownerIndex := enumerationIndexKey "OwnerTokensIndex"
  let globalIndex := enumerationIndexKey "GlobalTokensIndex"
  let (removed, withOwnerIndex) ← readNftPersistent nft store (ownerIndex token) 501120
    (.error (.hostError 0 208)) nftU32
  let (tail, withBalance) ← readBurnBalance nft withOwnerIndex owner
  let withoutOwnerEntry ← removeEnumerationTail nft withBalance (ownerEnumerationKey owner)
    ownerIndex token removed tail (removed == tail) 208
  let supply ← readU32 nft withoutOwnerEntry (key "TotalSupply")
  let supplyAfter ← decrementNftCount supply
  let withSupply ← put nft withoutOwnerEntry .instance (key "TotalSupply") (.u32 supplyAfter)
  let (removed, withGlobalIndex) ← readNftPersistent nft withSupply (globalIndex token) 501120
    (.error (.hostError 0 209)) nftU32
  removeEnumerationTail nft withGlobalIndex globalEnumerationKey globalIndex token removed supplyAfter
    false 209

private def authorizeNftBurn (nft : GuestLedger.Context) (state : GuestLedger.State)
    (token : BitVec 32) : Except Trap GuestLedger.State := do
  let framed := PoolSupplyHost.pushAuthFrame state ⟨nft.contractId, "burn", [.u32 token]⟩
  -- The constructor sets this key. An absent key hits the Rust expect.
  let controller ← match Storage.getContractData nft.storage
      (GuestLedger.commitStorageFrame state.store) .instance (key "Controller") with
    | .error .missingValue => throw .unreachable
    | .error error => throw (GuestStorage.errorTrap error)
    | .ok value => pure value
  let authorized ← StellarAsset.authorize framed (← StellarAsset.address controller)
  renewNftInstance nft authorized

private def burnNftOwnership (nft : GuestLedger.Context) (store : GuestLedger.Store)
    (token : BitVec 32) : Except Trap (StellarAsset.Address × GuestLedger.Store) := do
  let (owner, withOwner) ← readBurnOwner nft store token
  let (confirmed, withConfirmedOwner) ← readBurnOwner nft withOwner token
  let check : Except Trap Unit := if confirmed.value = owner.value then .ok ()
    else .error (.hostError 0 201)
  check
  let (balance, withBalance) ← readBurnBalance nft withConfirmedOwner owner
  let remaining ← decrementNftCount balance
  let withRemaining ← put nft withBalance .persistent (key "Balance" [owner.value]) (.u32 remaining)
  let withoutApproval ← deleteNftRow nft withRemaining .temporary (key "Approval" [.u32 token])
  let withoutOwner ← deleteNftRow nft withoutApproval .persistent (key "Owner" [.u32 token])
  return (owner, withoutOwner)

/-- Typed Position NFT burn with the pinned SDK library's storage order. -/
def burnPositionNft (nft : GuestLedger.Context) (state : GuestLedger.State)
    (token : BitVec 32) : Except Trap GuestLedger.State := do
  let live ← authorizeNftBurn nft state token
  let (owner, store) ← burnNftOwnership nft (GuestLedger.commitStorageFrame live.store) token
  let events := GuestEvents.record live.events nft.contractId
    [.symbol "burn".toUTF8, owner.value]
    (.map [(.symbol "token_id".toUTF8, .u32 token)])
  let final ← burnNftEnumerations nft store owner token
  return PoolSupplyHost.popSignedFrame { live with
    auth := live.auth.popFrame
    store := GuestLedger.startStorageFrame final
    events := events }

/-- Resolve the configured child to the linked Position NFT implementation. -/
def callPositionNftBurn (nftAt : BitVec 256 → Option GuestLedger.Context)
    (request : GuestCall.Request) (state : GuestLedger.State) :
    Except Trap (RuntimeVal × GuestLedger.State) := do
  let some nft := nftAt request.contractId | throw (.hostError 2 6)
  unless nft.contractId = request.contractId do throw (.hostError 2 6)
  match request.functionName, request.args with
  | "burn", [.u32 token] => return (.void, ← burnPositionNft nft state token)
  | _, _ => throw .typeMismatch

theorem linked_position_nft_burn {nftAt id token state after}
    (ran : callPositionNftBurn nftAt ⟨id, "burn", [.u32 token]⟩ state = .ok (.void, after)) :
    ∃ nft, nftAt id = some nft ∧ nft.contractId = id ∧ burnPositionNft nft state token = .ok after := by
  cases registered : nftAt id with
  | none => simp [callPositionNftBurn, registered] at ran
  | some nft =>
    by_cases target : nft.contractId = id
    · refine ⟨nft, rfl, target, ?_⟩
      cases burned : burnPositionNft nft state token with
      | error error =>
        simp [callPositionNftBurn, registered, target, burned, Bind.bind, Except.bind] at ran
      | ok final =>
        have same : final = after := by
          simpa [callPositionNftBurn, registered, target, burned, Bind.bind, Except.bind,
            Pure.pure, Except.pure] using ran
        exact congrArg Except.ok same
    · simp [callPositionNftBurn, registered, target, Bind.bind, Except.bind] at ran

theorem returned_mint_token_comes_from_counter {nft state recipient token after}
    (minted : mintPositionNft nft state recipient = .ok (token, after)) :
    ∃ live, authorizeNftMint nft state recipient = .ok live ∧
      readU32 nft (GuestLedger.commitStorageFrame live.store) (key "TokenIdCounter") = .ok token.bv ∧
      writeNftMint nft live recipient token.bv = .ok after := by
  cases auth : authorizeNftMint nft state recipient with
  | error error => simp [mintPositionNft, auth, Bind.bind, Except.bind] at minted
  | ok live =>
    cases counter : readU32 nft (GuestLedger.commitStorageFrame live.store) (key "TokenIdCounter") with
    | error error => simp [mintPositionNft, auth, counter, Bind.bind, Except.bind] at minted
    | ok id =>
      cases stored : writeNftMint nft live recipient id with
      | error error => simp [mintPositionNft, auth, counter, stored, Bind.bind, Except.bind] at minted
      | ok final =>
        simp [mintPositionNft, auth, counter, stored, Bind.bind, Except.bind, Pure.pure, Except.pure]
          at minted
        obtain ⟨rfl, rfl⟩ := minted
        exact ⟨live, rfl, counter, stored⟩

def accountMetadata (spoke : U32) : RuntimeVal :=
  .map [(.symbol "mode".toUTF8, .u32 0), (.symbol "spoke_id".toUTF8, .u32 spoke.bv)]

def writeNewSupplyMetadata (controller : GuestLedger.Context) (before : GuestLedger.Store)
    (accountId : U64) (spoke : U32) : Except Trap GuestLedger.Store := do
  let slot := accountKey "AccountMeta" accountId
  let written ← put controller before .persistent slot (accountMetadata spoke)
  renew controller written slot 518400 2073600

theorem new_supply_metadata_exact {controller before accountId spoke after}
    (stored : writeNewSupplyMetadata controller before accountId spoke = .ok after) :
    Storage.valueAt after (controller.storage.slot .persistent (accountKey "AccountMeta" accountId)) =
      some (accountMetadata spoke) := by
  let slot := accountKey "AccountMeta" accountId
  cases wrote : Storage.putContractData controller.storage before .persistent slot
      (accountMetadata spoke) with
  | error err => simp [writeNewSupplyMetadata, put, slot, wrote, Bind.bind, Except.bind,
      Except.mapError] at stored
  | ok middle =>
    cases renewed : Storage.extendContractDataTtl controller.storage middle controller.time
        .persistent slot 518400 2073600 with
    | error err => simp [writeNewSupplyMetadata, put, renew, slot, wrote, renewed, Bind.bind,
        Except.bind, Except.mapError] at stored
    | ok final =>
      have same : final = after := by
        simpa [writeNewSupplyMetadata, put, renew, slot, wrote, renewed, Bind.bind, Except.bind,
          Except.mapError] using stored
      subst after
      exact (Storage.extend_contract_data_ttl_preserves_value controller.storage middle final
        controller.time .persistent slot 518400 2073600 renewed _).trans
        (Storage.put_contract_data_effect controller.storage before middle .persistent slot
          (accountMetadata spoke) wrote).1

def widenedAccountId (token : U32) : U64 := ⟨BitVec.ofNat 64 token.val⟩

theorem widened_account_id_exact (token : U32) : (widenedAccountId token).val = token.val := by
  change (BitVec.ofNat 64 token.bv.toNat).toNat = token.bv.toNat
  have bound := token.bv.isLt
  rw [BitVec.toNat_ofNat, Nat.mod_eq_of_lt (by omega : token.bv.toNat < 2 ^ 64)]

/-- Reuse the NFT transition invariant for the token assigned to the caller.
This theorem is about the pure NFT accounting transition. -/
theorem mint_assigns_fresh_account {before : PositionNftModel.State} {recipient : Nat}
    {step : PositionNftModel.Step} (invariant : PositionNftModel.Invariant before)
    (minted : PositionNftModel.mint before recipient = .ok step) :
    before.ownerOf before.nextTokenId = none ∧
      step.state.ownerOf before.nextTokenId = some recipient ∧
      step.event = .mint recipient before.nextTokenId ∧ PositionNftModel.Invariant step.state := by
  have preserved := PositionNftModel.mint_preserves_invariant invariant minted
  refine ⟨invariant.next_owner_none, ?_, ?_, preserved⟩ <;>
    (unfold PositionNftModel.mint at minted
     split at minted
     · contradiction
     split at minted
     · contradiction
     split at minted
     · contradiction
     cases minted
     simp [PositionNftModel.mintState])

def normalAccountTarget (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (spokeId : U32) (allowDeprecated : Bool)
    (state : GuestLedger.State) : Except Trap (GuestLedger.Context × GuestLedger.Store) := do
  if spokeId.val = 0 then throw (.hostError 0 300)
  let (spoke, stored) ← readPersistent controller (GuestLedger.commitStorageFrame state.store)
    (configKey "Spoke" spokeId) 518400 3110400
  let some config := spoke | throw (.hostError 0 300)
  let deprecated ← if allowDeprecated then .ok false else boolField config "is_deprecated"
  if deprecated then throw (.hostError 0 301)
  let .contractAddress configured ← instanceValue controller stored "PositionNft" 53
    | throw .typeMismatch
  let some nft := nftAt configured | throw (.hostError 2 6)
  unless nft.contractId = configured do throw (.hostError 2 6)
  return (nft, stored)

/-- A deprecated spoke still routes a liquidation mint to the configured
NFT. Supply rejects the same spoke before NFT lookup. -/
theorem normal_account_deprecated_spoke_policy
    {controller nftAt spoke state config stored nft id}
    (nonzero : spoke.val ≠ 0)
    (loaded : readPersistent controller (GuestLedger.commitStorageFrame state.store)
      (configKey "Spoke" spoke) 518400 3110400 = .ok (some config, stored))
    (deprecated : boolField config "is_deprecated" = .ok true)
    (configured : instanceValue controller stored "PositionNft" 53 = .ok (.contractAddress id))
    (registered : nftAt id = some nft) (target : nft.contractId = id) :
    normalAccountTarget controller nftAt spoke true state = .ok (nft, stored) ∧
      normalAccountTarget controller nftAt spoke false state = .error (.hostError 0 301) := by
  constructor
  · simp [normalAccountTarget, nonzero, loaded, configured, registered, target,
      Bind.bind, Except.bind, Pure.pure, Except.pure]
  · simp [normalAccountTarget, nonzero, loaded, deprecated, Bind.bind, Except.bind]
    rfl

def createNormalAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (owner : StellarAsset.Address)
    (spoke : U32) (allowDeprecated : Bool)
    (state : GuestLedger.State) : Except Trap (U64 × ExistingSupplyAccount × GuestLedger.State) := do
  let (nft, stored) ← normalAccountTarget controller nftAt spoke allowDeprecated state
  let (token, minted) ← mintPositionNft nft { state with store := GuestLedger.startStorageFrame stored } owner
  let id := widenedAccountId token
  let next ← writeNewSupplyMetadata controller (GuestLedger.commitStorageFrame minted.store) id spoke
  return (id, ⟨owner, spoke, 0#u32, [], []⟩,
    { minted with store := GuestLedger.startStorageFrame next })

def createAccount (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (request : SupplyRequest)
    (state : GuestLedger.State) : Except Trap (U64 × ExistingSupplyAccount × GuestLedger.State) :=
  createNormalAccount controller nftAt request.caller request.spoke false state

theorem created_normal_account_uses_minted_token
    {controller nftAt owner spoke allowDeprecated state accountId account after}
    (created : createNormalAccount controller nftAt owner spoke allowDeprecated state = .ok (accountId, account, after)) :
    ∃ nft stored token minted,
      normalAccountTarget controller nftAt spoke allowDeprecated state = .ok (nft, stored) ∧
      mintPositionNft nft { state with store := GuestLedger.startStorageFrame stored } owner = .ok (token, minted) ∧
      accountId.val = token.val ∧
      account = ⟨owner, spoke, 0#u32, [], []⟩ ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent (accountKey "AccountMeta" accountId)) =
        some (accountMetadata spoke) := by
  cases target : normalAccountTarget controller nftAt spoke allowDeprecated state with
  | error error => simp [createNormalAccount, target, Bind.bind, Except.bind] at created
  | ok pair =>
    obtain ⟨nft, stored⟩ := pair
    cases mint : mintPositionNft nft { state with store := GuestLedger.startStorageFrame stored } owner with
    | error error => simp [createNormalAccount, target, mint, Bind.bind, Except.bind] at created
    | ok pair =>
      obtain ⟨token, minted⟩ := pair
      cases metadata : writeNewSupplyMetadata controller (GuestLedger.commitStorageFrame minted.store)
          (widenedAccountId token) spoke with
      | error error => simp [createNormalAccount, target, mint, metadata, Bind.bind, Except.bind] at created
      | ok final =>
        simp [createNormalAccount, target, mint, metadata, Bind.bind, Except.bind, Pure.pure, Except.pure]
          at created
        obtain ⟨rfl, rfl, rfl⟩ := created
        refine ⟨nft, stored, token, minted, rfl, mint, widened_account_id_exact token, rfl, ?_⟩
        simpa [GuestLedger.commit_untouched_storage] using new_supply_metadata_exact metadata

theorem created_supply_account_uses_minted_token
    {controller nftAt request state accountId account after}
    (created : createAccount controller nftAt request state = .ok (accountId, account, after)) :
    ∃ nft stored token minted,
      normalAccountTarget controller nftAt request.spoke false state = .ok (nft, stored) ∧
      mintPositionNft nft { state with store := GuestLedger.startStorageFrame stored }
        request.caller = .ok (token, minted) ∧
      accountId.val = token.val ∧ account = ⟨request.caller, request.spoke, 0#u32, [], []⟩ ∧
      Storage.valueAt (GuestLedger.commitStorageFrame after.store)
        (controller.storage.slot .persistent (accountKey "AccountMeta" accountId)) =
        some (accountMetadata request.spoke) :=
  created_normal_account_uses_minted_token created

theorem created_supply_account_id_fits_nft
    (ran : createAccount controller nftAt request state = .ok (accountId, account, after)) :
    accountId.val < 2 ^ 32 := by
  obtain ⟨_, _, token, _, _, _, same, _, _⟩ := created_supply_account_uses_minted_token ran
  rw [same]
  exact token.bv.isLt

def resolveNewSupply (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (listMarkets : U64 → ExistingSupplyAccount → List Payment → GuestLedger.State →
      Except Trap (ResolvedSupply × GuestLedger.State))
    (request : SupplyRequest) (rows : List Payment) (state : GuestLedger.State) :
    Except Trap (ResolvedSupply × GuestLedger.State) := do
  let (id, account, minted) ← createAccount controller nftAt request state
  listMarkets id account rows minted

def resolveSupplyWithCreation (controller pool : GuestLedger.Context) (info : LedgerContext.Info)
    (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)) :=
  let marketResolver := resolveListedSupply controller pool info address addressId
    (poolIsolationDecimals controller pool address addressId) call
  resolveSupplyWithMarketChecks controller pool info address addressId nftAt
    (resolveNewSupply controller nftAt marketResolver) call

theorem resolved_supply_account_id_fits_nft
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call
      request rows before = .ok (plan, ready)) :
    plan.writeback.accountId.val < 2 ^ 32 := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  split at ran
  · unfold resolveNewSupply at ran
    obtain ⟨⟨_, _, _⟩, created, listed⟩ := exceptSucceeded ran
    rw [(listed_supply_keeps_account_identity listed).1]
    exact created_supply_account_id_fits_nft created
  · obtain ⟨⟨_, _⟩, admitted, listed⟩ := exceptSucceeded ran
    rw [(listed_supply_keeps_account_identity listed).1]
    exact existing_supply_account_id_fits_nft admitted

private theorem put_preserves_other_contract
    {ctx : GuestLedger.Context} {before after durability key value}
    (ran : put ctx before durability key value = .ok after)
    (slot : Storage.Slot Auth.ContractId RuntimeVal) (separate : slot.contract ≠ ctx.storage.currentContract) :
    Storage.valueAt after slot = Storage.valueAt before slot := by
  have outside : slot ≠ ctx.storage.slot durability key := fun same =>
    separate (congrArg Storage.Slot.contract same)
  have frame := (Storage.put_contract_data_effect ctx.storage before after _ _ _ (exceptUnmap ran)).2.2 slot outside
  exact congrArg (Option.map Storage.Entry.value) frame

private theorem renewal_preserves_values {ctx before after key threshold deadline}
    (ran : renew ctx before key threshold deadline = .ok after) :
    ∀ slot, Storage.valueAt after slot = Storage.valueAt before slot :=
  Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap ran)

private theorem put_preserves_other_slot {ctx before after durability key value}
    (ran : put ctx before durability key value = .ok after)
    {slot : Storage.Slot Auth.ContractId RuntimeVal}
    (different : slot ≠ ctx.storage.slot durability key) :
    Storage.valueAt after slot = Storage.valueAt before slot := by
  have effect := Storage.put_contract_data_effect _ _ _ _ _ _ (exceptUnmap ran)
  unfold Storage.valueAt
  rw [effect.2.2 slot different]

private theorem burn_read_preserves_values {α : Type} {nft before slot threshold missing decode}
    {value : α} {after}
    (ran : readNftPersistent nft before slot threshold missing decode = .ok (value, after)) :
    ∀ row, Storage.valueAt after row = Storage.valueAt before row := by
  unfold readNftPersistent at ran
  split at ran
  · obtain ⟨_, _, done⟩ := exceptSucceeded ran
    cases done
    intro row
    rfl
  · contradiction
  · obtain ⟨_, _, ran⟩ := exceptSucceeded ran
    obtain ⟨_, renewed, done⟩ := exceptSucceeded ran
    cases done
    exact renewal_preserves_values renewed

private theorem burn_delete_effect {nft before durability slot after}
    (ran : deleteNftRow nft before durability slot = .ok after) :
    Storage.valueAt after (nft.storage.slot durability slot) = none ∧
      ∀ row, row ≠ nft.storage.slot durability slot →
        Storage.valueAt after row = Storage.valueAt before row := by
  obtain ⟨gone, frame⟩ := Storage.del_contract_data_effect nft.storage before after durability
    slot (exceptUnmap ran)
  unfold Storage.valueAt
  simp only [gone, Option.map_none, true_and]
  intro row different
  rw [frame row different]

private theorem burn_put_value {ctx before after durability key value}
    (ran : put ctx before durability key value = .ok after) :
    Storage.valueAt after (ctx.storage.slot durability key) = some value := by
  exact (Storage.put_contract_data_effect ctx.storage before after durability
    key value (exceptUnmap ran)).1

private theorem enumeration_tail_effects
    {nft before itemKey indexKey token removed tail skipSwap missing after}
    (ran : removeEnumerationTail nft before itemKey indexKey token removed tail skipSwap missing =
      .ok after) :
    (∀ i, itemKey tail ≠ indexKey i) →
    Storage.valueAt after (nft.storage.slot .persistent (itemKey tail)) = none ∧
    Storage.valueAt after (nft.storage.slot .persistent (indexKey token)) = none ∧
    (∀ row, (∀ i, row ≠ nft.storage.slot .persistent (itemKey i)) →
      (∀ i, row ≠ nft.storage.slot .persistent (indexKey i)) →
      Storage.valueAt after row = Storage.valueAt before row) := by
  unfold removeEnumerationTail at ran
  obtain ⟨swapped, swap, ran⟩ := exceptSucceeded ran
  obtain ⟨_, tailDeleted, tokenDeleted⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure] at swap
  obtain ⟨tailGone, tailFrame⟩ := burn_delete_effect tailDeleted
  obtain ⟨tokenGone, tokenFrame⟩ := burn_delete_effect tokenDeleted
  intro distinct
  have different : nft.storage.slot .persistent (itemKey tail) ≠
      nft.storage.slot .persistent (indexKey token) :=
    fun equal => distinct token (congrArg Storage.Slot.key equal)
  refine ⟨by rw [tokenFrame _ different, tailGone], tokenGone, ?_⟩
  intro row itemFrame indexFrame
  rw [tokenFrame row (indexFrame token), tailFrame row (itemFrame tail)]
  split at swap
  · cases swap
    rfl
  · obtain ⟨⟨_, _⟩, read, swap⟩ := exceptSucceeded swap
    obtain ⟨_, moved, indexed⟩ := exceptSucceeded swap
    rw [put_preserves_other_slot indexed (indexFrame _),
      put_preserves_other_slot moved (itemFrame removed), burn_read_preserves_values read]

private def nftStorageLabel : RuntimeVal → ByteArray
  | .vector (RuntimeVal.symbol tag :: _) => tag
  | _ => ByteArray.empty

private theorem nft_slot_distinct {nft : GuestLedger.Context} {d d' : Storage.Durability}
    {label label' : String} {fields fields' : List RuntimeVal}
    (different : label.toUTF8 ≠ label'.toUTF8) :
    nft.storage.slot d (key label fields) ≠ nft.storage.slot d' (key label' fields') :=
  fun equal => different (by
    simpa [Function.comp_def, Storage.Context.slot, key, nftStorageLabel]
      using congrArg (nftStorageLabel ∘ Storage.Slot.key) equal)

private theorem burn_ownership_effects {nft before token owner after}
    (ran : burnNftOwnership nft before token = .ok (owner, after)) :
    ∃ balance,
      Storage.valueAt before (nft.storage.slot .persistent (key "Owner" [.u32 token])) = some owner.value ∧
      decrementNftCount balance = .ok (balance - 1) ∧
      Storage.valueAt after (nft.storage.slot .persistent (key "Balance" [owner.value])) =
        some (.u32 (balance - 1)) ∧
      Storage.valueAt after (nft.storage.slot .persistent (key "Owner" [.u32 token])) = none ∧
      Storage.valueAt after (nft.storage.slot .temporary (key "Approval" [.u32 token])) = none ∧
      (∀ slot : Storage.Slot Auth.ContractId RuntimeVal, slot.contract ≠ nft.storage.currentContract →
        Storage.valueAt after slot = Storage.valueAt before slot) := by
  unfold burnNftOwnership at ran
  obtain ⟨⟨_, _⟩, readOwner, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, readConfirmed, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _checked, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨balance, _⟩, readBalance, ran⟩ := exceptSucceeded ran
  obtain ⟨remaining, decremented, ran⟩ := exceptSucceeded ran
  obtain ⟨_, written, ran⟩ := exceptSucceeded ran
  obtain ⟨_, approvalRemoved, ran⟩ := exceptSucceeded ran
  obtain ⟨_, ownerRemoved, ran⟩ := exceptSucceeded ran
  cases ran
  have remainingExact : remaining = balance - 1 := by
    unfold decrementNftCount at decremented
    split at decremented
    · contradiction
    · exact (Except.ok.inj decremented).symm
  subst remaining
  obtain ⟨approvalGone, approvalFrame⟩ := burn_delete_effect approvalRemoved
  obtain ⟨ownerGone, ownerFrame⟩ := burn_delete_effect ownerRemoved
  refine ⟨balance, ?_, decremented, ?_, ownerGone, ?_, ?_⟩
  · unfold readBurnOwner readNftPersistent at readOwner
    split at readOwner
    · contradiction
    · contradiction
    · rename_i value loaded
      obtain ⟨decoded, addr, readOwner⟩ := exceptSucceeded readOwner
      obtain ⟨_, _, readOwner⟩ := exceptSucceeded readOwner
      cases readOwner
      rw [Storage.get_contract_data_spec] at loaded
      have readValue : Storage.valueAt before
          (nft.storage.slot .persistent (key "Owner" [.u32 token])) = some value := by
        split at loaded
        · contradiction
        · split at loaded <;> simp_all
      rw [readValue]
      cases value <;> simp_all [StellarAsset.address, StellarAsset.Address.value] <;>
        rw [← readOwner]
  · rw [ownerFrame _ (nft_slot_distinct (by decide)),
      approvalFrame _ (nft_slot_distinct (by decide)), burn_put_value written]
  · rw [ownerFrame _ (nft_slot_distinct (by decide)), approvalGone]

  · intro slot separate
    have foreign {durability key} : slot ≠ nft.storage.slot durability key :=
      fun same => separate (congrArg Storage.Slot.contract same)
    rw [ownerFrame _ foreign, approvalFrame _ foreign, put_preserves_other_slot written foreign,
      burn_read_preserves_values readBalance, burn_read_preserves_values readConfirmed,
      burn_read_preserves_values readOwner]

private theorem burn_enumerations_effects {nft before owner token after}
    (ran : burnNftEnumerations nft before owner token = .ok after) :
    Storage.valueAt after (nft.storage.slot .persistent (enumerationIndexKey "OwnerTokensIndex" token)) = none ∧
    Storage.valueAt after (nft.storage.slot .persistent (enumerationIndexKey "GlobalTokensIndex" token)) = none ∧
    (∃ supply, readU32 nft before (key "TotalSupply") = .ok supply ∧
      decrementNftCount supply = .ok (supply - 1) ∧
      Storage.valueAt after (nft.storage.slot .instance (key "TotalSupply")) = some (.u32 (supply - 1))) ∧
    ∀ row, (∀ i, row ≠ nft.storage.slot .persistent (ownerEnumerationKey owner i)) →
      (∀ i, row ≠ nft.storage.slot .persistent (enumerationIndexKey "OwnerTokensIndex" i)) →
      row ≠ nft.storage.slot .instance (key "TotalSupply") →
      (∀ i, row ≠ nft.storage.slot .persistent (globalEnumerationKey i)) →
      (∀ i, row ≠ nft.storage.slot .persistent (enumerationIndexKey "GlobalTokensIndex" i)) →
      Storage.valueAt after row = Storage.valueAt before row := by
  unfold burnNftEnumerations at ran
  obtain ⟨⟨_, _⟩, ownerIndexRead, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, balanceRead, ran⟩ := exceptSucceeded ran
  obtain ⟨_, ownerUpdated, ran⟩ := exceptSucceeded ran
  obtain ⟨supply, supplyRead, ran⟩ := exceptSucceeded ran
  obtain ⟨remaining, decremented, ran⟩ := exceptSucceeded ran
  obtain ⟨_, supplyUpdated, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, globalIndexRead, globalUpdated⟩ := exceptSucceeded ran
  have remainingExact : remaining = supply - 1 := by
    unfold decrementNftCount at decremented
    split at decremented
    · contradiction
    · exact (Except.ok.inj decremented).symm
  subst remaining
  obtain ⟨_, ownerGone, ownerFrame⟩ := enumeration_tail_effects ownerUpdated
    (fun _ equal => by
      have h := congrArg nftStorageLabel equal
      exact (by decide : "OwnerTokens".toUTF8 ≠ "OwnerTokensIndex".toUTF8) h)
  obtain ⟨_, globalGone, globalFrame⟩ := enumeration_tail_effects globalUpdated
    (fun _ equal => by
      have h := congrArg nftStorageLabel equal
      exact (by decide : "GlobalTokens".toUTF8 ≠ "GlobalTokensIndex".toUTF8) h)
  have supplyInput : readU32 nft before (key "TotalSupply") = .ok supply := by
    unfold readU32 at supplyRead ⊢
    rw [Storage.get_contract_data_spec] at supplyRead ⊢
    have same := ownerFrame (nft.storage.slot .instance (key "TotalSupply"))
      (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
    rw [same, burn_read_preserves_values balanceRead, burn_read_preserves_values ownerIndexRead] at supplyRead
    exact supplyRead
  refine ⟨?_, globalGone, ⟨supply, supplyInput, decremented, ?_⟩, ?_⟩
  · change Storage.valueAt after (nft.storage.slot .persistent (key "OwnerTokensIndex" [.u32 token])) = none
    rw [globalFrame _ (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide)),
      burn_read_preserves_values globalIndexRead,
      put_preserves_other_slot supplyUpdated (nft_slot_distinct (by decide))]
    exact ownerGone
  · rw [globalFrame _ (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide)),
      burn_read_preserves_values globalIndexRead, burn_put_value supplyUpdated]
  · intro row ownerItem ownerIndex counter globalItem globalIndex
    rw [globalFrame _ globalItem globalIndex, burn_read_preserves_values globalIndexRead,
      put_preserves_other_slot supplyUpdated counter, ownerFrame _ ownerItem ownerIndex,
      burn_read_preserves_values balanceRead, burn_read_preserves_values ownerIndexRead]

private theorem nft_burn_authorization_effects {nft state token live}
    (ran : authorizeNftBurn nft state token = .ok live) :
    live.events = state.events ∧ ∀ slot, GuestExecutableStorage.refOfSlot slot = none →
      Storage.valueAt (GuestLedger.commitStorageFrame live.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame state.store) slot := by
  unfold authorizeNftBurn at ran
  split at ran
  · contradiction
  · contradiction
  · simp only [Pure.pure, Except.pure, Bind.bind, Except.bind] at ran
    split at ran
    · contradiction
    · rename_i sender _
      change (StellarAsset.authorize _ sender >>= renewNftInstance nft) = .ok live at ran
      obtain ⟨checked, authorized, ran⟩ := exceptSucceeded ran
      have authStore := StellarAsset.authorize_preserves_store authorized
      have authEvents : checked.events = state.events := by
        unfold StellarAsset.authorize at authorized
        obtain ⟨_, _, done⟩ := exceptSucceeded authorized
        cases done
        rfl
      unfold renewNftInstance at ran
      obtain ⟨_, _, done⟩ := exceptSucceeded ran
      cases done
      refine ⟨authEvents, ?_⟩
      intro slot ordinary
      simp only [GuestLedger.commitStorageFrame, Storage.valueAt,
        GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinary, authStore]
      rfl

/-- Successful burn clears the owner, approval and reverse index rows,
decrements the balance and total supply, and publishes the former owner's event. -/
theorem burn_position_nft_effects {nft state token after}
    (ran : burnPositionNft nft state token = .ok after) :
    ∃ (live : GuestLedger.State) (owner : StellarAsset.Address) (balance supply : BitVec 32),
      authorizeNftBurn nft state token = .ok live ∧
      Storage.valueAt (GuestLedger.commitStorageFrame live.store)
        (nft.storage.slot .persistent (key "Owner" [.u32 token])) = some owner.value ∧
      (let stored := GuestLedger.commitStorageFrame after.store
       Storage.valueAt stored (nft.storage.slot .persistent (key "Owner" [.u32 token])) = none ∧
       Storage.valueAt stored (nft.storage.slot .temporary (key "Approval" [.u32 token])) = none ∧
       Storage.valueAt stored (nft.storage.slot .persistent (key "Balance" [owner.value])) =
         some (.u32 (balance - 1)) ∧
       Storage.valueAt stored (nft.storage.slot .persistent (key "OwnerTokensIndex" [.u32 token])) = none ∧
       Storage.valueAt stored (nft.storage.slot .persistent (key "GlobalTokensIndex" [.u32 token])) = none ∧
       Storage.valueAt stored (nft.storage.slot .instance (key "TotalSupply")) = some (.u32 (supply - 1))) ∧
      balance ≠ 0 ∧ supply ≠ 0 ∧
      after.events = GuestEvents.record live.events nft.contractId
        [.symbol "burn".toUTF8, owner.value] (.map [(.symbol "token_id".toUTF8, .u32 token)]) ∧
      live.events = state.events ∧
      (∀ slot : Storage.Slot Auth.ContractId RuntimeVal,
        slot.contract ≠ nft.storage.currentContract → GuestExecutableStorage.refOfSlot slot = none →
        Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
          Storage.valueAt (GuestLedger.commitStorageFrame state.store) slot) := by
  unfold burnPositionNft at ran
  obtain ⟨live, authorized, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨owner, _⟩, ownership, ran⟩ := exceptSucceeded ran
  obtain ⟨_, enumerated, ran⟩ := exceptSucceeded ran
  cases ran
  obtain ⟨balance, ownerRead, balanceDec, balanceValue, ownerGone, approvalGone, ownershipFrame⟩ :=
    burn_ownership_effects ownership
  obtain ⟨ownerIndexGone, globalIndexGone, ⟨supply, _, supplyDec, supplyValue⟩, frame⟩ :=
    burn_enumerations_effects enumerated
  have authEffects := nft_burn_authorization_effects authorized
  refine ⟨live, owner, balance, supply, authorized, ownerRead, ?_, ?_, ?_, rfl, authEffects.1, ?_⟩
  · dsimp [PoolSupplyHost.popSignedFrame]
    rw [GuestLedger.commit_untouched_storage]
    refine ⟨?_, ?_, ?_, ownerIndexGone, globalIndexGone, supplyValue⟩
    · rw [frame _ (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (fun _ => nft_slot_distinct (by decide)), ownerGone]
    · rw [frame _ (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (fun _ => nft_slot_distinct (by decide)), approvalGone]
    · rw [frame _ (fun _ => nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (nft_slot_distinct (by decide)) (fun _ => nft_slot_distinct (by decide))
        (fun _ => nft_slot_distinct (by decide))]
      exact balanceValue
  · intro zero
    simp [decrementNftCount, zero] at balanceDec
  · intro zero
    simp [decrementNftCount, zero] at supplyDec

  · intro slot separate ordinary
    have foreign {durability key} : slot ≠ nft.storage.slot durability key :=
      fun same => separate (congrArg Storage.Slot.contract same)
    dsimp [PoolSupplyHost.popSignedFrame]
    rw [GuestLedger.commit_untouched_storage,
      frame slot (fun _ => foreign) (fun _ => foreign) foreign (fun _ => foreign) (fun _ => foreign),
      ownershipFrame slot separate, authEffects.2 slot ordinary]

private theorem nft_mint_write_effects
    {nft recipient token live after} (ran : writeNftMint nft live recipient token = .ok after) :
    after.events = GuestEvents.record live.events nft.contractId
      [.symbol "mint".toUTF8, recipient.value]
      (.map [(.symbol "token_id".toUTF8, .u32 token)]) ∧
    (∀ (slot : Storage.Slot Auth.ContractId RuntimeVal), slot.contract ≠ nft.storage.currentContract →
      Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame live.store) slot) ∧
    Storage.valueAt (GuestLedger.commitStorageFrame after.store)
      (nft.storage.slot .persistent (key "Owner" [.u32 token])) = some recipient.value ∧
    after.signedAuthorization = live.signedAuthorization := by
  unfold writeNftMint at ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, counter, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, _⟩, balanceRead, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, balance, ran⟩ := exceptSucceeded ran
  obtain ⟨_, owner, ran⟩ := exceptSucceeded ran
  obtain ⟨_, balanceTtl, ran⟩ := exceptSucceeded ran
  obtain ⟨_, ownerList, ran⟩ := exceptSucceeded ran
  obtain ⟨_, ownerIndices, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, ran⟩ := exceptSucceeded ran
  obtain ⟨_, supply, ran⟩ := exceptSucceeded ran
  obtain ⟨_, globalList, ran⟩ := exceptSucceeded ran
  obtain ⟨_, globalIndices, ran⟩ := exceptSucceeded ran
  obtain ⟨_, ownerTtl, ran⟩ := exceptSucceeded ran
  obtain ⟨_, finalTtl, ran⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at ran
  subst after
  refine ⟨rfl, ?_, ?_, rfl⟩
  · intro slot separate
    rw [GuestLedger.commit_untouched_storage]
    have frame := (put_preserves_other_contract counter slot separate)
    have frame := (read_persistent_preserves_values balanceRead slot).trans frame
    have frame := (put_preserves_other_contract balance slot separate).trans frame
    have frame := (put_preserves_other_contract owner slot separate).trans frame
    have frame := (renewal_preserves_values balanceTtl slot).trans frame
    have frame := (put_preserves_other_contract ownerList slot separate).trans frame
    have frame := (put_preserves_other_contract ownerIndices slot separate).trans frame
    have frame := (put_preserves_other_contract supply slot separate).trans frame
    have frame := (put_preserves_other_contract globalList slot separate).trans frame
    have frame := (put_preserves_other_contract globalIndices slot separate).trans frame
    exact (renewal_preserves_values finalTtl slot).trans ((renewal_preserves_values ownerTtl slot).trans frame)
  · rw [GuestLedger.commit_untouched_storage, renewal_preserves_values finalTtl, renewal_preserves_values ownerTtl]
    rw [put_preserves_other_slot globalIndices, put_preserves_other_slot globalList,
      put_preserves_other_slot supply, put_preserves_other_slot ownerIndices,
      put_preserves_other_slot ownerList, renewal_preserves_values balanceTtl]
    · exact (Storage.put_contract_data_effect _ _ _ _ _ _ (exceptUnmap owner)).1
    all_goals simp (config := {decide := true}) [Storage.Context.slot, key]

theorem nft_mint_owner_exact {nft state recipient token after}
    (minted : mintPositionNft nft state recipient = .ok (token, after)) :
    Storage.valueAt (GuestLedger.commitStorageFrame after.store)
      (nft.storage.slot .persistent (key "Owner" [.u32 token.bv])) = some recipient.value := by
  obtain ⟨_, _, _, written⟩ := returned_mint_token_comes_from_counter minted
  exact (nft_mint_write_effects written).2.2.1

/-- The resolved writeback either targets an NFT minted to the payer or
retains the requested account and its live NFT owner. -/
def SupplyAccountAuthority (controller : GuestLedger.Context)
    (nftAt : BitVec 256 → Option GuestLedger.Context) (address : Nat → RuntimeVal)
    (before : GuestLedger.State) (request : SupplyRequest) (rows : List Payment)
    (writeback : SupplyWriteback) : Prop :=
  if request.accountId = 0#u64 then
    ∃ (nft : GuestLedger.Context) (stored : GuestLedger.Store) (token : U32) (minted : GuestLedger.State),
      normalAccountTarget controller nftAt request.spoke false before = .ok (nft, stored) ∧
      mintPositionNft nft { before with store := GuestLedger.startStorageFrame stored }
        request.caller = .ok (token, minted) ∧
      writeback.accountId.val = token.val ∧ writeback.owner = request.caller ∧
      Storage.valueAt (GuestLedger.commitStorageFrame minted.store)
        (nft.storage.slot .persistent (key "Owner" [.u32 token.bv])) = some request.caller.value
  else
    ∃ account, writeback.accountId = request.accountId ∧ writeback.owner = account.owner ∧
      writeback.positions = account.positions ∧
      ExistingSupplyAuthority controller nftAt address before request rows account

theorem resolved_supply_uses_nft_authority
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call
      request rows before = .ok (plan, ready)) :
    SupplyAccountAuthority controller nftAt address before request rows plan.writeback := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  unfold SupplyAccountAuthority
  split at ran
  · rename_i new
    rw [ite_eq_left new]
    unfold resolveNewSupply at ran
    obtain ⟨⟨id, account, _⟩, created, listed⟩ := exceptSucceeded ran
    obtain ⟨nft, stored, token, minted, target, fresh, idExact, accountExact, _⟩ :=
      created_supply_account_uses_minted_token created
    refine ⟨nft, stored, token, minted, target, fresh, ?_, ?_, nft_mint_owner_exact fresh⟩
    · rw [(listed_supply_keeps_account_identity listed).1, idExact]
    · rw [listed_supply_keeps_account_owner listed, accountExact]
  · rename_i existing
    rw [ite_eq_right existing]
    obtain ⟨⟨account, _⟩, admitted, listed⟩ := exceptSucceeded ran
    exact ⟨account, (listed_supply_keeps_account_identity listed).1,
      listed_supply_keeps_account_owner listed, (listed_supply_keeps_account_identity listed).2,
      admitted_existing_supply_authority admitted⟩

theorem sac_authorization_preserves_events {before after sender}
    (ran : StellarAsset.authorize before sender = .ok after) :
    after.events = before.events := by
  unfold StellarAsset.authorize at ran
  obtain ⟨_, _, projected⟩ := exceptSucceeded ran
  cases projected
  rfl

private theorem nft_mint_authorization_effects {nft before recipient live}
    (authorized : authorizeNftMint nft before recipient = .ok live) :
    live.events = before.events ∧ ∀ slot, GuestExecutableStorage.refOfSlot slot = none →
      Storage.valueAt (GuestLedger.commitStorageFrame live.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold authorizeNftMint at authorized
  obtain ⟨_, _, authorized⟩ := exceptSucceeded authorized
  obtain ⟨_, _, authorized⟩ := exceptSucceeded authorized
  obtain ⟨checked, authorize, authorized⟩ := exceptSucceeded authorized
  have authStore := StellarAsset.authorize_preserves_store authorize
  have authEvents := sac_authorization_preserves_events authorize
  unfold renewNftInstance at authorized
  obtain ⟨ttl, _, done⟩ := exceptSucceeded authorized
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
  subst live
  refine ⟨authEvents, ?_⟩
  intro slot ordinary
  simp only [GuestLedger.commitStorageFrame, Storage.valueAt,
    GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinary, authStore]

private theorem nft_mint_preserves_pool_rows {pool : GuestLedger.StorageContext} {address nft recipient before token after}
    (separate : pool.currentContract ≠ nft.storage.currentContract)
    (ran : mintPositionNft nft before recipient = .ok (token, after)) :
    PoolRowsPreserved pool address before after := by
  obtain ⟨live, authorized, _, written⟩ := returned_mint_token_comes_from_counter ran
  have authFrame := (nft_mint_authorization_effects authorized).2
  apply PoolRowsPreserved.ofOrdinaryValues
  intro slot contract ordinary
  exact ((nft_mint_write_effects written).2.1 slot (contract ▸ separate)).trans (authFrame slot ordinary)

def positionNftMintEvent (contractId : BitVec 256) (recipient : StellarAsset.Address)
    (token : BitVec 32) : GuestEvents.ContractEvent :=
  ⟨contractId, [.symbol "mint".toUTF8, recipient.value],
    .map [(.symbol "token_id".toUTF8, .u32 token)], false⟩

/-- Opening a new account appends the Position NFT mint before any isolation
reads. Controller metadata writes leave that event at the end of the buffer. -/
theorem created_normal_account_records_mint {controller nftAt owner spoke allowDeprecated before id account after}
    (created : createNormalAccount controller nftAt owner spoke allowDeprecated before = .ok (id, account, after)) :
    ∃ nft token, after.events.toList = before.events.toList ++
      [positionNftMintEvent nft owner token] := by
  unfold createNormalAccount at created
  obtain ⟨⟨nft, stored⟩, _, created⟩ := exceptSucceeded created
  obtain ⟨⟨token, minted⟩, mint, created⟩ := exceptSucceeded created
  obtain ⟨_, _, closed⟩ := exceptSucceeded created
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at closed
  obtain ⟨_, _, rfl⟩ := closed
  obtain ⟨live, authorized, _, written⟩ := returned_mint_token_comes_from_counter mint
  change ∃ _ _, minted.events.toList = _
  rw [(nft_mint_write_effects written).1, (nft_mint_authorization_effects authorized).1]
  exact ⟨nft.contractId, token.bv, GuestEvents.record_order _ _ _ _⟩

theorem created_supply_account_records_mint {controller nftAt request before id account after}
    (created : createAccount controller nftAt request before = .ok (id, account, after)) :
    ∃ nft token, after.events.toList = before.events.toList ++
      [positionNftMintEvent nft request.caller token] :=
  created_normal_account_records_mint created

private theorem creation_target_preserves_values {controller nftAt spoke before nft stored}
    (ran : normalAccountTarget controller nftAt spoke false before = .ok (nft, stored)) :
    (∃ id, nftAt id = some nft) ∧
    ∀ slot, Storage.valueAt stored slot = Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold normalAccountTarget at ran
  by_cases zero : spoke.val = 0
  · simp only [zero, ↓reduceIte] at ran
    contradiction
  · simp only [zero, ↓reduceIte] at ran
    obtain ⟨⟨spoke, withSpoke⟩, loaded, ran⟩ := exceptSucceeded ran
    cases spoke with
    | none => contradiction
    | some config =>
      obtain ⟨deprecated, _, ran⟩ := exceptSucceeded ran
      cases deprecated
      · obtain ⟨configured, configuredRead, ran⟩ := exceptSucceeded ran
        cases configured <;> try contradiction
        rename_i id
        dsimp only at ran
        cases registered : nftAt id with
        | none => rw [registered] at ran; contradiction
        | some candidate =>
          rw [registered] at ran
          by_cases sameId : candidate.contractId = id
          · simp only [ite_eq_left sameId, Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at ran
            obtain ⟨rfl, rfl⟩ := ran
            exact ⟨⟨id, registered⟩, read_persistent_preserves_values loaded⟩
          · simp only [ite_eq_right sameId] at ran
            contradiction
      · contradiction

theorem created_account_preserves_pool_rows
    {pool : GuestLedger.StorageContext} {address controller nftAt request before id account after}
    (controllerSeparate : pool.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft → pool.currentContract ≠ nft.storage.currentContract)
    (ran : createAccount controller nftAt request before = .ok (id, account, after)) :
    PoolRowsPreserved pool address before after := by
  unfold createAccount createNormalAccount at ran
  obtain ⟨⟨nft, stored⟩, target, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨token, minted⟩, mintedOk, ran⟩ := exceptSucceeded ran
  obtain ⟨next, metadata, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2.2]
  obtain ⟨⟨nftId, registered⟩, values⟩ := creation_target_preserves_values target
  have targetFrame : PoolRowsPreserved pool address before
      { before with store := GuestLedger.startStorageFrame stored } := by
    apply PoolRowsPreserved.ofOrdinaryValues
    intro slot _ _
    rw [GuestLedger.commit_untouched_storage]
    exact values slot
  have mintFrame := nft_mint_preserves_pool_rows (address := address) (nftSeparate _ _ registered) mintedOk
  have metadataFrame : PoolRowsPreserved pool address minted
      { minted with store := GuestLedger.startStorageFrame next } := by
    unfold writeNewSupplyMetadata at metadata
    obtain ⟨_, stored, renewed⟩ := exceptSucceeded metadata
    apply PoolRowsPreserved.ofOrdinaryValues
    intro slot contract _
    rw [GuestLedger.commit_untouched_storage]
    exact (renewal_preserves_values renewed slot).trans
      (put_preserves_other_contract stored slot (contract ▸ controllerSeparate))
  exact targetFrame.trans (mintFrame.trans metadataFrame)

theorem created_account_preserves_nonce {id : U64}
    (ran : createAccount controller nftAt request before = .ok (id, account, after))
    (slot : Storage.Slot Unit AuthNonce.Key) :
    PoolSupplyHost.signedNonceAt after slot = PoolSupplyHost.signedNonceAt before slot := by
  unfold createAccount createNormalAccount at ran
  obtain ⟨⟨_, _⟩, _, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨_, minted⟩, mintedOk, ran⟩ := exceptSucceeded ran
  obtain ⟨_, _, done⟩ := exceptSucceeded ran
  cases done
  obtain ⟨live, authorized, _, written⟩ := returned_mint_token_comes_from_counter mintedOk
  change PoolSupplyHost.signedNonceAt minted slot = PoolSupplyHost.signedNonceAt before slot
  unfold PoolSupplyHost.signedNonceAt
  rw [(nft_mint_write_effects written).2.2.2]
  unfold authorizeNftMint at authorized
  obtain ⟨_, _, authorized⟩ := exceptSucceeded authorized
  obtain ⟨_, _, authorized⟩ := exceptSucceeded authorized
  obtain ⟨checked, authorize, authorized⟩ := exceptSucceeded authorized
  unfold renewNftInstance at authorized
  obtain ⟨_, _, done⟩ := exceptSucceeded authorized
  cases done
  change checked.signedAuthorization.bind _ = before.signedAuthorization.bind _
  unfold StellarAsset.authorize at authorize
  obtain ⟨_, _, done⟩ := exceptSucceeded authorize
  cases done
  rfl

/-- Both account-resolution paths supply a Host-ordered position map.
Existing accounts use the decoded persistent map and new accounts start empty. -/
theorem supply_resolution_starts_with_ordered_positions
    {controller pool info address addressId nftAt call request rows before plan after}
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows before =
      .ok (plan, after)) :
    GuestMap.Ordered plan.writeback.positions := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  split at ran
  · unfold resolveNewSupply at ran
    obtain ⟨⟨_, _, _⟩, created, listed⟩ := exceptSucceeded ran
    obtain ⟨_, _, _, _, _, _, _, account, _⟩ := created_supply_account_uses_minted_token created
    rw [listed_supply_keeps_account_positions listed, account]
    exact .nil
  · obtain ⟨⟨_, _⟩, existing, listed⟩ := exceptSucceeded ran
    rw [listed_supply_keeps_account_positions listed]
    exact admitted_supply_account_positions_ordered existing

theorem supply_resolution_selects_risk_loader
    {controller pool info address addressId nftAt call request rows before plan after}
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows before =
      .ok (plan, after)) :
    plan.loadRiskMarkets = loadSupplyRiskMarkets controller pool info address addressId call := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  split at ran
  · unfold resolveNewSupply at ran
    obtain ⟨⟨_, _, _⟩, _, listed⟩ := exceptSucceeded ran
    exact listed_supply_selects_risk_loader listed
  · obtain ⟨⟨_, _⟩, _, listed⟩ := exceptSucceeded ran
    exact listed_supply_selects_risk_loader listed

/-- An account minted during Supply has empty positions and the caller's
owner field, so its initial typed account follows from the caller codec. -/
theorem supply_resolution_new_account_decodes
    {controller pool info address addressId nftAt call request rows before plan after owner}
    (fresh : request.accountId = 0#u64)
    (caller : addressId request.caller.value = some owner)
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows before =
      .ok (plan, after)) :
    decodeLoadedControllerAccount addressId (supplyWritebackAccount plan.writeback) =
      .ok ⟨owner, request.spoke, [], []⟩ := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  simp only [fresh, ↓reduceIte] at ran
  unfold resolveNewSupply at ran
  obtain ⟨⟨_, _, _⟩, created, listed⟩ := exceptSucceeded ran
  obtain ⟨_, _, _, _, _, _, _, account, _⟩ := created_supply_account_uses_minted_token created
  rw [listed_supply_writeback_account_exact listed, account]
  simp only [decodeLoadedControllerAccount, caller]
  rfl

/-- On the existing-account route the resolved writeback uses exactly
the account returned by the ledger and Position NFT reads. -/
theorem supply_resolution_existing_account_uses_ledger_load
    {controller pool info address addressId nftAt call request rows before plan after}
    (existing : request.accountId ≠ 0#u64)
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows before =
      .ok (plan, after)) :
    ∃ store,
      loadExistingSupplyAccount controller nftAt (GuestLedger.commitStorageFrame before.store) request.accountId =
        .ok (supplyWritebackAccount plan.writeback, store) := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  simp only [existing, ↓reduceIte] at ran
  obtain ⟨⟨_, _⟩, admitted, listed⟩ := exceptSucceeded ran
  rw [listed_supply_writeback_account_exact listed]
  exact existing_supply_admission_uses_loaded_account admitted


/-- Consecutive modeled Supply executions agree on the committed position
portfolio. Admission rereads the owner and spoke for the later execution. -/
theorem supply_writeback_feeds_existing_resolution
    {ctx controller pool info address addressId env admitted writeback loadMarkets initial entries
      mutations final typed nftAt call request rows beforeNext plan after currentOwner}
    (sameController : controller.storage.currentContract = ctx.storage.currentContract)
    (existing : request.accountId ≠ 0#u64)
    (sameAccount : request.accountId = writeback.accountId)
    (roundTrip : ∀ asset, addressId (address asset) = some asset)
    (decoded : decodeLoadedControllerAccount addressId (supplyWritebackAccount writeback) = .ok typed)
    (effects : SupplyWritebackEffects ctx address addressId env admitted writeback loadMarkets initial
      entries mutations final)
    (loader : RiskLoaderPreservesSlot
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) loadMarkets)
    (debtAtEntry : Storage.valueAt (GuestLedger.commitStorageFrame initial.store)
      (ctx.storage.slot .persistent (borrowPositionsKey writeback.accountId)) = positionMapValue writeback.debts)
    (sameStore : beforeNext.store = final.store)
    (next : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows beforeNext =
      .ok (plan, after))
    (ownerRead : addressId plan.writeback.owner.value = some currentOwner) :
    ∃ portfolio, decodeLoadedControllerAccount addressId (supplyWritebackAccount plan.writeback) =
      .ok { typed with owner := currentOwner, spoke_id := plan.writeback.spoke, supply_positions := portfolio } := by
  obtain ⟨_, loaded⟩ := supply_resolution_existing_account_uses_ledger_load existing next
  rw [sameStore, sameAccount] at loaded
  exact supply_writeback_feeds_existing_account_decode sameController roundTrip decoded effects
    loader debtAtEntry loaded ownerRead

theorem supply_resolution_preserves_pool_rows
    {controller pool info address addressId nftAt call request rows before plan after view}
    (controllerSeparate : view.currentContract ≠ controller.storage.currentContract)
    (nftSeparate : ∀ id nft, nftAt id = some nft → view.currentContract ≠ nft.storage.currentContract)
    (linked : LinkedCallPreservesPoolRows view address call)
    (ran : resolveSupplyWithCreation controller pool info address addressId nftAt call request rows before =
      .ok (plan, after)) :
    PoolRowsPreserved view address before after ∧
      RiskLoaderPreservesPoolRows view address plan.loadRiskMarkets := by
  unfold resolveSupplyWithCreation resolveSupplyWithMarketChecks resolveSupplyAccount at ran
  split at ran
  · unfold resolveNewSupply at ran
    obtain ⟨⟨_, _, minted⟩, created, listed⟩ := exceptSucceeded ran
    obtain ⟨listedFrame, loader⟩ := listed_supply_preserves_pool_rows_and_loader linked listed
    exact ⟨(created_account_preserves_pool_rows controllerSeparate nftSeparate created).trans
      listedFrame, loader⟩
  · obtain ⟨⟨_, admitted⟩, existing, listed⟩ := exceptSucceeded ran
    obtain ⟨listedFrame, loader⟩ := listed_supply_preserves_pool_rows_and_loader linked listed
    exact ⟨(existing_supply_admission_preserves_pool_rows existing).trans listedFrame, loader⟩

/-- Both account-resolution routes propagate a reached market rejection
unchanged, including the route that has already staged an NFT mint. -/
theorem resolved_supply_market_rejection
    {controller pool info address addressId nftAt call request rows admitted account reached error}
    (resolved :
      (request.accountId ≠ 0#u64 ∧
        admitExistingSupplyAccount controller nftAt address admitted request rows = .ok (account, reached)) ∨
      (request.accountId = 0#u64 ∧ ∃ accountId,
        createAccount controller nftAt request admitted = .ok (accountId, account, reached)))
    (denied : validateSupplyMarkets controller address
      (poolIsolationDecimals controller pool address addressId) call account rows reached = .error error) :
    resolveSupplyWithCreation controller pool info address addressId nftAt call request rows admitted = .error error := by
  have listed (accountId : U64) := rejected_market_admission_precedes_funding
    (pool := pool) (info := info) (addressId := addressId) (accountId := accountId) denied
  rcases resolved with ⟨existing, loaded⟩ | ⟨creating, _, created⟩
  · simp [resolveSupplyWithCreation, resolveSupplyWithMarketChecks, resolveSupplyAccount,
      existing, loaded, listed, Bind.bind, Except.bind]
  · simp [resolveSupplyWithCreation, resolveSupplyWithMarketChecks, resolveSupplyAccount,
      creating, resolveNewSupply, created, listed, Bind.bind, Except.bind]

theorem new_supply_rejection_reverts_mint
    {controller pool info address addressId env tokenAt check nftAt call
      before request rows admitted accountId account minted error}
    (accepted : admitSupply controller address env before request = .ok (rows, admitted))
    (creating : request.accountId = 0#u64)
    (created : createAccount controller nftAt request admitted = .ok (accountId, account, minted))
    (denied : validateSupplyMarkets controller address
      (poolIsolationDecimals controller pool address addressId) call account rows minted = .error error) :
    Transaction.step (invokePublicSupply controller pool info address addressId env tokenAt check
      (resolveSupplyWithCreation controller pool info address addressId nftAt call)) before request =
        (.error (.boundary error), before) := by
  exact public_supply_resolution_failure_rolls_back accepted
    (resolved_supply_market_rejection (.inr ⟨creating, _, created⟩) denied)

end LendingVerification.ControllerSupplyCreation
