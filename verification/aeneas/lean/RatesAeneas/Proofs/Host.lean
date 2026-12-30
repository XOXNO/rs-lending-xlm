-- `@[step]` specifications for the host `I256` model in `FunsExternal.lean`.
module
public import RatesAeneas.FunsExternal
@[expose] public section
open Aeneas Aeneas.Std Result rates_aeneas

namespace rates_soroban_sdk_aeneas_shim.I256
abbrev InRange (v : Int) : Prop := MIN ≤ v ∧ v ≤ MAX
@[step] theorem from_i128_spec (env : rates_soroban_sdk_aeneas_shim.Env) (i : Std.I128) :
    from_i128 env i ⦃ v => (v : Int) = i.val ⦄ := (WP.spec_ok _).mpr rfl
@[step] theorem mul_spec (a b : rates_soroban_sdk_aeneas_shim.I256) (h : InRange ((a : Int) * b)) :
    mul a b ⦃ c => (c : Int) = (a : Int) * b ⦄ := by
  change SorobanLeanAeneas.SdkModels.I256.mul a b ⦃ _ ⦄
  rw [(SorobanLeanAeneas.SdkModels.I256.mul_ok_iff a b ((a : Int) * b)).mpr ⟨h, rfl⟩]; exact (WP.spec_ok _).mpr rfl
@[step] theorem sub_spec (a b : rates_soroban_sdk_aeneas_shim.I256) (h : InRange ((a : Int) - b)) :
    sub a b ⦃ c => (c : Int) = (a : Int) - b ⦄ := by
  change SorobanLeanAeneas.SdkModels.I256.sub a b ⦃ _ ⦄
  rw [(SorobanLeanAeneas.SdkModels.I256.sub_ok_iff a b ((a : Int) - b)).mpr ⟨h, rfl⟩]; exact (WP.spec_ok _).mpr rfl
@[step] theorem add_spec (a b : rates_soroban_sdk_aeneas_shim.I256) (h : InRange ((a : Int) + b)) :
    add a b ⦃ c => (c : Int) = (a : Int) + b ⦄ := by
  change SorobanLeanAeneas.SdkModels.I256.add a b ⦃ _ ⦄
  rw [(SorobanLeanAeneas.SdkModels.I256.add_ok_iff a b ((a : Int) + b)).mpr ⟨h, rfl⟩]; exact (WP.spec_ok _).mpr rfl
@[step] theorem div_spec (a b : rates_soroban_sdk_aeneas_shim.I256) (hb : (b : Int) ≠ 0) (h : InRange (Int.tdiv a b)) :
    div a b ⦃ q => (q : Int) = Int.tdiv a b ⦄ := by
  change SorobanLeanAeneas.SdkModels.I256.div a b ⦃ _ ⦄
  rw [(SorobanLeanAeneas.SdkModels.I256.div_ok_iff a b (Int.tdiv a b)).mpr ⟨hb, h, rfl⟩]; exact (WP.spec_ok _).mpr rfl
@[step] theorem rem_euclid_spec (a b : rates_soroban_sdk_aeneas_shim.I256) (hb : (b : Int) ≠ 0)
    (h : ¬ ((a : Int) = MIN ∧ (b : Int) = -1)) :
    rem_euclid a b ⦃ r => (r : Int) = Int.emod a b ⦄ := by
  change SorobanLeanAeneas.SdkModels.I256.rem_euclid a b ⦃ _ ⦄
  rw [(SorobanLeanAeneas.SdkModels.I256.rem_euclid_ok_iff a b (Int.emod a b)).mpr ⟨hb, h, rfl⟩]; exact (WP.spec_ok _).mpr rfl
@[step] theorem eq_spec (a b : rates_soroban_sdk_aeneas_shim.I256) :
    Insts.CoreCmpPartialEqI256.eq a b ⦃ c => c ↔ a = b ⦄ := (WP.spec_ok _).mpr decide_eq_true_iff
@[step] theorem partial_cmp_spec (a b : rates_soroban_sdk_aeneas_shim.I256) :
    Insts.CoreCmpPartialOrdI256.partial_cmp a b ⦃ o => o = some (compare (a : Int) b) ⦄ := (WP.spec_ok _).mpr rfl
@[step] theorem to_i128_spec (v : rates_soroban_sdk_aeneas_shim.I256) :
    to_i128 v ⦃ o => o = IScalar.tryMkOpt .I128 v ⦄ := (WP.spec_ok _).mpr rfl
end rates_soroban_sdk_aeneas_shim.I256
