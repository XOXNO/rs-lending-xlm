import ControllerAeneas.Proofs.HealthAfterLegs

namespace ControllerAeneas.Proofs

private theorem le_of_mul_le_pos {k a b : ℚ} (hk : 0 < k) (h : k * a ≤ k * b) : a ≤ b := by
  by_contra hc; linarith [mul_lt_mul_of_pos_left (not_le.mp hc) hk]

private theorem ha_share_bound {C B rep opb prop Wc r : ℚ}
    (hC : 0 < C) (hrep : 0 ≤ rep) (hopb : 0 ≤ opb) (hWc : 0 ≤ Wc) (hWcC : Wc ≤ C)
    (h5 : 2 * 10^18 * B ≤ 2 * rep * opb + 10^18) (h6 : 2 * Wc * 10^18 ≤ C * (2 * prop + 1))
    (h7 : opb * prop ≤ r * 10^18) :
    B * Wc / C ≤ rep * r / 10^18 + rep * opb / (2 * (10^18)^2) + 1/2 := by
  have hu : Wc / C ≤ (2 * prop + 1) / (2 * 10^18) := by rw [div_le_div_iff₀ hC (by positivity)]; nlinarith
  have hu1 : Wc / C ≤ 1 := (div_le_one hC).mpr hWcC
  have hu0 : 0 ≤ Wc / C := div_nonneg hWc hC.le
  have hb : B ≤ rep * opb / 10^18 + 1/2 := by
    have : (10:ℚ)^18 * (rep * opb / 10^18 + 1/2) * 2 = 2 * rep * opb + 10^18 := by field_simp
    nlinarith
  have hro : 0 ≤ rep * opb := mul_nonneg hrep hopb
  have h1 := mul_le_mul_of_nonneg_left hu (div_nonneg hro (by positivity : (0:ℚ) ≤ 10^18))
  have e1 : rep * opb / 10^18 * ((2 * prop + 1) / (2 * 10^18)) =
      rep * (opb * prop) / (10^18)^2 + rep * opb / (2 * (10^18)^2) := by field_simp
  have h7' : rep * (opb * prop) / (10^18)^2 ≤ rep * (r * 10^18) / (10^18)^2 :=
    div_le_div_of_nonneg_right (mul_le_mul_of_nonneg_left h7 hrep) (by positivity)
  have e2 : rep * (r * 10^18) / (10^18)^2 = rep * r / 10^18 := by field_simp
  rw [show B * Wc / C = B * (Wc / C) by ring]; nlinarith

private theorem ha_debt_bound {D D' rep Ed : ℚ} (h9 : 2 * 10^54 * rep - Ed ≤ 2 * 10^54 * (D - D')) :
    D' - Ed / (2 * 10^54) ≤ D - rep :=
  le_of_mul_le_pos (k := 2 * 10^54) (by positivity) (by
    have : 2 * 10^54 * (D' - Ed / (2 * 10^54)) = 2 * 10^54 * D' - Ed := by field_simp
    linarith)

noncomputable def haErrC (rep opb B C n SLT Ec Es Ev : ℚ) : ℚ :=
  rep * opb / (2 * (10^18)^2) + 1/2 + B * (n + Ev / (10^54 * 10^4)) / C +
    (B + 10^18) * SLT / (2 * 10^18 * 10^4) + (Es / 2 + Ec) / (10^4 * 10^54) + n

noncomputable def haErrC0 (B C n SLT Ec Es Ev : ℚ) : ℚ :=
  B * (n + Ev / (10^54 * 10^4)) / C + (B + 10^18) * SLT / (2 * 10^18 * 10^4) +
    (Es / 2 + Ec) / (10^4 * 10^54) + n

theorem ha_coll_bound (Wc Wc' C B X Y Z Ec Es Ev n SLT : ℚ) (hC : 0 < C) (hB : 0 ≤ B)
    (h1 : 10^4 * 10^54 * (Wc - Wc') ≤ X + Ec + n * 10^4 * 10^54)
    (h2 : 2 * X ≤ 2 * 10^54 * Y + Es)
    (h3 : 4 * 10^18 * C * Y ≤ 4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT)
    (h4 : 10^54 * Z ≤ 10^54 * 10^4 * (Wc + n) + Ev) :
    Wc - Wc' ≤ B * Wc / C + haErrC0 B C n SLT Ec Es Ev := by
  unfold haErrC0
  have hY : Y ≤ B * Z / C + (B + 10^18) * SLT / (2 * 10^18) :=
    le_of_mul_le_pos (k := 4 * 10^18 * C) (by positivity) (by
      have : 4 * 10^18 * C * (B * Z / C + (B + 10^18) * SLT / (2 * 10^18)) =
          4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT := by field_simp; ring
      linarith)
  have hz : Z ≤ 10^4 * (Wc + n) + Ev / 10^54 :=
    le_of_mul_le_pos (k := 10^54) (by positivity) (by
      have : (10:ℚ)^54 * (10^4 * (Wc + n) + Ev / 10^54) = 10^54 * 10^4 * (Wc + n) + Ev := by field_simp
      linarith)
  have hZ : B * Z / C ≤ B * Wc / C * 10^4 + B * (n * 10^4 + Ev / 10^54) / C := by
    rw [show B * Wc / C * 10^4 + B * (n * 10^4 + Ev / 10^54) / C =
        B * (10^4 * (Wc + n) + Ev / 10^54) / C by field_simp; ring]
    exact div_le_div_of_nonneg_right (mul_le_mul_of_nonneg_left hz hB) hC.le
  refine le_of_mul_le_pos (k := 10^4 * 10^54) (by positivity) ?_
  have e2 : 10^4 * 10^54 * (B * Wc / C + (B * (n + Ev / (10^54 * 10^4)) / C +
      (B + 10^18) * SLT / (2 * 10^18 * 10^4) + (Es / 2 + Ec) / (10^4 * 10^54) + n)) =
      10^54 * (B * Wc / C * 10^4 + B * (n * 10^4 + Ev / 10^54) / C +
        (B + 10^18) * SLT / (2 * 10^18)) + Es / 2 + Ec + n * 10^4 * 10^54 := by field_simp; ring
  nlinarith

theorem ha_combine (Wc Wc' D D' C B rep opb prop hf X Y Z Ec Es Ev Ed n SLT : ℚ)
    (hC : 0 < C) (hD : 0 < D) (hB : 0 ≤ B) (hrep : 0 ≤ rep) (hopb : 0 ≤ opb) (hWc : 0 ≤ Wc) (hWcC : Wc ≤ C)
    (h1 : 10^4 * 10^54 * (Wc - Wc') ≤ X + Ec + n * 10^4 * 10^54)
    (h2 : 2 * X ≤ 2 * 10^54 * Y + Es)
    (h3 : 4 * 10^18 * C * Y ≤ 4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT)
    (h4 : 10^54 * Z ≤ 10^54 * 10^4 * (Wc + n) + Ev)
    (h5 : 2 * 10^18 * B ≤ 2 * rep * opb + 10^18)
    (h6 : 2 * Wc * 10^18 ≤ C * (2 * prop + 1))
    (h7 : opb * prop ≤ hf * 10^18)
    (h8 : hf * D ≤ Wc * 10^18)
    (h9 : 2 * 10^54 * rep - Ed ≤ 2 * 10^54 * (D - D')) :
    Wc * D' - Wc * Ed / (2 * 10^54) - D * haErrC rep opb B C n SLT Ec Es Ev ≤ Wc' * D := by
  have hc := ha_coll_bound Wc Wc' C B X Y Z Ec Es Ev n SLT hC hB h1 h2 h3 h4
  have hBW0 := ha_share_bound hC hrep hopb hWc hWcC h5 h6 h7
  have hhf : rep * hf / 10^18 ≤ rep * Wc / D := by
    have h8' : hf ≤ Wc * 10^18 / D := by rw [le_div_iff₀ hD]; linarith
    simpa [show rep * (Wc * 10^18 / D) / 10^18 = rep * Wc / D by field_simp] using
      div_le_div_of_nonneg_right (mul_le_mul_of_nonneg_left h8' hrep) (by positivity : (0:ℚ) ≤ 10^18)
  have hcoll : Wc - Wc' ≤ rep * Wc / D + haErrC rep opb B C n SLT Ec Es Ev := by
    have : haErrC rep opb B C n SLT Ec Es Ev =
        rep * opb / (2 * (10^18)^2) + 1/2 + haErrC0 B C n SLT Ec Es Ev := by unfold haErrC haErrC0; ring
    linarith
  have e3 : D * (rep * Wc / D) = rep * Wc := by field_simp
  have e4 : Wc * (D' - Ed / (2 * 10^54)) = Wc * D' - Wc * Ed / (2 * 10^54) := by ring
  nlinarith [mul_le_mul_of_nonneg_left (ha_debt_bound h9) hWc, mul_le_mul_of_nonneg_left hcoll hD.le]

theorem ha_combine_target (Wc Wc' D D' C B rep opb prop δ T r X Y Z Ec Es Ev Ed n SLT : ℚ)
    (hC : 0 < C) (hB : 0 ≤ B) (hrep : 0 ≤ rep) (hopb : 0 ≤ opb) (hWc : 0 ≤ Wc) (hWcC : Wc ≤ C)
    (hT0 : 0 ≤ T)
    (h1 : 10^4 * 10^54 * (Wc - Wc') ≤ X + Ec + n * 10^4 * 10^54)
    (h2 : 2 * X ≤ 2 * 10^54 * Y + Es)
    (h3 : 4 * 10^18 * C * Y ≤ 4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT)
    (h4 : 10^54 * Z ≤ 10^54 * 10^4 * (Wc + n) + Ev)
    (h5 : 2 * 10^18 * B ≤ 2 * rep * opb + 10^18)
    (h6 : 2 * Wc * 10^18 ≤ C * (2 * prop + 1))
    (h7 : 2 * (opb * prop) < 2 * δ * 10^18 + 10^18)
    (hδT : δ < T) (hrr : r ≤ rep)
    (hT : 2 * (T * (D - r)) - (T - δ) - 10^18 < 2 * (10^18 * Wc - δ * r))
    (h9 : 2 * 10^54 * rep - Ed ≤ 2 * 10^54 * (D - D')) :
    T * D' - (T * Ed / (2 * 10^54) + (T - δ + 10^18) / 2 + rep / 2 +
      10^18 * haErrC rep opb B C n SLT Ec Es Ev) ≤ 10^18 * Wc' := by
  have hc := ha_coll_bound Wc Wc' C B X Y Z Ec Es Ev n SLT hC hB h1 h2 h3 h4
  have hBW := ha_share_bound hC hrep hopb hWc hWcC h5 h6 (r := δ + 1/2) (by linarith)
  have hW : 10^18 * (Wc - Wc') ≤ rep * δ + rep / 2 + 10^18 * haErrC rep opb B C n SLT Ec Es Ev := by
    have hE : haErrC rep opb B C n SLT Ec Es Ev =
        rep * opb / (2 * (10^18)^2) + 1/2 + haErrC0 B C n SLT Ec Es Ev := by unfold haErrC haErrC0; ring
    have e3 : (10:ℚ)^18 * (rep * (δ + 1/2) / 10^18 + rep * opb / (2 * (10^18)^2) + 1/2 +
        haErrC0 B C n SLT Ec Es Ev) = rep * δ + rep / 2 +
          10^18 * (rep * opb / (2 * (10^18)^2) + 1/2 + haErrC0 B C n SLT Ec Es Ev) := by field_simp; ring
    nlinarith
  have e4 : T * (D' - Ed / (2 * 10^54)) = T * D' - T * Ed / (2 * 10^54) := by ring
  nlinarith [mul_le_mul_of_nonneg_left (ha_debt_bound h9) hT0,
    mul_nonneg (by linarith : (0:ℚ) ≤ T - δ) (by linarith : (0:ℚ) ≤ rep - r)]

end ControllerAeneas.Proofs
