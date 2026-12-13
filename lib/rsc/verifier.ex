defmodule RSC.Verifier do
  @moduledoc """
  Verification suite for RCT-FSM compilation: flat-FSM well-formedness,
  IR-sidecar SCXML serialization round-trip consistency, and step-by-step
  trace replay against `RSC.Interpreter`.
  """

  alias RSC.{Algorithms, Compiler, Decompiler, IR, Parser, UseCaseTranslator}
  alias RSC.Compiler.Options

  defmodule Result do
    @moduledoc false
    defstruct [
      :name,
      :well_formed,
      :ast_isomorphic,
      :fsm_isomorphic,
      :differential_passed,
      :states_count,
      :transitions_count,
      :unique_configs,
      :dangling_targets,
      :null_inputs,
      :nondeterministic_pairs,
      :unreachable_states,
      :differential_steps,
      :differential_divergences,
      :decompile_report,
      errors: []
    ]

    def ok?(%__MODULE__{} = r) do
      r.well_formed and r.ast_isomorphic and r.fsm_isomorphic and r.differential_passed and
        r.errors == []
    end
  end

  @spec check_fsm_well_formed(map()) :: {non_neg_integer(), non_neg_integer(), non_neg_integer(), non_neg_integer(), [String.t()]}
  def check_fsm_well_formed(fsm) do
    states = fsm["states"]
    smap = Map.new(states, &{&1["state"], &1})
    initial = fsm["initial"]

    errs = if Map.has_key?(smap, initial), do: [], else: ["Initial state #{inspect(initial)} missing"]

    {dangling, nulls, nondet} =
      Enum.reduce(states, {0, 0, 0}, fn s, {d_acc, n_acc, nd_acc} ->
        {da, na, nda, _seen} =
          Enum.reduce(s["transitions"], {d_acc, n_acc, nd_acc, MapSet.new()}, fn t, {d, n, nd, seen} ->
            inp = t["input"]
            tgt = t["target"]

            {n2, nd2, seen2} =
              cond do
                is_nil(inp) or inp == "" -> {n + 1, nd, seen}
                MapSet.member?(seen, inp) -> {n, nd + 1, seen}
                true -> {n, nd, MapSet.put(seen, inp)}
              end

            d2 = if Map.has_key?(smap, tgt), do: d, else: d + 1
            {d2, n2, nd2, seen2}
          end)

        {da, na, nda}
      end)

    visited =
      if Map.has_key?(smap, initial) do
        bfs_reach(:queue.from_list([initial]), MapSet.new([initial]), smap)
      else
        MapSet.new()
      end

    unreachable = map_size(smap) - MapSet.size(visited)

    errs =
      errs ++
        if(dangling > 0, do: ["#{dangling} dangling targets"], else: []) ++
        if(nulls > 0, do: ["#{nulls} null inputs"], else: []) ++
        if(nondet > 0, do: ["#{nondet} non-deterministic (state, input) pairs"], else: []) ++
        if(unreachable > 0, do: ["#{unreachable} unreachable states"], else: [])

    {dangling, nulls, nondet, unreachable, errs}
  end

  defp bfs_reach(q, visited, smap) do
    case :queue.out(q) do
      {:empty, _} ->
        visited

      {{:value, cur}, rest} ->
        {q2, v2} =
          Enum.reduce(Map.fetch!(smap, cur)["transitions"], {rest, visited}, fn t, {qa, va} ->
            nxt = t["target"]

            if Map.has_key?(smap, nxt) and not MapSet.member?(va, nxt) do
              {:queue.in(nxt, qa), MapSet.put(va, nxt)}
            else
              {qa, va}
            end
          end)

        bfs_reach(q2, v2, smap)
    end
  end

  @spec check_fsm_isomorphic(map(), map()) :: {boolean(), [String.t()]}
  def check_fsm_isomorphic(fsm1, fsm2) do
    errs =
      if fsm1["initial"] != fsm2["initial"],
        do: ["Initial state differs: #{fsm1["initial"]} != #{fsm2["initial"]}"],
        else: []

    smap1 = Map.new(fsm1["states"], &{&1["state"], &1})
    smap2 = Map.new(fsm2["states"], &{&1["state"], &1})

    if MapSet.new(Map.keys(smap1)) != MapSet.new(Map.keys(smap2)) do
      {false, errs ++ ["State sets differ: |S1|=#{map_size(smap1)}, |S2|=#{map_size(smap2)}"]}
    else
      tr_errs =
        Enum.find_value(Map.keys(smap1), fn sid ->
          t1 =
            smap1[sid]["transitions"]
            |> Enum.map(&{&1["input"], &1["kind"], &1["target"], &1["output"]})
            |> Enum.sort()

          t2 =
            smap2[sid]["transitions"]
            |> Enum.map(&{&1["input"], &1["kind"], &1["target"], &1["output"]})
            |> Enum.sort()

          if t1 != t2, do: "Transitions differ at #{sid}", else: nil
        end)

      errs2 = if tr_errs, do: errs ++ [tr_errs], else: errs
      {errs2 == [], errs2}
    end
  end

  @spec verify_model(String.t(), String.t(), Options.t(), pos_integer(), pos_integer()) ::
          {Result.t(), map(), String.t()}
  def verify_model(name, xml_text, %Options{} = opts \\ %Options{}, n_walks \\ 12, walk_steps \\ 25) do
    orig_doc = Parser.parse(xml_text)
    fsm = Compiler.compile(orig_doc, opts)
    {dangling, nulls, nondet, unreachable, wf_errs} = check_fsm_well_formed(fsm)
    well_formed = wf_errs == []

    {rev_xml, decomp_report} = Decompiler.decompile_to_xml(fsm)
    rev_doc = Parser.parse(rev_xml)

    ast_iso = IR.canonical_ast(orig_doc) == IR.canonical_ast(rev_doc)

    errs =
      wf_errs ++
        decomp_report.errors ++
        if(not ast_iso, do: ["Canonical AST mismatch between original and reversed SCXML"], else: [])

    recompiled_fsm = Compiler.compile(rev_doc, opts)
    {fsm_iso, iso_errs} = check_fsm_isomorphic(fsm, recompiled_fsm)
    errs = errs ++ iso_errs

    # 3-way differential replay via random walks
    walks = Algorithms.generate_random_walks(fsm, n_walks, walk_steps, 42)

    {diff_steps, diff_divs, errs} =
      Enum.reduce(walks, {0, 0, errs}, fn w, {ds, dd, e_acc} ->
        uc = UseCaseTranslator.translate_trace(fsm, w)
        ds2 = ds + length(w.steps)

        {dd1, e1} =
          case UseCaseTranslator.replay_on_scxml(uc, orig_doc, fsm) do
            {:ok, _} -> {dd, e_acc}
            {:error, msg} -> {dd + 1, e_acc ++ ["Original replay failed (#{w.name}): #{msg}"]}
          end

        case UseCaseTranslator.replay_on_scxml(uc, rev_doc, fsm) do
          {:ok, _} -> {ds2, dd1, e1}
          {:error, msg} -> {ds2, dd1 + 1, e1 ++ ["Reversed replay failed (#{w.name}): #{msg}"]}
        end
      end)

    stats = fsm["schema"]["reachability_stats"]

    res = %Result{
      name: name,
      well_formed: well_formed,
      ast_isomorphic: ast_iso,
      fsm_isomorphic: fsm_iso,
      differential_passed: diff_divs == 0,
      states_count: stats["reachable_states"],
      transitions_count: stats["total_transitions"],
      unique_configs: stats["unique_configs"],
      dangling_targets: dangling,
      null_inputs: nulls,
      nondeterministic_pairs: nondet,
      unreachable_states: unreachable,
      differential_steps: diff_steps,
      differential_divergences: diff_divs,
      decompile_report: decomp_report,
      errors: errs
    }

    {res, fsm, rev_xml}
  end
end
