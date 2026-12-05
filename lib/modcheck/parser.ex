defmodule Modcheck.Parser do
  @moduledoc """
  Parsers for the official Vocalink modulus checking data files:

    * `VALACDOS.txt` — Modulus weight table data
    * `SCSUBTAB.txt` — Sorting code substitution table data (used by Exception 5)
  """

  alias Modcheck.{Error, WeightRule}

  @doc """
  Parses the contents of a Vocalink `VALACDOS.txt` file into a list of
  `%Modcheck.WeightRule{}` structs, preserving file order.
  """
  @spec parse_valacdos(String.t()) :: {:ok, [WeightRule.t()]} | {:error, Error.t()}
  def parse_valacdos(content) when is_binary(content) do
    content
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {line, line_no}, {:ok, acc} ->
      case String.trim(line) do
        "" ->
          {:cont, {:ok, acc}}

        trimmed ->
          case parse_valacdos_line(trimmed, line_no) do
            {:ok, rule} -> {:cont, {:ok, [rule | acc]}}
            {:error, _} = error -> {:halt, error}
          end
      end
    end)
    |> case do
      {:ok, rules} -> {:ok, Enum.reverse(rules)}
      {:error, _} = error -> error
    end
  end

  def parse_valacdos(other) do
    {:error,
     Error.new(:invalid_table_format, "expected binary VALACDOS content",
       field: :valacdos,
       value: other
     )}
  end

  @doc """
  Parses the contents of a Vocalink `SCSUBTAB.txt` file into a map of
  `%{original_sort_code => substitute_sort_code}`.
  """
  @spec parse_scsubtab(String.t()) :: {:ok, %{String.t() => String.t()}} | {:error, Error.t()}
  def parse_scsubtab(content) when is_binary(content) do
    content
    |> String.split(~r/\r?\n/)
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, %{}}, fn {line, line_no}, {:ok, acc} ->
      case String.trim(line) do
        "" ->
          {:cont, {:ok, acc}}

        trimmed ->
          case parse_scsubtab_line(trimmed, line_no) do
            {:ok, {orig, sub}} -> {:cont, {:ok, Map.put(acc, orig, sub)}}
            {:error, _} = error -> {:halt, error}
          end
      end
    end)
  end

  def parse_scsubtab(other) do
    {:error,
     Error.new(:invalid_table_format, "expected binary SCSUBTAB content",
       field: :scsubtab,
       value: other
     )}
  end

  defp parse_valacdos_line(line, line_no) do
    tokens = String.split(line)

    case tokens do
      [start_sc, end_sc, alg_str | rest] when length(rest) in [14, 15] ->
        {weight_strs, ex_strs} = Enum.split(rest, 14)

        with {:ok, start_int} <- parse_sort_code(start_sc, line_no, :valacdos),
             {:ok, end_int} <- parse_sort_code(end_sc, line_no, :valacdos),
             :ok <- validate_range(start_int, end_int, line_no),
             {:ok, alg} <- parse_algorithm(alg_str, line_no),
             {:ok, weights} <- parse_weights(weight_strs, line_no),
             {:ok, exception} <- parse_exception(ex_strs, line_no) do
          {:ok,
           %WeightRule{
             start_sort_code: start_sc,
             end_sort_code: end_sc,
             start_int: start_int,
             end_int: end_int,
             algorithm: alg,
             weights: weights,
             exception: exception
           }}
        end

      _ ->
        {:error,
         Error.new(
           :invalid_table_format,
           "VALACDOS line #{line_no}: expected 17 or 18 fields, got #{length(tokens)}",
           field: :valacdos,
           value: line
         )}
    end
  end

  defp parse_scsubtab_line(line, line_no) do
    tokens = String.split(line)

    case tokens do
      [orig, sub] ->
        with {:ok, _} <- parse_sort_code(orig, line_no, :scsubtab),
             {:ok, _} <- parse_sort_code(sub, line_no, :scsubtab) do
          {:ok, {orig, sub}}
        end

      _ ->
        {:error,
         Error.new(
           :invalid_table_format,
           "SCSUBTAB line #{line_no}: expected 2 fields, got #{length(tokens)}",
           field: :scsubtab,
           value: line
         )}
    end
  end

  defp parse_sort_code(<<a, b, c, d, e, f>> = sc, _line_no, _field)
       when a in ?0..?9 and b in ?0..?9 and c in ?0..?9 and d in ?0..?9 and e in ?0..?9 and
              f in ?0..?9 do
    {:ok, String.to_integer(sc)}
  end

  defp parse_sort_code(sc, line_no, field) do
    label = field |> Atom.to_string() |> String.upcase()

    {:error,
     Error.new(
       :invalid_table_format,
       "#{label} line #{line_no}: invalid 6-digit sort code #{inspect(sc)}",
       field: field,
       value: sc
     )}
  end

  defp validate_range(start_int, end_int, _line_no) when start_int <= end_int, do: :ok

  defp validate_range(start_int, end_int, line_no) do
    {:error,
     Error.new(
       :invalid_table_format,
       "VALACDOS line #{line_no}: start sort code #{start_int} exceeds end sort code #{end_int}",
       field: :valacdos,
       value: {start_int, end_int}
     )}
  end

  defp parse_algorithm(alg_str, line_no) do
    case String.upcase(alg_str) do
      "MOD10" ->
        {:ok, :mod10}

      "MOD11" ->
        {:ok, :mod11}

      "DBLAL" ->
        {:ok, :dblal}

      _ ->
        {:error,
         Error.new(
           :invalid_table_format,
           "VALACDOS line #{line_no}: unknown algorithm #{inspect(alg_str)}",
           field: :valacdos,
           value: alg_str
         )}
    end
  end

  defp parse_weights(weight_strs, line_no) do
    weight_strs
    |> Enum.reduce_while({:ok, []}, fn str, {:ok, acc} ->
      case Integer.parse(str) do
        {int, ""} ->
          {:cont, {:ok, [int | acc]}}

        _ ->
          {:halt,
           {:error,
            Error.new(
              :invalid_table_format,
              "VALACDOS line #{line_no}: invalid weight #{inspect(str)}",
              field: :valacdos,
              value: str
            )}}
      end
    end)
    |> case do
      {:ok, weights} -> {:ok, Enum.reverse(weights)}
      {:error, _} = error -> error
    end
  end

  defp parse_exception([], _line_no), do: {:ok, nil}

  defp parse_exception([ex_str], line_no) do
    case Integer.parse(ex_str) do
      {ex, ""} when ex in 1..14 ->
        {:ok, ex}

      _ ->
        {:error,
         Error.new(
           :invalid_table_format,
           "VALACDOS line #{line_no}: invalid exception code #{inspect(ex_str)} (expected 1..14)",
           field: :valacdos,
           value: ex_str
         )}
    end
  end
end
