defmodule RSC.HistoryAmnesiaTest do
  use ExUnit.Case

  alias RSC.{Algorithms, Compiler, HistoryAmnesia, Parser, UseCaseTranslator}
  alias RSC.Algorithms.{Step, Trace}
  alias RSC.Compiler.Options

  @repo_root Path.expand("../..", __DIR__)
  @flattener_root Path.join(@repo_root, "statechart_flattener")
  @m4_path Path.join(@flattener_root, "lib/original_scxml/_04_LightAndMotionSensingLightSwitch.scxml")
  @m5_path Path.join(@flattener_root, "lib/original_scxml/_05_PresenceSimulationLightSwitch.scxml")
  @m7_path Path.join(@flattener_root, "statechart_with_integrations/TrafficLightCtrl.scxml")
  @m8_path Path.join(@flattener_root, "harel_watch/watch.scxml")

  @scion_replay Path.join(
                  @repo_root,
                  "Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro/diff/replay_usecases_scion.py"
                )
  @scion_dir Path.join(@repo_root, "Joao_Nasa/continuacao/ambiente_execucao/oracle")
  @node_bin System.get_env("NODE_BIN") ||
              System.find_executable("node") ||
              List.first(Path.wildcard(Path.expand("~/.local/share/mise/installs/node/*/bin/node"))) ||
              "node"

  defp step_by(smap, sid, ev) do
    Enum.find(Map.fetch!(smap, sid)["transitions"], &(&1["input"] == ev))
  end

  defp follow_seq(smap, start, events) do
    Enum.reduce_while(events, start, fn ev, cur ->
      case step_by(smap, cur, ev) do
        nil -> {:halt, nil}
        tr -> {:cont, tr["target"]}
      end
    end)
  end

  defp close_macro(smap, start_sid, initial_raised) do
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

          true ->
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
        end
      end
    end)
  end

  defp to_macro_fsm(fsm) do
    smap = Algorithms.index_fsm(fsm)
    {:ok, init_q, init_steps} = close_macro(smap, fsm["initial"], fsm["schema"]["initial_raised"])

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

                {:ok, tgt_q, tail_steps} = close_macro(smap, t["target"], t["raised"])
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

  defp expand_macro_trace(fsm, mfsm, tr) do
    expanded_steps = Enum.flat_map(tr.steps, fn st -> st.meta["macro_steps"] || [st] end)
    %Trace{name: tr.name, initial: fsm["initial"], steps: mfsm["init_closure_steps"] ++ expanded_steps}
  end

  defp run_scion_replay(short, scxml_path, fsm, ucs) do
    tmp = Path.join(System.tmp_dir!(), "rsc_ha_test_#{short}_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp)

    try do
      fsm_path = Path.join(tmp, "fsm.json")
      uc_path = Path.join(tmp, "uc.json")
      File.write!(fsm_path, Jason.encode!(fsm))
      File.write!(uc_path, Jason.encode!(Enum.map(ucs, &UseCaseTranslator.UseCase.to_map/1)))

      {out, 0} =
        System.cmd(
          "python3",
          [
            "-I",
            "-B",
            @scion_replay,
            "--fsm",
            fsm_path,
            "--scxml",
            scxml_path,
            "--usecases",
            uc_path,
            "--model",
            short,
            "--node-bin",
            @node_bin
          ],
          env: [{"SCION_DIR", @scion_dir}]
        )

      sum_line =
        out
        |> String.split("\n")
        |> Enum.find(&String.starts_with?(&1, "JSON_SUMMARY:"))

      Jason.decode!(String.replace_prefix(sum_line, "JSON_SUMMARY:", ""))
    after
      File.rm_rf!(tmp)
    end
  end

  test "HistoryAmnesia.apply/1 replaces all history targets with default targets and handles transitionless history" do
    for path <- [@m4_path, @m5_path, @m7_path] do
      orig = Parser.parse_file(path)
      amn = HistoryAmnesia.apply(orig)

      assert map_size(amn.nodes) == map_size(orig.nodes)
      assert map_size(amn.transitions) == map_size(orig.transitions)

      # No initial_resolved, initial_decl, or non-history transition may target a :history node
      Enum.each(amn.initial_resolved, fn qp ->
        refute Map.fetch!(amn.nodes, qp).kind == :history
      end)

      Enum.each(amn.nodes, fn {_qp, node} ->
        if node.initial_decl do
          Enum.each(node.initial_decl.resolved_targets, fn tgt ->
            refute Map.fetch!(amn.nodes, tgt).kind == :history
          end)
        end

        Enum.each(node.transitions, fn t ->
          assert Map.fetch!(amn.transitions, t.trans_id) == t

          Enum.each(t.resolved_targets, fn tgt ->
            refute Map.fetch!(amn.nodes, tgt).kind == :history
          end)
        end)
      end)

      # Compiled amnesia FSM must have zero active history registers in any state
      fsm_amn = Compiler.compile(amn, %Options{include_ir_schema: false})
      assert Enum.all?(fsm_amn["states"], &(&1["history"] == %{}))
    end

    # Transitionless <history> falls back to first non-history child
    xml_no_def = """
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" initial="p">
      <state id="p" initial="a">
        <history id="h"/>
        <state id="a"><transition event="go" target="b"/></state>
        <state id="b"><transition event="out" target="q"/></state>
      </state>
      <state id="q"><transition event="back" target="h"/></state>
    </scxml>
    """

    amn_no_def = xml_no_def |> Parser.parse() |> HistoryAmnesia.apply()
    back_tr = Enum.find(Map.values(amn_no_def.transitions), &(&1.event == "back"))
    assert back_tr.resolved_targets == ["p/a"]
  end

  test "M4, M5, M7: RSC has 0 spurious failures and preserves all scenarios; history amnesia produces spurious failures and misses scenarios" do
    # M4 (SCION 4.3.28 + Interpreter)
    m4_orig = Parser.parse_file(@m4_path)
    m4_amn = HistoryAmnesia.apply(m4_orig)
    m4_fsm_rsc = Compiler.compile(m4_orig, %Options{include_ir_schema: false})
    m4_fsm_amn = Compiler.compile(m4_amn, %Options{include_ir_schema: false})

    for {label, fsm} <- [{"RSC", m4_fsm_rsc}, {"Amnesia", m4_fsm_amn}] do
      cov = Algorithms.generate_transition_coverage(fsm, 500)
      walks = Algorithms.generate_random_walks(fsm, 60, 35, 42)
      ucs = Enum.map(cov ++ walks, &UseCaseTranslator.translate_trace(fsm, &1))

      int_fails =
        Enum.count(ucs, &match?({:error, _}, UseCaseTranslator.replay_on_scxml(&1, m4_orig, fsm)))

      scion_sum = run_scion_replay("M4", @m4_path, fsm, ucs)

      if label == "RSC" do
        assert int_fails == 0
        assert scion_sum["failed"] == 0
      else
        assert int_fails > 0
        assert scion_sum["failed"] > 0
      end
    end

    # M4 scenarios S4a, S4b, S4c
    m4_smap_r = Algorithms.index_fsm(m4_fsm_rsc)
    m4_smap_a = Algorithms.index_fsm(m4_fsm_amn)

    for {events, leaf} <- [
          {["hmi.switch", "hmi.toggleMode", "hmi.switch"], "modes/Manual/On"},
          {["hmi.toggleMode", "motion.detected", "hmi.toggleMode", "hmi.toggleMode"],
           "modes/Automatic/Motion_Sensing/Motion"},
          {["hmi.toggleMode", "hmi.toggleMode", "luminosity.dark", "Dark_t_1_timeEvent_0", "hmi.switch", "hmi.toggleMode"],
           "modes/Automatic/Light_Sensing/Dark"}
        ] do
      r_fin = follow_seq(m4_smap_r, m4_fsm_rsc["initial"], events)
      a_fin = follow_seq(m4_smap_a, m4_fsm_amn["initial"], events)
      assert leaf in m4_smap_r[r_fin]["config"]
      refute leaf in m4_smap_a[a_fin]["config"]
    end

    # M5 (Interpreter + S5)
    m5_orig = Parser.parse_file(@m5_path)
    m5_amn = HistoryAmnesia.apply(m5_orig)
    m5_fsm_rsc = Compiler.compile(m5_orig, %Options{include_ir_schema: false})
    m5_fsm_amn = Compiler.compile(m5_amn, %Options{include_ir_schema: false})

    for {label, fsm} <- [{"RSC", m5_fsm_rsc}, {"Amnesia", m5_fsm_amn}] do
      mfsm = to_macro_fsm(fsm)
      cov = Algorithms.generate_transition_coverage(mfsm, 500) |> Enum.map(&expand_macro_trace(fsm, mfsm, &1))
      walks = Algorithms.generate_random_walks(mfsm, 60, 35, 42) |> Enum.map(&expand_macro_trace(fsm, mfsm, &1))
      ucs = Enum.map(cov ++ walks, &UseCaseTranslator.translate_trace(fsm, &1))

      int_fails =
        Enum.count(ucs, &match?({:error, _}, UseCaseTranslator.replay_on_scxml(&1, m5_orig, fsm)))

      if label == "RSC", do: assert(int_fails == 0), else: assert(int_fails > 0)
    end

    m5_smap_r = Algorithms.index_fsm(m5_fsm_rsc)
    m5_smap_a = Algorithms.index_fsm(m5_fsm_amn)
    m5_r_pre = Algorithms.bfs_shortest_path(m5_fsm_rsc, fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end, smap: m5_smap_r)
    m5_a_pre = Algorithms.bfs_shortest_path(m5_fsm_amn, fn s -> "main/Presence_Simulation/Active/presence/Present" in s["config"] end, smap: m5_smap_a)
    m5_r_fin = follow_seq(m5_smap_r, Trace.final_state(m5_r_pre), ["stopSimulation", "startSimulation"])
    m5_a_fin = follow_seq(m5_smap_a, Trace.final_state(m5_a_pre), ["stopSimulation", "startSimulation"])
    assert "main/Presence_Simulation/Active/presence/Present" in m5_smap_r[m5_r_fin]["config"]
    refute "main/Presence_Simulation/Active/presence/Present" in m5_smap_a[m5_a_fin]["config"]

    # M7 (SCION 4.3.28 + Interpreter + S7, S7e, H1)
    m7_orig = Parser.parse_file(@m7_path)
    m7_amn = HistoryAmnesia.apply(m7_orig)
    m7_fsm_rsc = Compiler.compile(m7_orig, %Options{include_ir_schema: false})
    m7_fsm_amn = Compiler.compile(m7_amn, %Options{include_ir_schema: false})

    for {label, fsm} <- [{"RSC", m7_fsm_rsc}, {"Amnesia", m7_fsm_amn}] do
      mfsm = to_macro_fsm(fsm)
      cov = Algorithms.generate_transition_coverage(mfsm, 500) |> Enum.map(&expand_macro_trace(fsm, mfsm, &1))
      walks = Algorithms.generate_random_walks(mfsm, 60, 35, 42) |> Enum.map(&expand_macro_trace(fsm, mfsm, &1))
      ucs = Enum.map(cov ++ walks, &UseCaseTranslator.translate_trace(fsm, &1))

      int_fails =
        Enum.count(ucs, &match?({:error, _}, UseCaseTranslator.replay_on_scxml(&1, m7_orig, fsm)))

      scion_sum = run_scion_replay("M7", @m7_path, fsm, ucs)

      if label == "RSC" do
        assert int_fails == 0
        assert scion_sum["failed"] == 0
      else
        assert int_fails > 0
        assert scion_sum["failed"] > 0
      end
    end

    # M7 H1 fails under history amnesia (Green/Yellow cannot restore via police_interrupt)
    m7_smap_a = Algorithms.index_fsm(m7_fsm_amn)

    h1_amn_ok =
      Enum.any?(m7_fsm_amn["states"], fn s ->
        if "main/main/trafficlight/normal/Green" in s["config"] do
          t1 = step_by(m7_smap_a, s["state"], "police_interrupt")
          r1 = t1 && step_by(m7_smap_a, t1["target"], "police_interrupt")
          r1 != nil and "main/main/trafficlight/normal/Green" in m7_smap_a[r1["target"]]["config"]
        else
          false
        end
      end)

    refute h1_amn_ok
  end

  @tag timeout: 600_000
  test "M8 (Harel Watch): RSC has 0 spurious failures and completes W4; history amnesia misses W1..W4 and fails replay" do
    m8_orig = Parser.parse_file(@m8_path)
    m8_amn = HistoryAmnesia.apply(m8_orig)
    m8_fsm_rsc = Compiler.compile(m8_orig, %Options{include_ir_schema: false})
    m8_fsm_amn = Compiler.compile(m8_amn, %Options{include_ir_schema: false})

    for {label, fsm} <- [{"RSC", m8_fsm_rsc}, {"Amnesia", m8_fsm_amn}] do
      cov = Algorithms.generate_transition_coverage(fsm, 200)
      walks = Algorithms.generate_random_walks(fsm, 60, 35, 42)
      ucs = Enum.map(cov ++ walks, &UseCaseTranslator.translate_trace(fsm, &1))

      int_fails =
        Enum.count(ucs, &match?({:error, _}, UseCaseTranslator.replay_on_scxml(&1, m8_orig, fsm)))

      if label == "RSC", do: assert(int_fails == 0), else: assert(int_fails > 0)
    end

    # Watch W4 under RSC succeeds and replays cleanly
    w4_wps = [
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
    ]

    w4_rsc = Algorithms.bfs_waypoints(m8_fsm_rsc, "W4", w4_wps)
    assert w4_rsc != nil
    assert {:ok, _} = UseCaseTranslator.replay_on_scxml(UseCaseTranslator.translate_trace(m8_fsm_rsc, w4_rsc), m8_orig, m8_fsm_rsc)

    # Under history amnesia, direct SetTime->Alarm_1 and Alarm->Stop_Watch(lap,pause) returns are absent,
    # and even an unconstrained bfs_waypoints detour produces a spurious failure on true SCXML!
    smap_a = Algorithms.index_fsm(m8_fsm_amn)

    refute Enum.any?(m8_fsm_amn["states"], fn s ->
             Enum.any?(s["config"], &String.starts_with?(&1, "_root/modes/SetTime/")) and
               Enum.any?(s["transitions"], fn tr ->
                 "_root/modes/Regular/Alarm_1" in smap_a[tr["target"]]["config"]
               end)
           end)

    refute Enum.any?(m8_fsm_amn["states"], fn s ->
             Enum.any?(s["config"], &String.starts_with?(&1, "_root/modes/Alarm/")) and
               Enum.any?(s["transitions"], fn tr ->
                 cfg = smap_a[tr["target"]]["config"]

                 "_root/modes/Regular/Stop_Watch/Operation/display/lap" in cfg and
                   "_root/modes/Regular/Stop_Watch/Operation/run/pause" in cfg
               end)
           end)

    w4_amn_detour = Algorithms.bfs_waypoints(m8_fsm_amn, "W4_detour", w4_wps, smap: smap_a)
    assert w4_amn_detour != nil
    assert {:error, _} = UseCaseTranslator.replay_on_scxml(UseCaseTranslator.translate_trace(m8_fsm_amn, w4_amn_detour), m8_orig, m8_fsm_amn)
  end
end
