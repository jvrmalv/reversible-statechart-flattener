defmodule LatexDiff do
  @moduledoc false

  def diff_documents(old_tex, new_tex) do
    old_lines = String.split(String.replace(old_tex, "\r\n", "\n"), "\n")
    new_lines = String.split(String.replace(new_tex, "\r\n", "\n"), "\n")

    {new_pre, new_body} = split_preamble(new_lines)
    {_old_pre, old_body} = split_preamble(old_lines)

    pre_with_macros = inject_diff_macros(new_pre)
    diff_body = diff_lines_smart(old_body, new_body)

    Enum.join(pre_with_macros ++ diff_body, "\n")
  end

  defp split_preamble(lines) do
    idx = Enum.find_index(lines, &(String.trim(&1) == "\\begin{document}")) || 0
    Enum.split(lines, idx + 1)
  end

  defp inject_diff_macros(pre_lines) do
    macros = [
      "% --- LaTeX Diff Highlighting Macros ---",
      "\\usepackage{xcolor}",
      "\\usepackage[normalem]{ulem}",
      "\\providecommand{\\DIFadd}[1]{{\\color{blue!80!black}#1}}",
      "\\providecommand{\\DIFdel}[1]{{\\color{red!75!black}\\sout{#1}}}",
      "\\providecommand{\\DIFdeltex}[1]{{\\color{red!75!black}#1}}"
    ]

    {init, [doc_begin]} = Enum.split(pre_lines, -1)
    init ++ macros ++ [doc_begin]
  end

  defp diff_lines_smart(old_body, new_body) do
    # Partition into structural blocks (tables, figures, equations, lists, paragraphs)
    old_blocks = parse_blocks(old_body)
    new_blocks = parse_blocks(new_body)

    old_blocks
    |> List.myers_difference(new_blocks)
    |> pair_diff_ops()
    |> Enum.flat_map(fn
      {:eq, blocks} ->
        Enum.flat_map(blocks, & &1.lines)

      {:del, blocks} ->
        Enum.flat_map(blocks, &render_deleted_block/1)

      {:ins, blocks} ->
        Enum.flat_map(blocks, &render_added_block/1)

      {:rep, old_blk, new_blk} ->
        render_replaced_block(old_blk, new_blk)
    end)
  end

  # ---------------- BLOCK PARSER ----------------

  defp parse_blocks(lines), do: do_parse_blocks(lines, []) |> Enum.reverse()

  defp do_parse_blocks([], acc), do: acc

  defp do_parse_blocks([line | rest], acc) do
    trimmed = String.trim(line)

    cond do
      trimmed == "" ->
        do_parse_blocks(rest, [%{kind: :blank, lines: [line]} | acc])

      String.starts_with?(trimmed, "\\begin{table}") ->
        {blk, rem} = take_until(rest, "\\end{table}", [line])
        do_parse_blocks(rem, [%{kind: :table, lines: blk} | acc])

      String.starts_with?(trimmed, "\\begin{figure}") ->
        {blk, rem} = take_until(rest, "\\end{figure}", [line])
        do_parse_blocks(rem, [%{kind: :figure, lines: blk} | acc])

      trimmed == "\\[" ->
        {blk, rem} = take_until(rest, "\\]", [line])
        do_parse_blocks(rem, [%{kind: :math, lines: blk} | acc])

      String.starts_with?(trimmed, "\\begin{itemize}") ->
        {blk, rem} = take_until(rest, "\\end{itemize}", [line])
        do_parse_blocks(rem, [%{kind: :itemize, lines: blk} | acc])

      String.starts_with?(trimmed, "\\begin{description}") ->
        {blk, rem} = take_until(rest, "\\end{description}", [line])
        do_parse_blocks(rem, [%{kind: :env_block, lines: blk} | acc])

      String.starts_with?(trimmed, "\\begin{") or String.starts_with?(trimmed, "\\section") or
        String.starts_with?(trimmed, "\\subsection") or String.starts_with?(trimmed, "\\title") or
        String.starts_with?(trimmed, "\\author") or String.starts_with?(trimmed, "\\institute") or
        String.starts_with?(trimmed, "\\maketitle") or String.starts_with?(trimmed, "\\bibliographystyle") or
        String.starts_with?(trimmed, "\\bibliography") or String.starts_with?(trimmed, "\\end{document}") ->
        do_parse_blocks(rest, [%{kind: :cmd, lines: [line]} | acc])

      true ->
        do_parse_blocks(rest, [%{kind: :para, lines: [line]} | acc])
    end
  end

  defp take_until([], _stop, acc), do: {Enum.reverse(acc), []}

  defp take_until([line | rest], stop, acc) do
    acc2 = [line | acc]

    if String.starts_with?(String.trim(line), stop) do
      {Enum.reverse(acc2), rest}
    else
      take_until(rest, stop, acc2)
    end
  end

  # Pair same-kind replaced blocks cleanly (especially tables, figures, paras)
  defp pair_diff_ops(ops), do: do_pair(ops, []) |> Enum.reverse()

  defp do_pair([], acc), do: acc
  defp do_pair([{:eq, b} | rest], acc), do: do_pair(rest, [{:eq, b} | acc])

  defp do_pair([{:del, dels}, {:ins, ins} | rest], acc) do
    paired = pair_lists(dels, ins)
    do_pair(rest, Enum.reverse(paired) ++ acc)
  end

  defp do_pair([op | rest], acc), do: do_pair(rest, [op | acc])

  defp pair_lists([], []), do: []
  defp pair_lists(dels, []), do: [{:del, dels}]
  defp pair_lists([], ins), do: [{:ins, ins}]

  defp pair_lists([d | dr], [i | ir]) do
    cond do
      d.kind == i.kind and d.kind in [:para, :table, :figure, :itemize] ->
        [{:rep, d, i} | pair_lists(dr, ir)]

      d.kind == :cmd and i.kind == :cmd and same_heading_cmd?(hd(d.lines), hd(i.lines)) ->
        [{:rep, d, i} | pair_lists(dr, ir)]

      true ->
        # Try lookahead for matching kind so one added paragraph doesn't misalign tables/figures
        match_i = Enum.find_index(ir, &(&1.kind == d.kind and &1.kind in [:table, :figure]))

        if match_i && match_i <= 3 do
          {before, [hit | after_i]} = Enum.split([i | ir], match_i + 1)
          [{:ins, before}, {:rep, d, hit}] ++ pair_lists(dr, after_i)
        else
          [{:del, [d]}, {:ins, [i]} | pair_lists(dr, ir)]
        end
    end
  end

  defp same_heading_cmd?(a, b) do
    Enum.any?(["\\section{", "\\subsection{", "\\paragraph{", "\\keywords{"], fn p ->
      String.contains?(a, p) and String.contains?(b, p)
    end)
  end

  # ---------------- RENDERERS ----------------

  defp render_deleted_block(%{kind: k, lines: lines}) when k in [:blank, :cmd] do
    Enum.map(lines, fn l ->
      t = String.trim(l)

      cond do
        t == "" -> l
        String.starts_with?(t, "\\section") or String.starts_with?(t, "\\subsection") or
          String.starts_with?(t, "\\begin{") or String.starts_with?(t, "\\end{") -> ""
        true -> "\\DIFdeltex{" <> t <> "}"
      end
    end)
  end

  defp render_deleted_block(%{kind: :para, lines: lines}) do
    text = Enum.join(lines, "\n")
    [wrap_del_safe_tokens(text)]
  end

  defp render_deleted_block(%{kind: :math, lines: lines}) do
    ["\\begingroup\\color{red!75!black}" | lines] ++ ["\\endgroup"]
  end

  defp render_deleted_block(%{kind: :env_block, lines: lines}) do
    ["\\begingroup\\color{red!75!black}" | lines] ++ ["\\endgroup"]
  end

  defp render_deleted_block(%{kind: :itemize, lines: lines}) do
    Enum.map(lines, fn l ->
      if String.starts_with?(String.trim(l), "\\item ") do
        rest = String.replace_prefix(String.trim(l), "\\item ", "")
        "\\item " <> wrap_del_safe_tokens(rest)
      else
        l
      end
    end)
  end

  defp render_deleted_block(%{lines: _}), do: []

  defp render_added_block(%{kind: :blank, lines: lines}), do: lines

  defp render_added_block(%{kind: :cmd, lines: lines}) do
    Enum.map(lines, fn l ->
      t = String.trim(l)

      cond do
        String.starts_with?(t, "\\begin{") or String.starts_with?(t, "\\end{") or
          String.starts_with?(t, "\\maketitle") or String.starts_with?(t, "\\bibliographystyle") or
          String.starts_with?(t, "\\bibliography") -> l
        true -> highlight_heading_line(l)
      end
    end)
  end

  defp render_added_block(%{kind: :para, lines: lines}) do
    ["\\DIFadd{" <> Enum.join(lines, "\n") <> "}"]
  end

  defp render_added_block(%{kind: :math, lines: lines}) do
    ["\\begingroup\\color{blue!80!black}" | lines] ++ ["\\endgroup"]
  end

  defp render_added_block(%{kind: :itemize, lines: lines}) do
    Enum.map(lines, fn l ->
      if String.starts_with?(String.trim(l), "\\item ") do
        rest = String.replace_prefix(String.trim(l), "\\item ", "")
        "\\item \\DIFadd{" <> rest <> "}"
      else
        l
      end
    end)
  end

  defp render_added_block(%{lines: lines}), do: lines

  defp render_replaced_block(%{kind: :para, lines: ol}, %{kind: :para, lines: nl}) do
    [diff_prose(Enum.join(ol, "\n"), Enum.join(nl, "\n"))]
  end

  defp render_replaced_block(%{kind: :cmd, lines: [ol]}, %{kind: :cmd, lines: [nl]}) do
    [diff_heading_line(ol, nl)]
  end

  defp render_replaced_block(%{kind: :itemize, lines: ol}, %{kind: :itemize, lines: nl}) do
    diff_itemize(ol, nl)
  end

  defp render_replaced_block(%{kind: :figure, lines: ol}, %{kind: :figure, lines: nl}) do
    diff_figure(ol, nl)
  end

  defp render_replaced_block(%{kind: :table, lines: ol}, %{kind: :table, lines: nl}) do
    diff_table(ol, nl)
  end

  defp render_replaced_block(o, n), do: render_deleted_block(o) ++ render_added_block(n)

  # ---------------- ATOMIC TOKEN PROSE DIFF ----------------

  defp diff_prose(old_str, new_str) do
    old_toks = tokenize_latex(old_str)
    new_toks = tokenize_latex(new_str)

    old_toks
    |> List.myers_difference(new_toks)
    |> Enum.map(fn
      {:eq, toks} -> Enum.join(toks, "")
      {:del, toks} -> render_deleted_tokens(toks)
      {:ins, toks} -> "\\DIFadd{" <> Enum.join(toks, "") <> "}"
    end)
    |> Enum.join("")
  end

  defp wrap_del_safe_tokens(str) do
    str |> tokenize_latex() |> render_deleted_tokens()
  end

  defp render_deleted_tokens(toks) do
    # Never place \cite, \ref, \tx, $, macros inside \sout{...} — group plain words into \DIFdel, others into \DIFdeltex
    toks
    |> chunk_by_sout_safety()
    |> Enum.map(fn
      {:space, s} -> s
      {:safe, s} -> "\\DIFdel{" <> s <> "}"
      {:unsafe, s} -> "\\DIFdeltex{" <> s <> "}"
    end)
    |> Enum.join("")
  end

  defp chunk_by_sout_safety(toks) do
    toks
    |> Enum.reduce([], fn tok, acc ->
      cls =
        cond do
          String.trim(tok) == "" -> :space
          plain_word_token?(tok) -> :safe
          true -> :unsafe
        end

      case {acc, cls} do
        {[{c, prev} | rest], c} when c in [:safe, :unsafe, :space] -> [{c, prev <> tok} | rest]
        {[{:safe, prev} | rest], :space} -> [{:safe, prev <> tok} | rest]
        _ -> [{cls, tok} | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp plain_word_token?(tok) do
    # Safe for \sout if purely alphanumeric, spaces, basic punctuation (no \, $, {, }, ~, _, &)
    Regex.match?(~r/^[A-Za-z0-9.,;:?!'()\-\/\s]+$/, tok)
  end

  # Tokenizes LaTeX preserving balanced {..}, $..$, and commands \cmd{...} as atomic tokens
  defp tokenize_latex(str), do: do_tok(str, []) |> Enum.reverse()

  defp do_tok("", acc), do: acc

  defp do_tok(<<"$", rest::binary>>, acc) do
    {body, rem} = take_until_char(rest, "$", "$")
    do_tok(rem, [body | acc])
  end

  defp do_tok(<<"\\", rest::binary>>, acc) do
    {cmd, rem} = take_latex_cmd(rest, "\\")
    do_tok(rem, [cmd | acc])
  end

  defp do_tok(<<"~", rest::binary>>, acc), do: do_tok(rest, ["~" | acc])

  defp do_tok(<<c::utf8, rest::binary>>, acc) when c in [?\s, ?\n, ?\t] do
    {ws, rem} = take_ws(rest, <<c::utf8>>)
    do_tok(rem, [ws | acc])
  end

  defp do_tok(str, acc) do
    {word, rem} = take_plain_word(str, "")
    if word == "", do: do_tok(String.slice(str, 1..-1//1), [String.first(str) | acc]), else: do_tok(rem, [word | acc])
  end

  defp take_until_char("", _ch, acc), do: {acc, ""}

  defp take_until_char(<<"\\", next::utf8, rest::binary>>, ch, acc) do
    take_until_char(rest, ch, acc <> "\\" <> <<next::utf8>>)
  end

  defp take_until_char(<<c::utf8, rest::binary>>, ch, acc) do
    if <<c::utf8>> == ch do
      {acc <> ch, rest}
    else
      take_until_char(rest, ch, acc <> <<c::utf8>>)
    end
  end

  defp take_latex_cmd(str, acc) do
    case Regex.run(~r/^([A-Za-z@]+\*?|[\\\{\}%&#_\-~,\.;:\s])(.*)$/s, str) do
      [_, name, rem] -> consume_cmd_args(rem, acc <> name)
      nil -> {acc, str}
    end
  end

  defp consume_cmd_args(<<"[", rest::binary>>, acc) do
    {opt, rem} = take_balanced(rest, "[", "]", "[")
    consume_cmd_args(rem, acc <> opt)
  end

  defp consume_cmd_args(<<"{", rest::binary>>, acc) do
    {arg, rem} = take_balanced(rest, "{", "}", "{")
    consume_cmd_args(rem, acc <> arg)
  end

  defp consume_cmd_args(rem, acc), do: {acc, rem}

  defp take_balanced(str, open, close, acc, depth \\ 1)
  defp take_balanced("", _o, _c, acc, _d), do: {acc, ""}
  defp take_balanced(str, _o, _c, acc, 0), do: {acc, str}

  defp take_balanced(<<"\\", nxt::utf8, rest::binary>>, o, c, acc, depth) do
    take_balanced(rest, o, c, acc <> "\\" <> <<nxt::utf8>>, depth)
  end

  defp take_balanced(<<ch::utf8, rest::binary>>, o, c, acc, depth) do
    s = <<ch::utf8>>

    cond do
      s == o -> take_balanced(rest, o, c, acc <> s, depth + 1)
      s == c and depth == 1 -> {acc <> s, rest}
      s == c -> take_balanced(rest, o, c, acc <> s, depth - 1)
      true -> take_balanced(rest, o, c, acc <> s, depth)
    end
  end

  defp take_ws(<<c::utf8, rest::binary>>, acc) when c in [?\s, ?\n, ?\t], do: take_ws(rest, acc <> <<c::utf8>>)
  defp take_ws(rem, acc), do: {acc, rem}

  defp take_plain_word("", acc), do: {acc, ""}
  defp take_plain_word(<<"\\", _::binary>> = rem, acc), do: {acc, rem}
  defp take_plain_word(<<"$", _::binary>> = rem, acc), do: {acc, rem}
  defp take_plain_word(<<"~", _::binary>> = rem, acc), do: {acc, rem}
  defp take_plain_word(<<c::utf8, _::binary>> = rem, acc) when c in [?\s, ?\n, ?\t, ?{, ?}], do: {acc, rem}
  defp take_plain_word(<<c::utf8, rest::binary>>, acc), do: take_plain_word(rest, acc <> <<c::utf8>>)

  # ---------------- SPECIFIC BLOCK DIFFS ----------------

  defp highlight_heading_line(l) do
    case split_heading(l) do
      {pre, body, post} -> pre <> "\\DIFadd{" <> body <> "}" <> post
      nil -> l
    end
  end

  defp diff_heading_line(ol, nl) do
    case {split_heading(ol), split_heading(nl)} do
      {{_p1, b1, _q1}, {p2, b2, q2}} -> p2 <> diff_prose(b1, b2) <> q2
      _ -> nl
    end
  end

  defp split_heading(line) do
    t = String.trim(line)

    case Regex.run(~r/^(\\(?:section|subsection|subsubsection|paragraph|keywords)\*?\{)(.*)$/s, t) do
      [_, pre, rest] ->
        {raw_arg, rem} = take_balanced(rest, "{", "}", "")
        body = String.trim_trailing(raw_arg, "}")
        {pre, body, "}" <> rem}

      nil ->
        nil
    end
  end

  defp diff_itemize(ol, nl) do
    old_items = Enum.filter(ol, &String.starts_with?(String.trim(&1), "\\item "))
    new_items = Enum.filter(nl, &String.starts_with?(String.trim(&1), "\\item "))

    body =
      Enum.zip(old_items, new_items)
      |> Enum.map(fn {o, n} ->
        bo = String.replace_prefix(String.trim(o), "\\item ", "")
        bn = String.replace_prefix(String.trim(n), "\\item ", "")
        "\\item " <> diff_prose(bo, bn)
      end)

    extra =
      if length(new_items) > length(old_items) do
        new_items
        |> Enum.drop(length(old_items))
        |> Enum.map(&("\\item \\DIFadd{" <> String.replace_prefix(String.trim(&1), "\\item ", "") <> "}"))
      else
        []
      end

    ["\\begin{itemize}" | body ++ extra] ++ ["\\end{itemize}"]
  end

  defp diff_figure(ol, nl) do
    old_cap = Enum.find(ol, "", &String.starts_with?(String.trim(&1), "\\caption{"))
    old_cap_body = extract_brace_arg(old_cap, "\\caption{")

    Enum.map(nl, fn line ->
      t = String.trim(line)

      cond do
        String.starts_with?(t, "\\caption{") and old_cap_body != nil ->
          new_cap_body = extract_brace_arg(t, "\\caption{")
          "\\caption{" <> diff_prose(old_cap_body, new_cap_body) <> "}"

        true ->
          line
      end
    end)
  end

  defp extract_brace_arg(line, prefix) do
    t = String.trim(line)

    if String.starts_with?(t, prefix) do
      rest = String.replace_prefix(t, prefix, "")
      {arg, _} = take_balanced(rest, "{", "}", "")
      String.trim_trailing(arg, "}")
    else
      nil
    end
  end

  defp diff_table(ol, nl) do
    old_cap = Enum.find(ol, "", &String.starts_with?(String.trim(&1), "\\caption{"))
    old_cap_body = extract_brace_arg(old_cap, "\\caption{")
    old_rows = extract_table_rows(ol)

    Enum.map(nl, fn line ->
      t = String.trim(line)

      cond do
        String.starts_with?(t, "\\caption{") and old_cap_body != nil ->
          new_cap_body = extract_brace_arg(t, "\\caption{")
          "\\caption{" <> diff_prose(old_cap_body, new_cap_body) <> "}"

        is_data_row?(t) ->
          diff_table_row(t, old_rows)

        true ->
          line
      end
    end)
  end

  defp is_data_row?(t) do
    String.contains?(t, " & ") and String.ends_with?(t, "\\\\") and not String.starts_with?(t, "ID & ")
  end

  defp extract_table_rows(lines) do
    lines
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&is_data_row?/1)
    |> Map.new(fn row ->
      cells = row |> String.trim_trailing("\\\\") |> String.split(" & ") |> Enum.map(&String.trim/1)
      {hd(cells), cells}
    end)
  end

  defp diff_table_row(t, old_rows) do
    cells = t |> String.trim_trailing("\\\\") |> String.split(" & ") |> Enum.map(&String.trim/1)
    key = hd(cells)

    case Map.get(old_rows, key) do
      nil ->
        # Entire row newly added (e.g. S7e, W4)
        Enum.map_join(cells, " & ", &"\\DIFadd{#{&1}}") <> "\\\\"

      old_cells ->
        if length(old_cells) == length(cells) do
          Enum.zip(old_cells, cells)
          |> Enum.map_join(" & ", fn {oc, nc} ->
            if oc == nc, do: nc, else: "\\DIFadd{#{nc}}"
          end)
          |> Kernel.<>("\\\\")
        else
          # Schema of table changed (e.g., tab:diff, tab:synth): highlight changed/new numeric columns
          [key | Enum.map(tl(cells), &"\\DIFadd{#{&1}}")] |> Enum.join(" & ") |> Kernel.<>("\\\\")
        end
    end
  end
end

joao_root =
  System.get_env("JOAO_NASA_ROOT") ||
    Path.expand("../../Joao_Nasa", __DIR__)
r5_rel = "continuacao/nfm2027/nfm2027_regular_r05"

{old_tex, 0} =
  System.cmd("git", ["show", "main:#{r5_rel}/out/v3/submission/main.tex"], cd: joao_root)

new_tex = File.read!(Path.join(joao_root, "#{r5_rel}/out/v3/submission/main.tex"))

diff_tex = LatexDiff.diff_documents(old_tex, new_tex)

out_paper = Path.join(joao_root, "#{r5_rel}/paper/main_diff_r05_rsc.tex")
out_overleaf = Path.join(joao_root, "continuacao/overleaf/nfm2027_r05_overleaf/main_revisao_marcada.tex")

File.write!(out_paper, diff_tex)
File.write!(out_overleaf, diff_tex)

IO.puts("Generated diff LaTeX -> #{out_paper} (#{byte_size(diff_tex)} bytes)")
IO.puts("Mirrored diff LaTeX -> #{out_overleaf}")
