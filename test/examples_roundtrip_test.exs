defmodule RSC.ExamplesRoundtripTest do
  use ExUnit.Case, async: true

  alias RSC.{Algorithms, StatifierOracle, Verifier}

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

  test "examples 01..05 also match Statifier's native W3C Interpreter step-by-step (leaves + datamodel)" do
    for file <- [
          "01_hierarchy_oven.scxml",
          "02_guarded_dimmer.scxml",
          "03_shallow_deep_history.scxml",
          "04_parallel_broadcast.scxml",
          "05_nested_parallel_history.scxml"
        ] do
      xml = File.read!(Path.join(@examples_dir, file))
      fsm = RSC.compile(xml)
      doc = RSC.parse(xml)
      walks = Algorithms.generate_random_walks(fsm, 10, 20, 7)

      {:ok, rep} = StatifierOracle.verify_traces(xml, doc, fsm, walks)
      assert rep.divergences == 0, "#{file} Statifier mismatches: #{inspect(rep.errors)}"
      assert rep.steps > 0
    end
  end
end
