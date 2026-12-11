defmodule RSC.Algorithms do
  @moduledoc """
  Standard linear & graph algorithms operating strictly on Layer-1 flat FSMs
  (`initial`, `states`, `transitions`), with zero knowledge of SCXML internals.
  """

  defmodule Step do
    @moduledoc false
    defstruct [:source, :input, :target, :kind, :output, meta: %{}]
  end

  defmodule Trace do
    @moduledoc false
    defstruct [:name, :initial, steps: []]

    def final_state(%__MODULE__{initial: init, steps: []}), do: init
    def final_state(%__MODULE__{steps: steps}), do: List.last(steps).target

    def inputs(%__MODULE__{steps: steps}), do: Enum.map(steps, & &1.input)
  end

  @default_kind_rank %{
    "eventless" => 0,
    "external" => 1,
    "timer" => 2,
    "internal" => 3,
    "cycle_tick" => 4,
    "data_advance" => 5
  }

  @spec index_fsm(map()) :: %{String.t() => map()}
  def index_fsm(fsm) do
    Map.new(fsm["states"], &{&1["state"], &1})
  end

  @spec bfs_shortest_path(map(), (map() -> boolean()), keyword()) :: Trace.t() | nil
  def bfs_shortest_path(fsm, goal_pred, opts \\ []) do
    smap = Keyword.get_lazy(opts, :smap, fn -> index_fsm(fsm) end)
    start = Keyword.get(opts, :start_state) || fsm["initial"]
    allowed_kinds = Keyword.get(opts, :allowed_kinds)
    kind_rank = Keyword.get(opts, :kind_rank, @default_kind_rank)

    cond do
      not Map.has_key?(smap, start) ->
        nil

      goal_pred.(Map.fetch!(smap, start)) ->
        %Trace{name: "trivial", initial: start, steps: []}

      true ->
        do_bfs(
          :queue.from_list([start]),
          MapSet.new([start]),
          %{},
          start,
          smap,
          goal_pred,
          allowed_kinds,
          kind_rank
        )
    end
  end

  defp do_bfs(q, visited, parent, start, smap, goal_pred, allowed_kinds, kind_rank) do
    case :queue.out(q) do
      {:empty, _} ->
        nil

      {{:value, cur}, rest_q} ->
        cur_node = Map.fetch!(smap, cur)

        trs =
          cur_node["transitions"]
          |> Enum.sort_by(fn t -> {Map.get(kind_rank, t["kind"] || "external", 99), t["input"]} end)

        result =
          Enum.reduce_while(trs, {:continue, rest_q, visited, parent}, fn t, {:continue, qa, va, pa} ->
            kind = t["kind"] || "external"
            nxt = t["target"]

            if (is_nil(allowed_kinds) or MapSet.member?(allowed_kinds, kind)) and
                 Map.has_key?(smap, nxt) and not MapSet.member?(va, nxt) do
              meta = Map.drop(t, ["input", "target", "kind", "output"])

              step = %Step{
                source: cur,
                input: t["input"],
                target: nxt,
                kind: kind,
                output: t["output"] || [],
                meta: meta
              }

              pa2 = Map.put(pa, nxt, {cur, step})
              va2 = MapSet.put(va, nxt)

              if goal_pred.(Map.fetch!(smap, nxt)) do
                {:halt, {:found, reconstruct_path(nxt, start, pa2)}}
              else
                {:cont, {:continue, :queue.in(nxt, qa), va2, pa2}}
              end
            else
              {:cont, {:continue, qa, va, pa}}
            end
          end)

        case result do
          {:found, steps} -> %Trace{name: "bfs_path", initial: start, steps: steps}
          {:continue, q2, v2, p2} -> do_bfs(q2, v2, p2, start, smap, goal_pred, allowed_kinds, kind_rank)
        end
    end
  end

  defp reconstruct_path(cur, start, parent, acc \\ [])
  defp reconstruct_path(start, start, _parent, acc), do: acc

  defp reconstruct_path(cur, start, parent, acc) do
    {prev, step} = Map.fetch!(parent, cur)
    reconstruct_path(prev, start, parent, [step | acc])
  end

  @spec bfs_waypoints(map(), String.t(), [(map() -> boolean())], keyword()) :: Trace.t() | nil
  def bfs_waypoints(fsm, name, waypoints, opts \\ []) do
    smap = index_fsm(fsm)

    res =
      Enum.reduce_while(waypoints, {fsm["initial"], []}, fn wp, {cur, acc} ->
        case bfs_shortest_path(fsm, wp, [{:start_state, cur}, {:smap, smap} | opts]) do
          nil -> {:halt, nil}
          seg -> {:cont, {Trace.final_state(seg), acc ++ seg.steps}}
        end
      end)

    case res do
      nil -> nil
      {_final, steps} -> %Trace{name: name, initial: fsm["initial"], steps: steps}
    end
  end

  @spec find_all_reachable_configs(map()) :: MapSet.t([String.t()])
  def find_all_reachable_configs(fsm) do
    smap = index_fsm(fsm)
    init = fsm["initial"]
    do_reach_cfgs(:queue.from_list([init]), MapSet.new([init]), MapSet.new(), smap)
  end

  defp do_reach_cfgs(q, visited, cfgs, smap) do
    case :queue.out(q) do
      {:empty, _} ->
        cfgs

      {{:value, cur}, rest_q} ->
        node = Map.fetch!(smap, cur)
        cfgs2 = MapSet.put(cfgs, node["config"])

        {q2, v2} =
          Enum.reduce(node["transitions"], {rest_q, visited}, fn t, {qa, va} ->
            nxt = t["target"]

            if MapSet.member?(va, nxt) do
              {qa, va}
            else
              {:queue.in(nxt, qa), MapSet.put(va, nxt)}
            end
          end)

        do_reach_cfgs(q2, v2, cfgs2, smap)
    end
  end

  @spec generate_random_walks(map(), pos_integer(), pos_integer(), integer()) :: [Trace.t()]
  def generate_random_walks(fsm, n_walks \\ 10, steps_per_walk \\ 25, seed \\ 42) do
    smap = index_fsm(fsm)
    rand_state = :rand.seed_s(:exsplus, {seed, seed + 1, seed + 2})

    {traces, _} =
      Enum.map_reduce(1..n_walks, rand_state, fn i, rs ->
        {steps, rs2} = walk_steps(fsm["initial"], steps_per_walk, smap, rs, [])
        {%Trace{name: "random_walk_#{i}", initial: fsm["initial"], steps: steps}, rs2}
      end)

    traces
  end

  defp walk_steps(_cur, 0, _smap, rs, acc), do: {Enum.reverse(acc), rs}

  defp walk_steps(cur, left, smap, rs, acc) do
    trs = Map.fetch!(smap, cur)["transitions"]

    if trs == [] do
      {Enum.reverse(acc), rs}
    else
      {idx, rs2} = :rand.uniform_s(length(trs), rs)
      t = Enum.at(trs, idx - 1)
      meta = Map.drop(t, ["input", "target", "kind", "output"])

      step = %Step{
        source: cur,
        input: t["input"],
        target: t["target"],
        kind: t["kind"] || "external",
        output: t["output"] || [],
        meta: meta
      }

      walk_steps(t["target"], left - 1, smap, rs2, [step | acc])
    end
  end

  @spec generate_transition_coverage(map(), pos_integer()) :: [Trace.t()]
  def generate_transition_coverage(fsm, max_traces \\ 50) do
    smap = index_fsm(fsm)
    init = fsm["initial"]
    dist_parent = precompute_paths(init, smap)

    {traces, _cov} =
      Enum.reduce_while(fsm["states"], {[], MapSet.new()}, fn s, {tr_acc, cov} ->
        sid = s["state"]

        res =
          Enum.reduce_while(s["transitions"], {tr_acc, cov}, fn t, {ta, cv} ->
            edge = {sid, t["input"]}

            cond do
              length(ta) >= max_traces ->
                {:halt, {:stop, ta, cv}}

              MapSet.member?(cv, edge) ->
                {:cont, {ta, cv}}

              true ->
                prefix = path_from_parents(sid, init, dist_parent)
                cv2 = Enum.reduce(prefix, cv, &MapSet.put(&2, {&1.source, &1.input}))
                meta = Map.drop(t, ["input", "target", "kind", "output"])

                last_step = %Step{
                  source: sid,
                  input: t["input"],
                  target: t["target"],
                  kind: t["kind"] || "external",
                  output: t["output"] || [],
                  meta: meta
                }

                cv3 = MapSet.put(cv2, edge)
                trace = %Trace{name: "cover_#{length(ta) + 1}", initial: init, steps: prefix ++ [last_step]}
                {:cont, {ta ++ [trace], cv3}}
            end
          end)

        case res do
          {:stop, ta, cv} -> {:halt, {ta, cv}}
          {ta, cv} -> {:cont, {ta, cv}}
        end
      end)

    traces
  end

  defp precompute_paths(init, smap) do
    do_precompute(:queue.from_list([init]), %{init => nil}, smap)
  end

  defp do_precompute(q, parents, smap) do
    case :queue.out(q) do
      {:empty, _} ->
        parents

      {{:value, cur}, rest_q} ->
        {q2, p2} =
          Enum.reduce(Map.fetch!(smap, cur)["transitions"], {rest_q, parents}, fn t, {qa, pa} ->
            nxt = t["target"]

            if Map.has_key?(pa, nxt) do
              {qa, pa}
            else
              meta = Map.drop(t, ["input", "target", "kind", "output"])

              step = %Step{
                source: cur,
                input: t["input"],
                target: nxt,
                kind: t["kind"] || "external",
                output: t["output"] || [],
                meta: meta
              }

              {:queue.in(nxt, qa), Map.put(pa, nxt, {cur, step})}
            end
          end)

        do_precompute(q2, p2, smap)
    end
  end

  defp path_from_parents(cur, init, parents, acc \\ [])
  defp path_from_parents(init, init, _parents, acc), do: acc

  defp path_from_parents(cur, init, parents, acc) do
    case Map.get(parents, cur) do
      nil -> acc
      {prev, step} -> path_from_parents(prev, init, parents, [step | acc])
    end
  end

  defmodule RlEnv do
    @moduledoc "Functional Tabular Q-Learning compatible environment backed by a Layer-1 flat FSM."
    defstruct [:fsm, :smap, :current]

    def new(fsm) do
      %__MODULE__{fsm: fsm, smap: RSC.Algorithms.index_fsm(fsm), current: fsm["initial"]}
    end

    def reset(%__MODULE__{fsm: fsm} = env), do: %{env | current: fsm["initial"]}

    def available_actions(%__MODULE__{smap: smap, current: cur}) do
      Map.fetch!(smap, cur)["transitions"] |> Enum.map(& &1["input"])
    end

    def step(%__MODULE__{smap: smap, current: cur} = env, action) do
      case Enum.find(Map.fetch!(smap, cur)["transitions"], &(&1["input"] == action)) do
        nil ->
          {:error, {:invalid_action, action, cur}}

        t ->
          tgt = t["target"]
          done = Map.fetch!(smap, tgt)["transitions"] == []
          {:ok, tgt, t["output"] || [], done, %{env | current: tgt}}
      end
    end
  end
end
