# Reversible Statechart Compiler (`RSC`)

An Elixir + `Statifier` model-to-model compiler that transforms hierarchical, concurrent, history-aware, and data-driven W3C **SCXML** Statecharts into **Reversible Canonical Traversable Flat Finite-State Machines (RCT-FSMs)**, losslessly decompiles any RCT-FSM back into a semantically equivalent and structurally isomorphic W3C SCXML document, and translates flat-FSM traces produced by linear/graph algorithms into concrete executable SCXML use cases.

## Key Capabilities

1. **Full W3C SCXML Operational Semantics**:
   - **OR-state hierarchy & lexical scope**: unambiguous `/`-qualified paths (`qpath`) and scope-aware resolution of duplicate local IDs (e.g., `TrafficLightCtrl.scxml`).
   - **AND-state orthogonality (`<parallel>`)**: nested parallel regions, static/dynamic `In(...)` predicates, simultaneous multi-region event broadcast with LCCA exit-set conflict resolution (fixing `T08`, `TrafficLightCtrl`, and Harel Watch `button.light`), and 1-step parallel re-entry (`T05`).
   - **Session-lifetime shallow & deep `<history>`**: exact backward-fixpoint liveness analysis (`RSC.Liveness`) computes `Live(C)` over the control-configuration graph—tracking history registers inside `P_h` (`T07`) and across parallel scope exits (`T10`) while eliminating unnecessary state blowup when registers are dead, with collision-free injective canonical IDs (`T09`).
   - **Complete action & data semantics**: pure-Elixir ECMAScript-subset AST parser/evaluator (`RSC.Expr`, no `Code.eval_string`), `<onentry>`/`<onexit>` `<assign>` & `<if>/<elseif>/<else>` execution, `<send delay=...>` / `<cancel>` timers, `<raise>` internal event queue, `<final>` / `done.state.<parent>` events, `_event.data` payload branching, and predicate-signature deduplicated witness domains.
2. **Lossless Reversibility (RCT-FSM ↔ SCXML)**:
   - Layer 1 exposes a closed, deterministic, 100%-reachable flat Mealy-style graph (`initial`, `alphabet`, `states`, `transitions`).
   - The factored `schema` preserves hierarchy, datamodel, domains, and transition catalog (backed by `Statifier.parse/2` + `Saxy.SimpleForm` structural preservation, with **zero** raw XML embedded).
   - `RSC.Decompiler` cross-validates the flat graph against the factored schema and reconstructs a W3C SCXML document with 100% canonical AST isomorphism and 100% re-compilation FSM isomorphism.
3. **Linear Algorithm Traversal & SCXML Use-Case Translation**:
   - `RSC.Algorithms` provides Layer-1 BFS shortest paths, waypoint chaining, transition coverage, random walks, and a Tabular Q-Learning environment (`RSC.Algorithms.RlEnv`).
   - `RSC.UseCaseTranslator` maps any flat FSM trace into concrete SCXML steps (`send_event`, `fire_timer`, `microstep_auto`, `internal_event`, `cycle_tick`, `advance_clock`, `send_event_open`) and replays them step-by-step on `RSC.Interpreter` (both original and decompiled SCXML).

## Reproducing the paper

Verified toolchain versions used for the NFM 2027 evaluation:
- **Elixir / Erlang/OTP**: `Elixir 1.19.0` / `OTP 28` (`mix deps.get && mix deps.compile`)
- **Lean 4**: pinned in [`proofs/lean-toolchain`](proofs/lean-toolchain) (`leanprover/lean4:v4.36.0`)
- **Node / SCION (for external differential checks)**: `Node v25.2.1` and `@scion-scxml/scxml@4.3.28` (`SCION 4.3.28`)

### 1. Check the Lean 4 mechanization

```bash
cd proofs
lake build
lake env lean CheckAxioms.lean
```

Expected output: `Build completed successfully (6 jobs).`, and every theorem in `CheckAxioms.lean` (`prop1a_*`, `prop1b_*`, `lfp_live*_sound`) reports only standard Lean axioms (`propext`, `Classical.choice`, `Quot.sound`) with zero `sorryAx` and zero custom axioms (see [`proofs/README.md`](proofs/README.md)).

### 2. Reproduce liveness pruning (`with_liveness` vs. `without_liveness`)

Self-contained synthetic models `T01–T11` (`benchmarks/models/synth/`) and the 39 W3C SCXML IRP fixtures (`test/fixtures/w3c_irp/`) are bundled directly in this repository. External benchmark models `M1–M8` are read from `../statechart_flattener` (or `$STATECHART_FLATTENER_ROOT`) pending itemis license confirmation.

```bash
# In-repo synthetic benchmark (self-contained)
mix run -e 'RSC.CLI.main(System.argv())' -- ablate benchmarks/models/synth/T03_orthogonal.scxml
# Expected: with_liveness=14 states (34 transitions), without_liveness=32 states (88 transitions), ratio=2.29x

# M7 TrafficLightCtrl (requires ../statechart_flattener or STATECHART_FLATTENER_ROOT)
mix run -e 'RSC.CLI.main(System.argv())' -- ablate ../statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml
# Expected: with_liveness=73 states (233 transitions), without_liveness=1309 states (6905 transitions), ratio=17.93x

# Compile individually with and without liveness pruning
mix run -e 'RSC.CLI.main(System.argv())' -- compile ../statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml out/m7_pruned.json
mix run -e 'RSC.CLI.main(System.argv())' -- compile --no-liveness ../statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml out/m7_unpruned.json
```

### 3. Test suite & full paper exports

```bash
# Fetch and compile dependencies (statifier, jason, xml_builder)
mix deps.get && mix deps.compile

# Run the full ExUnit verification suite
mix test --trace
```

The paper export scripts (`scripts/export_paper_metrics.exs`, `scripts/export_w3c_irp.exs`, `scripts/run_history_amnesia_experiment.exs`) default to sibling directories (`../statechart_flattener`, `../Joao_Nasa`) and `node` on `PATH`, and accept overrides via `STATECHART_FLATTENER_ROOT`, `REPRO_DIR`, `SCION_DIR`, `NODE_BIN`, `JOAO_NASA_ROOT`, and `ARTIGO_WORKSPACE_ROOT`.

## CLI Usage

```bash
# Compile an SCXML model to RCT-FSM JSON (with optional --no-liveness / --no-schema)
mix run -e 'RSC.CLI.main(System.argv())' -- compile examples/03_shallow_deep_history.scxml out/03_rct.json
mix run -e 'RSC.CLI.main(System.argv())' -- compile --no-liveness examples/03_shallow_deep_history.scxml out/03_unpruned.json

# Compare state/transition counts with vs. without backward liveness pruning
mix run -e 'RSC.CLI.main(System.argv())' -- ablate benchmarks/models/synth/T03_orthogonal.scxml

# Decompile an RCT-FSM JSON back to W3C SCXML
mix run -e 'RSC.CLI.main(System.argv())' -- decompile out/03_rct.json out/03_reversed.scxml

# Run full round-trip + 3-way differential verification
mix run -e 'RSC.CLI.main(System.argv())' -- roundtrip examples/05_nested_parallel_history.scxml

# Generate a standalone interactive HTML/SVG visualizer for any single SCXML file
mix run -e 'RSC.CLI.main(System.argv())' -- visualize examples/05_nested_parallel_history.scxml out/05_visualizer.html

# Regenerate the full 13-model interactive conversion studio gallery (examples 01..09 + M2/M6/M7 + Harel Watch)
mix run scripts/generate_visualizer.exs
```

## Interactive Conversion Studio

Open the [live GitHub Pages studio](https://jvrmalv.github.io/reversible-statechart-flattener/) or open [benchmarks/outputs/visualizer.html](benchmarks/outputs/visualizer.html) locally in any browser (zero external CDN dependencies, 100% offline-ready):
1. **Statechart ↔ Flat RCT-FSM**: Synchronized hierarchical SCXML diagram (composite boxes, dashed `<parallel>` orthogonal lanes, `H`/`H*` badges) paired with a zoomable/searchable flat RCT-FSM SVG (or 64-config Control Quotient for Watch). Clicking nodes inspects `C`, guard data `D`, live history registers `H` vs `Live(C)`, and enables interactive step traversal.
2. **Use-Case Replay & Live Harel Watch Simulator**: Step-by-step playback of verified flat-FSM use cases replayed on SCXML, with variable diff highlighting, output action stream, and a live Citizen Quartz LCD watch face for `M8_HarelWatch`.
3. **Lossless SCXML Reversibility**: Side-by-side Original vs Decompiled SCXML diff viewer plus browsable Layer-2 factored schema tables (Domains, Backward History Liveness `Live(C)`, Transition Catalog).
4. **Pipeline & Benchmarks**: Live 7-stage compiler telemetry and the verified 18-model benchmark table.

## Documentation

- [Interactive Conversion Visualizer (GitHub Pages)](https://jvrmalv.github.io/reversible-statechart-flattener/)
- [Interactive Conversion Visualizer (`benchmarks/outputs/visualizer.html`)](benchmarks/outputs/visualizer.html)
- [Architecture & Feature Mapping (`docs/ARCHITECTURE_AND_MAPPING.md`)](docs/ARCHITECTURE_AND_MAPPING.md)
- [Progressive Examples & Harel Watch Walkthrough (`docs/EXAMPLES_WALKTHROUGH.md`)](docs/EXAMPLES_WALKTHROUGH.md)
- [Generated Benchmark Report (`benchmarks/outputs/benchmark_report.md`)](benchmarks/outputs/benchmark_report.md)
