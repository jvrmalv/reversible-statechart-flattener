alias RSC.{Algorithms, Compiler, HistoryAmnesia, Parser, UseCaseTranslator}
alias RSC.Algorithms.{Step, Trace}
alias RSC.Compiler.Options

rsc_root = Path.expand("..", __DIR__)
repo_root = System.get_env("ARTIGO_WORKSPACE_ROOT") || Path.expand("..", rsc_root)
flattener_root = System.get_env("STATECHART_FLATTENER_ROOT") || Path.join(repo_root, "statechart_flattener")
repro_dir = System.get_env("REPRO_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro")
scion_replay = Path.join(repro_dir, "diff/replay_usecases_scion.py")
scion_dir = System.get_env("SCION_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/ambiente_execucao/oracle")
node_bin =
  System.get_env("NODE_BIN") ||
    System.find_executable("node") ||
    List.first(Path.wildcard(Path.expand("~/.local/share/mise/installs/node/*/bin/node"))) ||
    "node"
tsv_out = Path.join(repro_dir, "history_amnesia_rsc.tsv")

seeds = [42, 101, 202, 303, 404]
seeds_csv = Enum.join(seeds, ",")

{git_hash_raw, 0} = System.cmd("git", ["-C", rsc_root, "rev-parse", "--short", "HEAD"])
{git_status_raw, 0} = System.cmd("git", ["-C", rsc_root, "status", "--porcelain"])
git_hash = String.trim(git_hash_raw)
git_dirty = if String.trim(git_status_raw) == "", do: "clean", else: "dirty"
if git_dirty != "clean" and System.get_env("ALLOW_DIRTY") != "1" do
  raise "Refusing to export history-amnesia metrics from a dirty git working tree (#{git_hash}). Commit changes first or set ALLOW_DIRTY=1."
end
statifier_vsn = Application.spec(:statifier, :vsn) |> to_string()

provenance_header = """
# rsc_commit: #{git_hash} (#{git_dirty})
# seeds: #{seeds_csv}
# runtime: Elixir #{System.version()} / OTP #{System.otp_release()}, Statifier #{statifier_vsn}, SCION 4.3.28
# provenance: regenerated (scripts/run_history_amnesia_experiment.exs)
"""

# Deterministic macrostep closure matching SCION 4.3.28 macrostep boundaries
close_macro_fn = fn smap, start_sid, initial_raised, allow_cycle_tick ->
  Stream.iterate(0, &(&1 + 1))
  |> Enum.reduce_while({start_sid, initial_raised || [], [], 0}, fn _, {sid, q, steps, cnt} ->
    if cnt >= 60 do
      {:halt, {:loop, sid, steps}}
    else
      trs = smap[sid]["transitions"]
      t_auto = Enum.find(trs, &(&1["kind"] == "eventless"))

      cond do
        t_auto != nil ->
          st = %Step{
            source: sid,
            input: t_auto["input"],
            target: t_auto["target"],
            kind: t_auto["kind"],
            output: t_auto["output"] || [],
            meta: Map.drop(t_auto, ["input", "target", "kind", "output"])
          }

          {:cont, {t_auto["target"], q ++ (t_auto["raised"] || []), steps ++ [st], cnt + 1}}

        q != [] ->
          [rev | rest] = q

          case Enum.find(trs, &(&1["kind"] == "internal" and &1["input"] == rev)) do
            nil ->
              {:cont, {sid, rest, steps, cnt + 1}}

            t_int ->
              st = %Step{
                source: sid,
                input: t_int["input"],
                target: t_int["target"],
                kind: t_int["kind"],
                output: t_int["output"] || [],
                meta: Map.drop(t_int, ["input", "target", "kind", "output"])
              }

              {:cont, {t_int["target"], rest ++ (t_int["raised"] || []), steps ++ [st], cnt + 1}}
          end

        allow_cycle_tick ->
          t_tick = Enum.find(trs, &(&1["kind"] == "cycle_tick"))

          if t_tick != nil and ((t_tick["raised"] || []) != [] or t_tick["target"] != sid) do
            st = %Step{
              source: sid,
              input: t_tick["input"],
              target: t_tick["target"],
              kind: t_tick["kind"],
              output: t_tick["output"] || [],
              meta: Map.drop(t_tick, ["input", "target", "kind", "output"])
            }

            {:cont, {t_tick["target"], q ++ (t_tick["raised"] || []), steps ++ [st], cnt + 1}}
          else
            {:halt, {:ok, sid, steps}}
          end

        true ->
          {:halt, {:ok, sid, steps}}
      end
    end
  end)
end

close_macro = fn smap, start_sid, initial_raised ->
  close_macro_fn.(smap, start_sid, initial_raised, true)
end

close_macro_gated = fn smap, start_sid, initial_raised ->
  close_macro_fn.(smap, start_sid, initial_raised, false)
end

defmodule M8Macro do
  alias RSC.Algorithms.{Step, Trace}

  def cands(smap, sid) do
    Enum.filter(
      Map.fetch!(smap, sid)["transitions"],
      &(&1["kind"] in ["external", "timer", "data_advance"])
    )
  end

  def step_macro(smap, sid, t, close_fn) do
    first_st = %Step{
      source: sid,
      input: t["input"],
      target: t["target"],
      kind: t["kind"],
      output: t["output"] || [],
      meta: Map.drop(t, ["input", "target", "kind", "output"])
    }

    {:ok, tgt_q, tail_steps} = close_fn.(smap, t["target"], t["raised"])
    {tgt_q, [first_st | tail_steps]}
  end

  def generate_cov(smap, fsm_init, init_q, init_steps, max_traces, close_fn) do
    cov_loop(:queue.from_list([{init_q, []}]), MapSet.new([init_q]), MapSet.new(), [], 0, smap, fsm_init, init_steps, max_traces, close_fn)
  end

  defp cov_loop(_q, _vis, _cov_edges, traces, _idx, _smap, _fsm_init, _init_steps, max_traces, _close_fn)
       when length(traces) >= max_traces do
    Enum.reverse(traces)
  end

  defp cov_loop(q, vis, cov_edges, traces, idx, smap, fsm_init, init_steps, max_traces, close_fn) do
    case :queue.out(q) do
      {:empty, _} ->
        Enum.reverse(traces)

      {{:value, {sid, rev_chunks}}, rq} ->
        {nq, nvis, ncov, ntr, nidx} =
          Enum.reduce_while(cands(smap, sid), {rq, vis, cov_edges, traces, idx}, fn t, {qa, va, ca, ta, ia} ->
            if length(ta) >= max_traces do
              {:halt, {qa, va, ca, ta, ia}}
            else
              {tgt_q, msteps} = step_macro(smap, sid, t, close_fn)
              edge = {sid, t["input"]}

              {qa2, va2} =
                if MapSet.member?(va, tgt_q),
                  do: {qa, va},
                  else: {:queue.in({tgt_q, [msteps | rev_chunks]}, qa), MapSet.put(va, tgt_q)}

              if MapSet.member?(ca, edge) do
                {:cont, {qa2, va2, ca, ta, ia}}
              else
                full_steps = init_steps ++ Enum.concat(Enum.reverse([msteps | rev_chunks]))
                tr = %Trace{name: "cov_#{ia}", initial: fsm_init, steps: full_steps}
                {:cont, {qa2, va2, MapSet.put(ca, edge), [tr | ta], ia + 1}}
              end
            end
          end)

        cov_loop(nq, nvis, ncov, ntr, nidx, smap, fsm_init, init_steps, max_traces, close_fn)
    end
  end

  def generate_walks(smap, fsm_init, init_q, init_steps, n_walks, walk_len, seed, close_fn) do
    :rand.seed(:exsss, {seed, seed * 31 + 7, seed * 97 + 13})

    for w <- 0..(n_walks - 1) do
      steps = do_walk(walk_len, init_q, [], smap, close_fn)
      %Trace{name: "walk_s#{seed}_#{w}", initial: fsm_init, steps: init_steps ++ steps}
    end
  end

  defp do_walk(0, _sid, rev_chunks, _smap, _close_fn),
    do: rev_chunks |> Enum.reverse() |> Enum.concat()

  defp do_walk(left, sid, rev_chunks, smap, close_fn) do
    case cands(smap, sid) do
      [] ->
        rev_chunks |> Enum.reverse() |> Enum.concat()

      list ->
        t = Enum.at(list, :rand.uniform(length(list)) - 1)
        {tgt_q, msteps} = step_macro(smap, sid, t, close_fn)
        do_walk(left - 1, tgt_q, [msteps | rev_chunks], smap, close_fn)
    end
  end

  def bfs_waypoints(smap, fsm_init, init_q, init_steps, name, waypoints, close_fn) do
    res =
      Enum.reduce_while(waypoints, {init_q, init_steps}, fn pred, {cur_sid, acc_steps} ->
        if pred.(Map.fetch!(smap, cur_sid)) do
          {:cont, {cur_sid, acc_steps}}
        else
          case bfs_pred(:queue.from_list([{cur_sid, []}]), MapSet.new([cur_sid]), pred, smap, close_fn) do
            {:ok, next_sid, seg_steps} -> {:cont, {next_sid, acc_steps ++ seg_steps}}
            :not_found -> {:halt, nil}
          end
        end
      end)

    case res do
      nil -> nil
      {_final_q, all_steps} -> %Trace{name: name, initial: fsm_init, steps: all_steps}
    end
  end

  defp bfs_pred(q, vis, pred, smap, close_fn) do
    case :queue.out(q) do
      {:empty, _} ->
        :not_found

      {{:value, {sid, rev_chunks}}, rq} ->
        if pred.(Map.fetch!(smap, sid)) do
          {:ok, sid, rev_chunks |> Enum.reverse() |> Enum.concat()}
        else
          {nq, nvis} =
            Enum.reduce(cands(smap, sid), {rq, vis}, fn t, {qa, va} ->
              {tgt_q, msteps} = step_macro(smap, sid, t, close_fn)

              if MapSet.member?(va, tgt_q),
                do: {qa, va},
                else: {:queue.in({tgt_q, [msteps | rev_chunks]}, qa), MapSet.put(va, tgt_q)}
            end)

          bfs_pred(nq, nvis, pred, smap, close_fn)
        end
    end
  end
end

to_macro_fsm = fn fsm ->
  smap = Algorithms.index_fsm(fsm)
  {:ok, init_q, init_steps} = close_macro.(smap, fsm["initial"], fsm["schema"]["initial_raised"])

  q_states =
    Stream.unfold({:queue.from_list([init_q]), MapSet.new([init_q])}, fn {q, vis} ->
      case :queue.out(q) do
        {:empty, _} ->
          nil

        {{:value, sid}, rq} ->
          cands =
            Enum.filter(
              smap[sid]["transitions"],
              &(&1["kind"] in ["external", "timer", "data_advance"])
            )

          {m_trs, q2, v2} =
            Enum.reduce(cands, {[], rq, vis}, fn t, {ta, qa, va} ->
              first_st = %Step{
                source: sid,
                input: t["input"],
                target: t["target"],
                kind: t["kind"],
                output: t["output"] || [],
                meta: Map.drop(t, ["input", "target", "kind", "output"])
              }

              {:ok, tgt_q, tail_steps} = close_macro.(smap, t["target"], t["raised"])
              macro_steps = [first_st | tail_steps]
              fired_union = macro_steps |> Enum.flat_map(&(&1.meta["fired"] || [])) |> Enum.uniq()

              mtr =
                t
                |> Map.put("target", tgt_q)
                |> Map.put("fired", fired_union)
                |> Map.put("macro_steps", macro_steps)

              {qa2, va2} =
                if MapSet.member?(va, tgt_q),
                  do: {qa, va},
                  else: {:queue.in(tgt_q, qa), MapSet.put(va, tgt_q)}

              {ta ++ [mtr], qa2, va2}
            end)

          node = %{smap[sid] | "transitions" => m_trs}
          {node, {q2, v2}}
      end
    end)
    |> Enum.to_list()

  fsm
  |> Map.put("initial", init_q)
  |> Map.put("states", Enum.sort_by(q_states, & &1["state"]))
  |> Map.put("init_closure_steps", init_steps)
end

expand_macro_trace = fn fsm, mfsm, tr ->
  expanded_steps = Enum.flat_map(tr.steps, fn st -> st.meta["macro_steps"] || [st] end)
  %Trace{name: tr.name, initial: fsm["initial"], steps: mfsm["init_closure_steps"] ++ expanded_steps}
end

# Direct/single-step history-return scenario checks
step_by = fn smap, sid, ev ->
  Enum.find(Map.fetch!(smap, sid)["transitions"], &(&1["input"] == ev))
end

follow_seq_ok? = fn smap, start, events, expected_leaf ->
  res =
    Enum.reduce_while(events, start, fn ev, cur ->
      case step_by.(smap, cur, ev) do
        nil -> {:halt, nil}
        t -> {:cont, t["target"]}
      end
    end)

  res != nil and expected_leaf in smap[res]["config"]
end

check_history_scenarios = fn short, fsm ->
  smap = Algorithms.index_fsm(fsm)

  case short do
    "M4" ->
      [
        {"S4a", follow_seq_ok?.(smap, fsm["initial"], ["hmi.switch", "hmi.toggleMode", "hmi.switch"], "modes/Manual/On")},
        {"S4b", follow_seq_ok?.(smap, fsm["initial"], ["hmi.toggleMode", "motion.detected", "hmi.toggleMode", "hmi.toggleMode"], "modes/Automatic/Motion_Sensing/Motion")},
        {"S4c", follow_seq_ok?.(smap, fsm["initial"], ["hmi.toggleMode", "hmi.toggleMode", "luminosity.dark", "Dark_t_1_timeEvent_0", "hmi.switch", "hmi.toggleMode"], "modes/Automatic/Light_Sensing/Dark")}
      ]

    "M5" ->
      s5_ok =
        case Algorithms.bfs_shortest_path(fsm, fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end, smap: smap) do
          nil -> false
          tr -> follow_seq_ok?.(smap, Trace.final_state(tr), ["stopSimulation", "startSimulation"], "main/Presence_Simulation/Active/presence/Present")
        end

      [{"S5", s5_ok}]

    "M7" ->
      s7_pairs =
        for norm_state <- fsm["states"],
            leaf <- ["main/main/trafficlight/normal/Red", "main/main/trafficlight/normal/Green", "main/main/trafficlight/normal/Yellow"],
            leaf in norm_state["config"],
            t1 = step_by.(smap, norm_state["state"], "police_interrupt"),
            t1 != nil do
          r1 = step_by.(smap, t1["target"], "police_interrupt")
          r1 != nil and leaf in smap[r1["target"]]["config"]
        end

      s7_ok = s7_pairs != [] and Enum.all?(s7_pairs)

      s7e_ok =
        case Algorithms.bfs_shortest_path(fsm, fn s -> "main/main/trafficlight/normal/Green" in s["config"] end, smap: smap) do
          nil -> false
          tr -> follow_seq_ok?.(smap, Trace.final_state(tr), ["toggle", "toggle"], "main/main/trafficlight/normal/Green")
        end

      other_m7_events = ["Yellow_t_0_timeEvent_0", "Black_t_0_timeEvent_0", "enableTimer", "disableTimer", "resetTimer"]

      h1_results =
        Enum.flat_map(fsm["states"], fn s ->
          norm_leaf = Enum.find(s["config"], &String.starts_with?(&1, "main/main/trafficlight/normal/"))

          if norm_leaf do
            case step_by.(smap, s["state"], "police_interrupt") do
              nil ->
                []

              t1 ->
                inter_states =
                  Enum.reduce(1..3, {[t1["target"]], [t1["target"]]}, fn _d, {frontier, all} ->
                    next_f =
                      for fid <- frontier,
                          ev <- other_m7_events,
                          tr = step_by.(smap, fid, ev),
                          tr != nil,
                          Enum.any?(smap[tr["target"]]["config"], &String.starts_with?(&1, "main/main/trafficlight/interrupted/")) do
                        tr["target"]
                      end

                    {next_f, all ++ next_f}
                  end)
                  |> elem(1)

                Enum.map(inter_states, fn iid ->
                  ret = step_by.(smap, iid, "police_interrupt")
                  ret != nil and norm_leaf in smap[ret["target"]]["config"]
                end)
            end
          else
            []
          end
        end)

      h1_ok = h1_results != [] and Enum.all?(h1_results)
      [{"S7", s7_ok}, {"S7e", s7e_ok}, {"H1", h1_ok}]

    "M8" ->
      w1_results =
        for s <- fsm["states"],
            reg_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/")),
            reg_leaf != nil,
            tr <- s["transitions"],
            Enum.any?(smap[tr["target"]]["config"], &String.starts_with?(&1, "_root/modes/Alarm/")),
            dt <- smap[tr["target"]]["transitions"],
            Enum.any?(smap[dt["target"]]["config"], &String.starts_with?(&1, "_root/modes/Regular/")) do
          reg_leaf in smap[dt["target"]]["config"]
        end

      w2_results =
        for s <- fsm["states"],
            reg_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/")),
            reg_leaf != nil,
            reg_child = reg_leaf |> String.split("/") |> Enum.take(4) |> Enum.join("/"),
            tr <- s["transitions"],
            Enum.any?(smap[tr["target"]]["config"], &String.starts_with?(&1, "_root/modes/SetTime/")),
            dt <- smap[tr["target"]]["transitions"],
            Enum.any?(smap[dt["target"]]["config"], &String.starts_with?(&1, "_root/modes/Regular/")) do
          Enum.any?(smap[dt["target"]]["config"], &String.starts_with?(&1, reg_child))
        end

      w3_results =
        for s <- fsm["states"],
            sw_leaf = Enum.find(s["config"], &String.starts_with?(&1, "_root/modes/Regular/Stop_Watch/")),
            sw_leaf != nil do
          {final_id, ok?} =
            Enum.reduce(1..5, {s["state"], true}, fn _step, {cur, flag} ->
              if not flag do
                {cur, false}
              else
                case step_by.(smap, cur, "button.mode") do
                  nil -> {cur, false}
                  tr -> {tr["target"], true}
                end
              end
            end)

          if ok?, do: sw_leaf in smap[final_id]["config"], else: false
        end

      # W4 requires direct 1-step SetTime->Alarm_1 return AND direct 1-step Alarm->SW(lap,pause) return
      has_direct_settime_alarm1 =
        Enum.any?(fsm["states"], fn s ->
          Enum.any?(s["config"], &String.starts_with?(&1, "_root/modes/SetTime/")) and
            Enum.any?(s["transitions"], fn tr ->
              "_root/modes/Regular/Alarm_1" in smap[tr["target"]]["config"] and
                smap[tr["target"]]["data"]["alarm_1_time"] == 36000
            end)
        end)

      has_direct_alarm_sw =
        Enum.any?(fsm["states"], fn s ->
          Enum.any?(s["config"], &String.starts_with?(&1, "_root/modes/Alarm/")) and
            Enum.any?(s["transitions"], fn tr ->
              cfg = smap[tr["target"]]["config"]

              "_root/modes/Regular/Stop_Watch/Operation/display/lap" in cfg and
                "_root/modes/Regular/Stop_Watch/Operation/run/pause" in cfg
            end)
        end)

      w4_trace =
        if has_direct_settime_alarm1 and has_direct_alarm_sw do
          Algorithms.bfs_waypoints(
            fsm,
            "W4",
            [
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
            ],
            smap: smap
          )
        else
          nil
        end

      [
        {"W1", w1_results != [] and Enum.all?(w1_results)},
        {"W2", w2_results != [] and Enum.all?(w2_results)},
        {"W3", w3_results != [] and Enum.all?(w3_results)},
        {"W4", w4_trace != nil}
      ]
  end
end

scenario_waypoints = %{
  "M4" => [
    {"S4a",
     [
       fn s -> "modes/Manual/On" in s["config"] end,
       fn s -> Enum.any?(s["config"], &String.starts_with?(&1, "modes/Automatic/")) end,
       fn s -> "modes/Manual/On" in s["config"] end
     ]},
    {"S4b",
     [
       fn s -> "modes/Automatic/Motion_Sensing/Motion" in s["config"] end,
       fn s -> Enum.any?(s["config"], &String.starts_with?(&1, "modes/Automatic/Light_Sensing/")) end,
       fn s -> "modes/Automatic/Motion_Sensing/Motion" in s["config"] end
     ]},
    {"S4c",
     [
       fn s -> "modes/Automatic/Light_Sensing/Dark" in s["config"] end,
       fn s -> Enum.any?(s["config"], &String.starts_with?(&1, "modes/Manual/")) end,
       fn s -> "modes/Automatic/Light_Sensing/Dark" in s["config"] end
     ]}
  ],
  "M5" => [
    {"S5",
     [
       fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end,
       fn s -> "main/Presence_Simulation/Idle" in s["config"] end,
       fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end
     ]}
  ],
  "M7" => [
    {"S7_Green",
     [
       fn s -> "main/main/trafficlight/normal/Green" in s["config"] end,
       fn s -> Enum.any?(s["config"], &String.starts_with?(&1, "main/main/trafficlight/interrupted/")) end,
       fn s -> "main/main/trafficlight/normal/Green" in s["config"] end
     ]},
    {"S7e",
     [
       fn s -> "main/main/trafficlight/normal/Green" in s["config"] end,
       fn s -> "main/off" in s["config"] end,
       fn s -> "main/main/trafficlight/normal/Green" in s["config"] end
     ]}
  ],
  "M8" => [
    {"W4",
     [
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
     ]}
  ]
}

models = [
  {"M4", Path.join(flattener_root, "lib/original_scxml/_04_LightAndMotionSensingLightSwitch.scxml"), 500, true},
  {"M5", Path.join(flattener_root, "lib/original_scxml/_05_PresenceSimulationLightSwitch.scxml"), 500, true},
  {"M7", Path.join(flattener_root, "statechart_with_integrations/TrafficLightCtrl.scxml"), 500, true},
  {"M8", Path.join(flattener_root, "harel_watch/watch.scxml"), 200, true}
]

tmp_dir = Path.join(System.tmp_dir!(), "rsc_history_amnesia_exp")
File.mkdir_p!(tmp_dir)

IO.puts("=== Running History-Amnesia Downstream Testing Experiment ===")

rows =
  Enum.map(models, fn {short, scxml_path, max_cov, use_scion} ->
    IO.puts("\n--- #{short} ---")
    orig_doc = Parser.parse_file(scxml_path)
    amnesia_doc = HistoryAmnesia.apply(orig_doc)

    src_trs =
      orig_doc.transitions
      |> Map.values()
      |> Enum.reject(fn t -> Map.fetch!(orig_doc.nodes, t.source_qpath).kind == :history end)
      |> length()

    eval_variant = fn var_label, doc_variant ->
      fsm = Compiler.compile(doc_variant, %Options{include_ir_schema: false})
      flat_s = length(fsm["states"])

      {cov_traces, walk_traces, scen_traces} =
        if short != "M8" do
          mfsm = to_macro_fsm.(fsm)
          cov = Algorithms.generate_transition_coverage(mfsm, max_cov) |> Enum.map(&expand_macro_trace.(fsm, mfsm, &1))

          walks =
            Enum.flat_map(seeds, fn sd ->
              Algorithms.generate_random_walks(mfsm, 60, 35, sd)
              |> Enum.map(&expand_macro_trace.(fsm, mfsm, &1))
            end)

          mfsm_safe =
            if short == "M5" do
              %{
                mfsm
                | "states" =>
                    Enum.map(mfsm["states"], fn s ->
                      %{
                        s
                        | "transitions" =>
                            Enum.reject(s["transitions"], fn t ->
                              String.starts_with?(t["input"], "Presence ") or
                                String.starts_with?(t["input"], "Simulation_timeEvent_0")
                            end)
                      }
                    end)
              }
            else
              mfsm
            end

          scens =
            for {sname, wps} <- scenario_waypoints[short],
                tr = Algorithms.bfs_waypoints(mfsm_safe, sname, wps),
                tr != nil do
              expand_macro_trace.(fsm, mfsm, tr)
            end

          {cov, walks, scens}
        else
          smap = Algorithms.index_fsm(fsm)
          {:ok, init_q, init_steps} = close_macro_gated.(smap, fsm["initial"], fsm["schema"]["initial_raised"])
          cov = M8Macro.generate_cov(smap, fsm["initial"], init_q, init_steps, max_cov, close_macro_gated)

          walks =
            Enum.flat_map(seeds, fn sd ->
              M8Macro.generate_walks(smap, fsm["initial"], init_q, init_steps, 60, 35, sd, close_macro_gated)
            end)

          scens =
            for {sname, wps} <- scenario_waypoints[short],
                tr = M8Macro.bfs_waypoints(smap, fsm["initial"], init_q, init_steps, sname, wps, close_macro_gated),
                tr != nil do
              tr
            end

          {cov, walks, scens}
        end

      cov_fired =
        cov_traces
        |> Enum.flat_map(& &1.steps)
        |> Enum.flat_map(&(&1.meta["fired"] || []))
        |> MapSet.new()
        |> MapSet.size()

      suite = cov_traces ++ walk_traces ++ scen_traces
      ucs = Enum.map(suite, &UseCaseTranslator.translate_trace(fsm, &1))

      int_fail =
        Enum.count(ucs, fn uc ->
          match?({:error, _}, UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm))
        end)

      {scion_fail, scion_nonterm} =
        if use_scion do
          fsm_path = Path.join(tmp_dir, "#{short}_#{var_label}_fsm.json")
          uc_path = Path.join(tmp_dir, "#{short}_#{var_label}_uc.json")
          # replay_usecases_scion.py only reads fsm["schema"]["domains"]
          File.write!(fsm_path, Jason.encode!(%{"schema" => fsm["schema"]}))
          File.write!(uc_path, Jason.encode!(Enum.map(ucs, &UseCaseTranslator.UseCase.to_map/1)))

          {out, 0} =
            System.cmd(
              "python3",
              [
                "-I",
                "-B",
                scion_replay,
                "--fsm",
                fsm_path,
                "--scxml",
                scxml_path,
                "--usecases",
                uc_path,
                "--model",
                short,
                "--node-bin",
                node_bin
              ],
              env: [{"SCION_DIR", scion_dir}]
            )

          sum_line =
            out
            |> String.split("\n")
            |> Enum.find(&String.starts_with?(&1, "JSON_SUMMARY:"))
            || raise("No JSON_SUMMARY from replay_usecases_scion.py for #{short}/#{var_label}")

          summary = Jason.decode!(String.replace_prefix(sum_line, "JSON_SUMMARY:", ""))

          if var_label == "RSC" and summary["var_snap"] != 0 do
            raise("#{short} RSC SCION replay expected var_snap == 0, got #{summary["var_snap"]}")
          end

          {summary["failed"], summary["nonterm"]}
        else
          {nil, nil}
        end

      scen_checks = check_history_scenarios.(short, fsm)
      scen_miss = Enum.count(scen_checks, fn {_name, ok} -> not ok end)
      missed_names = scen_checks |> Enum.reject(&elem(&1, 1)) |> Enum.map(&elem(&1, 0))

      IO.puts(
        "  [#{var_label}] S=#{flat_s} cov_fired=#{cov_fired}/#{src_trs} traces=#{length(suite)} " <>
          "scion_fail=#{inspect(scion_fail)} scion_nt=#{inspect(scion_nonterm)} int_fail=#{int_fail} " <>
          "scen_miss=#{scen_miss}/#{length(scen_checks)} (#{inspect(missed_names)})"
      )

      %{
        flat_s: flat_s,
        cov_fired: cov_fired,
        traces: length(suite),
        scion_fail: scion_fail,
        scion_nonterm: scion_nonterm,
        int_fail: int_fail,
        scen_tot: length(scen_checks),
        scen_miss: scen_miss
      }
    end

    r_rsc = eval_variant.("RSC", orig_doc)
    r_amn = eval_variant.("Amnesia", amnesia_doc)

    if r_rsc.int_fail != 0, do: raise("#{short} RSC had #{r_rsc.int_fail} interpreter failures!")
    if r_rsc.scion_fail not in [0, nil], do: raise("#{short} RSC had #{r_rsc.scion_fail} SCION failures!")
    if r_rsc.scen_miss != 0, do: raise("#{short} RSC missed #{r_rsc.scen_miss} history scenarios!")
    if r_amn.int_fail == 0, do: raise("#{short} Amnesia expected >0 interpreter failures!")
    if short != "M5" and (r_amn.scion_fail || 0) == 0, do: raise("#{short} Amnesia expected >0 SCION failures!")
    if r_amn.scen_miss == 0, do: raise("#{short} Amnesia expected >0 missed scenarios!")

    %{
      short: short,
      rsc_s: r_rsc.flat_s,
      amn_s: r_amn.flat_s,
      src_trs: src_trs,
      rsc_cov_trs: r_rsc.cov_fired,
      amn_cov_trs: r_amn.cov_fired,
      rsc_traces: r_rsc.traces,
      amn_traces: r_amn.traces,
      rsc_scion_fail: r_rsc.scion_fail,
      amn_scion_fail: r_amn.scion_fail,
      scion_nonterm: (r_rsc.scion_nonterm || 0) + (r_amn.scion_nonterm || 0),
      rsc_int_fail: r_rsc.int_fail,
      amn_int_fail: r_amn.int_fail,
      hist_scen_tot: r_rsc.scen_tot,
      rsc_scen_miss: r_rsc.scen_miss,
      amn_scen_miss: r_amn.scen_miss,
      use_scion: use_scion
    }
  end)

File.rm_rf!(tmp_dir)

tot_row = %{
  short: "Total",
  rsc_s: Enum.sum(Enum.map(rows, & &1.rsc_s)),
  amn_s: Enum.sum(Enum.map(rows, & &1.amn_s)),
  src_trs: Enum.sum(Enum.map(rows, & &1.src_trs)),
  rsc_cov_trs: Enum.sum(Enum.map(rows, & &1.rsc_cov_trs)),
  amn_cov_trs: Enum.sum(Enum.map(rows, & &1.amn_cov_trs)),
  rsc_traces: Enum.sum(Enum.map(rows, & &1.rsc_traces)),
  amn_traces: Enum.sum(Enum.map(rows, & &1.amn_traces)),
  rsc_scion_fail: rows |> Enum.filter(& &1.use_scion) |> Enum.map(& &1.rsc_scion_fail) |> Enum.sum(),
  amn_scion_fail: rows |> Enum.filter(& &1.use_scion) |> Enum.map(& &1.amn_scion_fail) |> Enum.sum(),
  scion_nonterm: rows |> Enum.filter(& &1.use_scion) |> Enum.map(& &1.scion_nonterm) |> Enum.sum(),
  rsc_int_fail: Enum.sum(Enum.map(rows, & &1.rsc_int_fail)),
  amn_int_fail: Enum.sum(Enum.map(rows, & &1.amn_int_fail)),
  hist_scen_tot: Enum.sum(Enum.map(rows, & &1.hist_scen_tot)),
  rsc_scen_miss: Enum.sum(Enum.map(rows, & &1.rsc_scen_miss)),
  amn_scen_miss: Enum.sum(Enum.map(rows, & &1.amn_scen_miss)),
  use_scion: true
}

header =
  [
    "short",
    "rsc_S",
    "amn_S",
    "src_trs",
    "rsc_cov_trs",
    "amn_cov_trs",
    "rsc_traces",
    "amn_traces",
    "rsc_scion_fail",
    "amn_scion_fail",
    "scion_nonterm",
    "rsc_int_fail",
    "amn_int_fail",
    "hist_scen_tot",
    "rsc_scen_miss",
    "amn_scen_miss"
  ]
  |> Enum.join("\t")

format_row = fn r ->
  [
    r.short,
    r.rsc_s,
    r.amn_s,
    r.src_trs,
    r.rsc_cov_trs,
    r.amn_cov_trs,
    r.rsc_traces,
    r.amn_traces,
    if(r.use_scion, do: r.rsc_scion_fail, else: "--"),
    if(r.use_scion, do: r.amn_scion_fail, else: "--"),
    if(r.use_scion, do: r.scion_nonterm, else: "--"),
    r.rsc_int_fail,
    r.amn_int_fail,
    r.hist_scen_tot,
    r.rsc_scen_miss,
    r.amn_scen_miss
  ]
  |> Enum.join("\t")
end

tsv_lines = [header | Enum.map(rows ++ [tot_row], format_row)]
File.write!(tsv_out, provenance_header <> Enum.join(tsv_lines, "\n") <> "\n")
IO.puts("\n=== Wrote #{tsv_out} ===")
