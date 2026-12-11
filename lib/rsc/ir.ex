defmodule RSC.IR do
  @moduledoc """
  Lossless Intermediate Representation (IR) for W3C SCXML statecharts.

  Built by enriching `Statifier.parse/2` structs with structural preservation
  metadata (exact child order, multiple `<onentry>`/`<onexit>` blocks,
  `<cancel>`, `<donedata>`, `<initial>` style, and anonymous `<parallel>` tags),
  plus precomputed ancestry/descendant caches for O(1) BFS traversal.
  """

  defmodule DataDecl do
    @moduledoc false
    defstruct [:id, :expr]
    @type t :: %__MODULE__{id: String.t(), expr: String.t() | nil}

    def canonical(%__MODULE__{id: id, expr: expr}), do: {:data, id, expr}
  end

  defmodule InitialDecl do
    @moduledoc false
    defstruct style: :implicit,
              raw_targets: [],
              resolved_targets: [],
              trans_type: nil,
              actions: []

    @type t :: %__MODULE__{
            style: :element | :attr | :implicit,
            raw_targets: [String.t()],
            resolved_targets: [String.t()],
            trans_type: String.t() | nil,
            actions: [RSC.IR.stmt()]
          }

    def canonical(%__MODULE__{} = init) do
      {:initial, init.style, init.resolved_targets, init.trans_type,
       Enum.map(init.actions, &RSC.IR.canonical_stmt/1)}
    end
  end

  defmodule TransitionDecl do
    @moduledoc false
    defstruct [
      :trans_id,
      :source_qpath,
      :doc_order,
      :child_index,
      :event,
      :cond,
      raw_targets: [],
      resolved_targets: [],
      trans_type: nil,
      actions: []
    ]

    @type t :: %__MODULE__{
            trans_id: String.t(),
            source_qpath: String.t(),
            doc_order: integer(),
            child_index: integer(),
            event: String.t() | nil,
            cond: String.t() | nil,
            raw_targets: [String.t()],
            resolved_targets: [String.t()],
            trans_type: String.t() | nil,
            actions: [RSC.IR.stmt()]
          }

    def canonical(%__MODULE__{} = t) do
      {:transition, t.source_qpath, t.event, t.cond, t.resolved_targets, t.trans_type,
       Enum.map(t.actions, &RSC.IR.canonical_stmt/1)}
    end
  end

  defmodule StateNode do
    @moduledoc false
    defstruct [
      :qpath,
      :local_id,
      :anonymous,
      :kind,
      :history_type,
      :parent_qpath,
      :doc_order,
      child_order: [],
      initial_decl: nil,
      onentry_blocks: [],
      onexit_blocks: [],
      transitions: [],
      children: [],
      donedata_expr: nil
    ]

    @type t :: %__MODULE__{
            qpath: String.t(),
            local_id: String.t(),
            anonymous: boolean(),
            kind: :state | :parallel | :history | :final,
            history_type: :shallow | :deep | nil,
            parent_qpath: String.t() | nil,
            doc_order: integer(),
            child_order: [String.t()],
            initial_decl: InitialDecl.t() | nil,
            onentry_blocks: [[RSC.IR.stmt()]],
            onexit_blocks: [[RSC.IR.stmt()]],
            transitions: [TransitionDecl.t()],
            children: [String.t()],
            donedata_expr: String.t() | nil
          }

    def canonical(%__MODULE__{} = n, all_nodes) do
      {:node, n.qpath, n.local_id, n.anonymous, n.kind, n.history_type,
       if(n.initial_decl, do: InitialDecl.canonical(n.initial_decl), else: nil),
       Enum.map(n.onentry_blocks, fn blk -> Enum.map(blk, &RSC.IR.canonical_stmt/1) end),
       Enum.map(n.onexit_blocks, fn blk -> Enum.map(blk, &RSC.IR.canonical_stmt/1) end),
       Enum.map(n.transitions, &TransitionDecl.canonical/1),
       Enum.map(n.children, fn c -> canonical(Map.fetch!(all_nodes, c), all_nodes) end),
       n.donedata_expr}
    end
  end

  defmodule Doc do
    @moduledoc false
    defstruct [
      :name,
      version: "1.0",
      datamodel_lang: nil,
      xmlns: "http://www.w3.org/2005/07/scxml",
      initial_attr: nil,
      initial_resolved: [],
      datamodel: [],
      root_children: [],
      nodes: %{},
      transitions: %{},
      root_script: nil,
      # Precomputed lookup caches for fast semantics & BFS
      ancestors_map: %{},
      descendants_map: %{},
      non_hist_children_map: %{},
      atomic_set: MapSet.new()
    ]

    @type t :: %__MODULE__{
            name: String.t() | nil,
            version: String.t(),
            datamodel_lang: String.t() | nil,
            xmlns: String.t(),
            initial_attr: String.t() | nil,
            initial_resolved: [String.t()],
            datamodel: [DataDecl.t()],
            root_children: [String.t()],
            nodes: %{String.t() => StateNode.t()},
            transitions: %{String.t() => TransitionDecl.t()},
            root_script: String.t() | nil,
            ancestors_map: %{String.t() => [String.t()]},
            descendants_map: %{String.t() => MapSet.t(String.t())},
            non_hist_children_map: %{String.t() => [String.t()]},
            atomic_set: MapSet.t(String.t())
          }
  end

  @type stmt ::
          {:assign, String.t(), String.t()}
          | {:if, [{String.t() | nil, [stmt()]}]}
          | {:send, map()}
          | {:cancel, String.t()}
          | {:raise, String.t()}
          | {:log, String.t() | nil, String.t() | nil}
          | {:script, String.t()}

  @spec canonical_stmt(stmt()) :: tuple()
  def canonical_stmt({:assign, loc, expr}), do: {:assign, loc, expr}

  def canonical_stmt({:if, branches}) do
    {:if, Enum.map(branches, fn {c, body} -> {c, Enum.map(body, &canonical_stmt/1)} end)}
  end

  def canonical_stmt({:send, m}) do
    {:send, m[:event], m[:eventexpr], m[:delay], m[:delayexpr], m[:sendid], m[:target],
     m[:type], m[:content_expr], m[:content_text]}
  end

  def canonical_stmt({:cancel, sendid}), do: {:cancel, sendid}
  def canonical_stmt({:raise, event}), do: {:raise, event}
  def canonical_stmt({:log, label, expr}), do: {:log, label, expr}
  def canonical_stmt({:script, code}), do: {:script, String.trim(code)}

  @spec canonical_ast(Doc.t()) :: tuple()
  def canonical_ast(%Doc{} = doc) do
    {:scxml, doc.name, doc.version, doc.datamodel_lang, doc.initial_resolved,
     Enum.map(doc.datamodel, &DataDecl.canonical/1),
     if(doc.root_script, do: String.trim(doc.root_script), else: nil),
     Enum.map(doc.root_children, fn c -> StateNode.canonical(Map.fetch!(doc.nodes, c), doc.nodes) end)}
  end

  @spec build_caches(Doc.t()) :: Doc.t()
  def build_caches(%Doc{nodes: nodes} = doc) do
    ancestors_map =
      Map.new(nodes, fn {qp, _} ->
        {qp, compute_ancestors(qp, nodes)}
      end)

    descendants_map =
      Map.new(nodes, fn {qp, _} ->
        {qp, compute_descendants(qp, nodes)}
      end)

    non_hist_children_map =
      Map.new(nodes, fn {qp, node} ->
        {qp, Enum.filter(node.children, fn c -> Map.fetch!(nodes, c).kind != :history end)}
      end)

    atomic_set =
      nodes
      |> Enum.filter(fn {qp, node} ->
        case node.kind do
          :final -> true
          :parallel -> false
          :history -> false
          :state -> Map.fetch!(non_hist_children_map, qp) == []
        end
      end)
      |> Enum.map(fn {qp, _} -> qp end)
      |> MapSet.new()

    %{
      doc
      | ancestors_map: ancestors_map,
        descendants_map: descendants_map,
        non_hist_children_map: non_hist_children_map,
        atomic_set: atomic_set
    }
  end

  defp compute_ancestors(nil, _nodes), do: []

  defp compute_ancestors(qp, nodes) do
    node = Map.fetch!(nodes, qp)
    [qp | compute_ancestors(node.parent_qpath, nodes)]
  end

  defp compute_descendants(qp, nodes) do
    node = Map.fetch!(nodes, qp)

    Enum.reduce(node.children, MapSet.new(), fn c, acc ->
      acc
      |> MapSet.put(c)
      |> MapSet.union(compute_descendants(c, nodes))
    end)
  end

  @spec ancestors_of(Doc.t(), String.t()) :: [String.t()]
  def ancestors_of(%Doc{ancestors_map: m}, qp), do: Map.fetch!(m, qp)

  @spec is_descendant?(Doc.t(), String.t(), String.t()) :: boolean()
  def is_descendant?(%Doc{descendants_map: m}, child_qp, ancestor_qp) do
    MapSet.member?(Map.fetch!(m, ancestor_qp), child_qp)
  end

  @spec is_atomic?(Doc.t(), String.t()) :: boolean()
  def is_atomic?(%Doc{atomic_set: s}, qp), do: MapSet.member?(s, qp)

  @spec non_history_children(Doc.t(), String.t()) :: [String.t()]
  def non_history_children(%Doc{non_hist_children_map: m}, qp), do: Map.fetch!(m, qp)

  @spec is_compound?(Doc.t(), String.t()) :: boolean()
  def is_compound?(%Doc{nodes: nodes} = doc, qp) do
    Map.fetch!(nodes, qp).kind == :state and non_history_children(doc, qp) != []
  end
end
