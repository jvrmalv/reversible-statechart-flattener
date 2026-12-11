defmodule RSC.RepoBenchmarksTest do
  use ExUnit.Case, async: true

  alias RSC.Verifier

  @repo_root Path.expand("../..", __DIR__)
  @orig_dir Path.join(@repo_root, "statechart_flattener/lib/original_scxml")
  @int_dir Path.join(@repo_root, "statechart_flattener/statechart_with_integrations")

  @benchmarks [
    {"M1_LightSwitch", Path.join(@orig_dir, "_01_LightSwitch.scxml")},
    {"M2_DimmableLightSwitch", Path.join(@orig_dir, "_02_DimmableLightSwitch.scxml")},
    {"M3_MotionLightSwitch", Path.join(@orig_dir, "_03_MotionLightSwitch.scxml")},
    {"M4_LightAndMotionSensing", Path.join(@orig_dir, "_04_LightAndMotionSensingLightSwitch.scxml")},
    {"M5_PresenceSimulation", Path.join(@orig_dir, "_05_PresenceSimulationLightSwitch.scxml")},
    {"M6_Elevator", Path.join(@int_dir, "Elevator.scxml")},
    {"M7_TrafficLightCtrl", Path.join(@int_dir, "TrafficLightCtrl.scxml")}
  ]

  test "all existing repository benchmarks M1..M7 verify losslessly with 0 divergences" do
    for {name, path} <- @benchmarks do
      xml = File.read!(path)
      {res, fsm, _rev_xml} = Verifier.verify_model(name, xml)
      assert Verifier.Result.ok?(res), "#{name} failed: #{inspect(res.errors)}"
      assert res.dangling_targets == 0
      assert res.null_inputs == 0
      assert res.nondeterministic_pairs == 0
      assert res.unreachable_states == 0
      assert res.differential_divergences == 0

      case name do
        "M2_DimmableLightSwitch" ->
          # Exact W3C LTS count (Off only exists with brightness=0 due to <onentry>!)
          assert res.states_count == 11

        "M3_MotionLightSwitch" ->
          # Exact W3C LTS count (Off/Still only with brightness=0; Motion only with brightness=10)
          assert res.states_count == 13

        "M6_Elevator" ->
          # Full multi-floor up/down movement is reachable via _event.data payload branching!
          cfgs = fsm["states"] |> Enum.map(& &1["config"]) |> MapSet.new()
          assert MapSet.member?(cfgs, ["main/Idle"])
          assert MapSet.member?(cfgs, ["main/Moving/MovingUp"])
          assert MapSet.member?(cfgs, ["main/Moving/MovingDown"])
          assert res.states_count > 3

        "M7_TrafficLightCtrl" ->
          # Deep history main.trafficlight.entry_0 ALSO works on toggle off/on!
          smap = Map.new(fsm["states"], &{&1["state"], &1})
          step = fn st, ev -> Enum.find(smap[st]["transitions"], &(&1["input"] == ev))["target"] end

          s_green =
            fsm["initial"]
            |> step.("toggle")
            |> step.("_auto")
            |> step.("Red_t_0_timeEvent_0")

          assert "main/main/trafficlight/normal/Green" in smap[s_green]["config"]
          s_back = s_green |> step.("toggle") |> step.("toggle")
          assert "main/main/trafficlight/normal/Green" in smap[s_back]["config"]

        _ ->
          :ok
      end
    end
  end
end
