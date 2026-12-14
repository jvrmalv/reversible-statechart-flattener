defmodule RSC.LivenessSoundnessTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, Compiler, Domains, Liveness, Parser, UseCaseTranslator, Verifier}
  alias RSC.Compiler.Options

  @repo_root Path.expand("../..", __DIR__)
  @orig_dir Path.join(@repo_root, "statechart_flattener/lib/original_scxml")
  @int_dir Path.join(@repo_root, "statechart_flattener/statechart_with_integrations")
  @synth_dir Path.join(
               @repo_root,
               "Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro/ablation/synth/models"
             )

  test "multi-target initial inside compound state preserves history and control-graph reachability" do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <state id="S0" initial="S0a">
        <history id="H" type="shallow"><transition target="S0a"/></history>
        <state id="S0a"><transition event="step" target="S0b"/></state>
        <state id="S0b"/>
        <transition event="go" target="P_wrap"/>
      </state>
      <state id="P_wrap">
        <initial><transition target="A2 B2"/></initial>
        <parallel id="P">
          <state id="R1" initial="A1">
            <state id="A1"/><state id="A2"/>
          </state>
          <state id="R2" initial="B1">
            <state id="B1"/><state id="B2"/>
          </state>
        </parallel>
        <transition event="back" target="H"/>
      </state>
    </scxml>
    """

    doc = Parser.parse(xml)
    {_init, visited_cfgs, _edges, live_map, _all_h} = Liveness.control_graph(doc)
    joint_cfg = ["P_wrap/P/R1/A2", "P_wrap/P/R2/B2"]

    assert joint_cfg in visited_cfgs
    assert MapSet.member?(Map.fetch!(live_map, joint_cfg), "S0/H")

    fsm = Compiler.compile(doc)
    smap = Algorithms.index_fsm(fsm)
    step = fn sid, ev -> Enum.find(smap[sid]["transitions"], &(&1["input"] == ev))["target"] end

    s_ret =
      fsm["initial"]
      |> step.("step")
      |> step.("go")
      |> step.("back")

    assert smap[s_ret]["config"] == ["S0/S0b"]
  end

  test "joint orthogonal transitions with distinct matching event descriptors and guard-blocked siblings are captured" do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="P">
      <datamodel><data id="flag" expr="false"/></datamodel>
      <parallel id="P">
        <state id="R1" initial="X">
          <state id="X" initial="X1">
            <history id="HX" type="shallow"><transition target="X1"/></history>
            <state id="X1"><transition event="x" target="X2"/></state>
            <state id="X2"/>
            <transition event="go" target="Y"/>
          </state>
          <state id="Y">
            <transition event="ret" cond="In('B2')" target="HX"/>
          </state>
        </state>
        <state id="R2" initial="B1">
          <state id="B1">
            <transition event="go alt" target="B2"/>
          </state>
          <state id="B2"/>
        </state>
        <state id="R3" initial="C1">
          <state id="C1">
            <transition event="go" cond="flag" target="C2"/>
          </state>
          <state id="C2"/>
        </state>
      </parallel>
    </scxml>
    """

    doc = Parser.parse(xml)
    {_init, _visited, edges, live_map, _all_h} = Liveness.control_graph(doc)

    src_cfg = ["P/R1/X/X1", "P/R2/B1", "P/R3/C1"]
    dst_cfg = ["P/R1/Y", "P/R2/B2", "P/R3/C1"]

    assert Enum.any?(Map.get(edges, src_cfg, []), fn {d, _, _, _} -> d == dst_cfg end)
    assert MapSet.member?(Map.fetch!(live_map, dst_cfg), "P/R1/X/HX")

    fsm = Compiler.compile(doc)
    smap = Algorithms.index_fsm(fsm)
    step = fn sid, ev -> Enum.find(smap[sid]["transitions"], &(&1["input"] == ev))["target"] end

    s_ret =
      fsm["initial"]
      |> step.("x")
      |> step.("go")
      |> step.("ret")

    assert smap[s_ret]["config"] == ["P/R1/X/X2", "P/R2/B2", "P/R3/C1"]
  end

  test "external vs internal self-transition targeting history respects R \\ K semantics" do
    # External transition sourced on parent exits parent (killing H into R\\K = empty for that read)
    # Wait: external transition on child X2 -> HX also exits parent P_h, reading pre-exit memory before kill!
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="A">
      <state id="A" initial="A1">
        <history id="H" type="shallow"><transition target="A1"/></history>
        <state id="A1"><transition event="step" target="A2"/></state>
        <state id="A2">
          <transition event="ret_ext" target="H"/>
        </state>
        <transition event="leave" target="B"/>
      </state>
      <state id="B">
        <transition event="enter_a1" target="A1"/>
        <transition event="ret" target="H"/>
      </state>
    </scxml>
    """

    doc = Parser.parse(xml)
    {_init, _v, _e, live_map, _all_h} = Liveness.control_graph(doc)
    assert MapSet.member?(Map.fetch!(live_map, ["A/A2"]), "A/H")

    fsm = Compiler.compile(doc)
    smap = Algorithms.index_fsm(fsm)
    step = fn sid, ev -> Enum.find(smap[sid]["transitions"], &(&1["input"] == ev))["target"] end

    s_ret =
      fsm["initial"]
      |> step.("leave")
      |> step.("enter_a1")
      |> step.("step")
      |> step.("ret_ext")

    assert smap[s_ret]["config"] == ["A/A1"]
  end

  test "Live(C) history-only and generalized (Live_D + Live_H) projections induce strong bisimulation against HP- on T01..T11 and M2..M7" do
    synth_paths = @synth_dir |> Path.join("T*.scxml") |> Path.wildcard() |> Enum.sort()

    repo_paths = [
      Path.join(@orig_dir, "_02_DimmableLightSwitch.scxml"),
      Path.join(@orig_dir, "_03_MotionLightSwitch.scxml"),
      Path.join(@orig_dir, "_04_LightAndMotionSensingLightSwitch.scxml"),
      Path.join(@orig_dir, "_05_PresenceSimulationLightSwitch.scxml"),
      Path.join(@int_dir, "Elevator.scxml"),
      Path.join(@int_dir, "TrafficLightCtrl.scxml")
    ]

    for path <- synth_paths ++ repo_paths do
      doc = Parser.parse(File.read!(path))
      dm = Domains.analyze(doc)
      {live_hist_map, _} = Liveness.compute(doc)
      {live_data_map, guard_vars} = Liveness.compute_data(doc, dm)

      fsm_hist_only =
        Compiler.compile(doc, %Options{
          use_liveness: true,
          use_data_liveness: false,
          include_ir_schema: false
        })

      fsm_both =
        Compiler.compile(doc, %Options{
          use_liveness: true,
          use_data_liveness: true,
          include_ir_schema: false
        })

      fsm_full =
        Compiler.compile(doc, %Options{
          use_liveness: false,
          include_ir_schema: false
        })

      smap_full = Algorithms.index_fsm(fsm_full)

      project_id = fn full_state, use_data? ->
        cfg = full_state["config"]
        live_h_keys = Map.get(live_hist_map, cfg, MapSet.new())

        data_keys =
          if use_data? do
            live_d_keys = Map.fetch!(live_data_map, cfg)
            Enum.filter(guard_vars, &MapSet.member?(live_d_keys, &1))
          else
            guard_vars
          end

        data = Enum.map(data_keys, &{&1, Map.fetch!(full_state["data"], &1)})

        live_hist =
          live_h_keys
          |> MapSet.to_list()
          |> Enum.sort()
          |> Enum.flat_map(fn h ->
            case Map.get(full_state["history"], h) do
              [_ | _] = vals -> [{h, vals}]
              _ -> []
            end
          end)

        c_part = "C[" <> Enum.join(cfg, ",") <> "]"

        parts =
          [c_part] ++
            if(data != [],
              do: ["D[" <> Enum.map_join(data, ",", fn {k, v} -> "#{k}=#{encode_val(v)}" end) <> "]"],
              else: []
            ) ++
            if(live_hist != [],
              do: ["H[" <> Enum.map_join(live_hist, ",", fn {h, vals} -> "#{h}=#{Enum.join(vals, "+")}" end) <> "]"],
              else: []
            )

        {Enum.join(parts, "|"), Map.new(data), Map.new(live_hist)}
      end

      for {fsm_proj, use_data?} <- [{fsm_hist_only, false}, {fsm_both, true}] do
        smap_proj = Algorithms.index_fsm(fsm_proj)
        {init_proj_id, _, _} = project_id.(smap_full[fsm_full["initial"]], use_data?)
        assert init_proj_id == fsm_proj["initial"]

        for {_sid, st_full} <- smap_full do
          {proj_id, exp_data, exp_hist} = project_id.(st_full, use_data?)
          st_proj = Map.fetch!(smap_proj, proj_id)

          assert st_proj["data"] == exp_data
          assert st_proj["history"] == exp_hist

          trs_full =
            st_full["transitions"]
            |> Enum.map(fn t ->
              {tgt_id, _, _} = project_id.(smap_full[t["target"]], use_data?)
              {t["input"], t["kind"], t["output"], tgt_id}
            end)
            |> Enum.sort()

          trs_proj =
            st_proj["transitions"]
            |> Enum.map(fn t -> {t["input"], t["kind"], t["output"], t["target"]} end)
            |> Enum.sort()

          assert trs_full == trs_proj,
                 "Bisimulation mismatch (use_data=#{use_data?}) for #{Path.basename(path)} at #{st_full["state"]} -> #{proj_id}"
        end
      end
    end
  end

  test "Liveness APIs maintain backward compatibility and compute_all returns unified results" do
    doc =
      """
      <?xml version="1.0" encoding="UTF-8"?>
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="A">
        <datamodel><data id="x" expr="0"/></datamodel>
        <state id="A" initial="A1">
          <history id="H" type="shallow"><transition target="A1"/></history>
          <state id="A1"><transition event="go" cond="x == 0" target="B"/></state>
        </state>
        <state id="B"><transition event="ret" target="H"/></state>
      </scxml>
      """
      |> Parser.parse()

    assert {hist_map, ["A/H"]} = Liveness.compute(doc)
    assert {_init, visited, edges, hist_map2, ["A/H"]} = Liveness.control_graph(doc)
    assert hist_map == hist_map2
    assert is_list(visited) and is_map(edges)

    assert {data_map, ["x"]} = Liveness.compute_data(doc)
    all = Liveness.compute_all(doc)
    assert all.live_history == hist_map
    assert all.live_data == data_map
    assert all.guard_vars == ["x"]
    assert all.all_histories == ["A/H"]
  end

  test "sequential read-before-kill: x = x + 1 keeps x in Live_D while closed x = 0; y = x kills x" do
    xml_self_update = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
      </datamodel>
      <state id="S0">
        <transition event="inc" target="S1">
          <assign location="x" expr="x + 1"/>
        </transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x > 0" target="S2"/>
        <transition event="reset" target="S0"><assign location="x" expr="0"/></transition>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc1 = Parser.parse(xml_self_update)
    {live1, _} = Liveness.compute_data(doc1)
    assert MapSet.member?(Map.fetch!(live1, ["S0"]), "x")

    xml_kill_before_read = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
        <data id="y" expr="0"/>
      </datamodel>
      <state id="S0">
        <transition event="go" target="S1">
          <assign location="x" expr="5"/>
          <assign location="y" expr="x"/>
        </transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x > 0 &amp;&amp; y > 0" target="S2"/>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc2 = Parser.parse(xml_kill_before_read)
    {live2, _} = Liveness.compute_data(doc2)
    refute MapSet.member?(Map.fetch!(live2, ["S0"]), "x")
    refute MapSet.member?(Map.fetch!(live2, ["S0"]), "y")
    assert MapSet.member?(Map.fetch!(live2, ["S1"]), "x")
    assert MapSet.member?(Map.fetch!(live2, ["S1"]), "y")
  end

  test "conditional <if> without <else> and open/<unknown> branches do NOT must-kill" do
    xml_no_else = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
        <data id="flag" expr="false"/>
      </datamodel>
      <state id="S0">
        <transition event="set_flag" target="S0"><assign location="flag" expr="!flag"/></transition>
        <transition event="go" target="S1">
          <if cond="flag">
            <assign location="x" expr="1"/>
          </if>
        </transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x == 1" target="S2"/>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc_no_else = Parser.parse(xml_no_else)
    {live_no_else, _} = Liveness.compute_data(doc_no_else)
    assert MapSet.member?(Map.fetch!(live_no_else, ["S0"]), "x")

    xml_with_else = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
        <data id="flag" expr="false"/>
      </datamodel>
      <state id="S0">
        <transition event="set_flag" target="S0"><assign location="flag" expr="!flag"/></transition>
        <transition event="go" target="S1">
          <if cond="flag">
            <assign location="x" expr="1"/>
          <else/>
            <assign location="x" expr="2"/>
          </if>
        </transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x == 1" target="S2"/>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc_with_else = Parser.parse(xml_with_else)
    {live_with_else, _} = Liveness.compute_data(doc_with_else)
    refute MapSet.member?(Map.fetch!(live_with_else, ["S0"]), "x")

    xml_open_if = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
      </datamodel>
      <state id="S0">
        <transition event="go" target="S1">
          <if cond="ext_check() == 1">
            <assign location="x" expr="1"/>
          <else/>
            <assign location="x" expr="2"/>
          </if>
        </transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x == 1" target="S2"/>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc_open_if = Parser.parse(xml_open_if)
    {live_open_if, _} = Liveness.compute_data(doc_open_if)
    assert MapSet.member?(Map.fetch!(live_open_if, ["S0"]), "x")
  end

  test "open assignment (external call / _event.data / display var) does NOT must-kill" do
    xml_open_assign = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel>
        <data id="x" expr="0"/>
        <data id="disp" expr="0"/>
      </datamodel>
      <state id="S0">
        <transition event="ext" target="S1"><assign location="x" expr="read_sensor()"/></transition>
        <transition event="ev" target="S1"><assign location="x" expr="_event.data"/></transition>
        <transition event="d" target="S1"><assign location="x" expr="disp + 1"/></transition>
      </state>
      <state id="S1">
        <transition event="check" cond="x > 0" target="S2"/>
      </state>
      <state id="S2"/>
    </scxml>
    """

    doc = Parser.parse(xml_open_assign)
    {live, _} = Liveness.compute_data(doc)
    assert MapSet.member?(Map.fetch!(live, ["S0"]), "x")
  end

  test "dead guard variable pruning collapses O(N) states to O(1) while preserving HP- bisimulation" do
    n = 10

    inc_transitions =
      for i <- 0..(n - 1), into: "" do
        ~s(<transition event="set_#{i}" target="S_dead"><assign location="x" expr="#{i}"/></transition>\n)
      end

    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S_dead">
      <datamodel>
        <data id="x" expr="0"/>
      </datamodel>
      <state id="S_dead">
        #{inc_transitions}
        <transition event="enter_live" target="S_live">
          <assign location="x" expr="0"/>
        </transition>
      </state>
      <state id="S_live">
        <transition event="bump" target="S_live"><assign location="x" expr="x + 1"/></transition>
        <transition event="done" cond="x >= 5" target="S_dead"/>
      </state>
    </scxml>
    """

    doc = Parser.parse(xml)
    {live_data, _} = Liveness.compute_data(doc)
    refute MapSet.member?(Map.fetch!(live_data, ["S_dead"]), "x")
    assert MapSet.member?(Map.fetch!(live_data, ["S_live"]), "x")

    fsm_hp = Compiler.compile(doc, %Options{use_liveness: false, include_ir_schema: false})
    fsm_dl = Compiler.compile(doc, %Options{use_liveness: true, use_data_liveness: true, include_ir_schema: false})

    s_dead_hp = Enum.count(fsm_hp["states"], &(&1["config"] == ["S_dead"]))
    s_dead_dl = Enum.count(fsm_dl["states"], &(&1["config"] == ["S_dead"]))

    assert s_dead_hp >= n
    assert s_dead_dl == 1
    assert length(fsm_dl["states"]) < length(fsm_hp["states"])

    {res, _fsm, _rev} = Verifier.verify_model("dead_guard_pruning", xml)
    assert Verifier.Result.ok?(res)
  end

  test "include_ir_schema: false omits IR sidecar while preserving Layer-1 traceability" do
    path = Path.join(@repo_root, "statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml")
    xml = File.read!(path)
    fsm_full = Compiler.compile(xml, %Options{include_ir_schema: true})
    fsm_l1 = Compiler.compile(xml, %Options{include_ir_schema: false})

    refute Map.has_key?(fsm_l1["schema"], "hierarchy")
    refute Map.has_key?(fsm_l1["schema"], "transition_catalog")
    refute Map.has_key?(fsm_l1["schema"], "document")
    refute Map.has_key?(fsm_l1["schema"], "datamodel")
    assert fsm_l1["states"] == fsm_full["states"]
    assert byte_size(Jason.encode!(fsm_l1)) < byte_size(Jason.encode!(fsm_full))

    {d, n, nd, u, errs} = Verifier.check_fsm_well_formed(fsm_l1)
    assert {d, n, nd, u, errs} == {0, 0, 0, 0, []}
  end

  test "UseCaseTranslator.replay_on_scxml fails loudly if expected_guard_data is corrupted on cycle_tick" do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel><data id="c" expr="0"/></datamodel>
      <state id="S0">
        <transition cond="c &lt; 2"><assign location="c" expr="c + 1"/></transition>
        <transition event="done" cond="c >= 2" target="S1"/>
      </state>
      <state id="S1"/>
    </scxml>
    """

    doc = Parser.parse(xml)
    fsm = Compiler.compile(doc)
    [tr | _] = Algorithms.generate_transition_coverage(fsm, 20)
    uc = UseCaseTranslator.translate_trace(fsm, tr)

    corrupted_steps =
      Enum.map(uc.steps, fn st ->
        if st.op == :cycle_tick do
          %{st | expected_guard_data: Map.put(st.expected_guard_data, "c", 999)}
        else
          st
        end
      end)

    assert Enum.any?(uc.steps, &(&1.op == :cycle_tick))
    assert {:error, msg} = UseCaseTranslator.replay_on_scxml(%{uc | steps: corrupted_steps}, doc, fsm)
    assert msg =~ "mismatch"
  end

  test "closed expressions evaluating to :unknown do NOT must-kill and preserve HP- strong bisimulation" do
    unknown_exprs = [
      "Math.floor(1, 2)",
      "Math.floor('a')",
      "-'abc'",
      "+true",
      "'abc' - 1",
      "'abc' * 2",
      "true + 1",
      "'abc' / 2"
    ]

    for expr <- unknown_exprs do
      assert RSC.Expr.eval(expr, %{"x" => 0}) == :unknown

      xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
        <datamodel><data id="x" expr="0"/></datamodel>
        <state id="S0">
          <transition event="inc" cond="x &lt; 1" target="S0"><assign location="x" expr="x + 1"/></transition>
          <transition event="bad" target="S1"><assign location="x" expr="#{expr}"/></transition>
        </state>
        <state id="S1">
          <transition event="check" cond="x == 1" target="S2"/>
        </state>
        <state id="S2"/>
      </scxml>
      """

      doc = Parser.parse(xml)
      dm = Domains.analyze(doc)
      {live_data, guard_vars} = Liveness.compute_data(doc, dm)
      assert MapSet.member?(Map.fetch!(live_data, ["S0"]), "x")

      fsm_dl =
        Compiler.compile(doc, %Options{
          use_liveness: true,
          use_data_liveness: true,
          include_ir_schema: false
        })

      fsm_hp =
        Compiler.compile(doc, %Options{
          use_liveness: false,
          include_ir_schema: false
        })

      smap_hp = Algorithms.index_fsm(fsm_hp)
      smap_dl = Algorithms.index_fsm(fsm_dl)

      project_id = fn full_state ->
        cfg = full_state["config"]
        live_d_keys = Map.fetch!(live_data, cfg)
        data = guard_vars |> Enum.filter(&MapSet.member?(live_d_keys, &1)) |> Enum.map(&{&1, Map.fetch!(full_state["data"], &1)})
        c_part = "C[" <> Enum.join(cfg, ",") <> "]"

        id =
          if data == [] do
            c_part
          else
            c_part <> "|D[" <> Enum.map_join(data, ",", fn {k, v} -> "#{k}=#{encode_val(v)}" end) <> "]"
          end

        {id, Map.new(data)}
      end

      {init_proj_id, _} = project_id.(smap_hp[fsm_hp["initial"]])
      assert init_proj_id == fsm_dl["initial"]

      for {_sid, st_hp} <- smap_hp do
        {proj_id, exp_data} = project_id.(st_hp)
        st_dl = Map.fetch!(smap_dl, proj_id)
        assert st_dl["data"] == exp_data

        trs_hp =
          st_hp["transitions"]
          |> Enum.map(fn t ->
            {tgt_id, _} = project_id.(smap_hp[t["target"]])
            {t["input"], t["kind"], t["output"], tgt_id}
          end)
          |> Enum.sort()

        trs_dl =
          st_dl["transitions"]
          |> Enum.map(fn t -> {t["input"], t["kind"], t["output"], t["target"]} end)
          |> Enum.sort()

        assert trs_hp == trs_dl, "Bisimulation mismatch for expr #{expr} at #{st_hp["state"]}"
      end
    end
  end

  test "singleton domain on a clock_advance_var (both inferred and domain_overrides) compiles cleanly without KeyError" do
    # 1. Singleton inferred domain on a clock_advance_var pruned in S1
    xml_singleton_clock = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel><data id="t" expr="0"/></datamodel>
      <state id="S0">
        <transition event="sample" target="S0"><assign location="t" expr="read_clock()"/></transition>
        <transition event="done" cond="t >= 0" target="S1"/>
      </state>
      <state id="S1"/>
    </scxml>
    """

    doc1 = Parser.parse(xml_singleton_clock)
    dm1 = Domains.analyze(doc1)
    assert MapSet.member?(dm1.clock_advance_vars, "t")
    assert length(Map.fetch!(dm1.domains, "t")) == 1

    fsm1 = Compiler.compile(doc1, %Options{use_liveness: true, use_data_liveness: true, include_ir_schema: false})
    assert {0, 0, 0, 0, []} = Verifier.check_fsm_well_formed(fsm1)
    refute Enum.any?(fsm1["alphabet"], &String.starts_with?(&1, "time.advance."))

    # 2. Explicit singleton domain_overrides on a clock_advance_var
    xml_override = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
      <datamodel><data id="t" expr="0"/></datamodel>
      <state id="S0">
        <transition event="tick" target="S0"><assign location="t" expr="t + 1"/></transition>
        <transition event="done" cond="t >= 100" target="S1"/>
      </state>
      <state id="S1"/>
    </scxml>
    """

    doc2 = Parser.parse(xml_override)
    dm2_base = Domains.analyze(doc2)
    assert MapSet.member?(dm2_base.clock_advance_vars, "t")

    fsm2 =
      Compiler.compile(doc2, %Options{
        domain_overrides: %{"t" => [0]},
        use_liveness: true,
        use_data_liveness: true,
        include_ir_schema: false
      })

    assert {0, 0, 0, 0, []} = Verifier.check_fsm_well_formed(fsm2)
    refute Enum.any?(fsm2["alphabet"], &String.starts_with?(&1, "time.advance."))
  end

  test "cross-type reassignment within a microstep taints variable and does NOT must-kill downstream arithmetic" do
    cases = [
      {"'hello'", "-x"},
      {"true", "x + 1"}
    ]

    for {bad_val, arith_expr} <- cases do
      xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" initial="S0">
        <datamodel>
          <data id="x" expr="0"/>
          <data id="y" expr="0"/>
          <data id="z" expr="0"/>
        </datamodel>
        <state id="S0">
          <transition event="inc" cond="z &lt; 1 &amp;&amp; x &lt; 1" target="S0">
            <assign location="z" expr="z + 1"/>
          </transition>
          <transition event="go" target="S1">
            <assign location="x" expr="#{bad_val}"/>
            <assign location="z" expr="#{arith_expr}"/>
            <assign location="y" expr="z"/>
          </transition>
        </state>
        <state id="S1">
          <transition event="check" cond="y == 1 &amp;&amp; z == 1" target="S2"/>
        </state>
        <state id="S2"/>
      </scxml>
      """

      doc = Parser.parse(xml)
      dm = Domains.analyze(doc)
      {live_data, guard_vars} = Liveness.compute_data(doc, dm)

      assert MapSet.member?(Map.fetch!(live_data, ["S0"]), "z")

      fsm_dl =
        Compiler.compile(doc, %Options{
          use_liveness: true,
          use_data_liveness: true,
          include_ir_schema: false
        })

      fsm_hp =
        Compiler.compile(doc, %Options{
          use_liveness: false,
          include_ir_schema: false
        })

      smap_hp = Algorithms.index_fsm(fsm_hp)
      smap_dl = Algorithms.index_fsm(fsm_dl)

      project_id = fn full_state ->
        cfg = full_state["config"]
        live_d_keys = Map.fetch!(live_data, cfg)

        data =
          guard_vars
          |> Enum.filter(&MapSet.member?(live_d_keys, &1))
          |> Enum.map(&{&1, Map.fetch!(full_state["data"], &1)})

        c_part = "C[" <> Enum.join(cfg, ",") <> "]"

        id =
          if data == [] do
            c_part
          else
            c_part <> "|D[" <> Enum.map_join(data, ",", fn {k, v} -> "#{k}=#{encode_val(v)}" end) <> "]"
          end

        {id, Map.new(data)}
      end

      {init_proj_id, _} = project_id.(smap_hp[fsm_hp["initial"]])
      assert init_proj_id == fsm_dl["initial"]

      for {_sid, st_hp} <- smap_hp do
        {proj_id, exp_data} = project_id.(st_hp)
        st_dl = Map.fetch!(smap_dl, proj_id)
        assert st_dl["data"] == exp_data

        trs_hp =
          st_hp["transitions"]
          |> Enum.map(fn t ->
            {tgt_id, _} = project_id.(smap_hp[t["target"]])
            {t["input"], t["kind"], t["output"], tgt_id}
          end)
          |> Enum.sort()

        trs_dl =
          st_dl["transitions"]
          |> Enum.map(fn t -> {t["input"], t["kind"], t["output"], t["target"]} end)
          |> Enum.sort()

        assert trs_hp == trs_dl,
               "Bisimulation mismatch for #{bad_val} / #{arith_expr} at #{st_hp["state"]}"
      end
    end
  end

  test "Compiler.count_states/2 matches Compiler.compile/2 exactly and enforces max_states" do
    models = [
      Path.join(@repo_root, "statechart_flattener/lib/original_scxml/_04_LightAndMotionSensingLightSwitch.scxml"),
      Path.join(@repo_root, "statechart_flattener/lib/original_scxml/_05_PresenceSimulationLightSwitch.scxml"),
      Path.join(@repo_root, "statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml")
    ]

    for path <- models, use_liv <- [true, false] do
      doc = Parser.parse_file(path)
      opts = %Options{use_liveness: use_liv, include_ir_schema: false}
      fsm = Compiler.compile(doc, opts)
      assert {:ok, length(fsm["states"])} == Compiler.count_states(doc, opts)
    end

    doc_m4 = Parser.parse_file(hd(models))
    assert {:limit_exceeded, 10} == Compiler.count_states(doc_m4, %Options{max_states: 10})
  end

  defp encode_val(true), do: "true"
  defp encode_val(false), do: "false"
  defp encode_val(v) when is_binary(v), do: "'#{v}'"
  defp encode_val(v), do: to_string(v)
end
