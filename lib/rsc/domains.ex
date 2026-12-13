defmodule RSC.Domains do
  @moduledoc """
  Data-model partitioning (`guard_vars` vs `display_vars`) and finite witness
  domain inference with predicate-signature deduplication.
  """

  alias RSC.Expr
  alias RSC.IR.Doc

  defstruct [
    :initial_data,
    :guard_vars,
    :display_vars,
    :mutable_guard_vars,
    :domains,
    :witness_vars,
    :clock_advance_vars,
    :event_data_domain,
    open_assign_vars: %{}
  ]

  @type t :: %__MODULE__{
          initial_data: map(),
          guard_vars: [String.t()],
          display_vars: [String.t()],
          mutable_guard_vars: [String.t()],
          domains: map(),
          witness_vars: MapSet.t(String.t()),
          clock_advance_vars: MapSet.t(String.t()),
          event_data_domain: [term()],
          open_assign_vars: map()
        }

  @spec analyze(Doc.t(), map(), pos_integer()) :: t()
  def analyze(%Doc{} = doc, overrides \\ %{}, max_concrete_int_span \\ 64) do
    initial_data =
      Enum.reduce(doc.datamodel, %{}, fn d, acc ->
        val =
          if d.expr != nil do
            case Expr.eval(d.expr, acc) do
              :unknown -> 0
              v -> v
            end
          else
            nil
          end

        Map.put(acc, d.id, val)
      end)

    all_var_names = MapSet.new(Map.keys(initial_data))

    reachable_trans = reachable_transitions(doc)

    trans_conds =
      reachable_trans
      |> Enum.map(& &1.cond)
      |> Enum.reject(&is_nil/1)

    all_stmts =
      Enum.flat_map(Map.values(doc.transitions), & &1.actions) ++
        Enum.flat_map(Map.values(doc.nodes), fn n ->
          Enum.concat(n.onentry_blocks) ++
            Enum.concat(n.onexit_blocks) ++
            if(n.initial_decl, do: n.initial_decl.actions, else: [])
        end)

    {if_conds, assign_pairs} = walk_stmts(all_stmts, [], [])
    all_conds = trans_conds ++ if_conds

    guard_var_set =
      Enum.reduce(all_conds, MapSet.new(), fn c, acc ->
        MapSet.union(acc, MapSet.intersection(Expr.extract_identifiers(c), all_var_names))
      end)

    control_trans_conds =
      reachable_trans
      |> Enum.reject(&pure_display_tick?(&1, guard_var_set))
      |> Enum.map(& &1.cond)
      |> Enum.reject(&is_nil/1)

    control_conds = control_trans_conds ++ if_conds

    guard_vars = guard_var_set |> MapSet.to_list() |> Enum.sort()
    display_vars = MapSet.difference(all_var_names, guard_var_set) |> MapSet.to_list() |> Enum.sort()

    assigned_vars = MapSet.new(assign_pairs, fn {loc, _} -> loc end)
    mutable_guard_vars = Enum.filter(guard_vars, &MapSet.member?(assigned_vars, &1))

    preds = Enum.flat_map(all_conds, &Expr.extract_numeric_predicates/1)
    control_preds = Enum.flat_map(control_conds, &Expr.extract_numeric_predicates/1)

    eq_neighbors =
      Enum.reduce(preds, Map.new(guard_vars, &{&1, MapSet.new()}), fn
        {:eq_var, a, b}, m ->
          if Map.has_key?(m, a) and Map.has_key?(m, b) do
            m
            |> Map.update!(a, &MapSet.put(&1, b))
            |> Map.update!(b, &MapSet.put(&1, a))
          else
            m
          end

        _, m ->
          m
      end)

    flow_neighbors =
      Enum.reduce(assign_pairs, eq_neighbors, fn {loc, expr}, m ->
        if Map.has_key?(m, loc) do
          refs = MapSet.intersection(Expr.extract_identifiers(expr), guard_var_set)

          Enum.reduce(refs, m, fn ref, acc ->
            if ref != loc do
              acc
              |> Map.update!(loc, &MapSet.put(&1, ref))
              |> Map.update!(ref, &MapSet.put(&1, loc))
            else
              acc
            end
          end)
        else
          m
        end
      end)

    {domains, witness_vars} =
      Enum.reduce(guard_vars, {%{}, MapSet.new()}, fn v, {dom_acc, wit_acc} ->
        cond do
          Map.has_key?(overrides, v) ->
            {Map.put(dom_acc, v, Map.fetch!(overrides, v)), wit_acc}

          not MapSet.member?(assigned_vars, v) ->
            {Map.put(dom_acc, v, [Map.get(initial_data, v)]), wit_acc}

          is_boolean(Map.get(initial_data, v)) ->
            {Map.put(dom_acc, v, [false, true]), wit_acc}

          is_binary(Map.get(initial_data, v)) ->
            strs = collect_strings(v, initial_data, all_conds, assign_pairs)
            {Map.put(dom_acc, v, strs), wit_acc}

          true ->
            {dom, is_wit} =
              infer_int_domain(
                v,
                Map.get(initial_data, v),
                initial_data,
                preds,
                control_preds,
                assign_pairs,
                eq_neighbors,
                max_concrete_int_span
              )

            wit_acc2 = if is_wit, do: MapSet.put(wit_acc, v), else: wit_acc
            {Map.put(dom_acc, v, dom), wit_acc2}
        end
      end)

    # Directed assignment-flow witness closure: propagate full witness domains across
    # integer assignment edges so copy-back loops (e.g. time -> time_set -> time)
    # never snap intermediate registers to a narrower domain.
    base_witnesses = witness_vars

    assigned_consts_map =
      Map.new(guard_vars, fn v ->
        init_v = Map.get(initial_data, v)
        base_set = if is_integer(init_v), do: MapSet.new([init_v]), else: MapSet.new()

        consts =
          Enum.reduce(assign_pairs, base_set, fn
            {^v, expr}, acc ->
              case Expr.eval(expr, initial_data) do
                val when is_integer(val) -> MapSet.put(acc, val)
                _ -> acc
              end

            _, acc ->
              acc
          end)

        {v, consts |> MapSet.to_list() |> Enum.sort()}
      end)

    copy_edges =
      assign_pairs
      |> Enum.flat_map(fn {dst, expr} ->
        if MapSet.member?(guard_var_set, dst) and is_integer(Map.get(initial_data, dst)) and
             not Map.has_key?(overrides, dst) do
          expr
          |> Expr.extract_identifiers()
          |> MapSet.intersection(guard_var_set)
          |> Enum.filter(fn src ->
            src != dst and is_integer(Map.get(initial_data, src))
          end)
          |> Enum.map(fn src -> {src, dst} end)
        else
          []
        end
      end)
      |> Enum.uniq()

    {domains, witness_vars} =
      propagate_copy_flow(domains, witness_vars, copy_edges, preds, assigned_consts_map)

    # Fallback: propagate canonical positive witness across eq_var/assignment-flow edges
    # for variables not yet covered by directed copy flow that have only trivial
    # `v > 0` / `v == 0` / `eq_var` comparisons.
    {domains, witness_vars} =
      Enum.reduce(guard_vars, {domains, witness_vars}, fn v, {dom_acc, wit_acc} ->
        v_own_cmps = for {:cmp, ^v, info} <- preds, do: info
        v_own_mods = for {:mod, ^v, info} <- preds, do: info
        trivial_cmps = Enum.all?(v_own_cmps, fn {_op, num} -> num == 0 end)

        if Map.has_key?(overrides, v) or MapSet.member?(wit_acc, v) or
             not MapSet.member?(assigned_vars, v) or not trivial_cmps or v_own_mods != [] do
          {dom_acc, wit_acc}
        else
          two_hop = get_two_hop(flow_neighbors, v)

          witness_nbs =
            two_hop
            |> Enum.filter(&MapSet.member?(base_witnesses, &1))
            |> Enum.sort_by(fn nb ->
              mod_cnt = Enum.count(preds, fn
                {:mod, ^nb, _} -> true
                _ -> false
              end)

              {-mod_cnt, nb}
            end)

          case witness_nbs do
            [nb | _] ->
              nb_dom = Map.get(dom_acc, nb, [])
              init_v = Map.get(initial_data, v)
              base_pts = if is_integer(init_v), do: MapSet.new([init_v]), else: MapSet.new([0])
              pos_cands = Enum.filter(nb_dom, &(is_integer(&1) and &1 > 0))

              pts =
                case pos_cands do
                  [first_pos | _] ->
                    nb_mods = for {:mod, ^nb, info} <- preds, do: info

                    chosen =
                      case nb_mods do
                        [_ | _] ->
                          {m_big, r_big} = Enum.max_by(nb_mods, fn {m, _r} -> m end)
                          Enum.find(pos_cands, first_pos, fn x -> rem(x, m_big) == r_big end)

                        [] ->
                          first_pos
                      end

                    MapSet.put(base_pts, chosen)

                  [] ->
                    base_pts
                end

              {Map.put(dom_acc, v, pts |> MapSet.to_list() |> Enum.sort()),
               MapSet.put(wit_acc, v)}

            [] ->
              {dom_acc, wit_acc}
          end
        end
      end)

    # Event data domain
    uses_ev =
      Enum.any?(all_conds, &Expr.uses_event_data?/1) or
        Enum.any?(assign_pairs, fn {_loc, expr} -> Expr.uses_event_data?(expr) end)

    event_data_domain =
      if uses_ev do
        ev_lits =
          Enum.reduce(preds, MapSet.new(), fn
            {:event_cmp, "_event.data", {_op, num}}, acc ->
              acc |> MapSet.put(num) |> MapSet.put(max(0, num - 1)) |> MapSet.put(num + 1)

            {:event_eq_var, "_event.data", var}, acc ->
              Enum.reduce(Map.get(domains, var, []), acc, fn x, a ->
                if is_integer(x), do: MapSet.put(a, x), else: a
              end)

            _, acc ->
              acc
          end)

        ev_assigns =
          Enum.reduce(assign_pairs, ev_lits, fn {loc, expr}, acc ->
            if Expr.uses_event_data?(expr) and Map.has_key?(domains, loc) do
              Enum.reduce(Map.get(domains, loc, []), acc, fn x, a ->
                if is_integer(x), do: MapSet.put(a, x), else: a
              end)
            else
              acc
            end
          end)

        if MapSet.size(ev_assigns) == 0, do: [0, 1], else: ev_assigns |> MapSet.to_list() |> Enum.sort()
      else
        []
      end

    display_var_set = MapSet.new(display_vars)

    open_assign_vars =
      Enum.reduce(assign_pairs, %{}, fn {loc, expr}, acc ->
        if MapSet.member?(guard_var_set, loc) do
          refs = Expr.extract_identifiers(expr)

          if Expr.uses_external_call?(expr) or Expr.uses_event_data?(expr) or
               not MapSet.disjoint?(refs, display_var_set) do
            Map.put(acc, loc, Map.get(domains, loc, [Map.get(initial_data, loc)]))
          else
            acc
          end
        else
          acc
        end
      end)

    # Self-updating clock/witness variables (e.g. `time = time + 1` or `hour = get_hour()`)
    # receive synthetic `time.advance.<var>` transitions; passive target vars like
    # `alarm_1_time` or `time_set` do NOT get synthetic `time.advance.*` transitions.
    clock_advance_vars =
      witness_vars
      |> Enum.filter(fn v ->
        Enum.any?(assign_pairs, fn {loc, expr} ->
          loc == v and
            (MapSet.member?(Expr.extract_identifiers(expr), v) or
               Expr.uses_external_call?(expr))
        end)
      end)
      |> MapSet.new()

    %__MODULE__{
      initial_data: initial_data,
      guard_vars: guard_vars,
      display_vars: display_vars,
      mutable_guard_vars: mutable_guard_vars,
      domains: domains,
      witness_vars: witness_vars,
      clock_advance_vars: clock_advance_vars,
      event_data_domain: event_data_domain,
      open_assign_vars: open_assign_vars
    }
  end

  defp walk_stmts([], if_conds, assign_pairs), do: {if_conds, assign_pairs}

  defp walk_stmts([stmt | rest], if_conds, assign_pairs) do
    case stmt do
      {:assign, loc, expr} ->
        walk_stmts(rest, if_conds, [{loc, expr} | assign_pairs])

      {:if, branches} ->
        {ic2, ap2} =
          Enum.reduce(branches, {if_conds, assign_pairs}, fn {c, body}, {ic, ap} ->
            ic_next = if c != nil, do: [c | ic], else: ic
            walk_stmts(body, ic_next, ap)
          end)

        walk_stmts(rest, ic2, ap2)

      _ ->
        walk_stmts(rest, if_conds, assign_pairs)
    end
  end

  defp collect_strings(v, initial_data, all_conds, assign_pairs) do
    init_s = MapSet.new([Map.get(initial_data, v)])

    s1 =
      Enum.reduce(all_conds, init_s, fn c, acc ->
        if MapSet.member?(Expr.extract_identifiers(c), v) do
          MapSet.union(acc, Expr.extract_string_literals(c))
        else
          acc
        end
      end)

    s2 =
      Enum.reduce(assign_pairs, s1, fn {loc, expr}, acc ->
        if loc == v, do: MapSet.union(acc, Expr.extract_string_literals(expr)), else: acc
      end)

    s2 |> MapSet.to_list() |> Enum.sort()
  end

  defp infer_int_domain(v, init_val, initial_data, preds, control_preds, assign_pairs, eq_neighbors, max_span) do
    v_cmps = for {:cmp, ^v, info} <- preds, do: info
    v_mods = for {:mod, ^v, info} <- preds, do: info
    v_ctrl_cmps = for {:cmp, ^v, info} <- control_preds, do: info
    v_ctrl_mods = for {:mod, ^v, info} <- control_preds, do: info

    assigned_consts =
      Enum.reduce(assign_pairs, if(is_integer(init_val), do: MapSet.new([init_val]), else: MapSet.new()), fn
        {^v, expr}, acc ->
          case Expr.eval(expr, initial_data) do
            val when is_integer(val) -> MapSet.put(acc, val)
            _ -> acc
          end

        _, acc ->
          acc
      end)

    large_mod = Enum.any?(v_mods, fn {m, _r} -> m >= 20 end)
    large_thresh = Enum.any?(v_cmps, fn {_op, num} -> abs(num) >= 100 end)
    large_const = Enum.any?(assigned_consts, fn c -> abs(c) >= 100 end)

    if large_mod or large_thresh or large_const do
      ctrl_large_mod = Enum.any?(v_ctrl_mods, fn {m, _r} -> m >= 20 end)
      ctrl_large_thresh = Enum.any?(v_ctrl_cmps, fn {_op, num} -> abs(num) >= 100 end)

      {wit_cmps, wit_mods} =
        if (v_ctrl_cmps != [] or v_ctrl_mods != []) and
             (ctrl_large_mod or ctrl_large_thresh or large_const) do
          {v_ctrl_cmps, v_ctrl_mods}
        else
          {v_cmps, v_mods}
        end

      pts =
        MapSet.new(if(is_integer(init_val), do: [init_val], else: []))
        |> MapSet.union(assigned_consts)

      pts =
        Enum.reduce(wit_cmps, pts, fn {op, num}, acc ->
          cond do
            op in [">=", "<"] ->
              acc |> MapSet.put(num) |> maybe_put(if(num > 0, do: num - 1, else: nil))

            op in [">", "<="] ->
              acc |> MapSet.put(num) |> MapSet.put(num + 1)

            true ->
              acc |> MapSet.put(num) |> MapSet.put(num + 1)
          end
        end)

      pts =
        Enum.reduce(wit_mods, pts, fn {m, r}, acc ->
          w_pos = if r > 0, do: r, else: m
          acc |> MapSet.put(w_pos) |> MapSet.put(rem(r + 1, m))
        end)

      pts =
        if is_integer(init_val) and init_val >= 0 and Enum.all?(assigned_consts, &(&1 >= 0)) do
          pts |> Enum.filter(&(&1 >= 0)) |> MapSet.new()
        else
          pts
        end

      # Predicate-signature deduplication
      kept =
        pts
        |> Enum.sort()
        |> Enum.reduce(%{}, fn p, acc ->
          sig = pred_signature(p, wit_cmps, wit_mods)
          Map.put_new(acc, sig, p)
        end)
        |> Map.values()
        |> MapSet.new()

      dedup =
        kept
        |> MapSet.union(assigned_consts)
        |> maybe_put(if(is_integer(init_val), do: init_val, else: nil))

      dedup =
        Enum.reduce(wit_mods, dedup, fn {m, r}, acc ->
          MapSet.put(acc, if(r > 0, do: r, else: m))
        end)

      dedup =
        if MapSet.size(dedup) < 2 do
          MapSet.put(dedup, if(MapSet.member?(dedup, 0), do: 1, else: 0))
        else
          dedup
        end

      {dedup |> MapSet.to_list() |> Enum.sort(), true}
    else
      ev_cmp_nums = for {:event_cmp, "_event.data", {_op, num}} <- preds, do: num

      ev_assigned =
        Enum.any?(assign_pairs, fn {loc, expr} ->
          loc == v and Expr.uses_event_data?(expr)
        end) or Enum.any?(preds, fn
          {:event_eq_var, "_event.data", ^v} -> true
          _ -> false
        end)

      ev_nb_assigned =
        Enum.any?(Map.get(eq_neighbors, v, MapSet.new()), fn nb ->
          Enum.any?(assign_pairs, fn {loc, expr} ->
            loc == nb and Expr.uses_event_data?(expr)
          end)
        end)

      bound_nums =
        Enum.map(v_cmps, fn {_op, num} -> num end) ++
          MapSet.to_list(assigned_consts) ++
          if(ev_assigned or ev_nb_assigned, do: ev_cmp_nums, else: [])

      bound_nums =
        Enum.reduce(Map.get(eq_neighbors, v, MapSet.new()), bound_nums, fn nb, acc ->
          nb_cmps = for {:cmp, ^nb, {_op, n}} <- preds, do: n

          nb_consts =
            Enum.flat_map(assign_pairs, fn
              {^nb, expr} ->
                case Expr.eval(expr, initial_data) do
                  val when is_integer(val) -> [val]
                  _ -> []
                end

              _ ->
                []
            end)

          acc ++ nb_cmps ++ nb_consts
        end)

      has_ext_assign =
        Enum.any?(assign_pairs, fn {loc, expr} ->
          loc == v and Expr.uses_external_call?(expr)
        end)

      cond do
        has_ext_assign and v_cmps != [] ->
          pts =
            Enum.reduce(v_cmps, MapSet.new(if(is_integer(init_val), do: [init_val], else: [0])), fn
              {op, num}, acc ->
                cond do
                  op in [">=", "<"] ->
                    acc |> MapSet.put(num) |> maybe_put(if(num > 0, do: num - 1, else: nil))

                  op in [">", "<="] ->
                    acc |> MapSet.put(num) |> MapSet.put(num + 1)

                  true ->
                    acc |> MapSet.put(num) |> MapSet.put(num + 1)
                end
            end)

          {pts |> MapSet.to_list() |> Enum.sort(), true}

        bound_nums != [] ->
          lo = min(0, Enum.min(bound_nums))
          hi0 = Enum.max(bound_nums)

          all_cmps_for_hi = v_cmps ++ if(ev_assigned or ev_nb_assigned, do: (for {:event_cmp, "_event.data", info} <- preds, do: info), else: [])

          hi =
            if Enum.any?(all_cmps_for_hi, fn {op, num} ->
                 op in [">", "<="] and num == hi0
               end) do
              # For `<= N`, N itself is already the max included boundary unless `> N` exists
              if Enum.any?(all_cmps_for_hi, fn {op, num} -> op == ">" and num == hi0 end),
                do: hi0 + 1,
                else: hi0
            else
              if Enum.any?(all_cmps_for_hi, fn {op, _} -> op in [">", ">=", "<", "<="] end),
                do: max(hi0, hi0 + 1),
                else: hi0
            end

          if hi - lo > max_span do
            pts =
              Enum.reduce(bound_nums, MapSet.new([lo, hi]), fn n, acc ->
                acc |> MapSet.put(n) |> MapSet.put(max(lo, n - 1)) |> MapSet.put(n + 1)
              end)

            {pts |> MapSet.to_list() |> Enum.sort(), true}
          else
            {Enum.to_list(lo..hi), false}
          end

        true ->
          {Enum.to_list(0..10), false}
      end
    end
  end

  defp pred_signature(p, cmps, mods) do
    c_sig =
      Enum.map(cmps, fn
        {"<", n} -> p < n
        {"<=", n} -> p <= n
        {">", n} -> p > n
        {">=", n} -> p >= n
        {op, n} when op in ["==", "==="] -> p == n
        {op, n} when op in ["!=", "!=="] -> p != n
      end)

    m_sig = Enum.map(mods, fn {m, r} -> rem(p, m) == r end)
    {c_sig, m_sig}
  end

  defp maybe_put(set, nil), do: set
  defp maybe_put(set, v), do: MapSet.put(set, v)

  defp reachable_transitions(%Doc{} = doc) do
    doc.nodes
    |> Map.values()
    |> Enum.flat_map(fn node ->
      {kept, _shadowed} =
        node.transitions
        |> Enum.sort_by(& &1.doc_order)
        |> Enum.reduce({[], MapSet.new()}, fn t, {acc, shadowed} ->
          bucket =
            cond do
              is_nil(t.event) and t.resolved_targets == [] -> :cycle_tick
              is_nil(t.event) -> :eventless
              true -> {:event, t.event}
            end

          if MapSet.member?(shadowed, bucket) do
            {acc, shadowed}
          else
            shadowed2 = if is_nil(t.cond), do: MapSet.put(shadowed, bucket), else: shadowed
            {[t | acc], shadowed2}
          end
        end)

      Enum.reverse(kept)
    end)
  end

  defp pure_display_tick?(t, guard_var_set) do
    is_nil(t.event) and t.resolved_targets == [] and only_display_writes?(t.actions, guard_var_set)
  end

  defp only_display_writes?([], _gv), do: true

  defp only_display_writes?([{:assign, loc, _expr} | rest], gv) do
    not MapSet.member?(gv, loc) and only_display_writes?(rest, gv)
  end

  defp only_display_writes?([{:if, branches} | rest], gv) do
    Enum.all?(branches, fn {_c, body} -> only_display_writes?(body, gv) end) and
      only_display_writes?(rest, gv)
  end

  defp only_display_writes?(_other, _gv), do: false

  defp propagate_copy_flow(domains, witness_vars, copy_edges, preds, assigned_consts_map) do
    {dom2, wit2, changed} =
      Enum.reduce(copy_edges, {domains, witness_vars, false}, fn {src, dst}, {dom_acc, wit_acc, chg} ->
        if MapSet.member?(wit_acc, src) do
          src_dom = Map.get(dom_acc, src, [])
          dst_own_cmps = for {:cmp, ^dst, info} <- preds, do: info
          dst_own_mods = for {:mod, ^dst, info} <- preds, do: info
          trivial_cmps = Enum.all?(dst_own_cmps, fn {_op, num} -> num == 0 end)

          base =
            if not MapSet.member?(wit_acc, dst) and trivial_cmps and dst_own_mods == [] do
              Map.get(assigned_consts_map, dst, [])
            else
              Map.get(dom_acc, dst, [])
            end

          merged = (base ++ src_dom) |> Enum.uniq() |> Enum.sort()
          prev_dom = Map.get(dom_acc, dst, [])

          if merged != prev_dom or not MapSet.member?(wit_acc, dst) do
            {Map.put(dom_acc, dst, merged), MapSet.put(wit_acc, dst), true}
          else
            {dom_acc, wit_acc, chg}
          end
        else
          {dom_acc, wit_acc, chg}
        end
      end)

    if changed do
      propagate_copy_flow(dom2, wit2, copy_edges, preds, assigned_consts_map)
    else
      {dom2, wit2}
    end
  end

  defp get_two_hop(flow_neighbors, v) do
    one = Map.get(flow_neighbors, v, MapSet.new())

    Enum.reduce(one, one, fn nb, acc ->
      MapSet.union(acc, Map.get(flow_neighbors, nb, MapSet.new()))
    end)
    |> MapSet.delete(v)
  end
end
