defmodule RSC.CLI do
  @moduledoc """
  Command-line interface for `RSC`.
  """

  alias RSC.{Compiler, Decompiler, Parser, Verifier, Visualizer}
  alias RSC.Compiler.Options

  def main(argv) do
    {flags, args} = Enum.split_with(argv, &String.starts_with?(&1, "--"))

    case args do
      ["compile", input, output] ->
        use_liveness = "--no-liveness" not in flags
        include_ir_schema = "--no-schema" not in flags
        opts = %Options{use_liveness: use_liveness, include_ir_schema: include_ir_schema}
        fsm = Compiler.compile_file(input, opts)
        output |> Path.dirname() |> File.mkdir_p!()
        File.write!(output, Jason.encode!(fsm, pretty: true))
        {states_cnt, trans_cnt} = fsm_counts(fsm)

        IO.puts(
          "Compiled #{input} -> #{output} (liveness=#{use_liveness}, #{states_cnt} states, #{trans_cnt} transitions)"
        )

      ["ablate", input] ->
        doc = Parser.parse_file(input)
        fsm_on = Compiler.compile(doc, %Options{use_liveness: true, include_ir_schema: false})
        fsm_off = Compiler.compile(doc, %Options{use_liveness: false, include_ir_schema: false})
        {s_on, t_on} = fsm_counts(fsm_on)
        {s_off, t_off} = fsm_counts(fsm_off)
        ratio = if s_on > 0, do: Float.round(s_off / s_on, 2), else: 0.0

        IO.puts(
          "#{input}: with_liveness=#{s_on} states (#{t_on} transitions), without_liveness=#{s_off} states (#{t_off} transitions), ratio=#{ratio}x"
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
        IO.puts(
          "Usage: mix run -e 'RSC.CLI.main(System.argv())' -- <compile [--no-liveness] [--no-schema]|ablate|decompile|roundtrip|visualize> ..."
        )
    end
  end

  defp fsm_counts(fsm) do
    states = fsm["states"]
    trans = Enum.reduce(states, 0, fn st, acc -> acc + length(st["transitions"]) end)
    {length(states), trans}
  end
end
