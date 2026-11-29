# Pool endpoint evidence

The branch inventory is pinned to the v2.1.0 Pool Wasm and release source. It
covers all 25 function exports, including the constructor. Each entry names
the outcome and its source location. The order in the file is for inventory
lookup. First-error precedence still has to be proved from the executing path.

The inventory groups transitive checked arithmetic, Host failures and callee
failures into families. Closing those obligations requires a range or
reachability proof for each call site, or an exact propagated outcome when a
site can fail. The owner-missing entries and constructor's already-initialized
owner branch also require reachability arguments. Constructor success uses the
Host deployment entry.

## Market reserves

The enforcing native fixture invokes the released Pool Wasm over seeded market
state and compares the complete native ledger snapshot, including values and
TTLs. It sets both market lifetimes exactly at the shared renewal threshold
before the first call, then checks a successful warm read with no grants.
The missing-market call must return contract error 30, preserve the ledger and
commit no events. The linked Lean replay runs the same released artifacts and
matches the cash return, projected ledger, and committed events.

`MarketTtl.lean` proves the exact lifetime update for both live, admitted
persistent market keys in the storage model. The artifact check locates the
reserve export's renewal dispatcher and both extension helper calls. It
checks persistent durability, threshold, bump, the linked import signature,
and the memory export.

`ReservesHost.lean` proves the exact validated `l.7` import and VM step. It
accounts for the storage outcome, return stack and continuation. A storage
error maps to its exact Host trap and preserves the input Host frame.
`MarketTtlLinked.lean` composes both renewals given the decoded keys and their
admitted live entries. It proves the exact lifetime cap, value preservation
at the two keys, frame conditions for other ordinary storage slots, and
preservation of the authorization, object, classic, and event state.

`ReservesResult.lean` checks the exact ending of the loaded export. From the
frame holding both cash words, it proves signed i128 encoding, stack
restoration, and the final VM return while retaining the ledger effects.
The additional checked segments cover allocation of the exact encoded market
key from two guest-memory words, the typed read of a present market row, and
the missing-market error from an admitted absent slot. The public replay
covers both branches for seeded fixtures. The typed unpack proof links the
seven-field map and the cash wire after guest-memory marshalling.
`ReservesAmountDecode.lean` starts from a runtime-decoded signed i128 and
executes the loaded amount helper through its return. The inline and boxed
representations write the exact two limbs and zero success status, preserve
Host state, and resume the caller. Other tags write the exact value-error
wire and status one. A rejected signed-object reference propagates the Host
error from the high-limb import before any memory writes. The market-state
reader’s checked cash window loads the wire, calls the decoder, and moves
the two resulting limbs into its original cash registers.

The public prefix allocates its scratch frame, stores the argument unchanged,
and calls the wrapper. The composed proof reaches the decoder instruction
with the original argument, the exact output pointer, and the public
continuation. The decoder prologue reserves 16 bytes and initializes both
unpack destinations to Void. A non-map tag returns status one before any
Host call and restores the Wasm stack pointer and caller frame. The linked
guest frame then returns from the wrapper and takes the public
`unreachable` trap with its Host state intact. The proof starts after
public frame creation, with explicit guest stack and memory bounds.
Whole-endpoint verification still needs to connect the guest frame to the
public transaction and cover typed map handling and subsequent market
operations.

The [elapsed-time proof](ElapsedTime.lean) follows the pinned
`get_delta_time` arithmetic from the two loaded timestamps through the U64
encoder. The unsigned comparison detects wrapped subtraction and replaces it
with zero. The checked helper writes the status and canonical U64 value, then
resumes the caller. The same helper supports other checked Pool call sites.
The enforcing and linked replays check equal, earlier, and later ledger
timestamps, both U64 encodings, and the last convertible second. The next
second returns the exact overflow error. The storage load and final public return still need composition.
