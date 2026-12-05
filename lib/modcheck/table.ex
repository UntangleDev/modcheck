defmodule Modcheck.Table do
  @moduledoc """
  Compiled Vocalink modulus weight and sort-code substitution table.

  Tables are stored in `:persistent_term` for lock-free, zero-copy concurrent reads
  across all processes. When sort-code ranges are disjoint (as in all official
  Vocalink releases), lookups execute in `O(log N)` time using binary search over a
  sorted tuple of range entries (at most 10 comparisons for the ~738 official ranges).

  ## Configuration

  By default, `Modcheck` loads the official Vocalink tables bundled in
  `priv/vocalink/`. You can point to custom files via application config:

      config :modcheck,
        valacdos_path: "/path/to/valacdos.txt",
        scsubtab_path: "/path/to/scsubtab.txt"

  You can also hot-reload tables at runtime with `reload/0` or `reload/1`, or load
  an isolated `%Modcheck.Table{}` struct with `load/1` and pass it via `table: table`
  to `Modcheck.check/3` or `Modcheck.valid?/3`.
  """

  alias Modcheck.{Error, Parser, WeightRule}

  @persistent_term_key {__MODULE__, :default_table}

  @type range_entry :: {non_neg_integer(), non_neg_integer(), [WeightRule.t()]}

  @type t :: %__MODULE__{
          ranges: tuple(),
          disjoint?: boolean(),
          substitutions: %{String.t() => String.t()},
          rule_count: non_neg_integer(),
          range_count: non_neg_integer(),
          substitution_count: non_neg_integer(),
          metadata: map()
        }

  @enforce_keys [
    :ranges,
    :disjoint?,
    :substitutions,
    :rule_count,
    :range_count,
    :substitution_count
  ]
  defstruct [
    :ranges,
    :disjoint?,
    :substitutions,
    :rule_count,
    :range_count,
    :substitution_count,
    metadata: %{}
  ]

  @doc """
  Returns the active default `%Modcheck.Table{}`, loading and caching it in
  `:persistent_term` on first call.
  """
  @spec default() :: t()
  def default do
    case :persistent_term.get(@persistent_term_key, nil) do
      %__MODULE__{} = table ->
        table

      nil ->
        case load_default() do
          {:ok, table} ->
            :persistent_term.put(@persistent_term_key, table)
            table

          {:error, %Error{} = error} ->
            raise error
        end
    end
  end

  @doc """
  Reloads the default table from application config (or bundled files) and
  atomically replaces the cached table in `:persistent_term`.
  """
  @spec reload() :: {:ok, t()} | {:error, Error.t()}
  def reload do
    with {:ok, table} <- load_default() do
      :persistent_term.put(@persistent_term_key, table)
      {:ok, table}
    end
  end

  @doc """
  Loads a table from the given options and atomically replaces the cached default
  table in `:persistent_term`.

  See `load/1` for supported options.
  """
  @spec reload(keyword()) :: {:ok, t()} | {:error, Error.t()}
  def reload(opts) when is_list(opts) do
    with {:ok, table} <- load(opts) do
      :persistent_term.put(@persistent_term_key, table)
      {:ok, table}
    end
  end

  @doc """
  Loads and compiles a `%Modcheck.Table{}` without modifying the global cache.

  ## Options

    * `:valacdos_path` - path to a `VALACDOS.txt` file
    * `:scsubtab_path` - path to an `SCSUBTAB.txt` file
    * `:valacdos_content` - raw string contents of `VALACDOS.txt` (takes precedence over path)
    * `:scsubtab_content` - raw string contents of `SCSUBTAB.txt` (takes precedence over path)
    * `:metadata` - optional metadata map to attach to the table
  """
  @spec load(keyword()) :: {:ok, t()} | {:error, Error.t()}
  def load(opts \\ []) when is_list(opts) do
    with {:ok, valacdos_content, valacdos_src} <- resolve_source(opts, :valacdos),
         {:ok, scsubtab_content, scsubtab_src} <- resolve_source(opts, :scsubtab),
         {:ok, rules} <- Parser.parse_valacdos(valacdos_content),
         {:ok, substitutions} <- Parser.parse_scsubtab(scsubtab_content) do
      metadata =
        opts
        |> Keyword.get(:metadata, %{})
        |> Map.put_new(:valacdos_source, valacdos_src)
        |> Map.put_new(:scsubtab_source, scsubtab_src)

      {:ok, build(rules, substitutions, metadata)}
    end
  end

  @doc """
  Builds a `%Modcheck.Table{}` directly from parsed rules and a substitution map.
  """
  @spec build([WeightRule.t()], %{String.t() => String.t()}, map()) :: t()
  def build(rules, substitutions, metadata \\ %{})
      when is_list(rules) and is_map(substitutions) and is_map(metadata) do
    # Group identical (start_int, end_int) ranges while preserving original file order.
    grouped_list =
      rules
      |> Enum.with_index()
      |> Enum.group_by(fn {%WeightRule{start_int: s, end_int: e}, _idx} -> {s, e} end)
      |> Enum.map(fn {{start_int, end_int}, indexed_rules} ->
        ordered =
          indexed_rules
          |> Enum.sort_by(fn {_rule, idx} -> idx end)
          |> Enum.map(fn {rule, _idx} -> rule end)

        {start_int, end_int, ordered}
      end)
      |> Enum.sort_by(fn {start_int, end_int, _rules} -> {start_int, end_int} end)

    disjoint? = check_disjoint(grouped_list)
    ranges_tuple = List.to_tuple(grouped_list)

    %__MODULE__{
      ranges: ranges_tuple,
      disjoint?: disjoint?,
      substitutions: substitutions,
      rule_count: length(rules),
      range_count: tuple_size(ranges_tuple),
      substitution_count: map_size(substitutions),
      metadata: metadata
    }
  end

  @doc """
  Looks up all `%Modcheck.WeightRule{}` entries matching the given 6-digit sort code
  (string or integer). Returns `[]` if the sort code is not covered by the table.
  """
  @spec lookup(t(), String.t() | non_neg_integer()) :: [WeightRule.t()]
  def lookup(%__MODULE__{} = table, sort_code) when is_binary(sort_code) do
    lookup(table, String.to_integer(sort_code))
  end

  def lookup(%__MODULE__{ranges: ranges, disjoint?: true}, sort_code_int)
      when is_integer(sort_code_int) do
    size = tuple_size(ranges)

    if size == 0 do
      []
    else
      binary_search(ranges, sort_code_int, 0, size - 1)
    end
  end

  def lookup(%__MODULE__{ranges: ranges, disjoint?: false}, sort_code_int)
      when is_integer(sort_code_int) do
    ranges
    |> Tuple.to_list()
    |> Enum.flat_map(fn {start_int, end_int, rules} ->
      if sort_code_int >= start_int and sort_code_int <= end_int do
        rules
      else
        []
      end
    end)
  end

  @doc """
  Substitutes a 6-digit sort code using the table's `SCSUBTAB` map (Exception 5).
  Returns the original sort code unchanged if no substitution entry exists.
  """
  @spec substitute(t(), String.t()) :: String.t()
  def substitute(%__MODULE__{substitutions: substitutions}, sort_code)
      when is_binary(sort_code) do
    Map.get(substitutions, sort_code, sort_code)
  end

  @doc """
  Returns summary metadata about the default table or a given `%Modcheck.Table{}`.
  """
  @spec info(t()) :: map()
  def info(%__MODULE__{} = table \\ default()) do
    %{
      rule_count: table.rule_count,
      range_count: table.range_count,
      substitution_count: table.substitution_count,
      disjoint?: table.disjoint?,
      metadata: table.metadata
    }
  end

  @doc """
  Returns the path to the bundled `priv/vocalink/` directory.
  """
  @spec bundled_dir() :: String.t()
  def bundled_dir do
    Application.app_dir(:modcheck, "priv/vocalink")
  end

  # Private helpers

  defp load_default do
    valacdos_path = Application.get_env(:modcheck, :valacdos_path)
    scsubtab_path = Application.get_env(:modcheck, :scsubtab_path)

    metadata =
      if is_nil(valacdos_path) and is_nil(scsubtab_path) do
        load_bundled_metadata()
      else
        %{}
      end

    opts =
      [metadata: metadata]
      |> maybe_put(:valacdos_path, valacdos_path)
      |> maybe_put(:scsubtab_path, scsubtab_path)

    load(opts)
  end

  defp load_bundled_metadata do
    path = Path.join(bundled_dir(), "metadata.exs")

    if File.exists?(path) do
      {meta, _} = Code.eval_file(path)
      meta
    else
      %{}
    end
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)

  defp resolve_source(opts, :valacdos) do
    case Keyword.fetch(opts, :valacdos_content) do
      {:ok, content} ->
        {:ok, content, :in_memory}

      :error ->
        path = Keyword.get(opts, :valacdos_path, Path.join(bundled_dir(), "valacdos.txt"))
        read_file(path, :valacdos)
    end
  end

  defp resolve_source(opts, :scsubtab) do
    case Keyword.fetch(opts, :scsubtab_content) do
      {:ok, content} ->
        {:ok, content, :in_memory}

      :error ->
        path = Keyword.get(opts, :scsubtab_path, Path.join(bundled_dir(), "scsubtab.txt"))
        read_file(path, :scsubtab)
    end
  end

  defp read_file(path, field) do
    case File.read(path) do
      {:ok, content} ->
        {:ok, content, path}

      {:error, reason} ->
        {:error,
         Error.new(
           :file_read_error,
           "failed to read #{field} file #{inspect(path)}: #{:file.format_error(reason)}",
           field: field,
           value: path
         )}
    end
  end

  defp check_disjoint([]), do: true
  defp check_disjoint([_single]), do: true

  defp check_disjoint([{_s1, e1, _}, {s2, e2, _} | rest]) do
    if e1 < s2 do
      check_disjoint([{s2, e2, []} | rest])
    else
      false
    end
  end

  defp binary_search(_ranges, _target, low, high) when low > high, do: []

  defp binary_search(ranges, target, low, high) do
    mid = div(low + high, 2)
    {start_int, end_int, rules} = elem(ranges, mid)

    cond do
      target < start_int -> binary_search(ranges, target, low, mid - 1)
      target > end_int -> binary_search(ranges, target, mid + 1, high)
      true -> rules
    end
  end
end
