defmodule RSC.StatifierOracle do
  @moduledoc """
  Direct bridge to `Statifier`'s own W3C SCXML runtime (`Statifier.parse/2`,
  `Statifier.initialize/2`, `Statifier.send_sync/3`, `Statifier.active_leaf_states/1`)
  for independent differential cross-validation of supported W3C SCXML models,
  checking both active leaves and guard-relevant datamodel variables at every step.
  """

  alias RSC.UseCaseTranslator

  @spec init(String.t()) :: {:ok, Statifier.StateChart.t()} | {:error, term()}
  def init(xml_text) when is_binary(xml_text) do
    with {:ok, doc, _warnings} <- Statifier.parse(xml_text, validate: true),
         {:ok, sc} <- Statifier.initialize(doc, log_adapter: Statifier.Logging.TestAdapter) do
      {:ok, sc}
    end
  end

  @spec step(Statifier.StateChart.t(), String.t(), map()) ::
          {:ok, Statifier.StateChart.t()} | {:error, term()}
  def step(sc, event_name, event_data \\ %{}) do
    Statifier.send_sync(sc, event_name, event_data)
  end

  @spec active_leaves(Statifier.StateChart.t()) :: MapSet.t(String.t())
  def active_leaves(sc) do
    Statifier.active_leaf_states(sc)
  end

  @spec datamodel(Statifier.StateChart.t()) :: map()
  def datamodel(sc), do: sc.datamodel

  @doc """
  Replays a list of `%RSC.Algorithms.Trace{}` values step-by-step against
  `Statifier`, checking BOTH active leaves AND guard-relevant datamodel variables
  after every step. Stops a trace cleanly if it encounters a non-external step
  not supported by `Statifier.send_sync/3` (e.g., `:cycle_tick` or `:advance_clock`),
  reporting `{:ok, %{steps: n, divergences: d, errors: errs}}`.
  """
  @spec verify_traces(String.t(), RSC.IR.Doc.t(), map(), [RSC.Algorithms.Trace.t()]) ::
          {:ok, %{steps: non_neg_integer(), divergences: non_neg_integer(), errors: [String.t()]}}
          | {:error, term()}
  def verify_traces(xml_text, doc, fsm, traces) do
    with {:ok, sc0} <- init(xml_text) do
      {steps, divs, errs} =
        Enum.reduce(traces, {0, 0, []}, fn trace, {s_acc, d_acc, e_acc} ->
          uc = UseCaseTranslator.translate_trace(fsm, trace)

          {_, s2, d2, e2} =
            Enum.reduce_while(uc.steps, {sc0, s_acc, d_acc, e_acc}, fn st, {sc, sa, da, ea} ->
              if st.op in [:send_event, :fire_timer] do
                payload = if st.payload == :unknown, do: %{}, else: %{"data" => st.payload}

                case step(sc, st.event || st.label, payload) do
                  {:ok, sc2} ->
                    exp_leaves =
                      st.expected_config
                      |> Enum.map(&Map.fetch!(doc.nodes, &1).local_id)
                      |> MapSet.new()

                    got_leaves = active_leaves(sc2)
                    dm = datamodel(sc2)

                    data_err =
                      Enum.find_value(st.expected_guard_data, fn {k, exp_v} ->
                        got_v = Map.get(dm, k)

                        if got_v != exp_v do
                          "#{trace.name} #{st.label}: var #{k} got=#{inspect(got_v)} exp=#{inspect(exp_v)}"
                        else
                          nil
                        end
                      end)

                    cond do
                      got_leaves != exp_leaves ->
                        msg =
                          "#{trace.name} #{st.label}: leaves got=#{inspect(MapSet.to_list(got_leaves))} exp=#{inspect(MapSet.to_list(exp_leaves))}"

                        {:halt, {sc2, sa + 1, da + 1, ea ++ [msg]}}

                      data_err != nil ->
                        {:halt, {sc2, sa + 1, da + 1, ea ++ [data_err]}}

                      true ->
                        {:cont, {sc2, sa + 1, da, ea}}
                    end

                  {:error, reason} ->
                    msg = "#{trace.name} #{st.label}: Statifier error #{inspect(reason)}"
                    {:halt, {sc, sa + 1, da + 1, ea ++ [msg]}}
                end
              else
                {:halt, {sc, sa, da, ea}}
              end
            end)

          {s2, d2, e2}
        end)

      {:ok, %{steps: steps, divergences: divs, errors: errs}}
    end
  end
end
