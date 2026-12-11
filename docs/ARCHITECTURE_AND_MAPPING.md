# Architecture & Feature Mapping: Toward a Fully Equivalent, Reversible, Traversable Statechart-to-FSM Compiler

## 1. Executive Summary

Prior flattening efforts in `statechart_flattener` (`lib/scxml_flattener_full.exs`, commit `33eb595`) established the **History-as-State Product Automaton** paradigm, turning shallow and deep history pseudo-states into explicit registers in the flat state identifier. However, as documented in the repository's own audit and NFM 2027 evaluation (`RQ4`–`RQ6`), that compiler produced a **distinct machine** from the input SCXML statechart on real models—most visibly on Harel's Citizen Quartz Multi-Alarm III Watch (`watch.scxml`), where `lap` and `pause` configurations in `Stop_Watch.Operation` were unreachable, `<onentry>`/`<onexit>` assignments were ignored, shared events across parallel regions dropped secondary reactions, and the flattened output could **not** be reversed back into a functioning SCXML statechart.

`reversible_statechart_compiler` (`RSC`, implemented in **Elixir** with **`Statifier` 1.9.0**) resolves every structural, semantic, and reversibility gap by compiling W3C SCXML into a **Reversible Canonical Traversable FSM (RCT-FSM)** (`rct-fsm-v1`), equipped with:
1. A **Layer-1 Flat FSM** ($M_{\text{flat}} = (Q, \Sigma, \Gamma, \delta, \lambda, q_0)$) directly consumable by BFS, transition coverage, random walks, and tabular Q-Learning (`RSC.Algorithms.RlEnv`).
2. A **Factored Reversible Schema** (`schema`—hierarchy, datamodel, domains, history catalog, and transition catalog, with **zero raw XML embedded**) enabling lossless bidirectional decompilation (`decompile(compile(S)) ≅ S`) and compilation idempotence (`compile(decompile(M)) ≅ M`).
3. An **Exact W3C Operational Semantics & Use-Case Translator** (`RSC.Semantics`, `RSC.Interpreter`, `RSC.UseCaseTranslator`) that translates any flat FSM trace back into executable SCXML steps and replays them identically on both original and reversed SCXML.

---

## 2. Complete Mapping: What a Full-Fledged Reversible Statechart Compiler Needs

| # | Statechart / W3C SCXML Feature | Previous `scxml_flattener_full.exs` Limitation | Required Compiler Capability | Implemented in `RSC` |
| :--- | :--- | :--- | :--- | :--- |
| **1** | **Unambiguous Scope & Duplicate IDs** | Underscore concatenation (`parent_child`) + heuristic global search; failed or needed manual renaming on duplicate IDs (`TrafficLightCtrl`: `main`, `Red`, `Green`, `Yellow`). | Qualified path (`qpath`, `/` separator) for every node + lexical scope resolution (children → siblings → ancestors) keeping `local_id` and `anonymous` flag intact. | `RSC.Parser` (backed by `Statifier.parse/2` + `Saxy.SimpleForm`) |
| **2** | **AND-State Parallel Broadcast & Conflict Preemption** | Kept only 1 transition per `(event, cond)` in document order; dropped secondary region reactions (`T08`, Watch `button.light`, `M5`, `M7`). | Full W3C LCCA exit-set intersection check (`remove_conflicting_transitions`): conflicting transitions preempt by inner-source then doc-order; non-conflicting orthogonal transitions fire **simultaneously** in one microstep. | `RSC.Semantics.select_transitions/6`, `remove_conflicting_transitions/3` |
| **3** | **1-Step Parallel Re-Entry (`T05`)** | Transitions from inside `<parallel id="P">` targeting `P` produced dangling targets (`T05`: 8/38 dangling). | LCCA-based `compute_exit_set` + `compute_entry_set`: exiting `P` exits all active regions, records history, and re-enters all regions of `P` cleanly. | `RSC.Semantics.find_lcca/2`, `compute_exit_set/3`, `compute_entry_set/5` |
| **4** | **`<onentry>` / `<onexit>` Action & `<if>/<elseif>/<else>` Semantics** | Ignored `<onentry>`/`<onexit>` `<assign>` updates and `<if>` blocks during state expansion (`M2`: 21 vs 11 states; `M3`: 43 vs 13 states; Watch `time_set` updates dropped). | Execute `<onexit>` (deepest-first) → transition actions (doc-order) → `<onentry>` (shallowest-first), including nested `<if>/<elseif>/<else>`, preserving multiple block boundaries in IR. | `RSC.Semantics.execute_stmts/5`, `RSC.Compiler` |
| **5** | **History Recording Lifetime & Condition `(C_B)`** | Heuristic `U1` wiped history on parallel-region exit (`T10`); `U2` overwrote active-parent history on internal reads (`T07`); Watch-specific substring tag heuristics (`T09` clashes). | Exact W3C session-lifetime `record_history_on_exit` + **Backward-Fixpoint History Liveness Analysis (`Live(C)`)** + injective `C[...]|D[...]|H[...]` IDs. Exact on `T07`, `T09`, `T10` with zero model-specific heuristics. | `RSC.Liveness.compute/1`, `RSC.Compiler` |
| **6** | **Named `.entry_0` Deep History in Parallel Regions** | `detect_history` explicitly skipped `.entry_0` deep histories inside `<parallel>` (`M7`: `main.trafficlight.entry_0`, `main.timer.entry_0`). | Uniform treatment of all `<history type="shallow|deep">` elements regardless of naming convention (`M7` deep history and Watch `Stop_Watch.entry_0` both fully preserved). | `RSC.Parser`, `RSC.Semantics` |
| **7** | **Expression Parsing Without `Code.eval_string`** | Regex substitution (`&&` → `and`, `%` → `rem`) + `Code.eval_string` (slow, security risk on untrusted XML, fails on nested parens/ternary). | Pure-Elixir recursive-descent AST parser and evaluator supporting ternary `?:`, `&&`/`||`, `%`, `In()`, `_event.data`, `Math.*`, and `:unknown` short-circuiting. | `RSC.Expr` |
| **8** | **Data Domains, `_event.data` & Open/Display Assignments** | Hardcoded `0..10` window; `_event.data` and `get_hour()` left vars frozen (`Elevator`: 3 states); time vars collapsed to `[0, 1]`. | Exact concrete domains for small ints (`M2`=11, `M3`=13); `_event.data` payload branching (`Elevator` multi-floor up/down); predicate-signature deduplicated witness domains + flow propagation (`Watch`: `time` `[0,1,10,36000,864000]`, `alarm_1_time`/`alarm_2_time`/`time_set` `[0,36000]`). | `RSC.Domains.analyze/3`, `RSC.Compiler` |
| **9** | **Continuous Eventless Self-Loops vs Targeted `_auto`** | Mixed eventless self-loops (`time = time + 1`) with targeted `_auto`, causing SCION infinite macrostep hangs on `watch.scxml` and `M5`. | Explicit transition `kind` taxonomy: `"eventless"` (`_auto`), `"cycle_tick"` (`_tick`), `"timer"`, `"internal"`, `"external"`, `"data_advance"`. | `RSC.Semantics.is_cycle_tick?/1`, `RSC.Compiler` |
| **10** | **Timers (`<send delay=...>` / `<cancel>`) & Internal Queue (`<raise>`) & `<final>`** | `<cancel>`, `<raise>`, `<final>`, `<donedata>` unsupported or dropped. | `<send>` with `delay`/`delayexpr` schedules timer events (`kind: "timer"`); `<cancel>` cancels by `sendid`; `<raise>`/immediate `<send>` enqueue internal events (`kind: "internal"`); `<final>` emits `done.state.<parent>`. | `RSC.Parser`, `RSC.Semantics`, `RSC.Interpreter` |
| **11** | **On-the-Fly Fused Exploration** | Materialized full $S \times D$ Cartesian product (8,192 states in Watch) before history BFS. | Single fused demand-driven forward BFS over reachable `(Config, GuardData, LiveHist)` tuples only. | `RSC.Compiler` |
| **12** | **Lossless Decompilation & Cross-Validation** | One-way compilation only; hierarchy, `<onentry>`/`<onexit>`, `<if>`, display variables, and original targets unrecoverable. | Factored `schema` + Layer-1 `fired` transition IDs allow `RSC.Decompiler` to cross-validate and reconstruct an AST-isomorphic and compilation-idempotent W3C SCXML. | `RSC.Decompiler`, `RSC.Serializer`, `RSC.Verifier` |
| **13** | **Use-Case Translation Back to SCXML** | No mapping from flat FSM paths back to SCXML execution steps. | `RSC.UseCaseTranslator` translates flat `Trace` steps into concrete SCXML actions (`send_event`, `fire_timer`, `microstep_auto`, `internal_event`, `cycle_tick`, `advance_clock`, `send_event_open`) and verifies step-by-step replay on `RSC.Interpreter`. | `RSC.Algorithms`, `RSC.UseCaseTranslator` |

---

## 3. Why `watch.scxml` Missed `lap` and `pause` in the Previous Compiler

In `harel_watch/watch.scxml`:
- Entering `Stop_Watch` starts in `Zero`.
- Pressing `button.light` triggers `Zero -> Operation` (in `modes`) **and** `off -> on` (in `light`).
- Because the previous compiler only kept one transition per `(event, cond)` in document order, and `<state id="modes">` comes before `<state id="light">`, `button.light` dropped the `light` transition; similarly inside `Operation`:
  - `display/regular --button.onoff--> display/lap`
  - `Operation --button.onoff [In('pause') && In('regular')]--> Zero`
  - `run/count --button.light--> run/pause`
  Combined with `Zero -> Operation` and `Stop_Watch.entry_0` / `In('pause')` evaluation bugs in `scxml_flattener_full.exs`, `Operation` collapsed to a single configuration and `lap`/`pause` were never reached.
- In `RSC`, **all 64 control configurations**—including all **16 `Stop_Watch.Operation` configurations** (`{regular, lap} × {count, pause} × {quiet, beep} × {off, on}`)—are reachable and verified.

---

## 4. Integration with `Statifier` 1.9.0 & Oracle Findings

`RSC` uses `{:statifier, "~> 1.9"}` directly:
1. **`RSC.Parser`** invokes `Statifier.parse(xml, validate: false)` for core SCXML document parsing, paired with a companion `Saxy.SimpleForm` structural pass (using Statifier's `Saxy` dependency) to preserve elements `Statifier` v1.9.0 omits or flattens (`<cancel>`, `<donedata>`, exact `child_order`, multiple `<onentry>`/`<onexit>` block boundaries, empty `expr=""`, `<initial>` style).
2. **`RSC.StatifierOracle`** wraps `Statifier.parse/2`, `Statifier.initialize/2`, `Statifier.send_sync/3`, and `Statifier.active_leaf_states/1` for direct differential cross-validation.
3. **Discovered `Statifier` 1.9.0 Runtime Edge Cases**: Running `StatifierOracle` on the 11 NFM stress models (`T01`–`T11`) revealed that `Statifier`'s own interpreter v1.9.0 produces illegal configurations on:
   - **`T05` (1-step parallel re-entry)**: leaves `["R1_a", "R2_a", "R2_b"]` active simultaneously.
   - **`T07` (internal history read)**: leaves `["A1", "A2"]` active simultaneously.
   - **`T10` (partial parallel entry across scope exit)**: drops `R2_0`, leaving only `["S2"]`.
   `RSC.Semantics` and `RSC.Interpreter` strictly follow W3C LCCA exit/entry sets and produce exact legal configurations on all three (`["R1_a", "R2_a"]`, `["A1"]`, and `["S2", "R2_0"]`).

---

## 5. Formal Model & Bidirectional Lens Laws

### 5.1 RCT-FSM Structure
An RCT-FSM is a pair $(M_{\text{flat}}, \Sigma_{\text{schema}})$ where:
- **Layer 1 ($M_{\text{flat}}$)**: $(Q, A, \Gamma, \delta, \lambda, q_0)$ with canonical state identifiers $\kappa(c, d, h_{\text{live}}) = \texttt{C[}c\texttt{]|D[}d\texttt{]|H[}h_{\text{live}}\texttt{]}$, where $h_{\text{live}} = h|_{\mathrm{Live}(c)}$ is restricted to backward-live history registers at control configuration $c$.
- **Factored Schema ($\Sigma_{\text{schema}}$)**: $(\text{DocMeta}, \text{Datamodel}, \text{Domains}, \text{Histories}, \text{Hierarchy}, \text{TransitionCatalog})$.

### 5.2 Backward History Liveness Theorem
For every transition $t$ from control configuration $c$ to $c'$:
$$\mathrm{Kill}(t) = \{ h \in \mathcal{H} \mid P_h \in \mathrm{exit\_set}(t) \}, \qquad \mathrm{Read}_{\text{pre}}(t) = \mathrm{Read}(t) \setminus \mathrm{Kill}(t)$$
$$\mathrm{Live}(c) = \bigcup_{t: c \to c'} \Big(\mathrm{Read}_{\text{pre}}(t) \cup \big(\mathrm{Live}(c') \setminus \mathrm{Kill}(t)\big)\Big)$$
Because any state $q$ whose history register $h \notin \mathrm{Live}(c)$ can never affect future history resolution before $h$ is overwritten by exiting $P_h$, projecting history contexts onto $\mathrm{Live}(c)$ preserves **exact** W3C history semantics (including `T07` and `T10`) while collapsing dead history dimensions.

### 5.3 Bidirectional Lens & Use-Case Soundness
For every SCXML model $S$ in the supported W3C fragment:
1. **Put-Get / AST Isomorphism**: $\mathrm{canonical\_ast}(\mathrm{parse}(\mathrm{decompile}(\mathrm{compile}(S)))) = \mathrm{canonical\_ast}(\mathrm{parse}(S))$.
2. **Get-Put / Compilation Idempotence**: $\mathrm{compile}(\mathrm{decompile}(\mathrm{compile}(S))) \cong_{\text{FSM}} \mathrm{compile}(S)$.
3. **Use-Case Replay Soundness**: Every Layer-1 flat FSM trace $\tau = q_0 \xrightarrow{a_1} q_1 \cdots \xrightarrow{a_k} q_k$ translates via `RSC.UseCaseTranslator` to an SCXML action sequence $\hat{\tau}$ whose execution on both $S$ and $\mathrm{decompile}(\mathrm{compile}(S))$ visits the exact sequence of active configurations $c_0, c_1, \dots, c_k$ and domain-consistent guard valuations $d_0, d_1, \dots, d_k$.
