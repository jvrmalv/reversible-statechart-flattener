defmodule RSC.Decompiler do
  @moduledoc """
  SCXML IR-sidecar serializer/decompiler: when the optional IR sidecar
  (`schema.hierarchy`, `schema.transition_catalog`, `schema.document`,
  `schema.datamodel`) is emitted, cross-validates the Layer-1 flat FSM against
  that IR sidecar, reconstructs `%RSC.IR.Doc{}`, and serializes back to W3C SCXML.
  (This reconstructs the SCXML from the serialized IR sidecar rather than
  inverting flattening from the flat transition table alone.)
  """

  alias RSC.{IR, Serializer}
  alias RSC.IR.{DataDecl, Doc, InitialDecl, StateNode, TransitionDecl}

  defmodule Report do
    @moduledoc false
    defstruct [
      :valid_cross_check,
      :states_recovered,
      :parallels_recovered,
      :histories_recovered,
      :transitions_recovered,
      :witnessed_transitions,
      :unwitnessed_transitions,
      :witnessed_configs,
      errors: []
    ]
  end

  @spec decompile(map()) :: {Doc.t(), Report.t()}
  def decompile(%{"format" => "rct-fsm-v1", "schema" => schema} = fsm) do
    doc_meta = Map.fetch!(schema, "document")

    transitions =
      Map.new(Map.fetch!(schema, "transition_catalog"), fn t_obj ->
        t = %TransitionDecl{
          trans_id: t_obj["trans_id"],
          source_qpath: t_obj["source_qpath"],
          doc_order: t_obj["doc_order"],
          child_index: t_obj["child_index"],
          event: t_obj["event"],
          cond: t_obj["cond"],
          raw_targets: t_obj["raw_targets"] || [],
          resolved_targets: t_obj["resolved_targets"] || [],
          trans_type: t_obj["trans_type"],
          actions: Enum.map(t_obj["actions"] || [], &deserialize_stmt_ir/1)
        }

        {t.trans_id, t}
      end)

    nodes =
      Map.new(Map.fetch!(schema, "hierarchy"), fn h_obj ->
        init_decl =
          case h_obj["initial"] do
            nil ->
              nil

            init_raw ->
              %InitialDecl{
                style: String.to_existing_atom(init_raw["style"]),
                raw_targets: init_raw["raw_targets"] || [],
                resolved_targets: init_raw["resolved_targets"] || [],
                trans_type: init_raw["trans_type"],
                actions: Enum.map(init_raw["actions"] || [], &deserialize_stmt_ir/1)
              }
          end

        node_transitions = Enum.map(h_obj["transition_ids"] || [], &Map.fetch!(transitions, &1))

        node = %StateNode{
          qpath: h_obj["qpath"],
          local_id: h_obj["local_id"],
          anonymous: h_obj["anonymous"],
          kind: String.to_existing_atom(h_obj["kind"]),
          history_type:
            if(h_obj["history_type"],
              do: String.to_existing_atom(h_obj["history_type"]),
              else: nil
            ),
          parent_qpath: h_obj["parent_qpath"],
          doc_order: h_obj["doc_order"],
          child_order: h_obj["child_order"] || [],
          initial_decl: init_decl,
          onentry_blocks:
            Enum.map(h_obj["onentry_blocks"] || [], fn blk ->
              Enum.map(blk, &deserialize_stmt_ir/1)
            end),
          onexit_blocks:
            Enum.map(h_obj["onexit_blocks"] || [], fn blk ->
              Enum.map(blk, &deserialize_stmt_ir/1)
            end),
          transitions: node_transitions,
          children: h_obj["children"] || [],
          donedata_expr: h_obj["donedata_expr"]
        }

        {node.qpath, node}
      end)

    # Cross-validate Layer-1 flat FSM states & fired transitions against reconstructed schema
    state_ids = MapSet.new(fsm["states"], & &1["state"])

    errs =
      if MapSet.member?(state_ids, fsm["initial"]),
        do: [],
        else: ["Initial state #{inspect(fsm["initial"])} missing from FSM states"]

    {errs, witnessed_tids, witnessed_cfgs} =
      Enum.reduce(fsm["states"], {errs, MapSet.new(), MapSet.new()}, fn s, {e_acc, wt, wc} ->
        cfg = s["config"] || []
        wc2 = MapSet.put(wc, cfg)

        e_acc2 =
          Enum.reduce(cfg, e_acc, fn leaf, ea ->
            if Map.has_key?(nodes, leaf),
              do: ea,
              else: ["FSM state config references unknown node #{inspect(leaf)}" | ea]
          end)

        Enum.reduce(s["transitions"], {e_acc2, wt, wc2}, fn tr, {ea, wta, wca} ->
          ea2 =
            if MapSet.member?(state_ids, tr["target"]),
              do: ea,
              else: ["Dangling target #{inspect(tr["target"])}" | ea]

          Enum.reduce(tr["fired"] || [], {ea2, wta, wca}, fn tid, {eb, wtb, wcb} ->
            if Map.has_key?(transitions, tid),
              do: {eb, MapSet.put(wtb, tid), wcb},
              else: {["Unknown source trans_id #{inspect(tid)}" | eb], wtb, wcb}
          end)
        end)
      end)

    datamodel = Enum.map(schema["datamodel"], &%DataDecl{id: &1["id"], expr: &1["expr"]})

    doc =
      %Doc{
        name: doc_meta["name"],
        version: doc_meta["version"] || "1.0",
        datamodel_lang: doc_meta["datamodel_lang"],
        xmlns: doc_meta["xmlns"] || "http://www.w3.org/2005/07/scxml",
        initial_attr: doc_meta["initial_attr"],
        initial_resolved: doc_meta["initial_resolved"] || [],
        datamodel: datamodel,
        root_children: doc_meta["root_children"] || [],
        nodes: nodes,
        transitions: transitions,
        root_script: doc_meta["root_script"]
      }
      |> IR.build_caches()

    unwitnessed =
      transitions
      |> Map.keys()
      |> MapSet.new()
      |> MapSet.difference(witnessed_tids)
      |> MapSet.to_list()
      |> Enum.sort()

    report = %Report{
      valid_cross_check: errs == [],
      states_recovered: Enum.count(Map.values(nodes), &(&1.kind in [:state, :final])),
      parallels_recovered: Enum.count(Map.values(nodes), &(&1.kind == :parallel)),
      histories_recovered: Enum.count(Map.values(nodes), &(&1.kind == :history)),
      transitions_recovered: map_size(transitions),
      witnessed_transitions: MapSet.size(witnessed_tids),
      unwitnessed_transitions: unwitnessed,
      witnessed_configs: MapSet.size(witnessed_cfgs),
      errors: Enum.reverse(errs)
    }

    {doc, report}
  end

  def decompile(_other), do: raise(ArgumentError, "FSM must be in rct-fsm-v1 format with schema")

  @spec decompile_to_xml(map()) :: {String.t(), Report.t()}
  def decompile_to_xml(fsm) do
    {doc, report} = decompile(fsm)
    {Serializer.serialize(doc), report}
  end

  defp deserialize_stmt_ir(%{"op" => "assign", "location" => loc, "expr" => expr}),
    do: {:assign, loc, expr}

  defp deserialize_stmt_ir(%{"op" => "if", "branches" => brs}) do
    {:if,
     Enum.map(brs, fn b ->
       {b["cond"], Enum.map(b["body"] || [], &deserialize_stmt_ir/1)}
     end)}
  end

  defp deserialize_stmt_ir(%{"op" => "send"} = m) do
    {:send,
     %{
       event: m["event"],
       eventexpr: m["eventexpr"],
       delay: m["delay"],
       delayexpr: m["delayexpr"],
       sendid: m["sendid"],
       target: m["target"],
       type: m["type"],
       content_expr: m["content_expr"],
       content_text: m["content_text"]
     }}
  end

  defp deserialize_stmt_ir(%{"op" => "cancel", "sendid" => sid}), do: {:cancel, sid}
  defp deserialize_stmt_ir(%{"op" => "raise", "event" => ev}), do: {:raise, ev}
  defp deserialize_stmt_ir(%{"op" => "log", "label" => lbl, "expr" => expr}), do: {:log, lbl, expr}
  defp deserialize_stmt_ir(%{"op" => "script", "code" => code}), do: {:script, code}
end
