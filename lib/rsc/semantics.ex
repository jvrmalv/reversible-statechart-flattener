defmodule RSC.Semantics do
  @moduledoc """
  Exact W3C SCXML operational semantics primitives:
  LCCA computation, internal vs external exit sets, multi-region orthogonal
  broadcast with conflict preemption, session-lifetime shallow/deep history
  recording, and microstep statement execution.
  """

  alias RSC.{Expr, IR}
  alias RSC.IR.{Doc, TransitionDecl}

  @type config :: [String.t()]

  @spec active_ancestors(config(), Doc.t()) :: MapSet.t(String.t())
  def active_ancestors(config, %Doc{} = doc) do
    key = {__MODULE__, :active_ancs, doc.name, config}

    case Process.get(key) do
      nil ->
        res =
          Enum.reduce(config, MapSet.new(), fn leaf, acc ->
            Enum.reduce(IR.ancestors_of(doc, leaf), acc, &MapSet.put(&2, &1))
          end)

        Process.put(key, res)
        res

      cached ->
        cached
    end
  end

  @spec make_in_fn(config(), Doc.t()) :: (String.t() -> boolean())
  def make_in_fn(config, %Doc{} = doc) do
    key = {__MODULE__, :in_set, doc.name, config}

    {active, active_locals} =
      case Process.get(key) do
        nil ->
          active = active_ancestors(config, doc)

          locals =
            Enum.reduce(active, MapSet.new(), fn qp, acc ->
              MapSet.put(acc, Map.fetch!(doc.nodes, qp).local_id)
            end)

          res = {active, locals}
          if length(Process.get_keys()) < 1024, do: Process.put(key, res)
          res

        cached ->
          cached
      end

    fn name ->
      MapSet.member?(active, name) or MapSet.member?(active_locals, name)
    end
  end

  @spec event_matches?(String.t() | nil, String.t() | nil) :: boolean()
  def event_matches?(nil, nil), do: true
  def event_matches?(nil, _), do: false
  def event_matches?(_, nil), do: false

  def event_matches?(trans_event, incoming_event) do
    trans_event
    |> String.split()
    |> Enum.any?(fn desc ->
      cond do
        desc in ["*", ".*"] ->
          true

        String.ends_with?(desc, ".*") ->
          prefix = String.slice(desc, 0..-2//1)
          base = String.slice(desc, 0..-3//1)
          incoming_event == base or String.starts_with?(incoming_event, prefix)

        true ->
          incoming_event == desc or String.starts_with?(incoming_event, desc <> ".")
      end
    end)
  end

  @spec is_cycle_tick?(TransitionDecl.t()) :: boolean()
  def is_cycle_tick?(%TransitionDecl{event: nil, resolved_targets: []}), do: true
  def is_cycle_tick?(_), do: false

  @spec find_lcca([String.t()], Doc.t()) :: String.t() | nil
  def find_lcca([], _doc), do: nil

  def find_lcca([first | _] = qpaths, %Doc{} = doc) do
    first
    |> then(&IR.ancestors_of(doc, &1))
    |> tl()
    |> Enum.find(fn anc ->
      node = Map.fetch!(doc.nodes, anc)
      node.kind == :state and Enum.all?(qpaths, &IR.is_descendant?(doc, &1, anc))
    end)
  end

  @spec get_transition_domain(TransitionDecl.t(), Doc.t()) :: String.t() | nil
  def get_transition_domain(%TransitionDecl{resolved_targets: []}, _doc), do: nil

  def get_transition_domain(%TransitionDecl{} = t, %Doc{} = doc) do
    if t.trans_type == "internal" and IR.is_compound?(doc, t.source_qpath) and
         Enum.all?(t.resolved_targets, &IR.is_descendant?(doc, &1, t.source_qpath)) do
      t.source_qpath
    else
      find_lcca([t.source_qpath | t.resolved_targets], doc)
    end
  end

  @spec compute_exit_set(TransitionDecl.t(), config(), Doc.t()) :: MapSet.t(String.t())
  def compute_exit_set(%TransitionDecl{resolved_targets: []}, _config, _doc), do: MapSet.new()

  def compute_exit_set(%TransitionDecl{} = t, config, %Doc{} = doc) do
    active = active_ancestors(config, doc)

    case get_transition_domain(t, doc) do
      nil ->
        active

      domain ->
        active
        |> Enum.filter(&IR.is_descendant?(doc, &1, domain))
        |> MapSet.new()
    end
  end

  @spec remove_conflicting_transitions([TransitionDecl.t()], config(), Doc.t()) :: [
          TransitionDecl.t()
        ]
  def remove_conflicting_transitions([], _config, _doc), do: []
  def remove_conflicting_transitions([single], _config, _doc), do: [single]

  def remove_conflicting_transitions(enabled, config, %Doc{} = doc) do
    Enum.reduce(enabled, [], fn t1, filtered ->
      ex1 = compute_exit_set(t1, config, doc)

      {preempted, remaining} =
        Enum.reduce(filtered, {false, []}, fn t2, {pre, keep} ->
          if pre do
            {true, keep}
          else
            ex2 = compute_exit_set(t2, config, doc)

            if MapSet.disjoint?(ex1, ex2) do
              {false, keep ++ [t2]}
            else
              if IR.is_descendant?(doc, t1.source_qpath, t2.source_qpath) do
                {false, keep}
              else
                {true, filtered}
              end
            end
          end
        end)

      if preempted, do: filtered, else: remaining ++ [t1]
    end)
  end

  @spec select_transitions(config(), map(), String.t() | nil, Doc.t(), term(), boolean()) :: [
          TransitionDecl.t()
        ]
  def select_transitions(
        config,
        data,
        event,
        %Doc{} = doc,
        event_data \\ :unknown,
        include_cycle_ticks \\ false
      ) do
    in_fn = make_in_fn(config, doc)

    {enabled, _seen} =
      Enum.reduce(config, {[], MapSet.new()}, fn leaf, {acc, seen} ->
        pick_in_ancestors(
          IR.ancestors_of(doc, leaf),
          event,
          data,
          in_fn,
          event_data,
          include_cycle_ticks,
          doc,
          acc,
          seen
        )
      end)

    case enabled do
      [] -> []
      [single] -> [single]
      many -> remove_conflicting_transitions(many, config, doc)
    end
  end

  defp pick_in_ancestors(
         [],
         _ev,
         _data,
         _in_fn,
         _ev_data,
         _inc_ticks,
         _doc,
         acc,
         seen
       ),
       do: {acc, seen}

  defp pick_in_ancestors(
         [qp | rest],
         event,
         data,
         in_fn,
         ev_data,
         inc_ticks,
         doc,
         acc,
         seen
       ) do
    node = Map.fetch!(doc.nodes, qp)

    matched =
      Enum.find(node.transitions, fn t ->
        event_ok =
          if is_nil(event) do
            is_nil(t.event) and (inc_ticks or not is_cycle_tick?(t))
          else
            not is_nil(t.event) and event_matches?(t.event, event)
          end

        event_ok and Expr.eval_cond(t.cond, data, in_fn, ev_data) == true
      end)

    case matched do
      nil ->
        pick_in_ancestors(rest, event, data, in_fn, ev_data, inc_ticks, doc, acc, seen)

      t ->
        if MapSet.member?(seen, t.trans_id) do
          {acc, seen}
        else
          {acc ++ [t], MapSet.put(seen, t.trans_id)}
        end
    end
  end

  @spec select_cycle_tick_transitions(config(), map(), Doc.t()) :: [TransitionDecl.t()]
  def select_cycle_tick_transitions(config, data, %Doc{} = doc) do
    in_fn = make_in_fn(config, doc)

    {enabled, _seen} =
      Enum.reduce(config, {[], MapSet.new()}, fn leaf, {acc, seen} ->
        pick_tick_in_ancestors(IR.ancestors_of(doc, leaf), data, in_fn, doc, acc, seen)
      end)

    enabled
  end

  defp pick_tick_in_ancestors([], _data, _in_fn, _doc, acc, seen), do: {acc, seen}

  defp pick_tick_in_ancestors([qp | rest], data, in_fn, doc, acc, seen) do
    node = Map.fetch!(doc.nodes, qp)

    matched =
      Enum.find(node.transitions, fn t ->
        is_cycle_tick?(t) and Expr.eval_cond(t.cond, data, in_fn, :unknown) == true
      end)

    case matched do
      nil ->
        pick_tick_in_ancestors(rest, data, in_fn, doc, acc, seen)

      t ->
        if MapSet.member?(seen, t.trans_id) do
          {acc, seen}
        else
          {acc ++ [t], MapSet.put(seen, t.trans_id)}
        end
    end
  end

  @spec record_history_on_exit(MapSet.t(String.t()), config(), map(), Doc.t()) :: map()
  def record_history_on_exit(exit_set, config, history_map, %Doc{} = doc) do
    if MapSet.size(exit_set) == 0 do
      history_map
    else
      Enum.reduce(exit_set, history_map, fn qp, acc ->
        node = Map.fetch!(doc.nodes, qp)
        hist_children = Enum.filter(node.children, fn c -> Map.fetch!(doc.nodes, c).kind == :history end)

        if hist_children == [] do
          acc
        else
          leaves_in_qp =
            config
            |> Enum.filter(&IR.is_descendant?(doc, &1, qp))
            |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

          if leaves_in_qp == [] do
            acc
          else
            Enum.reduce(hist_children, acc, fn h_qp, h_acc ->
              h_node = Map.fetch!(doc.nodes, h_qp)

              recorded =
                if h_node.history_type == :deep do
                  leaves_in_qp
                else
                  doc
                  |> IR.non_history_children(qp)
                  |> Enum.filter(fn c ->
                    Enum.any?(leaves_in_qp, fn l -> l == c or IR.is_descendant?(doc, l, c) end)
                  end)
                end

              Map.put(h_acc, h_qp, recorded)
            end)
          end
        end
      end)
    end
  end

  @spec compute_entry_set([TransitionDecl.t()], MapSet.t(String.t()), config(), map(), Doc.t()) ::
          {config(), [String.t()], MapSet.t(String.t()), [{String.t(), [IR.stmt()]}]}
  def compute_entry_set(transitions, exit_set, config, history_map, %Doc{} = doc) do
    init_st = %{
      enter: MapSet.new(),
      default_entry: MapSet.new(),
      hist_actions: []
    }

    st =
      Enum.reduce(transitions, init_st, fn t, acc ->
        if t.resolved_targets == [] do
          acc
        else
          domain = get_transition_domain(t, doc)

          acc1 =
            Enum.reduce(t.resolved_targets, acc, fn tgt, a ->
              add_descendant_states_to_enter(tgt, a, history_map, doc)
            end)

          Enum.reduce(t.resolved_targets, acc1, fn tgt, a ->
            add_ancestor_states_to_enter(tgt, domain, a, history_map, doc)
          end)
        end
      end)

    remaining = MapSet.difference(active_ancestors(config, doc), exit_set)
    all_active = MapSet.union(remaining, st.enter)

    new_leaves =
      all_active
      |> Enum.filter(&IR.is_atomic?(doc, &1))
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    entry_list =
      st.enter
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    {new_leaves, entry_list, st.default_entry, st.hist_actions}
  end

  @spec compute_initial_entry_set(Doc.t()) :: {config(), [String.t()], MapSet.t(String.t())}
  def compute_initial_entry_set(%Doc{} = doc) do
    init_st = %{enter: MapSet.new(), default_entry: MapSet.new(), hist_actions: []}

    st =
      Enum.reduce(doc.initial_resolved, init_st, fn tgt, acc ->
        add_descendant_states_to_enter(tgt, acc, %{}, doc)
      end)

    new_leaves =
      st.enter
      |> Enum.filter(&IR.is_atomic?(doc, &1))
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    entry_list =
      st.enter
      |> Enum.sort_by(&Map.fetch!(doc.nodes, &1).doc_order)

    {new_leaves, entry_list, st.default_entry}
  end

  defp add_descendant_states_to_enter(state_qp, st, history_map, doc) do
    node = Map.fetch!(doc.nodes, state_qp)

    case node.kind do
      :history ->
        parent_qp = node.parent_qpath

        case Map.get(history_map, state_qp) do
          [_ | _] = recorded ->
            Enum.reduce(recorded, st, fn h_tgt, acc ->
              acc2 = add_descendant_states_to_enter(h_tgt, acc, history_map, doc)
              add_ancestors_up_to(h_tgt, parent_qp, acc2, doc)
            end)

          _ ->
            case node.transitions do
              [def_t | _] ->
                st1 =
                  if def_t.actions != [] do
                    %{st | hist_actions: st.hist_actions ++ [{state_qp, def_t.actions}]}
                  else
                    st
                  end

                Enum.reduce(def_t.resolved_targets, st1, fn tgt, acc ->
                  acc2 = add_descendant_states_to_enter(tgt, acc, history_map, doc)
                  add_ancestors_up_to(tgt, parent_qp, acc2, doc)
                end)

              [] ->
                case IR.non_history_children(doc, parent_qp) do
                  [first | _] -> add_descendant_states_to_enter(first, st, history_map, doc)
                  [] -> st
                end
            end
        end

      :parallel ->
        st1 = %{st | enter: MapSet.put(st.enter, state_qp)}

        Enum.reduce(node.children, st1, fn ch, acc ->
          if MapSet.member?(acc.enter, ch) do
            acc
          else
            add_descendant_states_to_enter(ch, acc, history_map, doc)
          end
        end)

      _ ->
        st1 = %{st | enter: MapSet.put(st.enter, state_qp)}

        if IR.is_compound?(doc, state_qp) and node.initial_decl do
          st2 = %{st1 | default_entry: MapSet.put(st1.default_entry, state_qp)}

          Enum.reduce(node.initial_decl.resolved_targets, st2, fn tgt, acc ->
            acc2 = add_descendant_states_to_enter(tgt, acc, history_map, doc)
            add_ancestors_up_to(tgt, state_qp, acc2, doc)
          end)
        else
          st1
        end
    end
  end

  defp add_ancestors_up_to(tgt, stop_qp, st, doc) do
    [_ | ancs] = IR.ancestors_of(doc, tgt)

    ancs
    |> Enum.take_while(&(&1 != stop_qp))
    |> Enum.reduce(st, fn anc, acc ->
      %{acc | enter: MapSet.put(acc.enter, anc)}
    end)
  end

  defp add_ancestor_states_to_enter(state_qp, domain_qp, st, history_map, doc) do
    [_ | ancs] = IR.ancestors_of(doc, state_qp)

    ancs
    |> Enum.take_while(&(&1 != domain_qp))
    |> Enum.reduce(st, fn anc, acc ->
      acc1 = %{acc | enter: MapSet.put(acc.enter, anc)}
      anc_node = Map.fetch!(doc.nodes, anc)

      if anc_node.kind == :parallel do
        Enum.reduce(anc_node.children, acc1, fn ch, acc2 ->
          already =
            Enum.any?(acc2.enter, fn s -> s == ch or IR.is_descendant?(doc, s, ch) end)

          if already do
            acc2
          else
            add_descendant_states_to_enter(ch, acc2, history_map, doc)
          end
        end)
      else
        acc1
      end
    end)
  end

  # Action execution

  defmodule Effect do
    @moduledoc false
    defstruct raised_events: [],
              emitted_outputs: [],
              scheduled_timers: %{},
              cancelled_timers: [],
              open_assignments: []
  end

  @spec execute_stmts([IR.stmt()], map(), (String.t() -> boolean()), term(), Effect.t(), map()) ::
          {map(), Effect.t()}
  def execute_stmts(stmts, data, in_fn, event_data, %Effect{} = eff, open_overrides \\ %{}) do
    Enum.reduce(stmts, {data, eff}, fn stmt, {d, e} ->
      exec_one(stmt, d, in_fn, event_data, e, open_overrides)
    end)
  end

  defp exec_one({:assign, loc, expr}, data, in_fn, ev_data, eff, open_overrides) do
    if Map.has_key?(open_overrides, loc) do
      val = Map.fetch!(open_overrides, loc)
      {Map.put(data, loc, val),
       %{eff | emitted_outputs: eff.emitted_outputs ++ ["assign #{loc}=#{expr}"]}}
    else
      case Expr.eval(expr, data, in_fn, ev_data) do
        :unknown ->
          {data,
           %{
             eff
             | open_assignments: eff.open_assignments ++ [{loc, expr}],
               emitted_outputs: eff.emitted_outputs ++ ["assign #{loc}=#{expr}"]
           }}

        val ->
          {Map.put(data, loc, val),
           %{eff | emitted_outputs: eff.emitted_outputs ++ ["assign #{loc}=#{expr}"]}}
      end
    end
  end

  defp exec_one({:if, branches}, data, in_fn, ev_data, eff, open_overrides) do
    exec_if_branches(branches, data, in_fn, ev_data, eff, open_overrides)
  end

  defp exec_one({:send, m}, data, in_fn, ev_data, eff, _open_overrides) do
    ev_name =
      cond do
        m[:event] != nil ->
          m[:event]

        m[:eventexpr] != nil ->
          case Expr.eval(m[:eventexpr], data, in_fn, ev_data) do
            :unknown -> nil
            v -> to_string(v)
          end

        true ->
          nil
      end

    if is_nil(ev_name) do
      {data, eff}
    else
      has_delay = m[:delay] != nil or m[:delayexpr] != nil

      if has_delay do
        tid = m[:sendid] || ev_name

        delay_val =
          if m[:delayexpr] != nil do
            case Expr.eval(m[:delayexpr], data, in_fn, ev_data) do
              :unknown -> m[:delayexpr]
              v -> v
            end
          else
            m[:delay]
          end

        eff2 = %{
          eff
          | scheduled_timers: Map.put(eff.scheduled_timers, tid, %{event: ev_name, delay: delay_val}),
            emitted_outputs: eff.emitted_outputs ++ ["schedule #{ev_name}"]
        }

        {data, eff2}
      else
        c_val =
          cond do
            m[:content_expr] != nil ->
              case Expr.eval(m[:content_expr], data, in_fn, ev_data) do
                :unknown -> nil
                v -> v
              end

            m[:content_text] != nil ->
              m[:content_text]

            true ->
              nil
          end

        raised =
          if is_nil(m[:target]) or m[:target] == "#_internal" do
            eff.raised_events ++ [ev_name]
          else
            eff.raised_events
          end

        out_str =
          if c_val != nil, do: "send #{ev_name}(#{inspect(c_val)})", else: "send #{ev_name}"

        {data, %{eff | raised_events: raised, emitted_outputs: eff.emitted_outputs ++ [out_str]}}
      end
    end
  end

  defp exec_one({:cancel, sendid}, data, _in_fn, _ev_data, eff, _open_overrides) do
    {data,
     %{
       eff
       | cancelled_timers: eff.cancelled_timers ++ [sendid],
         emitted_outputs: eff.emitted_outputs ++ ["cancel #{sendid}"]
     }}
  end

  defp exec_one({:raise, event}, data, _in_fn, _ev_data, eff, _open_overrides) do
    {data,
     %{
       eff
       | raised_events: eff.raised_events ++ [event],
         emitted_outputs: eff.emitted_outputs ++ ["raise #{event}"]
     }}
  end

  defp exec_one({:log, label, expr}, data, in_fn, ev_data, eff, _open_overrides) do
    val = if expr, do: Expr.eval(expr, data, in_fn, ev_data), else: ""
    {data, %{eff | emitted_outputs: eff.emitted_outputs ++ ["log #{label || ""}:#{inspect(val)}"]}}
  end

  defp exec_one({:script, _code}, data, _in_fn, _ev_data, eff, _open_overrides) do
    {data, %{eff | emitted_outputs: eff.emitted_outputs ++ ["script"]}}
  end

  defp exec_if_branches([], data, _in_fn, _ev_data, eff, _open_overrides), do: {data, eff}

  defp exec_if_branches([{nil, body} | _], data, in_fn, ev_data, eff, open_overrides) do
    execute_stmts(body, data, in_fn, ev_data, eff, open_overrides)
  end

  defp exec_if_branches([{cond_expr, body} | rest], data, in_fn, ev_data, eff, open_overrides) do
    case Expr.eval_cond(cond_expr, data, in_fn, ev_data) do
      true ->
        execute_stmts(body, data, in_fn, ev_data, eff, open_overrides)

      false ->
        exec_if_branches(rest, data, in_fn, ev_data, eff, open_overrides)

      :unknown ->
        {data, %{eff | open_assignments: eff.open_assignments ++ [{"__if_cond__", cond_expr}]}}
    end
  end
end
