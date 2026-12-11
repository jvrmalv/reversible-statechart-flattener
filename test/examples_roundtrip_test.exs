defmodule RSC.ExamplesRoundtripTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, StatifierOracle, UseCaseTranslator, Verifier}

  @examples_dir Path.expand("../examples", __DIR__)

  test "all 9 progressive examples pass well-formedness, AST roundtrip, FSM isomorphism, and 3-way differential replay" do
    files = @examples_dir |> Path.join("*.scxml") |> Path.wildcard() |> Enum.sort()
    assert length(files) == 9

    for path <- files do
      name = Path.basename(path, ".scxml")
      xml = File.read!(path)
      {res, _fsm, _rev_xml} = Verifier.verify_model(name, xml)

      assert Verifier.Result.ok?(res), "#{name} failed: #{inspect(res.errors)}"
      assert res.dangling_targets == 0
      assert res.null_inputs == 0
      assert res.nondeterministic_pairs == 0
      assert res.unreachable_states == 0
      assert res.differential_divergences == 0
    end
  end

  test "examples 01, 03, 04, 05 also match Statifier's native W3C Interpreter directly" do
    for file <- [
          "01_hierarchy_oven.scxml",
          "03_shallow_deep_history.scxml",
          "04_parallel_broadcast.scxml",
          "05_nested_parallel_history.scxml"
        ] do
      xml = File.read!(Path.join(@examples_dir, file))
      fsm = RSC.compile(xml)
      {:ok, sc0} = StatifierOracle.init(xml)
      doc = RSC.parse(xml)

      walks = Algorithms.generate_random_walks(fsm, 5, 15, 7)

      for w <- walks do
        uc = UseCaseTranslator.translate_trace(fsm, w)
        {:ok, replay_res} = UseCaseTranslator.replay_on_scxml(uc, doc, fsm)

        sc_final =
          Enum.reduce(uc.steps, sc0, fn st, sc ->
            if st.op == :send_event do
              {:ok, sc2} = StatifierOracle.step(sc, st.event)
              sc2
            else
              sc
            end
          end)

        expected_locals =
          replay_res.final_config
          |> Enum.map(&Map.fetch!(doc.nodes, &1).local_id)
          |> MapSet.new()

        assert StatifierOracle.active_leaves(sc_final) == expected_locals
      end
    end
  end
end
