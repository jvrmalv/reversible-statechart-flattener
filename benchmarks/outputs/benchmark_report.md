# Benchmark & Reversibility Verification Report

| Model | States | Transitions | Unique Configs | Defects (D/N/ND/U) | AST Iso | FSM Iso | Diff Divs | Time (ms) |
| :--- | ---: | ---: | ---: | :---: | :---: | :---: | ---: | ---: |
| `01_hierarchy_oven` | 4 | 8 | 4 | `0/0/0/0` | true | true | 0 | 44 |
| `02_guarded_dimmer` | 4 | 7 | 2 | `0/0/0/0` | true | true | 0 | 10 |
| `03_shallow_deep_history` | 6 | 12 | 4 | `0/0/0/0` | true | true | 0 | 9 |
| `04_parallel_broadcast` | 12 | 22 | 4 | `0/0/0/0` | true | true | 0 | 21 |
| `05_nested_parallel_history` | 22 | 43 | 7 | `0/0/0/0` | true | true | 0 | 19 |
| `06_entry_exit_if_timers` | 7 | 10 | 3 | `0/0/0/0` | true | true | 0 | 12 |
| `07_payload_elevator` | 16 | 24 | 3 | `0/0/0/0` | true | true | 0 | 11 |
| `08_history_edge_cases` | 18 | 48 | 5 | `0/0/0/0` | true | true | 0 | 13 |
| `09_final_and_raise` | 4 | 6 | 4 | `0/0/0/0` | true | true | 0 | 8 |
| `M1_LightSwitch` | 2 | 2 | 2 | `0/0/0/0` | true | true | 0 | 6 |
| `M2_DimmableLightSwitch` | 11 | 21 | 2 | `0/0/0/0` | true | true | 0 | 9 |
| `M3_MotionLightSwitch` | 13 | 37 | 4 | `0/0/0/0` | true | true | 0 | 15 |
| `M4_LightAndMotionSensing` | 297 | 982 | 8 | `0/0/0/0` | true | true | 0 | 189 |
| `M5_PresenceSimulation` | 266 | 1543 | 5 | `0/0/0/0` | true | true | 0 | 74 |
| `M6_Elevator` | 9 | 14 | 3 | `0/0/0/0` | true | true | 0 | 11 |
| `M7_TrafficLightCtrl` | 73 | 233 | 21 | `0/0/0/0` | true | true | 0 | 112 |
| `M8_HarelWatch` | 112620 | 828198 | 64 | `0/0/0/0` | true | true | 0 | 225302 |
| `M8b_HarelWatchSubdiagrams` | 112620 | 828198 | 64 | `0/0/0/0` | true | true | 0 | 386804 |

Generated artifacts:
- `benchmarks/outputs/watch_reversed.scxml`
- `benchmarks/outputs/watch_usecases.json`
- `benchmarks/outputs/examples/*_rct.json` and `*_reversed.scxml`
