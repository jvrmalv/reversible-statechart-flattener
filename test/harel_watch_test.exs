defmodule RSC.HarelWatchTest do
  use ExUnit.Case

  alias RSC.{Algorithms, Decompiler, Parser, UseCaseTranslator, Verifier}

  @repo_root Path.expand("../..", __DIR__)
  @watch_path Path.join(@repo_root, "statechart_flattener/harel_watch/watch.scxml")
  @watch_sub_path Path.join(@repo_root, "statechart_flattener/harel_watch/watch_subdiagrams.scxml")

  @tag timeout: 360_000
  test "Harel Citizen Quartz Multi-Alarm III Watch compiles all 64 configs, preserves all 3 histories, reverses losslessly, and replays translated use cases" do
    xml = File.read!(@watch_path)
    {res, fsm, rev_xml} = Verifier.verify_model("harel_watch", xml)

    assert Verifier.Result.ok?(res), "Watch failed: #{inspect(res.errors)}"
    assert res.dangling_targets == 0
    assert res.null_inputs == 0
    assert res.nondeterministic_pairs == 0
    assert res.unreachable_states == 0
    assert res.differential_divergences == 0
    assert res.ast_isomorphic == true
    assert res.fsm_isomorphic == true

    # Ensure NO raw XML is stored anywhere inside the RCT-FSM JSON
    json_str = Jason.encode!(fsm)
    refute String.contains?(json_str, "<scxml")
    refute String.contains?(json_str, "<state")

    # 1. All 64 control configurations are reachable, including all 16 Operation configs!
    cfgs = Algorithms.find_all_reachable_configs(fsm)
    assert MapSet.size(cfgs) == 64

    op_cfgs =
      cfgs
      |> Enum.filter(&Enum.any?(&1, fn s -> String.contains?(s, "Operation") end))

    assert length(op_cfgs) == 16

    for disp <- ["regular", "lap"],
        run <- ["count", "pause"],
        chime <- ["quiet", "beep"],
        light <- ["off", "on"] do
      expected_cfg = [
        "_root/modes/Regular/Stop_Watch/Operation/display/#{disp}",
        "_root/modes/Regular/Stop_Watch/Operation/run/#{run}",
        "_root/chime/#{chime}",
        "_root/light/#{light}"
      ]

      assert MapSet.member?(cfgs, expected_cfg),
             "Missing Operation config: #{inspect(expected_cfg)}"
    end

    # 2. Verify simultaneous multi-region button.light transition in flat FSM
    smap = Algorithms.index_fsm(fsm)

    tr_sw_start =
      Algorithms.bfs_waypoints(fsm, "watch_stopwatch_full_lifecycle", [
        fn s -> "_root/modes/Regular/Stop_Watch/Zero" in s["config"] and "_root/light/off" in s["config"] end,
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/regular" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"] and
            "_root/light/on" in s["config"]
        end,
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
        end,
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
        end,
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/regular" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
        end,
        fn s -> "_root/modes/Regular/Stop_Watch/Zero" in s["config"] end
      ])

    assert tr_sw_start != nil

    # 3. Verify Set Alarm 1 -> 36000 (01:00:00) via SetTime + shallow history time_set +
    #    Stopwatch (lap, pause) + Alarm fires at time=36000 + deep_entry restores (lap, pause)!
    tr_alarm_deep =
      Algorithms.bfs_waypoints(fsm, "watch_alarm1_and_deep_history_restore", [
        # Go to Alarm_1
        fn s -> "_root/modes/Regular/Alarm_1" in s["config"] end,
        # Enter SetTime
        fn s -> "_root/modes/SetTime/hr" in s["config"] end,
        # Navigate to sec and exit with time_set=36000 back to Alarm_1 via shallow history!
        fn s ->
          "_root/modes/Regular/Alarm_1" in s["config"] and s["data"]["alarm_1_time"] == 36000
        end,
        # Enable alarm 1
        fn s ->
          "_root/modes/Regular/Alarm_1" in s["config"] and
            s["data"]["alarm_1_enabled"] == true and
            s["data"]["alarm_1_time"] == 36000
        end,
        # Move to Stop_Watch -> start -> lap -> pause
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
        end,
        # Advance clock to 36000 so alarm fires
        fn s -> "_root/modes/Alarm/alarm_1_beeps" in s["config"] end,
        # Dismiss alarm via deep_entry -> MUST restore Operation(lap, pause)!
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/pause" in s["config"]
        end
      ])

    assert tr_alarm_deep != nil

    # 4. Verify Stop_Watch.entry_0 deep history across mode cycling
    tr_sw_hist =
      Algorithms.bfs_waypoints(fsm, "watch_stopwatch_deep_history_cycle", [
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
        end,
        fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end,
        fn s ->
          "_root/modes/Regular/Stop_Watch/Operation/display/lap" in s["config"] and
            "_root/modes/Regular/Stop_Watch/Operation/run/count" in s["config"]
        end
      ])

    assert tr_sw_hist != nil

    # 5. Verify hourly chime + timer return to quiet
    tr_chime =
      Algorithms.bfs_waypoints(fsm, "watch_hourly_chime", [
        fn s -> "_root/modes/Regular/Set_Chime" in s["config"] and s["data"]["chime_enabled"] == true end,
        fn s -> "_root/chime/beep" in s["config"] end,
        fn s -> "_root/chime/quiet" in s["config"] end
      ])

    assert tr_chime != nil

    # 6. Verify Date timeout and wait_set timeout
    tr_timers =
      Algorithms.bfs_waypoints(fsm, "watch_timeouts", [
        fn s -> "_root/modes/Regular/Clock/wait_set" in s["config"] end,
        fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end,
        fn s -> "_root/modes/Regular/Date" in s["config"] end,
        fn s -> "_root/modes/Regular/Clock/normal" in s["config"] end
      ])

    assert tr_timers != nil

    # 7. Translate ALL 5 flat FSM use cases and replay on BOTH original and reversed SCXML!
    orig_doc = Parser.parse(xml)
    rev_doc = Parser.parse(rev_xml)

    for tr <- [tr_sw_start, tr_alarm_deep, tr_sw_hist, tr_chime, tr_timers] do
      uc = UseCaseTranslator.translate_trace(fsm, tr)
      assert {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm), "Orig replay failed for #{tr.name}"
      assert {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, rev_doc, fsm), "Rev replay failed for #{tr.name}"
    end

    # Also verify Decompiler report has 100% recovery
    {_doc_dec, rep} = Decompiler.decompile(fsm)
    assert rep.valid_cross_check
    assert rep.histories_recovered == 3
    assert rep.parallels_recovered == 2
    assert map_size(smap) == res.states_count

    # 8. Regression test for copy-flow witness domain closure (time_set snapping fix)
    dm = RSC.Domains.analyze(orig_doc)
    assert dm.domains["time"] == [0, 1, 36_000]
    assert dm.domains["time_set"] == [0, 1, 36_000]
    assert dm.domains["alarm_1_time"] == [0, 1, 36_000]
    assert dm.domains["alarm_2_time"] == [0, 1, 36_000]

    for tr <- Algorithms.generate_random_walks(fsm, 60, 35, 42) do
      uc = UseCaseTranslator.translate_trace(fsm, tr)
      assert {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm),
             "Orig random walk #{tr.name} diverged"
      assert {:ok, _} = UseCaseTranslator.replay_on_scxml(uc, rev_doc, fsm),
             "Rev random walk #{tr.name} diverged"
    end
  end

  @tag timeout: 360_000
  test "watch_subdiagrams.scxml also compiles and reverses losslessly" do
    xml = File.read!(@watch_sub_path)
    {res, _fsm, _rev_xml} = Verifier.verify_model("watch_subdiagrams", xml)
    assert Verifier.Result.ok?(res), "watch_subdiagrams failed: #{inspect(res.errors)}"
    assert res.unique_configs == 64
    assert res.ast_isomorphic
    assert res.fsm_isomorphic
  end
end
