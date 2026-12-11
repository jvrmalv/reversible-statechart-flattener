defmodule RSC.CLI do
  @moduledoc """
  Command-line interface for `RSC`.
  """

  alias RSC.{Compiler, Decompiler, Verifier, Visualizer}

  def main(argv) do
    case argv do
      ["compile", input, output] ->
        fsm = Compiler.compile_file(input)
        output |> Path.dirname() |> File.mkdir_p!()
        File.write!(output, Jason.encode!(fsm, pretty: true))
        stats = fsm["schema"]["reachability_stats"]

        IO.puts(
          "Compiled #{input} -> #{output} (#{stats["reachable_states"]} states, #{stats["total_transitions"]} transitions)"
        )

      ["decompile", input, output] ->
        fsm = input |> File.read!() |> Jason.decode!()
        {xml, report} = Decompiler.decompile_to_xml(fsm)
        output |> Path.dirname() |> File.mkdir_p!()
        File.write!(output, xml)

        IO.puts(
          "Decompiled #{input} -> #{output} (valid=#{report.valid_cross_check}, states=#{report.states_recovered}, transitions=#{report.transitions_recovered})"
        )

      ["roundtrip", input] ->
        xml = File.read!(input)
        {res, _fsm, _rev} = Verifier.verify_model(Path.basename(input, ".scxml"), xml)

        IO.puts(
          "#{res.name}: ok=#{Verifier.Result.ok?(res)} states=#{res.states_count} trans=#{res.transitions_count} configs=#{res.unique_configs} ast_iso=#{res.ast_isomorphic} fsm_iso=#{res.fsm_isomorphic} diff_divs=#{res.differential_divergences}"
        )

      ["visualize", input, output] ->
        bundle = Visualizer.visualize_file(input, output)
        m = bundle["metrics"]

        IO.puts(
          "Visualized #{input} -> #{output} (#{m["states_count"]} states, #{m["transitions_count"]} transitions, mode=#{bundle["graph"]["mode"]})"
        )

      _ ->
        IO.puts("Usage: mix run -e 'RSC.CLI.main(System.argv())' -- <compile|decompile|roundtrip|visualize> ...")
    end
  end
end
