defmodule RSC.StatifierOracle do
  @moduledoc """
  Direct bridge to `Statifier`'s own W3C SCXML runtime (`Statifier.parse/2`,
  `Statifier.initialize/2`, `Statifier.send_sync/3`, `Statifier.active_leaf_states/1`)
  for independent differential cross-validation of standard W3C SCXML models.
  """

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
end
