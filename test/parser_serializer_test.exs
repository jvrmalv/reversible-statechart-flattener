defmodule RSC.ParserSerializerTest do
  use ExUnit.Case, async: true

  alias RSC.{IR, Parser, Serializer}

  @repo_root Path.expand("../..", __DIR__)
  @watch_path Path.join(@repo_root, "statechart_flattener/harel_watch/watch.scxml")
  @tlc_path Path.join(@repo_root, "statechart_flattener/statechart_with_integrations/TrafficLightCtrl.scxml")

  test "TrafficLightCtrl duplicate state IDs resolve according to SCXML lexical scope" do
    doc = Parser.parse_file(@tlc_path)
    off_node = Map.fetch!(doc.nodes, "main/off")
    assert hd(off_node.transitions).resolved_targets == ["main/main"]

    normal_red = Map.fetch!(doc.nodes, "main/main/trafficlight/normal/Red")
    assert hd(normal_red.transitions).resolved_targets == ["main/main/trafficlight/normal/Green"]

    timer_green = Map.fetch!(doc.nodes, "main/main/timer/running/Green")
    assert hd(timer_green.transitions).resolved_targets == ["main/main/timer/running/Green"]
  end

  test "Watch parses with Statifier and round-trips losslessly through Serializer" do
    doc1 = Parser.parse_file(@watch_path)
    xml2 = Serializer.serialize(doc1)
    doc2 = Parser.parse(xml2)
    assert IR.canonical_ast(doc1) == IR.canonical_ast(doc2)

    # Verify Statifier-omitted constructs are preserved (cancel, multiple onentry, empty data expr)
    wait_set = Map.fetch!(doc2.nodes, "_root/modes/Regular/Clock/wait_set")
    assert wait_set.onexit_blocks == [[{:cancel, "wait_set_t_0_timeEvent_0"}]]
    date = Map.fetch!(doc2.nodes, "_root/modes/Regular/Date")
    assert length(date.onentry_blocks) == 2
  end
end
