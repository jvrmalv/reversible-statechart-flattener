defmodule RSC.Serializer do
  @moduledoc """
  Lossless W3C SCXML serializer from `%RSC.IR.Doc{}`.
  """

  alias RSC.IR.{Doc, InitialDecl, StateNode, TransitionDecl}

  @spec serialize(Doc.t()) :: String.t()
  def serialize(%Doc{} = doc) do
    root_attrs =
      [
        {"xmlns", doc.xmlns},
        {"version", doc.version}
      ]
      |> maybe_attr("datamodel", doc.datamodel_lang)
      |> maybe_attr("name", doc.name)
      |> maybe_attr("initial", doc.initial_attr)

    dm_el =
      if doc.datamodel != [] do
        data_els =
          Enum.map(doc.datamodel, fn d ->
            attrs = [{"id", d.id}] |> maybe_attr("expr", d.expr)
            XmlBuilder.element(:data, attrs, [])
          end)

        [XmlBuilder.element(:datamodel, [], data_els)]
      else
        []
      end

    script_el =
      if doc.root_script do
        [XmlBuilder.element(:script, [], doc.root_script)]
      else
        []
      end

    state_els =
      Enum.map(doc.root_children, fn c_qp ->
        serialize_node(Map.fetch!(doc.nodes, c_qp), doc)
      end)

    root_el = XmlBuilder.element(:scxml, root_attrs, dm_el ++ script_el ++ state_els)
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" <> XmlBuilder.generate(root_el) <> "\n"
  end

  defp serialize_node(%StateNode{} = node, doc) do
    attrs =
      []
      |> maybe_attr("id", if(node.anonymous, do: nil, else: node.local_id))
      |> maybe_attr(
        "type",
        if(node.kind == :history and node.history_type,
          do: Atom.to_string(node.history_type),
          else: nil
        )
      )
      |> maybe_attr(
        "initial",
        if(node.initial_decl && node.initial_decl.style == :attr,
          do: Enum.join(node.initial_decl.raw_targets, " "),
          else: nil
        )
      )

    children_els = build_ordered_children(node, doc)
    XmlBuilder.element(node.kind, attrs, children_els)
  end

  defp build_ordered_children(%StateNode{} = node, doc) do
    init_acc = %{
      els: [],
      onentry_q: node.onentry_blocks,
      onexit_q: node.onexit_blocks,
      trans_q: node.transitions,
      child_q: node.children,
      emitted_init: false
    }

    final =
      Enum.reduce(node.child_order, init_acc, fn tag, st ->
        case tag do
          "onentry" ->
            case st.onentry_q do
              [blk | rest] ->
                el = XmlBuilder.element(:onentry, [], Enum.map(blk, &serialize_stmt/1))
                %{st | els: st.els ++ [el], onentry_q: rest}

              [] ->
                st
            end

          "onexit" ->
            case st.onexit_q do
              [blk | rest] ->
                el = XmlBuilder.element(:onexit, [], Enum.map(blk, &serialize_stmt/1))
                %{st | els: st.els ++ [el], onexit_q: rest}

              [] ->
                st
            end

          "initial" ->
            if not st.emitted_init and node.initial_decl && node.initial_decl.style == :element do
              %InitialDecl{} = init_d = node.initial_decl

              t_attrs =
                [{"target", Enum.join(init_d.raw_targets, " ")}]
                |> maybe_attr("type", init_d.trans_type)

              t_el =
                XmlBuilder.element(:transition, t_attrs, Enum.map(init_d.actions, &serialize_stmt/1))

              init_el = XmlBuilder.element(:initial, [], [t_el])
              %{st | els: st.els ++ [init_el], emitted_init: true}
            else
              st
            end

          "transition" ->
            case st.trans_q do
              [t | rest] ->
                %{st | els: st.els ++ [serialize_transition(t)], trans_q: rest}

              [] ->
                st
            end

          c_tag when c_tag in ["state", "parallel", "history", "final"] ->
            case st.child_q do
              [c_qp | rest] ->
                c_el = serialize_node(Map.fetch!(doc.nodes, c_qp), doc)
                %{st | els: st.els ++ [c_el], child_q: rest}

              [] ->
                st
            end

          "donedata" ->
            if node.donedata_expr do
              dd =
                XmlBuilder.element(:donedata, [], [
                  XmlBuilder.element(:content, [{"expr", node.donedata_expr}], [])
                ])

              %{st | els: st.els ++ [dd]}
            else
              st
            end

          _ ->
            st
        end
      end)

    final.els
  end

  defp serialize_transition(%TransitionDecl{} = t) do
    attrs =
      []
      |> maybe_attr("event", t.event)
      |> maybe_attr("cond", t.cond)
      |> maybe_attr("target", if(t.raw_targets != [], do: Enum.join(t.raw_targets, " "), else: nil))
      |> maybe_attr("type", t.trans_type)

    XmlBuilder.element(:transition, attrs, Enum.map(t.actions, &serialize_stmt/1))
  end

  defp serialize_stmt({:assign, loc, expr}) do
    XmlBuilder.element(:assign, [{"location", loc}, {"expr", expr}], [])
  end

  defp serialize_stmt({:if, [{first_cond, first_body} | rest]}) do
    rest_els =
      Enum.flat_map(rest, fn
        {nil, body} ->
          [XmlBuilder.element(:else, [], []) | Enum.map(body, &serialize_stmt/1)]

        {cond_expr, body} ->
          [XmlBuilder.element(:elseif, [{"cond", cond_expr}], []) | Enum.map(body, &serialize_stmt/1)]
      end)

    XmlBuilder.element(:if, [{"cond", first_cond || "true"}], Enum.map(first_body, &serialize_stmt/1) ++ rest_els)
  end

  defp serialize_stmt({:send, m}) do
    attrs =
      []
      |> maybe_attr("event", m[:event])
      |> maybe_attr("eventexpr", m[:eventexpr])
      |> maybe_attr("delay", m[:delay])
      |> maybe_attr("delayexpr", m[:delayexpr])
      |> maybe_attr("id", m[:sendid])
      |> maybe_attr("target", m[:target])
      |> maybe_attr("type", m[:type])

    content_els =
      cond do
        m[:content_expr] != nil ->
          [XmlBuilder.element(:content, [{"expr", m[:content_expr]}], [])]

        m[:content_text] != nil ->
          [XmlBuilder.element(:content, [], m[:content_text])]

        true ->
          []
      end

    XmlBuilder.element(:send, attrs, content_els)
  end

  defp serialize_stmt({:cancel, sendid}) do
    XmlBuilder.element(:cancel, [{"sendid", sendid}], [])
  end

  defp serialize_stmt({:raise, event}) do
    XmlBuilder.element(:raise, [{"event", event}], [])
  end

  defp serialize_stmt({:log, label, expr}) do
    attrs = [] |> maybe_attr("label", label) |> maybe_attr("expr", expr)
    XmlBuilder.element(:log, attrs, [])
  end

  defp serialize_stmt({:script, code}) do
    XmlBuilder.element(:script, [], code)
  end

  defp maybe_attr(attrs, _k, nil), do: attrs
  defp maybe_attr(attrs, k, v), do: attrs ++ [{k, v}]
end
