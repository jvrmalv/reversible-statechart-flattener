defmodule RSC.StressT01T11Test do
  use ExUnit.Case, async: true

  alias RSC.{Interpreter, Parser, StatifierOracle, Verifier}

  @stress_models %{
    "T01_shallow_history" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T01" initial="A">
      <state id="A" initial="A1">
        <history id="H" type="shallow"><transition target="A1"/></history>
        <state id="A1"><transition event="next" target="A2"/></state>
        <state id="A2"><transition event="back" target="A1"/></state>
        <transition event="leave" target="B"/>
      </state>
      <state id="B"><transition event="return" target="H"/></state>
    </scxml>
    """,
    "T02_deep_history" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T02" initial="A">
      <state id="A" initial="A1">
        <history id="H" type="deep"><transition target="A1"/></history>
        <state id="A1" initial="A1a">
          <state id="A1a"><transition event="step" target="A1b"/></state>
          <state id="A1b"/>
        </state>
        <transition event="leave" target="B"/>
      </state>
      <state id="B"><transition event="return" target="H"/></state>
    </scxml>
    """,
    "T03_parallel_history" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T03" initial="P">
      <parallel id="P">
        <state id="R1" initial="X">
          <state id="X" initial="X1">
            <history id="HX" type="shallow"><transition target="X1"/></history>
            <state id="X1"><transition event="x" target="X2"/></state>
            <state id="X2"/>
            <transition event="out" target="Y"/>
          </state>
          <state id="Y"><transition event="in" target="HX"/></state>
        </state>
        <state id="R2" initial="Z1">
          <state id="Z1"><transition event="z" target="Z2"/></state>
          <state id="Z2"><transition event="z" target="Z1"/></state>
        </state>
      </parallel>
    </scxml>
    """,
    "T04_two_registers" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T04" initial="P">
      <parallel id="P">
        <state id="R1" initial="A">
          <state id="A" initial="A1">
            <history id="HA" type="shallow"><transition target="A1"/></history>
            <state id="A1"><transition event="a" target="A2"/></state>
            <state id="A2"/>
            <transition event="la" target="A_out"/>
          </state>
          <state id="A_out"><transition event="ra" target="HA"/></state>
        </state>
        <state id="R2" initial="B">
          <state id="B" initial="B1">
            <history id="HB" type="shallow"><transition target="B1"/></history>
            <state id="B1"><transition event="b" target="B2"/></state>
            <state id="B2"/>
            <transition event="lb" target="B_out"/>
          </state>
          <state id="B_out"><transition event="rb" target="HB"/></state>
        </state>
      </parallel>
    </scxml>
    """,
    "T05_reentry_parallel_one_step" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T05" initial="P">
      <parallel id="P">
        <state id="R1" initial="R1_a">
          <state id="R1_a"><transition event="go" target="R1_b"/></state>
          <state id="R1_b"><transition event="reset_all" target="P"/></state>
        </state>
        <state id="R2" initial="R2_a">
          <state id="R2_a"><transition event="go" target="R2_b"/></state>
          <state id="R2_b"/>
        </state>
      </parallel>
    </scxml>
    """,
    "T06_default_ne_initial" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T06" initial="A">
      <state id="A" initial="A1">
        <history id="H" type="shallow"><transition target="A2"/></history>
        <state id="A1"><transition event="step" target="A2"/></state>
        <state id="A2"/>
        <transition event="leave" target="B"/>
      </state>
      <state id="B"><transition event="return" target="H"/></state>
    </scxml>
    """,
    "T07_internal_read_of_history" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T07" initial="A">
      <state id="A" initial="A1">
        <history id="H" type="shallow"><transition target="A1"/></history>
        <state id="A1"><transition event="step" target="A2"/></state>
        <state id="A2">
          <transition event="ret_internal" target="H" type="internal"/>
          <transition event="step" target="A1"/>
        </state>
        <transition event="leave" target="B"/>
      </state>
      <state id="B">
        <transition event="enter_a1" target="A1"/>
        <transition event="ret" target="H"/>
      </state>
    </scxml>
    """,
    "T08_shared_event_parallel" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T08" initial="P">
      <datamodel>
        <data id="x" expr="0"/>
      </datamodel>
      <parallel id="P">
        <state id="R1" initial="R1_a">
          <state id="R1_a">
            <transition event="shared" target="R1_b"><assign location="x" expr="x + 1"/></transition>
          </state>
          <state id="R1_b"><transition event="back" target="R1_a"/></state>
        </state>
        <state id="R2" initial="R2_a">
          <state id="R2_a">
            <transition event="shared" target="R2_b"><send event="r2.fired"/></transition>
          </state>
          <state id="R2_b"><transition event="back" target="R2_a"/></state>
        </state>
      </parallel>
    </scxml>
    """,
    "T09_prefix_tag_clash" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T09" initial="Main">
      <state id="Main" initial="Idle">
        <history id="H" type="shallow"><transition target="Idle"/></history>
        <state id="Idle"><transition event="to_clock" target="Clock"/></state>
        <state id="Clock"><transition event="to_alarm" target="ClockAlarm"/></state>
        <state id="ClockAlarm"><transition event="to_idle" target="Idle"/></state>
        <transition event="leave" target="Outside"/>
      </state>
      <state id="Outside"><transition event="return" target="H"/></state>
    </scxml>
    """,
    "T10_scope_left_session_history" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T10" initial="Outer">
      <parallel id="Outer">
        <state id="R1" initial="Sub">
          <state id="Sub" initial="S1">
            <history id="HS" type="shallow"><transition target="S1"/></history>
            <state id="S1"><transition event="next" target="S2"/></state>
            <state id="S2"/>
            <transition event="to_other" target="Other"/>
          </state>
          <state id="Other">
            <transition event="to_hist" target="HS"/>
          </state>
          <transition event="exit_outer" target="Outside"/>
        </state>
        <state id="R2" initial="R2_0">
          <state id="R2_0"/>
        </state>
      </parallel>
      <state id="Outside">
        <transition event="reenter_default_other" target="Other"/>
      </state>
    </scxml>
    """,
    "T11_history_with_guard" => """
    <?xml version="1.0" encoding="UTF-8"?>
    <scxml xmlns="http://www.w3.org/2005/07/scxml" version="1.0" datamodel="ecmascript" name="T11" initial="A">
      <datamodel><data id="flag" expr="false"/></datamodel>
      <state id="A" initial="A1">
        <history id="H" type="shallow"><transition target="A1"/></history>
        <state id="A1"><transition event="go" cond="!flag" target="A2"><assign location="flag" expr="true"/></transition></state>
        <state id="A2"><transition event="go" cond="flag" target="A1"><assign location="flag" expr="false"/></transition></state>
        <transition event="leave" target="B"/>
      </state>
      <state id="B"><transition event="return" target="H"/></state>
    </scxml>
    """
  }

  test "all 11 NFM stress models (T01..T11) compile, decompile, recompile, and verify with 0 divergences" do
    for {name, xml} <- Enum.sort(@stress_models) do
      {res, _fsm, _rev} = Verifier.verify_model(name, xml)
      assert Verifier.Result.ok?(res), "#{name} failed: #{inspect(res.errors)}"
      assert res.dangling_targets == 0
      assert res.differential_divergences == 0
    end
  end

  test "T05 parallel 1-step re-entry resets both regions cleanly in FSM and RSC.Interpreter" do
    xml = @stress_models["T05_reentry_parallel_one_step"]
    {res, fsm, _} = Verifier.verify_model("T05", xml)
    assert res.dangling_targets == 0
    smap = Map.new(fsm["states"], &{&1["state"], &1})
    s0 = fsm["initial"]
    s1 = Enum.find(smap[s0]["transitions"], &(&1["input"] == "go"))["target"]
    assert smap[s1]["config"] == ["P/R1/R1_b", "P/R2/R2_b"]
    s2 = Enum.find(smap[s1]["transitions"], &(&1["input"] == "reset_all"))["target"]
    assert s2 == s0

    doc = Parser.parse(xml)
    interp = Interpreter.new(doc)
    {_, interp} = Interpreter.run_macrostep(interp, "go")
    assert Interpreter.active_local_leaves(interp) == ["R1_b", "R2_b"]
    {_, interp} = Interpreter.run_macrostep(interp, "reset_all")
    assert Interpreter.active_local_leaves(interp) == ["R1_a", "R2_a"]
  end

  test "T07 internal read of H remembers prior exit, not current child" do
    xml = @stress_models["T07_internal_read_of_history"]
    {res, fsm, _} = Verifier.verify_model("T07", xml)
    assert Verifier.Result.ok?(res)

    smap = Map.new(fsm["states"], &{&1["state"], &1})
    step = fn st, ev -> Enum.find(smap[st]["transitions"], &(&1["input"] == ev))["target"] end

    s = fsm["initial"] |> step.("leave") |> step.("enter_a1") |> step.("step") |> step.("ret_internal")
    assert smap[s]["config"] == ["A/A1"]

    doc = Parser.parse(xml)
    interp = Interpreter.new(doc)
    {_, interp} = Interpreter.run_macrostep(interp, "leave")
    {_, interp} = Interpreter.run_macrostep(interp, "enter_a1")
    {_, interp} = Interpreter.run_macrostep(interp, "step")
    {_, interp} = Interpreter.run_macrostep(interp, "ret_internal")
    assert Interpreter.active_local_leaves(interp) == ["A1"]
  end

  test "T08 shared event fires both parallel regions simultaneously and matches Statifier" do
    xml = @stress_models["T08_shared_event_parallel"]
    {res, fsm, _} = Verifier.verify_model("T08", xml)
    assert Verifier.Result.ok?(res)

    smap = Map.new(fsm["states"], &{&1["state"], &1})
    t_shared = Enum.find(smap[fsm["initial"]]["transitions"], &(&1["input"] == "shared"))
    nxt = smap[t_shared["target"]]
    assert nxt["config"] == ["P/R1/R1_b", "P/R2/R2_b"]
    assert "assign x=x + 1" in t_shared["output"]
    assert "send r2.fired" in t_shared["output"]

    doc = Parser.parse(xml)
    interp = Interpreter.new(doc)
    {_, interp} = Interpreter.run_macrostep(interp, "shared")
    assert interp.data["x"] == 1
    assert Interpreter.active_local_leaves(interp) == ["R1_b", "R2_b"]

    {:ok, sc0} = StatifierOracle.init(xml)
    {:ok, sc1} = StatifierOracle.step(sc0, "shared")
    assert StatifierOracle.active_leaves(sc1) == MapSet.new(["R1_b", "R2_b"])
    assert StatifierOracle.datamodel(sc1)["x"] == 1
  end

  test "Statifier 1.9 differential cross-check passes step-by-step (leaves + datamodel) on supported synthetic corpus models (T01..T04, T06, T08..T11)" do
    synth_dir =
      Path.expand(
        "../../Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro/ablation/synth/models",
        __DIR__
      )

    supported =
      for prefix <- ~w(T01 T02 T03 T04 T06 T08 T09 T10 T11) do
        [path] = Path.wildcard(Path.join(synth_dir, "#{prefix}_*.scxml"))
        path
      end

    for path <- supported do
      xml = File.read!(path)
      doc = Parser.parse(xml)
      fsm = RSC.Compiler.compile(doc)
      walks = RSC.Algorithms.generate_random_walks(fsm, 20, 25, 42)
      {:ok, rep} = StatifierOracle.verify_traces(xml, doc, fsm, walks)
      assert rep.divergences == 0, "#{Path.basename(path)} Statifier mismatches: #{inspect(rep.errors)}"
      assert rep.steps == 500
    end
  end

  test "T09 Clock vs ClockAlarm has zero tag clashes" do
    xml = @stress_models["T09_prefix_tag_clash"]
    {res, fsm, _} = Verifier.verify_model("T09", xml)
    assert Verifier.Result.ok?(res)
    smap = Map.new(fsm["states"], &{&1["state"], &1})
    step = fn st, ev -> Enum.find(smap[st]["transitions"], &(&1["input"] == ev))["target"] end

    s_clock = step.(fsm["initial"], "to_clock")
    s_out_clock = step.(s_clock, "leave")
    s_alarm = step.(s_clock, "to_alarm")
    s_out_alarm = step.(s_alarm, "leave")
    assert s_out_clock != s_out_alarm
    assert smap[step.(s_out_clock, "return")]["config"] == ["Main/Clock"]
    assert smap[step.(s_out_alarm, "return")]["config"] == ["Main/ClockAlarm"]
  end

  test "T10 session history persists across parallel scope exit" do
    xml = @stress_models["T10_scope_left_session_history"]
    {res, fsm, _} = Verifier.verify_model("T10", xml)
    assert Verifier.Result.ok?(res)
    smap = Map.new(fsm["states"], &{&1["state"], &1})
    step = fn st, ev -> Enum.find(smap[st]["transitions"], &(&1["input"] == ev))["target"] end

    s =
      fsm["initial"]
      |> step.("next")
      |> step.("exit_outer")
      |> step.("reenter_default_other")
      |> step.("to_hist")

    assert smap[s]["config"] == ["Outer/R1/Sub/S2", "Outer/R2/R2_0"]

    doc = Parser.parse(xml)
    interp = Interpreter.new(doc)
    {_, interp} = Interpreter.run_macrostep(interp, "next")
    {_, interp} = Interpreter.run_macrostep(interp, "exit_outer")
    {_, interp} = Interpreter.run_macrostep(interp, "reenter_default_other")
    {_, interp} = Interpreter.run_macrostep(interp, "to_hist")
    assert Interpreter.active_local_leaves(interp) == ["S2", "R2_0"]
  end
end
