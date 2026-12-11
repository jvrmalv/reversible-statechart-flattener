defmodule RSC.Liveness do
  @moduledoc """
  Exact backward-fixpoint liveness analysis on history registers over the
  control-configuration graph.

  For every reachable control configuration `C`, computes the exact set `Live(C)`
  of history pseudo-states whose stored value can still be read on some future
  path before being overwritten (killed) when `P_h` is exited.
  """

  alias RSC.{IR, Semantics}
  alias RSC.IR.Doc

  @spec compute(Doc.t()) :: {%{Semantics.config() => MapSet.t(String.t())}, [String.t()]}
  def compute(%Doc{} = doc) do
    all_histories = all_histories(doc)

    if all_histories == [] do
      {%{}, []}
    else
      {_init_cfg, _visited_cfgs, _edges, live_map, _all_h} = control_graph(doc, all_histories)
      {live_map, all_histories}
    end
  end

  @doc """
  Computes the reachable control-configuration graph and backward-fixpoint
  history liveness `Live(C)` for `doc`.
  """
  @spec control_graph(Doc.t(), [String.t()] | nil) ::
          {Semantics.config(), [Semantics.config()], map(),
           %{Semantics.config() => MapSet.t(String.t())}, [String.t()]}
  def control_graph(%Doc{} = doc, histories \\ nil) do
    all_h = histories || all_histories(doc)
    {init_cfg, _, _} = Semantics.compute_initial_entry_set(doc)
    {visited_cfgs, edges} = explore_control_graph(init_cfg, all_h, doc)

    live_map =
      if all_h == [] do
        Map.new(visited_cfgs, &{&1, MapSet.new()})
      else
        fixpoint(visited_cfgs, edges, Map.new(visited_cfgs, &{&1, MapSet.new()}))
      end

    {init_cfg, visited_cfgs, edges, live_map, all_h}
  end

  defp all_histories(doc) do
    doc.nodes
    |> Map.values()
    |> Enum.filter(&(&1.kind == :history))
    |> Enum.sort_by(& &1.doc_order)
    |> Enum.map(& &1.qpath)
  end

  defp explore_control_graph(init_cfg, all_histories, doc) do
    do_explore(:queue.from_list([init_cfg]), MapSet.new([init_cfg]), %{}, all_histories, doc)
  end

  defp do_explore(queue, visited, edges, all_histories, doc) do
    case :queue.out(queue) do
      {:empty, _} ->
        {MapSet.to_list(visited), edges}

      {{:value, cfg}, rest} ->
        active = Semantics.active_ancestors(cfg, doc)

        {cand_transitions, _} =
          Enum.reduce(cfg, {[], MapSet.new()}, fn leaf, {acc, seen} ->
            Enum.reduce(IR.ancestors_of(doc, leaf), {acc, seen}, fn anc, {a, s} ->
              Enum.reduce(Map.fetch!(doc.nodes, anc).transitions, {a, s}, fn t, {aa, ss} ->
                if MapSet.member?(ss, t.trans_id) do
                  {aa, ss}
                else
                  {aa ++ [t], MapSet.put(ss, t.trans_id)}
                end
              end)
            end)
          end)

        single_edges =
          Enum.flat_map(cand_transitions, fn t ->
            if t.resolved_targets == [] do
              []
            else
              build_edge_outcomes([t], cfg, active, all_histories, doc)
            end
          end)

        # Also include joint non-conflicting same-event orthogonal transitions
        joint_edges =
          cand_transitions
          |> Enum.filter(&(&1.resolved_targets != []))
          |> Enum.group_by(& &1.event)
          |> Enum.flat_map(fn {_ev, tlist} ->
            if length(tlist) <= 1 do
              []
            else
              tlist
              |> build_disjoint_groups(cfg, doc)
              |> Enum.flat_map(&build_edge_outcomes(&1, cfg, active, all_histories, doc))
            end
          end)

        cfg_edges = single_edges ++ joint_edges

        {q2, v2} =
          Enum.reduce(cfg_edges, {rest, visited}, fn {dst_cfg, _rp, _ks, _meta}, {qa, va} ->
            if MapSet.member?(va, dst_cfg) do
              {qa, va}
            else
              {:queue.in(dst_cfg, qa), MapSet.put(va, dst_cfg)}
            end
          end)

        do_explore(q2, v2, Map.put(edges, cfg, cfg_edges), all_histories, doc)
    end
  end

  defp build_disjoint_groups(tlist, cfg, doc) do
    tlist
    |> Enum.with_index()
    |> Enum.flat_map(fn {t1, i} ->
      ex1 = Semantics.compute_exit_set(t1, cfg, doc)

      {group, _ex_acc} =
        tlist
        |> Enum.drop(i + 1)
        |> Enum.reduce({[t1], ex1}, fn t2, {grp, ex_acc} ->
          ex2 = Semantics.compute_exit_set(t2, cfg, doc)

          if MapSet.disjoint?(ex_acc, ex2) do
            {grp ++ [t2], MapSet.union(ex_acc, ex2)}
          else
            {grp, ex_acc}
          end
        end)

      if length(group) > 1, do: [group], else: []
    end)
  end

  defp build_edge_outcomes(trans_group, cfg, active, all_histories, doc) do
    exit_all =
      Enum.reduce(trans_group, MapSet.new(), fn t, acc ->
        MapSet.union(acc, Semantics.compute_exit_set(t, cfg, doc))
      end)

    remaining = MapSet.difference(active, exit_all)
    rem_leaves = Enum.filter(remaining, &IR.is_atomic?(doc, &1))

    {tgt_opts, reads_set} =
      Enum.reduce(trans_group, {[[]], MapSet.new()}, fn t, {opts_acc, r_acc} ->
        domain = Semantics.get_transition_domain(t, doc)

        {opts_acc1, r_acc1} =
          Enum.reduce(t.resolved_targets, {opts_acc, r_acc}, fn tgt, {oa, ra} ->
            {o_list, r_sub} = overapprox_targets(tgt, doc)
            {cartesian_append(oa, o_list), MapSet.union(ra, r_sub)}
          end)

        # Sibling parallel regions entered via ancestor parallel entry
        Enum.reduce(t.resolved_targets, {opts_acc1, r_acc1}, fn tgt, {oa, ra} ->
          [_ | ancs] = IR.ancestors_of(doc, tgt)

          ancs
          |> Enum.take_while(&(&1 != domain))
          |> Enum.reduce({oa, ra}, fn anc, {oa2, ra2} ->
            anc_node = Map.fetch!(doc.nodes, anc)

            if anc_node.kind == :parallel do
              Enum.reduce(anc_node.children, {oa2, ra2}, fn ch, {oa3, ra3} ->
                already_rem =
                  Enum.any?(remaining, fn s -> s == ch or IR.is_descendant?(doc, s, ch) end)

                already_tgt =
                  Enum.any?(t.resolved_targets, fn tg ->
                    tg == ch or IR.is_descendant?(doc, tg, ch)
                  end)

                if already_rem or already_tgt do
                  {oa3, ra3}
                else
                  {o_list, r_sub} = overapprox_targets(ch, doc)
                  {cartesian_append(oa3, o_list), MapSet.union(ra3, r_sub)}
                end
              end)
            else
              {oa2, ra2}
            end
          end)
        end)
      end)

    kill_set =
      all_histories
      |> Enum.filter(fn h -> MapSet.member?(exit_all, Map.fetch!(doc.nodes, h).parent_qpath) end)
      |> MapSet.new()

    read_pre = MapSet.difference(reads_set, kill_set)

    meta = %{
      event: hd(trans_group).event || "_auto",
      kind: if(hd(trans_group).event, do: "external", else: "eventless"),
      fired: Enum.map(trans_group, & &1.trans_id)
    }

    Enum.map(tgt_opts, fn topt ->
      dst_cfg =
        (rem_leaves ++ topt)
        |> Enum.uniq()
        |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

      {dst_cfg, read_pre, kill_set, meta}
    end)
  end

  defp overapprox_targets(tgt_qp, doc, visited_h \\ MapSet.new()) do
    node = Map.fetch!(doc.nodes, tgt_qp)

    cond do
      node.kind == :history ->
        parent_qp = node.parent_qpath
        reads = MapSet.new([tgt_qp])

        {def_sets, def_reads} =
          case node.transitions do
            [def_t | _] ->
              Enum.reduce(def_t.resolved_targets, {[], reads}, fn dt, {sa, ra} ->
                if MapSet.member?(visited_h, tgt_qp) do
                  {sa, ra}
                else
                  {sub_s, sub_r} = overapprox_targets(dt, doc, MapSet.put(visited_h, tgt_qp))
                  {sa ++ sub_s, MapSet.union(ra, sub_r)}
                end
              end)

            [] ->
              {[], reads}
          end

        {hist_sets, hist_reads} =
          if node.history_type == :shallow do
            Enum.reduce(IR.non_history_children(doc, parent_qp), {def_sets, def_reads}, fn c, {sa, ra} ->
              {sub_s, sub_r} = overapprox_targets(c, doc, MapSet.put(visited_h, tgt_qp))
              {sa ++ sub_s, MapSet.union(ra, sub_r)}
            end)
          else
            {def_sets ++ enumerate_subconfigs(parent_qp, doc), def_reads}
          end

        unique =
          hist_sets
          |> Enum.map(fn s -> s |> Enum.uniq() |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order) end)
          |> Enum.uniq()

        {unique, hist_reads}

      node.kind == :parallel ->
        {combos, reads_all} =
          Enum.reduce(node.children, {[[]], MapSet.new()}, fn ch, {ca, ra} ->
            {opts, r_sub} = overapprox_targets(ch, doc, visited_h)
            {cartesian_append(ca, opts), MapSet.union(ra, r_sub)}
          end)

        unique =
          combos
          |> Enum.map(fn c -> c |> Enum.uniq() |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order) end)
          |> Enum.uniq()

        {unique, reads_all}

      IR.is_compound?(doc, tgt_qp) ->
        if node.initial_decl && node.initial_decl.resolved_targets != [] do
          {all_sets, reads_all} =
            Enum.reduce(node.initial_decl.resolved_targets, {[], MapSet.new()}, fn it, {sa, ra} ->
              {sub_s, sub_r} = overapprox_targets(it, doc, visited_h)
              {sa ++ sub_s, MapSet.union(ra, sub_r)}
            end)

          {Enum.uniq(all_sets), reads_all}
        else
          case IR.non_history_children(doc, tgt_qp) do
            [first | _] -> overapprox_targets(first, doc, visited_h)
            [] -> {[[tgt_qp]], MapSet.new()}
          end
        end

      true ->
        {[[tgt_qp]], MapSet.new()}
    end
  end

  defp enumerate_subconfigs(state_qp, doc) do
    node = Map.fetch!(doc.nodes, state_qp)

    cond do
      node.kind == :history ->
        []

      IR.is_atomic?(doc, state_qp) ->
        [[state_qp]]

      node.kind == :parallel ->
        Enum.reduce(node.children, [[]], fn ch, acc ->
          cartesian_append(acc, enumerate_subconfigs(ch, doc))
        end)
        |> Enum.map(&Enum.sort_by(&1, fn q -> Map.fetch!(doc.nodes, q).doc_order end))

      true ->
        Enum.flat_map(IR.non_history_children(doc, state_qp), &enumerate_subconfigs(&1, doc))
    end
  end

  defp cartesian_append(bases, opts) do
    for b <- bases, o <- opts, do: b ++ o
  end

  defp fixpoint(cfgs, edges, live) do
    {live2, changed} =
      Enum.reduce(cfgs, {live, false}, fn cfg, {acc, chg} ->
        cur = Map.fetch!(acc, cfg)

        next =
          Enum.reduce(Map.get(edges, cfg, []), cur, fn {dst_cfg, read_pre, kill_set, _meta}, c_acc ->
            dst_live = Map.get(acc, dst_cfg, MapSet.new())
            needed = MapSet.union(read_pre, MapSet.difference(dst_live, kill_set))
            MapSet.union(c_acc, needed)
          end)

        if MapSet.equal?(next, cur) do
          {acc, chg}
        else
          {Map.put(acc, cfg, next), true}
        end
      end)

    if changed, do: fixpoint(cfgs, edges, live2), else: live2
  end
end
