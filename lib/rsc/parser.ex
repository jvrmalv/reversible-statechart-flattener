defmodule RSC.Parser do
  @moduledoc """
  Lossless W3C SCXML parser backed by `Statifier.parse/2` and a companion
  `Saxy.SimpleForm` structural pass.

  `Statifier.parse/2` provides the validated SCXML statechart model
  (`%Statifier.Document{}`, `%Statifier.State{}`, `%Statifier.Transition{}`,
  `%Statifier.Actions.*{}`), while the companion Saxy pass preserves the exact
  XML details that `Statifier` v1.9.0 omits or flattens (`<cancel>`,
  `<donedata>`, `<script>`, exact `child_order`, multiple `<onentry>`/`<onexit>`
  block boundaries, `<initial>` style, and empty-string `<data expr=""/>`).
  """

  alias RSC.IR
  alias RSC.IR.{DataDecl, Doc, InitialDecl, StateNode, TransitionDecl}

  @spec parse_file(Path.t()) :: Doc.t()
  def parse_file(path) do
    path |> File.read!() |> parse()
  end

  @spec parse(String.t()) :: Doc.t()
  def parse(xml_text) when is_binary(xml_text) do
    # Primary parse via Statifier
    {:ok, stat_doc, _warnings} = Statifier.parse(xml_text, validate: false)
    # Companion lossless XML structure parse via Saxy (Statifier's XML dependency)
    {:ok, {root_tag, root_attrs_list, root_children}} = Saxy.SimpleForm.parse_string(xml_text)
    if strip_ns(root_tag) != "scxml", do: raise("Expected <scxml> root, got #{inspect(root_tag)}")

    root_attrs = Map.new(root_attrs_list)

    xmlns =
      case Regex.run(~r/xmlns="([^"]+)"/, xml_text) do
        [_, ns] -> ns
        _ -> Map.get(root_attrs, "xmlns", "http://www.w3.org/2005/07/scxml")
      end

    initial_attr = Map.get(root_attrs, "initial")
    datamodel_lang = Map.get(root_attrs, "datamodel") || stat_doc.datamodel
    name = Map.get(root_attrs, "name") || stat_doc.name
    version = Map.get(root_attrs, "version") || stat_doc.version || "1.0"

    # Cross-check datamodel declarations (preserving empty-string expr="" that Statifier turns into nil)
    raw_data_decls = extract_raw_datamodel(root_children)

    datamodel =
      if raw_data_decls != [] do
        raw_data_decls
      else
        Enum.map(stat_doc.datamodel_elements, fn d -> %DataDecl{id: d.id, expr: d.expr} end)
      end

    root_script = extract_root_script(root_children)

    # Walk companion XML states aligned with Statifier state tree
    stat_root_states = Enum.reject(stat_doc.states, &(&1.type == :initial))

    init_acc = %{
      doc_counter: 0,
      trans_counter: 0,
      anon_counter: 0,
      nodes: %{},
      transitions: %{}
    }

    raw_state_elems =
      Enum.filter(root_children, fn
        {tag, _, _} -> strip_ns(tag) in ["state", "parallel", "history", "final"]
        _ -> false
      end)

    {root_qpaths, acc} =
      raw_state_elems
      |> Enum.zip(pad_stat_list(stat_root_states, length(raw_state_elems)))
      |> Enum.reduce({[], init_acc}, fn {xml_el, stat_st}, {qps, st_acc} ->
        {qp, st_acc2} = parse_state_elem(xml_el, stat_st, nil, st_acc)
        {qps ++ [qp], st_acc2}
      end)

    # Index non-anonymous nodes by local_id for scope-aware target resolution
    by_local_id =
      Enum.reduce(acc.nodes, %{}, fn {qp, node}, m ->
        if node.anonymous do
          m
        else
          Map.update(m, node.local_id, [qp], &(&1 ++ [qp]))
        end
      end)

    # Resolve root initial
    initial_resolved =
      if initial_attr && String.trim(initial_attr) != "" do
        initial_attr
        |> String.split()
        |> Enum.map(&resolve_target_qpath(&1, nil, acc.nodes, by_local_id, true))
      else
        nh = Enum.filter(root_qpaths, fn qp -> Map.fetch!(acc.nodes, qp).kind != :history end)
        if nh != [], do: [hd(nh)], else: []
      end

    # Resolve all node initial_decls and synthesize implicit initials
    nodes =
      Map.new(acc.nodes, fn {qp, node} ->
        resolved_init =
          case node.initial_decl do
            %InitialDecl{} = init_d ->
              rt =
                Enum.map(
                  init_d.raw_targets,
                  &resolve_target_qpath(&1, qp, acc.nodes, by_local_id, true)
                )

              %{init_d | resolved_targets: rt}

            nil when node.kind == :state ->
              nh = Enum.filter(node.children, fn c -> Map.fetch!(acc.nodes, c).kind != :history end)

              if nh != [] do
                first_c = hd(nh)

                %InitialDecl{
                  style: :implicit,
                  raw_targets: [Map.fetch!(acc.nodes, first_c).local_id],
                  resolved_targets: [first_c],
                  trans_type: nil,
                  actions: []
                }
              else
                nil
              end

            nil ->
              nil
          end

        {qp, %{node | initial_decl: resolved_init}}
      end)

    # Resolve all transition targets
    {nodes, transitions} =
      Enum.reduce(nodes, {%{}, %{}}, fn {qp, node}, {n_acc, t_acc} ->
        updated_ts =
          Enum.map(node.transitions, fn t ->
            rt =
              Enum.map(
                t.raw_targets,
                &resolve_target_qpath(&1, qp, nodes, by_local_id, false)
              )

            %{t | resolved_targets: rt}
          end)

        n_acc2 = Map.put(n_acc, qp, %{node | transitions: updated_ts})
        t_acc2 = Enum.reduce(updated_ts, t_acc, fn t, m -> Map.put(m, t.trans_id, t) end)
        {n_acc2, t_acc2}
      end)

    %Doc{
      name: name,
      version: version,
      datamodel_lang: datamodel_lang,
      xmlns: xmlns,
      initial_attr: initial_attr,
      initial_resolved: initial_resolved,
      datamodel: datamodel,
      root_children: root_qpaths,
      nodes: nodes,
      transitions: transitions,
      root_script: root_script
    }
    |> IR.build_caches()
  end

  defp pad_stat_list(list, len) do
    if length(list) >= len do
      Enum.take(list, len)
    else
      list ++ List.duplicate(nil, len - length(list))
    end
  end

  defp strip_ns(tag) when is_binary(tag) do
    case String.split(tag, "}", parts: 2) do
      [_, local] -> local
      [local] -> local
    end
  end

  defp extract_raw_datamodel(root_children) do
    Enum.flat_map(root_children, fn
      {tag, _attrs, children} ->
        if strip_ns(tag) == "datamodel" do
          Enum.flat_map(children, fn
            {ctag, cattrs, _} ->
              if strip_ns(ctag) == "data" do
                m = Map.new(cattrs)
                [%DataDecl{id: Map.fetch!(m, "id"), expr: Map.get(m, "expr")}]
              else
                []
              end

            _ ->
              []
          end)
        else
          []
        end

      _ ->
        []
    end)
  end

  defp extract_root_script(root_children) do
    Enum.find_value(root_children, fn
      {tag, _, content} ->
        if strip_ns(tag) == "script", do: extract_text(content), else: nil

      _ ->
        nil
    end)
  end

  defp extract_text(nodes) when is_list(nodes) do
    nodes
    |> Enum.filter(&is_binary/1)
    |> Enum.join("")
  end

  defp parse_state_elem({tag, attrs_list, children}, stat_st, parent_qp, acc) do
    kind = String.to_existing_atom(strip_ns(tag))
    attrs = Map.new(attrs_list)
    doc_order = acc.doc_counter
    acc = %{acc | doc_counter: doc_order + 1}

    raw_id = Map.get(attrs, "id")

    {local_id, anonymous, acc} =
      if is_nil(raw_id) or raw_id == "" do
        n = acc.anon_counter
        lid = if n == 0, do: "_root", else: "_anon_#{n}"
        {lid, true, %{acc | anon_counter: n + 1}}
      else
        {raw_id, false, acc}
      end

    qpath = if parent_qp, do: "#{parent_qp}/#{local_id}", else: local_id
    qpath = unique_qpath(qpath, acc.nodes)

    history_type =
      if kind == :history do
        case Map.get(attrs, "type", "shallow") do
          "deep" -> :deep
          _ -> :shallow
        end
      else
        nil
      end

    init_from_attr =
      case Map.get(attrs, "initial") do
        nil ->
          nil

        s ->
          trimmed = String.trim(s)

          if trimmed == "" do
            nil
          else
            %InitialDecl{
              style: :attr,
              raw_targets: String.split(trimmed),
              resolved_targets: [],
              trans_type: nil,
              actions: []
            }
          end
      end

    # Match child XML state elements with Statifier's child states (excluding Statifier's synthetic :initial)
    stat_child_states =
      if stat_st do
        Enum.reject(stat_st.states, &(&1.type == :initial))
      else
        []
      end

    stat_child_queue = stat_child_states
    stat_trans_queue = if stat_st, do: stat_st.transitions, else: []

    init_state = %{
      acc: acc,
      child_order: [],
      onentry_blocks: [],
      onexit_blocks: [],
      transitions: [],
      children: [],
      initial_decl: init_from_attr,
      donedata_expr: nil,
      trans_idx: 0,
      stat_child_queue: stat_child_queue,
      stat_trans_queue: stat_trans_queue
    }

    final_st =
      Enum.reduce(children, init_state, fn
        {ctag_raw, cattrs_list, cchildren}, st ->
          ctag = strip_ns(ctag_raw)
          cattrs = Map.new(cattrs_list)

          case ctag do
            "onentry" ->
              stmts = parse_actions(cchildren)

              %{
                st
                | child_order: st.child_order ++ ["onentry"],
                  onentry_blocks: st.onentry_blocks ++ [stmts]
              }

            "onexit" ->
              stmts = parse_actions(cchildren)

              %{
                st
                | child_order: st.child_order ++ ["onexit"],
                  onexit_blocks: st.onexit_blocks ++ [stmts]
              }

            "initial" ->
              t_el =
                Enum.find(cchildren, fn
                  {sub_tag, _, _} -> strip_ns(sub_tag) == "transition"
                  _ -> false
                end)

              init_decl =
                case t_el do
                  {_, t_attrs_list, t_children} ->
                    tm = Map.new(t_attrs_list)

                    raw_ts =
                      case Map.get(tm, "target") do
                        nil -> []
                        s -> String.split(s)
                      end

                    %InitialDecl{
                      style: :element,
                      raw_targets: raw_ts,
                      resolved_targets: [],
                      trans_type: Map.get(tm, "type"),
                      actions: parse_actions(t_children)
                    }

                  nil ->
                    st.initial_decl
                end

              %{st | child_order: st.child_order ++ ["initial"], initial_decl: init_decl}

            "transition" ->
              t_doc_order = st.acc.doc_counter
              t_id = :io_lib.format("T~4..0B", [st.acc.trans_counter]) |> IO.iodata_to_binary()

              {stat_t, rest_stat_ts} =
                case st.stat_trans_queue do
                  [h | tl] -> {h, tl}
                  [] -> {nil, []}
                end

              raw_tgts =
                case Map.get(cattrs, "target") do
                  nil -> []
                  s -> String.split(s)
                end

              t_decl = %TransitionDecl{
                trans_id: t_id,
                source_qpath: qpath,
                doc_order: t_doc_order,
                child_index: st.trans_idx,
                event: Map.get(cattrs, "event") || (stat_t && stat_t.event),
                cond: Map.get(cattrs, "cond") || (stat_t && stat_t.cond),
                raw_targets: raw_tgts,
                resolved_targets: [],
                trans_type: Map.get(cattrs, "type") || (stat_t && stat_t.type),
                actions: parse_actions(cchildren)
              }

              acc2 = %{
                st.acc
                | doc_counter: t_doc_order + 1,
                  trans_counter: st.acc.trans_counter + 1,
                  transitions: Map.put(st.acc.transitions, t_id, t_decl)
              }

              %{
                st
                | acc: acc2,
                  child_order: st.child_order ++ ["transition"],
                  transitions: st.transitions ++ [t_decl],
                  trans_idx: st.trans_idx + 1,
                  stat_trans_queue: rest_stat_ts
              }

            child_kind when child_kind in ["state", "parallel", "history", "final"] ->
              {sub_stat, rest_stat_children} =
                case st.stat_child_queue do
                  [h | tl] -> {h, tl}
                  [] -> {nil, []}
                end

              {c_qp, acc2} =
                parse_state_elem({ctag_raw, cattrs_list, cchildren}, sub_stat, qpath, st.acc)

              %{
                st
                | acc: acc2,
                  child_order: st.child_order ++ [child_kind],
                  children: st.children ++ [c_qp],
                  stat_child_queue: rest_stat_children
              }

            "donedata" ->
              dd_expr =
                Enum.find_value(cchildren, fn
                  {sub_tag, sub_attrs, sub_ch} ->
                    if strip_ns(sub_tag) == "content" do
                      sm = Map.new(sub_attrs)
                      Map.get(sm, "expr") || String.trim(extract_text(sub_ch))
                    end

                  _ ->
                    nil
                end)

              %{st | child_order: st.child_order ++ ["donedata"], donedata_expr: dd_expr}

            _ ->
              st
          end

        _text, st ->
          st
      end)

    node = %StateNode{
      qpath: qpath,
      local_id: local_id,
      anonymous: anonymous,
      kind: kind,
      history_type: history_type,
      parent_qpath: parent_qp,
      doc_order: doc_order,
      child_order: final_st.child_order,
      initial_decl: final_st.initial_decl,
      onentry_blocks: final_st.onentry_blocks,
      onexit_blocks: final_st.onexit_blocks,
      transitions: final_st.transitions,
      children: final_st.children,
      donedata_expr: final_st.donedata_expr
    }

    acc_final = %{final_st.acc | nodes: Map.put(final_st.acc.nodes, qpath, node)}
    {qpath, acc_final}
  end

  defp unique_qpath(qp, nodes) do
    if Map.has_key?(nodes, qp) do
      Stream.iterate(1, &(&1 + 1))
      |> Enum.find_value(fn i ->
        cand = "#{qp}##{i}"
        if not Map.has_key?(nodes, cand), do: cand
      end)
    else
      qp
    end
  end

  defp parse_actions(elems) do
    Enum.flat_map(elems, fn
      {tag_raw, attrs_list, children} ->
        tag = strip_ns(tag_raw)
        attrs = Map.new(attrs_list)

        case tag do
          "assign" ->
            [{:assign, Map.fetch!(attrs, "location"), Map.fetch!(attrs, "expr")}]

          "if" ->
            [parse_if(attrs, children)]

          "send" ->
            {content_expr, content_text} =
              Enum.reduce(children, {nil, nil}, fn
                {sub_tag, sub_attrs, sub_ch}, acc ->
                  if strip_ns(sub_tag) == "content" do
                    sm = Map.new(sub_attrs)
                    ce = Map.get(sm, "expr")
                    txt = extract_text(sub_ch) |> String.trim()
                    {ce, if(txt == "", do: nil, else: txt)}
                  else
                    acc
                  end

                _, acc ->
                  acc
              end)

            [
              {:send,
               %{
                 event: Map.get(attrs, "event"),
                 eventexpr: Map.get(attrs, "eventexpr"),
                 delay: Map.get(attrs, "delay"),
                 delayexpr: Map.get(attrs, "delayexpr"),
                 sendid: Map.get(attrs, "id") || Map.get(attrs, "sendid"),
                 target: Map.get(attrs, "target"),
                 type: Map.get(attrs, "type"),
                 content_expr: content_expr,
                 content_text: content_text
               }}
            ]

          "cancel" ->
            [{:cancel, Map.fetch!(attrs, "sendid")}]

          "raise" ->
            [{:raise, Map.fetch!(attrs, "event")}]

          "log" ->
            [{:log, Map.get(attrs, "label"), Map.get(attrs, "expr")}]

          "script" ->
            [{:script, extract_text(children)}]

          _ ->
            []
        end

      _ ->
        []
    end)
  end

  defp parse_if(attrs, children) do
    {branches, cur_cond, cur_body} =
      Enum.reduce(children, {[], Map.get(attrs, "cond"), []}, fn
        {ctag_raw, cattrs_list, _cchildren} = elem, {brs, c_cond, c_body} ->
          ctag = strip_ns(ctag_raw)
          cattrs = Map.new(cattrs_list)

          case ctag do
            "elseif" ->
              {brs ++ [{c_cond, parse_actions(c_body)}], Map.get(cattrs, "cond"), []}

            "else" ->
              {brs ++ [{c_cond, parse_actions(c_body)}], nil, []}

            _ ->
              {brs, c_cond, c_body ++ [elem]}
          end

        _other, acc ->
          acc
      end)

    {:if, branches ++ [{cur_cond, parse_actions(cur_body)}]}
  end

  # Scope-aware target resolution handling duplicate local IDs (e.g., TrafficLightCtrl)
  defp resolve_target_qpath(target_id, source_qp, nodes, by_local_id, is_initial) do
    cands = Map.get(by_local_id, target_id, [])

    cond do
      String.contains?(target_id, "/") and Map.has_key?(nodes, target_id) ->
        target_id

      length(cands) == 1 ->
        hd(cands)

      cands == [] and Map.has_key?(nodes, target_id) ->
        target_id

      cands == [] ->
        raise "Unresolved SCXML transition target #{inspect(target_id)} from #{inspect(source_qp)}"

      true ->
        [first | _] = cands

        if is_nil(source_qp) do
          first
        else
          disambiguate_target(target_id, source_qp, nodes, is_initial) || first
        end
    end
  end

  defp disambiguate_target(target_id, source_qp, nodes, true) do
    src = Map.fetch!(nodes, source_qp)

    Enum.find(src.children, fn c -> Map.fetch!(nodes, c).local_id == target_id end) ||
      Enum.find(bfs_descendants(source_qp, nodes), fn d ->
        Map.fetch!(nodes, d).local_id == target_id
      end)
  end

  defp disambiguate_target(target_id, source_qp, nodes, false) do
    src = Map.fetch!(nodes, source_qp)

    # 1. Direct children of source
    child_match = Enum.find(src.children, fn c -> Map.fetch!(nodes, c).local_id == target_id end)

    if child_match do
      child_match
    else
      # 2. Siblings of source (prefer non-self sibling first, then self-loop)
      sibling_match =
        if src.parent_qpath do
          parent = Map.fetch!(nodes, src.parent_qpath)

          Enum.find(parent.children, fn c ->
            c != source_qp and Map.fetch!(nodes, c).local_id == target_id
          end) ||
            if(src.local_id == target_id, do: source_qp, else: nil)
        else
          nil
        end

      sibling_match || walk_up_ancestors(src.parent_qpath, target_id, nodes)
    end
  end

  defp walk_up_ancestors(nil, _target_id, _nodes), do: nil

  defp walk_up_ancestors(cur_qp, target_id, nodes) do
    cur_node = Map.fetch!(nodes, cur_qp)

    Enum.find(bfs_descendants(cur_qp, nodes), fn d ->
      Map.fetch!(nodes, d).local_id == target_id
    end) ||
      if(cur_node.local_id == target_id,
        do: cur_qp,
        else: walk_up_ancestors(cur_node.parent_qpath, target_id, nodes)
      )
  end

  defp bfs_descendants(root_qp, nodes) do
    do_bfs(:queue.from_list(Map.fetch!(nodes, root_qp).children), nodes, [])
  end

  defp do_bfs(q, nodes, acc) do
    case :queue.out(q) do
      {:empty, _} ->
        Enum.reverse(acc)

      {{:value, qp}, rest} ->
        children = Map.fetch!(nodes, qp).children
        q2 = Enum.reduce(children, rest, &:queue.in/2)
        do_bfs(q2, nodes, [qp | acc])
    end
  end
end
