alias RSC.{Algorithms, Compiler, Interpreter, Parser, UseCaseTranslator, Verifier}
alias RSC.Algorithms.{Step, Trace}
alias RSC.Compiler.Options

rsc_root = Path.expand("..", __DIR__)
repo_root = System.get_env("ARTIGO_WORKSPACE_ROOT") || Path.expand("..", rsc_root)
repro_dir = System.get_env("REPRO_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/nfm2027/nfm2027_regular_r05/repro")
fixtures_dir = Path.join(rsc_root, "test/fixtures/w3c_irp")
manifest_path = Path.join(fixtures_dir, "manifest_subset.json")
scion_driver = Path.join(repro_dir, "diff/differential_rsc_scion.py")
scion_dir = System.get_env("SCION_DIR") || Path.join(repo_root, "Joao_Nasa/continuacao/ambiente_execucao/oracle")
node_bin =
  System.get_env("NODE_BIN") ||
    System.find_executable("node") ||
    List.first(Path.wildcard(Path.expand("~/.local/share/mise/installs/node/*/bin/node"))) ||
    "node"

seeds = [42, 101, 202, 303, 404]
seeds_csv = Enum.join(seeds, ",")

{git_hash_raw, 0} = System.cmd("git", ["-C", rsc_root, "rev-parse", "--short", "HEAD"])
{git_status_raw, 0} = System.cmd("git", ["-C", rsc_root, "status", "--porcelain"])
git_hash = String.trim(git_hash_raw)
git_dirty = if String.trim(git_status_raw) == "", do: "clean", else: "dirty"

if git_dirty != "clean" and System.get_env("ALLOW_DIRTY") != "1" do
  raise "Refusing to export W3C IRP metrics from a dirty git working tree (#{git_hash}). Commit changes first or set ALLOW_DIRTY=1."
end

statifier_vsn = Application.spec(:statifier, :vsn) |> to_string()

provenance_header = """
# rsc_commit: #{git_hash} (#{git_dirty})
# seeds: #{seeds_csv}
# runtime: Elixir #{System.version()} / OTP #{System.otp_release()}, Statifier #{statifier_vsn}, SCION 4.3.28
# provenance: regenerated (scripts/export_w3c_irp.exs)
"""

sha256_hex = fn bin -> :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower) end

to_alg_step = fn sid, tr ->
  %Step{
    source: sid,
    input: tr["input"],
    target: tr["target"],
    kind: tr["kind"],
    output: tr["output"] || [],
    meta: Map.drop(tr, ["input", "target", "kind", "output"])
  }
end

run_l1_macro = fn smap, start_sid, initial_raised ->
  Stream.iterate(0, &(&1 + 1))
  |> Enum.reduce_while({start_sid, initial_raised || [], [], [start_sid]}, fn idx, {sid, q, rev_steps, vis} ->
    if idx >= 60 do
      {:halt, {:loop, sid, Enum.reverse(rev_steps), vis}}
    else
      trs = Map.fetch!(smap, sid)["transitions"]

      case Enum.find(trs, &(&1["kind"] == "eventless")) do
        nil ->
          case q do
            [] ->
              {:halt, {:ok, sid, Enum.reverse(rev_steps), vis}}

            [ev | rest] ->
              case Enum.find(trs, &(&1["kind"] == "internal" and &1["input"] == ev)) do
                nil ->
                  {:cont, {sid, rest, rev_steps, vis}}

                tr ->
                  st = to_alg_step.(sid, tr)
                  tgt = tr["target"]
                  {:cont, {tgt, rest ++ (tr["raised"] || []), [st | rev_steps], [tgt | vis]}}
              end
          end

        tr ->
          st = to_alg_step.(sid, tr)
          tgt = tr["target"]
          {:cont, {tgt, q ++ (tr["raised"] || []), [st | rev_steps], [tgt | vis]}}
      end
    end
  end)
end

drain_interp_auto = fn interp, max_steps ->
  Stream.iterate(0, &(&1 + 1))
  |> Enum.reduce_while({interp, "fail" in Interpreter.active_local_leaves(interp)}, fn step_idx, {cur, saw_fail?} ->
    if step_idx >= max_steps do
      {:halt, {cur, saw_fail?}}
    else
      case Interpreter.step_auto(cur) do
        :no_transition ->
          {:halt, {cur, saw_fail?}}

        {:ok, _res, cur2} ->
          saw2? = saw_fail? or "fail" in Interpreter.active_local_leaves(cur2)
          {:cont, {cur2, saw2?}}
      end
    end
  end)
end

tmp_dir = Path.join(System.tmp_dir!(), "rsc_w3c_irp_export")
File.mkdir_p!(tmp_dir)

manifest = File.read!(manifest_path) |> Jason.decode!()
included = manifest["included"]

IO.puts("=== Exporting W3C SCXML IRP Subset (#{length(included)} tests, commit #{git_hash} #{git_dirty}) ===")

records =
  Enum.map(included, fn entry ->
    tid = entry["test_id"]
    cat = entry["category"]
    cat_label = entry["category_label"]
    scxml_path = Path.join(fixtures_dir, entry["scxml_file"])
    xml = File.read!(scxml_path)
    doc = Parser.parse(xml)
    fsm = Compiler.compile(doc, %Options{include_ir_schema: false})
    {dangling, nulls, nondet, unreachable, wf_errs} = Verifier.check_fsm_well_formed(fsm)

    if wf_errs != [] or {dangling, nulls, nondet, unreachable} != {0, 0, 0, 0} do
      raise "W3C IRP #{tid} well-formedness failed: #{inspect(wf_errs)}"
    end

    smap = Algorithms.index_fsm(fsm)
    {:ok, q1, steps1, vis1} = run_l1_macro.(smap, fsm["initial"], fsm["schema"]["initial_raised"])

    {final_q, det_steps, all_vis} =
      if "pass" in smap[q1]["config"] do
        {q1, steps1, vis1}
      else
        case Enum.filter(smap[q1]["transitions"], &(&1["kind"] == "timer")) do
          [t_tm] ->
            tm_step = to_alg_step.(q1, t_tm)
            {:ok, q2, steps2, vis2} = run_l1_macro.(smap, t_tm["target"], t_tm["raised"] || [])
            {q2, steps1 ++ [tm_step | steps2], vis1 ++ vis2}

          other ->
            raise "W3C IRP #{tid} expected unique timer transition at #{q1}, got #{inspect(Enum.map(other, & &1["input"]))}"
        end
      end

    unless "pass" in smap[final_q]["config"] do
      raise "W3C IRP #{tid} deterministic Layer-1 run ended in #{inspect(smap[final_q]["config"])}"
    end

    if Enum.any?(all_vis, fn sid -> "fail" in smap[sid]["config"] end) do
      raise "W3C IRP #{tid} deterministic Layer-1 run visited <final id=\"fail\">!"
    end

    det_trace = %Trace{name: "#{tid}_deterministic", initial: fsm["initial"], steps: det_steps}
    uc = UseCaseTranslator.translate_trace(fsm, det_trace)
    {:ok, rep} = UseCaseTranslator.replay_on_scxml(uc, doc, fsm)

    unless "pass" in rep.final_config and "fail" not in rep.final_config do
      raise "W3C IRP #{tid} replay ended in #{inspect(rep.final_config)}"
    end

    {interp_closed, saw_fail1?} = drain_interp_auto.(Interpreter.new(doc), 60)
    leaves = Interpreter.active_local_leaves(interp_closed)

    {final_leaves, saw_fail?} =
      if "pass" in leaves do
        {leaves, saw_fail1?}
      else
        case Map.values(interp_closed.active_timers) do
          [%{event: tev} | _] ->
            {:ok, _r, it2} = Interpreter.fire_timer(interp_closed, tev)
            saw_tm_fail? = saw_fail1? or "fail" in Interpreter.active_local_leaves(it2)
            {it3, saw_fail2?} = drain_interp_auto.(it2, 60)
            {Interpreter.active_local_leaves(it3), saw_tm_fail? or saw_fail2?}

          [] ->
            {leaves, saw_fail1?}
        end
      end

    unless "pass" in final_leaves and not saw_fail? do
      raise "W3C IRP #{tid} queue-faithful Interpreter ended in #{inspect(final_leaves)} (saw_fail=#{saw_fail?})"
    end

    fsm_json = Jason.encode!(fsm)
    fsm_path = Path.join(tmp_dir, "#{tid}.json")
    File.write!(fsm_path, fsm_json)

    {out, 0} =
      System.cmd(
        "python3",
        [
          "-I",
          "-B",
          scion_driver,
          "--fsm",
          fsm_path,
          "--scxml",
          scxml_path,
          "--model",
          tid,
          "--node-bin",
          node_bin,
          "--bfs",
          "--walks",
          "10",
          "--len",
          "20",
          "--seeds",
          seeds_csv
        ],
        env: [{"SCION_DIR", scion_dir}]
      )

    sum_line =
      out
      |> String.split("\n")
      |> Enum.find(&String.starts_with?(&1, "JSON_SUMMARY:")) ||
        raise("No JSON_SUMMARY from SCION for #{tid}:\n#{out}")

    sc = Jason.decode!(String.replace_prefix(sum_line, "JSON_SUMMARY:", ""))

    if sc["div"] != 0 or sc["inconclusive"] != 0 do
      raise "W3C IRP #{tid} SCION divergence: #{inspect(sc["mismatches"])}"
    end

    flat_s = length(fsm["states"])
    flat_t = Enum.reduce(fsm["states"], 0, &(&2 + length(&1["transitions"])))

    %{
      short: tid,
      category: cat,
      category_label: cat_label,
      flat_s: flat_s,
      flat_t: flat_t,
      scion_cmp: sc["cmp"],
      scion_div: sc["div"],
      int_steps: rep.steps_executed,
      int_div: 0,
      outcome: "pass",
      sha256_scxml: sha256_hex.(xml),
      sha256_fsm: sha256_hex.(fsm_json)
    }
  end)

File.rm_rf!(tmp_dir)

irp_header = "short\tcategory\tflat_S\tflat_T\tscion_cmp\tscion_div\tint_steps\tint_div\toutcome\tsha256_scxml\tsha256_fsm"

irp_rows =
  Enum.map(records, fn r ->
    [
      r.short,
      r.category,
      r.flat_s,
      r.flat_t,
      r.scion_cmp,
      r.scion_div,
      r.int_steps,
      r.int_div,
      r.outcome,
      r.sha256_scxml,
      r.sha256_fsm
    ]
    |> Enum.join("\t")
  end)

File.write!(
  Path.join(repro_dir, "w3c_irp_rsc.tsv"),
  provenance_header <> Enum.join([irp_header | irp_rows], "\n") <> "\n"
)

cat_order = [
  {"hierarchy", "Hierarchy & Initial"},
  {"final", "Final & Done"},
  {"onentry_onexit", "Entry & Exit"},
  {"history", "History"},
  {"lcca_transitions", "LCCA & Transitions"},
  {"exec_content", "Executable Content"},
  {"datamodel", "Datamodel & In()"}
]

by_cat = Enum.group_by(records, & &1.category)
sum_header = "short\tcategory\ttests\tpassed\tavg_S\tavg_T\tscion_cmp\tscion_div"

sum_rows =
  Enum.map(cat_order, fn {cat_key, cat_label} ->
    items = Map.fetch!(by_cat, cat_key)
    n = length(items)
    passed = Enum.count(items, &(&1.outcome == "pass"))
    avg_s = Float.round(Enum.sum(Enum.map(items, & &1.flat_s)) / n, 1)
    avg_t = Float.round(Enum.sum(Enum.map(items, & &1.flat_t)) / n, 1)
    sc_cmp = Enum.sum(Enum.map(items, & &1.scion_cmp))
    sc_div = Enum.sum(Enum.map(items, & &1.scion_div))
    [cat_key, cat_label, n, passed, avg_s, avg_t, sc_cmp, sc_div] |> Enum.join("\t")
  end)

tot_n = length(records)
tot_pass = Enum.count(records, &(&1.outcome == "pass"))
tot_avg_s = Float.round(Enum.sum(Enum.map(records, & &1.flat_s)) / tot_n, 1)
tot_avg_t = Float.round(Enum.sum(Enum.map(records, & &1.flat_t)) / tot_n, 1)
tot_sc_cmp = Enum.sum(Enum.map(records, & &1.scion_cmp))
tot_sc_div = Enum.sum(Enum.map(records, & &1.scion_div))

tot_row = ["Total", "Total", tot_n, tot_pass, tot_avg_s, tot_avg_t, tot_sc_cmp, tot_sc_div] |> Enum.join("\t")

File.write!(
  Path.join(repro_dir, "w3c_irp_summary_rsc.tsv"),
  provenance_header <> Enum.join([sum_header | sum_rows ++ [tot_row]], "\n") <> "\n"
)

IO.puts("=== W3C IRP exported: #{tot_pass}/#{tot_n} passed, scion_cmp=#{tot_sc_cmp}, scion_div=#{tot_sc_div} ===")
