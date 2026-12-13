defmodule RSC.VisualizerTest do
  use ExUnit.Case, async: true

  alias RSC.{CLI, Visualizer}

  @project_root Path.expand("..", __DIR__)
  @repo_root Path.expand("../..", __DIR__)
  @ex01 Path.join(@project_root, "examples/01_hierarchy_oven.scxml")
  @ex04 Path.join(@project_root, "examples/04_parallel_broadcast.scxml")
  @ex05 Path.join(@project_root, "examples/05_nested_parallel_history.scxml")
  @ex06 Path.join(@project_root, "examples/06_entry_exit_if_timers.scxml")
  @ex09 Path.join(@project_root, "examples/09_final_and_raise.scxml")
  @watch_scxml Path.join(@repo_root, "statechart_flattener/harel_watch/watch.scxml")
  @watch_rev Path.join(@project_root, "benchmarks/outputs/watch_reversed.scxml")
  @watch_uc Path.join(@project_root, "benchmarks/outputs/watch_usecases.json")

  defp assert_flattening_invariants!(bundle) do
    demo = bundle["flattening_demo"]
    assert is_map(demo)
    stages = demo["stages"]
    assert length(stages) >= 2
    assert Enum.map(stages, & &1["step_num"]) == Enum.to_list(1..length(stages))

    Enum.each(stages, fn st ->
      unless st["use_model_graph"] do
        g = st["graph"]
        node_ids = MapSet.new(g["nodes"], & &1["id"])
        assert g["initial"] == nil or MapSet.member?(node_ids, g["initial"])

        Enum.each(g["edges"], fn e ->
          assert MapSet.member?(node_ids, e["source"]),
                 "Dangling source #{inspect(e["source"])} in stage #{st["id"]} of #{bundle["id"]}"

          assert MapSet.member?(node_ids, e["target"]),
                 "Dangling target #{inspect(e["target"])} in stage #{st["id"]} of #{bundle["id"]}"
        end)
      end
    end)

    mappings = demo["state_mappings"]
    hierarchy_nodes = bundle["hierarchy"]["nodes"]

    Enum.each(hierarchy_nodes, fn hn ->
      assert Map.has_key?(mappings, hn["qpath"]),
             "Missing state_mapping for #{hn["qpath"]} in #{bundle["id"]}"
    end)

    bfs_steps = demo["bfs_steps"]
    assert length(bfs_steps) >= 1
    assert hd(bfs_steps)["kind"] == "init"
    assert hd(bfs_steps)["current_id"] == bundle["graph"]["initial"]
  end

  defp extract_payload!(html) do
    [_, raw_json] =
      Regex.run(
        ~r/<script id="rsc-data" type="application\/json">\s*(.*?)\s*<\/script>/s,
        html
      )

    raw_json
    |> String.replace("<\\/", "</")
    |> String.replace("<\\!--", "<!--")
    |> Jason.decode!()
  end

  test "builds full-graph visualizer bundle and self-contained offline HTML for 05_nested_parallel_history" do
    bundle =
      Visualizer.build_bundle_from_file(@ex05,
        id: "05_nested_parallel_history",
        title: "05_nested_parallel_history",
        category: "Progressive Examples"
      )

    assert bundle["metrics"]["states_count"] == 22
    assert bundle["metrics"]["transitions_count"] == 43
    assert bundle["metrics"]["ast_isomorphic"] == true
    assert bundle["metrics"]["fsm_isomorphic"] == true
    assert bundle["metrics"]["diff_divergences"] == 0
    assert bundle["graph"]["mode"] == "full"
    assert length(bundle["graph"]["nodes"]) == 22
    assert length(bundle["graph"]["edges"]) == 43
    assert bundle["schema_summary"]["zero_raw_xml"] == true
    assert length(bundle["use_cases"]) >= 1

    html = Visualizer.render_html(bundle)
    assert String.starts_with?(String.trim_leading(html), "<!DOCTYPE html>")
    refute html =~ "<script src="
    refute html =~ "<link rel=\"stylesheet\" href="

    payload = extract_payload!(html)
    assert payload["format"] == "rsc-visualizer-v1"
    assert length(payload["models"]) == 1
    [m] = payload["models"]
    assert m["id"] == "05_nested_parallel_history"
    assert length(m["liveness"]) == 7

    assert_flattening_invariants!(bundle)
    demo = bundle["flattening_demo"]
    assert demo["features_present"]["compound"] == true
    assert demo["features_present"]["parallel"] == true
    assert demo["features_present"]["history"] == true
    stage_ids = Enum.map(demo["stages"], & &1["id"])
    assert "ast_scoping" in stage_ids
    assert "hierarchy_or" in stage_ids
    assert "parallel_and" in stage_ids
    assert "history_liveness" in stage_ids
    assert "final_rct_fsm" in stage_ids
    assert is_integer(demo["feature_counts"]["without_liveness_states"])
    assert demo["feature_counts"]["without_liveness_states"] >= 22
    assert Map.has_key?(demo["state_mappings"], "Normal/H_normal")
    assert Map.has_key?(demo["state_mappings"], "Normal/Stopwatch/H_sw")
  end

  test "flattening_demo adapts stages accurately across oven, parallel broadcast, timers, and final/raise models" do
    b01 = Visualizer.build_bundle_from_file(@ex01, id: "01_hierarchy_oven", verify: false)
    assert_flattening_invariants!(b01)
    d01 = b01["flattening_demo"]
    assert d01["features_present"]["compound"] == true
    assert d01["features_present"]["parallel"] == false
    assert d01["features_present"]["history"] == false
    assert Enum.map(d01["stages"], & &1["id"]) == ["ast_scoping", "hierarchy_or", "final_rct_fsm"]
    or_stage = Enum.find(d01["stages"], &(&1["id"] == "hierarchy_or"))
    assert Enum.any?(or_stage["graph"]["edges"], &(&1["origin"] == "pushed_down"))
    assert Enum.any?(or_stage["transformations"], &(&1["kind"] == "or_pushdown"))

    b04 = Visualizer.build_bundle_from_file(@ex04, id: "04_parallel_broadcast", verify: false)
    assert_flattening_invariants!(b04)
    d04 = b04["flattening_demo"]
    assert d04["features_present"]["parallel"] == true
    assert d04["features_present"]["datamodel_guards"] == true
    par_stage = Enum.find(d04["stages"], &(&1["id"] == "parallel_and"))
    assert Enum.any?(par_stage["graph"]["edges"], &(&1["origin"] == "broadcast"))

    b06 = Visualizer.build_bundle_from_file(@ex06, id: "06_entry_exit_if_timers", verify: false)
    assert_flattening_invariants!(b06)
    d06 = b06["flattening_demo"]
    assert d06["features_present"]["datamodel_guards"] == true
    assert d06["features_present"]["special_events"] == true
    assert "datamodel_guards" in Enum.map(d06["stages"], & &1["id"])
    final_06 = List.last(d06["stages"])
    assert "timer" in (final_06["special_edge_kinds"] || [])

    b09 = Visualizer.build_bundle_from_file(@ex09, id: "09_final_and_raise", verify: false)
    assert_flattening_invariants!(b09)
    d09 = b09["flattening_demo"]
    assert d09["features_present"]["special_events"] == true
    assert d09["state_mappings"]["Workflow/Done"]["structural_role"] == "final_leaf"
    final_09 = List.last(d09["stages"])
    assert "internal" in (final_09["special_edge_kinds"] || [])
  end

  test "builds Harel Citizen Quartz Watch quotient bundle with all 64 configs and 5 flagship use cases" do
    bundle = Visualizer.build_watch_bundle(@watch_scxml, @watch_rev, @watch_uc)

    assert bundle["is_watch"] == true
    assert bundle["metrics"]["states_count"] == 112_620
    assert bundle["metrics"]["transitions_count"] == 828_198
    assert bundle["metrics"]["unique_configs"] == 64
    assert bundle["graph"]["mode"] == "quotient"
    assert length(bundle["graph"]["nodes"]) == 64
    assert length(bundle["graph"]["edges"]) >= 64
    assert length(bundle["use_cases"]) == 5
    assert bundle["schema_summary"]["zero_raw_xml"] == true

    html = Visualizer.render_html(bundle)
    payload = extract_payload!(html)
    assert [m] = payload["models"]
    assert m["id"] == "M8_HarelWatch"
    assert length(m["use_cases"]) == 5

    assert_flattening_invariants!(bundle)
    demo = bundle["flattening_demo"]
    assert length(demo["stages"]) == 6
    assert demo["feature_counts"]["unique_configs"] == 64
    assert demo["feature_counts"]["final_states_count"] == 112_620
  end

  test "rendered HTML satisfies DOM safety invariants and valid getElementById wiring" do
    bundle = Visualizer.build_bundle_from_file(@ex01, id: "01_hierarchy_oven", verify: false)
    html = Visualizer.render_html(bundle)

    # Security / XSS invariants
    refute html =~ ~r/\binnerHTML\b/
    refute html =~ ~r/\bouterHTML\b/
    refute html =~ ~r/\binsertAdjacentHTML\b/
    refute html =~ ~r/\bdocument\.write\b/
    refute html =~ ~r/\beval\(/
    refute html =~ ~r/\balert\(/
    refute html =~ ~r/\bconfirm\(/
    refute html =~ ~r/\bprompt\(/
    refute html =~ "<script src="
    refute html =~ "<link rel=\"stylesheet\" href="

    # Every getElementById(...) in the inline script must correspond to an id="..." in the HTML markup
    [_, script_body] = Regex.run(~r/<script>\s*(.*)\s*<\/script>/s, html)

    referenced_ids =
      Regex.scan(~r/document\.getElementById\("([^"]+)"\)/, script_body)
      |> Enum.map(fn [_, id] -> id end)
      |> Enum.uniq()

    assert length(referenced_ids) > 20

    Enum.each(referenced_ids, fn id ->
      assert html =~ ~r/id="#{Regex.escape(id)}"/,
             "document.getElementById(#{inspect(id)}) has no matching element in HTML"
    end)
  end

  test "CLI visualize command emits standalone HTML file" do
    tmp_dir = Path.join(System.tmp_dir!(), "rsc_vis_test_#{System.unique_integer([:positive])}")
    out_path = Path.join(tmp_dir, "oven.html")

    on_exit(fn -> File.rm_rf!(tmp_dir) end)

    CLI.main(["visualize", @ex01, out_path])
    assert File.exists?(out_path)
    html = File.read!(out_path)
    payload = extract_payload!(html)
    assert [m] = payload["models"]
    assert m["id"] == "01_hierarchy_oven"
    assert m["metrics"]["states_count"] == 4
  end
end
