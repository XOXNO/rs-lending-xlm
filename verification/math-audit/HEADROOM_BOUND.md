# G-03: exact one-year growth bound

This note proves a bound for the **integer recurrence in v2.1.0**, not for
the real exponential. It uses the immutable release tag
72879c0935502441d0ce2f9bcce4468c85d8b3b5. The current candidate
checkout has the same executable bodies for the constants, rate conversion,
compound recurrence and rate-model validation used below (empty
v2.1.0-to-candidate diff for those files when checked). The mathematical
source proof below now has a compiled Lean companion in the remediation
checkout: `PoolAeneas.Proofs.compound_interest_lt_eight` and
`compound_interest_lt_eight_of_annual` prove the extracted factor is below
8 RAY under the stated validated-rate and chunk premises. The later
`entry_debt_after_one_year_program` theorem also composes the extracted
compound, index update/cap and debt valuation functions into a non-aborting
per-market value bound. These theorems were not part of immutable `v2.1.0`.

## Domain from production

Let R = 10^27 and M = 31,556,926,000 milliseconds. Market parameter
validation requires the annual borrow rate a to satisfy 0 ≤ a ≤ 2R
(common/src/types/pool.rs, common/src/constants/pool.rs). The annual curve
clamps to its validated maximum. The per-millisecond conversion is half-up
integer division, and both accrual loops pass chunks 0 ≤ d ≤ M
(common/src/rates/curve.rs, common/src/rates/simulate.rs and
contracts/pool/src/interest.rs). Thus:

    r = floor((a + M/2) / M)
    X = r × d.

M is even. Half-up division is monotone, so its largest permitted r is:

    r_max = floor((2R + M/2) / M)
          = 63,377,529,230,825,588.
    X ≤ r_max × M
      = 1,999,999,999,999,999,999,422,488,000
      = 2R − 577,512,000 < 2R.

This sharpens PoolAeneas/Proofs/Accrual.lean's compound_x_le bound of 3R
without changing the production assumptions. It is an upper bound over
validated rate and chunk inputs; reachability of equality in a live market
is a separate account-state question.

## Bound for the Rust recurrence

For nonnegative n and positive q, write H(n,q) =
floor((n + floor(q/2))/q), matching the code's half-up operations. H is
monotone in n. In common/src/rates/compound.rs the raw RAY powers and sum
are:

    P_1 = X;  S_1 = R + X;
    P_k = H(P_(k−1) × X, R),  k = 2,...,8;
    T_k = H(P_k, k!);
    S_k = S_(k−1) + T_k.

Because X ≤ 2R, induction and monotonicity give
P_k ≤ 2^k R. The induction step is exact at the upper bound:
H((2^(k−1) R)(2R),R) = 2^k R. The rounded terms then obey
T_k ≤ (2^k R)/k! + 1/2. Therefore:

    S_8 ≤ R × Σ_(k=0)^8 2^k/k! + 7/2
        = (2327/315)R + 7/2
        < 8R,

since 8 − 2327/315 = 193/315 and 386R > 2205. This is a
strict integer-program bound that includes every intermediate half-up
rounding. All P_k ≤ 256R and S_k < 8R are far below i128::MAX; the
widened multiplication numerator is at most 256R² + R/2, far below the
signed I256 maximum. Thus the checked arithmetic cannot abort within
this domain.

A tighter, exact certificate evaluates the monotone recurrence at the
unreachable but convenient upper endpoint X = 2R:

| k | P_k raw RAY | T_k raw RAY | S_k raw RAY |
| ---: | ---: | ---: | ---: |
| 1 | 2000000000000000000000000000 | — | 3000000000000000000000000000 |
| 2 | 4000000000000000000000000000 | 2000000000000000000000000000 | 5000000000000000000000000000 |
| 3 | 8000000000000000000000000000 | 1333333333333333333333333333 | 6333333333333333333333333333 |
| 4 | 16000000000000000000000000000 | 666666666666666666666666667 | 7000000000000000000000000000 |
| 5 | 32000000000000000000000000000 | 266666666666666666666666667 | 7266666666666666666666666667 |
| 6 | 64000000000000000000000000000 | 88888888888888888888888889 | 7355555555555555555555555556 |
| 7 | 128000000000000000000000000000 | 25396825396825396825396825 | 7380952380952380952380952381 |
| 8 | 256000000000000000000000000000 | 6349206349206349206349206 | 7387301587301587301587301587 |

Consequently S_8(X) ≤ 7,387,301,587,301,587,301,587,301,587
raw RAY, leaving at least 612,698,412,698,412,698,412,698,413 raw
RAY below 8R. Evaluation at the sharper X_max gives
7,387,301,587,301,587,297,324,713,016 raw RAY.

## What this establishes for market headroom

MAX_MARKET_ENTRY_RAY = floor(MAX_MARKET_VALUE_RAY/8) and the entry guard
checks **both** share count and half-up total value against that ceiling.
The strict factor bound has a large enough margin to absorb the separate
index and debt-value rounding steps. Let E be that entry ceiling,
F = S_8(2R), b ≤ E the borrowed shares, and
V = H(b × old_index,R) ≤ E. One uncapped index update and debt valuation
satisfy:

    new_index ≤ old_index × F/R + 1/2,
    new_debt_value ≤ (V + 1/2) × F/R + b/(2R) + 1/2
                   ≤ E × F/R + F/(2R) + E/(2R) + 1/2.

It is therefore enough that 2E(8R − F) > F + E + R.
For the release constants, E =
21,267,647,932,433,653,966,460,912,964,485,513,215 and the
left side exceeds the right by
26,061,308,260,061,556,923,980,674,290,898,260,656,488,232,552,991,701,204,569,240,788.
Thus even the two half-up steps do not consume the 8× headroom for a
one-year chunk starting within the entry guard. Independently,
accrue_step's dynamic value cap has a Lean theorem and enforces the
ceiling for later chunks and markets already above the entry ceiling.

## Exact recurrence versus exponential

The program computes S_8, an eighth-order rounded Taylor approximation;
it does not compute exp(X/R). At the maximal permitted arithmetic input,
S_8(X_max)/R = 7.387301587301587297324713016. The real exponential
exp(X_max/R) is approximately 7.389056098930650222963158895, a
relative difference of about 0.0237447%. The strict <8 result above
comes from the program recurrence alone and does not rely on an
exponential approximation or its truncation-error estimate.

## Lean status and remaining work

The focused `lake build PoolAeneas.Proofs.Compound PoolAeneas.Proofs.Accrual`
passes in the remediation checkout, including the later composed theorem.
The full pinned `run.sh pool` extraction, drift, proof, and axiom gate passed
after that later theorem was added (4,400 Pool declarations, only standard
axioms). `Compound.lean` proves the extracted
eight-term recurrence returns `< 8R` without aborting when `rate × delta ≤
2R`; `Accrual.lean` derives that exponent premise from the validated annual
limit and the one-year chunk limit. `Accrual.lean` also proves
`entry_debt_after_compound_le` with a `<7.5R` factor premise and
`entry_debt_after_one_year_program` for the extracted program chain. This
bounds **per-market raw RAY token value**, not aggregate Controller USD WAD;
it therefore does not rule out [F-02](OVERFLOW_TRIAGE.md). The older `≤ 21R`
theorem remains a weaker fact on its broader domain.

1. Bind validated market parameters and the chunk limit to the public
   market/configuration and Pool synchronization paths. The current
   arithmetic theorem alone does not provide that endpoint correspondence.
