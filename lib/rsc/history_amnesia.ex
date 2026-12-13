defmodule RSC.HistoryAmnesia do
  @moduledoc """
  History-amnesia IR baseline transformation.

  Replaces every reference to a `:history` pseudo-state in transition
  `resolved_targets`, node `initial_decl.resolved_targets`, and
  `doc.initial_resolved` with that history node's default transition target(s)
  (or the first non-history child of its parent if the history node has no
  outgoing default transition), leaving all states, actions, guards, and
  transitions otherwise identical.
  """

  alias RSC.IR
  alias RSC.IR.{Doc, InitialDecl, StateNode, TransitionDecl}

  @spec apply(Doc.t()) :: Doc.t()
  def apply(%Doc{} = doc) do
    new_initial_resolved = resolve_targets(doc.initial_resolved, doc, MapSet.new())

    {new_nodes, new_transitions} =
      Enum.reduce(doc.nodes, {%{}, %{}}, fn {qp, %StateNode{} = node}, {n_acc, t_acc} ->
        new_init_decl =
          case node.initial_decl do
            %InitialDecl{} = init_d ->
              %{init_d | resolved_targets: resolve_targets(init_d.resolved_targets, doc, MapSet.new())}

            nil ->
              nil
          end

        updated_ts =
          Enum.map(node.transitions, fn %TransitionDecl{} = t ->
            %{t | resolved_targets: resolve_targets(t.resolved_targets, doc, MapSet.new())}
          end)

        updated_node = %{node | initial_decl: new_init_decl, transitions: updated_ts}
        n_acc2 = Map.put(n_acc, qp, updated_node)
        t_acc2 = Enum.reduce(updated_ts, t_acc, fn t, m -> Map.put(m, t.trans_id, t) end)
        {n_acc2, t_acc2}
      end)

    %{
      doc
      | initial_resolved: new_initial_resolved,
        nodes: new_nodes,
        transitions: new_transitions
    }
  end

  defp resolve_targets(targets, doc, visited) do
    targets
    |> Enum.flat_map(&resolve_one(&1, doc, visited))
    |> Enum.uniq()
  end

  defp resolve_one(qp, doc, visited) do
    node = Map.fetch!(doc.nodes, qp)

    if node.kind == :history do
      if MapSet.member?(visited, qp) do
        []
      else
        visited2 = MapSet.put(visited, qp)

        replacement =
          case node.transitions do
            [def_t | _] when def_t.resolved_targets != [] ->
              def_t.resolved_targets

            _ ->
              case node.parent_qpath && IR.non_history_children(doc, node.parent_qpath) do
                [first | _] -> [first]
                _ -> []
              end
          end

        resolve_targets(replacement, doc, visited2)
      end
    else
      [qp]
    end
  end
end
