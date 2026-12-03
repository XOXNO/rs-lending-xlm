import ControllerSupplyCreation
import PoolSupplyHost
import NativeSupplyFrameMemory
import NativeVmSetup
import NativeMintFinalization
import NativeControllerSupply
import NativeSupplyClassic
import SorobanLean.Host.ScValDecode

open Aeneas.Std SorobanLean.Host LendingVerification LendingVerification.PoolSupplyHost
open NativeSupplyFrameMemory (attributeMemory frameBalance reclaimMemory popMemory)
open NativeSupplyFrameMemory (growthBytes growthAllowed remainingMemory)

private def word (text : String) : Except String UInt64 := do
  let some number := text.toNat? | throw s!"invalid trace number {text}"
  if number < 2 ^ 64 then pure (UInt64.ofNat number) else throw "trace number exceeds u64"

private def optionalWord (text : String) : Except String (Option UInt64) := do
  if text == "None" then return none
  if text.startsWith "Some(" && text.endsWith ")" then
    some <$> word (((text.drop 5).dropEnd 1).toString)
  else throw "malformed optional trace number"

private structure ChargeTag where
  kind : UInt64
  shadow : Bool
  iterations : UInt64
  input : Option UInt64
  deriving BEq

private def lane (cpu shadow : Bool) : Nat :=
  (if shadow then 2 else 0) + (if cpu then 0 else 1)

private def sameDimension (a b : Budget.Dimension) : Bool :=
  a.limit == b.limit && a.consumed == b.consumed && a.peak == b.peak

private def checkDimension (line : String) (meter : Array (Option Budget.Dimension)) :
    Except String (ChargeTag × Bool × Bool × Budget.CostModel × Array (Option Budget.Dimension)) := do
  let ["dimension", kindText, cpuText, shadowText, constant, linear, iterations, inputText,
      limit, before, peak, amount, after, afterPeak] := line.splitOn " "
    | throw "malformed dimension record"
  let kind ← word kindText
  let cpu ← word cpuText
  let shadow ← word shadowText
  unless kind.toNat < 95 && cpu ≤ 1 && shadow ≤ 1 do throw "invalid charge tags"
  let input ← if inputText == "-" then pure none else some <$> word inputText
  let model : Budget.CostModel := ⟨← word constant, ← word linear⟩
  let iterations ← word iterations
  let calculated := Budget.evaluate model iterations input
  unless calculated == (← word amount) do throw "native and Lean charge amounts differ"
  let observed : Budget.Dimension := ⟨← word limit, ← word before, ← word peak⟩
  let index := lane (cpu == 1) (shadow == 1)
  let start := meter[index]!.getD observed
  unless sameDimension start observed do throw s!"unexplained meter transition in lane {index}"
  let next := start.charge calculated
  unless next.consumed == (← word after) && next.peak == (← word afterPeak) do
    throw "native and Lean dimension counters differ"
  return (⟨kind, shadow == 1, iterations, input⟩, cpu == 1,
    decide (next.limit < next.consumed), model, meter.set! index (some next))

/-- The frame balances are distinct from the normal memory meter. Only
successful linear-memory charges are attributed to them. -/
private structure FrameMemory where
  stack : List UInt64 := []
  mark : Option UInt64 := none
  opening : Option UInt64 := none
  refund : Option UInt64 := none
  pushed : Bool := false

private def FrameMemory.step (frames : FrameMemory) (line : String)
    (allocation : Option UInt64) : Except String FrameMemory := do
  unless frames.refund.isNone do throw "frame bypassed a pending VM refund"
  let [op, value] := line.splitOn " " | throw "malformed frame record"
  let observed ← word value
  match op with
  | "frame-grow" =>
    let some charged := allocation | throw "VM growth has no successful normal MemAlloc charge"
    unless !frames.stack.isEmpty do throw "VM memory attributed without a caller frame"
    unless observed == charged do throw "frame attributed a different MemAlloc cost"
    return { frames with stack := attributeMemory frames.stack charged }
  | "frame-mark" =>
    unless frames.mark.isNone && frames.opening.isNone &&
        observed == frameBalance frames.stack do
      throw "VM instantiation begins at a different caller memory balance"
    return { frames with mark := some observed }
  | "frame-reclaim" =>
    let some mark := frames.mark | throw "VM charge was reclaimed without instantiation"
    let (delta, restored) := reclaimMemory frames.stack mark
    unless observed == delta do throw "different VM opening memory charge"
    return { frames with stack := restored, mark := none, opening := some delta }
  | "frame-abandon" =>
    unless frames.mark == some observed && frames.opening.isNone do
      throw "failed VM instantiation did not match a parent frame mark"
    return { frames with mark := none }
  | "frame-push" =>
    let opening := frames.opening.getD 0
    unless frames.mark.isNone && observed == opening do throw "frame opened with different VM memory"
    return { frames with stack := opening :: frames.stack, opening := none, pushed := true }
  | "frame-pop" =>
    let some (top, rest) := popMemory frames.stack
      | throw "VM refund attribution has an unmatched frame pop"
    unless frames.mark.isNone && frames.opening.isNone && observed == top do
      throw "frame popped with a different outstanding VM memory balance"
    return { frames with stack := rest, refund := if top == 0 then none else some top }
  | _ => throw "unrecognized frame record"

private structure MemoryGrowth where
  bytes : UInt64
  admitted : Bool
  chargeSucceeded : Option Bool := none
  attributionExpected : Bool := false
  attributed : Bool := false

private def checkCharges (lines : List String) (checkFrames : Bool := false) :
    Except String (Nat × Nat) := do
  let mut meter : Array (Option Budget.Dimension) := #[none, none, none, none]
  let mut schedule : Array (Option Budget.CostModel) := Array.replicate (2 * 95) none
  let mut pending : List (ChargeTag × Bool × Bool) := []
  let mut frames : FrameMemory := {}
  let mut allocation : Option UInt64 := none
  let mut growth : Option MemoryGrowth := none
  let checkGrowth := checkFrames && lines.any (·.startsWith "memory-growth")
  let mut checked := 0
  let mut normalFailures := 0
  for line in lines do
    if line.startsWith "dimension " then
      let (tag, cpu, exceeded, model, next) ← checkDimension line meter
      let modelIndex := 2 * tag.kind.toNat + (if cpu then 0 else 1)
      if let some previous := schedule[modelIndex]! then
        unless previous.constant == model.constant && previous.linearScaled == model.linearScaled do
          throw "native cost schedule changed during the invocation"
      else
        schedule := schedule.set! modelIndex (some model)
      meter := next
      pending := (tag, cpu, exceeded) :: pending
      if checkFrames then
        if cpu then allocation := none
        -- Protocol 28's ScContractCostType::MemAlloc.
        else if tag.kind == 1 && tag.iterations == 1 && tag.input.isSome &&
            !tag.shadow && !exceeded then
          allocation := some (Budget.evaluate model tag.iterations tag.input)
    else if line == "reset" then
      unless pending.isEmpty && growth.isNone do throw "reset within a charge or growth request"
      meter := meter.map (·.map fun dimension => { dimension with consumed := 0, peak := 0 })
      allocation := none
    else if checkGrowth && line.startsWith "memory-growth " then
      unless pending.isEmpty && growth.isNone && frames.refund.isNone do
        throw "growth request interrupts a charge, refund or another request"
      let ["memory-growth", current, desired, maximum, hostLimit] := line.splitOn " "
        | throw "malformed VM growth request"
      let some memory := meter[1]! | throw "VM growth precedes the normal memory meter"
      let limit := remainingMemory memory
      unless limit == (← word hostLimit) do throw "VM growth uses a different remaining memory limit"
      let desired ← word desired
      let bytes := growthBytes (← word current) desired
      growth := some ⟨bytes, growthAllowed bytes desired limit (← optionalWord maximum),
        none, false, false⟩
      allocation := none
    else if checkGrowth && line.startsWith "memory-growth-end " then
      let some request := growth | throw "VM growth result has no request"
      unless pending.isEmpty && request.admitted == request.chargeSucceeded.isSome do
        throw "VM growth admission and MemAlloc charge disagree"
      let expected := if request.chargeSucceeded == some true then "Ok(true)" else "Err(OutOfBoundsGrowth)"
      unless line == "memory-growth-end " ++ expected do throw "VM growth result differs from replay"
      unless request.attributed == request.attributionExpected do
        throw "VM growth did not attribute precisely its successful normal charge"
      growth := none
      allocation := none
    else if checkFrames && line.startsWith "frame-" then
      unless pending.isEmpty do throw "frame transition within a charge"
      if checkGrowth then
        if line.startsWith "frame-grow " then
          let some request := growth | throw "frame attribution has no growth request"
          unless request.attributionExpected && !request.attributed do
            throw "unexpected or repeated VM growth attribution"
          growth := some { request with attributed := true }
        else unless growth.isNone do throw "frame transition within a growth request"
      frames ← frames.step line allocation
      allocation := none
    else if line.startsWith "refund " then
      let ["refund", amount, before, after, peak] := line.splitOn " " | throw "malformed memory refund"
      unless pending.isEmpty && growth.isNone do throw "refund within a charge or growth request"
      let some memory := meter[1]! | throw "refund precedes first normal memory charge"
      unless memory.consumed == (← word before) && memory.peak == (← word peak) do
        throw "refund starts from a different memory meter"
      let amount ← word amount
      let amount ← if checkFrames then
        match frames.refund with
        | some derived =>
          if derived == amount then pure derived else throw "refund differs from the popped frame's charges"
        | none => throw "refund has no matching memory owner"
        else pure amount
      frames := { frames with refund := none }
      let refunded := refundMemory memory amount
      unless refunded.consumed == (← word after) do throw "native and Lean memory refunds differ"
      meter := meter.set! 1 (some refunded)
    else if line.startsWith "charge " then
      let "charge" :: kind :: iterations :: inputText :: shadow :: outcome := line.splitOn " "
        | throw "malformed native charge outcome"
      let input ← optionalWord inputText
      let tag : ChargeTag := ⟨← word kind, shadow == "true", ← word iterations, input⟩
      unless shadow == "true" || shadow == "false" do throw "invalid shadow mode"
      let status := String.intercalate " " outcome
      if status == "Ok(())" then
        unless pending == [(tag, false, false), (tag, true, false)] do
          throw "successful charge does not have matching in-limit CPU and memory records"
      else if status == "Err(Error(Budget, ExceededLimit))" then
        unless pending == [(tag, true, true)] || pending == [(tag, false, true), (tag, true, false)] do
          throw "budget failure differs from the checked charge order"
        if !tag.shadow then normalFailures := normalFailures + 1
        allocation := none
      else throw s!"unsupported native charge outcome {status}"
      if let some request := growth then
        unless request.admitted && request.chargeSucceeded.isNone && tag.kind == 1 &&
            tag.iterations == 1 && tag.input == some request.bytes do
          throw "VM growth consumed a charge other than its derived MemAlloc"
        let success := status == "Ok(())"
        growth := some { request with
          chargeSucceeded := some success
          attributionExpected := success && !tag.shadow && !frames.stack.isEmpty }
      pending := []
      checked := checked + 1
  if !pending.isEmpty || !growth.isNone || checked == 0 then throw "incomplete native charge trace"
  if checkFrames && (!frames.pushed || !frames.stack.isEmpty || frames.mark.isSome ||
      frames.opening.isSome || frames.refund.isSome) then
    throw "incomplete VM frame refund trace"
  return (checked, normalFailures)

private def nibble (digit : Char) : Option Nat :=
  if '0' ≤ digit && digit ≤ '9' then some (digit.toNat - '0'.toNat)
  else if 'a' ≤ digit && digit ≤ 'f' then some (digit.toNat - 'a'.toNat + 10)
  else none

private def hexBytes : List Char → ByteArray → Option ByteArray
  | [], bytes => some bytes
  | hi :: lo :: rest, bytes => do
    let x ← nibble hi
    let y ← nibble lo
    hexBytes rest (bytes.push (UInt8.ofNat (16 * x + y)))
  | [_], _ => none

private def rawPayloads (label : String) (lines : List String) : Except String (List ByteArray) :=
  (lines.filterMap fun line =>
    match line.splitOn " " with
    | ["xdr", rowLabel, data] => if rowLabel == label then some data else none
    | _ => none).mapM fun data => do
      let some bytes := hexBytes data.toList ByteArray.empty | throw "invalid payload hex"
      return bytes

private def payloads (label : String) (lines : List String) : Except String (List RuntimeVal) := do
  (← rawPayloads label lines).mapM fun bytes =>
    (ScValDecode.decode bytes).mapError fun error => s!"invalid {label} XDR payload: {repr error}"

private def marketAsset (key : RuntimeVal) : Except String (BitVec 32 × RuntimeVal) :=
  match key with
  | .vector [.symbol tag, .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)]] =>
      if tag == "State".toUTF8 && assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 then
        .ok (hub, asset)
      else .error "unexpected storage key fields"
  | _ => .error "unexpected storage key shape"

private structure Leg where
  key : RuntimeVal
  previous : RuntimeVal
  written : RuntimeVal
  snapshot : RuntimeVal
  mutation : RuntimeVal

private def checkLeg (lines : List String) (argument : Option RuntimeVal := none) :
    Except String Leg := do
  let [writtenKey] ← payloads "write-key" lines | throw "expected a single write per leg"
  let [written] ← payloads "write-value" lines | throw "expected one state payload per leg"
  let (hub, asset) ← marketAsset writtenKey
  let key : Key := ⟨⟨hub⟩, 0⟩
  let address := fun _ : Nat => asset
  let addressId := fun value => if value == asset then some 0 else none
  let keys ← payloads "read-key" lines
  let values ← payloads "read-value" lines
  unless keys.length == values.length do throw "unpaired reads"
  let rows := keys.zip values
  let some previous := (rows.find? fun pair => pair.1 == writtenKey).map Prod.snd
    | throw "missing read of written key"
  let context : GuestLedger.StorageContext := {
    currentContract := 0
    footprint := fun _ => some .readWrite
    temporaryMinLiveUntil := 0
    persistentMinLiveUntil := 0 }
  let store : GuestLedger.Store := fun slot =>
    (rows.find? fun pair => pair.1 == slot.key).map fun pair => ⟨pair.2, none⟩
  let [timestamp] := lines.filterMap (fun line =>
      match line.splitOn " " with
      | ["timestamp", timestamp] => some timestamp
      | _ => none) | throw "expected one observed timestamp per leg"
  let env := ledgerEnv context store (BitVec.ofNat 64 (← word timestamp).toNat) address addressId
  -- Older native fixtures use a fixed input. Signed invocations provide the
  -- SDK value that was included in the authorization preimage.
  let fixture : Entry := ⟨⟨⟨0#i128⟩, 10000000000#i128, key⟩⟩
  let some entry := decodeEntry addressId (argument.getD (entryVal address fixture))
    | throw "native supply argument does not decode"
  unless entry.action.hub_asset.hub_id.bv == hub do
    throw "native supply argument and write refer to different markets"
  let .ok (mutation, snapshot) := (pool_aeneas.ops.supply.apply env entry).match
    | throw "Aeneas rejected the captured market and receipt"
  let .ok cache := (pool_aeneas.ops.synced_market env key).match
    | throw "Aeneas could not synchronize the captured market"
  let .ok minted := (pool_aeneas.market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount).match
    | throw "Aeneas could not calculate captured supply shares"
  let .ok raised := (pool_aeneas.market_cache.shares.Cache.mint_supply cache minted).match
    | throw "Aeneas could not update captured supply shares"
  let .ok committed := (pool_aeneas.market_cache.cash.Cache.credit_cash raised entry.action.amount).match
    | throw "Aeneas could not credit captured cash"
  unless written == stateVal (PoolAeneas.Proofs.supplyWritePayload committed) &&
      mutation.actual_amount == entry.action.amount do
    throw "native state and extracted accounting differ"
  return ⟨writtenKey, previous, written, snapshotVal address snapshot, mutationVal mutation⟩

private def legSections (lines : List String) : List (List String) :=
  let (full, _) := lines.foldl (fun (complete, pending) line =>
    let next := line :: pending
    if line.startsWith "xdr write-value " then (next.reverse :: complete, [])
    else (complete, next)) (([] : List (List String)), ([] : List String))
  full.reverse

private def checkAccepted (lines : List String) : Except String Unit := do
  let [leg] := legSections lines | throw "expected a single accepted leg"
  let checked ← checkLeg leg
  let events ← payloads "event-data" lines
  unless !events.isEmpty && events.all (· == .vector [checked.snapshot]) do
    throw "native event data and extracted accounting differ"
  let topics ← payloads "event-topic" lines
  unless topics == (events.flatMap fun _ => batchTopics) do
    throw "native event topics differ"

private def checkRejected (lines : List String) : Except String Unit := do
  let [first, second] := legSections lines | throw "expected two speculative legs"
  let first ← checkLeg first
  let second ← checkLeg second
  unless first.key == second.key && first.written == second.previous do
    throw "duplicate leg did not read the first leg's write"
  unless (← payloads "event-data" lines).isEmpty do throw "rejected native batch published an event"
  unless lines.any (· == "host TraceEvent::EnvCall(\"fail_with_error\", [Error(Contract, #16)])") do
    throw "expected the native duplicate-market contract error"
private def traceSection (label : String) (lines : List String) : List String :=
  ((lines.dropWhile (· != "begin " ++ label)).drop 1).takeWhile (· != "end " ++ label)

private def observedNonce (lines : List String) : Except String (String × String) := do
  let [["nonce", nonce, status]] := (lines.filter (·.startsWith "nonce ")).map (·.splitOn " ")
    | throw "expected one final-ledger nonce observation"
  return (nonce, status)

private def checkNonceWrite (lines : List String) (observed : String × String)
    (committed : Bool) : Except String String := do
  let [["nonce-put", written, expiration]] := (lines.filter (·.startsWith "nonce-put ")).map (·.splitOn " ")
    | throw "expected one successful Host nonce write"
  let liveUntil ← word expiration
  unless written == observed.1 && 0 < liveUntil && liveUntil.toNat < 2 ^ 32 &&
      observed.2 == (if committed then expiration else "absent") do
    throw "nonce write and final ledger observation disagree"
  return expiration

private def checkSignedMeter (lines : List String) (exhausted : Bool := false) :
    Except String (Nat × Nat) := do
  let (charges, failures) ← checkCharges lines true
  let signatureCharge := "charge 10 1 Some(32) false Ok(())"
  let refunds ← (lines.filter (·.startsWith "refund ")).mapM fun line => do
    let ["refund", amount, _, _, _] := line.splitOn " " | throw "malformed refund"
    word amount
  unless (failures != 0) == exhausted && (lines.filter (· == signatureCharge)).length == 1 &&
      refunds.any (· > 0) do
    throw "expected one Ed25519 verification charge and a nonzero VM memory refund"
  let beforeSignature := lines.takeWhile (· != signatureCharge)
  unless !beforeSignature.any (·.startsWith "nonce-put ") do
    throw "nonce write precedes Ed25519 verification"
  return (charges, (refunds.filter (· > 0)).length)

private def checkLinkedClassicAccount (lines : List String) :
    Except String (ByteArray × SacClassic.Account) := do
  let [.address owner] ← payloads "signed-owner" lines | throw "missing signed classic owner"
  let marker := "xdr classic-account-clone "
  let line :: after := lines.dropWhile (fun line => !line.startsWith marker)
    | throw "missing native classic AccountEntry"
  let some bytes := hexBytes (line.drop marker.length).toString.toList ByteArray.empty
    | throw "invalid classic AccountEntry trace hex"
  let row ← NativeSupplyClassic.decode bytes |>.mapError (fun _ => "invalid classic AccountEntry XDR")
  unless row.id == owner do throw "classic AccountEntry differs from authorizing signer"
  let charges := after.takeWhile (· != "classic-account-clone-end") |>.filter (·.startsWith "charge ")
  let expected := (NativeSupplyClassic.cloneCharges row).map fun (kind, bytes) =>
    s!"charge {kind.val} 1 Some({bytes}) false Ok(())"
  unless after.contains "classic-account-clone-end" && charges == expected do
    throw "native classic account clone charges differ from decoded row"
  return (bytes, row.value)

private def checkAuthorizationPayloadCharges (lines : List String) (network : ContractId.NetworkId)
    (credential : SignedAuthorization.AddressCredential) (root : AuthPayload.Invocation) :
    Except String Unit := do
  let domain := credential.domain
  let some chunks := MeteredAuthPayload.writes domain root | throw "unmodeled authorization payload writes"
  let preimage ← (AuthPayload.preimage network domain credential.nonce credential.expiration root).mapError
    fun _ => "invalid authorization payload preimage"
  unless chunks.sum == preimage.size do throw "authorization writes have the wrong total size"
  let some conversion := MeteredAuthPayload.preparationCharges domain root
    | throw "unmodeled authorization conversion charges"
  let isDigest := fun line : String => line.startsWith "auth-digest "
  let before := lines.dropWhile (· != "auth-payload-begin") |>.takeWhile (fun line => !isDigest line)
    |>.filter (·.startsWith "charge ")
  let after := lines.dropWhile (fun line => !isDigest line) |>.filter (·.startsWith "charge ")
  let charge := fun (kind bytes : Nat) => s!"charge {kind} 1 Some({bytes}) false Ok(())"
  let hash := charge 8 preimage.size
  let writes := chunks.map (charge 6)
  let prep := conversion.map fun (kind, input) =>
    match input with
    | none => s!"charge {kind.val} 1 None false Ok(())"
    | some size => charge kind.val size
  unless before == prep ++ writes ++ [hash] &&
      after.take MeteredAuthPayload.digestObjectCharges.length ==
        MeteredAuthPayload.digestObjectCharges.map (fun (kind, bytes) => charge kind.val bytes) do
    throw "native authorization serialization, hash, or digest-object charges differ"

open NativeStorageProtocol28.NativeStorageHas in
private def checkLinkedControllerMeteredNonce (config : SignedAuthorization.Context)
    (invocation : Auth.Invocation RuntimeVal) (grant : SignedAuthorization.Grant)
    (owner : BitVec 256) (accountRow : ByteArray × SacClassic.Account)
    (nonce : AuthNonce.Key) (ttl maxTtl minTtl : UInt32) :
    Except String Unit := do
  let controller : GuestLedger.Context :=
    { storage := ⟨invocation.contract, fun _ => none, 0, 0⟩
      time := config.time
      source := 0
      classic := some { footprint := fun _ => some .readOnly }
      signedAuthorization := some config }
  let key := NativeSupplyNonce.nativeNonceKey nonce
  let accountKey := NativeSupplyClassic.accountKey owner
  let admission : StorageAdmission.Admitted :=
    ⟨#[(accountKey, false), (key, true)], #[(accountKey, some (accountRow.1, none)), (key, none)], []⟩
  let emptyReader := fun _ _ budget => (.error Bridge.internalError, budget)
  let pool : NativePoolSupplyAccounting.Context :=
    { ledger := controller
      info := ⟨28, config.time.sequence.toBitVec, 0, config.network, maxTtl.toBitVec⟩
      address := fun _ => .void
      addressId := fun _ => none
      costs := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨0, 0⟩⟩
      storageEffects := ⟨emptyReader, fun _ => pure ()⟩
      admission
      maxEntryTtl := ⟨maxTtl.toBitVec⟩
      depth := 100
      compareRemaining := fun _ _ budget => (.error Bridge.internalError, budget)
      contract := Aeneas.Std.Array.from (List.replicate 32 (⟨0⟩ : U8)) (by decide)
      conversions := ⟨fun _ _ budget => (.ok (), budget), fun _ _ budget => (.ok (), budget)⟩ }
  let signed ← (SignedAuthorization.State.start 0 [grant] (NativeSupplyNonce.projectNonceState admission)
    () invocation).mapError fun error => s!"could not start the metered Controller authorization: {repr error}"
  let state : GuestLedger.State :=
    { store := fun _ => none
      auth := SourceAccountAuth.State.ofGrants 0 []
      objects := #[]
      contractTtl := fun _ => none
      events := #[]
      prngBase := none
      prngFrame := none
      classic := { accounts := fun who => if who == owner then some accountRow.2 else none }
      signedAuthorization := some signed }
  let dim : Budget.Dimension := ⟨1000, 0, 0⟩
  let start : Budget.Meter := { normal := ⟨dim, dim⟩, shadowCpu := ⟨1000, 0⟩, shadowMemory := ⟨1000, 0⟩ }
  let authenticate := fun admitted =>
    let load := NativeSupplyClassic.loadCold pool.costs
      (ScValCompare.compareLedger pool.costs pool.depth pool.compareRemaining) admitted
    NativeControllerSupply.sdkSupplyAuthorizeWithClassicMeter controller { pool with admission := admitted }
      ⟨minTtl.toBitVec⟩ (fun _ => load) state (.account owner)
  let action := authenticate admission
  let (.ok authorized, reached) := action.run start | throw "metered Controller authorization rejected the native credential"
  let observed := authorized.signedAuthorization.bind fun signed =>
    (signed.nonces (config.nonceContext.slot .temporary nonce)).bind (·.liveUntilLedger)
  unless observed == some ttl && reached.normal.cpu.consumed > 0 do
    throw "metered Controller authorization did not consume the native nonce"
  let slot := config.nonceContext.slot .temporary nonce
  if (NativeControllerSupply.publishSupplyNonce admission admission.ledger slot authorized).isOk then
    throw "nonce publication accepted the original empty row as a write receipt"
  let missing := { admission with ledger := admission.ledger.set! 0 (accountKey, none) }
  match (authenticate missing).run start with
  | (.error (.boundary (.hostError 9 6)), charged) =>
    unless charged.normal.cpu.consumed < reached.normal.cpu.consumed do
      throw "missing classic account did not stop authorization early"
  | _ => throw "metered authorization accepted a missing classic account"
  let exhausted := { start with normal := { start.normal with cpu := ⟨0, 0, 0⟩ } }
  match action.run exhausted with
  | (.error (.boundary (.hostError 7 5)), reached) =>
    unless reached.normal.cpu.consumed == 1 do throw "authorization budget failure retained the wrong meter"
  | _ => throw "metered Controller authorization passed a depleted budget"

private def checkSignedAuthorization (lines : List String) (startTtl : Option UInt32)
    (outcome : Except SorobanLean.Wasm.Trap (Option UInt32))
    (linkedController : Bool := false) : Except String Unit := do
  let [["credential", nonceText, expirationText, sequenceText, maxTtlText, minTtlText]] :=
    (lines.filter (·.startsWith "credential ")).map (·.splitOn " ")
    | throw "missing signed credential metadata"
  unless (← observedNonce lines).1 == nonceText do
    throw "ledger observation is for a different nonce"
  let nonce ← word nonceText
  let expiration ← word expirationText
  let sequence ← word sequenceText
  let maxTtl ← word maxTtlText
  let minTtl ← word minTtlText
  let maxLive := sequence.toNat + (maxTtl.toNat - 1)
  let minLive := sequence.toNat + (minTtl.toNat - 1)
  unless expiration.toNat < 2 ^ 32 && maxLive < 2 ^ 32 && minLive ≤ maxLive do
    throw "invalid authorization ledger bounds"
  let (contract, arguments, transfer) ←
    if linkedController then do
      let [.vector arguments] ← payloads "controller-arguments" lines | throw "missing Controller arguments"
      let [.contractAddress contract] ← payloads "controller-contract" lines | throw "missing Controller address"
      let [.contractAddress token] ← payloads "token-contract" lines | throw "missing token address"
      let [.vector transferArgs] ← payloads "transfer-arguments" lines | throw "missing signed transfer"
      pure (contract, arguments, some (token, transferArgs))
    else do
      let [argument] ← payloads "batch-argument" lines | throw "missing signed arguments"
      let [.contractAddress contract] ← payloads "signed-contract" lines | throw "missing signed contract"
      pure (contract, [argument], none)
  let [.address owner] ← payloads "signed-owner" lines | throw "missing signed owner"
  if linkedController && arguments.head? != some (.address owner) then
    throw "the Controller payer differs from the credential signer"
  let [.bytes network] ← payloads "network" lines | throw "missing network id"
  let [signature] ← payloads "signatures" lines | throw "missing classic-account signature"
  let [["auth-digest", digestHex]] := (lines.filter (·.startsWith "auth-digest ")).map (·.splitOn " ")
    | throw "missing native signature payload"
  let some digest := hexBytes digestHex.toList ByteArray.empty | throw "invalid auth digest hex"
  let networkBytes : ContractId.NetworkId ←
    if width : network.data.size = 32 then pure ⟨network.data, width⟩
    else throw "invalid network id size"
  let signer := StrKey.Address.account owner
  let nonceKey : AuthNonce.Key := ⟨signer, BitVec.ofNat 64 nonce.toNat⟩
  let nonceContext : AuthNonce.Context :=
    ⟨(), fun _ => some .readWrite, UInt32.ofNat minLive, 0⟩
  let config : SignedAuthorization.Context :=
    ⟨networkBytes, ⟨UInt32.ofNat sequence.toNat, UInt32.ofNat maxLive⟩, nonceContext⟩
  let slot := nonceContext.slot .temporary nonceKey
  let before : AuthNonce.State := fun key => if key == slot then startTtl.map (⟨(), some ·⟩) else none
  let credentials : SignedAuthorization.AddressCredential :=
    ⟨signer, .legacy, nonceKey.nonce, UInt32.ofNat expiration.toNat, signature, none⟩
  let children := transfer.toList.map fun (token, args) =>
    AuthPayload.Invocation.node (.contract (.contract token) "transfer".toUTF8 args) []
  let root : AuthPayload.Invocation := .node (.contract (.contract contract) "supply".toUTF8 arguments) children
  checkAuthorizationPayloadCharges lines networkBytes credentials root
  let grant : SignedAuthorization.Grant := ⟨.address credentials, root⟩
  let state ← (SignedAuthorization.State.start 0 [grant] before () ⟨contract, "supply", arguments⟩)
    |>.mapError (fun error => s!"could not start signed frame: {repr error}")
  let accountObservation ← if linkedController then some <$> checkLinkedClassicAccount lines else pure none
  let account := (accountObservation.map Prod.snd).getD { balance := 0, masterWeight := 1, mediumThreshold := 1 }
  let accounts : SacClassic.State :=
    { accounts := fun who => if who == owner then some account else none }
  let authenticate : SignedAuthorization.Authenticate Unit := fun pending request => do
    unless request.payload == digest do throw SignedAuthorization.internalError
    ClassicAccountAuth.check { footprint := fun _ => some .readOnly }
      accounts owner request.payload request.signature
    return pending
  let checked := SignedAuthorization.authorize config authenticate state signer .current
  let actual := checked.map fun after => (after.nonces slot).bind (·.liveUntilLedger)
  unless actual == outcome do
    throw s!"signature or nonce result differs from the native invocation: {repr actual}"

  if linkedController then
    let .ok (some ttl) := outcome | throw "expected a valid linked Controller signer"
    let some row := accountObservation | throw "missing linked account row"
    checkLinkedControllerMeteredNonce config ⟨contract, "supply", arguments⟩ grant owner row nonceKey ttl
      (UInt32.ofNat maxTtl.toNat) (UInt32.ofNat minTtl.toNat)

  if let some (token, args) := transfer then
    let .ok authorized := checked | throw "the linked controller credential failed"
    let transferFrame := authorized.pushFrame ⟨token, "transfer", args⟩
    let .ok afterTransfer := SignedAuthorization.authorize config
      (fun _ _ => .error SignedAuthorization.internalError) transferFrame signer .current
      | throw "token transfer did not reuse the verified Controller grant"
    unless (afterTransfer.nonces slot).bind (·.liveUntilLedger) == ((authorized.nonces slot).bind (·.liveUntilLedger)) do
      throw "token transfer changed the Controller nonce"

private def checkAcceptedBatch (lines : List String) : Except String (List Leg) := do
  let [.vector inputs] ← payloads "batch-argument" lines | throw "missing accepted argument"
  let legs := legSections lines
  unless inputs.length == legs.length && !legs.isEmpty do
    throw "native argument count and write count differ"
  let checked ← (legs.zip inputs).mapM fun (leg, input) => checkLeg leg input
  unless (checked.map (·.key)).eraseDups.length == checked.length do
    throw "accepted batch repeats a market"
  unless (← payloads "batch-return" lines) == [.vector (checked.map (·.mutation))] do
    throw "native SDK return differs from Aeneas"
  let events ← payloads "event-data" lines
  unless !events.isEmpty && events.all (· == .vector (checked.map (·.snapshot))) &&
      (← payloads "event-topic" lines) == events.flatMap (fun _ => batchTopics) do
    throw "native SDK event differs from Aeneas"
  return checked

private def checkSignedDenial (label error : String) (observed : String × String)
    (lines : List String) : Except String (Nat × Nat) := do
  let counts ← checkSignedMeter lines
  let errorPrefix := "host TraceEvent::EnvRet(\"require_auth\", Err(HostError: Error(Auth, " ++ error ++ ")"
  let afterSignature := (lines.dropWhile (· != "charge 10 1 Some(32) false Ok(())")).drop 1
  unless afterSignature.any (·.startsWith errorPrefix) &&
      !lines.any (·.startsWith "nonce-put ") && (← observedNonce lines) == observed &&
      (legSections lines).isEmpty && (← payloads "event-data" lines).isEmpty do
    throw s!"{label}: expected exact auth denial without a nonce or accounting write"
  return counts

private def checkSignedExhaustion (lines : List String) (rolledBack : String × String)
    (ttl : UInt32) (committed : List Leg) : Except String (Nat × Nat) := do
  let counts ← checkSignedMeter lines true
  unless (← observedNonce lines) == rolledBack do throw "budget failure left a nonce behind"
  let expiration ← checkNonceWrite lines rolledBack false
  unless (← word expiration).toNat == ttl.toNat do throw "unexpected TTL for the rolled-back nonce"
  checkSignedAuthorization lines none (.ok (some ttl))
  let [.vector (input :: _)] ← payloads "batch-argument" lines
    | throw "missing argument before budget failure"
  let [leg] := legSections lines | throw "expected one speculative market write before budget failure"
  let first ← checkLeg leg input
  unless committed.any (fun next =>
      next.key == first.key && next.previous == first.previous && next.written == first.written) &&
      (← payloads "event-data" lines).isEmpty do
    throw "budget failure changed the initial market or published the batch"
  return counts

private def checkSigned (lines : List String) : Except String (List (String × Nat × Nat)) := do
  let accepted := traceSection "signed-accepted" lines
  let rejected := traceSection "signed-rejected" lines
  let (okCharges, okRefunds) ← checkSignedMeter accepted
  let (errorCharges, errorRefunds) ← checkSignedMeter rejected
  let committed ← observedNonce accepted
  let rolledBack ← observedNonce rejected
  let committedTtl ← checkNonceWrite accepted committed true
  let rolledBackTtl ← checkNonceWrite rejected rolledBack false
  unless committed.1 == rolledBack.1 && committedTtl == rolledBackTtl do
    throw "the fixtures did not exercise the same nonce and TTL"
  let ttl := UInt32.ofNat (← word committedTtl).toNat
  checkSignedAuthorization accepted none (.ok (some ttl))
  checkSignedAuthorization rejected none (.ok (some ttl))
  checkSignedAuthorization (traceSection "signed-replayed" lines) (some ttl) (.error AuthNonce.existingNonce)
  checkSignedAuthorization (traceSection "signed-expired" lines) none (.error AuthNonce.invalidExpiration)
  checkSignedAuthorization (traceSection "signed-bad-signature" lines) none (.error SignedAuthorization.invalidAction)
  let checked ← checkAcceptedBatch accepted
  let (budgetCharges, budgetRefunds) ←
    checkSignedExhaustion (traceSection "signed-exhausted" lines) rolledBack ttl checked
  let [.vector [firstInput, secondInput]] ← payloads "batch-argument" rejected
    | throw "missing rejected arguments"
  let [first, second] := legSections rejected | throw "expected two speculative market writes"
  let first ← checkLeg first firstInput
  let second ← checkLeg second secondInput
  let some committedLeg := checked.find? (·.key == first.key)
    | throw "accepted batch did not include the rolled-back market"
  unless committedLeg.previous == first.previous && first.key == second.key &&
      first.written == second.previous do
    throw "ledger reads disagree with the committed and speculative history"
  unless (← payloads "event-data" rejected).isEmpty &&
      rejected.any (· == "host TraceEvent::EnvCall(\"fail_with_error\", [Error(Contract, #16)])") do
    throw "expected duplicate-market error 16 without a batch event"
  let denied ← [
      ("signed-replayed", "ExistingValue", committed),
      ("signed-expired", "InvalidInput", rolledBack),
      ("signed-bad-signature", "InvalidAction", rolledBack)].mapM
    fun (label, error, nonce) => do
      let (charges, refunds) ← checkSignedDenial label error nonce (traceSection label lines)
      return (label, charges, refunds)
  return [("signed-accepted", okCharges, okRefunds), ("signed-rejected", errorCharges, errorRefunds),
    ("signed-exhausted", budgetCharges, budgetRefunds)] ++ denied

private def isContractCall (method line : String) : Bool :=
  line.startsWith "host TraceEvent::EnvCall(\"call\"" &&
    (line.splitOn ("Symbol(" ++ method ++ ")")).length > 1

private def linkedPoolCall (lines : List String) : List String :=
  lines.dropWhile (fun line => !isContractCall "supply" line)

private def isCallReturn (line : String) : Bool :=
  line.startsWith "host TraceEvent::EnvRet(\"call\""

private def linkedControllerWriteback (lines : List String) : List String :=
  ((linkedPoolCall lines).dropWhile fun line => !isCallReturn line).drop 1

private def receiptBalance (line : String) : Except String Int := do
  let ["sac-balance", amount] := line.splitOn " " | throw "missing SAC balance observation"
  let some parsed := amount.toInt? | throw "invalid SAC balance observation"
  return parsed

private def marketCacheReads (lines : List String) : Except String (List (RuntimeVal × Bool × Nat)) := do
  let mut pending : Option (RuntimeVal × Bool × Nat) := none
  let mut reads := []
  for line in lines do
    let cold := line.startsWith "xdr cold-read-key "
    if cold || line.startsWith "xdr warm-read-key " then
      unless pending.isNone do throw "nested lazy read"
      let [key] ← payloads (if cold then "cold-read-key" else "warm-read-key") [line]
        | throw "missing lazy read key"
      pending := some (key, cold, 0)
    else if line == "lazy-read-decoded" then
      let some read := pending | throw "lazy read completed without a key"
      reads := read :: reads
      pending := none
    else if line.startsWith "charge 7 " then
      pending := pending.map fun (key, cold, count) => (key, cold, count + 1)
  unless pending.isNone do throw "incomplete lazy read"
  return reads.reverse

private def batchEventCall (line : String) : Bool :=
  line.startsWith "host TraceEvent::EnvCall(\"contract_event\","

private def batchAppendCharges : List String :=
  NativeSupplyBudget.contractEventAppendCharges.filterMap fun op =>
    match op with
    | .charge kind iterations input =>
      let tag := input.map (fun size => s!"Some({size})") |>.getD "None"
      some s!"charge {kind.val} {iterations} {tag} false Ok(())"
    | _ => none

private def recordedBatchAppendCharges (frame : List String) : List String :=
  let event := (frame.dropWhile fun line => !batchEventCall line).takeWhile fun line =>
    !line.startsWith "host TraceEvent::EnvRet(\"contract_event\","
  let charges := event.filter fun line => line.startsWith "charge " && (line.splitOn " false ").length == 2
  charges.drop (charges.length - batchAppendCharges.length)

private def conversionChargeRows
    (charges : List NativeControllerStorage.ConversionCharge) : List String :=
  charges.map fun (kind, input) =>
    let tag := input.map (fun size => s!"Some({size})") |>.getD "None"
    s!"charge {kind.val} 1 {tag} false Ok(())"

private def normalChargeRows (lines : List String) : List String :=
  lines.filter fun line => line.startsWith "charge " && (line.splitOn " false ").length == 2

private def checkControllerWriteConversions (lines : List String) (replacing : Bool := false) : Except String Unit := do
  let put := "host TraceEvent::EnvCall(\"put_contract_data\","
  let writes := (lines.foldl (fun (complete, running) line =>
    if line.startsWith put then (complete, [line])
    else if running.isEmpty then (complete, [])
    else if line == "host TraceEvent::EnvRet(\"put_contract_data\", Ok(Void))" then
      (running.reverse :: complete, [])
    else (complete, line :: running)) (([] : List (List String)), ([] : List String))).1.reverse
  unless writes.length == 3 do throw "expected three Controller writes with conversion observations"
  let kind := if replacing then "write" else "insert"
  let start := if replacing then "replacement-conversion-begin" else "fresh-conversion-begin"
  for frame in writes do
    let [key] ← payloads (kind ++ "-key") frame | throw "missing converted Controller key"
    let [value] ← payloads (kind ++ "-value") frame | throw "missing converted Controller value"
    let expected := if replacing then NativeControllerStorage.fromHostCharges 100 value
      else NativeControllerStorage.freshEntryCharges 100 key value
    let some charges := expected | throw "unsupported Controller write value"
    let region := (frame.dropWhile (· != start))
      |>.takeWhile (fun line => !line.startsWith ("xdr " ++ kind ++ "-key "))
    unless frame.count start == 1 && normalChargeRows region == conversionChargeRows charges do
      throw "Controller write conversion differs from the native charges"

private def checkControllerWritebackKeys (lines : List String) (accountId : U64)
    (keys : List RuntimeVal) (grantPresent : Bool := false) : Except String Unit := do
  let [first, second, supply] := keys | throw "missing two usage keys and the supply map key"
  let writeback := (lines.dropWhile (fun line => !line.startsWith "host TraceEvent::EnvCall(\"put_contract_data\","))
    |>.takeWhile (fun line => !batchEventCall line)
  let operation := fun line : String =>
    if line.startsWith "host TraceEvent::EnvCall(\"put_contract_data\"," then some "put"
    else if line.startsWith "host TraceEvent::EnvCall(\"has_contract_data\"," then some "has"
    else if line.startsWith "host TraceEvent::EnvCall(\"extend_contract_data_ttl\"," then
      if line.endsWith "Persistent, U32(518400), U32(3110400)])" then some "extend-usage"
      else if line.endsWith "Persistent, U32(518400), U32(2073600)])" then some "extend-account"
      else some "unexpected-ttl"
    else none
  let metadataKey := ControllerSupplyHost.accountKey "AccountMeta" accountId
  let grantKey := ControllerSupplyHost.accountKey "Delegates" accountId
  let expected := [
    ("put", first), ("extend-usage", first), ("put", second), ("extend-usage", second),
    ("put", supply), ("has", metadataKey), ("extend-account", metadataKey), ("has", supply), ("extend-account", supply),
    ("has", ControllerSupplyHost.borrowPositionsKey accountId),
    ("has", grantKey)] ++ (if grantPresent then [("extend-account", grantKey)] else [])
  let methods := writeback.filterMap operation
  let converted ← payloads "converted-storage-key" writeback
  unless methods == expected.map Prod.fst && converted == expected.map Prod.snd do
    throw "the Controller writeback does not use the expected usage and account TTL keys"
  let regions := (writeback.foldl (fun (complete, running) line =>
    if line == "storage-key-begin" then (complete, [line])
    else if running.isEmpty then (complete, [])
    else if line == "storage-key-ready" then (running.reverse :: complete, [])
    else (complete, line :: running)) (([] : List (List String)), ([] : List String))).1.reverse
  unless regions.length == converted.length do throw "missing Controller storage-key conversion regions"
  for (key, region) in converted.zip regions do
    let some charges := NativeControllerStorage.storageKeyCharges 100 key
      | throw "unsupported Controller storage key"
    unless normalChargeRows region ==
        conversionChargeRows (charges ++ [(NativeStorageProtocol28.NativeStorageHas.KeyAllocationMir.kind,
          NativeStorageProtocol28.NativeStorageHas.KeyAllocationMir.input)]) do
      throw "Controller storage-key conversion charges disagree with the typed key"

private def checkLinkedIsolation (lines : List String) : Except String (Nat × Nat) := do
  let (charges, failures) ← checkCharges lines true
  unless failures == 0 do throw "unexpected exhaustion in the isolation fixture"
  let [.vector [payer, .u64 0, .u32 spoke, .vector payments]] ← payloads "controller-arguments" lines
    | throw "expected a new-account Controller request"
  unless payments.length == 2 do throw "expected two distinct payments"
  let methods := ["get_sync_data", "balance", "transfer", "supply"]
  let dispatches := lines.filterMap fun line =>
    match line.splitOn " " with | ["dispatch", method] => some method | _ => none
  let contracts ← payloads "dispatch-contract" lines
  unless contracts.length == dispatches.length && dispatches.head? == some "supply" do
    throw "missing native Controller dispatch or call target"
  let calls := ((dispatches.zip contracts).drop 1).filter (fun (method, _) => methods.contains method)
  unless calls.map Prod.fst == ["get_sync_data", "get_sync_data", "balance", "transfer", "balance",
      "balance", "transfer", "balance", "supply"] do
    throw "expected both isolation calls before funding and Pool Supply"
  let beforePool := lines.takeWhile (fun line => !isContractCall "supply" line)
  let balances := beforePool.filter (·.startsWith "sac-balance ")
  let [preFirst, postFirst, preSecond, postSecond] ← balances.mapM receiptBalance
    | throw "expected two pairs of measured SAC balances"
  let pool := (linkedPoolCall lines).takeWhile (fun line => !isCallReturn line)
  unless (pool.filter batchEventCall).length == 1 &&
      recordedBatchAppendCharges pool == batchAppendCharges do
    throw "the native Pool batch event append differs from the modeled Host charges"
  let controller := linkedControllerWriteback lines
  unless (controller.filter batchEventCall).length == 1 &&
      recordedBatchAppendCharges controller == batchAppendCharges do
    throw "the native Controller batch event append differs from the modeled Host charges"
  let sections := legSections pool
  unless sections.length == payments.length do throw "expected both Pool market state writes"
  let mut expectedReads : List RuntimeVal := []
  let mut snapshots : List RuntimeVal := []
  let mut assets : List RuntimeVal := []
  let mut deltas : List (List RuntimeVal) := []
  for ((payment, received), rows) in (payments.zip [postFirst - preFirst, postSecond - preSecond]).zip sections do
    let .vector [market, .int128 .signed request] := payment | throw "unexpected payment shape"
    let .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)] := market
      | throw "unexpected market key"
    unless assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 &&
        0 < received && received == request.toInt do
      throw "measured receipt differs from the requested classic-asset transfer"
    let entry : Entry := ⟨⟨⟨0#i128⟩, ⟨BitVec.ofInt 128 received⟩, ⟨⟨hub⟩, 0⟩⟩⟩
    let checked ← checkLeg rows (entryVal (fun _ => asset) entry)
    let some mutation := decodeMutation checked.mutation | throw "invalid extracted Pool mutation"
    let state := RuntimeVal.vector [.symbol "State".toUTF8, market]
    unless checked.key == state do throw "Pool wrote the wrong market"
    expectedReads := expectedReads ++ [.vector [.symbol "Params".toUTF8, market], state]
    snapshots := snapshots ++ [checked.snapshot]
    assets := assets ++ [asset]
    deltas := deltas ++ [[.u32 0, .u32 hub, asset, .int128 .signed mutation.position.scaled_amount.bv,
      .int128 .signed mutation.market_index.supply_index.bv, .int128 .signed mutation.actual_amount.bv]]
  unless expectedReads.Nodup do throw "expected distinct market storage keys"
  let [first, second] := assets | throw "expected two assets"
  let some (_, .contractAddress poolId) := calls.getLast? | throw "missing Pool target"
  let poolAddress := RuntimeVal.contractAddress poolId
  unless calls.map Prod.snd == [poolAddress, poolAddress, first, first, first,
      second, second, second, poolAddress] do
    throw "isolation and funding did not dispatch to the expected contracts"
  let isolation := beforePool.dropWhile (· != "dispatch get_sync_data")
  let isolation := isolation.takeWhile (· != "dispatch balance")
  let storageMethods := ["get_contract_data", "extend_contract_data_ttl", "put_contract_data"]
  let storageCalls := fun (rows : List String) => rows.filterMap fun row =>
    storageMethods.find? (fun method => row.startsWith ("host TraceEvent::EnvCall(\"" ++ method ++ "\""))
  let sync := ["get_contract_data", "get_contract_data",
    "extend_contract_data_ttl", "extend_contract_data_ttl"]
  let leg := sync ++ ["put_contract_data"]
  let firstSync := isolation.takeWhile (fun line => !isCallReturn line)
  let secondSync := ((isolation.drop firstSync.length).dropWhile (· != "dispatch get_sync_data"))
    |>.takeWhile (fun line => !isCallReturn line)
  unless storageCalls firstSync == sync && storageCalls secondSync == sync &&
      storageCalls pool == ["get_contract_data"] ++ leg ++ leg do
    throw "native reads, TTL renewals, and Pool writes are out of order"
  let relevant := fun (reads : List (RuntimeVal × Bool × Nat)) =>
    reads.filter (fun (key, _, _) => expectedReads.contains key)
  unless relevant (← marketCacheReads isolation) == expectedReads.map (·, true, 1) do
    throw "isolation did not charge one ValDeser per market row in order"
  let [paramsFirst, stateFirst, paramsSecond, stateSecond] := expectedReads
    | throw "expected two market read pairs"
  let warm := [paramsFirst, stateFirst, stateFirst, paramsSecond, stateSecond, stateSecond]
  unless relevant (← marketCacheReads pool) == warm.map (·, false, 0) do
    throw "Pool Supply did not reuse the decoded rows for reads and write preparation"
  let events ← payloads "event-data" lines
  unless events.contains (.vector snapshots) do
    throw "the native Pool batch event differs from extracted accounting"
  let [.u64 accountId] ← payloads "controller-return" lines | throw "missing returned Controller account ID"
  let positions := events.filterMap fun event =>
    match event with
    | .vector [.u64 id, .vector [owner, .u32 actualSpoke, .u32 0], .vector supplied, .vector []] =>
      if id == accountId && owner == payer && actualSpoke == spoke then some supplied else none
    | _ => none
  let [positions] := positions | throw "expected a single Controller Supply batch for the returned account"
  let actual ← positions.mapM fun leg =>
    match leg with
    | .vector (kind :: hub :: asset :: shares :: index :: receipt :: [.u32 _, .u32 _, .u32 _, .u32 _]) =>
      .ok [kind, hub, asset, shares, index, receipt]
    | _ => throw "invalid Controller Supply event leg"
  unless actual == deltas do throw "Controller event does not match the ordered Pool mutations"
  if controller.contains "fresh-conversion-begin" then
    checkControllerWriteConversions controller
  let writtenKeys ← payloads "insert-key" controller
  let writtenValues ← payloads "insert-value" controller
  if controller.any (·.startsWith "xdr converted-storage-key ") then
    checkControllerWritebackKeys controller ⟨accountId⟩ writtenKeys
  if !writtenKeys.isEmpty || !writtenValues.isEmpty then
    let expected ← positions.mapM fun leg =>
      match leg with
      | .vector [_, .u32 hub, asset, .int128 .signed shares, _, _, .u32 threshold, .u32 bonus, .u32 ltv, .u32 fees] =>
        let market : Key := ⟨⟨hub⟩, 0⟩
        let usage := ControllerSupplyHost.spokeUsageKey (fun _ => asset) ⟨spoke⟩ market
        let amount := ControllerSupplyHost.spokeUsageVal ⟨⟨shares⟩, 0#i128⟩
        let key := (ControllerSupplyHost.positionKey (fun _ => asset) market).value
        let row := ControllerSupplyHost.supplyPositionVal ⟨⟨shares⟩, ⟨threshold⟩, ⟨bonus⟩, ⟨ltv⟩, ⟨fees⟩⟩
        .ok ((usage, amount), (key, row))
      | _ => throw "invalid Controller event for storage comparison"
    let [.map stored] := writtenValues.drop 2 | throw "missing written Controller position map"
    unless writtenKeys == (expected.map (·.1.1)) ++ [ControllerSupplyHost.supplyPositionsKey ⟨accountId⟩] &&
        writtenValues.take 2 == expected.map (·.1.2) &&
        stored.length == expected.length && expected.all (fun (_, row) => stored.contains row) do
      throw "Controller storage disagrees with Pool mints or Controller event risk parameters"
  return (charges, (lines.filter (·.startsWith "refund ")).length)

private def storagePairs (keyLabel valueLabel : String) (lines : List String) :
    Except String (List (RuntimeVal × RuntimeVal)) := do
  let keys ← payloads keyLabel lines
  let values ← payloads valueLabel lines
  unless keys.length == values.length do throw "unpaired storage observations"
  return keys.zip values

private def positionShares (entries : List (RuntimeVal × RuntimeVal)) (key : RuntimeVal) :
    Except String (BitVec 128) := do
  let some (_, .map fields) := entries.find? (fun row => row.1 == key)
    | throw "missing Controller position"
  let some (_, .int128 .signed shares) := fields.find? (fun row => row.1 == .symbol "scaled_amount".toUTF8)
    | throw "missing share balance in Controller position"
  return shares

private def checkWarmNftOwner (id : BitVec 64) (expectedOwner : RuntimeVal)
    (seed beforePool : List String) : Except String Unit := do
  unless id.toNat < 2 ^ 32 do throw "the NFT lookup used an out-of-range account ID"
  let isLookup := fun (line : String) =>
    line.startsWith "host TraceEvent::EnvCall(\"try_call\"" &&
      (line.splitOn "Symbol(owner_of)").length > 1
  let [lookup] := beforePool.filter isLookup | throw "expected a single Position NFT owner query"
  let invoked := beforePool.dropWhile (· != lookup)
  let child := (invoked.dropWhile (· != "dispatch owner_of")).takeWhile fun line =>
    !line.startsWith "host TraceEvent::EnvRet(\"try_call\""
  let minted := (seed.dropWhile (· != "dispatch mint")).take 2
  let [nft] ← payloads "dispatch-contract" minted | throw "missing initial NFT mint target"
  let [queried] ← payloads "dispatch-contract" child | throw "missing NFT owner lookup target"
  unless queried == nft do throw "the owner lookup targeted a different contract from the NFT mint"
  let key := RuntimeVal.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.toNat)]
  let observed ← storagePairs "read-key" "read-value" child
  let [presentKey, readKey, renewedKey] ← payloads "converted-storage-key" child |
    throw "the NFT did not check, read and renew one owner key"
  unless [presentKey, readKey, renewedKey].all (· == key) &&
      observed == [(key, expectedOwner)] do
    throw "the NFT owner read differs from the requested token ID or the fixture's owner"
  let [read] := child.filter (·.startsWith "host TraceEvent::EnvRet(\"get_contract_data\", Ok(Address(") |
    throw "the NFT did not decode an owner address"
  let some reply := (invoked.dropWhile fun line =>
    !line.startsWith "host TraceEvent::EnvRet(\"try_call\"").head? |
    throw "the Controller did not receive the owner reply"
  let [renewal] := child.filter (·.startsWith "host TraceEvent::EnvCall(\"extend_contract_data_ttl\"") |
    throw "the NFT owner was not renewed exactly once"
  unless renewal.endsWith "Persistent, U32(501120), U32(518400)])" &&
      child.contains "host TraceEvent::EnvRet(\"extend_contract_data_ttl\", Ok(Void))" &&
      reply == read.replace "get_contract_data" "try_call" do
    throw "the NFT reply or owner renewal disagrees with the linked owner lookup"

private def checkLinkedWarmController (seed lines : List String) : Except String (Nat × Nat) := do
  let (charges, failures) ← checkCharges lines true
  unless failures == 0 do throw "unexpected budget failure in the warm Controller fixture"
  let [.vector [payer, .u64 id, .u32 spoke, .vector payments]] ← payloads "controller-arguments" lines
    | throw "expected an existing-account Controller Supply request"
  let [.vector [oldPayer, .u64 0, .u32 oldSpoke, .vector oldPayments]] ← payloads "controller-arguments" seed
    | throw "missing initial deposit"
  let [.u64 opened] ← payloads "controller-return" seed | throw "missing opened account ID"
  let [.u64 returned] ← payloads "controller-return" lines | throw "missing returned existing account ID"
  unless id != 0 && id == opened && returned == opened && spoke == oldSpoke &&
      payments == oldPayments && payments.length == 2 do
    throw "the second invocation did not top up the same account and markets"
  let beforePool := lines.takeWhile (fun line => !isContractCall "supply" line)
  checkWarmNftOwner id oldPayer seed beforePool
  let controller := linkedControllerWriteback lines
  if controller.contains "replacement-conversion-begin" then
    checkControllerWriteConversions controller true
  let reads ← storagePairs "read-key" "read-value" lines
  if payer != oldPayer then
    let manager := RuntimeVal.vector [.symbol "PositionManager".toUTF8, payer]
    let grant := ControllerSupplyHost.accountKey "Delegates" ⟨id⟩
    let selected := (← storagePairs "read-key" "read-value" beforePool).filter fun (key, _) =>
      key == manager || key == grant
    unless selected == [
        (manager, .map [(.symbol "is_active".toUTF8, .bool true)]),
        (grant, .map [(.symbol "delegates".toUTF8, .vector [payer]), (.symbol "granted_by".toUTF8, oldPayer)])] do
      throw "the delegate Supply did not read an active manager and current-owner grant in order"
  let seeded ← storagePairs "insert-key" "insert-value" (linkedControllerWriteback seed)
  let written ← storagePairs "write-key" "write-value" controller
  if controller.any (·.startsWith "xdr converted-storage-key ") then
    checkControllerWritebackKeys controller ⟨id⟩ (written.map Prod.fst) (payer != oldPayer)
  let supply := ControllerSupplyHost.supplyPositionsKey ⟨id⟩
  let some (_, .map oldPositions) := seeded.find? (fun row => row.1 == supply)
    | throw "missing seeded supply positions"
  let some (_, .map positions) := written.find? (fun row => row.1 == supply)
    | throw "missing warm write of supply positions"
  let coldRead ← marketCacheReads beforePool
  let relevantReads ← marketCacheReads controller
  unless reads.contains (supply, .map oldPositions) && coldRead.contains (supply, true, 1) &&
      relevantReads.filter (fun row => row.1 == supply) == [(supply, false, 0)] do
    throw "the write did not reuse the positions decoded before the Pool call"
  let balances := beforePool.filter (·.startsWith "sac-balance ")
  let [preFirst, postFirst, preSecond, postSecond] ← balances.mapM receiptBalance
    | throw "expected two measured token receipts"
  let pool := (linkedPoolCall lines).takeWhile (fun line => !isCallReturn line)
  let sections := legSections pool
  unless sections.length == 2 && positions.length == 2 && written.length == 3 do
    throw "the warm invocation did not replace both usage rows and the position map"
  for ((payment, received), legTrace) in (payments.zip [postFirst - preFirst, postSecond - preSecond]).zip sections do
    let .vector [market, .int128 .signed requested] := payment | throw "invalid payment"
    let .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)] := market
      | throw "invalid market key"
    unless assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 &&
        0 < received && received == requested.toInt do
      throw "invalid measured token receipt"
    let old ← positionShares oldPositions market
    let next ← positionShares positions market
    let key : Key := ⟨⟨hub⟩, 0⟩
    let entry : Entry := ⟨⟨⟨⟨old⟩⟩, ⟨BitVec.ofInt 128 received⟩, key⟩⟩
    let checked ← checkLeg legTrace (entryVal (fun _ => asset) entry)
    let some mutation := decodeMutation checked.mutation | throw "invalid extracted Pool mutation"
    let usage := ControllerSupplyHost.spokeUsageKey (fun _ => asset) ⟨spoke⟩ key
    let some (_, .map [(_, .int128 .signed oldDebt), (_, .int128 .signed oldUsage)]) :=
      seeded.find? (fun row => row.1 == usage) | throw "missing seeded Controller usage"
    let adjusted := oldUsage.toInt + next.toInt - old.toInt
    let expected := ControllerSupplyHost.spokeUsageVal ⟨⟨BitVec.ofInt 128 adjusted⟩, ⟨oldDebt⟩⟩
    unless next == mutation.position.scaled_amount.bv && written.contains (usage, expected) &&
        reads.contains (usage, ControllerSupplyHost.spokeUsageVal ⟨⟨oldUsage⟩, ⟨oldDebt⟩⟩) &&
        relevantReads.filter (fun row => row.1 == usage) == [(usage, true, 1), (usage, false, 0)] do
      throw "the warm spoke write differs from the decoded usage or the Pool mint"
  return (charges, (lines.filter (·.startsWith "refund ")).length)

private def isNormalBudgetFailure (line : String) : Bool :=
  line.startsWith "charge " && line.endsWith " false Err(Error(Budget, ExceededLimit))"

private def isImportFuelReset (line : String) : Bool :=
  line.startsWith "import-fuel-reset "

private def checkImportUnwind (unwind : List String) (imports : List (String × Bool))
    (grant : Nat := 0) :
    Except String Nat := do
  let refunds := unwind.filter (·.startsWith "refund ")
  unless refunds.length == imports.length do throw "wrong number of VM unwind refunds"
  let expected := (imports.zip refunds).flatMap fun ((importName, rejected), refund) =>
    let status := if rejected then "Err(Error(Budget, ExceededLimit))" else "Ok(())"
    [s!"import-error-refill {importName} Some(0) Some({grant})",
      s!"vm-error-fuel Some(0) Some({grant})", s!"charge 0 0 None false {status}", refund]
  let observed := unwind.filter fun line => isNormalBudgetFailure line ||
    line.startsWith "refund " || line.startsWith "import-error-refill " ||
    line.startsWith "vm-error-fuel " || line.startsWith "charge 0 0 None false "
  unless observed == expected do
    throw "the failing import refill, VM fuel settlement and frame refund disagree"
  return refunds.length

private inductive NftGrowthCut where
  | guard | cpu | memory

private def nftGrowthRows (lines : List String) : List String :=
  (lines.dropWhile (· != "dispatch owner_of")).dropWhile
    (fun row => !row.startsWith "memory-growth ")

private def decodeVmCosts (fields : List String) : Except String NativeVmSetup.CodeCosts := do
  match fields with
  | ["v0", bytes] => return .v0 (← word bytes)
  | ["v1", i, f, g, t, y, d, e, m, x, b] =>
    return .v1 ⟨← word i, ← word f, ← word g, ← word t, ← word y,
      ← word d, ← word e, ← word m, ← word x, ← word b⟩
  | _ => throw "malformed native code-cost metadata"

private def expectedVmCharge (charge : NativeVmSetup.Charge) : String :=
  let payload := match charge.2 with
    | none => "None"
    | some size => s!"Some({size})"
  s!"charge {charge.1.val} 1 {payload} false Ok(())"

private def checkNftVmCodeRow (setup : List String) (costs : NativeVmSetup.CodeCosts) : Except String Unit := do
  let keyBytes ← rawPayloads "vm-code-key" setup
  if keyBytes.isEmpty then return
  let [key] := keyBytes | throw "NFT loader requested multiple code keys"
  let [.contractAddress target] ← payloads "dispatch-contract" setup | throw "missing NFT dispatch target"
  let instances ← (← rawPayloads "vm-instance-row" setup).mapM fun raw =>
    (ContractDataXdr.decodeContractInstance raw).mapError fun error => s!"invalid VM instance XDR: {repr error}"
  let instanceId := ScValEncode.writeBE 32 target.toNat
  let some nft := instances.find? (fun row => row.contractId == instanceId)
    | throw "the NFT instance row does not match the call target"
  let instanceKeys ← rawPayloads "vm-instance-key" setup
  unless instanceKeys.isEmpty do
    let [instanceKey] := instanceKeys | throw "NFT dispatch requested multiple instance keys"
    let expected := ScValEncode.writeU32 6 ++ ScValEncode.writeU32 1 ++ instanceId ++
      ScValEncode.writeU32 20 ++ ScValEncode.writeU32 1
    unless instanceKey == expected do throw "the NFT instance key differs from the resolved dispatch target"
    let [rawInstance] ← rawPayloads "vm-instance-row" setup | throw "missing selected NFT instance row"
    let keyPrefix := setup.takeWhile (fun line => !line.startsWith "xdr vm-instance-key ")
    let allocated := (keyPrefix.filter (·.startsWith "charge ")).reverse.take 2 |>.reverse
    unless allocated == NativeVmSetup.executableKeyCharges.map expectedVmCharge do
      throw "the NFT instance key construction charges differ"
    let slot := (setup.drop keyPrefix.length).takeWhile (fun line => !line.startsWith "xdr vm-instance-row ")
    let lookupTail := (slot.filter (·.startsWith "charge ")).reverse.take 6 |>.reverse
    let decoded : List NativeVmSetup.Charge :=
      [(7, some (UInt64.ofNat rawInstance.size)), (1, some 288),
        (2, some 48), (2, some 96), (3, some 48), (3, some 4)]
    unless lookupTail == decoded.map expectedVmCharge do
      throw "NFT instance deserialization or key verification charges differ"
    let beforeMark := setup.takeWhile (fun line => !line.startsWith "frame-mark ")
    let argumentCharges := (beforeMark.filter (·.startsWith "charge ")).reverse.take 3 |>.reverse
    unless argumentCharges == NativeVmSetup.ownerVmArgsCharges.map expectedVmCharge do
      throw "NFT dispatch did not allocate and copy its one owner argument"
    let instantiating := (setup.drop beforeMark.length).takeWhile (fun line => !line.startsWith "xdr vm-code-key ")
    let paid := instantiating.filter (·.startsWith "charge ")
    unless paid == ((2, some 32) :: NativeVmSetup.executableKeyCharges).map expectedVmCharge do
      throw "cold NFT instantiation did not clone its contract ID before the code key"
  let some hash := nft.wasmHash | throw "the NFT instance does not select a code hash"
  unless key == ScValEncode.writeU32 7 ++ hash do throw "the NFT loader requested a different ledger key"
  let [raw] ← rawPayloads "vm-code-row" setup | throw "missing selected NFT ledger code row"
  let row ← (NativeVmSetup.decodeCodeRow raw).mapError fun error => s!"invalid NFT code XDR: {repr error}"
  unless row.hash == hash && row.costs == costs do throw "NFT costs differ from its selected ledger code row"
  let keyStart := setup.takeWhile (fun line => !line.startsWith "xdr vm-code-key ")
  let keyCharges := (keyStart.filter (·.startsWith "charge ")).reverse.take 2 |>.reverse
  unless keyCharges == NativeVmSetup.executableKeyCharges.map expectedVmCharge do
    throw "the NFT executable hash key charges differ from the native path"
  let selected := (setup.drop keyStart.length).takeWhile (fun line => !line.startsWith "xdr vm-code-row ")
  let lookupTail := (selected.filter (·.startsWith "charge ")).reverse.take 4 |>.reverse
  let decoded : List NativeVmSetup.Charge :=
    [(7, some (UInt64.ofNat raw.size)), (1, some 288), (2, some 32), (3, some 36)]
  unless lookupTail == decoded.map expectedVmCharge do
    throw "NFT cold code deserialization or key verification charges differ"
  let cloneRows := ((setup.dropWhile (fun line => !line.startsWith "xdr vm-code-row ")).drop 1
      |>.takeWhile (fun line => !line.startsWith "vm-costs from-ledger ")).filter (·.startsWith "charge ")
  unless cloneRows == (NativeVmSetup.codeCloneCharges row).map expectedVmCharge do
    throw "the NFT code clone charges differ from the selected ledger row"

private def vmImportName (encoded : String) : Except String ByteArray :=
  if encoded == "-" then .ok ByteArray.empty
  else match hexBytes encoded.toList ByteArray.empty with
    | some bytes => .ok bytes
    | none => .error "invalid import symbol hex"

private def decodeVmImportSymbols (rows : List String) :
    Except String (List NativeVmSetup.ImportDecl × List String) := do
  let head :: rest := rows | throw "missing native typed import declarations"
  unless head == "vm-imports begin" do throw "missing native import start"
  let declarations := rest.takeWhile (·.startsWith "vm-import ")
  let imports ← declarations.mapM fun row => do
    let "vm-import" :: kind :: moduleName :: functionName :: signature := row.splitOn " "
      | throw "malformed native import declaration"
    unless kind == "0" || kind == "1" do throw "invalid import kind"
    let abi ← match signature with
      | [] | ["-"] => pure none
      | [signature] => do
        let [arity, parameters, result] := signature.splitOn ":"
          | throw "malformed function signature"
        let some arity := arity.toNat? | throw "invalid import arity"
        unless (parameters == "0" || parameters == "1") && (result == "0" || result == "1") &&
            kind == "1" do throw "invalid import signature flags"
        pure (some ⟨arity, parameters == "1", result == "1"⟩)
      | _ => throw "invalid import signature fields"
    pure (⟨kind == "1", ← vmImportName moduleName, ← vmImportName functionName, abi⟩ : NativeVmSetup.ImportDecl)

  return (imports, rest.drop declarations.length)

private def checkVmImportSymbols (rows : List String) : Except String (List NativeVmSetup.ImportDecl) := do
  let (imports, remaining) ← decodeVmImportSymbols rows
  unless remaining.filter (·.startsWith "vm-import") == ["vm-imports end Ok(())"] do
    throw "native import-symbol metering did not complete"
  unless remaining.filter (·.startsWith "charge ") ==
      (NativeVmSetup.importSymbolCharges imports).map expectedVmCharge do
    throw "native import-symbol charges differ from typed declarations"
  return imports

private def checkVmImportProtocol (imports : List NativeVmSetup.ImportDecl) (rows : List String) :
    Except String (Option NativeVmSetup.ProtocolRejection) := do
  let [table, versions, verdict] := rows.filter (·.startsWith "vm-protocol")
    | throw "missing native Host protocol decision"
  let tableRow (row : NativeVmSetup.ProtocolBound) :=
    let bound := fun value : Option UInt32 => value.elim "-" toString
    s!"{String.fromUTF8! row.symbol.1}:{String.fromUTF8! row.symbol.2}:{bound row.minimum}:{bound row.maximum}"
  unless table == "vm-protocol-bounds " ++ String.intercalate " "
      (NativeVmSetup.hostProtocolBounds.map tableRow) do
    throw "native Host protocol table differs from pinned macro input"
  let ["vm-protocol", contract, ledger] := versions.splitOn " "
    | throw "invalid native protocol inputs"
  let contract ← word contract
  let ledger ← word ledger
  unless contract.toNat < 2 ^ 32 && ledger.toNat < 2 ^ 32 do throw "protocol version exceeds u32"
  let predicted := NativeVmSetup.checkHostImportProtocol contract.toUInt32 ledger.toUInt32
    (NativeVmSetup.importSymbols imports)
  let expected := match predicted with
    | none => "ok"
    | some .tooEarly => "too-early"
    | some .tooLate => "too-late"
  unless verdict == "vm-protocol-end " ++ expected do throw "native import protocol decision differs from Lean"
  return predicted

private def checkVmImportLink (imports : List NativeVmSetup.ImportDecl)
    (setup owner : List String) (protocolRejected : Bool)
    (expected : Option NativeVmSetup.ImportLinkError) : Except String Unit := do
  let abi := setup.filter (·.startsWith "vm-link-abi ")
  if abi.isEmpty then
    unless expected.isNone && !(imports.any (·.abi.isSome)) do throw "missing native Host ABI"
    return
  let table := NativeVmSetup.hostImportAbi.map fun row =>
    s!"{String.fromUTF8! row.symbol.1}:{String.fromUTF8! row.symbol.2}:{row.arity}"
  unless abi == ["vm-link-abi " ++ String.intercalate " " table] do
    throw "native linker ABI differs from pinned Host macro input"
  unless imports.all (fun input => !input.isFunction || input.abi.isSome) do
    throw "parsed function import is missing its typed ABI"
  let result := (owner.takeWhile fun row => !row.startsWith "frame-push " &&
    !row.startsWith "frame-abandon ").filter (·.startsWith "vm-link ")
  if protocolRejected then
    unless result.isEmpty do throw "protocol rejection reached Wasmi instantiation"
    return
  unless NativeVmSetup.importLinkError imports == expected do
    throw "typed import linker decision differs from the expected native result"
  let [actual] := result | throw "missing Wasmi linker outcome for the NFT"
  let description := match expected with
    | none => ""
    | some .missingDefinition => "MissingDefinition"
    | some .invalidType => "InvalidTypeDefinition"
    | some .signatureMismatch => "FuncTypeMismatch"
  if expected.isNone then
    unless actual == "vm-link instantiated" || actual == "vm-link instantiation-error" do
      throw "Wasmi rejected a typed import that passes the Host ABI"
  else
    unless actual.startsWith ("vm-link rejected " ++ description) do
      throw "Wasmi reported a different typed import error"

private def vmProtocolWord (value : String) : Except String UInt32 := do
  let value ← word value
  unless value.toNat < 2 ^ 32 do throw "module protocol word exceeds u32"
  return value.toUInt32

private def checkVmModuleAdmission (setup : List String) (expected : Option NativeVmSetup.ModuleAdmissionError) :
    Except String Unit := do
  let markers := setup.filter (·.startsWith "vm-module-")
  if markers.isEmpty then
    unless expected.isNone do throw "missing typed module admission trace"
    return
  let gate := ((setup.dropWhile (· != "vm-costs-end parsing Ok(())")).drop 1).takeWhile
    (fun row => !row.startsWith "vm-imports " && !row.startsWith "vm-costs ")
  unless gate.filter (·.startsWith "vm-module-") == markers do
    throw "module admission must occur between parsing charges and import collection"
  let ledgerRow :: rest := markers | throw "missing module ledger protocol"
  let ["vm-module-ledger", ledger] := ledgerRow.splitOn " " | throw "invalid module ledger protocol"
  let ledger ← vmProtocolWord ledger
  let exports := rest.takeWhile (·.startsWith "vm-module-export ")
  let signatures ← exports.mapM fun row => do
    let ["vm-module-export", parameters, results] := row.splitOn " " | throw "invalid typed export arity"
    pure (⟨← word parameters, ← word results⟩ : NativeVmSetup.ExportArity)
  let (metadata, verdict) ← match rest.drop exports.length with
    | [verdict] => do
      unless verdict.startsWith "vm-module-rejected exports " do
        throw "a reached metadata check is missing its typed input"
      pure (NativeVmSetup.InterfaceMetadata.missingSection, verdict)
    | [row, verdict] => do
      let metadata ← match row.splitOn " " with
        | ["vm-module-meta", "missing-section"] => pure .missingSection
        | ["vm-module-meta", "missing-entry"] => pure .missingEntry
        | ["vm-module-meta", "xdr-limit"] => pure .xdrLimit
        | ["vm-module-meta", "invalid-xdr"] => pure .invalidXdr
        | ["vm-module-meta", "decoded", protocol, preRelease] =>
          pure (.decoded ⟨← vmProtocolWord protocol, ← vmProtocolWord preRelease⟩)
        | _ => throw "invalid native interface metadata payload"
      pure (metadata, verdict)
    | _ => throw "native metadata and module verdict are out of order"
  match NativeVmSetup.admitParsedModule ledger ⟨signatures, metadata, []⟩ with
  | .ok contract =>
    unless expected.isNone && verdict == "vm-module-accepted" do throw "typed module admission expected rejection"
    for row in setup.filter (·.startsWith "vm-protocol ") do
      unless row == s!"vm-protocol {contract} {ledger}" do throw "import protocol differs from admitted module metadata"
  | .error reason =>
    let expectedVerdict := match reason with
      | .exportLimit _ => "exports Error(WasmVm, InvalidInput)"
      | .interfaceVersion .ledgerAhead => "metadata Error(Context, InternalError)"
      | .xdrLimit => "metadata Error(Context, ExceededLimit)"
      | .invalidXdr => "metadata Error(Value, InvalidInput)"
      | _ => "metadata Error(WasmVm, InvalidInput)"
    unless expected == some reason && verdict == "vm-module-rejected " ++ expectedVerdict do
      throw "typed module admission expected a different native error"

private def checkVmCostPhase (setup : List String) (costs : NativeVmSetup.CodeCosts)
    (phase begin : String) (plan : List NativeVmSetup.Charge) : Except String Unit := do
  let "vm-costs" :: nativePhase :: inputs := begin.splitOn " "
    | throw "missing VM cost method inputs"
  unless phase == nativePhase && (← decodeVmCosts inputs) == costs do
    throw "NFT charge inputs differ from the selected code metadata"
  let observed := ((setup.dropWhile (· != begin)).drop 1 |>.takeWhile
    (fun row => !row.startsWith "vm-costs-end ")).filter (·.startsWith "charge ")
  unless observed == plan.map expectedVmCharge do
    throw s!"NFT {phase} charges differ from the source-checked plan"

private def checkVmInstanceCompletion (owner : List String)
    (expected : Option NativeVmSetup.InitializationError) : Except String Unit := do
  let beforeFrame := owner.takeWhile fun row => !row.startsWith "frame-push " &&
    !row.startsWith "frame-abandon "
  let markers := beforeFrame.filter (·.startsWith "vm-instance-")
  if markers.isEmpty then
    unless expected.isNone do throw "missing typed Wasmi initialization trace"
    return
  let elements := markers.takeWhile (·.startsWith "vm-instance-elements ")
  let data := (markers.drop elements.length).takeWhile (·.startsWith "vm-instance-data ")
  let ranges (rows : List String) : Except String (List NativeVmSetup.InitializationRange) :=
    rows.mapM fun row => do
      let [_, offset, length, capacity] := row.splitOn " " | throw "malformed initializer range"
      return ⟨← word offset, ← word length, ← word capacity⟩
  let (start, verdict) ← match markers.drop (elements.length + data.length) with
    | [verdict] => pure (none, verdict)
    | [row, verdict] => do
      let ["vm-instance-start", index] := row.splitOn " " | throw "invalid typed start observation"
      pure (some (← vmProtocolWord index), verdict)
    | _ => throw "typed initialization stages were out of order"
  let elements ← ranges elements
  let data ← ranges data
  let allocated := beforeFrame.filter (·.startsWith "memory-growth ")
  if let [observed] := allocated then
    let ["memory-growth", _, desired, _, _] := observed.splitOn " "
      | throw "malformed initializer memory growth request"
    let capacity ← word desired
    unless data.all (fun segment => segment.capacity == capacity) do
      throw "data segment capacity differs from the NFT memory allocation"
  let fits := NativeVmSetup.initializationFits
  unless (elements.dropLast.all fits && data.dropLast.all fits) &&
      (!(elements.any (!fits ·)) || (data.isEmpty && start.isNone)) &&
      (!(data.any (!fits ·)) || start.isNone) do
    throw "Wasmi continued initialization past a rejected segment"
  let actual := NativeVmSetup.initializationError ⟨elements, data, start⟩
  let decision := match actual with
    | none => "vm-instance-ready"
    | some .startFunction => "vm-instance-rejected start Error(WasmVm, InvalidAction)"
    | some .dataBounds => "vm-instance-rejected data Error(WasmVm, IndexBounds)"
    | some .elementBounds => "vm-instance-rejected elements Error(WasmVm, InvalidAction)"
  unless actual == expected && verdict == decision do
    throw "typed Wasmi initialization differs from the native decision"
  if expected.isSome then
    let grew := beforeFrame.takeWhile (fun row => !row.startsWith "vm-instance-")
    unless grew.any (· == "memory-growth-end Ok(true)") && grew.any (·.startsWith "frame-grow ") do
      throw "post-link rejection did not follow successful NFT memory attribution"

/-- In the reached cold NFT path, derive parsing and instantiation charges
from the selected code row and both import-symbol charges from typed imports. -/
private def checkColdNftVmSetup (lines : List String)
    (expected : Option NativeVmSetup.ProtocolRejection := none)
    (linkError : Option NativeVmSetup.ImportLinkError := none)
    (moduleError : Option NativeVmSetup.ModuleAdmissionError := none)
    (instanceError : Option NativeVmSetup.InitializationError := none) : Except String Unit := do
  let owner := lines.dropWhile (· != "dispatch owner_of")
  let setup := owner.takeWhile (fun row => !row.startsWith "memory-growth " && !row.startsWith "frame-abandon ")
  let markers := setup.filter (·.startsWith "vm-costs")
  if markers.isEmpty then
    if expected.isSome || linkError.isSome || moduleError.isSome || instanceError.isSome ||
        lines.any (·.startsWith "vm-costs ") then
      throw "missing VM setup metadata for the resolved NFT"
    return
  let ledger :: parsing :: "vm-costs-end parsing Ok(())" :: later := markers
    | throw "NFT cold VM parsing charges did not finish in order"
  let "vm-costs" :: "from-ledger" :: fields := ledger.splitOn " "
    | throw "missing selected NFT code-cost metadata"
  let costs ← decodeVmCosts fields
  checkNftVmCodeRow setup costs
  checkVmCostPhase setup costs "parsing" parsing (NativeVmSetup.parsingCharges costs)
  checkVmModuleAdmission setup moduleError
  if moduleError.isSome then
    let tail := (setup.dropWhile (· != "vm-costs-end parsing Ok(())")).drop 1
    unless later.isEmpty && !(tail.any (fun row => row.startsWith "vm-import" || row.startsWith "charge ")) do
      throw "module admission rejection reached import collection or instantiation charges"
    return
  let [instantiation, "vm-costs-end instantiation Ok(())"] := later
    | throw "NFT cold VM instantiation charges did not finish in order"
  checkVmCostPhase setup costs "instantiation" instantiation (NativeVmSetup.instantiationCharges costs)
  let importWindow (after : String) (stop : String → Bool) :=
    (((setup.dropWhile (· != after)).drop 1).takeWhile fun row => !stop row).filter
      fun row => row.startsWith "vm-import" || row.startsWith "charge "
  let registration ← checkVmImportSymbols
    (importWindow "vm-costs-end parsing Ok(())" (· == instantiation))
  let protocol ← checkVmImportSymbols (importWindow "vm-costs-end instantiation Ok(())" fun _ => false)
  unless registration == protocol do throw "NFT registration and protocol gating used different imports"
  unless (← checkVmImportProtocol protocol setup) == expected do
    throw "unexpected NFT import protocol decision"
  checkVmImportLink protocol setup owner expected.isSome linkError
  checkVmInstanceCompletion owner instanceError

private def resumedFuelDimension (row : String) :
    Except String (UInt64 × Budget.CostModel × Budget.Dimension × Bool) := do
  let ["dimension", "0", "1", "0", _, _, _, "-", limit, before, peak, _, _, _] := row.splitOn " "
    | throw "missing resumed Controller fuel CPU charge"
  let (tag, _, exceeded, model, _) ← checkDimension row #[none, none, none, none]
  return (tag.iterations, model, ⟨← word limit, ← word before, ← word peak⟩, exceeded)

private def checkLinkedNftOwnerReadFailure (accepted lines : List String) (malformed : Bool) :
    Except String (Nat × Nat) := do
  checkColdNftVmSetup lines
  let [.vector [_, .u64 id, _, _]] ← payloads "controller-arguments" lines
    | throw "missing existing-account Supply request"
  unless id.toNat < 2 ^ 32 &&
      (← payloads "controller-arguments" lines) == (← payloads "controller-arguments" accepted) do
    throw "the Owner-row rejection changed the Supply request"
  let owner := lines.dropWhile (· != "dispatch owner_of")
  let acceptedOwner := accepted.dropWhile (· != "dispatch owner_of")
  let nft ← payloads "dispatch-contract" (owner.take 2)
  unless nft.length == 1 && nft == (← payloads "dispatch-contract" (acceptedOwner.take 2)) do
    throw "the rejected Owner row belongs to a different NFT"
  let child := owner.takeWhile (fun row => !row.startsWith "host TraceEvent::EnvRet(\"try_call\"")
  let key := RuntimeVal.vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.toNat)]
  let converted ← payloads "converted-storage-key" child
  let rows ← storagePairs "read-key" "read-value" child
  let rawError := if malformed then "Error(WasmVm, InvalidAction)" else "Error(Contract, #200)"
  let reply := if malformed then "Error(Context, InvalidAction)" else "Error(Contract, #200)"
  let presence := if malformed then "True" else "False"
  unless child.filter (·.startsWith "host TraceEvent::EnvRet(\"has_contract_data\"") ==
      [s!"host TraceEvent::EnvRet(\"has_contract_data\", Ok({presence}))"] &&
      child.filter (·.startsWith "try-call-child-error ") == ["try-call-child-error " ++ rawError] &&
      !(child.any (·.startsWith "host TraceEvent::EnvCall(\"extend_contract_data_ttl\"")) &&
      owner[child.length]? == some s!"host TraceEvent::EnvRet(\"try_call\", Ok({reply}))" do
    throw "the Owner lookup did not stop before TTL renewal or reported a different error"
  if malformed then
    let [(actual, raw)] := rows | throw "the malformed Owner row did not reach SDK decoding"
    unless converted == [key, key] && actual == key && !(StellarAsset.address raw).isOk do
      throw "the SDK received a valid Owner value or a different key"
  else
    unless converted == [key] && rows.isEmpty &&
        !(child.any (·.startsWith "host TraceEvent::EnvCall(\"get_contract_data\"")) do
      throw "an absent Owner row reached the persistent get"
  let (charges, failures) ← checkCharges lines true
  let refunds := owner.filter (·.startsWith "refund ")
  unless failures == 0 && refunds.length == 2 &&
      lines.filter (·.startsWith "result ") == ["result Error(Contract, #24)"] &&
      lines.contains "rollback restored" && lines.contains "committed ledger=0 events=0" do
    throw "the failed Owner lookup did not refund both frames and roll Supply back"
  return (charges, refunds.length)

private def replayFuelGrant (model : Budget.CostModel) (cpu : Budget.Dimension) : UInt64 :=
  let dim : Budget.Dimension := ⟨0, 0, 0⟩
  let budget : Budget.Meter := { normal := ⟨cpu, dim⟩, shadowCpu := ⟨0, 0⟩, shadowMemory := ⟨0, 0⟩ }
  Budget.availableWasmiFuel ⟨fun _ => model, fun _ => ⟨0, 0⟩⟩ budget

private def checkSuccessfulNftFuel (lines : List String) : Except String (Option (Nat × Nat × UInt64)) := do
  let owner := lines.dropWhile (· != "dispatch owner_of")
  let child := owner.takeWhile fun row => !row.startsWith "host TraceEvent::EnvRet(\"try_call\""
  unless child.any (·.startsWith "vm-entry-fuel ") do return none
  let frames := child.filter fun row =>
    row.startsWith "frame-reclaim " || row.startsWith "frame-push " ||
      row.startsWith "frame-pop " || row.startsWith "refund "
  let [reclaim, push, pop, refund] := frames | throw "expected a single successful NFT frame and refund"
  let ["frame-reclaim", opening] := reclaim.splitOn " " | throw "missing NFT initial ownership transfer"
  let ["frame-pop", owned] := pop.splitOn " " | throw "missing NFT frame pop"
  let ["refund", refunded, _, _, _] := refund.splitOn " " | throw "missing successful NFT refund"
  unless push == s!"frame-push {opening}" && refunded == owned do
    throw "the NFT opening transfer or final refund disagrees with its frame"
  let afterPush := (child.dropWhile (· != push)).drop 1
  let [entry] := afterPush.filter (·.startsWith "vm-entry-fuel ")
    | throw "missing or repeated NFT VM fuel entry"
  let ["vm-entry-fuel", "Some(0)", _] := entry.splitOn " " | throw "NFT did not start with clean Wasmi fuel"
  let path := (afterPush.dropWhile (· != entry)).drop 1
  let [exit] := path.filter (·.startsWith "vm-success-fuel ") | throw "missing successful NFT fuel exit"
  let imports := path.filter (·.startsWith "import-fuel-reset ")
  let settlements ← (path.filter (·.startsWith "dimension 0 1 0 ")).mapM resumedFuelDimension
  unless settlements.length == imports.length + 1 do
    throw "NFT fuel settlements differ from entered imports and VM exit"
  let some final := settlements.getLast? | throw "missing final NFT settlement"
  let mut expected := [entry]
  let grants := settlements.map fun step => replayFuelGrant step.2.1 step.2.2.1
  unless entry == s!"vm-entry-fuel Some(0) Some({grants.headD 0})" do
    throw "the NFT opening fuel grant differs from the resolved schedule"
  for ((reset, settlement), nextGrant) in (imports.zip settlements).zip (grants.drop 1) do
    let ["import-fuel-reset", importName] := reset.splitOn " " | throw "malformed NFT import reset"
    expected := expected ++ [s!"charge 0 {settlement.1} None false Ok(())", reset,
      s!"import-success-refill {importName} Some(0) Some({nextGrant})"]
  let finalGrant := grants.getLastD 0
  unless exit == s!"vm-success-fuel Some({final.1}) Some({finalGrant})" &&
      (settlements.zip grants).all (fun (step, grant) => !step.2.2.2 && step.1 ≤ grant) do
    throw "the NFT exited or settled outside its Wasmi fuel grants"
  expected := expected ++ [exit, s!"charge 0 {final.1} None false Ok(())", pop, refund]
  let observed := afterPush.filter fun row =>
    row.startsWith "vm-entry-fuel " || row.startsWith "vm-success-fuel " ||
      row.startsWith "charge 0 " || row.startsWith "import-fuel-reset " ||
      row.startsWith "import-success-refill " || row.startsWith "frame-pop " || row.startsWith "refund "
  unless observed == expected do throw "NFT settlement, refill and refund order differs from native return"
  let returned := owner.drop child.length
  let afterReply := (returned.drop 1).takeWhile (fun row => !row.startsWith "dimension 0 1 0 ")
  let [parentRefill] := afterReply.filter (·.startsWith "import-success-refill try_call ")
    | throw "missing Controller refill after the NFT refund"
  let some controllerCpu := returned[afterReply.length + 1]? | throw "missing resumed Controller settlement"
  let (_, model, cpu, _) ← resumedFuelDimension controllerCpu
  unless parentRefill == s!"import-success-refill try_call Some(0) Some({replayFuelGrant model cpu})" do
    throw "the Controller resumed with a different fuel grant after the successful NFT call"
  return some (imports.length, (settlements.map fun step => step.1.toNat).sum, ← word refunded)

private inductive NftResumeOutcome where
  | accountNotFound | dispatchCut | fuelCut
  deriving BEq

private def checkResumedFuelBlocks (rows : List String) (grant consumed : UInt64)
    (fuelCut : Bool) : Except String Unit := do
  let probes := rows.takeWhile (·.startsWith "vm-fuel-block ")
  unless probes == rows.filter (·.startsWith "vm-fuel-block ") &&
      (!fuelCut || !probes.isEmpty) do throw "missing or interleaved typed Wasmi fuel blocks"
  if probes.isEmpty then return
  let mut fuel : Budget.VmFuel := ⟨0, grant⟩
  let mut rejected := false
  for row in probes do
    let ["vm-fuel-block", tag, delta, total, remaining, accepted] := row.splitOn " "
      | throw "malformed Wasmi fuel probe"
    unless !rejected && (← word total) == fuel.total && (← word remaining) == fuel.total - fuel.consumed do
      throw "Wasmi resumed fuel counters break continuity"
    let kind ← match tag with
      | "consume" => pure NativeSupplyFrameMemory.FuelBlockKind.consume
      | "check" => pure .check
      | _ => throw "unknown Wasmi fuel operation"
    let delta ← word delta
    let (result, reached) := NativeSupplyFrameMemory.stepFuelBlock fuel ⟨kind, delta⟩
    match result with
    | .ok () => unless accepted == "true" do throw "native Wasmi unexpectedly rejected a fuel block"
    | .error () =>
      unless accepted == "false" && (fuel.total - fuel.consumed).toNat + 1 == delta.toNat do
        throw "native Wasmi did not reject at the calibrated fuel boundary"
      rejected := true
    fuel := reached
  unless rejected == fuelCut && consumed == fuel.consumed do
    throw "settled fuel differs from the accepted Wasmi blocks"

private def resumedFuelRequests (lines : List String) : List (List String) :=
  (lines.filter (·.startsWith "vm-fuel-block ")).map fun row => (row.splitOn " ").take 3

private def checkLinkedNftProtocolRejection (accepted lines : List String) (outcome : NftResumeOutcome)
    (linkError : Option NativeVmSetup.ImportLinkError := none)
    (moduleError : Option NativeVmSetup.ModuleAdmissionError := none)
    (instanceError : Option NativeVmSetup.InitializationError := none) :
    Except String (Nat × UInt64 × UInt64) := do
  checkColdNftVmSetup lines
    (if linkError.isSome || moduleError.isSome || instanceError.isSome then none else some .tooLate)
    linkError moduleError instanceError
  let owner := lines.dropWhile (· != "dispatch owner_of")
  let acceptedOwner := accepted.dropWhile (· != "dispatch owner_of")
  for payload in ["controller-arguments", "vm-instance-key"] do
    let (observed, baseline) := if payload == "controller-arguments" then (lines, accepted)
      else (owner.takeWhile (fun row => !row.startsWith "vm-costs from-ledger "),
        acceptedOwner.takeWhile (fun row => !row.startsWith "vm-costs from-ledger "))
    let raw ← rawPayloads payload observed
    unless raw.length == 1 && raw == (← rawPayloads payload baseline) do
      throw "retired-import fixture changed the Supply request or the resolved NFT"
  let rejected := if instanceError.isSome then (·.startsWith "vm-instance-rejected ")
    else if moduleError.isSome then (·.startsWith "vm-module-rejected ")
    else if linkError.isSome then (·.startsWith "vm-link rejected ")
    else (· == "vm-protocol-end too-late")
  let boundary := ((owner.dropWhile (fun row => !rejected row)).drop 1).filter
    (fun row => !row.startsWith "try-call-child-error ")
  let abandoned :: recovered :: refill :: tail := boundary | throw "missing NFT try-call recovery"
  unless abandoned.startsWith "frame-abandon " &&
      recovered == "host TraceEvent::EnvRet(\"try_call\", Ok(Error(Context, InvalidAction)))" &&
      !(owner.any fun row => row.startsWith "frame-push " ||
        (instanceError.isNone && row.startsWith "memory-growth ")) do
    throw "NFT rejection did not return a recoverable error before entry"
  let fuelRows := tail.filter (·.startsWith "dimension 0 1 0 ")
  let fuelCut := outcome == .fuelCut
  let dispatchCut := outcome == .dispatchCut
  let some resumed := fuelRows.head? | throw "missing resumed Controller settlement"
  unless fuelRows.length == (if fuelCut then 1 else 2) do throw "wrong number of Controller settlements"
  let (consumed, model, before, exhausted) ← resumedFuelDimension resumed
  let grant := replayFuelGrant model before
  unless refill == s!"import-success-refill try_call Some(0) Some({grant})" &&
      consumed ≤ grant && !exhausted do
    throw "Controller fuel refill or resumed consumption differs from the native meter"
  checkResumedFuelBlocks tail grant consumed fuelCut
  let relevant := tail.filter fun row =>
    row.startsWith "host TraceEvent::EnvCall(" || row.startsWith "host TraceEvent::EnvRet(" ||
      row.startsWith "charge " || row.startsWith "import-" || row.startsWith "vm-error-fuel " ||
      row == "vm-resume-out-of-fuel"
  if fuelCut then
    unless relevant == ["vm-resume-out-of-fuel", s!"vm-error-fuel Some({consumed}) Some({grant})",
        s!"charge 0 {consumed} None false Ok(())"] do
      throw "the Wasmi fuel trap reached a Host import or billed the denied block"
  else
    let some exited := fuelRows[1]? | throw "missing final Controller settlement"
    let (exitConsumed, exitModel, exitCpu, exitExhausted) ← resumedFuelDimension exited
    let exitGrant := replayFuelGrant exitModel exitCpu
    unless exitConsumed == 0 && exitExhausted == dispatchCut do throw "wrong final Controller settlement"
    let panic := "host TraceEvent::EnvCall(\"fail_with_error\", [Error(Contract, #24)])"
    let entered := [panic, s!"charge 0 {consumed} None false Ok(())", "import-fuel-reset fail_with_error"]
    unless relevant.take entered.length == entered do throw "unexpected Host effects before the panic dispatch"
    let suffix := relevant.drop entered.length
    if dispatchCut then
      let error := "Err(Error(Budget, ExceededLimit))"
      unless suffix == [s!"charge 4 1 None false {error}",
          "vm-error-fuel Some(0) Some(0)", s!"charge 0 0 None false {error}"] &&
          exitCpu.limit.toNat + 1 == exitCpu.consumed.toNat do
        throw "the resumed dispatch cut did not short-circuit the panic or settle its clean store"
    else
      let ["charge 4 1 None false Ok(())", returned, refilled, vmExit, "charge 0 0 None false Ok(())"] := suffix
        | throw "unexpected imports or charges during AccountNotFound rollback"
      unless returned.startsWith "host TraceEvent::EnvRet(\"fail_with_error\", Err(HostError: Error(Contract, #24)" &&
          refilled == s!"import-error-refill fail_with_error Some(0) Some({exitGrant})" &&
          vmExit == s!"vm-error-fuel Some(0) Some({exitGrant})" do
        throw "the Controller panic diverged from its refill or final settlement"
  let [refund] := tail.filter (·.startsWith "refund ") | throw "expected a single Controller refund"
  let ["refund", amount, _, _, _] := refund.splitOn " " | throw "malformed Controller refund"
  let (charges, failures) ← checkCharges lines true
  let error := if outcome == .accountNotFound then "Contract, #24" else "Budget, ExceededLimit"
  unless failures == (if dispatchCut then 2 else 0) && lines.contains "rollback restored" &&
      lines.contains "committed ledger=0 events=0" && lines.filter (·.startsWith "result ") == [s!"result Error({error})"] do
    throw "the protocol rejection did not roll back with the reached error"
  return (charges, consumed, ← word amount)

/-- Re-derive the exact failed charge from the same parsed declarations,
then verify the retained native meter and the parent-only unwind. -/
private def checkLinkedNftImportCut (accepted lines : List String) (second : Bool) (index : Nat) :
    Except String (Nat × Nat) := do
  let window (trace : List String) :=
    let owner := trace.dropWhile (· != "dispatch owner_of")
    let parses := if second then "vm-costs-end instantiation Ok(())" else "vm-costs-end parsing Ok(())"
    (owner.dropWhile (· != parses)).drop 1
  let (imports, _) ← decodeVmImportSymbols (window accepted)
  let (reached, rest) ← decodeVmImportSymbols (window lines)
  unless reached == imports do throw "NFT import cut changed the typed declarations"
  let plans := NativeVmSetup.importSymbolCharges imports
  let some (kind, some bytes) := plans[index]? | throw "missing NFT import-symbol charge"
  let before := rest.takeWhile (fun row => !isNormalBudgetFailure row)
  unless before.filter (·.startsWith "charge ") == (plans.take index).map expectedVmCharge do
    throw "NFT import cut reached a different charge prefix"
  let some dimension := before.getLast? | throw "missing failed NFT import dimension"
  let ["dimension", reachedKind, "1", "0", _, _, "1", input, limit, _, _, _, used, _] :=
    dimension.splitOn " " | throw "NFT import charge did not fail in its CPU lane"
  unless (← word reachedKind).toNat == kind.val && (← word input) == bytes &&
      (← word limit).toNat + 1 == (← word used).toNat &&
      rest[before.length]? == some s!"charge {kind.val} 1 Some({bytes}) false Err(Error(Budget, ExceededLimit))" do
    throw "NFT import charge missed the calibrated CPU threshold"
  let unwind := rest.drop (before.length + 1)
  unless unwind.head?.any (·.startsWith "vm-imports end Err(") &&
      !(unwind.any fun row => row.startsWith "vm-costs " || row.startsWith "vm-imports begin" ||
        row.startsWith "memory-growth " || row.startsWith "frame-push ") &&
      unwind.any (·.startsWith "host TraceEvent::EnvRet(\"try_call\", Err(HostError: Error(Budget, ExceededLimit)") &&
      lines.filter (·.startsWith "result ") == ["result Error(Budget, ExceededLimit)"] &&
      lines.contains "rollback restored" && lines.contains "committed ledger=0 events=0" do
    throw "the NFT import budget failure reached execution or failed to roll back"
  let refunds ← checkImportUnwind unwind [("try_call", true)]
  let (charges, failures) ← checkCharges lines true
  unless failures == 2 do throw "unexpected budget failure outside import collection and settlement"
  return (charges, refunds)

/-- Check the failure before NFT frame push and the single suspended
Controller's settlement and refund. `checkCharges` replays every lane. -/
private def checkLinkedNftGrowthCut (accepted lines : List String) (cut : NftGrowthCut) :
    Except String (Nat × Nat) := do
  checkColdNftVmSetup lines
  let baseline := nftGrowthRows accepted
  let reached := nftGrowthRows lines
  let some request := reached.head? | throw "missing NFT growth request"
  let ["memory-growth", current, desired, _, remaining] := request.splitOn " "
    | throw "malformed NFT growth request"
  unless baseline.head?.any (fun row => (row.splitOn " ").take 4 == (request.splitOn " ").take 4) do
    throw "the NFT cut changed the original growth arguments"
  let bytes := growthBytes (← word current) (← word desired)
  let remaining ← word remaining
  let growthRows := reached.drop 1 |>.takeWhile (fun row => !row.startsWith "memory-growth-end ")
  let denied := "memory-growth-end Err(OutOfBoundsGrowth)"
  unless reached[growthRows.length + 1]? == some denied do throw "the NFT growth unexpectedly succeeded"
  let rejected := s!"charge 1 1 Some({bytes}) false Err(Error(Budget, ExceededLimit))"
  let settlementRejected ← match cut with
    | .guard =>
      unless growthRows.isEmpty && remaining.toNat + 1 == bytes.toNat do
        throw "NFT guard cut did not reject before its MemAlloc"
      pure false
    | .cpu =>
      let [cpu, charge] := growthRows | throw "NFT CPU cut reached another charge lane"
      let ["dimension", "1", "1", "0", _, _, _, _, limit, _, _, _, after, _] := cpu.splitOn " "
        | throw "NFT CPU cut did not run the MemAlloc CPU lane"
      unless charge == rejected && (← word limit).toNat + 1 == (← word after).toNat do
        throw "NFT CPU cut missed its calibrated threshold"
      pure true
    | .memory =>
      let [cpu, memory, charge] := growthRows | throw "NFT memory cut missed a charge lane"
      let ["dimension", "1", "0", "0", _, _, _, _, limit, _, _, _, after, _] := memory.splitOn " "
        | throw "NFT memory cut did not run the MemAlloc memory lane"
      unless cpu.startsWith "dimension 1 1 0 " && charge == rejected && remaining == bytes &&
          (← word limit) < (← word after) do
        throw "NFT memory cut did not reject the metered amount after admitting raw bytes"
      pure true
  let unwind := (reached.drop (growthRows.length + 2)).dropWhile (· == "vm-link instantiation-error")
  unless unwind.head?.any (·.startsWith "frame-abandon ") &&
      !(unwind.any (·.startsWith "frame-push ")) &&
      !(unwind.any (·.startsWith "frame-reclaim ")) &&
      unwind.any (·.startsWith "host TraceEvent::EnvRet(\"try_call\", Err(HostError: Error(Budget, ExceededLimit)") do
    throw "failed NFT instantiation did not escape the Controller's try-call"
  let some settle := unwind.find? (·.startsWith "dimension 0 1 0 ")
    | throw "missing Controller exit fuel settlement"
  let ["dimension", "0", "1", "0", rate, _, "0", "-", limit, used, _, "0", _, _] := settle.splitOn " "
    | throw "Controller exit did not settle zero iterations"
  let grant := ((← word limit).toNat - (← word used).toNat) / max (← word rate).toNat 1
  let refunds ← checkImportUnwind unwind [("try_call", settlementRejected)] grant
  unless lines.filter (·.startsWith "result ") == ["result Error(Budget, ExceededLimit)"] &&
      lines.contains "invocation-error Error(Budget, ExceededLimit)" && lines.contains "rollback restored" &&
      lines.contains "committed ledger=0 events=0" &&
      !(lines.any (·.startsWith "xdr controller-return ")) do
    throw "failed NFT instantiation did not retain the budget error and roll back"
  let (charges, failures) ← checkCharges lines true
  unless failures == (if settlementRejected then 2 else 0) do
    throw "unexpected budget failure outside the NFT growth and Controller settlement"
  return (charges, refunds)

/-- Cut the selected code entry's cold ValDeser before decoding, key
verification, code cloning, parsing or opening the NFT frame. -/
private def checkLinkedNftLedgerDeserCut (accepted lines : List String) (part : String) :
    Except String (Nat × Nat) := do
  let keyLabel := s!"vm-{part}-key"
  let rowLabel := s!"vm-{part}-row"
  let codeStart := fun rows : List String =>
    (rows.dropWhile (· != "dispatch owner_of")).dropWhile
      (fun row => !row.startsWith ("xdr " ++ keyLabel ++ " "))
  let baseline := codeStart accepted
  let reached := codeStart lines
  unless baseline.head?.isSome && reached.head? == baseline.head? do
    throw "the cold read cut changed the selected NFT ledger key"
  let [raw] ← rawPayloads rowLabel (baseline.takeWhile (fun row => !row.startsWith "memory-growth "))
    | throw "missing baseline NFT ledger row"
  let before := reached.takeWhile (fun row => !isNormalBudgetFailure row)
  let refused := s!"charge 7 1 Some({raw.size}) false Err(Error(Budget, ExceededLimit))"
  let some failed := before.getLast? | throw "missing failed ValDeser dimension"
  let ["dimension", "7", "1", "0", _, _, "1", input, limit, _, _, _, used, _] := failed.splitOn " "
    | throw "NFT ledger deserialization did not fail in its CPU lane"
  unless reached[before.length]? == some refused && (← word input).toNat == raw.size &&
      (← word limit).toNat + 1 == (← word used).toNat do
    throw "NFT ledger deserialization missed the calibrated CPU threshold"
  let unwind := reached.drop (before.length + 1)
  let expectedMark := if part == "code" then unwind.head?.any (·.startsWith "frame-abandon ")
    else !(reached.any fun row => row.startsWith "frame-mark " || row.startsWith "xdr vm-code-key ")
  unless expectedMark &&
      !(reached.any fun row => row.startsWith ("xdr " ++ rowLabel ++ " ") || row.startsWith "vm-costs " ||
        row.startsWith "memory-growth " || row.startsWith "frame-push ") &&
      unwind.any (·.startsWith "host TraceEvent::EnvRet(\"try_call\", Err(HostError: Error(Budget, ExceededLimit)") &&
      lines.filter (·.startsWith "result ") == ["result Error(Budget, ExceededLimit)"] &&
      lines.contains "rollback restored" && lines.contains "committed ledger=0 events=0" do
    throw "the ledger read failure reached NFT execution or failed to roll back"
  let refunds ← checkImportUnwind unwind [("try_call", true)]
  let (charges, failures) ← checkCharges lines true
  unless failures == 2 do throw "unexpected budget failure outside ledger decoding and Controller settlement"
  return (charges, refunds)

/-- Match the CPU-exhaustion premises of the NFT child unwind to the
recorded meter. Both zero-fuel settlements see the same exhausted CPU
dimension even though the child refund changes net memory. -/
private def checkNftCpuUnwind (beforeFailure unwind : List String) : Except String Unit := do
  let some failedDimension := beforeFailure.reverse.find? (·.startsWith "dimension ") |
    throw "the NFT cut has no reached budget dimension"
  let (tag, cpu, exceeded, _, reached) ← checkDimension failedDimension #[none, none, none, none]
  unless cpu && !tag.shadow && exceeded do
    throw "the NFT TTL cut did not exhaust normal CPU"
  let some reachedCpu := reached[0]! | throw "the NFT cut lost its CPU dimension"
  let settlements := unwind.filter (·.startsWith "dimension 0 1 0 ")
  unless settlements.length == 2 do throw "expected a CPU settlement in each suspended VM"
  for line in settlements do
    let (tag, cpu, exceeded, _, after) ← checkDimension line reached
    let some afterCpu := after[0]! | throw "the VM settlement lost its CPU dimension"
    unless cpu && exceeded && tag.iterations == 0 && tag.input.isNone &&
        sameDimension reachedCpu afterCpu do
      throw "the suspended VM changed CPU at zero-fuel settlement"
  unless unwind.any (·.startsWith
      "host TraceEvent::EnvRet(\"try_call\", Err(HostError: Error(Budget, ExceededLimit)") do
    throw "the NFT try-call did not propagate the budget error"

private def checkLinkedControllerReadCut (accepted lines : List String) (tag : String)
    (window : Option Nat := none) :
    Except String (Nat × Nat) := do
  let (charges, _) ← checkCharges lines true
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing Controller read budget failure"
  let some keyLine := beforeFailure.reverse.find? (·.startsWith "xdr cold-read-key ")
    | throw "the Controller cut did not reach a cold ledger read"
  let [key] ← payloads "cold-read-key" [keyLine] | throw "invalid Controller read key"
  let [.vector [payer, .u64 id, _, _]] ← payloads "controller-arguments" lines
    | throw "missing existing-account request"
  let usage := tag == "SpokeUsage"
  let nftOwner := tag == "Owner"
  let priorRegion := if usage then linkedControllerWriteback accepted
    else accepted.takeWhile (fun line => !isContractCall "supply" line)
  let stop := if window.isSome then "host TraceEvent::EnvRet(\"extend_contract_data_ttl\", Ok(Void))"
    else "lazy-read-decoded"
  let reference := (priorRegion.dropWhile (· != keyLine)).takeWhile (· != stop)
  let readPrefix := (beforeFailure.dropWhile (· != keyLine)).drop 1
  let reached := normalChargeRows readPrefix
  let completed := failed.replace "Err(Error(Budget, ExceededLimit))" "Ok(())"
  unless !reference.isEmpty &&
      (normalChargeRows reference).take (reached.length + 1) == reached ++ [completed] &&
      (← payloads "controller-arguments" accepted) == (← payloads "controller-arguments" lines) do
    throw "the CPU cut did not match the baseline Controller read"
  if let some ttl := window then
    let calls := readPrefix.filter (·.startsWith "host TraceEvent::EnvCall(\"extend_contract_data_ttl\",")
    let [call] := calls | throw "the cut missed the read-side renewal import"
    let threshold := if nftOwner then 501120 else 518400
    unless call.endsWith s!"Persistent, U32({threshold}), U32({ttl})])" &&
        readPrefix.contains "lazy-read-decoded" && !readPrefix.contains stop &&
        normalChargeRows reference == reached ++ [completed] do
      throw "the CPU cut did not stop on the final TTL charge after decoding"
    let keyConversion := ((reference.dropWhile (· != call)).dropWhile (· != "storage-key-begin"))
      |>.takeWhile (· != "storage-key-ready")
    let some conversion := NativeControllerStorage.storageKeyCharges 100 key
      | throw "unsupported Controller renewal key"
    unless (← payloads "converted-storage-key" keyConversion) == [key] &&
        normalChargeRows keyConversion == conversionChargeRows
          (conversion ++ [(NativeStorageProtocol28.NativeStorageHas.KeyAllocationMir.kind,
            NativeStorageProtocol28.NativeStorageHas.KeyAllocationMir.input)]) do
      throw "the Controller read renewal key conversion differs from the model"
  else
    unless failed.startsWith "charge 7 1 Some(" && !readPrefix.contains "lazy-read-decoded" do
      throw "the CPU cut did not stop at the matched first ValDeser"
  if usage then
    let .vector [.symbol tag, _, _] := key | throw "expected a spoke usage key"
    let writeback := linkedControllerWriteback beforeFailure
    unless tag == "SpokeUsage".toUTF8 && !writeback.isEmpty &&
        (← storagePairs "write-key" "write-value" writeback).isEmpty do
      throw "the cut missed the usage read after Pool return and before Controller writes"
  else
    let expected :=
      if nftOwner then RuntimeVal.vector [.symbol tag.toUTF8, .u32 (BitVec.ofNat 32 id.toNat)]
      else if tag == "PositionManager" then RuntimeVal.vector [.symbol tag.toUTF8, payer]
      else ControllerSupplyHost.accountKey tag ⟨id⟩
    unless key == expected && !(beforeFailure.any (isContractCall "supply")) &&
        (!nftOwner || beforeFailure.contains "dispatch owner_of" && id.toNat < 2 ^ 32) &&
        (tag != "AccountMeta" || !beforeFailure.contains "dispatch owner_of") do
      throw "the account read cut reached the wrong key or a later child call"
  let outstanding := lines.drop (beforeFailure.length + 1)
  let unwind := outstanding.takeWhile (· != "rollback restored")
  let importName := if window.isSome then "extend_contract_data_ttl" else "get_contract_data"
  let imports := if nftOwner then [(importName, true), ("try_call", true)] else [(importName, true)]
  let refunds ← checkImportUnwind unwind imports
  if nftOwner then checkNftCpuUnwind beforeFailure unwind
  unless outstanding.contains "rollback restored" &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      unwind.filter (·.startsWith "final-event contract ") ==
        List.replicate (if usage then 3 else 0) "final-event contract FromFailedCall" &&
      (outstanding.contains "finalization-error Error(Budget, ExceededLimit)" ||
        outstanding.contains "result Error(Budget, ExceededLimit)" &&
        outstanding.contains "committed ledger=0 events=0") &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the failed Controller read did not restore storage, TTLs and events"
  return (charges, refunds)

private def checkLinkedIsolationCut (accepted lines : List String) (stateCut memoryCut : Bool) :
    Except String (Nat × Nat) := do
  let (charges, failures) ← checkCharges lines true
  unless failures > 0 do throw "isolation cut did not exhaust the normal budget"
  let args ← payloads "controller-arguments" lines
  unless args == (← payloads "controller-arguments" accepted) do
    throw "the budget cut changed the accepted Controller request"
  let [.vector [payer, .u64 0, .u32 _, .vector [.vector [first, _], .vector [second, _]]]] := args
    | throw "expected a new-account two-market request"
  let params := fun market => RuntimeVal.vector [.symbol "Params".toUTF8, market]
  let state := fun market => RuntimeVal.vector [.symbol "State".toUTF8, market]
  let expected := if stateCut then state second else params second
  let fields := [params first, state first, params second, state second]
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing normal budget failure"
  unless failed.startsWith "charge 7 1 Some(" do throw "first normal failure was outside ValDeser"
  let some offset := beforeFailure.reverse.findIdx? (·.startsWith "xdr cold-read-key ")
    | throw "budget failed without a reached cold row"
  let preceding := beforeFailure.take (beforeFailure.length - offset - 1)
  let openRead := beforeFailure.drop preceding.length
  unless (← payloads "cold-read-key" openRead) == [expected] &&
      !openRead.contains "lazy-read-decoded" do
    throw "budget failed outside the specified isolation row"
  let completed ← marketCacheReads preceding
  let expectedPrefix := [params first, state first] ++ if stateCut then [params second] else []
  unless completed.filter (fun (key, _, _) => fields.contains key) == expectedPrefix.map (·, true, 1) do
    throw "the native isolation cut lost or reordered completed cold reads"
  let [["dimension", "7", "1", "0", _, _, "1", _, cpuLimitText, _, _, _, cpuUsedText, _]] :=
    (openRead.filter (·.startsWith "dimension 7 1 0 ")).map (·.splitOn " ")
    | throw "missing CPU counter at the failed ValDeser"
  let cpuLimit ← word cpuLimitText
  let cpuUsed ← word cpuUsedText
  let memory := openRead.filter (·.startsWith "dimension 7 0 0 ")
  let grant ← if memoryCut then do
      let [["dimension", "7", "0", "0", _, _, "1", _, memLimitText, _, _, _, memUsedText, _]] :=
        memory.map (·.splitOn " ") | throw "missing memory counter at the failed ValDeser"
      let memLimit ← word memLimitText
      let memUsed ← word memUsedText
      unless cpuUsed ≤ cpuLimit && memLimit.toNat + 1 == memUsed.toNat do
        throw "isolation cut missed the calibrated memory threshold"
      let some fuelRecord := beforeFailure.find? (·.startsWith "dimension 0 1 0 ")
        | throw "missing CPU fuel cost model"
      let "dimension" :: "0" :: "1" :: "0" :: rate :: _ := fuelRecord.splitOn " "
        | throw "invalid CPU fuel cost model"
      pure ((cpuLimit.toNat - cpuUsed.toNat) / max (← word rate).toNat 1)
    else do
      unless memory.isEmpty && cpuLimit.toNat + 1 == cpuUsed.toNat do
        throw "CPU failure charged memory or missed the calibrated CPU threshold"
      pure 0
  let dispatches := lines.filter (·.startsWith "dispatch ")
  unless dispatches == ["dispatch supply", "dispatch mint", "dispatch get_sync_data", "dispatch get_sync_data"] do
    throw "isolation did not stop before token funding and Pool Supply"
  let eventCall := fun (line : String) => line.startsWith "host TraceEvent::EnvCall(\"contract_event\","
  let mint := ((beforeFailure.dropWhile (· != "dispatch mint")).takeWhile (· != "dispatch get_sync_data"))
  unless (beforeFailure.filter eventCall).length == 1 && (mint.filter eventCall).length == 1 do
    throw "the only contract event before the isolation failure must come from the NFT mint"
  let inner := beforeFailure.reverse.takeWhile (· != "dispatch get_sync_data")
  let caller := beforeFailure.take (beforeFailure.length - inner.length - 1)
  unless inner.find? isImportFuelReset == some "import-fuel-reset get_contract_data" &&
      caller.reverse.find? isImportFuelReset == some "import-fuel-reset call" do
    throw "the two interrupted imports did not settle their fuel before entering the Host"
  let outstanding := (lines.drop (beforeFailure.length + 1))
  let unwind := outstanding.takeWhile (· != "rollback restored")
  let finalization := outstanding.drop (unwind.length + 1)
  let refunds ← checkImportUnwind unwind [("get_contract_data", true), ("call", !memoryCut)] grant
  unless outstanding.contains "rollback restored" &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the isolation cut did not unwind to the original ledger and empty committed events"
  let contractEvents := unwind.filter (·.startsWith "final-event contract ")
  unless contractEvents == ["final-event contract FromFailedCall"] do
    throw "rollback did not retain the failed mint as the only contract event"
  let topics := "finalizer-topics FromFailedCall"
  let beforeTopics := finalization.takeWhile (· != topics)
  let afterTopics := finalization.drop (beforeTopics.length + 1)
  unless (beforeTopics.filter isNormalBudgetFailure).isEmpty &&
      finalization.filter (·.startsWith "finalizer-topics ") == [topics] do
    throw "the finalizer did not externalize the failed mint"
  if memoryCut then
    let expected := NativeMintFinalization.mintCharges.map fun (kind, input) =>
      let tag := input.map (fun size => s!"Some({size})") |>.getD "None"
      s!"charge {kind.val} 1 {tag} false Ok(())"
    unless (afterTopics.filter (fun row => row.startsWith "charge " && row.endsWith " false Ok(())")) ==
        expected && !finalization.any isNormalBudgetFailure &&
        finalization.contains "result Error(Budget, ExceededLimit)" &&
        finalization.contains "committed ledger=0 events=0" &&
        !finalization.any (·.startsWith "finalization-error ") do
      throw "memory refunds did not allow finalization to preserve the original error"
    let [.u64 accountId] ← payloads "controller-return" accepted
      | throw "missing accepted account ID"
    let topics ← payloads "event-topic" finalization
    let data ← payloads "event-data" finalization
    unless topics == [.symbol "mint".toUTF8, payer] &&
        data == [.map [(.symbol "token_id".toUTF8, .u32 (BitVec.ofNat 32 accountId.toNat))]] do
      throw "the finalized event does not match the Position NFT mint"
  else
    let visit := "charge 5 1 None false Err(Error(Budget, ExceededLimit))"
    unless afterTopics.filter (fun line => line.startsWith "charge " || line.startsWith "finalization-error ") ==
        [visit, "finalization-error Error(Budget, ExceededLimit)"] do
      throw "the failed event's topics did not cause the finalizer's VisitObject error"
  return (charges, refunds)

private def checkLinkedPoolWriteCut (accepted lines : List String) : Except String (Nat × Nat) := do
  let (charges, _) ← checkCharges lines true
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing Pool write budget failure"
  let pool := linkedPoolCall beforeFailure
  let reference := (linkedPoolCall accepted).takeWhile (fun line => !isCallReturn line)
  let writeCall := (·.startsWith "host TraceEvent::EnvCall(\"put_contract_data\",")
  let writeReturn := (·.startsWith "host TraceEvent::EnvRet(\"put_contract_data\",")
  unless !pool.isEmpty && !pool.any isCallReturn && (pool.filter writeCall).length == 2 &&
      pool.filter writeReturn == ["host TraceEvent::EnvRet(\"put_contract_data\", Ok(Void))"] do
    throw "the budget cut did not reach the second Pool write after the first succeeded"
  unless (← payloads "controller-arguments" lines) == (← payloads "controller-arguments" accepted) &&
      (beforeFailure.filter (·.startsWith "sac-balance ")) == (accepted.filter (·.startsWith "sac-balance ")) &&
      (← payloads "write-key" pool) == (← payloads "write-key" reference) &&
      (← payloads "write-value" pool) == (← payloads "write-value" reference) do
    throw "the rejected execution changed the request, measured receipts, or extracted Pool write payloads"
  let normalCpu := fun row : String =>
    match row.splitOn " " with
    | ["dimension", _, "1", "0", _, _, _, _, _, before, _, _, after, _] => before != after
    | _ => false
  let referenceWrite := (reference.reverse.dropWhile (fun row => !writeReturn row))
    |>.takeWhile (fun row => !writeCall row)
  let some referenceCharge := referenceWrite.find? normalCpu | throw "missing CPU charge in the accepted write"
  let some failedCharge := pool.reverse.find? normalCpu | throw "missing CPU charge in the rejected write"
  let expected := referenceCharge.splitOn " "
  let actual := failedCharge.splitOn " "
  let ["dimension", kind, _, _, _, _, iterations, input, limit, _, _, _, consumed, _] := actual
    | throw "invalid rejected write charge"
  let consumedCpu ← word consumed
  let cpuLimit ← word limit
  let chargeInput := if input == "-" then "None" else s!"Some({input})"
  unless actual.take 8 == expected.take 8 && actual.drop 9 == expected.drop 9 &&
      cpuLimit.toNat + 1 == consumedCpu.toNat &&
      failed == s!"charge {kind} {iterations} {chargeInput} false Err(Error(Budget, ExceededLimit))" do
    throw "second Pool write did not hit the calibrated CPU threshold"
  let unwind := (lines.drop (beforeFailure.length + 1)).takeWhile (· != "rollback restored")
  let refunds ← checkImportUnwind unwind [("put_contract_data", true), ("call", true)]
  let eventCall := (·.startsWith "host TraceEvent::EnvCall(\"contract_event\",")
  unless lines.contains "rollback restored" &&
      unwind.any (·.startsWith "host TraceEvent::EnvRet(\"put_contract_data\", Err(HostError: Error(Budget, ExceededLimit)") &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      !pool.any eventCall && (beforeFailure.filter eventCall).length == 3 &&
      unwind.filter (·.startsWith "final-event contract ") == List.replicate 3 "final-event contract FromFailedCall" &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the failed Pool write did not roll back the invocation and its three staged events"
  return (charges, refunds)

private def checkLinkedPoolEventCut (accepted lines : List String) : Except String (Nat × Nat) := do
  let (charges, _) ← checkCharges lines true
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing Pool event budget failure"
  let pool := linkedPoolCall (beforeFailure ++ [failed])
  let reference := (linkedPoolCall accepted).takeWhile (fun line => !isCallReturn line)
  let writeReturn := "host TraceEvent::EnvRet(\"put_contract_data\", Ok(Void))"
  let writes := (pool.takeWhile fun line => !batchEventCall line).filter (· == writeReturn)
  let denied := "charge 2 1 Some(49) false Err(Error(Budget, ExceededLimit))"
  unless writes.length == 2 && (pool.filter batchEventCall).length == 1 &&
      !pool.any isCallReturn && failed == denied &&
      recordedBatchAppendCharges pool == batchAppendCharges.dropLast ++ [denied] do
    throw "the budget cut missed the final batch event copy after both completed writes"
  unless (← payloads "controller-arguments" lines) == (← payloads "controller-arguments" accepted) &&
      (beforeFailure.filter (·.startsWith "sac-balance ")) == (accepted.filter (·.startsWith "sac-balance ")) &&
      (← payloads "write-key" pool) == (← payloads "write-key" reference) &&
      (← payloads "write-value" pool) == (← payloads "write-value" reference) do
    throw "the failed event execution changed the request, receipts, or Pool write payloads"
  let unwind := (lines.drop (beforeFailure.length + 1)).takeWhile (· != "rollback restored")
  let refunds ← checkImportUnwind unwind [("contract_event", true), ("call", true)]
  unless lines.contains "rollback restored" &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      unwind.filter (·.startsWith "final-event contract ") == List.replicate 3 "final-event contract FromFailedCall" &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the failed append did not restore the invocation savepoint"
  return (charges, refunds)

private def checkLinkedControllerWriteCut (accepted lines : List String) (conversionCut : Bool := false) (warm : Bool := false) : Except String (Nat × Nat) := do
  let (charges, _) ← checkCharges lines true
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing Controller write budget failure"
  let controller := linkedControllerWriteback beforeFailure
  let reference := linkedControllerWriteback accepted
  let writeCall := (·.startsWith "host TraceEvent::EnvCall(\"put_contract_data\",")
  let writeReturn := "host TraceEvent::EnvRet(\"put_contract_data\", Ok(Void))"
  let referenceWrite := (reference.reverse.dropWhile (· != writeReturn)).takeWhile (fun row => !writeCall row)
  let reachedWrite := controller.reverse.takeWhile (fun row => !writeCall row)
  let writeKind := if warm then "write" else "insert"
  let keyLabel := writeKind ++ "-key"
  let valueLabel := writeKind ++ "-value"
  let cutoff := if conversionCut then "charge 2 1 Some(16) false " else "charge 3 1 Some(36) false "
  let expected := if conversionCut then
    normalChargeRows (referenceWrite.reverse.takeWhile (fun line => !line.startsWith ("xdr " ++ keyLabel ++ " ")))
    else normalChargeRows referenceWrite.reverse
  unless controller.countP writeCall == 3 && controller.count writeReturn == 2 &&
      !controller.any batchEventCall && expected == normalChargeRows reachedWrite.reverse ++ [cutoff ++ "Ok(())"] &&
      failed == cutoff ++ "Err(Error(Budget, ExceededLimit))" do
    throw "the budget cut missed the final charge of the selected Controller write phase"
  unless (← payloads "controller-arguments" lines) == (← payloads "controller-arguments" accepted) &&
      (beforeFailure.filter (·.startsWith "sac-balance ")) == (accepted.filter (·.startsWith "sac-balance ")) do
    throw "the Controller cut changed the request or token receipts"
  let keys ← payloads keyLabel controller
  let values ← payloads valueLabel controller
  let expectedCount := if conversionCut then 2 else 3
  unless keys.length == expectedCount && values.length == expectedCount &&
      keys == (← payloads keyLabel reference).take expectedCount &&
      values == (← payloads valueLabel reference).take expectedCount do
    throw "the reached Controller write payloads differ from the successful run"
  if conversionCut then
    let [key] ← payloads keyLabel referenceWrite | throw "missing accepted position-map key"
    let [value] ← payloads valueLabel referenceWrite | throw "missing accepted position-map value"
    let expected := if warm then NativeControllerStorage.fromHostCharges 100 value
      else NativeControllerStorage.freshEntryCharges 100 key value
    let some conversion := expected | throw "unsupported Controller position-map conversion"
    let marker := if warm then "replacement-conversion-begin" else "fresh-conversion-begin"
    let reachedConversion := (reachedWrite.reverse.dropWhile (· != marker)).drop 1
    unless !reachedConversion.isEmpty &&
        normalChargeRows reachedConversion ++ [cutoff ++ "Ok(())"] == conversionChargeRows conversion do
      throw "the failed position-map conversion does not match the typed charge program"
  if warm then
    let [key] ← payloads "warm-read-key" reachedWrite | throw "the failed replacement was not warm"
    let [referenceKey] ← payloads keyLabel referenceWrite | throw "missing successful replacement key"
    unless key == referenceKey && (← payloads "cold-read-key" reachedWrite).isEmpty do
      throw "the failed write did not reuse the original decoded map"
  let outstanding := lines.drop (beforeFailure.length + 1)
  let unwind := outstanding.takeWhile (· != "rollback restored")
  let finalization := outstanding.drop (unwind.length + 1)
  let refunds ← checkImportUnwind unwind [("put_contract_data", true)]
  unless outstanding.contains "rollback restored" &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      unwind.any (·.startsWith "host TraceEvent::EnvRet(\"put_contract_data\", Err(HostError: Error(Budget, ExceededLimit)") &&
      unwind.filter (·.startsWith "final-event contract ") == List.replicate (if warm then 3 else 4) "final-event contract FromFailedCall" &&
      finalization.filter (·.startsWith "finalization-error ") == ["finalization-error Error(Budget, ExceededLimit)"] &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the Controller write failure did not restore the invocation savepoint"
  return (charges, refunds)

private def checkLinkedControllerEventCut (accepted lines : List String) : Except String (Nat × Nat) := do
  let (charges, _) ← checkCharges lines true
  let beforeFailure := lines.takeWhile (fun line => !isNormalBudgetFailure line)
  let some failed := lines[beforeFailure.length]? | throw "missing Controller event budget failure"
  let cut := beforeFailure ++ [failed]
  let controller := linkedControllerWriteback cut
  let reference := linkedControllerWriteback accepted
  let pool := (linkedPoolCall cut).takeWhile (fun line => !isCallReturn line)
  let writeReturn := "host TraceEvent::EnvRet(\"put_contract_data\", Ok(Void))"
  let writes := fun frame : List String =>
    (frame.takeWhile fun line => !batchEventCall line).filter (· == writeReturn)
  let denied := "charge 2 1 Some(49) false Err(Error(Budget, ExceededLimit))"
  unless (writes controller).length == 3 && writes controller == writes reference &&
      (controller.filter batchEventCall).length == 1 && failed == denied &&
      recordedBatchAppendCharges pool == batchAppendCharges &&
      recordedBatchAppendCharges controller == batchAppendCharges.dropLast ++ [denied] do
    throw "the cut missed the final Controller event copy after Pool return and three Controller writes"
  let keys ← payloads "insert-key" controller
  let values ← payloads "insert-value" controller
  unless keys.length == 3 && values.length == 3 &&
      keys == (← payloads "insert-key" reference) && values == (← payloads "insert-value" reference) do
    throw "the Controller cut changed the typed storage inserts"
  unless (← payloads "controller-arguments" lines) == (← payloads "controller-arguments" accepted) &&
      (beforeFailure.filter (·.startsWith "sac-balance ")) == (accepted.filter (·.startsWith "sac-balance ")) do
    throw "the Controller cut changed the request or token receipts"
  let outstanding := lines.drop (beforeFailure.length + 1)
  let unwind := outstanding.takeWhile (· != "rollback restored")
  let finalization := outstanding.drop (unwind.length + 1)
  let refunds ← checkImportUnwind unwind [("contract_event", true)]
  unless lines.contains "rollback restored" &&
      unwind.contains "invocation-error Error(Budget, ExceededLimit)" &&
      unwind.filter (·.startsWith "final-event contract ") == List.replicate 4 "final-event contract FromFailedCall" &&
      (← payloads "controller-return" lines).isEmpty do
    throw "the Controller event failure did not restore the invocation savepoint"
  unless finalization.filter (·.startsWith "finalization-error ") == ["finalization-error Error(Budget, ExceededLimit)"] &&
      !finalization.any (·.startsWith "result ") do
    throw "the CPU cut did not propagate the native Budget finalization error"
  return (charges, refunds)

private def isControllerSupplyEvent : RuntimeVal → Bool
  | .vector [.u64 _, .vector [_, .u32 _, .u32 _], .vector [.vector _], .vector []] => true
  | _ => false

private def checkLinkedControllerLeg (lines : List String) (committed : Bool) : Except String Leg := do
  let [.vector [payer, .u64 id, .u32 _, .vector [.vector [market, .int128 .signed request]]]] ←
    payloads "controller-arguments" lines | throw "missing single signed Controller payment"
  let [.vector [sender, .contractAddress _, .int128 .signed sent]] ← payloads "transfer-arguments" lines
    | throw "missing signed token transfer arguments"
  let .map [(.symbol assetField, asset), (.symbol hubField, .u32 hub)] := market
    | throw "missing payment market"
  let [token] ← payloads "token-contract" lines | throw "missing signed token address"
  unless id == 0 && sender == payer && sent == request && token == asset &&
      assetField == "asset".toUTF8 && hubField == "hub_id".toUTF8 do
    throw "signed transfer does not match the new account payment"
  let poolCall := linkedPoolCall lines
  let beforePool := lines.takeWhile (fun line => !isContractCall "supply" line)
  let receiptSteps := beforePool.filterMap fun line =>
    if isContractCall "balance" line || isContractCall "transfer" line then some line
    else if line.startsWith "sac-balance " then some line
    else none
  let [readBefore, pre, move, readAfter, post] := receiptSteps
    | throw "expected a balance, transfer and balance before Pool Supply"
  unless isContractCall "balance" readBefore && isContractCall "transfer" move &&
      isContractCall "balance" readAfter do
    throw "receipt calls are out of order"
  let ["sac-balance", pre] := pre.splitOn " " | throw "missing pre-transfer balance"
  let ["sac-balance", post] := post.splitOn " " | throw "missing post-transfer balance"
  let some pre := pre.toInt? | throw "invalid pre-transfer balance"
  let some post := post.toInt? | throw "invalid post-transfer balance"
  let amount := post - pre
  unless 0 < amount && amount == sent.toInt do throw "unexpected measured stellar asset receipt"
  let key : Key := ⟨⟨hub⟩, 0⟩
  let entry : Entry := ⟨⟨⟨0#i128⟩, ⟨BitVec.ofInt 128 amount⟩, key⟩⟩
  let [leg] := legSections (poolCall.takeWhile (fun line => !isCallReturn line))
    | throw "expected one Pool state write in the Supply child call"
  let some returned := (poolCall.dropWhile (fun line => !isCallReturn line)).head?
    | throw "missing Pool return"
  unless returned.startsWith "host TraceEvent::EnvRet(\"call\", Ok(Vec(" do
    throw "Pool child call did not return mutations"
  let checked ← checkLeg leg (entryVal (fun _ => asset) entry)
  let events ← payloads "event-data" lines
  unless events.contains (.vector [checked.snapshot]) do
    throw "the linked Pool snapshot differs from the extracted accounting"
  unless events.any isControllerSupplyEvent == committed do
    throw "unexpected Controller batch event"
  return checked

private def ledgerRows (label : String) (lines : List String) : Except String GuestLedger.Store := do
  let values ← payloads label lines
  let rows ← values.mapM fun value =>
    match value with
    | .vector [.contractAddress id, key, value, .u32 ttl] =>
      .ok (⟨id, .persistent, key⟩, ⟨value, some (UInt32.ofNat ttl.toNat)⟩)
    | _ => .error "expected a persistent ledger row and live-until ledger"
  unless (rows.map Prod.fst).Nodup do throw "duplicate captured ledger slots"
  return fun slot => (rows.find? fun row => decide (row.1 = slot)).map Prod.snd

private def checkLinkedLedger (lines rejected : List String) (leg capRejected : Leg) : Except String Unit := do
  let [.vector [payer, .u64 _, .u32 spoke, _]] ← payloads "controller-arguments" lines
    | throw "missing Controller writeback arguments"
  let [.contractAddress controller] ← payloads "controller-contract" lines
    | throw "missing Controller contract"
  let [.contractAddress nft] ← payloads "position-nft-contract" lines
    | throw "missing Position NFT contract"
  let [.contractAddress pool] ← payloads "pool-contract" lines | throw "missing configured Pool contract"
  let [.vector [_, recipient, _]] ← payloads "transfer-arguments" lines
    | throw "missing signed transfer destination"
  unless recipient == .contractAddress pool do throw "the transfer destination differs from the Pool"
  let [.u64 id] ← payloads "controller-return" lines | throw "missing returned account ID"
  let [.vector [.u32 sequence, .u32 maxTtl, .u32 persistentTtl]] ← payloads "storage-clock" lines
    | throw "missing storage clock"
  let maxLive := sequence.toNat + (maxTtl.toNat - 1)
  let minLive := sequence.toNat + (persistentTtl.toNat - 1)
  unless minLive ≤ maxLive && maxLive < 2 ^ 32 && controller != nft && controller != pool && nft != pool do
    throw "invalid ledger bounds or storage namespaces"
  let ctx : GuestLedger.Context := {
    storage := {
      currentContract := controller
      footprint := fun _ => some .readWrite
      temporaryMinLiveUntil := 0
      persistentMinLiveUntil := UInt32.ofNat minLive }
    time := ⟨UInt32.ofNat sequence.toNat, UInt32.ofNat maxLive⟩
    source := 0 }
  let before ← ledgerRows "ledger-before" lines
  let after ← ledgerRows "ledger-after" lines
  let (hub, asset) ← marketAsset leg.key
  let market : Key := ⟨⟨hub⟩, 0⟩
  let address := fun _ : Nat => asset
  let account : U64 := ⟨id⟩
  let spoke : U32 := ⟨spoke⟩
  let metadata := ctx.storage.slot .persistent (ControllerSupplyHost.accountKey "AccountMeta" account)
  let positionKey := ctx.storage.slot .persistent (ControllerSupplyHost.supplyPositionsKey account)
  let usageKey := ctx.storage.slot .persistent (ControllerSupplyHost.spokeUsageKey address spoke market)
  let nftStorage := { ctx.storage with currentContract := nft }
  let ownerKey := .vector [.symbol "Owner".toUTF8, .u32 (BitVec.ofNat 32 id.toNat)]
  let ownerSlot := nftStorage.slot .persistent ownerKey
  unless id.toNat < 2 ^ 32 && (before metadata).isNone && (before positionKey).isNone &&
      (before ownerSlot).isNone do
    throw "the linked writeback fixture must begin with a new account"
  let some mutation := decodeMutation leg.mutation | throw "missing extracted Pool mutation"
  let .ok (listing, cap) := ControllerSupplyHost.admittedSupplyListing ctx address before spoke market
    | throw "could not read the native listing and cap"
  let .ok (oldUsage, readStore) := ControllerSupplyHost.readSupplyUsage ctx address before spoke market
    | throw "could not read the starting spoke usage"
  let env : controller_aeneas.aeneas_soroban_shim.Env := default
  let .ok updated := ControllerSupplyHost.updateSupplyUsage env oldUsage mutation.position.scaled_amount cap mutation
    | throw "extracted spoke accounting rejected the accepted mutation"
  let [.vector [rejectedPayer, .u64 0, .u32 rejectedSpoke, _]] ← payloads "controller-arguments" rejected
    | throw "missing rejected Controller writeback arguments"
  unless rejectedPayer == payer && rejectedSpoke == spoke.bv do
    throw "the rejected invocation selected a different caller or spoke"
  let rejectedBefore ← payloads "ledger-before" rejected
  let rejectedAfter ← payloads "ledger-after" rejected
  let capStart ←
    if rejectedBefore.isEmpty && rejectedAfter.isEmpty then pure before
    else do
      unless !rejectedBefore.isEmpty && rejectedAfter == rejectedBefore do
        throw "the rejected Supply changed the captured ledger or TTLs"
      let start ← ledgerRows "ledger-before" rejected
      let poolSlot := { ctx.storage with currentContract := pool }.slot .persistent capRejected.key
      unless Storage.valueAt start poolSlot == some capRejected.previous do
        throw "the rejected Pool read does not match the captured pre-invocation row"
      pure start
  let .ok (_, rejectedCap) := ControllerSupplyHost.admittedSupplyListing ctx address capStart spoke market
    | throw "could not read the rejected invocation's listing and cap"
  let .ok (rejectedUsage, _) := ControllerSupplyHost.readSupplyUsage ctx address capStart spoke market
    | throw "could not read the rejected invocation's starting spoke usage"
  let some capMutation := decodeMutation capRejected.mutation | throw "missing rejected Pool mutation"
  let .error (.hostError 0 311) :=
    ControllerSupplyHost.updateSupplyUsage env rejectedUsage capMutation.position.scaled_amount rejectedCap capMutation
    | throw "extracted spoke accounting disagrees with the rejection"
  let initial : controller_aeneas.types.AccountPosition :=
    ⟨mutation.position.scaled_amount, listing.liquidation_threshold, listing.liquidation_bonus,
      listing.loan_to_value, listing.liquidation_fees⟩
  let .ok risk := (controller_aeneas.risk.position_params.refresh_listed_supply_params env initial listing true).match
    | throw "could not refresh risk for the new account"
  let .ok positions := ControllerSupplyHost.mergeSupplyPosition address market risk []
    | throw "could not encode the extracted supply position"
  let .ok created := ControllerSupplyCreation.writeNewSupplyMetadata ctx readStore account spoke
    | throw "could not stage the new Controller metadata"
  let .ok written := ControllerSupplyHost.persistSupplyRows ctx address created account spoke
    [(market, updated)] positions
    | throw "could not stage the Controller writeback"
  let .ok minted := Storage.putContractData nftStorage before .persistent ownerKey payer
    | throw "could not stage the NFT owner"
  let .ok renewed := Storage.extendContractDataTtl nftStorage minted ctx.time .persistent ownerKey 518400 2073600
    | throw "could not renew the NFT owner key"
  unless [metadata, positionKey, usageKey].all (fun slot => decide (written slot = after slot)) &&
      decide (renewed ownerSlot = after ownerSlot) do
    throw "native Controller or NFT ledger values and TTLs differ from the model"

  let poolStorage := { ctx.storage with currentContract := pool }
  let poolParams := poolStorage.slot .persistent (paramsKey address market)
  let poolState := poolStorage.slot .persistent leg.key
  unless Storage.valueAt before poolState == some leg.previous do
    throw "the native ledger and Pool read disagree on the initial State"
  let .ok liveMarket := renewMarket poolStorage ctx.time address before market
    | throw "could not renew the Pool market"
  let .ok writtenMarket := Storage.putContractData poolStorage liveMarket .persistent leg.key leg.written
    | throw "could not stage the Pool State"
  unless [poolParams, poolState].all (fun slot => decide (writtenMarket slot = after slot)) do
    throw "native Pool Params or State differs from the modeled write and TTLs"

  let .ok owner := StellarAsset.address payer | throw "invalid Controller event owner"
  let writeback : ControllerSupplyHost.SupplyWriteback := ⟨account, owner, spoke, 0#u32, [], [], []⟩
  let entry : Entry := ⟨⟨⟨0#i128⟩, mutation.actual_amount, market⟩⟩
  let expectedEvent := ControllerSupplyHost.supplyBatchData address writeback [entry] [⟨mutation, risk⟩]
  let events ← payloads "event-data" lines
  let updates := events.filter isControllerSupplyEvent
  unless !updates.isEmpty && updates.all (· == expectedEvent) do
    throw "native Controller batch event differs from the modeled position and risk fields"

private def checkLinkedController (lines : List String) : Except String (List (String × Nat × Nat)) := do
  let accepted := traceSection "signed-controller-accepted" lines
  let rejected := traceSection "signed-controller-rejected" lines
  let (okCharges, okRefunds) ← checkSignedMeter accepted
  let (errorCharges, errorRefunds) ← checkSignedMeter rejected
  let committed ← observedNonce accepted
  let rolledBack ← observedNonce rejected
  let committedTtl ← checkNonceWrite accepted committed true
  let rolledBackTtl ← checkNonceWrite rejected rolledBack false
  unless committed.1 == rolledBack.1 && committedTtl == rolledBackTtl do
    throw "Controller retry changed the nonce or TTL"
  let ttl := UInt32.ofNat (← word committedTtl).toNat
  checkSignedAuthorization accepted none (.ok (some ttl)) true
  checkSignedAuthorization rejected none (.ok (some ttl)) true
  let committedLeg ← checkLinkedControllerLeg accepted true
  let rejectedLeg ← checkLinkedControllerLeg rejected false
  unless committedLeg.key == rejectedLeg.key && committedLeg.previous == rejectedLeg.previous do
    throw "the rejected Controller call changed the Pool rows seen by the retry"
  checkLinkedLedger accepted rejected committedLeg rejectedLeg
  let [.u64 id] ← payloads "controller-return" accepted | throw "missing Controller return"
  unless id == 1 && rejected.contains "result Error(Contract, #311)" &&
      (← payloads "controller-return" rejected).isEmpty do
    throw "unexpected public Controller result"
  let results := [("signed-controller-accepted", okCharges, okRefunds),
    ("signed-controller-rejected", errorCharges, errorRefunds)]
  if !lines.contains "begin signed-controller-exhausted" then return results
  let exhausted := traceSection "signed-controller-exhausted" lines
  if !exhausted.any (·.startsWith "auth-digest ") then
    let (charges, failures) ← checkCharges exhausted true
    let payload := fun (trace : List String) => trace.dropWhile (· != "auth-payload-begin")
      |>.filter (fun line => line.startsWith "charge " && (line.splitOn " ").getD 4 "" == "false")
    let native := payload exhausted
    let prefixCharges := native.takeWhile (fun line => !line.endsWith "Err(Error(Budget, ExceededLimit))")
    let some failed := native[prefixCharges.length]? | throw "missing native payload budget error"
    let baseline := payload rejected
    let writing := failed.startsWith "charge 6 1 Some("
    let hashing := failed.startsWith "charge 8 1 Some("
    unless !native.isEmpty && failures > 0 && prefixCharges == baseline.take prefixCharges.length &&
        (writing || hashing) &&
        baseline[prefixCharges.length]? == some (failed.replace "Err(Error(Budget, ExceededLimit))" "Ok(())") &&
        exhausted.contains "result Error(Budget, ExceededLimit)" &&
        (← observedNonce exhausted) == rolledBack &&
        !exhausted.any (·.startsWith "nonce-put ") && (legSections exhausted).isEmpty &&
        (← payloads "event-data" exhausted).isEmpty do
      throw "the native payload cutoff diverged or reached an effect after the failure"
    let refunds := (exhausted.filter (·.startsWith "refund ")).length
    let label := if writing then "signed-controller-xdr-cut" else "signed-controller-sha256-cut"
    return results ++ [(label, charges, refunds)]
  let (budgetCharges, budgetRefunds) ← checkSignedMeter exhausted true
  unless (← observedNonce exhausted) == rolledBack &&
      (← checkNonceWrite exhausted rolledBack false) == rolledBackTtl do
    throw "the budget failure changed the nonce or TTL"
  checkSignedAuthorization exhausted none (.ok (some ttl)) true
  let exhaustedLeg ← checkLinkedControllerLeg exhausted false
  unless exhaustedLeg.key == rejectedLeg.key && exhaustedLeg.previous == rejectedLeg.previous &&
      exhaustedLeg.written == rejectedLeg.written do
    throw "the budget failure followed a different Pool write"
  let afterPool := (linkedPoolCall exhausted).dropWhile (fun line => !isCallReturn line)
  let beforePoolReturn := exhausted.take (exhausted.length - afterPool.length)
  unless exhausted.contains "result Error(Budget, ExceededLimit)" &&
      !beforePoolReturn.any isNormalBudgetFailure && afterPool.any isNormalBudgetFailure &&
      (← payloads "controller-return" exhausted).isEmpty do
    throw "expected a native budget cut after the successful Pool call"
  let beforeFailure := afterPool.takeWhile (fun line => !isNormalBudgetFailure line)
  let unwind := afterPool.drop (beforeFailure.length + 1)
  if let some first := unwind.head? then
    if let ["host TraceEvent::EnvRet(", importName, suffix] := first.splitOn "\"" then
      if suffix.startsWith ", Err(HostError: Error(Budget, ExceededLimit)" then
        unless beforeFailure.reverse.find? isImportFuelReset == some s!"import-fuel-reset {importName}" do
          throw "the failing Controller import did not settle fuel before entering the Host"
        let _ ← checkImportUnwind unwind [(importName, true)]
  unless unwind.any (fun line =>
      match line.splitOn " " with
      | ["refund", amount, _, _, _] => (amount.toNat?.getD 0) > 0
      | _ => false) do
    throw "the budget failure did not refund VM memory during unwind"
  return results ++ [("signed-controller-exhausted", budgetCharges, budgetRefunds)]

private def pauseNormalCharges (rows : List String) : List String := rows.filter fun row =>
  match row.splitOn " " with
  | "charge" :: _ :: _ :: _ :: "false" :: _ => true
  | _ => false

private def pauseGetRows (rows : List String) : List String :=
  (rows.dropWhile (fun row => !row.startsWith "pause-map get ")).takeWhile (fun row =>
    !row.startsWith "pause-get ")

private def checkLinkedPause (lines : List String) : Except String (Nat × Nat) := do
  let keys := lines.filter (·.startsWith "pause-key ")
  let [hasKey, getKey] := keys | throw "expected exactly two native Paused key uses"
  let ["pause-key", "has", hasWord] := hasKey.splitOn " " | throw "expected native has first"
  let ["pause-key", "get", getWord] := getKey.splitOn " " | throw "expected native get second"
  unless hasWord == getWord && Value.rawTag (← word hasWord).toBitVec == 75 do
    throw "instance reads did not reuse one absolute vector handle"
  let has := (lines.dropWhile (· != hasKey)).takeWhile (fun row => !row.startsWith "pause-has ")
  let get := (lines.dropWhile (· != getKey)).takeWhile (fun row => !row.startsWith "pause-get ")
  unless has.filter (·.startsWith "instance-read-cache ") == ["instance-read-cache false"] &&
      get.filter (·.startsWith "instance-read-cache ") == ["instance-read-cache true"] do
    throw "native get did not reuse the initialized frame"
  let [hasMap] := has.filter (·.startsWith "pause-map has ") | throw "missing native presence map"
  let [getMap] := get.filter (·.startsWith "pause-map get ") | throw "missing native value map"
  let ["pause-map", "has", count, "false"] := hasMap.splitOn " " |
    throw "invalid or modified native presence map"
  unless getMap == s!"pause-map get {count} false" do throw "instance map changed between reads"
  let size ← word count
  unless size > 0 do throw "Paused was read from an empty instance map"
  let cold := pauseNormalCharges (has.takeWhile (· != hasMap))
  let hasLookup := pauseNormalCharges (has.dropWhile (· != hasMap))
  let getLookup := pauseNormalCharges (get.dropWhile (· != getMap))
  let collectBytes := 40 * size.toNat
  let scanBytes := 24 * size.toNat
  unless cold.take 3 == ["charge 2 1 Some(40) false Ok(())",
      s!"charge 1 1 Some({collectBytes}) false Ok(())",
      s!"charge 2 1 Some({collectBytes}) false Ok(())"] &&
      cold.contains s!"charge 2 1 Some({scanBytes}) false Ok(())" do
    throw "native cold instance-map collection or validation charge differs"
  let searchBytes := 24 * (size.toNat.log2 + 2)
  unless (pauseNormalCharges (get.takeWhile (· != getMap))).isEmpty &&
      hasLookup == getLookup && getLookup.head? == some s!"charge 2 1 Some({searchBytes}) false Ok(())" &&
      getLookup.getLast? == some "charge 2 1 Some(24) false Ok(())" do
    throw "warm lookups disagree on native search, comparison or hit charges"
  unless lines.filter (·.startsWith "pause-has ") == ["pause-has Ok(true)"] do
    throw "native pause presence was false or failed"
  let [returned] := lines.filter (·.startsWith "pause-get ") | throw "missing native pause value return"
  let ["pause-get", wrapped] := returned.splitOn " " | throw "invalid native pause value return"
  unless wrapped.startsWith "Ok(" && wrapped.endsWith ")" do throw "native pause get failed"
  let raw ← word (((wrapped.drop 3).dropEnd 1).toString)
  unless Value.tryBool raw.toBitVec == some true do throw "native pause value did not decode to true"
  unless lines.contains "result Error(Contract, #1000)" &&
      lines.contains "committed ledger=0 events=0" &&
      !(lines.any fun row => row.startsWith "host TraceEvent::EnvCall(\"require_auth") do
    throw "native pause did not reject before authorization without committed effects"
  let (charges, failures) ← checkCharges lines true
  unless failures == 0 do throw "unexpected normal budget failure in the paused invocation"
  return (charges, getLookup.length)

private def pauseCpuRows (lines : List String) : List (List String) :=
  lines.filterMap fun row =>
    match row.splitOn " " with
    | parts@("dimension" :: _ :: "1" :: "0" :: _) => some parts
    | _ => none

private def checkLinkedPauseCut (baseline lines : List String) (index : Nat) :
    Except String (Nat × Nat) := do
  let beforeGet := fun rows : List String => rows.takeWhile (fun row => !row.startsWith "pause-map get ")
  let flags := fun rows : List String => rows.filter fun row =>
    row.startsWith "pause-key " || row.startsWith "pause-map " ||
      row.startsWith "instance-read-cache " || row.startsWith "pause-has "
  unless flags lines == flags baseline &&
      pauseNormalCharges (beforeGet lines) == pauseNormalCharges (beforeGet baseline) do
    throw "pause CPU cut changed the key, cold presence, or the warm cache"
  let baselineGet := pauseGetRows baseline
  let get := pauseGetRows lines
  let successful := pauseNormalCharges baselineGet
  let some normal := successful[index]? | throw "pause CPU cut is outside the paired get"
  let failed := normal.replace "Ok(())" "Err(Error(Budget, ExceededLimit))"
  unless pauseNormalCharges get == successful.take index ++ [failed] do
    throw "pause CPU cut missed the requested value-lookup charge"
  let some ["dimension", kind, "1", "0", constant, linear, iterations, input,
      _, before, peak, amount, after, afterPeak] := (pauseCpuRows baselineGet)[index]?
    | throw "missing baseline CPU counter at the lookup cut"
  let some ["dimension", _, "1", "0", _, _, _, _, limit, _, _, _, _, _] :=
    (pauseCpuRows get).getLast? | throw "missing CPU failure counter at the lookup cut"
  unless (pauseCpuRows get).getLast? == some ["dimension", kind, "1", "0", constant, linear, iterations,
      input, limit, before, peak, amount, after, afterPeak] &&
      (← word limit).toNat + 1 == (← word after).toNat do
    throw "pause CPU failure differs from the baseline charge and calibrated limit"
  let beforeFailure := lines.takeWhile (fun row => !isNormalBudgetFailure row)
  unless lines[beforeFailure.length]? == some failed &&
      beforeFailure.reverse.find? isImportFuelReset == some "import-fuel-reset get_contract_data" do
    throw "native get exhausted before settling import fuel"
  let unwind := lines.drop (beforeFailure.length + 1)
  let refunds ← checkImportUnwind unwind [("get_contract_data", true)]
  unless lines.filter (·.startsWith "pause-get ") == ["pause-get Err(Error(Budget, ExceededLimit))"] &&
      lines.filter (·.startsWith "result ") == ["result Error(Budget, ExceededLimit)"] &&
      lines.contains "committed ledger=0 events=0" &&
      !(lines.any fun row => row.startsWith "host TraceEvent::EnvCall(\"require_auth" ||
        row.startsWith "host TraceEvent::EnvCall(\"fail_with_error") do
    throw "native get did not preserve the budget error and roll back before authorization"
  let (charges, failures) ← checkCharges lines true
  unless failures == 2 do throw "expected the failed get charge and zero-fuel unwind failure"
  return (charges, refunds)

def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected native Supply trace path")
  let lines := (← IO.FS.readFile path).splitOn "\n"
  if lines.contains "begin enforcing-controller-pause" then
    let baseline := traceSection "enforcing-controller-pause" lines
    match checkLinkedPause baseline with
    | .error error => throw (IO.userError error)
    | .ok (charges, lookupCharges) =>
      IO.println s!"Matched cold presence and warm get of Paused, {lookupCharges} charges per lookup, and rejection before authorization. Replayed {charges} charges."
      let cutLabels := lines.filter (·.startsWith "begin enforcing-controller-pause-get-cut-")
      unless cutLabels.isEmpty do
        let expected := (List.range lookupCharges).map (fun i => s!"enforcing-controller-pause-get-cut-{i + 1}")
        unless cutLabels == expected.map ("begin " ++ ·) do
          throw (IO.userError "incomplete or reordered pause lookup CPU cuts")
        for (label, index) in expected.zipIdx do
          match checkLinkedPauseCut baseline (traceSection label lines) index with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (attempts, refunds) =>
            IO.println s!"{label}: checked Budget/ExceededLimit, zero committed effects, {attempts} charges and {refunds} VM refund"
    return
  if lines.contains "begin enforcing-controller-isolation" then
    let accepted := traceSection "enforcing-controller-isolation" lines
    match checkLinkedIsolation accepted with
    | .error error => throw (IO.userError error)
    | .ok (charges, refunds) =>
      IO.println s!"Matched four cold isolation decodes, six warm Supply accesses, and both extracted Pool mutations in the committed events. Replayed {charges} charges and {refunds} VM refunds."
    for (suffix, memoryCut) in [("-cut", false), ("-memory-cut", true)] do
      let params := "enforcing-controller-isolation-params" ++ suffix
      let state := "enforcing-controller-isolation-state" ++ suffix
      if lines.contains ("begin " ++ params) || lines.contains ("begin " ++ state) then
        for (label, stateCut) in [(params, false), (state, true)] do
          match checkLinkedIsolationCut accepted (traceSection label lines) stateCut memoryCut with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, refunds) =>
            IO.println s!"{label}: checked rollback and replayed {charges} charges with {refunds} VM unwind refunds"
    let writeCut := "enforcing-controller-isolation-pool-write-cut"
    if lines.contains ("begin " ++ writeCut) then
      match checkLinkedPoolWriteCut accepted (traceSection writeCut lines) with
      | .error error => throw (IO.userError s!"{writeCut}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{writeCut}: matched both Pool write payloads and checked rollback, {charges} charges and {refunds} VM unwind refunds"
    let eventCut := "enforcing-controller-isolation-pool-event-cut"
    if lines.contains ("begin " ++ eventCut) then
      match checkLinkedPoolEventCut accepted (traceSection eventCut lines) with
      | .error error => throw (IO.userError s!"{eventCut}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{eventCut}: verified Host append failure after both Pool writes and exact rollback, {charges} charges and {refunds} VM unwind refunds"
    let warm := "enforcing-controller-warm-writeback"
    if lines.contains ("begin " ++ warm) then
      let warmSuccess := traceSection warm lines
      match checkColdNftVmSetup warmSuccess with
      | .error error => throw (IO.userError s!"{warm}: {error}")
      | .ok () => pure ()
      match checkLinkedWarmController accepted warmSuccess with
      | .error error => throw (IO.userError s!"{warm}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{warm}: checked cold reads, three warm replacements, and booked mints, {charges} charges and {refunds} VM refunds"
      match checkSuccessfulNftFuel warmSuccess with
      | .error error => throw (IO.userError s!"{warm}: {error}")
      | .ok none => pure ()
      | .ok (some (imports, fuel, refund)) =>
        IO.println s!"{warm}: verified NFT success through {imports} imports, {fuel} fuel and {refund} NFT memory refunded before Controller resume"
      for (suffix, malformed) in [("missing", false), ("malformed", true)] do
        let label := warm ++ "-nft-owner-" ++ suffix
        if lines.contains ("begin " ++ label) then
          match checkLinkedNftOwnerReadFailure warmSuccess (traceSection label lines) malformed with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, refunds) =>
            IO.println s!"{label}: checked native and Controller errors, skipped Owner renewal and rolled back, {charges} charges and {refunds} VM refunds"
      let protocol := warm ++ "-nft-protocol-rejection"
      let fuelLabels := (lines.filter (·.startsWith ("begin " ++ protocol ++ "-fuel-cut"))).map
        fun line => (line.drop 6).toString
      let protocolOutcomes : List (String × NftResumeOutcome) :=
        [(protocol, .accountNotFound), (protocol ++ "-dispatch-cut", .dispatchCut)] ++
          fuelLabels.map (·, .fuelCut)
      let fullRequests := resumedFuelRequests (traceSection protocol lines)
      for (label, outcome) in protocolOutcomes do
        if lines.contains ("begin " ++ label) then
          let trace := traceSection label lines
          let requests := resumedFuelRequests trace
          unless fullRequests.isEmpty || requests ==
              (if outcome == .fuelCut then fullRequests.take requests.length else fullRequests) do
            throw (IO.userError s!"{label}: recovery executed a different Wasmi block sequence")
          match checkLinkedNftProtocolRejection warmSuccess trace outcome with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, fuel, refund) =>
            let error := if outcome == .accountNotFound then "AccountNotFound" else "Budget/ExceededLimit"
            IO.println s!"{label}: {error} and rollback, {charges} charges, {fuel} resumed fuel and {refund} Controller memory refund"
      let linkedFailures : List (String × NativeVmSetup.ImportLinkError) :=
        [("missing", .missingDefinition), ("signature", .signatureMismatch)]
      for (suffix, reason) in linkedFailures do
        let label := warm ++ "-nft-link-" ++ suffix
        if lines.contains ("begin " ++ label) then
          match checkLinkedNftProtocolRejection warmSuccess (traceSection label lines) .accountNotFound (some reason) with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, fuel, refund) =>
            IO.println s!"{label}: typed Wasmi error, AccountNotFound and rollback, {charges} charges, {fuel} resumed fuel and {refund} Controller memory refund"
      let admissionFailures : List (String × NativeVmSetup.ModuleAdmissionError) :=
        [("metadata", .interfaceVersion .contractAhead), ("export-limit", .exportLimit .parameters)]
      for (suffix, reason) in admissionFailures do
        let label := warm ++ "-nft-module-" ++ suffix
        if lines.contains ("begin " ++ label) then
          match checkLinkedNftProtocolRejection warmSuccess (traceSection label lines) .accountNotFound
              none (some reason) with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, fuel, refund) =>
            IO.println s!"{label}: typed module rejection and AccountNotFound rollback, {charges} charges, {fuel} resumed fuel and {refund} Controller memory refund"
      let instanceFailures : List (String × NativeVmSetup.InitializationError) :=
        [("start", .startFunction), ("data", .dataBounds), ("elements", .elementBounds)]
      for (suffix, reason) in instanceFailures do
        let label := warm ++ "-nft-instance-" ++ suffix
        if lines.contains ("begin " ++ label) then
          match checkLinkedNftProtocolRejection warmSuccess (traceSection label lines) .accountNotFound
              none none (some reason) with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, fuel, refund) =>
            IO.println s!"{label}: post-link rejection and AccountNotFound rollback, {charges} charges, {fuel} resumed fuel and {refund} Controller memory refund"
      let warmCut := warm ++ "-cut"
      if lines.contains ("begin " ++ warmCut) then
        match checkLinkedControllerWriteCut warmSuccess (traceSection warmCut lines) true true with
        | .error error => throw (IO.userError s!"{warmCut}: {error}")
        | .ok (charges, refunds) =>
          IO.println s!"{warmCut}: checked warm replacement conversion failure and rollback, {charges} charges and {refunds} VM unwind refunds"
      for (label, tag, window) in [(warm ++ "-account-read-cut", "SupplyPositions", none),
          (warm ++ "-usage-read-cut", "SpokeUsage", none), (warm ++ "-meta-ttl-cut", "AccountMeta", some 2073600),
          (warm ++ "-usage-ttl-cut", "SpokeUsage", some 3110400),
          (warm ++ "-nft-owner-ttl-cut", "Owner", some 518400),
          (warm ++ "-manager-ttl-cut", "PositionManager", some 3110400),
          (warm ++ "-grant-ttl-cut", "Delegates", some 2073600)] do
        if lines.contains ("begin " ++ label) then
          match checkLinkedControllerReadCut warmSuccess (traceSection label lines) tag window with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, refunds) =>
            let stage := if window.isSome then "read-side TTL" else "cold decode"
            IO.println s!"{label}: checked {stage} failure and rollback, {charges} charges and {refunds} VM unwind refunds"
      let growthCuts : List (String × NftGrowthCut) :=
        [("guard", .guard), ("cpu", .cpu), ("memory", .memory)]
      for (stage, second) in [("register", false), ("protocol", true)] do
        for index in List.range 3 do
          let label := s!"{warm}-nft-import-{stage}-{index + 1}-cut"
          if lines.contains ("begin " ++ label) then
            match checkLinkedNftImportCut warmSuccess (traceSection label lines) second index with
            | .error error => throw (IO.userError s!"{label}: {error}")
            | .ok (charges, refunds) =>
              IO.println s!"{label}: checked Budget/ExceededLimit, rollback, {charges} charges and {refunds} Controller refund"
      let growthPrefix := warm ++ "-nft-growth-"
      if lines.any (·.startsWith ("begin " ++ growthPrefix)) then
        for (stage, cut) in growthCuts do
          let label := growthPrefix ++ stage ++ "-cut"
          match checkLinkedNftGrowthCut warmSuccess (traceSection label lines) cut with
          | .error error => throw (IO.userError s!"{label}: {error}")
          | .ok (charges, refunds) =>
            IO.println s!"{label}: checked Budget/ExceededLimit, rollback, {charges} charges and {refunds} Controller refund"
      for part in ["instance", "code"] do
        let ledgerCut := warm ++ "-nft-" ++ part ++ "-deser-cut"
        if lines.contains ("begin " ++ ledgerCut) then
          match checkLinkedNftLedgerDeserCut warmSuccess (traceSection ledgerCut lines) part with
          | .error error => throw (IO.userError s!"{ledgerCut}: {error}")
          | .ok (charges, refunds) =>
            IO.println s!"{ledgerCut}: checked {part} ValDeser failure, rollback, {charges} charges and {refunds} Controller refund"
    let conversionCut := "enforcing-controller-isolation-controller-conversion-cut"
    if lines.contains ("begin " ++ conversionCut) then
      match checkLinkedControllerWriteCut accepted (traceSection conversionCut lines) true with
      | .error error => throw (IO.userError s!"{conversionCut}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{conversionCut}: matched key and value conversion charges before rollback, {charges} charges and {refunds} VM unwind refunds"
    let controllerWriteCut := "enforcing-controller-isolation-controller-write-cut"
    if lines.contains ("begin " ++ controllerWriteCut) then
      match checkLinkedControllerWriteCut accepted (traceSection controllerWriteCut lines) with
      | .error error => throw (IO.userError s!"{controllerWriteCut}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{controllerWriteCut}: matched all three insert payloads and checked rollback, {charges} charges and {refunds} VM unwind refunds"
    let controllerCut := "enforcing-controller-isolation-controller-event-cut"
    if lines.contains ("begin " ++ controllerCut) then
      match checkLinkedControllerEventCut accepted (traceSection controllerCut lines) with
      | .error error => throw (IO.userError s!"{controllerCut}: {error}")
      | .ok (charges, refunds) =>
        IO.println s!"{controllerCut}: verified event failure after Pool return and Controller writes, {charges} charges and {refunds} VM unwind refunds"
    return
  if lines.contains "begin signed-controller-accepted" then
    match checkLinkedController lines with
    | .error error => throw (IO.userError error)
    | .ok results =>
      for (label, charges, refunds) in results do
        IO.println s!"{label}: replayed {charges} charges and {refunds} VM refunds"
      IO.println "Matched signed credentials, measured receipts, accounting, persistent writes and TTLs, and nonce rollback."
    return
  if lines.contains "begin signed-accepted" then
    match checkSigned lines with
    | .error error => throw (IO.userError error)
    | .ok results =>
      for (label, charges, refunds) in results do
        IO.println s!"{label}: replayed {charges} charges and {refunds} VM refunds"
      IO.println "Matched Aeneas accounting, signed authorization errors and nonce rollback."
    return
  let replay : Except String (Nat × Nat × Nat) := do
    let accepted := traceSection "accepted" lines
    let rejected := traceSection "rejected" lines
    let exhausted := traceSection "exhausted" lines
    let (acceptedCharges, acceptedFailures) ← checkCharges accepted
    let (rejectedCharges, rejectedFailures) ← checkCharges rejected
    let (exhaustedCharges, budgetFailures) ← checkCharges exhausted
    unless acceptedFailures == 0 && rejectedFailures == 0 && budgetFailures > 0 do
      throw "expected a normal budget failure only in the exhaustion fixture"
    checkAccepted accepted
    checkRejected rejected
    let [leg] := legSections exhausted | throw "expected one speculative write before exhaustion"
    let _ ← checkLeg leg
    unless (← payloads "event-data" exhausted).isEmpty do throw "exhausted batch published an event"
    return (acceptedCharges, rejectedCharges, exhaustedCharges)
  match replay with
  | .error error => throw (IO.userError error)
  | .ok (accepted, rejected, exhausted) =>
    IO.println s!"Matched Aeneas effects and continuously replayed {accepted}, {rejected}, and {exhausted} native charges."
