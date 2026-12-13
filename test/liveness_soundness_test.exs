defmodule RSC.LivenessSoundnessTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, Compiler, Liveness, Parser, UseCaseTranslator, Verifier}
  alias RSC.Compiler.Options

  @repo_root Path.expand("../..", __DIR__)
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

  test "Live(C) projection induces strong bisimulation against unprojected (HP-) product on T01..T11 and M4, M5, M7" do
    synth_paths = @synth_dir |> Path.join("T*.scxml") |> Path.wildcard() |> Enum.sort()

    repo_paths = [
      Path.join(@repo_root, "statechart_flattener/lib/original_scxml/_04_LightAndMotionSensingLightSwitch.scxml"),
      Path.join(@repo_root, "statechart_flattener/lib/original_scxml/_05_PresenceSimulationLightSwitch.scxml"),
      Path.join(@repo_root, "statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml")
    ]

    for path <- synth_paths ++ repo_paths do
      doc = Parser.parse(File.read!(path))
      {live_map, _} = Liveness.compute(doc)
      fsm_live = Compiler.compile(doc, %Options{use_liveness: true, include_ir_schema: false})
      fsm_full = Compiler.compile(doc, %Options{use_liveness: false, include_ir_schema: false})

      smap_live = Algorithms.index_fsm(fsm_live)
      smap_full = Algorithms.index_fsm(fsm_full)

      project_id = fn full_state ->
        cfg = full_state["config"]
        live_keys = Map.fetch!(live_map, cfg)
        data = Enum.map(fsm_full["schema"]["domains"]["guard_vars"], &{&1, Map.fetch!(full_state["data"], &1)})

        live_hist =
          live_keys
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

        Enum.join(parts, "|")
      end

      # Initial state correspondence
      assert project_id.(smap_full[fsm_full["initial"]]) == fsm_live["initial"]

      # Bisimulation property for every reachable state in HP-
      for {_sid, st_full} <- smap_full do
        proj_id = project_id.(st_full)
        st_live = Map.fetch!(smap_live, proj_id)

        trs_full =
          st_full["transitions"]
          |> Enum.map(fn t -> {t["input"], t["kind"], t["output"], project_id.(smap_full[t["target"]])} end)
          |> Enum.sort()

        trs_live =
          st_live["transitions"]
          |> Enum.map(fn t -> {t["input"], t["kind"], t["output"], t["target"]} end)
          |> Enum.sort()

        assert trs_full == trs_live,
               "Bisimulation mismatch for #{Path.basename(path)} at #{st_full["state"]} -> #{proj_id}"
      end
    end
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

  defp encode_val(true), do: "true"
  defp encode_val(false), do: "false"
  defp encode_val(v) when is_binary(v), do: "'#{v}'"
  defp encode_val(v), do: to_string(v)
end
