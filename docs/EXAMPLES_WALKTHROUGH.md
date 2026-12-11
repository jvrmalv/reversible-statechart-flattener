# Progressive Examples & Harel Watch Walkthrough

This walkthrough illustrates how `RSC` compiles intuitive progressive SCXML statecharts (`examples/01`–`09`), existing repository benchmarks (`M1`–`M7`), the 11 NFM stress models (`T01`–`T11`), and **Harel's Citizen Quartz Multi-Alarm III Watch** (`watch.scxml` & `watch_subdiagrams.scxml`) into Reversible Canonical Traversable FSMs (RCT-FSMs), reverses them back to SCXML, and replays flat-FSM use cases on the original statecharts.

---

## 1. Progressive Examples (`examples/01`–`09`)

### Example 1: OR-State Hierarchy (`01_hierarchy_oven.scxml`)
- **Features**: Composite state `on` with initial `idle`, inner states `preheating` and `baking`, and high-level `power -> off` transition inherited by all children.
- **Metrics**: **4** states, **8** transitions, **4** configs, `0/0/0/0` defects, `ast_iso = true`, `fsm_iso = true`, `diff_divs = 0`.

```mermaid
stateDiagram-v2
    [*] --> off
    off --> on_idle : power
    on_idle --> on_preheating : start
    on_preheating --> on_baking : temp_ok
    on_preheating --> on_idle : cancel
    on_baking --> on_idle : done
    on_idle --> off : power
    on_preheating --> off : power
    on_baking --> off : power
```

### Example 2: Guarded Dimmer with `<onentry>` (`02_guarded_dimmer.scxml`)
- **Features**: `<datamodel>` variable `level`, `<onentry>` reset `<assign location="level" expr="0"/>` in `Off`, and guarded transitions `level > 1` / `level <= 1` in `On`.
- **Why exact W3C LTS matters**: Because `<onentry>` resets `level = 0` whenever `Off` is entered, `Off` is only reachable with `level = 0`, yielding **4** reachable states (`Off|level=0`, `On|level=3`, `On|level=2`, `On|level=1`) and **7** transitions (matching exact W3C LTS rather than keeping unreachable `(Off, level=1..3)` pairs).

### Example 3: Shallow vs. Deep History (`03_shallow_deep_history.scxml`)
- **Features**: Composite state `Work` with both `<history id="H_shallow" type="shallow">` and `<history id="H_deep" type="deep">` over nested `Editor/{View, Typing}`.
- **Behavior**: Leaving from `Editor/Typing` to `Paused`:
  - `resume_shallow -> H_shallow` restores `Editor` and enters its default child `View` (`Work/Editor/View`).
  - `resume_deep -> H_deep` restores the exact leaf `Work/Editor/Typing`.
- **Metrics**: **6** states, **12** transitions, **4** configs, `0/0/0/0` defects.

### Example 4: Parallel Broadcast & `In()` Predicates (`04_parallel_broadcast.scxml`)
- **Features**: 3 orthogonal regions (`motor`, `lamp`, `monitor`) inside `<parallel id="Active">`, simultaneous `go` and `stop` broadcast, `cond="In('running') && In('lit')"`, and internal `<send event="motor.started"/>`.
- **Metrics**: **12** states, **22** transitions, **4** configs, `0/0/0/0` defects. Also cross-validated directly against `Statifier.Interpreter` (`RSC.StatifierOracle`).

### Example 5: Nested Parallel Regions & Multi-Level Deep History (`05_nested_parallel_history.scxml`)
- **Features**: Watch-style `Normal` (`H_normal` deep) containing `Clock` and `Stopwatch` (`H_sw` deep), where `Stopwatch` contains `Zero` and `<parallel id="Running">` (`display: {live, frozen}` × `counter: {counting, paused}`) with `reset [In('live') && In('paused')]`.
- **Metrics**: **22** states, **43** transitions, **7** configs, `0/0/0/0` defects.

### Example 6: `<onentry>` `<if>/<elseif>/<else>` & `<send delay>` / `<cancel>` Timers (`06_entry_exit_if_timers.scxml`)
- **Features**: `Arming` schedules `arm_timer` (`<send id="arm_timer" event="arm_timeout" delay="2s"/>`) and branches `<if cond="retries < 2">` in `<onentry>`, while `<onexit>` executes `<cancel sendid="arm_timer"/>`.
- **Metrics**: **7** states, **10** transitions, **3** configs, `0/0/0/0` defects.

### Example 7: `_event.data` Payload Elevator (`07_payload_elevator.scxml`)
- **Features**: Parameterized `call` event (`_event.data > currentFloor && _event.data <= 3`), automatic `_event.data` domain inference (`0..3`), and eventless `_auto` microsteps moving floor-by-floor in `MovingUp` / `MovingDown`.
- **Metrics**: **16** states, **24** transitions, **3** configs (`Idle`, `Moving/MovingUp`, `Moving/MovingDown`), `0/0/0/0` defects.
- **Translated Use Case**: `RSC.Algorithms.bfs_waypoints` finds the shortest flat path to go up to floor 2 and back down to floor 1; `RSC.UseCaseTranslator` translates `call [_event.data=2]`, `_auto`, `_auto`, `call [_event.data=1]`, `_auto` into concrete SCXML steps with payload `2` and `1` and verifies exact replay.

### Example 8: Combined History Edge Cases (`08_history_edge_cases.scxml`)
- **Features**: Combines `T07` (internal read of `H_modeA` while `ModeA` is active), `T09` (prefix-clashing names `Clock`, `ClockAlarm`, `Idle`), and `T10` (exiting parallel `Session` to `Suspended` and re-entering via default `Session` without forgetting `H_modeA`).
- **Metrics**: **18** states, **48** transitions, **5** configs, `0/0/0/0` defects, `0` divergences.

### Example 9: `<final>`, `<donedata>`, and `<raise>` (`09_final_and_raise.scxml`)
- **Features**: `<raise event="auto_advance"/>` inside `Step1` `<onentry>`, `<final id="Done">` with `<donedata>`, and automatic `done.state.Workflow` transition to `Finished`.
- **Metrics**: **4** states, **6** transitions, **4** configs, `0/0/0/0` defects.

---

## 2. Repository Benchmark Comparison (`M1`–`M8`)

| Benchmark | Previous (`scxml_flattener_full.exs`) | `RSC` (Elixir + Statifier) | Key Semantic Improvement |
| :--- | :---: | :---: | :--- |
| `M1_LightSwitch` | 2 / 2 | **2 / 2** (`2` configs) | Exact parity + lossless reversal |
| `M2_DimmableLightSwitch` | 21 / 31 | **11 / 21** (`2` configs) | `<onentry>` `brightness=0` eliminates unreachable `(Off, 1..10)` states |
| `M3_MotionLightSwitch` | 43 / 107 | **13 / 37** (`4` configs) | `<onentry>` assigns match exact W3C LTS |
| `M4_LightAndMotionSensing` | 672 / 2,008 | **297 / 982** (`8` configs) | `<onentry>` assigns + backward history liveness |
| `M5_PresenceSimulation` | 946 / 4,268 | **266 / 1,543** (`5` configs) | Witness `hour` branching on `get_hour()`, `<onentry>` assigns, internal `startSimulation`/`stopSimulation` steps |
| `M6_Elevator` | 3 / 4 | **9 / 14** (`3` configs) | Full multi-floor `MovingUp` & `MovingDown` via `_event.data` branching |
| `M7_TrafficLightCtrl` | 37 / 197 | **73 / 233** (`21` configs) | Both deep histories (`main.trafficlight.entry_0`, `main.timer.entry_0`) preserved + shared-event broadcast + `<onentry>` |
| `M8_HarelWatch` | 23,552 / 238,336 (missing `lap`/`pause`) | **112,620 / 828,198** (**64/64** configs) | **All 16 `Operation` configs (`lap`/`pause`) reachable**, simultaneous `button.light`, all 3 histories, `<onentry><if>` updates, lossless reversal |

---

## 3. Flagship Case Study: Harel Citizen Quartz Multi-Alarm III Watch (`watch.scxml`)

### Structural & Semantic Verification
- **Control Configurations**: All **64** reachable (`16` modes × `2` chime × `2` light), including all **16** nested `<parallel id="Operation">` combinations (`{regular, lap} × {count, pause} × {quiet, beep} × {off, on}`).
- **Automatic Domain Inference**:
  - `alarm_1_enabled`, `alarm_2_enabled`, `chime_enabled`: `[false, true]`
  - `time`: `[0, 1, 10, 36000, 864000]` (`clock_advance_vars = ["time"]`)
  - `alarm_1_time`, `alarm_2_time`, `time_set`: `[0, 36000]`
- **Lossless Reversibility**: `benchmarks/outputs/watch_reversed.scxml` has `ast_isomorphic = true` against `watch.scxml` and `fsm_isomorphic = true` upon re-compilation, with zero raw XML inside the RCT-FSM.

### Translated Watch Use Cases (`benchmarks/outputs/watch_usecases.json`)
Generated purely on the Layer-1 flat Watch FSM using `RSC.Algorithms.bfs_waypoints/3`, translated via `RSC.UseCaseTranslator.translate_trace/3`, and replayed step-by-step on **both** `watch.scxml` and `watch_reversed.scxml` with 0 divergences:

1. **`watch_stopwatch_full_lifecycle`**:
   - Navigates `Clock.normal` → `Stop_Watch.Zero` → `button.light` (simultaneously starts `Operation(regular, count)` AND turns `light` `on`) → `button.onoff` → `Operation(lap, count)` → `button.light` → `Operation(lap, pause)` → `button.onoff` → `Operation(regular, pause)` → `_auto` (`In('pause') && In('regular')`) → resets to `Stop_Watch.Zero`.
2. **`watch_alarm1_and_deep_history_restore`**:
   - Navigates to `Alarm_1` → `button.set` → `SetTime/{hr,min,sec}` → `button.set [time_set=36000]` (triggers `Alarm_1.onentry`: `alarm_1_time = 36000`) → `button.onoff` (`alarm_1_enabled = true`) → cycles to `Stop_Watch` → enters `Operation(lap, pause)` → `button.mode` to `Clock.normal` (`time = 36000`) → `_auto` (`time == alarm_1_time && alarm_1_enabled`) fires `Alarm/alarm_1_beeps` → dismisses alarm via `deep_entry`.
3. **`watch_stopwatch_deep_history_cycle`**:
   - Starts Stopwatch into `Operation(lap, count)`, cycles 5 `button.mode` presses (`Clock` → `Alarm_1` → `Alarm_2` → `Set_Chime` → `Stop_Watch`), and verifies `Stop_Watch.entry_0` resumes `Operation(lap, count)` directly.
4. **`watch_hourly_chime`**:
   - Enables `chime_enabled = true` in `Set_Chime`, advances `time` to `36000`, fires `_auto` (`chime_enabled && time % 36000 == 0`) to `chime/beep`, and fires timer `beep_t_0_timeEvent_0` back to `chime/quiet`.
5. **`watch_timeouts`**:
   - Verifies `Clock/normal` → `Clock/wait_set` → `wait_set_t_0_timeEvent_0` (2s timer) → `Clock/normal` → `Date` → `Date_t_1_timeEvent_0` (120s timer) → `Clock/normal`.
