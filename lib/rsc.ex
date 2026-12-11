defmodule RSC do
  @moduledoc """
  Public facade for the Reversible Canonical Traversable Statechart-to-FSM Compiler.
  """

  alias RSC.{Algorithms, Compiler, Decompiler, Interpreter, Parser, Serializer, UseCaseTranslator, Verifier, Visualizer}

  defdelegate parse(xml_text), to: Parser
  defdelegate parse_file(path), to: Parser
  defdelegate serialize(doc), to: Serializer
  defdelegate compile(xml_or_doc, opts \\ %Compiler.Options{}), to: Compiler
  defdelegate compile_file(path, opts \\ %Compiler.Options{}), to: Compiler
  defdelegate decompile(fsm), to: Decompiler
  defdelegate decompile_to_xml(fsm), to: Decompiler
  defdelegate verify_model(name, xml_text, opts \\ %Compiler.Options{}, n_walks \\ 12, walk_steps \\ 25),
    to: Verifier

  defdelegate translate_trace(fsm, trace, description \\ ""), to: UseCaseTranslator
  defdelegate replay_on_scxml(usecase, doc, fsm \\ nil), to: UseCaseTranslator

  def new_interpreter(doc), do: Interpreter.new(doc)
  def bfs_shortest_path(fsm, pred, opts \\ []), do: Algorithms.bfs_shortest_path(fsm, pred, opts)
  defdelegate visualize_file(scxml_path, output_path, opts \\ []), to: Visualizer
end
