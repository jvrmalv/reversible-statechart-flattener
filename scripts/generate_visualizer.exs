alias RSC.Visualizer

t0 = System.monotonic_time(:millisecond)

repo_root = Path.expand("../..", __DIR__)
project_root = Path.expand("..", __DIR__)
examples_dir = Path.join(project_root, "examples")
out_dir = Path.join(project_root, "benchmarks/outputs")
out_html = Path.join(out_dir, "visualizer.html")

orig_dir = Path.join(repo_root, "statechart_flattener/lib/original_scxml")
int_dir = Path.join(repo_root, "statechart_flattener/statechart_with_integrations")
watch_dir = Path.join(repo_root, "statechart_flattener/harel_watch")

example_descriptions = %{
  "01_hierarchy_oven" => "Composite states, initial transitions, and semantic onentry/onexit ordering",
  "02_guarded_dimmer" => "Datamodel variables, guard partitioning, and deterministic witness projection",
  "03_shallow_deep_history" => "Shallow (H) vs deep (H*) history memory registers across exits and re-entries",
  "04_parallel_broadcast" => "Orthogonal <parallel> regions with joint transitions and event broadcasting",
  "05_nested_parallel_history" => "Nested <parallel> inside composite state with multiple interdependent histories",
  "06_entry_exit_if_timers" => "Conditional <if>/<elseif>/<else> blocks, scheduled delayed <send>, and <cancel>",
  "07_payload_elevator" => "Event payload constraints (_event.data) and dynamic guard-bound floor states",
  "08_history_edge_cases" => "History default fallbacks and exact backward-fixpoint history liveness pruning",
  "09_final_and_raise" => "<final> states, <donedata>, done.state.* events, and internal <raise> queue"
}

IO.puts("=== RSC Interactive Conversion Visualizer Generator ===")

example_bundles =
  examples_dir
  |> Path.join("*.scxml")
  |> Path.wildcard()
  |> Enum.sort()
  |> Enum.map(fn path ->
    id = Path.basename(path, ".scxml")
    IO.puts("Building bundle: #{id}")

    Visualizer.build_bundle_from_file(path,
      id: id,
      title: id,
      category: "Progressive Examples",
      description: Map.get(example_descriptions, id, "Progressive RSC example")
    )
  end)

benchmark_specs = [
  {"M2_DimmableLightSwitch", Path.join(orig_dir, "_02_DimmableLightSwitch.scxml"),
   "Dimmer control with variable guards and cycle/value updates"},
  {"M6_Elevator", Path.join(int_dir, "Elevator.scxml"),
   "Door/cab control with guarded floors and timers"},
  {"M7_TrafficLightCtrl", Path.join(int_dir, "TrafficLightCtrl.scxml"),
   "Parallel intersection traffic light controller with cross-region synchronization"}
]

benchmark_bundles =
  Enum.map(benchmark_specs, fn {id, path, desc} ->
    IO.puts("Building bundle: #{id}")

    Visualizer.build_bundle_from_file(path,
      id: id,
      title: id,
      category: "Repository Benchmarks",
      description: desc
    )
  end)

IO.puts("Building flagship bundle: M8_HarelWatch (64-config Control Quotient + 5 verified use cases)")

watch_bundle =
  Visualizer.build_watch_bundle(
    Path.join(watch_dir, "watch.scxml"),
    Path.join(out_dir, "watch_reversed.scxml"),
    Path.join(out_dir, "watch_usecases.json")
  )

all_bundles = [watch_bundle] ++ example_bundles ++ benchmark_bundles
:ok = Visualizer.write_html(all_bundles, out_html)

elapsed = System.monotonic_time(:millisecond) - t0
bytes = File.stat!(out_html).size

IO.puts(
  "Generated #{out_html} (#{length(all_bundles)} models, #{Float.round(bytes / 1024, 1)} KB) in #{elapsed} ms"
)
