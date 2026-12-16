alias RSC.{Algorithms, Compiler, Parser, StatifierOracle, UseCaseTranslator, Verifier}
alias RSC.Compiler.Options

rsc_root = Path.expand("..", __DIR__)
repo_root = System.get_env("ARTIGO_WORKSPACE_ROOT") || Path.expand("..", rsc_root)
flattener_root = System.get_env("STATECHART_FLATTENER_ROOT") || Path.join(repo_root, "statechart_flattener")
repro_dir = System.get_env("REPRO_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro")
synth_dir = Path.join(rsc_root, "benchmarks/models/synth")
json_dir = Path.join(System.tmp_dir!(), "rsc_export_fsm_json")
scion_driver = Path.join(repro_dir, "diff/differential_rsc_scion.py")
scion_dir = System.get_env("SCION_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/ambiente_execucao/oracle")
node_bin =
  System.get_env("NODE_BIN") ||
    System.find_executable("node") ||
    List.first(Path.wildcard(Path.expand("~/.local/share/mise/installs/node/*/bin/node"))) ||
    "node"

File.mkdir_p!(json_dir)

seeds = [42, 101, 202, 303, 404]
seeds_csv = Enum.join(seeds, ",")

{git_hash_raw, 0} = System.cmd("git", ["-C", rsc_root, "rev-parse", "--short", "HEAD"])
{git_status_raw, 0} = System.cmd("git", ["-C", rsc_root, "status", "--porcelain"])
git_hash = String.trim(git_hash_raw)
git_dirty = if String.trim(git_status_raw) == "", do: "clean", else: "dirty"
if git_dirty != "clean" and System.get_env("ALLOW_DIRTY") != "1" do
  raise "Refusing to export paper metrics from a dirty git working tree (#{git_hash}). Commit changes first or set ALLOW_DIRTY=1."
end
statifier_vsn = Application.spec(:statifier, :vsn) |> to_string()

provenance_header = """
# rsc_commit: #{git_hash} (#{git_dirty})
# seeds: #{seeds_csv}
# runtime: Elixir #{System.version()} / OTP #{System.otp_release()}, Statifier #{statifier_vsn}, SCION 4.3.28
# provenance: regenerated (scripts/export_paper_metrics.exs)
"""

sha256_hex = fn bin -> :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower) end

run_scion_diff = fn short, fsm_path, scxml_path, extra_args ->
  {out, 0} =
    System.cmd(
      "python3",
      [
        "-I",
        "-B",
        scion_driver,
        "--fsm",
        fsm_path,
        "--scxml",
        scxml_path,
        "--model",
        short,
        "--node-bin",
        node_bin,
        "--bfs",
        "--walks",
        "60",
        "--len",
        "35",
        "--seeds",
        seeds_csv
      ] ++ extra_args,
      env: [{"SCION_DIR", scion_dir}]
    )

  summary_line =
    out
    |> String.split("\n")
    |> Enum.find(&String.starts_with?(&1, "JSON_SUMMARY:"))
    || raise("No JSON_SUMMARY from SCION driver for #{short}:\n#{out}")

  Jason.decode!(String.replace_prefix(summary_line, "JSON_SUMMARY:", ""))
end

models = [
  {"M1", "LightSwitch", Path.join(flattener_root, "lib/original_scxml/_01_LightSwitch.scxml"),
   %{st: 3, par: 0, hist: "0/0", tr: 3, var: 0, sh: 0}},
  {"M2", "DimmableLightSwitch", Path.join(flattener_root, "lib/original_scxml/_02_DimmableLightSwitch.scxml"),
   %{st: 3, par: 0, hist: "0/0", tr: 5, var: 1, sh: 0}},
  {"M3", "MotionLightSwitch", Path.join(flattener_root, "lib/original_scxml/_03_MotionLightSwitch.scxml"),
   %{st: 7, par: 0, hist: "0/0", tr: 12, var: 1, sh: 0}},
  {"M4", "LightAndMotionSensing", Path.join(flattener_root, "lib/original_scxml/_04_LightAndMotionSensingLightSwitch.scxml"),
   %{st: 13, par: 0, hist: "4/0", tr: 26, var: 3, sh: 0}},
  {"M5", "PresenceSimulation", Path.join(flattener_root, "lib/original_scxml/_05_PresenceSimulationLightSwitch.scxml"),
   %{st: 11, par: 1, hist: "1/0", tr: 21, var: 6, sh: 1}},
  {"M6", "Elevator", Path.join(flattener_root, "statechart_with_integrations/Elevator.scxml"),
   %{st: 5, par: 0, hist: "0/0", tr: 8, var: 2, sh: 0}},
  {"M7", "TrafficLightCtrl", Path.join(flattener_root, "statechart_with_integrations/TrafficLightCtrl.scxml"),
   %{st: 16, par: 1, hist: "1/2", tr: 25, var: 5, sh: 2}},
  {"M8", "HarelWatch", Path.join(flattener_root, "harel_watch/watch.scxml"),
   %{st: 30, par: 2, hist: "1/2", tr: 64, var: 14, sh: 1}}
]

IO.puts("=== Exporting Verified RSC Metrics (commit #{git_hash} #{git_dirty}) to #{repro_dir} ===")

compiled =
  Enum.map(models, fn {short, name, path, src_meta} ->
    IO.puts("Compiling & checking #{short} (#{name})...")
    t0 = System.monotonic_time(:millisecond)
    xml = File.read!(path)
    orig_doc = Parser.parse(xml)
    fsm = Compiler.compile(orig_doc, %Options{include_ir_schema: false})
    {dangling, nulls, nondet, unreachable, wf_errs} = Verifier.check_fsm_well_formed(fsm)
    if wf_errs != [], do: raise("#{short} well-formedness failed: #{inspect(wf_errs)}")

    fsm_json = Jason.encode!(fsm)
    fsm_sha = sha256_hex.(fsm_json)
    scxml_sha = sha256_hex.(xml)

    fsm_path = Path.join(json_dir, "#{short}.json")
    File.write!(fsm_path, fsm_json)

    dt = System.monotonic_time(:millisecond) - t0
    IO.puts("  #{short} OK in #{dt}ms: |Q|=#{length(fsm["states"])} configs=#{fsm["schema"]["reachability_stats"]["unique_configs"]} sha=#{String.slice(fsm_sha, 0, 12)}")

    %{
      short: short,
      name: name,
      path: path,
      xml: xml,
      src: src_meta,
      orig_doc: orig_doc,
      fsm: fsm,
      fsm_path: fsm_path,
      scxml_sha: scxml_sha,
      fsm_sha: fsm_sha,
      defects: "#{dangling}/#{nulls}/#{nondet}/#{unreachable}"
    }
  end)

by_short = Map.new(compiled, &{&1.short, &1})

# 1. metrics_rsc.tsv
metrics_header =
  [
    "short",
    "name",
    "src_state",
    "src_par",
    "src_hist",
    "src_trans",
    "src_data",
    "src_shared_ev",
    "flat_S",
    "flat_T",
    "flat_sigma",
    "flat_auto",
    "flat_data_adv",
    "flat_configs",
    "defects",
    "sha256_scxml",
    "sha256_fsm"
  ]
  |> Enum.join("\t")

metrics_rows =
  Enum.map(compiled, fn m ->
    fsm = m.fsm
    states = fsm["states"]
    all_trs = Enum.flat_map(states, & &1["transitions"])
    flat_s = length(states)
    flat_t = length(all_trs)
    flat_sigma = length(fsm["alphabet"])
    flat_auto = Enum.count(all_trs, &(&1["kind"] in ["eventless", "cycle_tick"]))
    flat_adv = Enum.count(all_trs, &(&1["kind"] == "data_advance"))
    configs = fsm["schema"]["reachability_stats"]["unique_configs"]

    [
      m.short,
      m.name,
      m.src.st,
      m.src.par,
      m.src.hist,
      m.src.tr,
      m.src.var,
      m.src.sh,
      flat_s,
      flat_t,
      flat_sigma,
      flat_auto,
      flat_adv,
      configs,
      m.defects,
      m.scxml_sha,
      m.fsm_sha
    ]
    |> Enum.join("\t")
  end)

File.write!(
  Path.join(repro_dir, "metrics_rsc.tsv"),
  provenance_header <> Enum.join([metrics_header | metrics_rows], "\n") <> "\n"
)

# 2. size_decomposition_rsc.tsv
decomp_header = "short\tflat_S\tskeletons\tdata_factor\tflat_T\tdata_adv_trs\tdata_adv_pct"

decomp_rows =
  Enum.map(compiled, fn m ->
    states = m.fsm["states"]
    all_trs = Enum.flat_map(states, & &1["transitions"])
    flat_s = length(states)
    flat_t = length(all_trs)

    skeletons =
      states
      |> Enum.uniq_by(&{&1["config"], &1["history"]})
      |> length()

    factor = if skeletons > 0, do: Float.round(flat_s / skeletons, 2), else: 1.0
    adv_trs = Enum.count(all_trs, &(&1["kind"] == "data_advance"))
    adv_pct = if flat_t > 0, do: round(100 * adv_trs / flat_t), else: 0

    [m.short, flat_s, skeletons, factor, flat_t, adv_trs, adv_pct] |> Enum.join("\t")
  end)

File.write!(
  Path.join(repro_dir, "size_decomposition_rsc.tsv"),
  provenance_header <> Enum.join([decomp_header | decomp_rows], "\n") <> "\n"
)

# 3. history_replays_rsc.tsv
IO.puts("Running history replay scenarios...")

step_by = fn smap, sid, ev ->
  Enum.find(Map.fetch!(smap, sid)["transitions"], &(&1["input"] == ev))
end

follow_seq = fn smap, start, events ->
  Enum.reduce(events, {start, []}, fn ev, {cur, acc} ->
    t = step_by.(smap, cur, ev) || raise "Event #{ev} not enabled in #{cur}"
    {t["target"], acc ++ [{cur, ev, t["target"]}]}
  end)
end

run_m4_replay = fn m4, short, desc, events, expected_leaf ->
  smap = Algorithms.index_fsm(m4.fsm)
  {final_s, steps} = follow_seq.(smap, m4.fsm["initial"], events)
  cfg = smap[final_s]["config"]
  if not Enum.member?(cfg, expected_leaf), do: raise("#{short} failed: got #{inspect(cfg)}")
  {short, desc, length(steps), "pass"}
end

m4 = by_short["M4"]
m5 = by_short["M5"]
m7 = by_short["M7"]
m8 = by_short["M8"]

s4a = run_m4_replay.(m4, "S4a", "M4 Manual/On -> Automatic -> Manual restores Manual/On", ["hmi.switch", "hmi.toggleMode", "hmi.switch"], "modes/Manual/On")
s4b = run_m4_replay.(m4, "S4b", "M4 Motion_Sensing(Motion) -> Light_Sensing -> Motion_Sensing restores Motion", ["hmi.toggleMode", "motion.detected", "hmi.toggleMode", "hmi.toggleMode"], "modes/Automatic/Motion_Sensing/Motion")
s4c = run_m4_replay.(m4, "S4c", "M4 Light_Sensing(Dark) -> Manual -> Automatic restores Light_Sensing(Dark)", ["hmi.toggleMode", "hmi.toggleMode", "luminosity.dark", "Dark_t_1_timeEvent_0", "hmi.switch", "hmi.toggleMode"], "modes/Automatic/Light_Sensing/Dark")

m5_smap = Algorithms.index_fsm(m5.fsm)
m5_active = Algorithms.bfs_shortest_path(m5.fsm, fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end, smap: m5_smap)
{m5_back, m5_tail} = follow_seq.(m5_smap, Algorithms.Trace.final_state(m5_active), ["stopSimulation", "startSimulation"])
if not ("main/Presence_Simulation/Active/presence/Present" in m5_smap[m5_back]["config"]), do: raise("S5 failed")
s5 = {"S5", "M5 Active(Present) -> Idle -> Active restores Present", length(m5_active.steps) + length(m5_tail), "pass"}

m7_smap = Algorithms.index_fsm(m7.fsm)

s7_checks =
  for norm_state <- m7.fsm["states"],
      leaf <- ["main/main/trafficlight/normal/Red", "main/main/trafficlight/normal/Green", "main/main/trafficlight/normal/Yellow"],
      leaf in norm_state["config"],
      t1 = step_by.(m7_smap, norm_state["state"], "police_interrupt"),
      t1 != nil do
    inter1 = t1["target"]
    r1 = step_by.(m7_smap, inter1, "police_interrupt")
    unless r1 && leaf in m7_smap[r1["target"]]["config"], do: raise("S7 direct return failed")
    1
  end

s7 = {"S7", "M7 direct police_interrupt returns from all normal states", length(s7_checks), "pass"}

m7_green = Algorithms.bfs_shortest_path(m7.fsm, fn s -> "main/main/trafficlight/normal/Green" in s["config"] end, smap: m7_smap)
{m7_restored, m7_tail} = follow_seq.(m7_smap, Algorithms.Trace.final_state(m7_green), ["toggle", "toggle"])
unless "main/main/trafficlight/normal/Green" in m7_smap[m7_restored]["config"], do: raise("S7e failed")
s7e = {"S7e", "M7 entry_0 deep history restores normal/Green across toggle off/on", length(m7_green.steps) + length(m7_tail), "pass"}

other_m7_events = ["Yellow_t_0_timeEvent_0", "Black_t_0_timeEvent_0", "enableTimer", "disableTimer", "resetTimer"]

h1_count =
  Enum.reduce(m7.fsm["states"], 0, fn s, acc ->
    norm_leaf = Enum.find(s["config"], &String.starts_with?(&1, "main/main/trafficlight/normal/"))

    if norm_leaf do
      case step_by.(m7_smap, s["state"], "police_interrupt") do
        nil ->
          acc

        t1 ->
          walk_layers = fn start_id ->
            Enum.reduce(1..3, {[start_id], [start_id]}, fn _d, {frontier, all} ->
              next_f =
                for fid <- frontier,
                    ev <- other_m7_events,
                    tr = step_by.(m7_smap, fid, ev),
                    tr != nil,
                    Enum.any?(m7_smap[tr["target"]]["config"], &String.starts_with?(&1, "main/main/trafficlight/interrupted/")) do
                  tr["target"]
                end

              {next_f, all ++ next_f}
            end)
            |> elem(1)
          end

          inter_states = walk_layers.(t1["target"])

          Enum.reduce(inter_states, acc, fn iid, a2 ->
            ret = step_by.(m7_smap, iid, "police_interrupt")
            unless ret && norm_leaf in m7_smap[ret["target"]]["config"] do
              raise "H1 failed from #{s["state"]} via #{iid} -> #{inspect(ret && ret["target"])}"
            end
            a2 + 1
          end)
      end
    else
      acc
    end
  end)

h1 = {"H1", "M7 exhaustive police_interrupt . w . police_interrupt (|w|<=3)", h1_count, "pass"}

m8_smap = Algorithms.index_fsm(m8.fsm)

w1_count =
  Enum.reduce(m8.fsm["states"], 0, fn s, acc ->
    reg_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/"))

    if reg_leaf do
      Enum.reduce(s["transitions"], acc, fn tr, a2 ->
        tgt_cfg = m8_smap[tr["target"]]["config"]

        if Enum.any?(tgt_cfg, &String.starts_with?(&1, "_root/modes/Alarm/")) do
          dismisses =
            Enum.filter(m8_smap[tr["target"]]["transitions"], fn dt ->
              Enum.any?(m8_smap[dt["target"]]["config"], &String.starts_with?(&1, "_root/modes/Regular/"))
            end)

          Enum.reduce(dismisses, a2, fn dismiss, a3 ->
            unless reg_leaf in m8_smap[dismiss["target"]]["config"] do
              raise "W1 deep_entry mismatch"
            end
            a3 + 1
          end)
        else
          a2
        end
      end)
    else
      acc
    end
  end)

w2_count =
  Enum.reduce(m8.fsm["states"], 0, fn s, acc ->
    reg_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/"))

    if reg_leaf do
      reg_child = reg_leaf |> String.split("/") |> Enum.take(4) |> Enum.join("/")
      Enum.reduce(s["transitions"], acc, fn tr, a2 ->
        if Enum.any?(m8_smap[tr["target"]]["config"], &String.starts_with?(&1, "_root/modes/SetTime/")) do
          ex_tr =
            m8_smap[tr["target"]]["transitions"]
            |> Enum.filter(fn dt ->
              Enum.any?(m8_smap[dt["target"]]["config"], &String.starts_with?(&1, "_root/modes/Regular/"))
            end)

          Enum.reduce(ex_tr, a2, fn dt, a3 ->
            unless Enum.any?(m8_smap[dt["target"]]["config"], &String.starts_with?(&1, reg_child)) do
              raise "W2 time_set mismatch"
            end
            a3 + 1
          end)
        else
          a2
        end
      end)
    else
      acc
    end
  end)

w3_count =
  Enum.reduce(m8.fsm["states"], 0, fn s, acc ->
    sw_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/Stop_Watch/"))

    if sw_leaf do
      {final_id, ok?} =
        Enum.reduce(1..5, {s["state"], true}, fn _step, {cur, ok_flag} ->
          if not ok_flag do
            {cur, false}
          else
            case step_by.(m8_smap, cur, "button.mode") do
              nil -> {cur, false}
              tr -> {tr["target"], true}
            end
          end
        end)

      if ok? do
        unless sw_leaf in m8_smap[final_id]["config"] do
          raise "W3 Stop_Watch.entry_0 mismatch"
        end
        acc + 1
      else
        acc
      end
    else
      acc
    end
  end)

w4_trace =
  Algorithms.bfs_waypoints(m8.fsm, "W4", [
    fn s -> "_root/modes/Regular/Alarm_1" in s["config"] end,
    fn s -> "_root/modes/SetTime/hr" in s["config"] end,
    fn s -> "_root/modes/Regular/Alarm_1" in s["config"] and s["data"]["alarm_1_time"] == 36000 end,
    fn s -> "_root/modes/Regular/Alarm_1" in s["config"] and s["data"]["alarm_1_enabled"] == true end,
    fn s ->
      "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
        "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
    end,
    fn s -> "_root/modes/Alarm/alarm_1_beeps" in s["config"] end,
    fn s ->
      "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
        "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
    end
  ], smap: m8_smap)

if is_nil(w4_trace), do: raise("W4 trace nil")
w4_uc = UseCaseTranslator.translate_trace(m8.fsm, w4_trace)
{:ok, _} = UseCaseTranslator.replay_on_scxml(w4_uc, m8.orig_doc, m8.fsm)
w4 = {"W4", "M8 Set Alarm 1 + Stopwatch(lap,pause) + Alarm + deep_entry restore", length(w4_trace.steps), "pass"}

w1 = {"W1", "M8 deep_entry across Alarm transitions (exhaustive)", w1_count, "pass"}
w2 = {"W2", "M8 time_set across SetTime transitions (exhaustive)", w2_count, "pass"}
w3 = {"W3", "M8 Stop_Watch.entry_0 across 5x button.mode cycle (exhaustive)", w3_count, "pass"}

hist_header = "short\tdescription\tsteps\tresult"

hist_rows =
  [s4a, s4b, s4c, s5, s7, s7e, h1, w1, w2, w3, w4]
  |> Enum.map(fn {sh, d, st, res} -> "#{sh}\t#{d}\t#{st}\t#{res}" end)

File.write!(
  Path.join(repro_dir, "history_replays_rsc.tsv"),
  provenance_header <> Enum.join([hist_header | hist_rows], "\n") <> "\n"
)

IO.puts("  W1=#{w1_count}, W2=#{w2_count}, W3=#{w3_count}, H1=#{h1_count}")

# 4. ablation_table_rsc.tsv (M4, M5, M7, M8)
IO.puts("Computing history & data liveness ablation table (Full Product -> HP- -> + History Live -> + Data Live)...")
abl_header = "short\treach_S\tours_S\tcoll\thist_factor\thist_only_S\thist_only_ratio\tf3p_S\tf3p_ratio\tf2\tf2_ratio"

abl_rows =
  for sh <- ["M4", "M5", "M7", "M8"] do
    m = by_short[sh]
    states = m.fsm["states"]
    ours_s = length(states)

    # Compute Bases (distinct unpruned (C, D)) and Full Product from + History Live (use_data_liveness: false)
    fsm_hist_only =
      Compiler.compile(m.orig_doc, %Options{
        use_liveness: true,
        use_data_liveness: false,
        include_ir_schema: false
      })

    hist_only_states = fsm_hist_only["states"]
    hist_only_s = length(hist_only_states)
    hist_only_ratio = Float.round(hist_only_s / ours_s, 2)

    reach_s = hist_only_states |> Enum.uniq_by(&{&1["config"], &1["data"]}) |> length()
    hf = Float.round(ours_s / reach_s, 2)

    histories = fsm_hist_only["schema"]["histories"]

    dom_prod =
      Enum.reduce(histories, 1, fn h, prod ->
        observed =
          hist_only_states
          |> Enum.map(&get_in(&1, ["history", h]))
          |> Enum.reject(&is_nil/1)
          |> Enum.uniq()
          |> length()

        prod * max(observed + 1, 2)
      end)

    fp = reach_s * dom_prod
    f2_ratio = Float.round(fp / ours_s, 2)

    max_cap = if sh == "M8", do: 2_000_000, else: 1_000_000

    {f3p_s_str, f3p_ratio_str} =
      case Compiler.count_states(m.orig_doc, %Options{use_liveness: false, include_ir_schema: false, max_states: max_cap}) do
        {:ok, cnt} ->
          {"#{cnt}", "#{Float.round(cnt / ours_s, 2)}"}

        {:limit_exceeded, cap} ->
          ratio_lb = Float.round(cap / ours_s, 2)
          {">#{cap}", ">#{ratio_lb}"}
      end

    IO.puts("  Ablation #{sh}: bases=#{reach_s} +DataLive=#{ours_s} +HistLive=#{hist_only_s} HP-=#{f3p_s_str} FP=#{fp}")
    [sh, reach_s, ours_s, 0, hf, hist_only_s, hist_only_ratio, f3p_s_str, f3p_ratio_str, fp, f2_ratio] |> Enum.join("\t")
  end

File.write!(
  Path.join(repro_dir, "ablation_table_rsc.tsv"),
  provenance_header <> Enum.join([abl_header | abl_rows], "\n") <> "\n"
)

# 5. differential_table_rsc.tsv (SCION 4.3.28 + Statifier 1.9 + internal RSC.Interpreter)
IO.puts("Running SCION 4.3.28, Statifier 1.9, and internal RSC.Interpreter verification on M1..M8...")

diff_header =
  "short\tflat_S\tflat_T\tsigma\tscion_cmp\tscion_div\tscion_snap\tscion_nonterm\tstat_steps\tstat_div\tint_steps\tint_div\tint_snap"

diff_rows =
  Enum.map(compiled, fn m ->
    fsm = m.fsm
    flat_s = length(fsm["states"])
    flat_t = Enum.reduce(fsm["states"], 0, &(&2 + length(&1["transitions"])))
    sigma = length(fsm["alphabet"])

    # A. Independent SCION 4.3.28 (M8 uses bounded BFS 2,500 + 5 seeds + temp cycle-tick adapter)
    extra_scion_args = if m.short == "M8", do: ["--max-bfs", "2500"], else: []
    sc = run_scion_diff.(m.short, m.fsm_path, m.path, extra_scion_args)
    if sc["div"] != 0 or sc["inconclusive"] != 0 do
      raise("SCION divergence/inconclusive on #{m.short}: div=#{inspect(sc["mismatches"])} inc=#{inspect(sc["inconclusives"])}")
    end
    {scion_cmp, scion_div, scion_snap, scion_nonterm} =
      {"#{sc["cmp"]}", "#{sc["div"]}", "#{sc["snap"]}", "#{sc["nonterm"]}"}

    # B. Internal RSC.Interpreter replay (no oracle overwrite, 5 seeds)
    cov_traces = if flat_s <= 1_000, do: Algorithms.generate_transition_coverage(fsm, 2_000), else: []
    walk_traces = Enum.flat_map(seeds, &Algorithms.generate_random_walks(fsm, 60, 35, &1))
    traces = cov_traces ++ walk_traces

    {int_steps, int_div, int_snap} =
      Enum.reduce(traces, {0, 0, 0}, fn tr, {st_cnt, d_cnt, sn_cnt} ->
        uc = UseCaseTranslator.translate_trace(fsm, tr)

        case UseCaseTranslator.replay_on_scxml(uc, m.orig_doc, fsm) do
          {:ok, rep} ->
            {st_cnt + rep.steps_executed, d_cnt, sn_cnt + rep.snapped_steps}

          {:error, msg} ->
            IO.puts("  [INT-DIV] #{m.short} (#{tr.name}): #{msg}")
            {st_cnt + length(tr.steps), d_cnt + 1, sn_cnt}
        end
      end)

    if int_div != 0, do: raise("Internal replay divergence on #{m.short}")

    # C. External Statifier 1.9 (only where supported by Statifier 1.9)
    {stat_steps_str, stat_div_str} =
      if m.short in ["M1", "M2"] do
        {:ok, srep} = StatifierOracle.verify_traces(m.xml, m.orig_doc, fsm, walk_traces)
        if srep.divergences != 0, do: raise("Statifier divergence on #{m.short}: #{inspect(srep.errors)}")
        {"#{srep.steps}", "#{srep.divergences}"}
      else
        {"--", "--"}
      end

    IO.puts("  Diff #{m.short}: scion=#{scion_cmp}(div=#{scion_div},nt=#{scion_nonterm}) stat=#{stat_steps_str}(div=#{stat_div_str}) int=#{int_steps}(div=#{int_div},snap=#{int_snap})")

    [
      m.short,
      flat_s,
      flat_t,
      sigma,
      scion_cmp,
      scion_div,
      scion_snap,
      scion_nonterm,
      stat_steps_str,
      stat_div_str,
      int_steps,
      int_div,
      int_snap
    ]
    |> Enum.join("\t")
  end)

File.write!(
  Path.join(repro_dir, "differential_table_rsc.tsv"),
  provenance_header <> Enum.join([diff_header | diff_rows], "\n") <> "\n"
)

# 6. synthetic_rsc.tsv (T01..T11)
IO.puts("Running T01..T11 synthetic corpus verification...")

syn_header =
  "short\tname\tflat_S\tflat_T\tconfigs\tscion_cmp\tscion_div\tstat_steps\tstat_div\tint_steps\tint_div\tdefects\tf3p_S\tsha256_scxml\tsha256_fsm"

syn_rows =
  synth_dir
  |> Path.join("T*.scxml")
  |> Path.wildcard()
  |> Enum.sort()
  |> Enum.map(fn path ->
    fname = Path.basename(path, ".scxml")
    short = fname |> String.split("_", parts: 2) |> hd()
    xml = File.read!(path)
    orig_doc = Parser.parse(xml)
    fsm = Compiler.compile(orig_doc, %Options{include_ir_schema: false})
    {dangling, nulls, nondet, unreachable, wf_errs} = Verifier.check_fsm_well_formed(fsm)
    if wf_errs != [], do: raise("Synth #{fname} well-formedness failed: #{inspect(wf_errs)}")

    fsm_json = Jason.encode!(fsm)
    fsm_sha = sha256_hex.(fsm_json)
    scxml_sha = sha256_hex.(xml)
    fsm_path = Path.join(json_dir, "#{short}.json")
    File.write!(fsm_path, fsm_json)

    # SCION 4.3.28 (BFS + 5 seeds)
    sc = run_scion_diff.(short, fsm_path, path, [])
    if sc["div"] != 0 or sc["inconclusive"] != 0 do
      raise("SCION divergence/inconclusive on #{short}: #{inspect(sc["mismatches"])}")
    end

    # Internal RSC.Interpreter (40 walks x 5 seeds + transition coverage)
    walks = Enum.flat_map(seeds, &Algorithms.generate_random_walks(fsm, 40, 25, &1))
    cov = Algorithms.generate_transition_coverage(fsm, 200)

    int_steps =
      Enum.reduce(walks ++ cov, 0, fn tr, acc ->
        uc = UseCaseTranslator.translate_trace(fsm, tr)
        {:ok, rep} = UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm)
        if rep.snapped_steps != 0, do: raise("Unexpected snap on #{short}")
        acc + rep.steps_executed
      end)

    # Statifier 1.9 (T05 and T07 diverge in Statifier 1.9 itself due to Statifier's parallel re-entry / internal history bugs)
    {stat_steps_str, stat_div_str} =
      if short in ["T05", "T07"] do
        {"--", "--"}
      else
        {:ok, srep} = StatifierOracle.verify_traces(xml, orig_doc, fsm, walks)
        if srep.divergences != 0, do: raise("Statifier divergence on #{short}: #{inspect(srep.errors)}")
        {"#{srep.steps}", "#{srep.divergences}"}
      end

    fsm_off = Compiler.compile(orig_doc, %Options{use_liveness: false, include_ir_schema: false})
    f3p_s = length(fsm_off["states"])
    defects = "#{dangling}/#{nulls}/#{nondet}/#{unreachable}"
    stats = fsm["schema"]["reachability_stats"]

    IO.puts("  #{short}: |Q|=#{stats["reachable_states"]}, HP-=#{f3p_s}, scion=#{sc["cmp"]}(div=0), stat=#{stat_steps_str}, int=#{int_steps}(div=0)")

    [
      short,
      fname,
      stats["reachable_states"],
      stats["total_transitions"],
      stats["unique_configs"],
      sc["cmp"],
      sc["div"],
      stat_steps_str,
      stat_div_str,
      int_steps,
      0,
      defects,
      f3p_s,
      scxml_sha,
      fsm_sha
    ]
    |> Enum.join("\t")
  end)

File.write!(
  Path.join(repro_dir, "synthetic_rsc.tsv"),
  provenance_header <> Enum.join([syn_header | syn_rows], "\n") <> "\n"
)

File.rm_rf!(json_dir)
IO.puts("=== All 6 RSC TSV files written successfully! ===")
