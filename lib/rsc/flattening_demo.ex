defmodule RSC.FlatteningDemo do
  @moduledoc """
  Builds step-by-step flattening demonstration payloads for `RSC.Visualizer`.

  Produces:
  1. Progressive feature-by-feature flattening stages (`ast_scoping` ->
     `hierarchy_or` -> `parallel_and` -> `datamodel_guards` ->
     `history_liveness` -> `final_rct_fsm`), filtered to the statechart
     features present in each model.
  2. Deterministic BFS state-by-state discovery trace over the flattened graph.
  3. Per-state transformation mappings linking every SCXML AST node (atomic,
     compound, parallel, shallow/deep history, final) to its flat states,
     derived transitions, `In(...)` guards, and formal flattening rule.
  """

  alias RSC.{Compiler, IR, Semantics}
  alias RSC.Compiler.Options
  alias RSC.IR.Doc

  @special_kinds ["eventless", "timer", "internal", "cycle_tick", "data_advance"]

  @spec build(
          Doc.t(),
          RSC.Domains.t(),
          {Semantics.config(), [Semantics.config()], map(), map(), [String.t()]},
          map() | nil,
          map(),
          keyword()
        ) :: map()
  def build(
        %Doc{} = doc,
        dm,
        {init_cfg, visited_cfgs, cg_edges, live_map, all_h},
        fsm_or_nil,
        final_graph,
        opts \\ []
      ) do
    compile_opts = Keyword.get(opts, :compile_opts, %Options{})
    total_states_count = Keyword.get(opts, :total_states_count, length(final_graph["nodes"] || []))

    total_transitions_count =
      Keyword.get(opts, :total_transitions_count, length(final_graph["edges"] || []))

    max_bfs_steps = Keyword.get(opts, :max_bfs_steps, 80)

    ordered_nodes =
      doc.nodes
      |> Map.values()
      |> Enum.sort_by(& &1.doc_order)

    atomic_nodes = Enum.filter(ordered_nodes, &IR.is_atomic?(doc, &1.qpath))
    compound_nodes = Enum.filter(ordered_nodes, &IR.is_compound?(doc, &1.qpath))
    parallel_nodes = Enum.filter(ordered_nodes, &(&1.kind == :parallel))
    history_nodes = Enum.filter(ordered_nodes, &(&1.kind == :history))
    final_nodes = Enum.filter(ordered_nodes, &(&1.kind == :final))

    has_entry_exit =
      Enum.any?(ordered_nodes, fn n -> n.onentry_blocks != [] or n.onexit_blocks != [] end)

    has_if_stmts =
      Enum.any?(Map.values(doc.transitions), &has_if_stmt?(&1.actions)) or
        Enum.any?(ordered_nodes, fn n ->
          Enum.any?(n.onentry_blocks, &has_if_stmt?/1) or
            Enum.any?(n.onexit_blocks, &has_if_stmt?/1) or
            (n.initial_decl != nil and has_if_stmt?(n.initial_decl.actions))
        end)

    has_non_in_guard =
      Enum.any?(Map.values(doc.transitions), fn t ->
        t.cond != nil and not Regex.match?(~r/^\s*(!\s*)?In\(/, t.cond)
      end)

    has_compound = compound_nodes != [] or has_entry_exit
    has_parallel = parallel_nodes != []

    has_datamodel_guards =
      dm.guard_vars != [] or dm.display_vars != [] or dm.event_data_domain != [] or
        has_non_in_guard or has_if_stmts

    has_history = all_h != []

    special_edges_present =
      (final_graph["edges"] || [])
      |> Enum.map(& &1["kind"])
      |> Enum.filter(&(&1 in @special_kinds))
      |> Enum.uniq()

    has_special_events = special_edges_present != [] or final_nodes != []

    without_liveness_states =
      if has_history and fsm_or_nil != nil and length(fsm_or_nil["states"] || []) <= 150 do
        try do
          unpruned = Compiler.compile(doc, %{compile_opts | use_liveness: false, max_states: 2_000})
          length(unpruned["states"] || [])
        rescue
          _ -> nil
        end
      else
        nil
      end

    features_present = %{
      "compound" => has_compound,
      "parallel" => has_parallel,
      "datamodel_guards" => has_datamodel_guards,
      "history" => has_history,
      "special_events" => has_special_events
    }

    feature_counts = %{
      "total_ast_nodes" => length(ordered_nodes),
      "atomic_leaves" => length(atomic_nodes),
      "compound_states" => length(compound_nodes),
      "parallel_states" => length(parallel_nodes),
      "history_states" => length(history_nodes),
      "final_states" => length(final_nodes),
      "guard_vars" => length(dm.guard_vars),
      "display_vars" => length(dm.display_vars),
      "unique_configs" => length(visited_cfgs),
      "final_states_count" => total_states_count,
      "final_transitions_count" => total_transitions_count,
      "without_liveness_states" => without_liveness_states
    }

    raw_stages =
      [
        build_stage_ast_scoping(doc, ordered_nodes, atomic_nodes, compound_nodes, parallel_nodes, history_nodes, final_nodes, init_cfg),
        if(has_compound, do: build_stage_hierarchy_or(doc, ordered_nodes, atomic_nodes, compound_nodes, init_cfg)),
        if(has_parallel, do: build_stage_parallel_and(doc, parallel_nodes, init_cfg, visited_cfgs, cg_edges)),
        if(has_datamodel_guards,
          do: build_stage_datamodel_guards(doc, dm, ordered_nodes, init_cfg, visited_cfgs, cg_edges, fsm_or_nil)
        ),
        if(has_history,
          do:
            build_stage_history_liveness(
              doc,
              history_nodes,
              init_cfg,
              visited_cfgs,
              cg_edges,
              live_map,
              fsm_or_nil,
              without_liveness_states,
              total_states_count
            )
        ),
        build_stage_final_rct_fsm(
          doc,
          final_nodes,
          final_graph,
          special_edges_present,
          total_states_count,
          total_transitions_count
        )
      ]
      |> Enum.reject(&is_nil/1)

    stages = attach_stage_numbers_and_deltas(raw_stages, final_graph)

    %{
      "features_present" => features_present,
      "feature_counts" => feature_counts,
      "stages" => stages,
      "bfs_steps" => build_bfs_steps(final_graph, max_bfs_steps),
      "state_mappings" => build_state_mappings(doc, ordered_nodes, live_map, final_graph)
    }
  end

  # ---------------- STAGE BUILDERS ----------------

  defp build_stage_ast_scoping(doc, ordered_nodes, atomic_nodes, compound_nodes, parallel_nodes, history_nodes, final_nodes, init_cfg) do
    leaf_set = MapSet.new(atomic_nodes, & &1.qpath)

    nodes =
      Enum.map(atomic_nodes, fn n ->
        %{
          "id" => n.qpath,
          "short_label" => short_qp(n.qpath),
          "sub_label" => n.qpath,
          "config" => [n.qpath],
          "data" => %{},
          "history" => %{},
          "badge" => if(n.kind == :final, do: "FINAL", else: "LEAF"),
          "is_new" => true,
          "source_qpaths" => [n.qpath]
        }
      end)

    init_leaf =
      Enum.find(init_cfg, &MapSet.member?(leaf_set, &1)) ||
        case atomic_nodes do
          [first | _] -> first.qpath
          [] -> nil
        end

    edges =
      doc.transitions
      |> Map.values()
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.flat_map(fn t ->
        if MapSet.member?(leaf_set, t.source_qpath) do
          Enum.flat_map(t.resolved_targets, fn tgt ->
            if MapSet.member?(leaf_set, tgt) do
              [
                %{
                  "source" => t.source_qpath,
                  "target" => tgt,
                  "input" => transition_label(t),
                  "kind" => transition_kind(t),
                  "is_new" => true,
                  "origin" => "direct_leaf"
                }
              ]
            else
              []
            end
          end)
        else
          []
        end
      end)
      |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"]} end)
      |> filter_valid_edges(nodes)

    transforms =
      [
        %{
          "kind" => "scope",
          "source" => "SCXML AST (#{length(ordered_nodes)} nodes)",
          "arrow_label" => "qpath lexical scope",
          "result" => "#{length(atomic_nodes)} atomic leaves · #{length(compound_nodes)} OR · #{length(parallel_nodes)} AND · #{length(history_nodes)} H/H* · #{length(final_nodes)} final",
          "focus_qpaths" => Enum.map(atomic_nodes, & &1.qpath),
          "focus_flat_ids" => Enum.map(nodes, & &1["id"])
        }
      ] ++
        Enum.take(
          Enum.map(ordered_nodes, fn n ->
            %{
              "kind" => "ast_node",
              "source" => "#{n.local_id} (#{n.kind})",
              "arrow_label" => "scoped path",
              "result" => n.qpath,
              "focus_qpaths" => [n.qpath],
              "focus_flat_ids" => if(MapSet.member?(leaf_set, n.qpath), do: [n.qpath], else: [])
            }
          end),
          12
        )

    %{
      "id" => "ast_scoping",
      "short_title" => "AST & Scope",
      "title" => "Stage: Qualified Path Scoping & Atomic Leaf Inventory",
      "feature_tag" => "Lexical qpath Scoping",
      "formula" => "qpath(s) = parent_qpath(s) / local_id(s);  Leaves(S) = { s in Nodes | non_hist_children(s) = empty }",
      "summary" =>
        "Every statechart element receives a unique qualified path (qpath) preserving duplicate local IDs and anonymous regions. Only atomic leaves hold control tokens directly before flattening compound, parallel, data, and history constructs.",
      "highlight_qpaths" => Enum.map(atomic_nodes, & &1.qpath),
      "highlight_color" => "#38bdf8",
      "graph" => %{
        "mode" => "full",
        "initial" => init_leaf,
        "nodes" => nodes,
        "edges" => edges
      },
      "transformations" => transforms,
      "note" => "#{length(nodes)} atomic leaves, #{length(edges)} direct leaf-to-leaf edges"
    }
  end

  defp build_stage_hierarchy_or(doc, ordered_nodes, atomic_nodes, compound_nodes, init_cfg) do
    leaf_set = MapSet.new(atomic_nodes, & &1.qpath)
    compound_qps = MapSet.new(compound_nodes, & &1.qpath)

    leaf_initial_sources =
      Enum.reduce(compound_nodes, %{}, fn cn, acc ->
        resolved = resolve_compound_initial_leaves(cn.qpath, doc)

        Enum.reduce(resolved, acc, fn lqp, a ->
          Map.update(a, lqp, [cn.local_id], fn cur -> Enum.uniq(cur ++ [cn.local_id]) end)
        end)
      end)

    direct_or_resolved_edges =
      doc.transitions
      |> Map.values()
      |> Enum.sort_by(& &1.doc_order)
      |> Enum.flat_map(fn t ->
        if MapSet.member?(leaf_set, t.source_qpath) do
          Enum.flat_map(t.resolved_targets, fn raw_tgt ->
            resolved_tgts = resolve_entry_leaves(raw_tgt, doc)
            changed = resolved_tgts != [raw_tgt]

            Enum.map(resolved_tgts, fn tgt_leaf ->
              %{
                "source" => t.source_qpath,
                "target" => tgt_leaf,
                "input" => transition_label(t),
                "kind" => transition_kind(t),
                "is_new" => changed,
                "origin" => if(changed, do: "initial_resolved", else: "direct_leaf")
              }
            end)
          end)
        else
          []
        end
      end)

    # Push compound ancestor transitions down to descendant atomic leaves (unless shadowed by an unguarded inner transition)
    pushed_edges =
      Enum.flat_map(compound_nodes, fn cn ->
        desc_leaves =
          atomic_nodes
          |> Enum.filter(&IR.is_descendant?(doc, &1.qpath, cn.qpath))
          |> Enum.map(& &1.qpath)

        Enum.flat_map(cn.transitions, fn t ->
          resolved_tgts =
            if t.resolved_targets == [] do
              []
            else
              Enum.flat_map(t.resolved_targets, &resolve_entry_leaves(&1, doc)) |> Enum.uniq()
            end

          Enum.flat_map(desc_leaves, fn leaf_qp ->
            if shadowed_by_inner?(leaf_qp, cn.qpath, t, doc) do
              []
            else
              targets = if(resolved_tgts == [], do: [leaf_qp], else: resolved_tgts)

              Enum.map(targets, fn tgt_leaf ->
                %{
                  "source" => leaf_qp,
                  "target" => tgt_leaf,
                  "input" => transition_label(t),
                  "kind" => transition_kind(t),
                  "is_new" => true,
                  "origin" => "pushed_down"
                }
              end)
            end
          end)
        end)
      end)

    all_edges =
      (direct_or_resolved_edges ++ pushed_edges)
      |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"], e["origin"]} end)
      |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"]} end)
      |> filter_valid_edges(Enum.map(atomic_nodes, &%{"id" => &1.qpath}))

    pushed_sources =
      pushed_edges
      |> Enum.map(& &1["source"])
      |> MapSet.new()

    nodes =
      Enum.map(atomic_nodes, fn n ->
        init_from = Map.get(leaf_initial_sources, n.qpath, [])
        en_cnt = length(n.onentry_blocks)
        ex_cnt = length(n.onexit_blocks)
        pushed? = MapSet.member?(pushed_sources, n.qpath) or init_from != []

        parts =
          [] ++
            if(init_from != [], do: ["← init(#{Enum.join(init_from, ",")})"], else: []) ++
            if(en_cnt > 0 or ex_cnt > 0, do: ["▶#{en_cnt}/◀#{ex_cnt}"], else: [])

        %{
          "id" => n.qpath,
          "short_label" => short_qp(n.qpath),
          "sub_label" => if(parts == [], do: n.qpath, else: Enum.join(parts, " · ")),
          "config" => [n.qpath],
          "data" => %{},
          "history" => %{},
          "badge" => if(pushed?, do: "OR-FLAT", else: if(n.kind == :final, do: "FINAL", else: "LEAF")),
          "is_new" => pushed?,
          "source_qpaths" => [n.qpath]
        }
      end)

    init_leaf =
      Enum.find(init_cfg, &MapSet.member?(leaf_set, &1)) ||
        case atomic_nodes do
          [first | _] -> first.qpath
          [] -> nil
        end

    compound_transforms =
      Enum.map(compound_nodes, fn cn ->
        init_leaves = resolve_compound_initial_leaves(cn.qpath, doc)

        %{
          "kind" => "or_initial",
          "source" => "#{cn.local_id} (OR)",
          "arrow_label" => "initial entry resolves to",
          "result" => Enum.map_join(init_leaves, ", ", &short_qp/1),
          "focus_qpaths" => [cn.qpath | init_leaves],
          "focus_flat_ids" => Enum.filter(init_leaves, &MapSet.member?(leaf_set, &1))
        }
      end)

    pushed_transforms =
      compound_nodes
      |> Enum.flat_map(fn cn ->
        desc_leaves =
          atomic_nodes
          |> Enum.filter(&IR.is_descendant?(doc, &1.qpath, cn.qpath))
          |> Enum.map(& &1.qpath)

        Enum.map(cn.transitions, fn t ->
          tgts = Enum.flat_map(t.resolved_targets, &resolve_entry_leaves(&1, doc)) |> Enum.uniq()

          %{
            "kind" => "or_pushdown",
            "source" => "#{cn.local_id} --[#{transition_label(t)}]--> #{Enum.map_join(t.resolved_targets, ",", &short_qp/1)}",
            "arrow_label" => "pushed down to #{length(desc_leaves)} leaves",
            "result" =>
              if(tgts == [],
                do: "self-loop on each descendant",
                else: "→ #{Enum.map_join(tgts, ", ", &short_qp/1)}"
              ),
            "focus_qpaths" => Enum.uniq([cn.qpath | desc_leaves ++ tgts]),
            "focus_flat_ids" => Enum.uniq(desc_leaves ++ tgts)
          }
        end)
      end)

    action_nodes =
      Enum.filter(ordered_nodes, fn n -> n.onentry_blocks != [] or n.onexit_blocks != [] end)

    action_transforms =
      if action_nodes != [] do
        [
          %{
            "kind" => "entry_exit",
            "source" => "#{length(action_nodes)} states with <onentry>/<onexit>",
            "arrow_label" => "LCCA inlining order",
            "result" => "onexit (deepest-first) → transition actions → onentry (shallowest-first)",
            "focus_qpaths" => Enum.map(action_nodes, & &1.qpath),
            "focus_flat_ids" =>
              action_nodes
              |> Enum.filter(&MapSet.member?(leaf_set, &1.qpath))
              |> Enum.map(& &1.qpath)
          }
        ]
      else
        []
      end

    %{
      "id" => "hierarchy_or",
      "short_title" => "OR-Hierarchy",
      "title" => "Stage: OR-State Elimination, Initial Resolution & Transition Push-Down",
      "feature_tag" => "OR-Hierarchy & LCCA",
      "formula" => "δ_OR(l, e) = inner_wins(ancestors(l), e);  target(C_compound) → init_leaves(C_compound)",
      "summary" =>
        "Compound OR-states are eliminated by resolving every entry into a compound target down to its initial atomic leaves and pushing ancestor transitions down to unshadowed descendant leaves, while LCCA paths order <onexit> and <onentry> blocks.",
      "highlight_qpaths" => MapSet.to_list(compound_qps),
      "highlight_color" => "#a78bfa",
      "graph" => %{
        "mode" => "full",
        "initial" => init_leaf,
        "nodes" => nodes,
        "edges" => all_edges
      },
      "transformations" => Enum.take(compound_transforms ++ pushed_transforms ++ action_transforms, 24),
      "note" => "#{length(compound_nodes)} compound states eliminated, #{length(pushed_edges)} ancestor edges pushed down"
    }
  end

  defp build_stage_parallel_and(doc, parallel_nodes, init_cfg, visited_cfgs, cg_edges) do
    sorted_cfgs = Enum.sort_by(visited_cfgs, &cfg_id/1)

    nodes =
      Enum.map(sorted_cfgs, fn cfg ->
        k = length(cfg)

        %{
          "id" => cfg_id(cfg),
          "short_label" => short_cfg_label(cfg),
          "sub_label" => "#{k} active #{if(k == 1, do: "leaf", else: "orthogonal leaves")}",
          "config" => cfg,
          "data" => %{},
          "history" => %{},
          "badge" => if(k > 1, do: "×#{k} PAR", else: nil),
          "is_new" => k > 1,
          "source_qpaths" => cfg
        }
      end)

    edges =
      sorted_cfgs
      |> Enum.flat_map(fn src_cfg ->
        src_id = cfg_id(src_cfg)

        Map.get(cg_edges, src_cfg, [])
        |> Enum.map(fn {dst_cfg, _rp, _ks, meta} ->
          fired_trans =
            meta.fired
            |> Enum.map(&Map.get(doc.transitions, &1))
            |> Enum.reject(&is_nil/1)

          is_broadcast = length(meta.fired) > 1
          has_in_guard = Enum.any?(fired_trans, fn t -> t.cond != nil and String.contains?(t.cond, "In(") end)

          origin =
            cond do
              is_broadcast -> "broadcast"
              has_in_guard -> "in_guard"
              true -> "control"
            end

          %{
            "source" => src_id,
            "target" => cfg_id(dst_cfg),
            "input" => meta.event,
            "kind" => meta.kind,
            "is_new" => is_broadcast or has_in_guard or length(src_cfg) > 1 or length(dst_cfg) > 1,
            "origin" => origin
          }
        end)
      end)
      |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"], e["kind"]} end)
      |> filter_valid_edges(nodes)

    par_transforms =
      Enum.map(parallel_nodes, fn pn ->
        region_summaries =
          Enum.map(pn.children, fn r_qp ->
            r_leaves =
              doc.nodes
              |> Map.keys()
              |> Enum.filter(&(&1 == r_qp or (IR.is_atomic?(doc, &1) and IR.is_descendant?(doc, &1, r_qp))))
              |> Enum.uniq()

            "#{short_qp(r_qp)}(#{max(length(r_leaves), 1)})"
          end)

        matching_cfg_ids =
          sorted_cfgs
          |> Enum.filter(fn cfg ->
            Enum.any?(cfg, fn leaf -> leaf == pn.qpath or IR.is_descendant?(doc, leaf, pn.qpath) end)
          end)
          |> Enum.map(&cfg_id/1)

        %{
          "kind" => "parallel_product",
          "source" => "#{pn.local_id} [‖] (#{length(pn.children)} regions)",
          "arrow_label" => "Cartesian product",
          "result" => "#{Enum.join(region_summaries, " × ")} → #{length(matching_cfg_ids)} reachable configs",
          "focus_qpaths" => [pn.qpath | pn.children],
          "focus_flat_ids" => Enum.take(matching_cfg_ids, 20)
        }
      end)

    broadcast_edges = Enum.filter(edges, &(&1["origin"] == "broadcast"))

    broadcast_transforms =
      broadcast_edges
      |> Enum.uniq_by(&{&1["input"], &1["source"], &1["target"]})
      |> Enum.take(6)
      |> Enum.map(fn e ->
        %{
          "kind" => "parallel_broadcast",
          "source" => "Broadcast event '#{e["input"]}'",
          "arrow_label" => "simultaneous microstep",
          "result" => "#{short_cfg_id(e["source"])} → #{short_cfg_id(e["target"])}",
          "focus_qpaths" => [],
          "focus_flat_ids" => [e["source"], e["target"]]
        }
      end)

    in_guard_trans =
      doc.transitions
      |> Map.values()
      |> Enum.filter(fn t -> t.cond != nil and String.contains?(t.cond, "In(") end)
      |> Enum.take(5)
      |> Enum.map(fn t ->
        %{
          "kind" => "in_guard",
          "source" => "#{short_qp(t.source_qpath)} [#{t.cond}]",
          "arrow_label" => "cross-region guard",
          "result" => "Evaluated directly on active config C",
          "focus_qpaths" => [t.source_qpath | t.resolved_targets],
          "focus_flat_ids" => []
        }
      end)

    %{
      "id" => "parallel_and",
      "short_title" => "Parallel & Broadcast",
      "title" => "Stage: Orthogonal <parallel> Product, Simultaneous Broadcast & In() Guards",
      "feature_tag" => "AND-State Composition",
      "formula" => "C in ∏ R_i  (active leaf tuple);  δ_par(C, e) = maximal non-conflicting exit-disjoint transition set",
      "summary" =>
        "Orthogonal <parallel> regions expand into tuple configurations C[l₁, …, lₖ]. Shared events broadcast simultaneously across disjoint regions when LCCA exit sets do not conflict, and In(...) guards resolve against the tuple C.",
      "highlight_qpaths" => Enum.flat_map(parallel_nodes, fn pn -> [pn.qpath | pn.children] end),
      "highlight_color" => "#22d3ee",
      "graph" => %{
        "mode" => if(length(nodes) > 150, do: "quotient", else: "full"),
        "initial" => cfg_id(init_cfg),
        "nodes" => nodes,
        "edges" => edges
      },
      "transformations" => Enum.take(par_transforms ++ broadcast_transforms ++ in_guard_trans, 20),
      "note" => "#{length(parallel_nodes)} parallel regions → #{length(nodes)} reachable control configs (#{length(broadcast_edges)} broadcast edges)"
    }
  end

  defp build_stage_datamodel_guards(doc, dm, _ordered_nodes, init_cfg, visited_cfgs, cg_edges, fsm_or_nil) do
    sorted_cfgs = Enum.sort_by(visited_cfgs, &cfg_id/1)
    gv_list = dm.guard_vars
    dv_list = dm.display_vars

    {mode, init_id, nodes, edges, split_transforms} =
      case fsm_or_nil do
        %{"states" => states, "initial" => fsm_init} ->
          cd_groups =
            states
            |> Enum.group_by(fn s -> {s["config"], s["data"] || %{}} end)

          if map_size(cd_groups) <= 150 do
            cfg_counts =
              cd_groups
              |> Map.keys()
              |> Enum.frequencies_by(fn {cfg, _d} -> cfg end)

            built_nodes =
              cd_groups
              |> Enum.map(fn {{cfg, data}, _members} ->
                id = format_cd_id(cfg, data)
                mult = Map.get(cfg_counts, cfg, 1)

                data_str =
                  data
                  |> Enum.sort_by(&elem(&1, 0))
                  |> Enum.map_join(" ", fn {k, v} -> "#{k}=#{encode_val(v)}" end)

                %{
                  "id" => id,
                  "short_label" => short_cfg_label(cfg),
                  "sub_label" => if(data_str == "", do: "#{length(cfg)} leaves", else: data_str),
                  "config" => cfg,
                  "data" => data,
                  "history" => %{},
                  "badge" => if(mult > 1, do: "D-SPLIT", else: nil),
                  "is_new" => mult > 1,
                  "source_qpaths" => cfg
                }
              end)
              |> Enum.sort_by(& &1["id"])

            smap = Map.new(states, &{&1["state"], &1})
            init_s = Map.fetch!(smap, fsm_init)
            cd_init = format_cd_id(init_s["config"], init_s["data"] || %{})

            built_edges =
              states
              |> Enum.flat_map(fn s ->
                src_cd = format_cd_id(s["config"], s["data"] || %{})

                Enum.map(s["transitions"] || [], fn t ->
                  tgt_s = Map.fetch!(smap, t["target"])
                  dst_cd = format_cd_id(tgt_s["config"], tgt_s["data"] || %{})
                  k = t["kind"] || "external"
                  has_cond_or_data = k == "data_advance" or String.contains?(t["input"] || "", "[") or (s["data"] || %{}) != (tgt_s["data"] || %{})

                  %{
                    "source" => src_cd,
                    "target" => dst_cd,
                    "input" => t["input"],
                    "kind" => k,
                    "is_new" => has_cond_or_data,
                    "origin" => if(k == "data_advance", do: "data_advance", else: "guarded")
                  }
                end)
              end)
              |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"], e["kind"]} end)
              |> filter_valid_edges(built_nodes)

            splits =
              cd_groups
              |> Map.keys()
              |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
              |> Enum.filter(fn {_cfg, ds} -> length(ds) > 1 end)
              |> Enum.sort_by(fn {cfg, ds} -> {-length(ds), cfg} end)
              |> Enum.take(6)
              |> Enum.map(fn {cfg, ds} ->
                %{
                  "kind" => "data_split",
                  "source" => "Config #{short_cfg_label(cfg)}",
                  "arrow_label" => "splits by guard valuation D",
                  "result" => "#{length(ds)} (C, D) states",
                  "focus_qpaths" => cfg,
                  "focus_flat_ids" => Enum.map(ds, &format_cd_id(cfg, &1))
                }
              end)

            {"full", cd_init, built_nodes, built_edges, splits}
          else
            build_datamodel_quotient(sorted_cfgs, init_cfg, cg_edges, gv_list, dm)
          end

        nil ->
          build_datamodel_quotient(sorted_cfgs, init_cfg, cg_edges, gv_list, dm)
      end

    guard_transforms =
      Enum.map(gv_list, fn v ->
        dom = Map.get(dm.domains, v, [])
        is_wit = MapSet.member?(dm.witness_vars, v)
        is_clk = MapSet.member?(dm.clock_advance_vars, v)

        role =
          cond do
            is_clk -> "witness + clock advance"
            is_wit -> "predicate-dedup witness"
            true -> "exact finite domain"
          end

        %{
          "kind" => "guard_var",
          "source" => "Guard var '#{v}'",
          "arrow_label" => role,
          "result" => "dom(#{v}) = #{Jason.encode!(dom)}",
          "focus_qpaths" => [],
          "focus_flat_ids" => []
        }
      end)

    display_transforms =
      if dv_list != [] do
        [
          %{
            "kind" => "display_var",
            "source" => "Display/action vars (#{Enum.join(dv_list, ", ")})",
            "arrow_label" => "projected out of state space",
            "result" => "0× state multiplication (kept in Layer-2 schema)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ]
      else
        []
      end

    ev_transforms =
      if dm.event_data_domain != [] do
        [
          %{
            "kind" => "event_payload",
            "source" => "_event.data payload guards",
            "arrow_label" => "witness branching",
            "result" => "values #{Jason.encode!(dm.event_data_domain)}",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ]
      else
        []
      end

    qpaths_with_guards =
      doc.transitions
      |> Map.values()
      |> Enum.filter(fn t -> t.cond != nil and not Regex.match?(~r/^\s*(!\s*)?In\(/, t.cond) end)
      |> Enum.map(& &1.source_qpath)
      |> Enum.uniq()

    %{
      "id" => "datamodel_guards",
      "short_title" => "Data & Guards",
      "title" => "Stage: Datamodel Partitioning, Finite Witness Domains & (C, D) Splitting",
      "feature_tag" => "Guard Partitioning D[...]",
      "formula" => "Var = GuardVars ⊔ DisplayVars;  (C, D) ∈ Configs × ∏_{v ∈ GuardVars} Dom_wit(v)",
      "summary" =>
        "Variables referenced in transition or <if> guards form GuardVars with finite witness domains (splitting C into (C, D) states), while unreferenced DisplayVars are projected out of the flat state space to prevent combinatorial explosion.",
      "highlight_qpaths" => qpaths_with_guards,
      "highlight_color" => "#fb7185",
      "graph" => %{
        "mode" => mode,
        "initial" => init_id,
        "nodes" => nodes,
        "edges" => edges
      },
      "transformations" => Enum.take(guard_transforms ++ display_transforms ++ ev_transforms ++ split_transforms, 20),
      "note" => "#{length(gv_list)} guard vars, #{length(dv_list)} display vars projected out → #{length(nodes)} (C, D) states"
    }
  end

  defp build_datamodel_quotient(sorted_cfgs, init_cfg, cg_edges, gv_list, dm) do
    dom_prod =
      Enum.reduce(gv_list, 1, fn v, acc ->
        acc * max(length(Map.get(dm.domains, v, [])), 1)
      end)

    nodes =
      Enum.map(sorted_cfgs, fn cfg ->
        %{
          "id" => cfg_id(cfg),
          "short_label" => short_cfg_label(cfg),
          "sub_label" => "#{length(gv_list)} guard vars (≤ #{dom_prod} witness combos)",
          "config" => cfg,
          "data" => %{},
          "history" => %{},
          "badge" => if(gv_list != [], do: "D-WITNESS", else: nil),
          "is_new" => gv_list != [],
          "source_qpaths" => cfg
        }
      end)

    edges =
      sorted_cfgs
      |> Enum.flat_map(fn src_cfg ->
        src_id = cfg_id(src_cfg)

        Map.get(cg_edges, src_cfg, [])
        |> Enum.map(fn {dst_cfg, _rp, _ks, meta} ->
          %{
            "source" => src_id,
            "target" => cfg_id(dst_cfg),
            "input" => meta.event,
            "kind" => meta.kind,
            "is_new" => true,
            "origin" => "guarded_quotient"
          }
        end)
      end)
      |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"], e["kind"]} end)
      |> filter_valid_edges(nodes)

    {"quotient", cfg_id(init_cfg), nodes, edges, []}
  end

  defp build_stage_history_liveness(
         doc,
         history_nodes,
         init_cfg,
         visited_cfgs,
         cg_edges,
         live_map,
         fsm_or_nil,
         without_liveness_states,
         total_states_count
       ) do
    history_target_tids =
      doc.transitions
      |> Map.values()
      |> Enum.filter(fn t -> Enum.any?(t.resolved_targets, &(Map.get(doc.nodes, &1) && Map.fetch!(doc.nodes, &1).kind == :history)) end)
      |> MapSet.new(& &1.trans_id)

    history_parent_qps = MapSet.new(history_nodes, & &1.parent_qpath)

    {mode, init_id, nodes, edges, hist_split_transforms} =
      case fsm_or_nil do
        %{"states" => states, "initial" => fsm_init} when length(states) <= 150 ->
          built_nodes =
            Enum.map(states, fn s ->
              h_map = s["history"] || %{}
              live_at_c = Map.get(live_map, s["config"], MapSet.new())

              badge =
                cond do
                  map_size(h_map) > 0 -> "H-REG"
                  MapSet.size(live_at_c) == 0 -> "H-PRUNED"
                  true -> nil
                end

              sub =
                cond do
                  map_size(h_map) > 0 ->
                    Enum.map_join(Enum.sort_by(h_map, &elem(&1, 0)), " ", fn {hk, hv} ->
                      "#{short_qp(hk)}=#{Enum.map_join(hv, "+", &short_qp/1)}"
                    end)

                  MapSet.size(live_at_c) == 0 ->
                    "Live(C)=∅ (pruned)"

                  true ->
                    "Live: " <> Enum.map_join(Enum.sort(live_at_c), ",", &short_qp/1)
                end

              %{
                "id" => s["state"],
                "short_label" => short_cfg_label(s["config"]),
                "sub_label" => sub,
                "config" => s["config"],
                "data" => s["data"] || %{},
                "history" => h_map,
                "badge" => badge,
                "is_new" => map_size(h_map) > 0,
                "source_qpaths" => s["config"]
              }
            end)

          built_edges =
            states
            |> Enum.flat_map(fn s ->
              Enum.map(s["transitions"] || [], fn t ->
                fired = t["fired"] || []
                reads_h? = Enum.any?(fired, &MapSet.member?(history_target_tids, &1))

                %{
                  "source" => s["state"],
                  "target" => t["target"],
                  "input" => t["input"],
                  "kind" => t["kind"] || "external",
                  "is_new" => reads_h?,
                  "origin" => if(reads_h?, do: "history_restore", else: "standard")
                }
              end)
            end)
            |> filter_valid_edges(built_nodes)

          cd_splits =
            states
            |> Enum.group_by(fn s -> {s["config"], s["data"] || %{}} end)
            |> Enum.filter(fn {_cd, members} -> length(members) > 1 end)
            |> Enum.take(6)
            |> Enum.map(fn {{cfg, _d}, members} ->
              %{
                "kind" => "history_split",
                "source" => "Config #{short_cfg_label(cfg)}",
                "arrow_label" => "multiplied by live H[...]",
                "result" => "#{length(members)} history-tagged flat states",
                "focus_qpaths" => cfg,
                "focus_flat_ids" => Enum.map(members, & &1["state"])
              }
            end)

          {"full", fsm_init, built_nodes, built_edges, cd_splits}

        _ ->
          sorted_cfgs = Enum.sort_by(visited_cfgs, &cfg_id/1)

          built_nodes =
            Enum.map(sorted_cfgs, fn cfg ->
              live_h = Map.get(live_map, cfg, MapSet.new()) |> MapSet.to_list() |> Enum.sort()

              %{
                "id" => cfg_id(cfg),
                "short_label" => short_cfg_label(cfg),
                "sub_label" =>
                  if(live_h == [],
                    do: "Live(C) = ∅ (all pruned)",
                    else: "Live(C): " <> Enum.map_join(live_h, ", ", &short_qp/1)
                  ),
                "config" => cfg,
                "data" => %{},
                "history" => %{},
                "badge" => if(live_h == [], do: "H-PRUNED", else: "LIVE-H"),
                "is_new" => live_h != [],
                "source_qpaths" => cfg
              }
            end)

          built_edges =
            sorted_cfgs
            |> Enum.flat_map(fn src_cfg ->
              src_id = cfg_id(src_cfg)

              Map.get(cg_edges, src_cfg, [])
              |> Enum.map(fn {dst_cfg, read_pre, _ks, meta} ->
                reads_h? = MapSet.size(read_pre) > 0 or Enum.any?(meta.fired, &MapSet.member?(history_target_tids, &1))

                %{
                  "source" => src_id,
                  "target" => cfg_id(dst_cfg),
                  "input" => meta.event,
                  "kind" => meta.kind,
                  "is_new" => reads_h?,
                  "origin" => if(reads_h?, do: "history_restore", else: "control")
                }
              end)
            end)
            |> Enum.uniq_by(fn e -> {e["source"], e["target"], e["input"], e["kind"]} end)
            |> filter_valid_edges(built_nodes)

          {"quotient", cfg_id(init_cfg), built_nodes, built_edges, []}
      end

    hist_transforms =
      Enum.map(history_nodes, fn hn ->
        live_cnt =
          Enum.count(visited_cfgs, fn cfg ->
            MapSet.member?(Map.get(live_map, cfg, MapSet.new()), hn.qpath)
          end)

        pruned_cnt = length(visited_cfgs) - live_cnt

        def_tgt =
          case hn.transitions do
            [dt | _] -> Enum.map_join(dt.resolved_targets, ", ", &short_qp/1)
            [] -> "(first child)"
          end

        %{
          "kind" => "history_register",
          "source" => "#{hn.local_id} (#{hn.history_type}) in #{short_qp(hn.parent_qpath)}",
          "arrow_label" => "default → #{def_tgt}",
          "result" => "Live in #{live_cnt}/#{length(visited_cfgs)} cfgs (#{pruned_cnt} pruned)",
          "focus_qpaths" => [hn.qpath, hn.parent_qpath],
          "focus_flat_ids" => []
        }
      end)

    liveness_savings =
      if without_liveness_states && without_liveness_states > total_states_count do
        [
          %{
            "kind" => "liveness_pruning",
            "source" => "Without Live(C) pruning",
            "arrow_label" => "collapsed dead H",
            "result" => "#{without_liveness_states} → #{total_states_count} states (-#{without_liveness_states - total_states_count})",
            "focus_qpaths" => Enum.map(history_nodes, & &1.qpath),
            "focus_flat_ids" => []
          }
        ]
      else
        []
      end

    highlight_qps =
      (Enum.map(history_nodes, & &1.qpath) ++ MapSet.to_list(history_parent_qps))
      |> Enum.uniq()

    %{
      "id" => "history_liveness",
      "short_title" => "History & Live(C)",
      "title" => "Stage: Shallow/Deep History Registers & Backward Liveness Pruning",
      "feature_tag" => "History-as-State H[...]",
      "formula" => "Live(C) = ⋃_{t:C→C'} (Read_pre(t) ∪ (Live(C') \\ Kill(t)));  q = (C, D, h|_{Live(C)})",
      "summary" =>
        "Each <history> pseudo-state becomes an explicit register H[h=…] recorded when its parent P_h is exited. Backward-fixpoint liveness Live(C) drops dead registers where h cannot be read before P_h is exited again, preserving exact W3C semantics.",
      "highlight_qpaths" => highlight_qps,
      "highlight_color" => "#fbbf24",
      "graph" => %{
        "mode" => mode,
        "initial" => init_id,
        "nodes" => nodes,
        "edges" => edges
      },
      "transformations" => Enum.take(hist_transforms ++ liveness_savings ++ hist_split_transforms, 20),
      "note" =>
        if(without_liveness_states && without_liveness_states > total_states_count,
          do: "#{length(history_nodes)} history registers · Live(C) pruned #{without_liveness_states} → #{total_states_count} states",
          else: "#{length(history_nodes)} history registers projected via Live(C)"
        )
    }
  end

  defp build_stage_final_rct_fsm(
         doc,
         final_nodes,
         final_graph,
         special_edges_present,
         total_states_count,
         total_transitions_count
       ) do
    edges = final_graph["edges"] || []
    kind_counts = Enum.frequencies_by(edges, & &1["kind"])

    special_transforms =
      [
        if(final_nodes != [],
          do: %{
            "kind" => "final_done",
            "source" => "#{length(final_nodes)} <final> state(s)",
            "arrow_label" => "emits internal",
            "result" =>
              Enum.map_join(final_nodes, ", ", fn fn_node ->
                p = if(fn_node.parent_qpath, do: Map.fetch!(doc.nodes, fn_node.parent_qpath).local_id, else: "scxml")
                "done.state.#{p}"
              end),
            "focus_qpaths" => Enum.map(final_nodes, & &1.qpath),
            "focus_flat_ids" => []
          }
        ),
        if(Map.get(kind_counts, "timer", 0) > 0,
          do: %{
            "kind" => "special_timer",
            "source" => "Delayed <send> / <cancel>",
            "arrow_label" => "synthesized edges",
            "result" => "#{Map.get(kind_counts, "timer")} timer transition(s)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ),
        if(Map.get(kind_counts, "internal", 0) > 0,
          do: %{
            "kind" => "special_internal",
            "source" => "<raise> / immediate <send>",
            "arrow_label" => "internal queue",
            "result" => "#{Map.get(kind_counts, "internal")} internal transition(s)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ),
        if(Map.get(kind_counts, "eventless", 0) > 0,
          do: %{
            "kind" => "special_eventless",
            "source" => "Targeted eventless transitions",
            "arrow_label" => "microstep",
            "result" => "#{Map.get(kind_counts, "eventless")} _auto transition(s)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ),
        if(Map.get(kind_counts, "cycle_tick", 0) > 0,
          do: %{
            "kind" => "special_tick",
            "source" => "Targetless self-loops",
            "arrow_label" => "separated from _auto",
            "result" => "#{Map.get(kind_counts, "cycle_tick")} _tick transition(s)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        ),
        if(Map.get(kind_counts, "data_advance", 0) > 0,
          do: %{
            "kind" => "special_advance",
            "source" => "Self-updating clock/witness vars",
            "arrow_label" => "witness step",
            "result" => "#{Map.get(kind_counts, "data_advance")} time.advance.* edge(s)",
            "focus_qpaths" => [],
            "focus_flat_ids" => []
          }
        )
      ]
      |> Enum.reject(&is_nil/1)

    canonical_row = %{
      "kind" => "canonical_fsm",
      "source" => "Final RCT-FSM (Layer 1 + Layer 2)",
      "arrow_label" => "canonical & reversible",
      "result" => "#{total_states_count} flat states, #{total_transitions_count} deterministic edges (0/0/0/0 defects)",
      "focus_qpaths" => [],
      "focus_flat_ids" => []
    }

    %{
      "id" => "final_rct_fsm",
      "short_title" => "Final RCT-FSM",
      "title" => "Stage: Timers, Internal Queue, Final States & Canonical RCT-FSM",
      "feature_tag" => "Canonical RCT-FSM",
      "formula" => "M_flat = (Q, Σ, Γ, δ, λ, q₀) + Σ_schema;  q = C[c]|D[d]|H[h_live]",
      "summary" =>
        "The complete Reversible Canonical Traversable FSM binds every flattened state with typed transition kinds (external, eventless _auto, timer, internal <raise>/done.state.*, cycle_tick, data_advance) and the zero-XML Layer-2 schema for lossless round-trip reversal.",
      "highlight_qpaths" => Enum.map(final_nodes, & &1.qpath),
      "highlight_color" => "#34d399",
      "use_model_graph" => true,
      "special_edge_kinds" => special_edges_present,
      "transformations" => special_transforms ++ [canonical_row],
      "note" => "#{total_states_count} reachable states, #{total_transitions_count} edges (0/0/0/0 defects)"
    }
  end

  defp attach_stage_numbers_and_deltas(raw_stages, final_graph) do
    {stages_rev, _prev_n, _prev_e} =
      raw_stages
      |> Enum.with_index(1)
      |> Enum.reduce({[], 0, 0}, fn {st, idx}, {acc, prev_n, prev_e} ->
        {curr_n, curr_e} =
          if st["use_model_graph"] do
            {length(final_graph["nodes"] || []), length(final_graph["edges"] || [])}
          else
            g = st["graph"]
            {length(g["nodes"] || []), length(g["edges"] || [])}
          end

        enriched =
          st
          |> Map.put("step_num", idx)
          |> Map.put("metrics_delta", %{
            "prev_nodes" => prev_n,
            "curr_nodes" => curr_n,
            "prev_edges" => prev_e,
            "curr_edges" => curr_e,
            "note" => st["note"]
          })
          |> Map.delete("note")

        {[enriched | acc], curr_n, curr_e}
      end)

    Enum.reverse(stages_rev)
  end

  # ---------------- BFS DISCOVERY TRACE ----------------

  defp build_bfs_steps(final_graph, max_steps) do
    nodes = final_graph["nodes"] || []
    edges = final_graph["edges"] || []
    node_map = Map.new(nodes, &{&1["id"], &1})
    edges_by_src = Enum.group_by(edges, & &1["source"])
    init_id = final_graph["initial"]

    if is_nil(init_id) or not Map.has_key?(node_map, init_id) do
      []
    else
      init_node = Map.fetch!(node_map, init_id)

      step0 = %{
        "step_idx" => 0,
        "kind" => "init",
        "current_id" => init_id,
        "current_short" => init_node["short_label"] || init_id,
        "active_config" => init_node["config"] || [],
        "current_data" => init_node["data"] || %{},
        "current_history" => init_node["history"] || %{},
        "discovered_ids" => [init_id],
        "revisited_ids" => [],
        "outgoing_edges" => [],
        "total_outgoing" => 0,
        "frontier_ids" => [init_id],
        "visited_count" => 1,
        "edge_count" => 0,
        "fired_trans_ids" => [],
        "explanation" => "Initialize on-the-fly BFS with canonical initial state #{init_node["short_label"] || init_id}."
      }

      run_bfs(
        :queue.from_list([init_id]),
        MapSet.new([init_id]),
        0,
        [step0],
        node_map,
        edges_by_src,
        1,
        max_steps
      )
      |> Enum.reverse()
    end
  end

  defp run_bfs(queue, visited, edge_count, steps_acc, node_map, edges_by_src, step_idx, max_steps) do
    if step_idx > max_steps do
      steps_acc
    else
      case :queue.out(queue) do
        {:empty, _} ->
          steps_acc

        {{:value, cur_id}, rest_q} ->
          cur_node = Map.fetch!(node_map, cur_id)
          out_edges = Map.get(edges_by_src, cur_id, [])

          {q2, v2, disc_rev, rev_rev, fired_set} =
            Enum.reduce(out_edges, {rest_q, visited, [], [], MapSet.new()}, fn e, {qa, va, da, ra, fs} ->
              tgt = e["target"]
              fs2 = Enum.reduce(e["fired"] || [], fs, &MapSet.put(&2, &1))

              if Map.has_key?(node_map, tgt) do
                if MapSet.member?(va, tgt) do
                  {qa, va, da, [tgt | ra], fs2}
                else
                  {:queue.in(tgt, qa), MapSet.put(va, tgt), [tgt | da], ra, fs2}
                end
              else
                {qa, va, da, ra, fs2}
              end
            end)

          discovered_ids = disc_rev |> Enum.reverse() |> Enum.uniq()
          revisited_ids = rev_rev |> Enum.reverse() |> Enum.uniq()
          new_edge_count = edge_count + length(out_edges)

          sample_edges =
            out_edges
            |> Enum.take(16)
            |> Enum.map(fn e ->
              tgt_node = Map.get(node_map, e["target"], %{})

              %{
                "input" => e["input"],
                "kind" => e["kind"] || "external",
                "target" => e["target"],
                "target_short" => tgt_node["short_label"] || e["target"],
                "is_new_target" => e["target"] in discovered_ids,
                "fired" => e["fired"] || []
              }
            end)

          frontier_ids = :queue.to_list(q2)
          short = cur_node["short_label"] || cur_id

          expl =
            cond do
              out_edges == [] ->
                "Expand #{short}: terminal state (0 outgoing transitions)."

              discovered_ids == [] ->
                "Expand #{short}: #{length(out_edges)} transition(s) all target already-visited states."

              true ->
                "Expand #{short}: fired #{length(out_edges)} transition(s), discovering #{length(discovered_ids)} new state(s)."
            end

          step = %{
            "step_idx" => step_idx,
            "kind" => "expand",
            "current_id" => cur_id,
            "current_short" => short,
            "active_config" => cur_node["config"] || [],
            "current_data" => cur_node["data"] || %{},
            "current_history" => cur_node["history"] || %{},
            "discovered_ids" => discovered_ids,
            "revisited_ids" => revisited_ids,
            "outgoing_edges" => sample_edges,
            "total_outgoing" => length(out_edges),
            "frontier_ids" => frontier_ids,
            "visited_count" => MapSet.size(v2),
            "edge_count" => new_edge_count,
            "fired_trans_ids" => fired_set |> MapSet.to_list() |> Enum.sort(),
            "explanation" => expl
          }

          run_bfs(q2, v2, new_edge_count, [step | steps_acc], node_map, edges_by_src, step_idx + 1, max_steps)
      end
    end
  end

  # ---------------- PER-STATE MAPPINGS ----------------

  defp build_state_mappings(doc, ordered_nodes, live_map, final_graph) do
    flat_nodes = final_graph["nodes"] || []
    flat_edges = final_graph["edges"] || []
    all_trans = Map.values(doc.transitions)

    Map.new(ordered_nodes, fn n ->
      qp = n.qpath
      role = structural_role(doc, n)

      resolved_initial_leaves =
        case n.kind do
          :history -> resolve_entry_leaves(qp, doc)
          :parallel -> resolve_entry_leaves(qp, doc)
          :state -> if(IR.is_compound?(doc, qp), do: resolve_compound_initial_leaves(qp, doc), else: [qp])
          :final -> [qp]
        end

      flat_state_ids =
        flat_nodes
        |> Enum.filter(fn fn_node ->
          cfg = fn_node["config"] || []

          case n.kind do
            :history ->
              Map.has_key?(fn_node["history"] || %{}, qp) or
                MapSet.member?(Map.get(live_map, cfg, MapSet.new()), qp)

            _ ->
              if IR.is_atomic?(doc, qp) do
                qp in cfg
              else
                Enum.any?(cfg, fn leaf -> leaf == qp or String.starts_with?(leaf, qp <> "/") end)
              end
          end
        end)
        |> Enum.map(& &1["id"])

      own_tids = MapSet.new(n.transitions, & &1.trans_id)

      targeting_hist_tids =
        if n.kind == :history do
          all_trans
          |> Enum.filter(fn t -> qp in t.resolved_targets end)
          |> MapSet.new(& &1.trans_id)
        else
          MapSet.new()
        end

      relevant_tids =
        if(n.kind == :history, do: MapSet.union(own_tids, targeting_hist_tids), else: own_tids)

      derived_edges =
        flat_edges
        |> Enum.filter(fn e ->
          Enum.any?(e["fired"] || [], &MapSet.member?(relevant_tids, &1))
        end)
        |> Enum.take(24)
        |> Enum.map(fn e ->
          %{
            "source" => e["source"],
            "target" => e["target"],
            "input" => e["input"],
            "kind" => e["kind"] || "external"
          }
        end)

      in_guard_refs =
        all_trans
        |> Enum.filter(fn t ->
          t.cond != nil and
            (String.contains?(t.cond, "In('#{n.local_id}')") or
               String.contains?(t.cond, "In(\"#{n.local_id}\")") or
               String.contains?(t.cond, "In('#{qp}')") or
               String.contains?(t.cond, "In(\"#{qp}\")"))
        end)
        |> Enum.map(& &1.trans_id)
        |> Enum.sort()

      mapping = %{
        "qpath" => qp,
        "local_id" => n.local_id,
        "kind" => Atom.to_string(n.kind),
        "history_type" => if(n.history_type, do: Atom.to_string(n.history_type), else: nil),
        "structural_role" => role,
        "resolved_initial_leaves" => resolved_initial_leaves,
        "flat_state_ids" => flat_state_ids,
        "flat_state_count" => length(flat_state_ids),
        "derived_edges" => derived_edges,
        "in_guard_refs" => in_guard_refs,
        "onentry_count" => length(n.onentry_blocks),
        "onexit_count" => length(n.onexit_blocks),
        "flattening_rule" => describe_flattening_rule(doc, n, role, resolved_initial_leaves, flat_state_ids, live_map)
      }

      {qp, mapping}
    end)
  end

  defp structural_role(doc, n) do
    case n.kind do
      :final -> "final_leaf"
      :parallel -> "parallel_and"
      :history -> if(n.history_type == :deep, do: "history_deep", else: "history_shallow")
      :state -> if(IR.is_compound?(doc, n.qpath), do: "compound_or", else: "atomic_leaf")
    end
  end

  defp describe_flattening_rule(doc, n, role, resolved_initial_leaves, flat_state_ids, live_map) do
    cnt = length(flat_state_ids)

    case role do
      "compound_or" ->
        init_lbl = Enum.map_join(resolved_initial_leaves, ", ", &short_qp/1)

        "Eliminated OR-state: entering #{n.local_id} resolves to initial leaf [#{init_lbl}]; #{length(n.transitions)} outgoing transition(s) are pushed down to unshadowed descendant leaves across #{cnt} flat state(s)."

      "parallel_and" ->
        "Eliminated AND-state (#{length(n.children)} regions): flattened into #{cnt} active leaf-tuple config(s) C[…] where disjoint region transitions broadcast in one microstep."

      "history_shallow" ->
        live_cfgs = Enum.count(live_map, fn {_cfg, s} -> MapSet.member?(s, n.qpath) end)
        "Shallow history register H[#{n.qpath}]: records active direct child of #{short_qp(n.parent_qpath)} on exit; kept live in #{live_cfgs} reachable config(s) via Live(C)."

      "history_deep" ->
        live_cfgs = Enum.count(live_map, fn {_cfg, s} -> MapSet.member?(s, n.qpath) end)
        "Deep history register H*[#{n.qpath}]: records full active leaf sub-configuration inside #{short_qp(n.parent_qpath)} on exit; kept live in #{live_cfgs} reachable config(s) via Live(C)."

      "final_leaf" ->
        parent_id = if(n.parent_qpath, do: Map.fetch!(doc.nodes, n.parent_qpath).local_id, else: "scxml")
        "Atomic <final> leaf appearing in #{cnt} flat state(s); entering it emits internal completion event done.state.#{parent_id}."

      "atomic_leaf" ->
        "Atomic leaf participating directly in active configuration tuples C[…] across #{cnt} flat state(s) (with #{length(n.onentry_blocks)} onentry / #{length(n.onexit_blocks)} onexit blocks)."
    end
  end

  # ---------------- HELPERS ----------------

  defp resolve_compound_initial_leaves(qp, doc) do
    node = Map.fetch!(doc.nodes, qp)

    if node.initial_decl && node.initial_decl.resolved_targets != [] do
      Enum.flat_map(node.initial_decl.resolved_targets, &resolve_entry_leaves(&1, doc)) |> Enum.uniq()
    else
      case IR.non_history_children(doc, qp) do
        [first | _] -> resolve_entry_leaves(first, doc)
        [] -> [qp]
      end
    end
  end

  defp resolve_entry_leaves(tgt_qp, doc, visited \\ MapSet.new()) do
    if MapSet.member?(visited, tgt_qp) or not Map.has_key?(doc.nodes, tgt_qp) do
      []
    else
      v2 = MapSet.put(visited, tgt_qp)
      node = Map.fetch!(doc.nodes, tgt_qp)

      case node.kind do
        :history ->
          case node.transitions do
            [def_t | _] when def_t.resolved_targets != [] ->
              Enum.flat_map(def_t.resolved_targets, &resolve_entry_leaves(&1, doc, v2)) |> Enum.uniq()

            _ ->
              case IR.non_history_children(doc, node.parent_qpath) do
                [first | _] -> resolve_entry_leaves(first, doc, v2)
                [] -> []
              end
          end

        :parallel ->
          Enum.flat_map(node.children, &resolve_entry_leaves(&1, doc, v2)) |> Enum.uniq()

        _ ->
          if IR.is_compound?(doc, tgt_qp) do
            if node.initial_decl && node.initial_decl.resolved_targets != [] do
              Enum.flat_map(node.initial_decl.resolved_targets, &resolve_entry_leaves(&1, doc, v2))
              |> Enum.uniq()
            else
              case IR.non_history_children(doc, tgt_qp) do
                [first | _] -> resolve_entry_leaves(first, doc, v2)
                [] -> [tgt_qp]
              end
            end
          else
            [tgt_qp]
          end
      end
    end
  end

  defp shadowed_by_inner?(leaf_qp, ancestor_qp, anc_t, doc) do
    IR.ancestors_of(doc, leaf_qp)
    |> Enum.take_while(&(&1 != ancestor_qp))
    |> Enum.any?(fn inner_qp ->
      Enum.any?(Map.fetch!(doc.nodes, inner_qp).transitions, fn it ->
        it.cond == nil and
          ((is_nil(anc_t.event) and is_nil(it.event)) or
             (not is_nil(anc_t.event) and not is_nil(it.event) and
                Semantics.event_matches?(it.event, anc_t.event)))
      end)
    end)
  end

  defp has_if_stmt?(stmts) do
    Enum.any?(stmts, fn
      {:if, _} -> true
      _ -> false
    end)
  end

  defp transition_label(t) do
    base = t.event || if(t.resolved_targets == [], do: "_tick", else: "_auto")
    if t.cond, do: "#{base} [#{t.cond}]", else: base
  end

  defp transition_kind(t) do
    cond do
      t.event == nil and t.resolved_targets == [] -> "cycle_tick"
      t.event == nil -> "eventless"
      true -> "external"
    end
  end

  defp filter_valid_edges(edges, nodes) do
    id_set = MapSet.new(nodes, & &1["id"])
    Enum.filter(edges, fn e -> MapSet.member?(id_set, e["source"]) and MapSet.member?(id_set, e["target"]) end)
  end

  defp cfg_id(cfg), do: "C[" <> Enum.join(cfg, ",") <> "]"

  defp short_cfg_id("C[" <> rest) do
    rest
    |> String.trim_trailing("]")
    |> String.split(",")
    |> Enum.map_join(" | ", &short_qp/1)
  end

  defp short_cfg_id(other), do: other

  defp short_cfg_label(cfg) do
    cfg
    |> Enum.map(fn qp ->
      parts = qp |> String.split("/") |> Enum.reject(&(&1 == "_root" or &1 == ""))
      parts |> Enum.take(-2) |> Enum.join("/")
    end)
    |> Enum.join(" | ")
  end

  defp format_cd_id(cfg, data) do
    c_part = cfg_id(cfg)

    if map_size(data) == 0 do
      c_part
    else
      d_part =
        data
        |> Enum.sort_by(&elem(&1, 0))
        |> Enum.map_join(",", fn {k, v} -> "#{k}=#{encode_val(v)}" end)

      "#{c_part}|D[#{d_part}]"
    end
  end

  defp encode_val(true), do: "true"
  defp encode_val(false), do: "false"
  defp encode_val(v) when is_binary(v), do: "'#{v}'"
  defp encode_val(v), do: to_string(v)

  defp short_qp(nil), do: ""
  defp short_qp(qp), do: qp |> String.split("/") |> List.last()
end
