# Controller supply replay

The native host and the Lean linked model execute the same Controller, Pool,
Position NFT, and Price Aggregator WASM against fixture ledgers. The Rust fixture
uses the native Stellar Asset Contract. The Lean fixture uses its native SAC
model. Only the external Reflector price source is mocked. The authorization
entries use explicit source-account invocation trees.

## Run against v2.1.0

To check the full lending replay suite in one run, use the
[release checker](../README.md#run-the-release-checks).

Put `controller.wasm`, `pool.wasm`, `position_nft.wasm`, and
`price_aggregator.wasm` from the [v2.1.0 release][release] in an artifact
directory. Build `mock-oracle` with the same Stellar CLI and put
`mock_oracle.wasm` in that directory. Run from the lending root.

```sh
verification/soroban/supply/run.sh --published /path/to/release-wasm v2.1.0
```

Lake fetches the public Soroban Lean revision pinned in `lakefile.lean` into
a fresh workspace. For an offline run, replace `--published` with the path to
a local Git checkout containing the pin. To use another remote serving the
same commit, pass `--foundation-git <url>`.

The focused runner can test a candidate Soroban Lean revision by full Git SHA
against the same Wasm files:

```sh
verification/soroban/supply/run.sh --foundation-rev "$candidate_sha" --published /path/to/release-wasm v2.1.0
```

For local proof iteration, give the runner a cache directory and select the
build-only pass.

```sh
LENDING_SUPPLY_LEAN_CACHE=/path/to/local-cache \
  verification/soroban/supply/run.sh --build-only --foundation-rev "$candidate_sha" \
    --published /path/to/release-wasm v2.1.0
```

The build-only pass checks the release hashes, the foundation checkout, and
the Lean build and its in-source audits. Omit `--build-only` to run the
artifact checks and native and Lean replays using the same cache. The cache
keeps separate workspaces by foundation source, revision, Lean toolchain and
the set of staged files.
It requires `flock` and serializes writers to each workspace. CI uses fresh
workspaces by default.

On a server with spare CPU and memory, set `LENDING_SUPPLY_CHECK_JOBS=8`
for a full Supply run. This runs the independent Lean artifact checks and
replays in parallel after the build and Rust fixtures finish. The default is
one job. The runner reports each batch's output in order and fails if any
check in the batch fails.

The candidate run checks that a successful, resolved Pool child trace resumes
the Controller in the same registry. Its artifact parser supplies the
witnesses for a singleton argument to run from the Pool export through the
vector guard, Owner key construction, and direct-invoker authorization. The
same trace executes instance and code TTL renewal before it allocates the
three result vectors and sets the input count to one. A TTL failure stops
that trace with the exact Host error. The renewal checker follows the caller's
operand and validates the Host import and TTL arguments. Its controls reject
a changed TTL word and accept the same helper at relocated table indices.
The candidate composes the singleton loop with the actual sparse map import.
On successful TTL renewal, the trace reaches the signed amount decoder with
the exact receipt on its stack and the hub/asset and position words in memory.
The receipt proof covers inline and object-backed i128 values. The checker
follows the action decoder's descriptor operand. It rejects a changed key
or decoder and accepts the same descriptor table at a relocated address.
The linked proof takes a singleton request and the recorded direct Controller
invoker as inputs. The shared signed decoder proof shows that Pool returns
with the exact high and low limbs and zero success status in its scratch record.
The caller then checks that status, saves both limbs and reaches the hub/asset
call with the exact map input. The proof also preserves the separate position
word in memory over the receipt decoder's stores. Both handles retain their
canonical map entries and tags. The trace carries the live globals, object
capacity, and agreement with initialized memory above the scratch region.
The linked trace executes the hub/asset decoder and position decoder, writes
the exact receipt limbs, hub ID, asset handle, and scaled position into the
action record, and returns to the saved Pool Supply caller. The artifact
check includes the writeback instructions and rejects truncated continuations.
For nonnegative inputs, the same trace checks the returned status, copies
the exact 48-byte action payload, passes both signed guards, and reaches
the cache loader with the decoded asset address and hub ID. The checker
also rejects truncations of the copy routine and the amount guard.
The cache loader then calls the parameter reader, which writes and reads
back the exact Params discriminant, asset handle and hub ID immediately
before calling the storage-key encoder.
[Linked Supply theorem](candidate/PoolSupplyLinked.lean)
The encoder checks cover the initialized symbol and map descriptors, the
nested market map constructor, and the vector import that constructs the
typed key. The map proof follows the dense map import back to the encoder
and proves the exact two words the vector constructor reads.
The linked proof follows that vector import through the encoder's
return and both persistent storage imports to the typed decoder entry.
[Market key proofs](candidate/PoolSupplyMarketKey.lean)

The Pool export trace reaches the parameter decoder on the singleton
success path, given a readable, present persistent entry and successful
encoding of its value. The linked Soroban Host checks existence and then
loads the same canonical key. The trace carries the live memory, restored
stack pointer, and preservation of the upper memory region to the decoder
call. The checker rejects replacing the read import
with the existence import or changing the read continuation after the key
setup.
[Parameter read theorem](candidate/PoolSupplyParamsRead.lean)
The decoder entry proof checks its signature and locals, then reserves
144 bytes with the stored value and output pointer in their argument slots.
The artifact checker rejects a changed reservation size.
The composed proof runs from the decoder call through loop exit. All 13
scratch words contain the initial Soroban value, and execution resumes at
the exact continuation from the artifact with the caller and Host retained.
For an exact thirteen-field map with successfully marshalled values, one
trace runs from decoder entry through initialization and the linked sparse
map import. It proves each returned word is readable at its field's scratch
offset and identifies the exact checked field-decoding code, return label,
and initialized registers at the handoff. For a canonical Boolean word,
it also proves that the decoder's one-byte load reads the same flag.
The artifact checker validates all thirteen field descriptors and rejects
truncations of the field continuation and the return code.
The record writeback proof starts with the decoded field values in locals.
It preserves all twenty-one output reads through the final flag store and
restores the stack pointer when the decoder returns to its caller.
The composed decoder theorem extends an execution prefix that reaches the
actual WASM call. It derives the live descriptor and memory bounds from
the checked initial descriptors and the preserved memory region. Given a
stored value with the ordered Params schema, successful Host encoding
supplies the map tag and the exact field entries. The thirteen keys are the
fields of [`MarketParamsRaw`](../../../common/src/types/pool.rs) in the
order checked against the Wasm descriptors. Under the canonical field
encoding premises, execution runs through
the linked sparse map import and all eight signed decodes, then returns to
the saved caller with all twenty-one output reads fixed by the decoded
values, including the asset handle, reserve factor, fee, decimals, and
Boolean flag.
[Composed decoder theorem](candidate/PoolSupplyLinked.lean)

The singleton Pool Supply theorem joins that decoder result to the
persistent read on the same trace from the Pool export. It uses the
encoding of the value read under the exact market key. The stored schema
and canonical field encodings remain premises.
For either Boolean flag value, the trace takes the caller's success
branch, exits both enclosing blocks, and reaches the continuation with
the decoded record still in memory. The artifact gate checks the byte
load, comparison, and branch depth against the pinned code.
The same trace reaches the copy helper with source 14688, destination
14848, and length 148. The artifact gate checks the instructions that
prepare those arguments and call the helper.
The shared copy proof establishes the exact memory transition for each
of the 37 parameter words, including that earlier writes leave its
source bytes intact. The singleton trace executes the full helper and
resumes the caller with the destination pointer and all 148 bytes
identical to the decoder output at the source.
The artifact gate checks the entire post-copy epilogue. The copy proof
also preserves both source reads used by that epilogue, which extend
beyond the 148-byte prefix.
The singleton trace uses the copied buffer's bounds to prove all three
epilogue stores and restore the stack pointer to 14848. The two trailing
words come from the original source bytes, and the final flag store uses
the Boolean returned by the decoder.
The artifact gate also checks the cache loader's next call. The singleton
trace uses the parameter reader's no-result signature and retained caller
frame to resume the cache loader and reach the market-state read at address
15008 for the original asset and hub.
The singleton trace continues through the market-state reader's separate
scratch reservation and the three stores that build the key record. It reaches the shared key
encoder with market-state tag 1 and the original asset and hub. The
artifact gate rejects replacing that tag with the parameter tag 0.
The same trace follows tag 1 to the symbol helper with the five-byte
literal at address 16492. The gate checks those initialized bytes spell
`State`, the variant in [`PoolKey`](../../../common/src/types/pool.rs),
and rejects a changed literal byte.
Given those bytes in live memory, the symbol-wrapper proof checks the
inline encoding, exact status and symbol stores, and the branch back to
the shared market-key path. The same symbol proof then reaches the nested
market constructor with the exact `State` word and the original asset
and hub from the input record. The constructor proof is shared with
the `Params` path. It writes the asset and tagged hub into the scratch
buffer and reaches the dense-map call with those serialized arguments.
The linked Host import then allocates one map and returns a handle that
decodes to the exact market. This proof uses the same descriptor and
argument checks for both scratch layouts.
The `State` proof returns the map to the outer encoder and reaches the
key-vector helper with exactly two words, the inline `State` symbol
and the typed market handle.
The linked vector import allocates the typed `State` key, and the encoder
returns its handle to the market-state reader.
The reader uses that handle to check the exact persistent slot and resumes
with true when the entry is present and read access is allowed.
The affirmative branch calls the persistent read import with the same key.
Given successful encoding of the stored value, the proof reaches the
continuation with that encoded value on the stack. The release check
rejects a market-state reader with its guarded read removed.
The same release check validates the decoder initialization prefix and loop.
The Lean proofs cover entry with cursor zero, the void-word store and cursor
advance at each of the seven valid positions, and exit at cursor 56.
The composed trace gives all seven initialized words at the unpack call.
For a map-tagged record, the checked guard passes the original handle,
seven descriptors at 17540, and the output buffer at 14760 to the shared
map unpack helper.
The shared sparse-map proof checks the exact field names and writes each
marshalled word to its corresponding offset. State scratch initialization
preserves those descriptors. The release check rejects a corrupted
market-state field descriptor.
The first field, `borrow_index`, reaches the shared signed i128 decoder.
For a valid signed value, the decoder returns a zero status and the exact
low and high limbs while preserving the unpacked field buffer.
The caller accepts that status, saves the borrow index in locals, and
reuses the scratch record for the exact decoded `borrowed` value.
The next handoff uses the same proof to retain the borrowed total and decode
`cash`, preserving both earlier values and all unpacked field words.
The checked `last_timestamp` helper shares the unsigned decoder proof with
the Controller account decoder. For valid inline or boxed wire values, it
writes a zero status and the exact timestamp to scratch.
The composed handoff saves the decoded cash limbs before calling the
unsigned helper, retaining all three signed values while the timestamp
occupies the scratch record.
The next handoff checks the 32-bit status, stores the timestamp in a local,
and decodes the exact `revenue` value through the shared signed helper.
The same signed handoff then decodes `supplied` and `supply_index`. The
composed proof retains the first six fields in locals and gives the exact
supply-index limbs and success status in scratch.
A successful final guard exits the three nested blocks and enters the
checked 104-byte record writeback. Its offsets place supplied, borrowed,
revenue, borrow index, supply index, cash, and timestamp in caller order.
The release check rejects a writeback missing its stack-pointer restore.
The symbolic trace now writes every word, proves the exact readback at
each offset, restores the stack pointer, and returns to the saved frame.
The composed decoder and return theorem gives the caller its exact timestamp
and six reconstructed signed fields from a single unpacked market record.
The cache caller then enters the TTL helper with the original asset and hub.
The helper reserves scratch, writes the Params key record, and reaches the
first renewal call while preserving the decoded record above scratch.
The checked renewal wrapper calls the shared key encoder and, given its
returned typed key, executes the persistent TTL import with the released
threshold and target. It shares the storage semantics with the Pool endpoint
proofs and rejects a changed threshold in the pinned artifact check.
Both TTL key variants enter the shared encoder with the key at 14824 and
the symbol destination at 14800. The literal proofs are shared with
the storage readers and write the corresponding inline symbol at either destination.
A composed trace now forwards the original market arguments, constructs
the map and key vector, and returns the exact typed key to the TTL wrapper.
On a successful storage extension, the composed renewal trace returns to
the cache helper with the updated store, preserved authorization and events,
and an intact market record above the restored scratch pointer.

The cache-return theorem continues from the persistent State symbol call.
It follows the affirmative storage read through record decoding, both TTL
renewals, the parameter copy, and the ledger-clock read. The result gives
the caller the exact cache fields and timestamp in memory and preserves
authorization and events. Its premises include the stored record's typed
encoding, storage access and successful renewals, live memory and object
table capacity, and a ledger timestamp that fits in milliseconds.
The Params decoder handoff carries the operand stack, saved frames, live
descriptors, and parameter reads needed at that boundary. The composed cache theorem takes that handoff and continues the same trace
to the resumed Pool frame. Its premises cover the persisted State record,
storage access and renewal success, and resource bounds. Accrual, settlement,
and storage and event effects still need to be connected to the returned cache.

The candidate uses
Soroban Lean [`11b2c4f`](https://github.com/mihaieremia/soroban-lean/commit/11b2c4fc53789ba0533b2bf7dcb59585becfe0c3).
Historical release reviews retain their original foundation pin.

The [Supply replay workflow](../../../.github/workflows/soroban-supply.yml)
runs both foundation revisions on pull requests. It downloads the four
hash-pinned release contracts and builds the external mock oracle from the
checkout's locked inputs. Its artifacts include the replay log, Wasm hashes,
and tool versions for each run.

Install the Lean toolchain from `lean-toolchain` through Elan. The runner
verifies the resolved Git revision and toolchain before replay. The release
argument verifies the four release hashes. Omit it to run against a different
artifact set. The runner also records the hash of the separately built mock
oracle. Both runtimes use the protocol recorded in the fixture ledger,
currently Protocol 28.

## Evidence

The successful invocations compare the keys, values, and live-until ledgers
observed in the projected native before-and-after snapshots, plus committed
events in order. They cover new account creation with duplicates, a third-party
top-up, and addition of a freshly priced leg to an indebted account. Independent
checks reconcile shares and assert the floor conversion, new NFT ownership, and
the exact user TTL for the new Controller and NFT accounting entries.

The rejection fixtures assert the precise host or contract error and compare
the complete native fixture ledger, including entry expiries, before and after
the call. They also check that no events commit. The cases cover a malformed
caller tag, an empty batch,
zero and negative payments, a missing NFT, missing SAC authorization, a third
party adding a leg, exceeding the spoke supply cap, an asset missing from the
spoke, overflow, a late missing trustline, and a stale price. The native
cap case observes the Pool's discarded market update before checking that
all ledger entries and TTLs roll back. The missing-listing case checks that
no Pool update occurred. Both replays also reject a nonexistent object-backed
account ID above the inline U64 range.

## Symbolic proofs

- The extracted Controller aggregation refines an independent integer
  specification for every input list. It rejects at the first bad payment
  or overflow. An accepted batch contains each market once in first-appearance
  order with the exact mathematical sum. Every nonempty positive batch whose
  per-market totals fit succeeds at this stage.
- The extracted Pool leg rejects positive receipts that round to zero after
  the load and backing checks pass. Under the protocol's market decimal and
  supply-index bounds, the exact share floor of a positive receipt is at least
  one. The Pool success proof computes the share and cash deltas. Successful
  execution establishes that the rescaled receipt and the share floor fit `i128`.
- The hash-pinned Controller's `d/_` call import is checked at index 10.
  Given stack words that decode to `transfer(payer, pool, amount)` for a
  resolved SAC using source-account authorization, Lean follows the import
  through the linked child call and proves the caller resumes with Void or
  traps with the child's rollback state. A successful nonissuer transfer
  debits the exact amount from the payer's trustline, credits the existing
  Pool balance by that amount, and preserves every other committed data slot.
  Failure restores the caller's classic balances, contract data, TTLs, and
  events. Both outcomes preserve the caller's guest memory and object table.
- A single linked SAC theorem composes the successful `balance → transfer →
  balance` calls against successive caller states. For an existing Pool
  balance and nonissuer trustline, the two signed returns subtract to the
  exact payment as an `i128` without overflow. The final trustline and Pool
  balance reflect the exact debit and credit. The balance calls can renew
  TTLs, and preserve stored payloads.
- The v2.1.0 runner checks the Controller's decoded WASM for the two balance
  calls around the transfer in the positive-amount branch. Both balance
  calls read the token and recipient from the same locals. The runner also
  checks the measured-transfer call site, the following Pool action builder
  call, and the Pool `supply` dispatch site in the Controller's deposit helper.
- [`BalanceRequest.lean`](BalanceRequest.lean) checks the Controller's
  balance-call helpers. The proved segments take a recipient word from guest
  memory, build the singleton argument vector through `v/g`, and supply
  the operands for `balance(pool)` to `d/_`. The linked import theorem
  returns the SAC result as a signed `i128` value.
- [`TransferRequest.lean`](TransferRequest.lean) checks the release's vector
  and call operands. Given the three typed words in guest memory, the actual
  vector helper executes `v/g` and produces the request
  `transfer(payer, pool, amount)`. The linked wrapper executes the SAC call,
  accepts Void on success, and terminates with the child rollback state on a
  child trap. A separate theorem proves that a non-Void result traps at the
  wrapper assertion.
- [`SupplyExport.lean`](SupplyExport.lean) starts at the public Controller
  `supply` export on an instantiated Wasm module. The proof checks the caller's
  wire tag and passes the original account ID word and scratch pointer to its
  decoder. It reuses the [shared account decoder](../shared/AccountIdDecoder.lean)
  for inline U64 values and valid invocation-local U64 objects. Both proofs
  write the exact ID and success status to scratch and resume the Supply
  frame with unchanged Host state. Once the linked invocation passes
  preparation, resolution, linking, instantiation, and ABI checks, a
  malformed caller tag yields `WasmVm::InvalidAction` with the entire input
  ledger preserved at 13 or more modeled Wasm steps. The following admission
  and authorization checks remain open.
- The malformed-spoke theorem follows the released entry and either U64
  decoder into the real spoke-tag guard. It proves the same whole-ledger
  rollback, returning `WasmVm::InvalidAction` when the trace fits the
  modeled fuel and an out-of-fuel trap otherwise. For both account encodings,
  the checked admitted path passes spoke and assets wire tags and enters
  the actual pause helper. The saved Supply frame holds the decoded ID
  and its continuation enters caller authorization after the helper returns.
- [`SupplyLoopExit.lean`](SupplyLoopExit.lean) proves that the Controller's
  exhausted-iterator branch leaves the deposit loop and copies the exact
  accumulated vector from local 12 to the dispatch operand in local 3.
- [`PoolSupplyDispatch.lean`](PoolSupplyDispatch.lean) checks that this loop
  exit leads directly to the Pool call. The linked theorem begins at the
  exhausted-iterator status, passes the same vector as the sole argument to
  `supply`, and resumes the Controller with the checked mutation vector and
  child state. It assumes the vector already decodes to the accumulated
  entries and that the Pool child returns successfully and its result encodes.
  A separate lemma shows that live instance and code entries select the pinned
  Pool artifact.
- [`SupplyReceiptProof.lean`](SupplyReceiptProof.lean) links the successful SAC
  calls to the Controller's checked subtraction. Given the frame and balance
  words after the reads, the released code writes the exact transfer amount
  to guest memory. The proof also gives the payer's debit and Pool token
  credit. A separate trace shows how the Pool action serializer reads those
  bytes and passes them to its `i128` encoder, if the intervening steps
  preserve the receipt.
- [`ReceiptEncoding.lean`](ReceiptEncoding.lean) checks that encoder's inline
  and object branches. From the two receipt words it produces the exact
  signed `i128` Val, writes it to the result slot, and resumes the caller.

The Controller and Pool Aeneas libraries audit axiom dependencies. The replay
checks the SAC theorem and the projection, share-floor, and conditional
rollback theorems with the pinned Lean foundation.

The v2.1.0 runner checks the decoded, hash-pinned Position NFT against the
symbolic WASM proofs. Every canonical U32 token ID reaches the ownership
helper unchanged. A wrong wire tag traps before any host call. Given an
address-tagged result from the persistent storage read, the checked code keeps
that word and forwards the persistent durability and the canonical limits
of 501,120 and 518,400 ledgers to the TTL import. The vector helper also
supplies canonical U32 words for every memory pointer and vector length.

For every U32 token ID, a single VM trace starts after the vector writer's
scratch allocation, stores the encoded `[Owner, tokenId]` words, calls the
vector helper, and executes `v/g` through `GuestLedger.invoke`. The trace
assumes the writer receives the canonical `Owner` symbol and token ID word,
and that the scratch range and local and object limits allow the call. The
import changes only the host object table and returns a handle that decodes to
the exact key. The vector writer stores the handle in its result slot, restores
the scratch pointer, and returns to the caller. The release checks the helper
and import signatures and the guest memory export used by this trace.

The checked Position NFT Wasm also executes the persistent `l/1` read. Given
the canonical key in its local, it reads either an account or a contract
owner, saves the returned address word, and reaches the TTL helper with the
release thresholds. The typed host proofs cover the existence check and the
exact TTL update. Re-encoding the key for renewal preserves
earlier object handles. Renewal preserves the owner and every other
contract-data slot. The successful read and renewal require the appropriate
footprint, object-table capacity, and a live owner slot. The Wasm traces still
need to connect key construction, the persistent read, and completion of TTL
renewal inside the Controller call.

The snapshots include the selected lending contracts and SACs. Successful
Lean replays allow writes to observed temporary, persistent, and classic keys.
Other keys in those categories have read-only access. Instance storage and
lifecycle TTLs use their own access rules. The SDK fixture provides the
snapshots and the enforcing native Host checks its full ledger and events.
The Lean comparison domain is the union of the projected native rows before
and after each call.

## Remaining proof work

The candidate Pool arithmetic proof follows both branches of the single
nonnegative quotient correction to scratch writeback. It establishes the
corrected RAY quotient and remainder. A shared trace now runs from
normalization through both partial-product calls and exposes the exact
product words in scratch memory. A separate VM lemma loads those words,
reconstructs the high limb and establishes that the excess-word guard
passes. The comparison identifies whether the product fits the numerator,
and the structured branch proof follows each decision through its
correction arm to the shared writeback. At that point the writer's locals
contain the exact quotient and remainder. For a two-word numerator in
the interval `[2^90, 2^121)`, the composed theorem starts at the helper
prologue with nonnegative operands. It reserves scratch space, enters the
seven nested blocks, computes both width counts, runs the comparison and
branch guards, and returns the exact quotient in the caller's output
buffer. A body checker reconstructs the decoded helper as the exact
instruction list used by the theorem, retaining the decoded continuations
of other branches. The call-to-return theorem uses that certificate to
prove the exact quotient starting at the Pool Wasm call instruction.
The floor wrapper's guard trace now reaches this call and establishes the
exact quotient in wrapper scratch memory. The composed readback and
multiplication trace writes the exact quotient-times-RAY product. A
separate sign proof reaches the result stores with the unchanged quotient.
The two stores write the quotient payload and branch with success status
one. The epilogue proof writes status one and a zero error word, preserves
both payload words, restores the scratch pointer, and returns to the
caller. The composed floor-wrapper theorem now proves the successful
record from the wrapper call through scratch reservation and return for
this numerator range. The floor fast-path proof connects the checked
multiply status and product words to this call. A second composed proof
consumes the success record, copies the quotient, restores the enclosing
helper's stack pointer, and returns. The fast-path theorem joins both
traces. Its copy requires the first store to leave the pending low-word
source intact. The backing-claim allocation supplies that separation
when the destination is the incoming stack pointer and the reservation
does not wrap. The mixed-width multiplication call now composes with the
floor return for products in the admitted interval. The pinned continuation
starts before the two enclosing blocks. The proof opens both blocks before
using the frame inside them, and the artifact checker verifies the decoded
continuation. The backing-claim theorem now starts at the floor helper
call and derives the nested bounds from the incoming stack pointer and
output-buffer fit. It returns the exact scaled claim for the admitted
nonnegative mixed-width product interval. The checked supplier-claim
wrapper supplies the RAY divisor and carries this result back to its
caller. The composed backing-guard claim theorem includes the preceding
scratch reservation and exact cache reads. The composed backing-guard theorem starts at the typed Pool Wasm call and
runs through return. For positive mixed-width products in `[2^90, 2^121)`
and asset decimals below 27, it reads the original cache, rounds the
supplier claim down and the debt up, and writes the exact shortfall.
The result is the positive difference between claim and debt, converted
to asset units by integer division, less cached cash, with a floor of zero.
The proof carries cash and decimals through both rounding calls and restores
the caller frame. The candidate artifact check evaluates the theorem’s
combined body and signature checks against the same decoded Pool Wasm.


1. Compose the balance helper segments through their calls and returns.
   Prove the transfer scratch stores and amount encoding, connect the vector
   helper return to the transfer wrapper, and carry both decoded balance
   words into the frame covered by the checked subtraction.
2. Carry the receipt from Controller memory through the full Pool action
   serialization. Connect the raw Params key to the storage-key encoder and
   follow the cache loader through the Pool market storage
   reads, TTL renewal, and interest synchronization, then connect those inputs to the
   [extracted Rust accounting theorem](../../aeneas/lean/PoolAeneas/Proofs/SupplyVertical.lean)
   and carry its result through the Pool and Controller writes.
3. Compose the ownership and authorization checks into the exported supply
   proof. Prove that successful runs can only write ledger slots in the
   observed domain.
4. Relate the composed proof to enforcing, metered production execution.

[release]: https://github.com/XOXNO/rs-lending-xlm/releases/tag/v2.1.0
