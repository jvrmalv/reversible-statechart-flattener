defmodule RSC.Liveness do
  @moduledoc """
  Sound backward-fixpoint liveness over-approximation on history registers and
  guard-relevant data variables over the guard-free reachable
  control-configuration graph.

  For every reachable control configuration `C` in the over-approximated graph
  `(V_C, E_C)`:
  - `Live_H(C)` computes the least fixpoint of history pseudo-states whose
    stored value may still be consulted before being overwritten (`R_H \\ K_H`).
  - `Live_D(C)` computes the least fixpoint of guard-relevant data variables
    `v in V_G` whose stored value may be read in guards, targetless actions,
    clock-advance transitions, or microstep statement summaries before being
    must-killed by a closed assignment (`R_D^pre \\ K_D`).
  """

  alias RSC.{Domains, Expr, IR, Semantics}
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
    {visited_cfgs, edges, _cfg_meta} = explore_control_graph(init_cfg, all_h, doc)

    live_map =
      if all_h == [] do
        Map.new(visited_cfgs, &{&1, MapSet.new()})
      else
        fixpoint(visited_cfgs, edges, Map.new(visited_cfgs, &{&1, MapSet.new()}))
      end

    {init_cfg, visited_cfgs, edges, live_map, all_h}
  end

  @doc """
  Computes backward-fixpoint data-variable liveness `Live_D(C)` for `doc`
  given `dm` (or `Domains.analyze(doc)` if `nil`).
  Returns `{live_data_map, dm.guard_vars}`.
  """
  @spec compute_data(Doc.t(), Domains.t() | nil) ::
          {%{Semantics.config() => MapSet.t(String.t())}, [String.t()]}
  def compute_data(%Doc{} = doc, dm \\ nil) do
    res = compute_all(doc, dm)
    {res.live_data, res.guard_vars}
  end

  @doc """
  Computes the guard-free control-configuration graph and both backward
  liveness maps (`Live_H(C)` and `Live_D(C)`) in a single graph exploration.
  """
  @spec compute_all(Doc.t(), Domains.t() | nil) :: map()
  def compute_all(%Doc{} = doc, dm \\ nil) do
    dm = dm || Domains.analyze(doc)
    all_h = all_histories(doc)
    {init_cfg, _, _} = Semantics.compute_initial_entry_set(doc)
    {visited_cfgs, edges, cfg_meta} = explore_control_graph(init_cfg, all_h, doc)

    live_history =
      if all_h == [] do
        Map.new(visited_cfgs, &{&1, MapSet.new()})
      else
        fixpoint(visited_cfgs, edges, Map.new(visited_cfgs, &{&1, MapSet.new()}))
      end

    live_data = compute_data_liveness(visited_cfgs, cfg_meta, dm, doc)

    %{
      init_cfg: init_cfg,
      visited_cfgs: visited_cfgs,
      edges: edges,
      live_history: live_history,
      all_histories: all_h,
      live_data: live_data,
      guard_vars: dm.guard_vars
    }
  end

  defp all_histories(doc) do
    doc.nodes
    |> Map.values()
    |> Enum.filter(&(&1.kind == :history))
    |> Enum.sort_by(& &1.doc_order)
    |> Enum.map(& &1.qpath)
  end

  defp explore_control_graph(init_cfg, all_histories, doc) do
    do_explore(:queue.from_list([init_cfg]), MapSet.new([init_cfg]), %{}, %{}, all_histories, doc)
  end

  defp do_explore(queue, visited, edges, cfg_meta, all_histories, doc) do
    case :queue.out(queue) do
      {:empty, _} ->
        {MapSet.to_list(visited), edges, cfg_meta}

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

        single_outcomes =
          Enum.flat_map(cand_transitions, fn t ->
            if t.resolved_targets == [] do
              []
            else
              build_edge_outcomes([t], cfg, active, all_histories, doc)
            end
          end)

        # Also include joint non-conflicting orthogonal transitions across matching triggers
        joint_outcomes =
          cand_transitions
          |> Enum.filter(&(&1.resolved_targets != []))
          |> collect_joint_groups(cfg, doc)
          |> Enum.flat_map(&build_edge_outcomes(&1, cfg, active, all_histories, doc))

        all_outcomes = single_outcomes ++ joint_outcomes
        cfg_edges = Enum.map(all_outcomes, fn {edge, _data_info} -> edge end)
        data_edges = Enum.map(all_outcomes, fn {_edge, data_info} -> data_info end)

        {q2, v2} =
          Enum.reduce(cfg_edges, {rest, visited}, fn {dst_cfg, _rp, _ks, _meta}, {qa, va} ->
            if MapSet.member?(va, dst_cfg) do
              {qa, va}
            else
              {:queue.in(dst_cfg, qa), MapSet.put(va, dst_cfg)}
            end
          end)

        meta_entry = %{cand_transitions: cand_transitions, data_edges: data_edges}
        do_explore(q2, v2, Map.put(edges, cfg, cfg_edges), Map.put(cfg_meta, cfg, meta_entry), all_histories, doc)
    end
  end

  defp collect_joint_groups(tlist, cfg, doc) do
    triggers =
      tlist
      |> Enum.flat_map(fn t ->
        if is_nil(t.event) do
          [nil]
        else
          t.event
          |> String.split()
          |> Enum.map(fn
            "*" -> "__wildcard__"
            ".*" -> "__wildcard__"
            desc ->
              if String.ends_with?(desc, ".*") do
                String.slice(desc, 0..-2//1) <> "__wild__"
              else
                desc
              end
          end)
        end
      end)
      |> Enum.uniq()

    exit_map = Map.new(tlist, fn t -> {t.trans_id, Semantics.compute_exit_set(t, cfg, doc)} end)

    triggers
    |> Enum.flat_map(fn trig ->
      matching =
        Enum.filter(tlist, fn t ->
          if is_nil(trig) do
            is_nil(t.event)
          else
            not is_nil(t.event) and Semantics.event_matches?(t.event, trig)
          end
        end)

      if length(matching) <= 1 do
        []
      else
        enumerate_disjoint_subsets(matching, exit_map)
      end
    end)
    |> Enum.uniq_by(fn grp -> Enum.map(grp, & &1.trans_id) |> Enum.sort() end)
  end

  defp enumerate_disjoint_subsets(tlist, exit_map) do
    do_disjoint_subsets(tlist, [], MapSet.new(), exit_map)
    |> Enum.filter(&(length(&1) >= 2))
  end

  defp do_disjoint_subsets([], acc, _ex_acc, _exit_map), do: [Enum.reverse(acc)]

  defp do_disjoint_subsets([t | rest], acc, ex_acc, exit_map) do
    without = do_disjoint_subsets(rest, acc, ex_acc, exit_map)
    ex = Map.fetch!(exit_map, t.trans_id)

    if MapSet.disjoint?(ex_acc, ex) do
      do_disjoint_subsets(rest, [t | acc], MapSet.union(ex_acc, ex), exit_map) ++ without
    else
      without
    end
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

    ordered_exits = Enum.sort_by(exit_all, &(-Map.fetch!(doc.nodes, &1).doc_order))
    ordered_trans = Enum.sort_by(trans_group, & &1.doc_order)
    hist_reads = Enum.sort_by(reads_set, &Map.fetch!(doc.nodes, &1).doc_order)

    Enum.map(tgt_opts, fn topt ->
      dst_cfg =
        (rem_leaves ++ topt)
        |> Enum.uniq()
        |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

      entered_nodes =
        dst_cfg
        |> Semantics.active_ancestors(doc)
        |> MapSet.difference(remaining)
        |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

      edge = {dst_cfg, read_pre, kill_set, meta}

      data_info = %{
        dst_cfg: dst_cfg,
        ordered_exits: ordered_exits,
        ordered_trans: ordered_trans,
        entered_nodes: entered_nodes,
        hist_reads: hist_reads
      }

      {edge, data_info}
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
              if MapSet.member?(visited_h, tgt_qp) do
                {[], reads}
              else
                v2 = MapSet.put(visited_h, tgt_qp)

                Enum.reduce(def_t.resolved_targets, {[[]], reads}, fn dt, {sa, ra} ->
                  {sub_s, sub_r} = overapprox_targets(dt, doc, v2)
                  {sib_s, sib_r} = parallel_ancestor_siblings(dt, parent_qp, def_t.resolved_targets, doc, v2)
                  {sa |> cartesian_append(sub_s) |> cartesian_append(sib_s),
                   ra |> MapSet.union(sub_r) |> MapSet.union(sib_r)}
                end)
              end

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
            Enum.reduce(node.initial_decl.resolved_targets, {[[]], MapSet.new()}, fn it, {sa, ra} ->
              {sub_s, sub_r} = overapprox_targets(it, doc, visited_h)
              {sib_s, sib_r} = parallel_ancestor_siblings(it, tgt_qp, node.initial_decl.resolved_targets, doc, visited_h)
              {sa |> cartesian_append(sub_s) |> cartesian_append(sib_s),
               ra |> MapSet.union(sub_r) |> MapSet.union(sib_r)}
            end)

          unique =
            all_sets
            |> Enum.map(fn s -> s |> Enum.uniq() |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order) end)
            |> Enum.uniq()

          {unique, reads_all}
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

  defp parallel_ancestor_siblings(tgt_qp, stop_qp, all_targets, doc, visited_h) do
    [_ | ancs] = IR.ancestors_of(doc, tgt_qp)

    ancs
    |> Enum.take_while(&(&1 != stop_qp))
    |> Enum.reduce({[[]], MapSet.new()}, fn anc, {sa, ra} ->
      anc_node = Map.fetch!(doc.nodes, anc)

      if anc_node.kind == :parallel do
        Enum.reduce(anc_node.children, {sa, ra}, fn ch, {sa2, ra2} ->
          already =
            Enum.any?(all_targets, fn tg ->
              tg == ch or IR.is_descendant?(doc, tg, ch)
            end)

          if already do
            {sa2, ra2}
          else
            {sub_s, sub_r} = overapprox_targets(ch, doc, visited_h)
            {cartesian_append(sa2, sub_s), MapSet.union(ra2, sub_r)}
          end
        end)
      else
        {sa, ra}
      end
    end)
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

  defp compute_data_liveness(visited_cfgs, cfg_meta, dm, doc) do
    if dm.guard_vars == [] do
      Map.new(visited_cfgs, &{&1, MapSet.new()})
    else
      v_g = MapSet.new(dm.guard_vars)

      clock_reads =
        dm.clock_advance_vars
        |> Enum.filter(fn wv ->
          MapSet.member?(v_g, wv) and length(Map.get(dm.domains, wv, [])) > 1
        end)
        |> MapSet.new()

      read_cond_map =
        Map.new(visited_cfgs, fn cfg ->
          meta = Map.fetch!(cfg_meta, cfg)
          {cfg, compute_read_cond(meta.cand_transitions, clock_reads, v_g, dm.domains)}
        end)

      data_edges =
        Map.new(visited_cfgs, fn cfg ->
          meta = Map.fetch!(cfg_meta, cfg)
          rc = Map.fetch!(read_cond_map, cfg)

          edges_for_cfg =
            Enum.map(meta.data_edges, fn d ->
              {r_seq, k_must} = summarize_edge(d, v_g, doc, dm.domains)
              {d.dst_cfg, MapSet.union(rc, r_seq), k_must}
            end)

          {cfg, edges_for_cfg}
        end)

      fixpoint_data(visited_cfgs, data_edges, read_cond_map)
    end
  end

  defp compute_read_cond(cand_transitions, clock_reads, v_g, domains) do
    Enum.reduce(cand_transitions, clock_reads, fn t, acc ->
      acc1 =
        if t.cond != nil do
          t.cond
          |> Expr.extract_identifiers()
          |> MapSet.intersection(v_g)
          |> MapSet.union(acc)
        else
          acc
        end

      if t.resolved_targets == [] do
        {r_act, _k_act, _tainted} =
          seq_stmts(t.actions, MapSet.new(), MapSet.new(), MapSet.new(), v_g, domains)

        MapSet.union(acc1, r_act)
      else
        acc1
      end
    end)
  end

  defp summarize_edge(d, v_g, doc, domains) do
    # 1. onexit_blocks of ordered_exits (reverse doc_order)
    {rp1, km1, t1} =
      Enum.reduce(d.ordered_exits, {MapSet.new(), MapSet.new(), MapSet.new()}, fn qp, {rp, km, tnt} ->
        node = Map.fetch!(doc.nodes, qp)

        Enum.reduce(node.onexit_blocks, {rp, km, tnt}, fn blk, {r_a, k_a, t_a} ->
          seq_stmts(blk, r_a, k_a, t_a, v_g, domains)
        end)
      end)

    # 2. transition actions (in doc_order)
    {rp2, km2, t2} =
      Enum.reduce(d.ordered_trans, {rp1, km1, t1}, fn t, {rp, km, tnt} ->
        seq_stmts(t.actions, rp, km, tnt, v_g, domains)
      end)

    # 3. onentry_blocks of entered_nodes (in doc_order) + may-read initial_decl.actions
    {rp3, km3, t3} =
      Enum.reduce(d.entered_nodes, {rp2, km2, t2}, fn qp, {rp, km, tnt} ->
        node = Map.fetch!(doc.nodes, qp)

        {rp_a, km_a, t_a} =
          Enum.reduce(node.onentry_blocks, {rp, km, tnt}, fn blk, {r_a, k_a, tt_a} ->
            seq_stmts(blk, r_a, k_a, tt_a, v_g, domains)
          end)

        if node.initial_decl && node.initial_decl.actions != [] do
          {rp_b, _ignored_km, t_b} =
            seq_stmts(node.initial_decl.actions, rp_a, km_a, t_a, v_g, domains)

          {rp_b, km_a, MapSet.union(t_a, t_b)}
        else
          {rp_a, km_a, t_a}
        end
      end)

    # 4. may-read default_hist_actions from reachable :history nodes (no must-kill)
    {rp4, _t4} =
      Enum.reduce(d.hist_reads, {rp3, t3}, fn h_qp, {rp, tnt} ->
        h_node = Map.fetch!(doc.nodes, h_qp)

        case h_node.transitions do
          [def_t | _] when def_t.actions != [] ->
            {rp_h, _ignored_km, t_h} = seq_stmts(def_t.actions, rp, km3, tnt, v_g, domains)
            {rp_h, MapSet.union(tnt, t_h)}

          _ ->
            {rp, tnt}
        end
      end)

    {rp4, km3}
  end

  defp seq_stmts(stmts, r_pre, k_must, tainted, v_g, domains) do
    Enum.reduce(stmts, {r_pre, k_must, tainted}, fn stmt, {rp, km, tnt} ->
      seq_stmt(stmt, rp, km, tnt, v_g, domains)
    end)
  end

  defp seq_stmt({:assign, loc, expr}, rp, km, tainted, v_g, domains) do
    reads = Expr.extract_identifiers(expr) |> MapSet.intersection(v_g)
    rp2 = MapSet.union(rp, MapSet.difference(reads, km))
    closed = closed_expr?(expr, v_g, domains, tainted)

    km2 =
      if MapSet.member?(v_g, loc) and closed do
        MapSet.put(km, loc)
      else
        km
      end

    pure_for_loc? =
      if closed do
        dom = if is_map(domains), do: Map.get(domains, loc, []), else: []

        cond do
          dom != [] and Enum.all?(dom, &is_number/1) ->
            expr_guaranteed_numeric?(expr, domains, tainted)

          dom != [] and Enum.all?(dom, &is_binary/1) ->
            expr_guaranteed_string?(expr, domains, tainted)

          true ->
            false
        end
      else
        false
      end

    tainted2 =
      if pure_for_loc? do
        MapSet.delete(tainted, loc)
      else
        MapSet.put(tainted, loc)
      end

    {rp2, km2, tainted2}
  end

  defp seq_stmt({:if, branches}, rp, km, tainted, v_g, domains) do
    rp_conds =
      Enum.reduce(branches, rp, fn
        {nil, _body}, acc ->
          acc

        {cond_expr, _body}, acc ->
          c_reads = Expr.extract_identifiers(cond_expr) |> MapSet.intersection(v_g)
          MapSet.union(acc, MapSet.difference(c_reads, km))
      end)

    {rp_all, k_branches, tainted_out} =
      Enum.reduce(branches, {rp_conds, [], tainted}, fn {_c, body}, {rp_acc, kb_acc, t_acc} ->
        {rb, kb, tb} = seq_stmts(body, rp_acc, km, tainted, v_g, domains)
        {rb, [kb | kb_acc], MapSet.union(t_acc, tb)}
      end)

    has_else = branches != [] and elem(List.last(branches), 0) == nil

    all_conds_closed =
      Enum.all?(branches, fn
        {nil, _body} -> true
        {c, _body} -> closed_expr?(c, v_g, domains, tainted)
      end)

    km_out =
      if has_else and all_conds_closed and k_branches != [] do
        Enum.reduce(k_branches, &MapSet.intersection/2)
      else
        km
      end

    {rp_all, km_out, tainted_out}
  end

  defp seq_stmt({:send, m}, rp, km, tainted, v_g, _domains) do
    rp2 =
      [m[:eventexpr], m[:delayexpr], m[:content_expr]]
      |> Enum.reject(&is_nil/1)
      |> Enum.reduce(rp, fn expr, acc ->
        reads = Expr.extract_identifiers(expr) |> MapSet.intersection(v_g)
        MapSet.union(acc, MapSet.difference(reads, km))
      end)

    {rp2, km, tainted}
  end

  defp seq_stmt({:log, _label, expr}, rp, km, tainted, v_g, _domains) do
    if expr != nil do
      reads = Expr.extract_identifiers(expr) |> MapSet.intersection(v_g)
      {MapSet.union(rp, MapSet.difference(reads, km)), km, tainted}
    else
      {rp, km, tainted}
    end
  end

  defp seq_stmt(_other, rp, km, tainted, _v_g, _domains), do: {rp, km, tainted}

  defp closed_expr?(nil, _v_g, _domains, _tainted), do: true

  defp closed_expr?(expr, v_g, domains, tainted) when is_binary(expr) do
    if String.trim(expr) == "" do
      true
    else
      not Expr.uses_external_call?(expr) and
        not Expr.uses_event_data?(expr) and
        MapSet.subset?(Expr.extract_identifiers(expr), v_g) and
        case Expr.parse(expr) do
          {:ok, ast} -> safe_closed_ast?(ast, domains, tainted)
          {:error, _} -> false
        end
    end
  end

  defp expr_guaranteed_numeric?(nil, _domains, _tainted), do: false

  defp expr_guaranteed_numeric?(expr, domains, tainted) when is_binary(expr) do
    if String.trim(expr) == "" do
      false
    else
      case Expr.parse(expr) do
        {:ok, ast} -> guaranteed_numeric_ast?(ast, domains, tainted)
        {:error, _} -> false
      end
    end
  end

  defp expr_guaranteed_string?(nil, _domains, _tainted), do: false

  defp expr_guaranteed_string?(expr, domains, tainted) when is_binary(expr) do
    if String.trim(expr) == "" do
      false
    else
      case Expr.parse(expr) do
        {:ok, ast} -> guaranteed_string_ast?(ast, domains, tainted)
        {:error, _} -> false
      end
    end
  end

  defp guaranteed_numeric_ast?({:lit, n}, _domains, _tainted) when is_number(n), do: true

  defp guaranteed_numeric_ast?({:var, name}, domains, tainted)
       when name not in ["_event", "Math", "In"] and is_map(domains) do
    if MapSet.member?(tainted, name) do
      false
    else
      dom = Map.get(domains, name, [])
      dom != [] and Enum.all?(dom, &is_number/1)
    end
  end

  defp guaranteed_numeric_ast?({:call, {:attr, {:var, "Math"}, fn_name}, [arg]}, domains, tainted)
       when fn_name in ["floor", "ceil", "abs", "round"],
       do: guaranteed_numeric_ast?(arg, domains, tainted)

  defp guaranteed_numeric_ast?({:unary, op, operand}, domains, tainted) when op in ["-", "+"],
    do: guaranteed_numeric_ast?(operand, domains, tainted)

  defp guaranteed_numeric_ast?({:bin, op, l, r}, domains, tainted) when op in ["+", "-", "*"],
    do: guaranteed_numeric_ast?(l, domains, tainted) and guaranteed_numeric_ast?(r, domains, tainted)

  defp guaranteed_numeric_ast?({:bin, op, l, {:lit, n}}, domains, tainted)
       when op in ["/", "%"] and is_number(n) and n != 0,
       do: guaranteed_numeric_ast?(l, domains, tainted)

  defp guaranteed_numeric_ast?({:ternary, c, t, f}, domains, tainted) do
    safe_closed_ast?(c, domains, tainted) and
      guaranteed_numeric_ast?(t, domains, tainted) and
      guaranteed_numeric_ast?(f, domains, tainted)
  end

  defp guaranteed_numeric_ast?(_, _domains, _tainted), do: false

  defp guaranteed_string_ast?({:lit, s}, _domains, _tainted) when is_binary(s), do: true

  defp guaranteed_string_ast?({:var, name}, domains, tainted)
       when name not in ["_event", "Math", "In"] and is_map(domains) do
    if MapSet.member?(tainted, name) do
      false
    else
      dom = Map.get(domains, name, [])
      dom != [] and Enum.all?(dom, &is_binary/1)
    end
  end

  defp guaranteed_string_ast?({:bin, "+", l, r}, domains, tainted) do
    (guaranteed_string_ast?(l, domains, tainted) and safe_closed_ast?(r, domains, tainted)) or
      (safe_closed_ast?(l, domains, tainted) and guaranteed_string_ast?(r, domains, tainted))
  end

  defp guaranteed_string_ast?({:ternary, c, t, f}, domains, tainted) do
    safe_closed_ast?(c, domains, tainted) and
      guaranteed_string_ast?(t, domains, tainted) and
      guaranteed_string_ast?(f, domains, tainted)
  end

  defp guaranteed_string_ast?(_, _domains, _tainted), do: false

  defp safe_closed_ast?({:lit, val}, _domains, _tainted), do: val != :unknown
  defp safe_closed_ast?({:var, name}, _domains, _tainted), do: name not in ["_event", "Math", "In"]

  defp safe_closed_ast?({:call, {:var, "In"}, [{:lit, s}]}, _domains, _tainted) when is_binary(s),
    do: true

  defp safe_closed_ast?({:call, {:attr, {:var, "Math"}, fn_name}, [arg]}, domains, tainted)
       when fn_name in ["floor", "ceil", "abs", "round"],
       do: guaranteed_numeric_ast?(arg, domains, tainted)

  defp safe_closed_ast?({:unary, "!", op}, domains, tainted),
    do: safe_closed_ast?(op, domains, tainted)

  defp safe_closed_ast?({:unary, op, opnd}, domains, tainted) when op in ["-", "+"],
    do: guaranteed_numeric_ast?(opnd, domains, tainted)

  defp safe_closed_ast?({:bin, op, l, r}, domains, tainted)
       when op in ["&&", "||", "===", "!==", "==", "!=", "<", "<=", ">", ">="],
       do: safe_closed_ast?(l, domains, tainted) and safe_closed_ast?(r, domains, tainted)

  defp safe_closed_ast?({:bin, "+", l, r}, domains, tainted) do
    (guaranteed_numeric_ast?(l, domains, tainted) and guaranteed_numeric_ast?(r, domains, tainted)) or
      (guaranteed_string_ast?(l, domains, tainted) and safe_closed_ast?(r, domains, tainted)) or
      (safe_closed_ast?(l, domains, tainted) and guaranteed_string_ast?(r, domains, tainted))
  end

  defp safe_closed_ast?({:bin, op, l, r}, domains, tainted) when op in ["-", "*"],
    do: guaranteed_numeric_ast?(l, domains, tainted) and guaranteed_numeric_ast?(r, domains, tainted)

  defp safe_closed_ast?({:bin, op, l, {:lit, n}}, domains, tainted)
       when op in ["/", "%"] and is_number(n) and n != 0,
       do: guaranteed_numeric_ast?(l, domains, tainted)

  defp safe_closed_ast?({:ternary, c, t, f}, domains, tainted),
    do:
      safe_closed_ast?(c, domains, tainted) and
        safe_closed_ast?(t, domains, tainted) and
        safe_closed_ast?(f, domains, tainted)

  defp safe_closed_ast?(_, _domains, _tainted), do: false

  defp fixpoint_data(cfgs, data_edges, live) do
    {live2, changed} =
      Enum.reduce(cfgs, {live, false}, fn cfg, {acc, chg} ->
        cur = Map.fetch!(acc, cfg)

        next =
          Enum.reduce(Map.get(data_edges, cfg, []), cur, fn {dst_cfg, read_pre, kill_set}, c_acc ->
            dst_live = Map.fetch!(acc, dst_cfg)
            needed = MapSet.union(read_pre, MapSet.difference(dst_live, kill_set))
            MapSet.union(c_acc, needed)
          end)

        if MapSet.equal?(next, cur) do
          {acc, chg}
        else
          {Map.put(acc, cfg, next), true}
        end
      end)

    if changed, do: fixpoint_data(cfgs, data_edges, live2), else: live2
  end
end
