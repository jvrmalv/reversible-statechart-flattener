defmodule RSC.ExprTest do
  use ExUnit.Case, async: true

  alias RSC.Expr

  test "arithmetic, modulo, and logical expressions" do
    env = %{"time" => 36000, "alarm_1_time" => 36000, "alarm_1_enabled" => true}
    assert Expr.eval_cond("time == alarm_1_time && alarm_1_enabled", env) == true
    assert Expr.eval_cond("time % 36000 == 0", env) == true
    assert Expr.eval_cond("time >= 864000", env) == false
    assert Expr.eval("(time / 36000) % 24", env) == 1
  end

  test "ternary, semicolon tolerance, and unknown external call" do
    env = %{"chime_enabled" => true}
    assert Expr.eval("(chime_enabled) ? 'Chime ON' : 'Chime OFF'", env) == "Chime ON"
    assert Expr.eval("get_hour();", env) == :unknown
  end

  test "In() predicates and _event.data short-circuiting" do
    in_fn = fn s -> s in ["pause", "regular"] end
    assert Expr.eval_cond("In('pause') && In('regular')", %{}, in_fn) == true
    assert Expr.eval_cond("In('pause') && In('lap')", %{}, in_fn) == false
    assert Expr.eval_cond("_event.data > currentFloor", %{"currentFloor" => 0}) == :unknown
    assert Expr.eval_cond("_event.data > currentFloor", %{"currentFloor" => 0}, nil, 2) == true
  end

  test "static extractors" do
    ids = Expr.extract_identifiers("time == alarm_1_time && alarm_1_enabled && In('on')")
    assert ids == MapSet.new(["time", "alarm_1_time", "alarm_1_enabled"])

    preds = Expr.extract_numeric_predicates("time >= 864000 && time % 36000 == 0")
    assert {:cmp, "time", {">=", 864000}} in preds
    assert {:mod, "time", {36000, 0}} in preds
  end
end
