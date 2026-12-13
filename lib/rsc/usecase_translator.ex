defmodule RSC.UseCaseTranslator do
  @moduledoc """
  Translates flat FSM traces (`%RSC.Algorithms.Trace{}`) into concrete,
  SCXML-reproducible use cases (`%RSC.UseCase{}`) and replays them step-by-step
  on `RSC.Interpreter` (and optionally `RSC.StatifierOracle`).
  """

  alias RSC.{Algorithms, Interpreter}
  alias RSC.Algorithms.Trace
  alias RSC.IR.Doc

  defmodule ActionStep do
    @moduledoc false
    defstruct [
      :op,
      :label,
      :event,
      :var,
      :target_val,
      payload: :unknown,
      expected_config: [],
      expected_guard_data: %{},
      expected_outputs: [],
      note: ""
    ]
  end

  defmodule UseCase do
    @moduledoc false
    defstruct [
      :name,
      :description,
      :initial_config,
      :initial_guard_data,
      steps: []
    ]

    def to_map(%__MODULE__{} = uc) do
      %{
        "name" => uc.name,
        "description" => uc.description,
        "initial_config" => uc.initial_config,
        "initial_guard_data" => uc.initial_guard_data,
        "steps" =>
          Enum.map(uc.steps, fn s ->
            %{
              "op" => Atom.to_string(s.op),
              "label" => s.label,
              "event" => s.event,
              "payload" => if(s.payload == :unknown, do: nil, else: s.payload),
              "var" => s.var,
              "target_val" => s.target_val,
              "expected_config" => s.expected_config,
              "expected_guard_data" => s.expected_guard_data,
              "expected_outputs" => s.expected_outputs,
              "note" => s.note
            }
          end)
      }
    end
  end

  @payload_re ~r/^(.+?)\s+\[_event\.data=(.+)\]$/
  @branch_re ~r/^(.+?)\s+\[(.+)\]$/

  @spec translate_trace(map(), Trace.t(), String.t()) :: UseCase.t()
  def translate_trace(fsm, %Trace{} = trace, description \\ "") do
    smap = Algorithms.index_fsm(fsm)
    init_node = Map.fetch!(smap, trace.initial)

    steps =
      Enum.map(trace.steps, fn st ->
        tgt_node = Map.fetch!(smap, st.target)
        exp_cfg = tgt_node["config"]
        exp_data = tgt_node["data"]

        cond do
          st.kind == "eventless" or st.input == "_auto" ->
            %ActionStep{
              op: :microstep_auto,
              label: "_auto",
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Eventless automatic microstep"
            }

          st.kind == "cycle_tick" or st.input == "_tick" ->
            %ActionStep{
              op: :cycle_tick,
              label: "_tick",
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Continuous targetless cycle tick"
            }

          st.kind == "data_advance" ->
            adv = Map.get(st.meta, "advance", %{})
            var = adv["var"]
            to_val = adv["to"]

            %ActionStep{
              op: :advance_clock,
              label: st.input,
              var: var,
              target_val: to_val,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Advance abstract clock/witness #{var} -> #{to_val}"
            }

          st.kind == "timer" ->
            %ActionStep{
              op: :fire_timer,
              label: st.input,
              event: st.input,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Fire scheduled timer #{st.input}"
            }

          st.kind == "internal" ->
            %ActionStep{
              op: :internal_event,
              label: st.input,
              event: st.input,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Internal raised event #{st.input}"
            }

          Regex.match?(@payload_re, st.input) ->
            [_, ev_name, val_str] = Regex.run(@payload_re, st.input)
            payload_val = parse_encoded_val(val_str)

            %ActionStep{
              op: :send_event,
              label: st.input,
              event: ev_name,
              payload: payload_val,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Send #{ev_name} with _event.data=#{inspect(payload_val)}"
            }

          Regex.match?(@branch_re, st.input) ->
            [_, ev_name, cond_body] = Regex.run(@branch_re, st.input)

            assigns =
              cond_body
              |> String.split(" && ")
              |> Enum.reduce(%{}, fn part, acc ->
                case String.split(part, "=", parts: 2) do
                  [vk, vv] -> Map.put(acc, String.trim(vk), parse_encoded_val(String.trim(vv)))
                  _ -> acc
                end
              end)

            %ActionStep{
              op: :send_event_open,
              label: st.input,
              event: ev_name,
              var: assigns |> Map.keys() |> Enum.join(","),
              target_val: assigns,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Send #{ev_name} under open/display witness #{inspect(assigns)}"
            }

          true ->
            %ActionStep{
              op: :send_event,
              label: st.input,
              event: st.input,
              expected_config: exp_cfg,
              expected_guard_data: exp_data,
              expected_outputs: st.output,
              note: "Send external event #{st.input}"
            }
        end
      end)

    %UseCase{
      name: trace.name,
      description:
        if(description != "",
          do: description,
          else: "Translated flat FSM trace (#{length(steps)} steps)"
        ),
      initial_config: init_node["config"],
      initial_guard_data: init_node["data"],
      steps: steps
    }
  end

  defp parse_encoded_val("true"), do: true
  defp parse_encoded_val("false"), do: false

  defp parse_encoded_val(s) do
    cond do
      (String.starts_with?(s, "'") and String.ends_with?(s, "'")) or
          (String.starts_with?(s, "\"") and String.ends_with?(s, "\"")) ->
        String.slice(s, 1..-2//1)

      true ->
        case Integer.parse(s) do
          {i, ""} ->
            i

          _ ->
            case Float.parse(s) do
              {f, ""} -> f
              _ -> s
            end
        end
    end
  end

  @spec replay_on_scxml(UseCase.t(), Doc.t(), map() | nil) ::
          {:ok,
           %{
             steps_executed: non_neg_integer(),
             exact_steps: non_neg_integer(),
             snapped_steps: non_neg_integer(),
             final_config: [String.t()],
             final_data: map()
           }}
          | {:error, String.t()}
  def replay_on_scxml(%UseCase{} = uc, %Doc{} = doc, fsm \\ nil) do
    interp = Interpreter.new(doc)

    if interp.config != uc.initial_config do
      {:error,
       "Initial config mismatch: #{inspect(interp.config)} != #{inspect(uc.initial_config)}"}
    else
      domains = if fsm, do: fsm["schema"]["domains"]["variable_domains"], else: %{}

      witness_vars =
        if fsm, do: MapSet.new(fsm["schema"]["domains"]["witness_vars"]), else: MapSet.new()

      do_replay(uc.steps, 0, 0, 0, interp, domains, witness_vars)
    end
  end

  defp do_replay([], idx, exact_cnt, snapped_cnt, interp, _domains, _witness_vars) do
    {:ok,
     %{
       steps_executed: idx,
       exact_steps: exact_cnt,
       snapped_steps: snapped_cnt,
       final_config: interp.config,
       final_data: interp.data
     }}
  end

  defp do_replay([step | rest], idx, exact_cnt, snapped_cnt, interp, domains, witness_vars) do
    res =
      case step.op do
        :send_event ->
          case Interpreter.step_event(interp, step.event || step.label, step.payload) do
            {:ok, _r, interp2} -> {:ok, interp2}
            :no_transition -> {:error, "Step #{idx} (#{step.label}): event not enabled in #{inspect(interp.config)}"}
          end

        :fire_timer ->
          case Interpreter.fire_timer(interp, step.event || step.label) do
            {:ok, _r, interp2} -> {:ok, interp2}
            :no_transition -> {:error, "Step #{idx} (#{step.label}): timer not enabled in #{inspect(interp.config)}"}
          end

        :microstep_auto ->
          case Interpreter.step_auto(interp) do
            {:ok, _r, interp2} -> {:ok, interp2}
            :no_transition -> {:error, "Step #{idx} (#{step.label}): auto step not enabled in #{inspect(interp.config)}"}
          end

        :internal_event ->
          case Interpreter.step_internal(interp, step.event || step.label) do
            {:ok, _r, interp2} -> {:ok, interp2}
            :no_transition -> {:error, "Step #{idx} (#{step.label}): internal event not enabled in #{inspect(interp.config)}"}
          end

        :cycle_tick ->
          case Interpreter.step_tick(interp) do
            {:ok, _r, interp2} ->
              {:ok, interp2}

            :no_transition ->
              {:error, "Step #{idx} (#{step.label}): cycle tick not enabled in #{inspect(interp.config)}"}
          end

        :advance_clock ->
          {:ok, %{interp | data: Map.put(interp.data, step.var, step.target_val)}}

        :send_event_open ->
          overrides = if is_map(step.target_val), do: step.target_val, else: %{}

          case Interpreter.step_event(interp, step.event || step.label, step.payload, overrides) do
            {:ok, _r, interp2} ->
              {:ok, interp2}

            :no_transition ->
              {:error, "Step #{idx} (#{step.label}): open event not enabled in #{inspect(interp.config)}"}
          end
      end

    case res do
      {:error, msg} ->
        {:error, msg}

      {:ok, interp2} ->
        if interp2.config != step.expected_config do
          {:error,
           "Step #{idx} (#{step.label}) config mismatch: got #{inspect(interp2.config)}, expected #{inspect(step.expected_config)}"}
        else
          {data_mismatch, used_snap?} =
            Enum.reduce_while(step.expected_guard_data, {nil, false}, fn {k, exp_v}, {_err, snap_acc} ->
              actual_v = Map.get(interp2.data, k)

              if actual_v == exp_v do
                {:cont, {nil, snap_acc}}
              else
                if MapSet.member?(witness_vars, k) and Map.has_key?(domains, k) do
                  snapped_v = snap_for_compare(actual_v, Map.fetch!(domains, k))

                  if snapped_v == exp_v do
                    {:cont, {nil, true}}
                  else
                    {:halt,
                     {"Step #{idx} (#{step.label}) var #{k} mismatch: got #{inspect(actual_v)} (cmp=#{inspect(snapped_v)}), expected #{inspect(exp_v)}",
                      snap_acc}}
                  end
                else
                  {:halt,
                   {"Step #{idx} (#{step.label}) var #{k} mismatch: got #{inspect(actual_v)}, expected #{inspect(exp_v)}",
                    snap_acc}}
                end
              end
            end)

          if data_mismatch do
            {:error, data_mismatch}
          else
            # Only AFTER comparison passes, keep quotient witness variables on their canonical
            # witness representative across cycle ticks using snap_for_compare(actual_v, dom)
            # (strictly derived from the oracle's own state and the static domain, never expected_guard_data).
            interp_next =
              if step.op == :cycle_tick do
                data2 =
                  Enum.reduce(witness_vars, interp2.data, fn wv, d ->
                    if Map.has_key?(domains, wv) and Map.has_key?(d, wv) do
                      Map.put(d, wv, snap_for_compare(Map.fetch!(d, wv), Map.fetch!(domains, wv)))
                    else
                      d
                    end
                  end)

                %{interp2 | data: data2}
              else
                interp2
              end

            next_exact = if used_snap?, do: exact_cnt, else: exact_cnt + 1
            next_snapped = if used_snap?, do: snapped_cnt + 1, else: snapped_cnt
            do_replay(rest, idx + 1, next_exact, next_snapped, interp_next, domains, witness_vars)
          end
        end
    end
  end

  defp snap_for_compare(val, domain) do
    if val in domain do
      val
    else
      num_dom = Enum.filter(domain, &is_number/1)

      if num_dom != [] and is_number(val) do
        pool =
          if val > 0 do
            pos = Enum.filter(num_dom, &(&1 > 0))
            if pos != [], do: pos, else: num_dom
          else
            num_dom
          end

        Enum.min_by(pool, &{abs(&1 - val), &1})
      else
        val
      end
    end
  end
end
