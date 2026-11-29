# Controller assurance

`branches.json` maps all 74 Controller exports to source obligations at the
pinned `v2.1.0` release commit. The admitted rows name the public success
contracts. Separate rows track selected success modes and first-error sites.
The release gate also needs the remaining shared helper, generated ABI,
linked-callee, and Host branches. The catalog records proof obligations.

## Supply pause guard

`SupplyPause.lean` checks the actual pause helper suffix after the Controller
reads the flag. It proves that a true result reaches the failure wrapper and
raises contract error 1000, with no changes to the Host state or Wasm
instance after the reader returns. A false result resumes the saved caller
before caller authorization. The linked rejection theorem composes the
public ABI trace with the branch and proves outer rollback.

`PauseReader.lean` follows function 427 after its key builder returns. It
tests the decoded instance slot through function 69 and the linked
`l/0` import. It returns false for a missing slot. For a stored Boolean,
it reads through `l/1`, checks the tag, and returns that Boolean to the
saved caller. The storage proofs cover canonical values from snapshot
projection and previous modeled writes.

The symbol and key-builder proofs connect the initialized `Paused` bytes to
the exact singleton instance key and restore their scratch frames.
`SupplyPaused.lean` composes those steps through the public `supply` entry.
For an admitted request and a canonical true pause slot, the compiled
trace returns contract error 1000 before consuming authorization or
changing prior events. With sufficient modeled fuel, the public
transaction rolls back the entire ledger. Malformed storage and other
resource outcomes remain separate branches.

The enforcing native Host and linked Lean replay the exact paused release
Wasm with an empty payment batch and a source account different from the
requested caller. Both return contract error 1000. The native check compares
every ledger entry and expiry and checks that no events commit. Lean
compares the projected ledger. The fixture demonstrates the pause guard's
precedence for that concrete request.


## Source-account Supply batch guard

The checked trace composes the public ABI, canonical unpaused read, exact
source-account grant and absent flash guard. An empty vector reaches
`InvalidPayments` (16) and the outer transaction restores the ledger.
A nonempty vector reaches the compiled aggregation helper with the original
inputs. The theorem stops there for the success path. Other authorization
modes remain separate.
