defmodule RSC.Compiler do
  @moduledoc """
  On-the-fly compiler from W3C SCXML (`%RSC.IR.Doc{}`) to traceable Canonical
  Flat Mealy FSMs (format `"rct-fsm-v1"`).

  Layer 1 records per-state traceability (`config`, `data`, `history`) and
  per-transition source transition IDs (`fired`), enabling flat-to-SCXML
  use-case translation. Setting `include_ir_schema: true` (default) attaches
  the parsed IR sidecar (`document`, `datamodel`, `hierarchy`,
  `transition_catalog`) for visualization and SCXML reconstruction; setting
  `include_ir_schema: false` emits only lightweight Layer-1 metadata.
  """

  alias RSC.{Domains, Expr, IR, Liveness, Parser, Semantics}
  alias RSC.IR.Doc
  alias RSC.Semantics.Effect

  defmodule Options do
    @moduledoc false
    defstruct domain_overrides: %{},
              include_cycle_ticks: true,
              include_data_advance: true,
              use_liveness: true,
              use_data_liveness: true,
              include_ir_schema: true,
              max_states: 1_000_000

    @type t :: %__MODULE__{
            domain_overrides: map(),
            include_cycle_ticks: boolean(),
            include_data_advance: boolean(),
            use_liveness: boolean(),
            use_data_liveness: boolean(),
            include_ir_schema: boolean(),
            max_states: pos_integer()
          }
  end

  @spec compile_file(Path.t(), Options.t()) :: map()
  def compile_file(path, %Options{} = opts \\ %Options{}) do
    path |> Parser.parse_file() |> compile(opts)
  end

  @spec compile(String.t() | Doc.t(), Options.t()) :: map()
  def compile(xml_text, opts \\ %Options{})

  def compile(xml_text, %Options{} = opts) when is_binary(xml_text) do
    xml_text |> Parser.parse() |> compile(opts)
  end

  def compile(%Doc{} = doc, %Options{} = opts) do
    {:ok, final_st, init_id, init_eff, dm, all_histories} = run_bfs(doc, opts, false)
    sorted_states = Enum.sort_by(final_st.states_out, & &1["state"])

    schema =
      build_schema(doc, dm, all_histories, opts)
      |> Map.put("initial_raised", init_eff.raised_events)
      |> Map.put("reachability_stats", %{
        "reachable_states" => length(sorted_states),
        "total_transitions" => Enum.reduce(sorted_states, 0, &(&2 + length(&1["transitions"]))),
        "unique_configs" => sorted_states |> Enum.map(& &1["config"]) |> Enum.uniq() |> length(),
        "witnessed_source_transitions" => MapSet.size(final_st.witnessed_transitions),
        "total_source_transitions" => map_size(doc.transitions)
      })

    %{
      "format" => "rct-fsm-v1",
      "initial" => init_id,
      "alphabet" => final_st.alphabet |> MapSet.to_list() |> Enum.sort(),
      "states" => sorted_states,
      "schema" => schema
    }
  end

  @doc """
  Fast reachable-state counter using the exact same BFS semantics as `compile/2`,
  omitting formatted state IDs, transition objects, and output JSON construction.
  Returns `{:ok, state_count}` or `{:limit_exceeded, opts.max_states}`.
  """
  @spec count_states(String.t() | Doc.t(), Options.t()) ::
          {:ok, non_neg_integer()} | {:limit_exceeded, pos_integer()}
  def count_states(xml_text, opts \\ %Options{})

  def count_states(xml_text, %Options{} = opts) when is_binary(xml_text) do
    xml_text |> Parser.parse() |> count_states(opts)
  end

  def count_states(%Doc{} = doc, %Options{} = opts) do
    try do
      {:ok, final_st, _init_id, _init_eff, _dm, _all_histories} = run_bfs(doc, opts, true)
      {:ok, map_size(final_st.visited)}
    catch
      {:limit_exceeded, cap} -> {:limit_exceeded, cap}
    end
  end

  defp run_bfs(%Doc{} = doc, %Options{} = opts, count_only?) do
    dm = Domains.analyze(doc, opts.domain_overrides)

    {live_map, all_histories, live_data_map} =
      if opts.use_liveness do
        liveness_res = Liveness.compute_all(doc, dm)
        ldata = if opts.use_data_liveness, do: liveness_res.live_data, else: :all
        {liveness_res.live_history, liveness_res.all_histories, ldata}
      else
        all_h =
          doc.nodes
          |> Map.values()
          |> Enum.filter(&(&1.kind == :history))
          |> Enum.sort_by(& &1.doc_order)
          |> Enum.map(& &1.qpath)

        {:all, all_h, :all}
      end

    all_histories_set = MapSet.new(all_histories)
    all_guard_set = MapSet.new(dm.guard_vars)

    timer_events = find_scheduled_timer_events(doc)
    internal_raised = find_internal_raised_events(doc)

    # Initial state
    {init_cfg, _entry_list, default_entry_states} = Semantics.compute_initial_entry_set(doc)
    init_entry_list =
      init_cfg
      |> Semantics.active_ancestors(doc)
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    init_hist_actions =
      collect_initial_hist_actions(doc, init_entry_list, default_entry_states)

    {init_data_full, init_eff0, _cur_active} =
      Enum.reduce(init_entry_list, {dm.initial_data, %Effect{}, MapSet.new()}, fn qp, {d, e, act} ->
        act1 = MapSet.put(act, qp)
        in_fn_step = make_in_fn_from_active(act1, doc)
        node = Map.fetch!(doc.nodes, qp)

        {d1, e1} =
          Enum.reduce(node.onentry_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn_step, :unknown, ee)
          end)

        {d2, e2} =
          if MapSet.member?(default_entry_states, qp) and node.initial_decl &&
               node.initial_decl.actions != [] do
            Semantics.execute_stmts(node.initial_decl.actions, d1, in_fn_step, :unknown, e1)
          else
            {d1, e1}
          end

        if node.kind == :final and node.parent_qpath != nil do
          parent_node = Map.fetch!(doc.nodes, node.parent_qpath)
          done_ev = "done.state.#{parent_node.local_id}"

          {d2,
           %{
             e2
             | raised_events: e2.raised_events ++ [done_ev],
               emitted_outputs: e2.emitted_outputs ++ ["done #{done_ev}"]
           }, act1}
        else
          {d2, e2, act1}
        end
      end)

    in_fn_init = Semantics.make_in_fn(init_cfg, doc)

    {init_data_full, init_eff1} =
      Enum.reduce(init_hist_actions, {init_data_full, init_eff0}, fn {_h, h_acts}, {d, e} ->
        Semantics.execute_stmts(h_acts, d, in_fn_init, :unknown, e)
      end)

    init_eff = emit_parallel_done_events(init_entry_list, init_cfg, init_eff1, doc)

    init_live_data = live_data_keys_for(live_data_map, all_guard_set, init_cfg)

    init_guard_tuple =
      dm.guard_vars
      |> Enum.filter(&MapSet.member?(init_live_data, &1))
      |> Enum.map(fn k ->
        val = Map.get(init_data_full, k, Map.get(dm.initial_data, k))
        {k, snap_to_domain(val, Map.fetch!(dm.domains, k))}
      end)

    init_live_hist =
      project_live_history(%{}, live_keys_for(live_map, all_histories, all_histories_set, init_cfg))
    init_key = {init_cfg, init_guard_tuple, init_live_hist}
    init_id = if count_only?, do: true, else: format_state_id(init_key)

    display_unknowns = Map.new(dm.display_vars, &{&1, :unknown})
    has_unknown_conds =
      Enum.any?(Map.values(doc.transitions), fn t ->
        t.cond != nil and (Expr.uses_event_data?(t.cond) or Expr.uses_external_call?(t.cond))
      end)

    history_sensitive_tids =
      doc.transitions
      |> Map.values()
      |> Enum.filter(fn t -> Enum.any?(t.resolved_targets, &target_may_read_history?(&1, doc)) end)
      |> MapSet.new(& &1.trans_id)

    ctx = %{
      doc: doc,
      dm: dm,
      live_map: live_map,
      all_histories: all_histories,
      all_histories_set: all_histories_set,
      live_data_map: live_data_map,
      all_guard_set: all_guard_set,
      timer_events: timer_events,
      internal_raised: internal_raised,
      opts: opts,
      count_only: count_only?,
      display_unknowns: display_unknowns,
      has_unknown_conds: has_unknown_conds,
      history_sensitive_tids: history_sensitive_tids,
      doc_tag: :erlang.phash2(doc.nodes),
      cfg_events_cache: %{}
    }

    init_state = %{
      queue: :queue.from_list([init_key]),
      visited: %{init_key => init_id},
      states_out: [],
      alphabet: MapSet.new(),
      witnessed_transitions: MapSet.new(),
      cfg_events_cache: %{}
    }

    final_st = bfs_loop(init_state, ctx)
    {:ok, final_st, init_id, init_eff, dm, all_histories}
  end

  defp bfs_loop(st, ctx) do
    case :queue.out(st.queue) do
      {:empty, _} ->
        st

      {{:value, {cur_cfg, cur_guard_tuple, cur_live_hist} = cur_key}, rest_q} ->
        cur_id = Map.fetch!(st.visited, cur_key)
        cur_data = Map.new(cur_guard_tuple)
        cur_hist = Map.new(cur_live_hist)

        st = %{st | queue: rest_q}

        # Precompute/fetch candidate events for cur_cfg
        {cand_events, st} = get_cfg_events(cur_cfg, st, ctx.doc, ctx.internal_raised)

        # 1. Targeted eventless transitions (_auto)
        {trs_acc, seen_inps, st} =
          case Semantics.select_transitions(cur_cfg, cur_data, nil, ctx.doc, :unknown, false) do
            [] ->
              {[], MapSet.new(), st}

            auto_fired ->
              execute_step_and_enqueue(
                cur_cfg,
                cur_data,
                cur_hist,
                auto_fired,
                :unknown,
                "_auto",
                "eventless",
                %{},
                {[], MapSet.new(), st},
                ctx
              )
          end

        # 2. Explicit events
        in_fn_cur = Semantics.make_in_fn(cur_cfg, ctx.doc)

        {trs_acc, seen_inps, st} =
          Enum.reduce(cand_events, {trs_acc, seen_inps, st}, fn {ev, needs_payload}, acc ->
            ev_kind =
              cond do
                MapSet.member?(ctx.timer_events, ev) -> "timer"
                MapSet.member?(ctx.internal_raised, ev) -> "internal"
                true -> "external"
              end

            if needs_payload and ctx.dm.event_data_domain != [] do
              Enum.reduce(ctx.dm.event_data_domain, acc, fn payload_val, inner_acc ->
                case Semantics.select_transitions(cur_cfg, cur_data, ev, ctx.doc, payload_val) do
                  [] ->
                    inner_acc

                  fired ->
                    lbl = "#{ev} [_event.data=#{encode_val(payload_val)}]"

                    execute_step_and_enqueue(
                      cur_cfg,
                      cur_data,
                      cur_hist,
                      fired,
                      payload_val,
                      lbl,
                      ev_kind,
                      %{"event_name" => ev, "event_data" => payload_val},
                      inner_acc,
                      ctx
                    )
                end
              end)
            else
              case Semantics.select_transitions(cur_cfg, cur_data, ev, ctx.doc, :unknown) do
                [_ | _] = fired ->
                  execute_step_and_enqueue(
                    cur_cfg,
                    cur_data,
                    cur_hist,
                    fired,
                    :unknown,
                    ev,
                    ev_kind,
                    %{},
                    acc,
                    ctx
                  )

                [] ->
                  if ctx.has_unknown_conds do
                    fallback_unknown_guards(cur_cfg, cur_data, cur_hist, ev, ev_kind, in_fn_cur, acc, ctx)
                  else
                    acc
                  end
              end
            end
          end)

        # 3. Continuous cycle-tick transitions (_tick)
        {trs_acc, seen_inps, st} =
          if ctx.opts.include_cycle_ticks do
            case Semantics.select_cycle_tick_transitions(cur_cfg, cur_data, ctx.doc) do
              [] ->
                {trs_acc, seen_inps, st}

              tick_fired ->
                execute_step_and_enqueue(
                  cur_cfg,
                  cur_data,
                  cur_hist,
                  tick_fired,
                  :unknown,
                  "_tick",
                  "cycle_tick",
                  %{},
                  {trs_acc, seen_inps, st},
                  ctx
                )
            end
          else
            {trs_acc, seen_inps, st}
          end

        # 4. Witness data-advance transitions (only for self-updating clock/sensor vars)
        {trs_acc, _seen_inps, st} =
          if ctx.opts.include_data_advance and MapSet.size(ctx.dm.clock_advance_vars) > 0 do
            ctx.dm.clock_advance_vars
            |> MapSet.to_list()
            |> Enum.sort()
            |> Enum.reduce({trs_acc, seen_inps, st}, fn wv, {ta, si, s_acc} ->
              dom = Map.fetch!(ctx.dm.domains, wv)
              cur_val = Map.get(cur_data, wv)

              if length(dom) <= 1 or not Map.has_key?(cur_data, wv) or cur_val not in dom do
                {ta, si, s_acc}
              else
                idx = Enum.find_index(dom, &(&1 == cur_val))
                next_val = Enum.at(dom, rem(idx + 1, length(dom)))

                if next_val == cur_val do
                  {ta, si, s_acc}
                else
                  next_data = Map.put(cur_data, wv, next_val)
                  next_guard_tuple = Enum.map(cur_guard_tuple, fn {k, _} -> {k, Map.fetch!(next_data, k)} end)
                  dst_key = {cur_cfg, next_guard_tuple, cur_live_hist}
                  {dst_id, s_acc2} = ensure_state(dst_key, s_acc, ctx)
                  lbl = "time.advance.#{wv}"

                  if ctx.count_only do
                    add_input_unique(lbl, {ta, si, s_acc2})
                  else
                    tr_obj = %{
                      "input" => lbl,
                      "kind" => "data_advance",
                      "target" => dst_id,
                      "output" => ["assign #{wv}=#{encode_val(next_val)}"],
                      "fired" => [],
                      "advance" => %{"var" => wv, "from" => cur_val, "to" => next_val}
                    }

                    add_tr_unique(tr_obj, {ta, si, %{s_acc2 | alphabet: MapSet.put(s_acc2.alphabet, lbl)}})
                  end
                end
              end
            end)
          else
            {trs_acc, seen_inps, st}
          end

        st_next =
          if ctx.count_only do
            st
          else
            node_json = %{
              "state" => cur_id,
              "config" => cur_cfg,
              "data" => Map.new(cur_guard_tuple),
              "history" => Map.new(cur_live_hist),
              "transitions" => trs_acc
            }

            %{st | states_out: [node_json | st.states_out]}
          end

        bfs_loop(st_next, ctx)
    end
  end

  defp fallback_unknown_guards(cur_cfg, cur_data, cur_hist, ev, ev_kind, in_fn, acc, ctx) do
    doc = ctx.doc

    Enum.reduce(cur_cfg, acc, fn leaf, acc1 ->
      Enum.reduce(IR.ancestors_of(doc, leaf), acc1, fn anc, acc2 ->
        Enum.reduce(Map.fetch!(doc.nodes, anc).transitions, acc2, fn t, acc3 ->
          if t.event && Semantics.event_matches?(t.event, ev) && t.cond &&
               Expr.eval_cond(t.cond, cur_data, in_fn, :unknown) == :unknown do
            lbl = "#{ev} [#{t.cond}]"

            execute_step_and_enqueue(
              cur_cfg,
              cur_data,
              cur_hist,
              [t],
              :unknown,
              lbl,
              ev_kind,
              %{},
              acc3,
              ctx
            )
          else
            acc3
          end
        end)
      end)
    end)
  end

  defp execute_step_and_enqueue(
         src_cfg,
         src_data,
         src_hist,
         fired,
         event_data,
         input_label,
         kind,
         extra_meta,
         {trs_acc, seen_inps, st},
         ctx
       ) do
    doc = ctx.doc
    dm = ctx.dm
    in_fn_pre = Semantics.make_in_fn(src_cfg, doc)
    fired_ids = Enum.map(fired, & &1.trans_id)

    {exit_set, ordered_exits} =
      case Process.get({__MODULE__, :exits, ctx.doc_tag, src_cfg, fired_ids}) do
        nil ->
          es =
            Enum.reduce(fired, MapSet.new(), fn t, acc ->
              MapSet.union(acc, Semantics.compute_exit_set(t, src_cfg, doc))
            end)

          oe = Enum.sort_by(es, &(-Map.fetch!(doc.nodes, &1).doc_order))
          res = {es, oe}
          Process.put({__MODULE__, :exits, ctx.doc_tag, src_cfg, fired_ids}, res)
          res

        cached ->
          cached
      end

    witnessed =
      Enum.reduce(fired, st.witnessed_transitions, &MapSet.put(&2, &1.trans_id))

    st = %{st | witnessed_transitions: witnessed}

    new_hist_full = Semantics.record_history_on_exit(exit_set, src_cfg, src_hist, doc)

    targets_have_history =
      Enum.any?(fired_ids, &MapSet.member?(ctx.history_sensitive_tids, &1))

    {new_cfg, entry_list, default_entry_states, default_hist_actions} =
      if not targets_have_history do
        case Process.get({__MODULE__, :entry, ctx.doc_tag, src_cfg, fired_ids}) do
          nil ->
            res = Semantics.compute_entry_set(fired, exit_set, src_cfg, %{}, doc)
            Process.put({__MODULE__, :entry, ctx.doc_tag, src_cfg, fired_ids}, res)
            res

          cached ->
            cached
        end
      else
        Semantics.compute_entry_set(fired, exit_set, src_cfg, new_hist_full, doc)
      end

    work_data = Map.merge(ctx.display_unknowns, src_data)
    active_pre = Semantics.active_ancestors(src_cfg, doc)

    # 1. onexit (remove each state from active configuration after its onexit runs)
    {d1, e1, active_after_exit} =
      Enum.reduce(ordered_exits, {work_data, %Effect{}, active_pre}, fn qp, {d, e, act} ->
        in_fn_step = make_in_fn_from_active(act, doc)
        node = Map.fetch!(doc.nodes, qp)

        {da, ea} =
          Enum.reduce(node.onexit_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn_step, event_data, ee)
          end)

        {da, ea, MapSet.delete(act, qp)}
      end)

    # 2. transition actions
    {d2, e2} =
      fired
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.reduce({d1, e1}, fn t, {d, e} ->
        Semantics.execute_stmts(t.actions, d, in_fn_pre, event_data, e)
      end)

    guard_var_set = MapSet.new(dm.guard_vars)

    pre_open_locs =
      e2.open_assignments
      |> Enum.map(&elem(&1, 0))
      |> Enum.filter(&(&1 != "__if_cond__" and MapSet.member?(guard_var_set, &1)))
      |> Enum.uniq()

    pre_branches = expand_open_branches(pre_open_locs, input_label, d2, dm)

    # 3. onentry + default history actions per pre-branch
    in_fn_post = Semantics.make_in_fn(new_cfg, doc)

    branch_dicts =
      Enum.flat_map(pre_branches, fn {pre_lbl, pre_d} ->
        {d3, e3_entry, _active_post} =
          Enum.reduce(entry_list, {pre_d, e2, active_after_exit}, fn qp, {d, e, act} ->
            act1 = MapSet.put(act, qp)
            in_fn_step = make_in_fn_from_active(act1, doc)
            node = Map.fetch!(doc.nodes, qp)

            {da, ea} =
              Enum.reduce(node.onentry_blocks, {d, e}, fn blk, {dd, ee} ->
                Semantics.execute_stmts(blk, dd, in_fn_step, event_data, ee)
              end)

            {db, eb} =
              if MapSet.member?(default_entry_states, qp) and node.initial_decl &&
                   node.initial_decl.actions != [] do
                Semantics.execute_stmts(node.initial_decl.actions, da, in_fn_step, event_data, ea)
              else
                {da, ea}
              end

            if node.kind == :final and node.parent_qpath != nil do
              parent_node = Map.fetch!(doc.nodes, node.parent_qpath)
              done_ev = "done.state.#{parent_node.local_id}"

              {db,
               %{
                 eb
                 | raised_events: eb.raised_events ++ [done_ev],
                   emitted_outputs: eb.emitted_outputs ++ ["done #{done_ev}"]
               }, act1}
            else
              {db, eb, act1}
            end
          end)

        e3 = emit_parallel_done_events(entry_list, new_cfg, e3_entry, doc)

        {d4, eff} =
          Enum.reduce(default_hist_actions, {d3, e3}, fn {_h, h_acts}, {d, e} ->
            Semantics.execute_stmts(h_acts, d, in_fn_post, event_data, e)
          end)

        post_open_locs =
          eff.open_assignments
          |> Enum.map(&elem(&1, 0))
          |> Enum.filter(&(&1 != "__if_cond__" and MapSet.member?(guard_var_set, &1)))
          |> Enum.reject(&(&1 in pre_open_locs))
          |> Enum.uniq()

        expand_open_branches(post_open_locs, pre_lbl, d4, dm)
        |> Enum.map(fn {lbl, d_final} -> {lbl, d_final, eff} end)
      end)

    target_live_keys =
      live_keys_for(ctx.live_map, ctx.all_histories, ctx.all_histories_set, new_cfg)

    new_live_hist = project_live_history(new_hist_full, target_live_keys)

    target_live_data = live_data_keys_for(ctx.live_data_map, ctx.all_guard_set, new_cfg)
    live_guard_vars = Enum.filter(dm.guard_vars, &MapSet.member?(target_live_data, &1))

    Enum.reduce(branch_dicts, {trs_acc, seen_inps, st}, fn {lbl, d_map, eff}, {ta, si, s_acc} ->
      next_guard_tuple =
        Enum.map(live_guard_vars, fn k ->
          {k, snap_to_domain(Map.fetch!(d_map, k), Map.fetch!(dm.domains, k))}
        end)

      dst_key = {new_cfg, next_guard_tuple, new_live_hist}
      {dst_id, s_acc2} = ensure_state(dst_key, s_acc, ctx)

      if ctx.count_only do
        add_input_unique(lbl, {ta, si, s_acc2})
      else
        tr_obj =
          %{
            "input" => lbl,
            "kind" => kind,
            "target" => dst_id,
            "output" => eff.emitted_outputs,
            "fired" => fired_ids
          }
          |> maybe_put_map("raised", if(eff.raised_events != [], do: eff.raised_events, else: nil))
          |> Map.merge(extra_meta)

        add_tr_unique(tr_obj, {ta, si, %{s_acc2 | alphabet: MapSet.put(s_acc2.alphabet, lbl)}})
      end
    end)
  end

  defp expand_open_branches([], lbl, data, _dm), do: [{lbl, data}]

  defp expand_open_branches(locs, base_lbl, data, dm) do
    combos =
      Enum.reduce(locs, [%{}], fn loc, acc ->
        dom = Map.fetch!(dm.domains, loc)
        for c <- acc, val <- dom, do: Map.put(c, loc, val)
      end)

    Enum.map(combos, fn c ->
      d_copy = Map.merge(data, c)

      lbl =
        if length(combos) == 1 do
          base_lbl
        else
          cond_str =
            c
            |> Enum.sort_by(&elem(&1, 0))
            |> Enum.map_join(" && ", fn {k, v} -> "#{k}=#{encode_val(v)}" end)

          "#{base_lbl} [#{cond_str}]"
        end

      {lbl, d_copy}
    end)
  end

  defp target_may_read_history?(qp, doc, visited \\ MapSet.new()) do
    if MapSet.member?(visited, qp) do
      false
    else
      node = Map.fetch!(doc.nodes, qp)
      v2 = MapSet.put(visited, qp)

      cond do
        node.kind == :history ->
          true

        node.kind == :parallel ->
          Enum.any?(node.children, &target_may_read_history?(&1, doc, v2))

        IR.is_compound?(doc, qp) and node.initial_decl ->
          Enum.any?(node.initial_decl.resolved_targets, &target_may_read_history?(&1, doc, v2))

        true ->
          false
      end
    end
  end

  defp ensure_state(key, st, ctx) do
    case Map.get(st.visited, key) do
      nil ->
        n = map_size(st.visited)

        if n >= ctx.opts.max_states do
          if ctx.count_only do
            throw({:limit_exceeded, ctx.opts.max_states})
          else
            raise "State space limit (#{ctx.opts.max_states}) exceeded while compiling #{inspect(ctx.doc.name)}"
          end
        end

        id = if ctx.count_only, do: true, else: format_state_id(key)
        st2 = %{st | visited: Map.put(st.visited, key, id), queue: :queue.in(key, st.queue)}
        {id, st2}

      id ->
        {id, st}
    end
  end

  defp add_input_unique(inp, {ta, si, st}) do
    if MapSet.member?(si, inp) do
      {ta, si, st}
    else
      {ta, MapSet.put(si, inp), st}
    end
  end

  defp add_tr_unique(tr, {ta, si, st}) do
    inp = tr["input"]

    if MapSet.member?(si, inp) do
      {ta, si, st}
    else
      {ta ++ [tr], MapSet.put(si, inp), st}
    end
  end

  defp maybe_put_map(m, _k, nil), do: m
  defp maybe_put_map(m, k, v), do: Map.put(m, k, v)

  defp get_cfg_events(cfg, st, doc, internal_raised) do
    case Map.get(st.cfg_events_cache, cfg) do
      nil ->
        ev_names = collect_event_descriptors_at_cfg(cfg, doc, internal_raised)

        res =
          Enum.map(ev_names, fn ev ->
            needs_payload =
              Enum.any?(cfg, fn leaf ->
                Enum.any?(IR.ancestors_of(doc, leaf), fn anc ->
                  Enum.any?(Map.fetch!(doc.nodes, anc).transitions, fn t ->
                    t.event && Semantics.event_matches?(t.event, ev) &&
                      (Expr.uses_event_data?(t.cond) or
                         Enum.any?(t.actions, &stmt_uses_event_data?/1))
                  end)
                end)
              end)

            {ev, needs_payload}
          end)

        {res, %{st | cfg_events_cache: Map.put(st.cfg_events_cache, cfg, res)}}

      cached ->
        {cached, st}
    end
  end

  defp stmt_uses_event_data?({:assign, _, expr}), do: Expr.uses_event_data?(expr)

  defp stmt_uses_event_data?({:if, brs}) do
    Enum.any?(brs, fn {c, body} ->
      Expr.uses_event_data?(c) or Enum.any?(body, &stmt_uses_event_data?/1)
    end)
  end

  defp stmt_uses_event_data?(_), do: false

  defp collect_event_descriptors_at_cfg(cfg, doc, internal_raised) do
    {evs, seen} =
      Enum.reduce(cfg, {[], MapSet.new()}, fn leaf, acc ->
        Enum.reduce(IR.ancestors_of(doc, leaf), acc, fn anc, acc2 ->
          Enum.reduce(Map.fetch!(doc.nodes, anc).transitions, acc2, fn t, acc3 ->
            if is_nil(t.event) do
              acc3
            else
              Enum.reduce(String.split(t.event), acc3, fn desc, {el, ss} ->
                if desc in ["*", ".*"] or String.ends_with?(desc, ".*") or MapSet.member?(ss, desc) do
                  {el, ss}
                else
                  {el ++ [desc], MapSet.put(ss, desc)}
                end
              end)
            end
          end)
        end)
      end)

    cfg_set = MapSet.new(cfg)

    {evs_done, seen_done} =
      Enum.reduce(cfg, {evs, seen}, fn leaf, {el, ss} ->
        node = Map.fetch!(doc.nodes, leaf)

        if node.kind == :final and node.parent_qpath != nil do
          parent_node = Map.fetch!(doc.nodes, node.parent_qpath)
          done_ev = "done.state.#{parent_node.local_id}"

          {el1, ss1} =
            if MapSet.member?(ss, done_ev) do
              {el, ss}
            else
              {el ++ [done_ev], MapSet.put(ss, done_ev)}
            end

          add_parallel_done_descriptors(parent_node.parent_qpath, cfg_set, doc, el1, ss1)
        else
          {el, ss}
        end
      end)

    {evs_final, _} =
      internal_raised
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.reduce({evs_done, seen_done}, fn ev, {el, ss} ->
        if MapSet.member?(ss, ev) do
          {el, ss}
        else
          matched? =
            Enum.any?(cfg, fn leaf ->
              Enum.any?(IR.ancestors_of(doc, leaf), fn anc ->
                Enum.any?(Map.fetch!(doc.nodes, anc).transitions, fn t ->
                  not is_nil(t.event) and Semantics.event_matches?(t.event, ev)
                end)
              end)
            end)

          if matched? do
            {el ++ [ev], MapSet.put(ss, ev)}
          else
            {el, ss}
          end
        end
      end)

    evs_final
  end

  defp add_parallel_done_descriptors(nil, _cfg_set, _doc, el, ss), do: {el, ss}

  defp add_parallel_done_descriptors(par_qp, cfg_set, doc, el, ss) do
    par_node = Map.fetch!(doc.nodes, par_qp)

    if par_node.kind == :parallel and par_node.children != [] and
         Enum.all?(par_node.children, &in_final_state?(&1, cfg_set, doc)) do
      done_ev = "done.state.#{par_node.local_id}"

      {el1, ss1} =
        if MapSet.member?(ss, done_ev) do
          {el, ss}
        else
          {el ++ [done_ev], MapSet.put(ss, done_ev)}
        end

      add_parallel_done_descriptors(par_node.parent_qpath, cfg_set, doc, el1, ss1)
    else
      {el, ss}
    end
  end

  defp find_scheduled_timer_events(doc) do
    all_stmts(doc) |> scan_timers(MapSet.new())
  end

  defp scan_timers(stmts, acc) do
    Enum.reduce(stmts, acc, fn
      {:send, m}, a ->
        if (m[:delay] != nil or m[:delayexpr] != nil) and m[:event] != nil do
          MapSet.put(a, m[:event])
        else
          a
        end

      {:if, brs}, a ->
        Enum.reduce(brs, a, fn {_c, body}, aa -> scan_timers(body, aa) end)

      _, a ->
        a
    end)
  end

  defp find_internal_raised_events(doc) do
    s1 = all_stmts(doc) |> scan_raised(MapSet.new())

    Enum.reduce(Map.values(doc.nodes), s1, fn node, acc ->
      if node.kind == :final and node.parent_qpath != nil do
        parent_node = Map.fetch!(doc.nodes, node.parent_qpath)
        acc1 = MapSet.put(acc, "done.state.#{parent_node.local_id}")
        add_parallel_ancestors_done(parent_node.parent_qpath, doc, acc1)
      else
        acc
      end
    end)
  end

  defp add_parallel_ancestors_done(nil, _doc, acc), do: acc

  defp add_parallel_ancestors_done(qp, doc, acc) do
    node = Map.fetch!(doc.nodes, qp)

    if node.kind == :parallel do
      acc1 = MapSet.put(acc, "done.state.#{node.local_id}")
      add_parallel_ancestors_done(node.parent_qpath, doc, acc1)
    else
      acc
    end
  end

  defp emit_parallel_done_events(entry_list, cfg, %Effect{} = eff, doc) do
    cfg_set = MapSet.new(cfg)

    {eff_out, _seen_pars} =
      Enum.reduce(entry_list, {eff, MapSet.new()}, fn qp, {e_acc, seen_pars} ->
        node = Map.fetch!(doc.nodes, qp)

        if node.kind == :final and node.parent_qpath != nil do
          parent_node = Map.fetch!(doc.nodes, node.parent_qpath)
          emit_for_parallel_ancestors(parent_node.parent_qpath, cfg_set, doc, e_acc, seen_pars)
        else
          {e_acc, seen_pars}
        end
      end)

    eff_out
  end

  defp emit_for_parallel_ancestors(nil, _cfg_set, _doc, eff, seen_pars), do: {eff, seen_pars}

  defp emit_for_parallel_ancestors(par_qp, cfg_set, doc, eff, seen_pars) do
    par_node = Map.fetch!(doc.nodes, par_qp)

    if par_node.kind == :parallel and par_node.children != [] and
         Enum.all?(par_node.children, &in_final_state?(&1, cfg_set, doc)) do
      {eff2, seen2} =
        if MapSet.member?(seen_pars, par_qp) do
          {eff, seen_pars}
        else
          done_ev = "done.state.#{par_node.local_id}"

          {%{
             eff
             | raised_events: eff.raised_events ++ [done_ev],
               emitted_outputs: eff.emitted_outputs ++ ["done #{done_ev}"]
           }, MapSet.put(seen_pars, par_qp)}
        end

      emit_for_parallel_ancestors(par_node.parent_qpath, cfg_set, doc, eff2, seen2)
    else
      {eff, seen_pars}
    end
  end

  defp make_in_fn_from_active(active_set, doc) do
    active_locals =
      Enum.reduce(active_set, MapSet.new(), fn qp, acc ->
        MapSet.put(acc, Map.fetch!(doc.nodes, qp).local_id)
      end)

    fn name ->
      MapSet.member?(active_set, name) or MapSet.member?(active_locals, name)
    end
  end

  defp collect_initial_hist_actions(doc, entry_list, default_entry_states) do
    roots =
      doc.initial_resolved ++
        Enum.flat_map(entry_list, fn qp ->
          node = Map.fetch!(doc.nodes, qp)

          if MapSet.member?(default_entry_states, qp) and node.initial_decl do
            node.initial_decl.resolved_targets
          else
            []
          end
        end)

    {acts, _vis} = collect_hist_actions_walk(roots, doc, [], MapSet.new())
    acts
  end

  defp collect_hist_actions_walk([], _doc, acc, vis), do: {acc, vis}

  defp collect_hist_actions_walk([qp | rest], doc, acc, vis) do
    if MapSet.member?(vis, qp) do
      collect_hist_actions_walk(rest, doc, acc, vis)
    else
      vis1 = MapSet.put(vis, qp)
      node = Map.fetch!(doc.nodes, qp)

      case node.kind do
        :history ->
          case node.transitions do
            [def_t | _] ->
              acc1 = if def_t.actions != [], do: acc ++ [{qp, def_t.actions}], else: acc
              {acc2, vis2} = collect_hist_actions_walk(def_t.resolved_targets, doc, acc1, vis1)
              collect_hist_actions_walk(rest, doc, acc2, vis2)

            [] ->
              collect_hist_actions_walk(rest, doc, acc, vis1)
          end

        _ ->
          collect_hist_actions_walk(rest, doc, acc, vis1)
      end
    end
  end

  defp in_final_state?(state_qp, cfg_set, doc) do
    node = Map.fetch!(doc.nodes, state_qp)

    case node.kind do
      :state ->
        Enum.any?(node.children, fn ch ->
          Map.fetch!(doc.nodes, ch).kind == :final and MapSet.member?(cfg_set, ch)
        end)

      :parallel ->
        node.children != [] and Enum.all?(node.children, &in_final_state?(&1, cfg_set, doc))

      _ ->
        false
    end
  end

  defp scan_raised(stmts, acc) do
    Enum.reduce(stmts, acc, fn
      {:raise, ev}, a ->
        MapSet.put(a, ev)

      {:send, m}, a ->
        if is_nil(m[:delay]) and is_nil(m[:delayexpr]) and m[:event] != nil and
             (is_nil(m[:target]) or m[:target] == "#_internal") do
          MapSet.put(a, m[:event])
        else
          a
        end

      {:if, brs}, a ->
        Enum.reduce(brs, a, fn {_c, body}, aa -> scan_raised(body, aa) end)

      _, a ->
        a
    end)
  end

  defp all_stmts(doc) do
    Enum.flat_map(Map.values(doc.transitions), & &1.actions) ++
      Enum.flat_map(Map.values(doc.nodes), fn n ->
        Enum.concat(n.onentry_blocks) ++
          Enum.concat(n.onexit_blocks) ++
          if(n.initial_decl, do: n.initial_decl.actions, else: [])
      end)
  end

  defp live_keys_for(_live_map, [], _all_set, _cfg), do: MapSet.new()
  defp live_keys_for(:all, _all_h, all_set, _cfg), do: all_set

  defp live_keys_for(live_map, _all_h, _all_set, cfg) do
    case Map.fetch(live_map, cfg) do
      {:ok, keys} ->
        keys

      :error ->
        raise "Reachable configuration #{inspect(cfg)} missing from Liveness control-configuration graph"
    end
  end

  defp live_data_keys_for(:all, all_guard_set, _cfg), do: all_guard_set

  defp live_data_keys_for(live_data_map, _all_guard_set, cfg) do
    case Map.fetch(live_data_map, cfg) do
      {:ok, keys} ->
        keys

      :error ->
        raise "Reachable configuration #{inspect(cfg)} missing from Liveness data-liveness graph"
    end
  end

  defp project_live_history(full_hist, live_keys) do
    live_keys
    |> MapSet.to_list()
    |> Enum.sort()
    |> Enum.flat_map(fn h ->
      case Map.get(full_hist, h) do
        [_ | _] = vals -> [{h, vals}]
        _ -> []
      end
    end)
  end

  defp format_state_id({cfg, guard_data, live_hist}) do
    c_part = "C[" <> Enum.join(cfg, ",") <> "]"

    parts =
      [c_part] ++
        if(guard_data != [],
          do: ["D[" <> Enum.map_join(guard_data, ",", fn {k, v} -> "#{k}=#{encode_val(v)}" end) <> "]"],
          else: []
        ) ++
        if(live_hist != [],
          do: ["H[" <> Enum.map_join(live_hist, ",", fn {h, vals} -> "#{h}=#{Enum.join(vals, "+")}" end) <> "]"],
          else: []
        )

    Enum.join(parts, "|")
  end

  defp encode_val(true), do: "true"
  defp encode_val(false), do: "false"
  defp encode_val(v) when is_binary(v), do: "'#{v}'"
  defp encode_val(v), do: to_string(v)

  defp snap_to_domain(val, domain) do
    if val in domain do
      val
    else
      num_dom = Enum.filter(domain, &is_number/1)

      if num_dom != [] and is_number(val) do
        # Preserve > 0 sign boundary so `v > 0` guards never flip from true to false
        pool =
          if val > 0 do
            pos = Enum.filter(num_dom, &(&1 > 0))
            if pos != [], do: pos, else: num_dom
          else
            num_dom
          end

        Enum.min_by(pool, &{abs(&1 - val), &1})
      else
        List.first(domain, val)
      end
    end
  end

  def build_schema(doc, dm, all_histories, opts \\ %Options{}) do
    hierarchy =
      doc.nodes
      |> Map.values()
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.map(fn n ->
        init_obj =
          if n.initial_decl do
            %{
              "style" => Atom.to_string(n.initial_decl.style),
              "raw_targets" => n.initial_decl.raw_targets,
              "resolved_targets" => n.initial_decl.resolved_targets,
              "trans_type" => n.initial_decl.trans_type,
              "actions" => Enum.map(n.initial_decl.actions, &serialize_stmt_ir/1)
            }
          else
            nil
          end

        %{
          "qpath" => n.qpath,
          "local_id" => n.local_id,
          "anonymous" => n.anonymous,
          "kind" => Atom.to_string(n.kind),
          "history_type" => if(n.history_type, do: Atom.to_string(n.history_type), else: nil),
          "parent_qpath" => n.parent_qpath,
          "doc_order" => n.doc_order,
          "child_order" => n.child_order,
          "initial" => init_obj,
          "onentry_blocks" => Enum.map(n.onentry_blocks, fn blk -> Enum.map(blk, &serialize_stmt_ir/1) end),
          "onexit_blocks" => Enum.map(n.onexit_blocks, fn blk -> Enum.map(blk, &serialize_stmt_ir/1) end),
          "children" => n.children,
          "transition_ids" => Enum.map(n.transitions, & &1.trans_id),
          "donedata_expr" => n.donedata_expr
        }
      end)

    transition_catalog =
      doc.transitions
      |> Map.values()
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.map(fn t ->
        %{
          "trans_id" => t.trans_id,
          "source_qpath" => t.source_qpath,
          "doc_order" => t.doc_order,
          "child_index" => t.child_index,
          "event" => t.event,
          "cond" => t.cond,
          "raw_targets" => t.raw_targets,
          "resolved_targets" => t.resolved_targets,
          "trans_type" => t.trans_type,
          "actions" => Enum.map(t.actions, &serialize_stmt_ir/1)
        }
      end)

    base_schema = %{
      "schema_version" => "1.0",
      "domains" => %{
        "guard_vars" => dm.guard_vars,
        "display_vars" => dm.display_vars,
        "mutable_guard_vars" => dm.mutable_guard_vars,
        "variable_domains" => dm.domains,
        "witness_vars" => dm.witness_vars |> MapSet.to_list() |> Enum.sort(),
        "clock_advance_vars" => dm.clock_advance_vars |> MapSet.to_list() |> Enum.sort(),
        "event_data_domain" => dm.event_data_domain,
        "open_assign_vars" => dm.open_assign_vars
      },
      "histories" => all_histories,
      "options" => %{
        "include_cycle_ticks" => opts.include_cycle_ticks,
        "include_data_advance" => opts.include_data_advance,
        "include_ir_schema" => opts.include_ir_schema
      }
    }

    if opts.include_ir_schema do
      Map.merge(base_schema, %{
        "document" => %{
          "name" => doc.name,
          "version" => doc.version,
          "datamodel_lang" => doc.datamodel_lang,
          "xmlns" => doc.xmlns,
          "initial_attr" => doc.initial_attr,
          "initial_resolved" => doc.initial_resolved,
          "root_children" => doc.root_children,
          "root_script" => doc.root_script
        },
        "datamodel" => Enum.map(doc.datamodel, &%{"id" => &1.id, "expr" => &1.expr}),
        "hierarchy" => hierarchy,
        "transition_catalog" => transition_catalog
      })
    else
      base_schema
    end
  end

  defp serialize_stmt_ir({:assign, loc, expr}), do: %{"op" => "assign", "location" => loc, "expr" => expr}

  defp serialize_stmt_ir({:if, brs}) do
    %{
      "op" => "if",
      "branches" =>
        Enum.map(brs, fn {c, body} ->
          %{"cond" => c, "body" => Enum.map(body, &serialize_stmt_ir/1)}
        end)
    }
  end

  defp serialize_stmt_ir({:send, m}) do
    %{
      "op" => "send",
      "event" => m[:event],
      "eventexpr" => m[:eventexpr],
      "delay" => m[:delay],
      "delayexpr" => m[:delayexpr],
      "sendid" => m[:sendid],
      "target" => m[:target],
      "type" => m[:type],
      "content_expr" => m[:content_expr],
      "content_text" => m[:content_text]
    }
  end

  defp serialize_stmt_ir({:cancel, sendid}), do: %{"op" => "cancel", "sendid" => sendid}
  defp serialize_stmt_ir({:raise, event}), do: %{"op" => "raise", "event" => event}
  defp serialize_stmt_ir({:log, label, expr}), do: %{"op" => "log", "label" => label, "expr" => expr}
  defp serialize_stmt_ir({:script, code}), do: %{"op" => "script", "code" => code}
end
