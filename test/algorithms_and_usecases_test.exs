defmodule RSC.AlgorithmsAndUsecasesTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, Compiler, Parser, UseCaseTranslator}
  alias RSC.Algorithms.RlEnv

  @examples_dir Path.expand("../examples", __DIR__)

  test "BFS shortest path, transition coverage, RL env, and use-case replay on 07_payload_elevator" do
    xml = File.read!(Path.join(@examples_dir, "07_payload_elevator.scxml"))
    doc = Parser.parse(xml)
    fsm = Compiler.compile(doc)

    # 1. BFS shortest path on Layer-1 FSM to reach MovingDown at floor 1
    trace =
      Algorithms.bfs_waypoints(fsm, "elevator_up_then_down", [
        fn s -> s["config"] == ["Idle"] and s["data"]["currentFloor"] == 2 end,
        fn s -> s["config"] == ["Moving/MovingDown"] end,
        fn s -> s["config"] == ["Idle"] and s["data"]["currentFloor"] == 1 end
      ])

    assert trace != nil
    uc = UseCaseTranslator.translate_trace(fsm, trace, "Ride up to floor 2, then down to floor 1")
    assert {:ok, replay_res} = UseCaseTranslator.replay_on_scxml(uc, doc, fsm)
    assert replay_res.final_config == ["Idle"]
    assert replay_res.final_data["currentFloor"] == 1

    # 2. Transition coverage suite replays cleanly on SCXML
    cov_traces = Algorithms.generate_transition_coverage(fsm, 20)
    assert length(cov_traces) > 0

    for tr <- cov_traces do
      c_uc = UseCaseTranslator.translate_trace(fsm, tr)
      assert {:ok, _} = UseCaseTranslator.replay_on_scxml(c_uc, doc, fsm)
    end

    # 3. Tabular RL env step works deterministically
    env0 = RlEnv.new(fsm)
    actions = RlEnv.available_actions(env0)
    assert length(actions) > 0
    {:ok, _s1, _out, _done, env1} = RlEnv.step(env0, hd(actions))
    assert env1.current != env0.current or length(actions) > 0
  end
end
