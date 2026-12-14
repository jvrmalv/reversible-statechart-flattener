defmodule RSC.W3CIrpTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, Compiler, Interpreter, Parser, UseCaseTranslator, Verifier}
  alias RSC.Algorithms.{Step, Trace}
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

      # 1. Deterministic Layer-1 queue-faithful execution: must reach <final id="pass"> and NEVER visit "fail"
      smap = Algorithms.index_fsm(fsm)
      {:ok, q1, steps1, vis1} = run_l1_macro(smap, fsm["initial"], fsm["schema"]["initial_raised"])

      {final_q, det_steps, all_vis} =
        if "pass" in smap[q1]["config"] do
          {q1, steps1, vis1}
        else
          # Fire unique scheduled timer transition if waiting on timeout (e.g. test409)
          case Enum.filter(smap[q1]["transitions"], &(&1["kind"] == "timer")) do
            [t_tm] ->
              tm_step = to_alg_step(q1, t_tm)
              {:ok, q2, steps2, vis2} = run_l1_macro(smap, t_tm["target"], t_tm["raised"] || [])
              {q2, steps1 ++ [tm_step | steps2], vis1 ++ vis2}

            other ->
              flunk("#{tid} expected single timer transition at #{q1}, got #{inspect(Enum.map(other, & &1["input"]))}")
          end
        end

      assert "pass" in smap[final_q]["config"],
             "#{tid} deterministic Layer-1 run ended in #{inspect(smap[final_q]["config"])} instead of pass"

      refute Enum.any?(all_vis, fn sid -> "fail" in smap[sid]["config"] end),
             "#{tid} deterministic Layer-1 run visited <final id=\"fail\">!"

      # 2. Replay deterministic trace on RSC.Interpreter via UseCaseTranslator
      det_trace = %Trace{name: "#{tid}_deterministic", initial: fsm["initial"], steps: det_steps}
      uc = UseCaseTranslator.translate_trace(fsm, det_trace)
      assert {:ok, rep} = UseCaseTranslator.replay_on_scxml(uc, doc, fsm)
      assert "pass" in rep.final_config, "#{tid} replay did not end in pass: #{inspect(rep.final_config)}"
      refute "fail" in rep.final_config

      # 3. Queue-faithful Interpreter closure (must reach pass and never enter fail)
      {interp_closed, saw_fail1?} = drain_interp_auto(Interpreter.new(doc), 60, false)
      leaves = Interpreter.active_local_leaves(interp_closed)

      {final_leaves, saw_fail?} =
        if "pass" in leaves do
          {leaves, saw_fail1?}
        else
          case Map.values(interp_closed.active_timers) do
            [%{event: tev} | _] ->
              {:ok, _r, it2} = Interpreter.fire_timer(interp_closed, tev)
              saw_tm_fail? = saw_fail1? or "fail" in Interpreter.active_local_leaves(it2)
              {it3, saw_fail2?} = drain_interp_auto(it2, 60, saw_tm_fail?)
              {Interpreter.active_local_leaves(it3), saw_fail2?}

            [] ->
              {leaves, saw_fail1?}
          end
        end

      assert "pass" in final_leaves,
             "#{tid} queue-faithful Interpreter ended in #{inspect(final_leaves)} instead of pass"

      refute saw_fail?, "#{tid} queue-faithful Interpreter visited <final id=\"fail\">!"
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
    {interp2, _saw_fail} = drain_interp_auto(interp, 20, false)
    assert Interpreter.active_local_leaves(interp2) == ["done_state"]
  end

  defp to_alg_step(sid, tr) do
    %Step{
      source: sid,
      input: tr["input"],
      target: tr["target"],
      kind: tr["kind"],
      output: tr["output"] || [],
      meta: Map.drop(tr, ["input", "target", "kind", "output"])
    }
  end

  defp run_l1_macro(smap, start_sid, initial_raised) do
    do_l1_macro(smap, start_sid, initial_raised || [], [], [start_sid], 60)
  end

  defp do_l1_macro(_smap, sid, _q, rev_steps, vis, 0),
    do: {:loop, sid, Enum.reverse(rev_steps), vis}

  defp do_l1_macro(smap, sid, q, rev_steps, vis, left) do
    trs = Map.fetch!(smap, sid)["transitions"]

    case Enum.find(trs, &(&1["kind"] == "eventless")) do
      nil ->
        case q do
          [] ->
            {:ok, sid, Enum.reverse(rev_steps), vis}

          [ev | rest] ->
            case Enum.find(trs, &(&1["kind"] == "internal" and &1["input"] == ev)) do
              nil ->
                do_l1_macro(smap, sid, rest, rev_steps, vis, left - 1)

              tr ->
                st = to_alg_step(sid, tr)
                tgt = tr["target"]
                do_l1_macro(smap, tgt, rest ++ (tr["raised"] || []), [st | rev_steps], [tgt | vis], left - 1)
            end
        end

      tr ->
        st = to_alg_step(sid, tr)
        tgt = tr["target"]
        do_l1_macro(smap, tgt, q ++ (tr["raised"] || []), [st | rev_steps], [tgt | vis], left - 1)
    end
  end

  defp drain_interp_auto(interp, 0, saw_fail?), do: {interp, saw_fail?}

  defp drain_interp_auto(interp, left, saw_fail?) do
    saw_now? = saw_fail? or "fail" in Interpreter.active_local_leaves(interp)

    case Interpreter.step_auto(interp) do
      :no_transition ->
        {interp, saw_now?}

      {:ok, _res, interp2} ->
        saw2? = saw_now? or "fail" in Interpreter.active_local_leaves(interp2)
        drain_interp_auto(interp2, left - 1, saw2?)
    end
  end
end
