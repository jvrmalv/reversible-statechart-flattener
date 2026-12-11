alias RSC.{Algorithms, Parser, UseCaseTranslator, Verifier}

repo_root = Path.expand("../..", __DIR__)
out_dir = Path.expand("../benchmarks/outputs", __DIR__)
ex_out_dir = Path.join(out_dir, "examples")
File.mkdir_p!(ex_out_dir)

examples_dir = Path.expand("../examples", __DIR__)
orig_dir = Path.join(repo_root, "statechart_flattener/lib/original_scxml")
int_dir = Path.join(repo_root, "statechart_flattener/statechart_with_integrations")
watch_dir = Path.join(repo_root, "statechart_flattener/harel_watch")

example_entries =
  examples_dir
  |> Path.join("*.scxml")
  |> Path.wildcard()
  |> Enum.sort()
  |> Enum.map(fn p -> {Path.basename(p, ".scxml"), p, true} end)

repo_entries = [
  {"M1_LightSwitch", Path.join(orig_dir, "_01_LightSwitch.scxml"), false},
  {"M2_DimmableLightSwitch", Path.join(orig_dir, "_02_DimmableLightSwitch.scxml"), false},
  {"M3_MotionLightSwitch", Path.join(orig_dir, "_03_MotionLightSwitch.scxml"), false},
  {"M4_LightAndMotionSensing", Path.join(orig_dir, "_04_LightAndMotionSensingLightSwitch.scxml"), false},
  {"M5_PresenceSimulation", Path.join(orig_dir, "_05_PresenceSimulationLightSwitch.scxml"), false},
  {"M6_Elevator", Path.join(int_dir, "Elevator.scxml"), false},
  {"M7_TrafficLightCtrl", Path.join(int_dir, "TrafficLightCtrl.scxml"), false},
  {"M8_HarelWatch", Path.join(watch_dir, "watch.scxml"), false},
  {"M8b_HarelWatchSubdiagrams", Path.join(watch_dir, "watch_subdiagrams.scxml"), false}
]

all_entries = example_entries ++ repo_entries

IO.puts("=== Reversible Statechart Compiler Benchmark Runner ===")

rows =
  Enum.map(all_entries, fn {name, path, save_ex} ->
    t0 = System.monotonic_time(:millisecond)
    xml = File.read!(path)
    {res, fsm, rev_xml} = Verifier.verify_model(name, xml)
    elapsed_ms = System.monotonic_time(:millisecond) - t0

    if not Verifier.Result.ok?(res) do
      raise "Verification failed for #{name}: #{inspect(res.errors)}"
    end

    if save_ex do
      File.write!(Path.join(ex_out_dir, "#{name}_rct.json"), Jason.encode!(fsm, pretty: true))
      File.write!(Path.join(ex_out_dir, "#{name}_reversed.scxml"), rev_xml)
    end

    if name == "M8_HarelWatch" do
      File.write!(Path.join(out_dir, "watch_reversed.scxml"), rev_xml)

      # Generate and verify flagship Watch use cases from the flat FSM
      orig_doc = Parser.parse(xml)
      rev_doc = Parser.parse(rev_xml)

      specs = [
        {"watch_stopwatch_full_lifecycle",
         "Traverse all 4 Operation configurations (regular/lap x count/pause) + light and reset to Zero",
         [
           fn s -> "_root/modes/Regular/Stop_Watch/Zero" in s["config"] and "_root/light/off" in s["config"] end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/regular" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"] and
               "_root/light/on" in s["config"]
           end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
           end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
           end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/regular" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
           end,
           fn s -> "_root/modes/Regular/Stop_Watch/Zero" in s["config"] end
         ]},
        {"watch_alarm1_and_deep_history_restore",
         "Set Alarm 1 to 01:00:00 via SetTime, enter Stopwatch (lap, pause), trigger Alarm 1, dismiss via deep_entry restoring (lap, pause)",
         [
           fn s -> "_root/modes/Regular/Alarm_1" in s["config"] end,
           fn s -> "_root/modes/SetTime/hr" in s["config"] end,
           fn s -> "_root/modes/Regular/Alarm_1" in s["config"] and s["data"]["alarm_1_time"] == 36000 end,
           fn s ->
             "_root/modes/Regular/Alarm_1" in s["config"] and s["data"]["alarm_1_enabled"] == true and
               s["data"]["alarm_1_time"] == 36000
           end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
           end,
           fn s -> "_root/modes/Alarm/alarm_1_beeps" in s["config"] end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
           end
         ]},
        {"watch_stopwatch_deep_history_cycle",
         "Start stopwatch into (lap, count), cycle all modes back to Stop_Watch, verify Stop_Watch.entry_0 resumes (lap, count)",
         [
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
           end,
           fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end,
           fn s ->
             "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
               "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
           end
         ]},
        {"watch_hourly_chime",
         "Enable hourly chime in Set_Chime, advance clock to 36000, trigger chime beep, return on 2s timer",
         [
           fn s -> "_root/modes/Regular/Set_Chime" in s["config"] and s["data"]["chime_enabled"] == true end,
           fn s -> "_root/chime/beep" in s["config"] end,
           fn s -> "_root/chime/quiet" in s["config"] end
         ]},
        {"watch_timeouts",
         "Exercise wait_set 2s timeout and Date 120s timeout returning to Clock.normal",
         [
           fn s -> "_root/modes/Regular/Clock/wait_set" in s["config"] end,
           fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end,
           fn s -> "_root/modes/Regular/Date" in s["config"] end,
           fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end
         ]}
      ]

      ucs =
        Enum.map(specs, fn {uname, desc, wps} ->
          tr = Algorithms.bfs_waypoints(fsm, uname, wps) || raise "Path not found for #{uname}"
          uc = UseCaseTranslator.translate_trace(fsm, tr, desc)
          {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm)
          {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, rev_doc, fsm)
          UseCaseTranslator.UseCase.to_map(uc)
        end)

      File.write!(Path.join(out_dir, "watch_usecases.json"), Jason.encode!(ucs, pretty: true))
    end

    IO.puts(
      "  OK #{name}: states=#{res.states_count}, trans=#{res.transitions_count}, configs=#{res.unique_configs}, " <>
        "defects=#{res.dangling_targets}/#{res.null_inputs}/#{res.nondeterministic_pairs}/#{res.unreachable_states}, " <>
        "ast_iso=#{res.ast_isomorphic}, fsm_iso=#{res.fsm_isomorphic}, diff_divs=#{res.differential_divergences} (#{elapsed_ms} ms)"
    )

    {name, res, elapsed_ms}
  end)

report_lines =
  [
    "# Benchmark & Reversibility Verification Report",
    "",
    "| Model | States | Transitions | Unique Configs | Defects (D/N/ND/U) | AST Iso | FSM Iso | Diff Divs | Time (ms) |",
    "| :--- | ---: | ---: | ---: | :---: | :---: | :---: | ---: | ---: |"
  ] ++
    Enum.map(rows, fn {name, res, ms} ->
      defects =
        "#{res.dangling_targets}/#{res.null_inputs}/#{res.nondeterministic_pairs}/#{res.unreachable_states}"

      "| `#{name}` | #{res.states_count} | #{res.transitions_count} | #{res.unique_configs} | `#{defects}` | #{res.ast_isomorphic} | #{res.fsm_isomorphic} | #{res.differential_divergences} | #{ms} |"
    end) ++
    [
      "",
      "Generated artifacts:",
      "- `benchmarks/outputs/watch_reversed.scxml`",
      "- `benchmarks/outputs/watch_usecases.json`",
      "- `benchmarks/outputs/examples/*_rct.json` and `*_reversed.scxml`"
    ]

File.write!(Path.join(out_dir, "benchmark_report.md"), Enum.join(report_lines, "\n") <> "\n")
IO.puts("\nSaved report to #{Path.join(out_dir, "benchmark_report.md")}")
