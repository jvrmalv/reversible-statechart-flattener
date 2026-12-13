defmodule RSC.W3CIrpTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, Compiler, Interpreter, Parser, UseCaseTranslator, Verifier}
  alias RSC.Compiler.Options

  @fixtures_dir Path.expand("fixtures/w3c_irp", __DIR__)
  @manifest_path Path.join(@fixtures_dir, "manifest_subset.json")

  test "W3C SCXML IRP manifest_subset.json documents 30..60 mandatory tests across all core categories" do
    manifest = File.read!(@manifest_path) |> Jason.decode!()
    included = manifest["included"]
    excluded = manifest["excluded"]

    assert length(included) in 30..60
    assert manifest["included_count"] == length(included)
    assert manifest["excluded_count"] == length(excluded)
    assert Enum.all?(excluded, &(is_binary(&1["reason"]) and &1["reason"] != ""))

    categories = included |> Enum.map(& &1["category"]) |> MapSet.new()

    for expected <- ~w(hierarchy final onentry_onexit history lcca_transitions exec_content datamodel) do
      assert MapSet.member?(categories, expected), "Missing category #{expected}"
    end
  end

  test "all W3C SCXML IRP subset tests compile with 0/0/0/0 defects and reach pass in FSM and Interpreter" do
    manifest = File.read!(@manifest_path) |> Jason.decode!()

    for entry <- manifest["included"] do
      tid = entry["test_id"]
      path = Path.join(@fixtures_dir, entry["scxml_file"])
      xml = File.read!(path)
      doc = Parser.parse(xml)
      fsm = Compiler.compile(doc, %Options{include_ir_schema: true})

      {dangling, nulls, nondet, unreachable, wf_errs} = Verifier.check_fsm_well_formed(fsm)

      assert wf_errs == [], "#{tid} well-formedness failed: #{inspect(wf_errs)}"
      assert {dangling, nulls, nondet, unreachable} == {0, 0, 0, 0}
      assert is_list(fsm["schema"]["initial_raised"])

      # 1. Layer-1 BFS reachability to <final id="pass">
      pass_trace = Algorithms.bfs_shortest_path(fsm, fn s -> "pass" in s["config"] end)
      assert pass_trace != nil, "#{tid} could not reach <final id=\"pass\"> in flat FSM"

      # 2. Replay concrete pass trace on RSC.Interpreter via UseCaseTranslator
      uc = UseCaseTranslator.translate_trace(fsm, pass_trace)
      assert {:ok, rep} = UseCaseTranslator.replay_on_scxml(uc, doc, fsm)
      assert "pass" in rep.final_config, "#{tid} replay did not end in pass: #{inspect(rep.final_config)}"

      # 3. Queue-faithful Interpreter initial macrostep closure (plus timer step if needed)
      interp_closed = drain_interp_auto(Interpreter.new(doc), 60)
      leaves = Interpreter.active_local_leaves(interp_closed)

      final_leaves =
        if "pass" in leaves do
          leaves
        else
          # Fire scheduled timer event if waiting on timeout (e.g. test409)
          case Map.values(interp_closed.active_timers) do
            [%{event: tev} | _] ->
              {:ok, _r, it2} = Interpreter.fire_timer(interp_closed, tev)
              it3 = drain_interp_auto(it2, 60)
              Interpreter.active_local_leaves(it3)

            [] ->
              leaves
          end
        end

      assert "pass" in final_leaves,
             "#{tid} queue-faithful Interpreter ended in #{inspect(final_leaves)} instead of pass"
    end
  end

  test "W3C §3.7 emits done.state.<parallel> once per microstep when entering 2+ final regions simultaneously" do
    xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" initial="p0">
      <parallel id="p0">
        <transition event="done.state.p0" target="done_state"/>
        <state id="r1" initial="r1f">
          <final id="r1f"/>
        </state>
        <state id="r2" initial="r2f">
          <final id="r2f"/>
        </state>
      </parallel>
      <final id="done_state"/>
    </scxml>
    """

    doc = Parser.parse(xml)
    fsm = Compiler.compile(doc, %Options{include_ir_schema: false})

    # initial_raised must contain done.state.r1, done.state.r2, and exactly ONE done.state.p0
    init_raised = fsm["schema"]["initial_raised"]
    assert Enum.count(init_raised, &(&1 == "done.state.p0")) == 1
    assert "done.state.r1" in init_raised
    assert "done.state.r2" in init_raised

    # done.state.p0 must be classified as "internal"
    init_state = Enum.find(fsm["states"], &(&1["state"] == fsm["initial"]))
    done_tr = Enum.find(init_state["transitions"], &(&1["input"] == "done.state.p0"))
    assert done_tr != nil
    assert done_tr["kind"] == "internal"

    # Interpreter queue-faithful closure also gets exactly one done.state.p0 and reaches done_state
    interp = Interpreter.new(doc)
    assert Enum.count(interp.internal_queue, &(&1 == "done.state.p0")) == 1
    interp2 = drain_interp_auto(interp, 20)
    assert Interpreter.active_local_leaves(interp2) == ["done_state"]
  end

  defp drain_interp_auto(interp, 0), do: interp

  defp drain_interp_auto(interp, left) do
    case Interpreter.step_auto(interp) do
      :no_transition -> interp
      {:ok, _res, interp2} -> drain_interp_auto(interp2, left - 1)
    end
  end
end
