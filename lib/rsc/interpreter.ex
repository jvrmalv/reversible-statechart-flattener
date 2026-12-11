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

    {new_cfg, entry_list, default_entry_states} = Semantics.compute_initial_entry_set(doc)
    in_fn = Semantics.make_in_fn(new_cfg, doc)

    {data2, eff} =
      Enum.reduce(entry_list, {init_data, %Effect{}}, fn qp, {d, e} ->
        node = Map.fetch!(doc.nodes, qp)

        {d1, e1} =
          Enum.reduce(node.onentry_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn, :unknown, ee)
          end)

        if MapSet.member?(default_entry_states, qp) and node.initial_decl &&
             node.initial_decl.actions != [] do
          Semantics.execute_stmts(node.initial_decl.actions, d1, in_fn, :unknown, e1)
        else
          {d1, e1}
        end
      end)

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

    # 1. onexit
    {d1, e1} =
      Enum.reduce(ordered_exits, {interp.data, %Effect{}}, fn qp, {d, e} ->
        node = Map.fetch!(doc.nodes, qp)

        Enum.reduce(node.onexit_blocks, {d, e}, fn blk, {dd, ee} ->
          Semantics.execute_stmts(blk, dd, in_fn_pre, event_data, ee, open_overrides)
        end)
      end)

    # 2. transition actions
    {d2, e2} =
      transitions
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.reduce({d1, e1}, fn t, {d, e} ->
        Semantics.execute_stmts(t.actions, d, in_fn_pre, event_data, e, open_overrides)
      end)

    # 3. onentry
    in_fn_post = Semantics.make_in_fn(new_cfg, doc)

    {d3, e3} =
      Enum.reduce(entry_list, {d2, e2}, fn qp, {d, e} ->
        node = Map.fetch!(doc.nodes, qp)

        {da, ea} =
          Enum.reduce(node.onentry_blocks, {d, e}, fn blk, {dd, ee} ->
            Semantics.execute_stmts(blk, dd, in_fn_post, event_data, ee, open_overrides)
          end)

        {db, eb} =
          if MapSet.member?(default_entry_states, qp) and node.initial_decl &&
               node.initial_decl.actions != [] do
            Semantics.execute_stmts(node.initial_decl.actions, da, in_fn_post, event_data, ea, open_overrides)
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
           }}
        else
          {db, eb}
        end
      end)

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
end
