defmodule RSC.Expr do
  @moduledoc """
  Pure-Elixir recursive-descent parser, evaluator, and static analyzer for
  ECMAScript-subset SCXML expressions (no `Code.eval_string/2`).
  """

  @multi_ops ["===", "!==", "==", "!=", "<=", ">=", "&&", "||"]
  @single_ops MapSet.new(String.graphemes("+-*/%<>!?:().,[]"))

  @type ast ::
          {:lit, term()}
          | {:var, String.t()}
          | {:attr, ast(), String.t()}
          | {:call, ast(), [ast()]}
          | {:unary, String.t(), ast()}
          | {:bin, String.t(), ast(), ast()}
          | {:ternary, ast(), ast(), ast()}

  @spec tokenize(String.t()) :: [{atom(), term()}]
  def tokenize(expr) when is_binary(expr) do
    do_tokenize(expr, [])
  end

  defp do_tokenize(<<>>, acc), do: Enum.reverse([{:eof, nil} | acc])

  defp do_tokenize(<<ch, rest::binary>>, acc) when ch in [?\s, ?\t, ?\n, ?\r, ?;] do
    do_tokenize(rest, acc)
  end

  defp do_tokenize(<<quote_ch, rest::binary>>, acc) when quote_ch in [?', ?"] do
    {str, rem} = read_string(rest, quote_ch, [])
    do_tokenize(rem, [{:string, str} | acc])
  end

  defp do_tokenize(<<ch, _::binary>> = bin, acc) when ch in ?0..?9 do
    {num, rem} = read_number(bin, false, [])
    do_tokenize(rem, [{:number, num} | acc])
  end

  defp do_tokenize(<<?., next, _::binary>> = bin, acc) when next in ?0..?9 do
    {num, rem} = read_number(bin, false, [])
    do_tokenize(rem, [{:number, num} | acc])
  end

  defp do_tokenize(<<ch, _::binary>> = bin, acc)
       when ch in ?a..?z or ch in ?A..?Z or ch == ?_ do
    {ident, rem} = read_ident(bin, [])

    tok =
      case ident do
        "true" -> {:bool, true}
        "false" -> {:bool, false}
        "null" -> {:null, nil}
        "undefined" -> {:null, nil}
        _ -> {:ident, ident}
      end

    do_tokenize(rem, [tok | acc])
  end

  defp do_tokenize(bin, acc) do
    case Enum.find(@multi_ops, &String.starts_with?(bin, &1)) do
      nil ->
        <<ch::utf8, rest::binary>> = bin
        s = <<ch::utf8>>

        if MapSet.member?(@single_ops, s) do
          do_tokenize(rest, [{:op, s} | acc])
        else
          raise ArgumentError, "Unexpected character #{inspect(s)} in expression #{inspect(bin)}"
        end

      op ->
        len = byte_size(op)
        <<_::binary-size(len), rest::binary>> = bin
        do_tokenize(rest, [{:op, op} | acc])
    end
  end

  defp read_string(<<quote_ch, rest::binary>>, quote_ch, buf) do
    {IO.iodata_to_binary(Enum.reverse(buf)), rest}
  end

  defp read_string(<<?\\, nxt, rest::binary>>, quote_ch, buf) do
    ch =
      case nxt do
        ?n -> ?\n
        ?t -> ?\t
        _ -> nxt
      end

    read_string(rest, quote_ch, [ch | buf])
  end

  defp read_string(<<ch, rest::binary>>, quote_ch, buf) do
    read_string(rest, quote_ch, [ch | buf])
  end

  defp read_string(<<>>, _quote_ch, _buf) do
    raise ArgumentError, "Unterminated string literal"
  end

  defp read_number(<<ch, rest::binary>>, has_dot, buf) when ch in ?0..?9 do
    read_number(rest, has_dot, [ch | buf])
  end

  defp read_number(<<?., rest::binary>>, false, buf) do
    read_number(rest, true, [?. | buf])
  end

  defp read_number(rest, has_dot, buf) do
    s = IO.iodata_to_binary(Enum.reverse(buf))
    num = if has_dot, do: String.to_float(if(String.starts_with?(s, "."), do: "0" <> s, else: s)), else: String.to_integer(s)
    {num, rest}
  end

  defp read_ident(<<ch, rest::binary>>, buf)
       when ch in ?a..?z or ch in ?A..?Z or ch in ?0..?9 or ch == ?_ do
    read_ident(rest, [ch | buf])
  end

  defp read_ident(rest, buf) do
    {IO.iodata_to_binary(Enum.reverse(buf)), rest}
  end

  @spec parse(String.t()) :: {:ok, ast()} | {:error, term()}
  def parse(expr) when is_binary(expr) do
    cache_key = {__MODULE__, :ast, expr}

    case Process.get(cache_key) do
      nil ->
        res =
          try do
            tokens = tokenize(expr)
            {ast, [{:eof, nil}]} = parse_ternary(tokens)
            {:ok, ast}
          rescue
            e -> {:error, e}
          catch
            {:parse_error, msg} -> {:error, msg}
          end

        if match?({:ok, _}, res), do: Process.put(cache_key, res)
        res

      cached ->
        cached
    end
  end

  defp parse_ternary(toks) do
    {cond_ast, rest} = parse_or(toks)

    case rest do
      [{:op, "?"} | r1] ->
        {t_ast, r2} = parse_ternary(r1)
        r3 = expect_op(r2, ":")
        {f_ast, r4} = parse_ternary(r3)
        {{:ternary, cond_ast, t_ast, f_ast}, r4}

      _ ->
        {cond_ast, rest}
    end
  end

  defp parse_or(toks) do
    {left, rest} = parse_and(toks)
    parse_or_loop(left, rest)
  end

  defp parse_or_loop(left, [{:op, "||"} | rest]) do
    {right, r2} = parse_and(rest)
    parse_or_loop({:bin, "||", left, right}, r2)
  end

  defp parse_or_loop(left, rest), do: {left, rest}

  defp parse_and(toks) do
    {left, rest} = parse_eq(toks)
    parse_and_loop(left, rest)
  end

  defp parse_and_loop(left, [{:op, "&&"} | rest]) do
    {right, r2} = parse_eq(rest)
    parse_and_loop({:bin, "&&", left, right}, r2)
  end

  defp parse_and_loop(left, rest), do: {left, rest}

  defp parse_eq(toks) do
    {left, rest} = parse_rel(toks)
    parse_eq_loop(left, rest)
  end

  defp parse_eq_loop(left, [{:op, op} | rest]) when op in ["===", "!==", "==", "!="] do
    {right, r2} = parse_rel(rest)
    parse_eq_loop({:bin, op, left, right}, r2)
  end

  defp parse_eq_loop(left, rest), do: {left, rest}

  defp parse_rel(toks) do
    {left, rest} = parse_add(toks)
    parse_rel_loop(left, rest)
  end

  defp parse_rel_loop(left, [{:op, op} | rest]) when op in ["<=", ">=", "<", ">"] do
    {right, r2} = parse_add(rest)
    parse_rel_loop({:bin, op, left, right}, r2)
  end

  defp parse_rel_loop(left, rest), do: {left, rest}

  defp parse_add(toks) do
    {left, rest} = parse_mul(toks)
    parse_add_loop(left, rest)
  end

  defp parse_add_loop(left, [{:op, op} | rest]) when op in ["+", "-"] do
    {right, r2} = parse_mul(rest)
    parse_add_loop({:bin, op, left, right}, r2)
  end

  defp parse_add_loop(left, rest), do: {left, rest}

  defp parse_mul(toks) do
    {left, rest} = parse_unary(toks)
    parse_mul_loop(left, rest)
  end

  defp parse_mul_loop(left, [{:op, op} | rest]) when op in ["*", "/", "%"] do
    {right, r2} = parse_unary(rest)
    parse_mul_loop({:bin, op, left, right}, r2)
  end

  defp parse_mul_loop(left, rest), do: {left, rest}

  defp parse_unary([{:op, op} | rest]) when op in ["!", "-", "+"] do
    {operand, r2} = parse_unary(rest)
    {{:unary, op, operand}, r2}
  end

  defp parse_unary(toks), do: parse_postfix(toks)

  defp parse_postfix(toks) do
    {node, rest} = parse_primary(toks)
    parse_postfix_loop(node, rest)
  end

  defp parse_postfix_loop(node, [{:op, "."}, {:ident, attr} | rest]) do
    parse_postfix_loop({:attr, node, attr}, rest)
  end

  defp parse_postfix_loop(node, [{:op, "("}, {:op, ")"} | rest]) do
    parse_postfix_loop({:call, node, []}, rest)
  end

  defp parse_postfix_loop(node, [{:op, "("} | rest]) do
    {args, r2} = parse_arg_list(rest, [])
    parse_postfix_loop({:call, node, args}, r2)
  end

  defp parse_postfix_loop(node, rest), do: {node, rest}

  defp parse_arg_list(toks, acc) do
    {arg, rest} = parse_ternary(toks)

    case rest do
      [{:op, ","} | r2] -> parse_arg_list(r2, [arg | acc])
      [{:op, ")"} | r2] -> {Enum.reverse([arg | acc]), r2}
      other -> throw({:parse_error, "Expected ',' or ')' in call, got #{inspect(other)}"})
    end
  end

  defp parse_primary([{kind, val} | rest]) when kind in [:number, :string, :bool, :null] do
    {{:lit, val}, rest}
  end

  defp parse_primary([{:ident, name} | rest]), do: {{:var, name}, rest}

  defp parse_primary([{:op, "("} | rest]) do
    {inner, r2} = parse_ternary(rest)
    r3 = expect_op(r2, ")")
    {inner, r3}
  end

  defp parse_primary(other), do: throw({:parse_error, "Unexpected token #{inspect(other)}"})

  defp expect_op([{:op, op} | rest], op), do: rest
  defp expect_op(other, op), do: throw({:parse_error, "Expected #{op}, got #{inspect(other)}"})

  # Evaluation

  @spec eval(String.t() | nil, map(), (String.t() -> boolean()) | nil, term()) :: term()
  def eval(expr, env, in_fn \\ nil, event_data \\ :unknown)

  def eval(nil, _env, _in_fn, _event_data), do: true

  def eval(expr, env, in_fn, event_data) when is_binary(expr) do
    if String.trim(expr) == "" do
      true
    else
      case parse(expr) do
        {:ok, ast} -> eval_ast(ast, env, in_fn, event_data)
        {:error, _} -> :unknown
      end
    end
  end

  @spec eval_cond(String.t() | nil, map(), (String.t() -> boolean()) | nil, term()) ::
          boolean() | :unknown
  def eval_cond(cond_expr, env, in_fn \\ nil, event_data \\ :unknown)

  def eval_cond(nil, _env, _in_fn, _event_data), do: true

  def eval_cond(cond_expr, env, in_fn, event_data) when is_binary(cond_expr) do
    if String.trim(cond_expr) == "" do
      true
    else
      case eval(cond_expr, env, in_fn, event_data) do
        :unknown -> :unknown
        val -> js_truthy?(val)
      end
    end
  end

  defp eval_ast({:lit, v}, _env, _in_fn, _ev), do: v

  defp eval_ast({:var, "_event"}, _env, _in_fn, ev), do: %{"data" => ev}

  defp eval_ast({:var, name}, env, _in_fn, _ev) do
    Map.get(env, name, :unknown)
  end

  defp eval_ast({:attr, {:var, "_event"}, "data"}, _env, _in_fn, ev), do: ev
  defp eval_ast({:attr, {:var, "Math"}, attr}, _env, _in_fn, _ev), do: {:math_fn, attr}

  defp eval_ast({:attr, obj, attr}, env, in_fn, ev) do
    case eval_ast(obj, env, in_fn, ev) do
      :unknown -> :unknown
      %{} = m -> Map.get(m, attr, :unknown)
      _ -> :unknown
    end
  end

  defp eval_ast({:call, {:var, "In"}, [arg]}, env, in_fn, ev) do
    case eval_ast(arg, env, in_fn, ev) do
      name when is_binary(name) and is_function(in_fn, 1) -> in_fn.(name)
      _ -> :unknown
    end
  end

  defp eval_ast({:call, {:attr, {:var, "Math"}, fn_name}, args}, env, in_fn, ev) do
    vals = Enum.map(args, &eval_ast(&1, env, in_fn, ev))

    if Enum.any?(vals, &(&1 == :unknown)) do
      :unknown
    else
      case {fn_name, vals} do
        {"floor", [x]} when is_number(x) -> floor(x)
        {"ceil", [x]} when is_number(x) -> ceil(x)
        {"abs", [x]} when is_number(x) -> abs(x)
        {"round", [x]} when is_number(x) -> round(x)
        _ -> :unknown
      end
    end
  end

  defp eval_ast({:call, _, _}, _env, _in_fn, _ev), do: :unknown

  defp eval_ast({:unary, op, operand}, env, in_fn, ev) do
    case eval_ast(operand, env, in_fn, ev) do
      :unknown ->
        :unknown

      val ->
        case op do
          "!" -> not js_truthy?(val)
          "-" when is_number(val) -> -val
          "+" when is_number(val) -> val
          _ -> :unknown
        end
    end
  end

  defp eval_ast({:ternary, c, t_expr, f_expr}, env, in_fn, ev) do
    case eval_ast(c, env, in_fn, ev) do
      :unknown -> :unknown
      val -> eval_ast(if(js_truthy?(val), do: t_expr, else: f_expr), env, in_fn, ev)
    end
  end

  defp eval_ast({:bin, "&&", left, right}, env, in_fn, ev) do
    case eval_ast(left, env, in_fn, ev) do
      :unknown ->
        case eval_ast(right, env, in_fn, ev) do
          :unknown -> :unknown
          r_val -> if js_truthy?(r_val), do: :unknown, else: false
        end

      l_val ->
        if not js_truthy?(l_val) do
          false
        else
          case eval_ast(right, env, in_fn, ev) do
            :unknown -> :unknown
            r_val -> js_truthy?(r_val)
          end
        end
    end
  end

  defp eval_ast({:bin, "||", left, right}, env, in_fn, ev) do
    case eval_ast(left, env, in_fn, ev) do
      :unknown ->
        case eval_ast(right, env, in_fn, ev) do
          :unknown -> :unknown
          r_val -> if js_truthy?(r_val), do: true, else: :unknown
        end

      l_val ->
        if js_truthy?(l_val) do
          true
        else
          case eval_ast(right, env, in_fn, ev) do
            :unknown -> :unknown
            r_val -> js_truthy?(r_val)
          end
        end
    end
  end

  defp eval_ast({:bin, op, left, right}, env, in_fn, ev) do
    l = eval_ast(left, env, in_fn, ev)
    r = eval_ast(right, env, in_fn, ev)

    if l == :unknown or r == :unknown do
      :unknown
    else
      eval_binop(op, l, r)
    end
  end

  defp eval_binop("+", l, r) when is_binary(l) or is_binary(r), do: "#{l}#{r}"
  defp eval_binop("+", l, r) when is_number(l) and is_number(r), do: l + r
  defp eval_binop("-", l, r) when is_number(l) and is_number(r), do: l - r
  defp eval_binop("*", l, r) when is_number(l) and is_number(r), do: l * r

  defp eval_binop("/", _l, r) when r == 0, do: :unknown

  defp eval_binop("/", l, r) when is_integer(l) and is_integer(r) do
    if rem(l, r) == 0, do: div(l, r), else: l / r
  end

  defp eval_binop("/", l, r) when is_number(l) and is_number(r), do: l / r

  defp eval_binop("%", _l, r) when r == 0, do: :unknown
  defp eval_binop("%", l, r) when is_integer(l) and is_integer(r), do: rem(l, r)
  defp eval_binop("%", l, r) when is_number(l) and is_number(r), do: :math.fmod(l, r)

  defp eval_binop("===", l, r), do: l === r
  defp eval_binop("!==", l, r), do: l !== r
  defp eval_binop("==", l, r) when is_boolean(l) or is_boolean(r), do: l == r
  defp eval_binop("==", l, r), do: l == r
  defp eval_binop("!=", l, r), do: not eval_binop("==", l, r)
  defp eval_binop("<", l, r), do: l < r
  defp eval_binop("<=", l, r), do: l <= r
  defp eval_binop(">", l, r), do: l > r
  defp eval_binop(">=", l, r), do: l >= r
  defp eval_binop(_, _, _), do: :unknown

  defp js_truthy?(nil), do: false
  defp js_truthy?(false), do: false
  defp js_truthy?(0), do: false
  defp js_truthy?(+0.0), do: false
  defp js_truthy?(""), do: false
  defp js_truthy?(_), do: true

  # Static analysis extractors

  @spec extract_identifiers(String.t() | nil) :: MapSet.t(String.t())
  def extract_identifiers(nil), do: MapSet.new()

  def extract_identifiers(expr) when is_binary(expr) do
    case parse(expr) do
      {:ok, ast} -> walk_vars(ast, MapSet.new())
      {:error, _} -> MapSet.new()
    end
  end

  defp walk_vars({:var, name}, acc) when name in ["_event", "Math", "In"], do: acc
  defp walk_vars({:var, name}, acc), do: MapSet.put(acc, name)
  defp walk_vars({:lit, _}, acc), do: acc
  defp walk_vars({:attr, {:var, root}, _}, acc) when root in ["_event", "Math"], do: acc
  defp walk_vars({:attr, obj, _}, acc), do: walk_vars(obj, acc)
  defp walk_vars({:call, {:var, "In"}, _}, acc), do: acc

  defp walk_vars({:call, {:attr, {:var, "Math"}, _}, args}, acc) do
    Enum.reduce(args, acc, &walk_vars/2)
  end

  defp walk_vars({:call, _callee, args}, acc), do: Enum.reduce(args, acc, &walk_vars/2)
  defp walk_vars({:unary, _, op}, acc), do: walk_vars(op, acc)
  defp walk_vars({:bin, _, l, r}, acc), do: walk_vars(r, walk_vars(l, acc))

  defp walk_vars({:ternary, c, t, f}, acc),
    do: walk_vars(f, walk_vars(t, walk_vars(c, acc)))

  @spec uses_event_data?(String.t() | nil) :: boolean()
  def uses_event_data?(nil), do: false
  def uses_event_data?(expr) when is_binary(expr), do: String.contains?(expr, "_event.data")

  @spec uses_external_call?(String.t() | nil) :: boolean()
  def uses_external_call?(nil), do: false

  def uses_external_call?(expr) when is_binary(expr) do
    case parse(expr) do
      {:ok, ast} -> has_unknown_call?(ast)
      {:error, _} -> true
    end
  end

  defp has_unknown_call?({:call, {:var, "In"}, args}), do: Enum.any?(args, &has_unknown_call?/1)

  defp has_unknown_call?({:call, {:attr, {:var, "Math"}, _}, args}),
    do: Enum.any?(args, &has_unknown_call?/1)

  defp has_unknown_call?({:call, _, _}), do: true
  defp has_unknown_call?({:unary, _, op}), do: has_unknown_call?(op)
  defp has_unknown_call?({:bin, _, l, r}), do: has_unknown_call?(l) or has_unknown_call?(r)

  defp has_unknown_call?({:ternary, c, t, f}),
    do: has_unknown_call?(c) or has_unknown_call?(t) or has_unknown_call?(f)

  defp has_unknown_call?({:attr, obj, _}), do: has_unknown_call?(obj)
  defp has_unknown_call?(_), do: false

  @spec extract_string_literals(String.t() | nil) :: MapSet.t(String.t())
  def extract_string_literals(nil), do: MapSet.new()

  def extract_string_literals(expr) when is_binary(expr) do
    case parse(expr) do
      {:ok, ast} -> walk_strings(ast, MapSet.new())
      {:error, _} -> MapSet.new()
    end
  end

  defp walk_strings({:lit, s}, acc) when is_binary(s), do: MapSet.put(acc, s)
  defp walk_strings({:call, {:var, "In"}, _}, acc), do: acc
  defp walk_strings({:call, _, args}, acc), do: Enum.reduce(args, acc, &walk_strings/2)
  defp walk_strings({:unary, _, op}, acc), do: walk_strings(op, acc)
  defp walk_strings({:bin, _, l, r}, acc), do: walk_strings(r, walk_strings(l, acc))

  defp walk_strings({:ternary, c, t, f}, acc),
    do: walk_strings(f, walk_strings(t, walk_strings(c, acc)))

  defp walk_strings(_, acc), do: acc

  @spec extract_numeric_predicates(String.t() | nil) :: [tuple()]
  def extract_numeric_predicates(nil), do: []

  def extract_numeric_predicates(expr) when is_binary(expr) do
    case parse(expr) do
      {:ok, ast} -> walk_preds(ast, [])
      {:error, _} -> []
    end
  end

  @cmp_ops ["<", "<=", ">", ">=", "==", "!=", "===", "!=="]
  @flip_op %{
    "<" => ">",
    "<=" => ">=",
    ">" => "<",
    ">=" => "<=",
    "==" => "==",
    "!=" => "!=",
    "===" => "===",
    "!==" => "!=="
  }

  defp walk_preds({:bin, op, left, right}, acc) when op in @cmp_ops do
    acc =
      case {left, right} do
        {{:bin, "%", {:var, v}, {:lit, m}}, {:lit, r}} when is_integer(m) and is_integer(r) ->
          [{:mod, v, {m, r}} | acc]

        {{:var, v}, {:lit, n}} when is_integer(n) ->
          [{:cmp, v, {op, n}} | acc]

        {{:lit, n}, {:var, v}} when is_integer(n) ->
          [{:cmp, v, {@flip_op[op], n}} | acc]

        {{:var, v1}, {:var, v2}} ->
          [{:eq_var, v1, v2} | acc]

        {{:attr, {:var, "_event"}, "data"}, {:lit, n}} when is_integer(n) ->
          [{:event_cmp, "_event.data", {op, n}} | acc]

        {{:lit, n}, {:attr, {:var, "_event"}, "data"}} when is_integer(n) ->
          [{:event_cmp, "_event.data", {@flip_op[op], n}} | acc]

        {{:attr, {:var, "_event"}, "data"}, {:var, v}} ->
          [{:event_eq_var, "_event.data", v} | acc]

        {{:var, v}, {:attr, {:var, "_event"}, "data"}} ->
          [{:event_eq_var, "_event.data", v} | acc]

        _ ->
          acc
      end

    walk_preds(right, walk_preds(left, acc))
  end

  defp walk_preds({:bin, _, l, r}, acc), do: walk_preds(r, walk_preds(l, acc))
  defp walk_preds({:unary, _, op}, acc), do: walk_preds(op, acc)
  defp walk_preds({:ternary, c, t, f}, acc), do: walk_preds(f, walk_preds(t, walk_preds(c, acc)))
  defp walk_preds({:call, _, args}, acc), do: Enum.reduce(args, acc, &walk_preds/2)
  defp walk_preds(_, acc), do: acc
end
