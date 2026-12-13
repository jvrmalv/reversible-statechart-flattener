# Mechanized Proof of Proposition 1(a)–(b) in Lean 4

Self-contained Lean 4 formalization (zero external dependencies) of Proposition 1(a)–(b) for the Reversible Statechart Compiler (`RSC`):

- **`RscProof/Proposition1.lean`**:
  - Abstract statechart model (`StatechartModel`) with `U_exit`, concrete step relation `Step`, execution traces `ExecTrace`, and structural over-approximation `(V_C, E_C)`.
  - **Proposition 1(a)** (`prop1a_session_invariant`, `prop1a_session_invariant_eq`, `prop1a_reachable`): session-lifetime invariant for `η(h)` (`none` / `⊥` before first exit of `P h`, and `some (ν h C_x)` for the most recent exiting step `C_x` thereafter).
  - **Proposition 1(b)** (`prop1b_strong_bisimulation`, `prop1b_projected_machine_bisimulation`, `prop1b_lfp_strong_bisimulation`): generalized `(R \ K)` backward-liveness soundness (`LiveHSound`, `LiveDSound`), least-fixpoint (`lfpRel`) and finite Kleene-iteration soundness, and strong bisimulation under projection `π(C, D, η) = (C, D|_{Live_D(C)}, η|_{Live_H(C)})`.

## Build & Verify

```bash
lake build
lake env lean CheckAxioms.lean
```

All theorems depend solely on standard Lean 4 axioms (`propext`, `Classical.choice`, `Quot.sound`), with zero `sorryAx` and zero custom axioms.
