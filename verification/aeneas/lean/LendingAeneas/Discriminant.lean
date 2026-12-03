module
public meta import Aeneas.Data.Discriminant

public section

open Lean Elab Command Aeneas.Discriminant

/-- Use the pinned Aeneas generator with an instance name qualified by the
enum's Lean name. Independently extracted crates can use the same Rust enum
basename without producing conflicting Lean imports. -/
syntax (name := lendingDiscriminant) "lending_discriminant" ident ("[" num,* "]")? : attr

meta initialize registerBuiltinAttribute {
  name := `lendingDiscriminant
  descr := "Generate an Aeneas discriminant with an enum-qualified instance name"
  add := fun declName stx _ => withRef stx do
    let original ← match stx with
      | `(attr| lending_discriminant $ty) => `(attr| discriminant $ty)
      | `(attr| lending_discriminant $ty [$values,*]) =>
          `(attr| discriminant $ty [$values,*])
      | _ => throwUnsupportedSyntax
    let (ty, values) ← elabReadDiscriminantAttribute original
    liftCommandElabM do
      let [definition, instanceCommand] ←
        liftTermElabM (generateReadDiscriminantCmds declName ty values)
        | throwError "unexpected Aeneas discriminant generator output"
      let `(command| @[expose] public instance $binders:bracketedBinder* :
          $instanceType:term where read_discriminant := $read:term) := instanceCommand
        | throwError "unexpected Aeneas discriminant instance"
      let name := mkIdent (Name.mkStr (`_root_ ++ declName) "instDiscriminant")
      elabCommand definition
      elabCommand (← `(command| @[expose] public instance $name:ident
        $binders:bracketedBinder* : $instanceType where read_discriminant := $read))
}
