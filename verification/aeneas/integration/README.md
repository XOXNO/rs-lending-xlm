# Pool and Soroban host arithmetic

[PoolHostI256.lean](PoolHostI256.lean) relates the Pool Aeneas model of checked
signed addition, subtraction, multiplication, division, and Euclidean remainder
to Soroban Lean's host arithmetic model. Decoding a successful host result
gives the exact Pool result. The bridge maps host arithmetic-domain errors
to the Pool model's overflow or division-by-zero errors. The theorems start
with typed operands at the arithmetic layer.

## Replay

Set the SOROBAN_LEAN_ROOT environment variable to the absolute path of the pinned Soroban Lean
checkout. The bridge was checked at Soroban Lean commit
`ea92e51df52c69f62843b8eb7db30478891b2ab5`. From the root of the lending
checkout, run:

```sh
(cd "$SOROBAN_LEAN_ROOT" && lake build SorobanLean.Host.Math)
cd verification/aeneas/lean
lake exe cache get
lake build Audit PoolAeneas.FunsExternal

audit_dir=$(mktemp -d)
lake env sh -c '
  export LEAN_PATH="$LEAN_PATH:$1:$2"
  lean -DwarningAsError=true -R ../integration -o "$2/PoolHostI256.olean" ../integration/PoolHostI256.lean &&
  lean -DwarningAsError=true --stdin
' sh "$SOROBAN_LEAN_ROOT/.lake/build/lib/lean" "$audit_dir" <<'LEAN'
import Audit
import PoolHostI256
#assert_standard_axioms PoolHostI256
LEAN
```

With the imports already built, start at the temporary audit directory from
`verification/aeneas/lean`. Both projects select their Lean version through
their existing `lean-toolchain` files.
