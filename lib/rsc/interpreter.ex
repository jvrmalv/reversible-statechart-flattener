defmodule RSC.Interpreter do
  @moduledoc """
  Functional concrete W3C SCXML Reference Interpreter executing all variables
  (including display-only variables), timers, internal queue, and full trace.
  """

  alias RSC.{Expr, Semantics}
  alias RSC.IR.Doc
  alias RSC.Semantics.Effect

  defstruct [
    :doc,
    data: %{},
    config: [],
    history_map: %{},
    active_timers: %{},
    internal_queue: [],
    trace: []
  ]

  @type t :: %__MODULE__{
          doc: Doc.t(),
          data: map(),
          config: [String.t()],
          history_map: map(),
          active_timers: map(),
          internal_queue: [String.t()],
          trace: [map()]
        }

  @spec new(Doc.t()) :: t()
  def new(%Doc{} = doc) do
    init_data =
      Enum.reduce(doc.datamodel, %{}, fn decl, acc ->
        val =
          if decl.expr != nil do
            case Expr.eval(decl.expr, acc) do
              :unknown -> 0
              v -> v
            end
          else
            nil
          end

        Map.put(acc, decl.id, val)
      end)

    {new_cfg, _entry_list, default_entry_states} = Semantics.compute_initial_entry_set(doc)
    init_entry_list =
      new_cfg
      |> Semantics.active_ancestors(doc)
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    init_hist_actions =
      collect_initial_hist_actions(doc, init_entry_list, default_entry_states)

    {data2, eff0, _cur_active} =
      Enum.reduce(init_entry_list, {init_data, %Effect{}, MapSet.new()}, fn qp, {d, e, act} ->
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

    in_fn = Semantics.make_in_fn(new_cfg, doc)

    {data2, eff1} =
      Enum.reduce(init_hist_actions, {data2, eff0}, fn {_h_qp, h_acts}, {d, e} ->
        Semantics.execute_stmts(h_acts, d, in_fn, :unknown, e)
      end)

    eff = emit_parallel_done_events(init_entry_list, new_cfg, eff1, doc)

    timers = apply_timers(%{}, eff)

    %__MODULE__{
      doc: doc,
      data: data2,
      config: new_cfg,
      history_map: %{},
      active_timers: timers,
      internal_queue: eff.raised_events,
      trace: []
    }
  end

  defp apply_timers(timers, %Effect{} = eff) do
    t1 = Enum.reduce(eff.cancelled_timers, timers, &Map.delete(&2, &1))
    Map.merge(t1, eff.scheduled_timers)
  end

  @spec step_event(t(), String.t(), term(), map()) :: {:ok, map(), t()} | :no_transition
  def step_event(%__MODULE__{} = interp, event, payload \\ :unknown, open_overrides \\ %{}) do
    case Semantics.select_transitions(interp.config, interp.data, event, interp.doc, payload) do
      [] -> :no_transition
      trans -> {:ok, _, _} = execute_microstep(interp, trans, event, :event, payload, open_overrides)
    end
  end

  @spec step_auto(t()) :: {:ok, map(), t()} | :no_transition
  def step_auto(%__MODULE__{} = interp) do
    case Semantics.select_transitions(interp.config, interp.data, nil, interp.doc) do
      [_ | _] = trans ->
        execute_microstep(interp, trans, "_auto", :eventless, :unknown)

      [] ->
        drain_internal_queue(interp)
    end
  end

  @spec step_internal(t(), String.t()) :: {:ok, map(), t()} | :no_transition
  def step_internal(%__MODULE__{} = interp, event_name) do
    # Consume the named internal event from internal_queue (if present) and fire it
    new_queue =
      case Enum.split_while(interp.internal_queue, &(&1 != event_name)) do
        {before, [_match | after_match]} -> before ++ after_match
        _ -> interp.internal_queue
      end

    interp2 = %{interp | internal_queue: new_queue}

    case Semantics.select_transitions(interp2.config, interp2.data, event_name, interp2.doc) do
      [_ | _] = trans -> execute_microstep(interp2, trans, event_name, :internal, :unknown)
      [] -> :no_transition
    end
  end

  defp drain_internal_queue(%__MODULE__{internal_queue: []} = _interp), do: :no_transition

  defp drain_internal_queue(%__MODULE__{internal_queue: [ev | rest]} = interp) do
    interp2 = %{interp | internal_queue: rest}

    case Semantics.select_transitions(interp2.config, interp2.data, ev, interp2.doc) do
      [_ | _] = trans -> execute_microstep(interp2, trans, ev, :internal, :unknown)
      [] -> drain_internal_queue(interp2)
    end
  end

  @spec step_tick(t()) :: {:ok, map(), t()} | :no_transition
  def step_tick(%__MODULE__{} = interp) do
    case Semantics.select_cycle_tick_transitions(interp.config, interp.data, interp.doc) do
      [] -> :no_transition
      trans -> execute_microstep(interp, trans, "_tick", :cycle_tick, :unknown)
    end
  end

  @spec fire_timer(t(), String.t()) :: {:ok, map(), t()} | :no_transition
  def fire_timer(%__MODULE__{} = interp, timer_event) do
    case Semantics.select_transitions(interp.config, interp.data, timer_event, interp.doc) do
      [] ->
        :no_transition

      trans ->
        timers2 =
          interp.active_timers
          |> Enum.reject(fn {_k, v} -> v.event == timer_event end)
          |> Map.new()

        execute_microstep(%{interp | active_timers: timers2}, trans, timer_event, :timer, :unknown)
    end
  end

  @spec run_macrostep(t(), String.t(), term(), non_neg_integer()) :: {[map()], t()}
  def run_macrostep(%__MODULE__{} = interp, event, payload \\ :unknown, max_microsteps \\ 50) do
    case step_event(interp, event, payload) do
      :no_transition ->
        {[], interp}

      {:ok, first_res, interp1} ->
        do_macro_loop(interp1, [first_res], max_microsteps)
    end
  end

  defp do_macro_loop(interp, acc, 0), do: {Enum.reverse(acc), interp}

  defp do_macro_loop(interp, acc, left) do
    case step_auto(interp) do
      :no_transition -> {Enum.reverse(acc), interp}
      {:ok, res, interp2} -> do_macro_loop(interp2, [res | acc], left - 1)
    end
  end

  defp execute_microstep(interp, transitions, event_label, kind, event_data, open_overrides \\ %{}) do
    doc = interp.doc
    prev_cfg = interp.config
    in_fn_pre = Semantics.make_in_fn(prev_cfg, doc)

    exit_set =
      Enum.reduce(transitions, MapSet.new(), fn t, acc ->
        MapSet.union(acc, Semantics.compute_exit_set(t, prev_cfg, doc))
      end)

    ordered_exits = Enum.sort_by(exit_set, &(-Map.fetch!(doc.nodes, &1).doc_order))
    new_hist = Semantics.record_history_on_exit(exit_set, prev_cfg, interp.history_map, doc)

    {new_cfg, entry_list, default_entry_states, default_hist_actions} =
      Semantics.compute_entry_set(transitions, exit_set, prev_cfg, new_hist, doc)

    active_pre = Semantics.active_ancestors(prev_cfg, doc)

    # 1. onexit (remove each state from active configuration after its onexit runs)
    {d1, e1, active_after_exit} =
      Enum.reduce(ordered_exits, {interp.data, %Effect{}, active_pre}, fn qp, {d, e, act} ->
        in_fn_step = make_in_fn_from_active(act, doc)
        node = Map.fetch!(doc.nodes, qp)

        {da, ea} =
          Enum.reduce(node.onexit_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn_step, event_data, ee, open_overrides)
          end)

        {da, ea, MapSet.delete(act, qp)}
      end)

    # 2. transition actions
    {d2, e2} =
      transitions
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.reduce({d1, e1}, fn t, {d, e} ->
        Semantics.execute_stmts(t.actions, d, in_fn_pre, event_data, e, open_overrides)
      end)

    # 3. onentry (add each entered state to active configuration before its onentry runs)
    in_fn_post = Semantics.make_in_fn(new_cfg, doc)

    {d3, e3_entry, _active_post} =
      Enum.reduce(entry_list, {d2, e2, active_after_exit}, fn qp, {d, e, act} ->
        act1 = MapSet.put(act, qp)
        in_fn_step = make_in_fn_from_active(act1, doc)
        node = Map.fetch!(doc.nodes, qp)

        {da, ea} =
          Enum.reduce(node.onentry_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn_step, event_data, ee, open_overrides)
          end)

        {db, eb} =
          if MapSet.member?(default_entry_states, qp) and node.initial_decl &&
               node.initial_decl.actions != [] do
            Semantics.execute_stmts(node.initial_decl.actions, da, in_fn_step, event_data, ea, open_overrides)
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

    {d4, e4} =
      Enum.reduce(default_hist_actions, {d3, e3}, fn {_h_qp, h_acts}, {d, e} ->
        Semantics.execute_stmts(h_acts, d, in_fn_post, event_data, e)
      end)

    timers2 = apply_timers(interp.active_timers, e4)
    queue2 = interp.internal_queue ++ e4.raised_events

    step_res = %{
      event: event_label,
      kind: kind,
      prev_config: prev_cfg,
      next_config: new_cfg,
      fired_transitions: Enum.map(transitions, & &1.trans_id),
      outputs: e4.emitted_outputs,
      raised_events: e4.raised_events,
      active_timers: timers2,
      data_snapshot: d4
    }

    interp2 = %{
      interp
      | data: d4,
        config: new_cfg,
        history_map: new_hist,
        active_timers: timers2,
        internal_queue: queue2,
        trace: interp.trace ++ [step_res]
    }

    {:ok, step_res, interp2}
  end

  @spec active_local_leaves(t()) :: [String.t()]
  def active_local_leaves(%__MODULE__{doc: doc, config: cfg}) do
    Enum.map(cfg, &Map.fetch!(doc.nodes, &1).local_id)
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
end
