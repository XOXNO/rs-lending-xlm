#!/usr/bin/env bash
# Post-extraction step for the rates crate (run by ./run.sh after Aeneas, before the drift check
# and the Lean build). Argument: the generated library directory (lean/RatesAeneas).
#
# PoolAeneas and ControllerAeneas import RatesAeneas to transport its proofs, and SorobanBridge
# imports those together with EntrypointsAeneas. Aeneas names discriminant instances after the
# unqualified enum name (`instDiscriminantGenericError`), so the rates and entrypoints error enums
# would clash. soroban-lean's qualify_discriminants.py names each instance
# `<enum>.instDiscriminant` instead (SorobanLeanAeneas.Discriminant).
set -euo pipefail
dir=${1:?usage: postextract.sh <generated Lean library dir>}
python3 "$(dirname "$0")/lean/.lake/packages/soroban_lean_aeneas/aeneas-bridge/scripts/qualify_discriminants.py" "$dir/Types.lean"
echo "postextract.sh: qualified the generated discriminant instance names"
