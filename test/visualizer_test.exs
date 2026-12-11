defmodule RSC.VisualizerTest do
  use ExUnit.Case, async: true

  alias RSC.{CLI, Visualizer}

  @project_root Path.expand("..", __DIR__)
  @repo_root Path.expand("../..", __DIR__)
  @ex05 Path.join(@project_root, "examples/05_nested_parallel_history.scxml")
  @ex01 Path.join(@project_root, "examples/01_hierarchy_oven.scxml")
  @watch_scxml Path.join(@repo_root, "statechart_flattener/harel_watch/watch.scxml")
  @watch_rev Path.join(@project_root, "benchmarks/outputs/watch_reversed.scxml")
  @watch_uc Path.join(@project_root, "benchmarks/outputs/watch_usecases.json")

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
