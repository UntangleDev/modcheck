defmodule Mix.Tasks.Modcheck.Update do
  @shortdoc "Downloads and validates the latest Vocalink modulus checking tables"
  @moduledoc """
  Downloads the latest official Vocalink `VALACDOS.txt` and `SCSUBTAB.txt` data
  files from https://www.vocalink.com/tools/modulus-checking/, validates them
  against `Modcheck.Parser` and `Modcheck.Table`, and writes them to disk.

  ## Usage

      mix modcheck.update
      mix modcheck.update --dry-run
      mix modcheck.update --dir priv/vocalink

  ## Options

    * `--dir PATH` - target directory for `valacdos.txt`, `scsubtab.txt`, and
      `metadata.exs` (defaults to `"priv/vocalink"`).
    * `--dry-run` - download and validate the remote files without modifying disk.
  """

  use Mix.Task

  @compile {:no_warn_undefined, [:httpc, :public_key]}
  @dialyzer {:nowarn_function, http_get: 1}

  alias Modcheck.Table

  @vocalink_base_url "https://www.vocalink.com"
  @vocalink_page_url "#{@vocalink_base_url}/tools/modulus-checking/"

  @impl Mix.Task
  def run(args) do
    {opts, _, invalid} =
      OptionParser.parse(args,
        strict: [dir: :string, dry_run: :boolean]
      )

    if invalid != [] do
      Mix.raise("Invalid options: #{inspect(invalid)}")
    end

    dir = Keyword.get(opts, :dir, "priv/vocalink")
    dry_run? = Keyword.get(opts, :dry_run, false)

    ensure_http_started()

    Mix.shell().info("Fetching Vocalink modulus checking page...")

    with {:ok, html} <- http_get(@vocalink_page_url),
         {:ok, links} <- extract_links(html),
         {:ok, valacdos_body} <- fetch_asset(links.valacdos, "VALACDOS.txt"),
         {:ok, scsubtab_body} <- fetch_asset(links.scsubtab, "SCSUBTAB.txt"),
         {:ok, new_table} <-
           Table.load(valacdos_content: valacdos_body, scsubtab_content: scsubtab_body) do
      current_info = Table.info()

      Mix.shell().info("""
      Validated Vocalink tables successfully:
        Spec version:  #{links.spec_version || "unknown"}
        Weight rules:  #{current_info.rule_count} -> #{new_table.rule_count}
        Unique ranges: #{current_info.range_count} -> #{new_table.range_count}
        Substitutions: #{current_info.substitution_count} -> #{new_table.substitution_count}
      """)

      if dry_run? do
        Mix.shell().info("Dry run enabled; no files were written.")
      else
        write_files(dir, valacdos_body, scsubtab_body, links.spec_version)
        Mix.shell().info("Updated Vocalink tables in #{dir}.")
      end
    else
      {:error, reason} ->
        Mix.raise("Failed to update Vocalink tables: #{format_error(reason)}")
    end
  end

  defp ensure_http_started do
    Mix.ensure_application!(:inets)
    Mix.ensure_application!(:ssl)
    Mix.ensure_application!(:public_key)
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)
  end

  defp fetch_asset(path, label) do
    url =
      if String.starts_with?(path, "http") do
        path
      else
        @vocalink_base_url <> path
      end

    Mix.shell().info("Downloading #{label} from #{url}...")
    http_get(url)
  end

  defp http_get(url) do
    ssl_opts = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 3,
      customize_hostname_check: [
        match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
      ]
    ]

    headers = [{~c"user-agent", ~c"modcheck-elixir-updater"}]

    case :httpc.request(
           :get,
           {String.to_charlist(url), headers},
           [ssl: ssl_opts, timeout: 15_000],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _resp_headers, body}} ->
        {:ok, body}

      {:ok, {{_, status, reason}, _resp_headers, _body}} ->
        {:error, "HTTP #{status} #{reason} for #{url}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc false
  @spec extract_links(String.t()) ::
          {:ok, %{valacdos: String.t(), scsubtab: String.t(), spec_version: String.t() | nil}}
          | {:error, String.t()}
  def extract_links(html) when is_binary(html) do
    valacdos = find_href(html, ~r/href="([^"]*valacdos\.txt)"/i)
    scsubtab = find_href(html, ~r/href="([^"]*scsubtab\.txt)"/i)
    spec_version = extract_spec_version(html)

    cond do
      is_nil(valacdos) -> {:error, "could not locate valacdos.txt link on Vocalink page"}
      is_nil(scsubtab) -> {:error, "could not locate scsubtab.txt link on Vocalink page"}
      true -> {:ok, %{valacdos: valacdos, scsubtab: scsubtab, spec_version: spec_version}}
    end
  end

  defp find_href(html, regex) do
    case Regex.run(regex, html) do
      [_, href] -> href
      _ -> nil
    end
  end

  defp extract_spec_version(html) do
    case Regex.run(~r/uk-modulus-checking-v(\d)(\d{2})\.pdf/i, html) do
      [_, major, minor] -> "#{major}.#{minor}"
      _ -> nil
    end
  end

  defp write_files(dir, valacdos_body, scsubtab_body, spec_version) do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "valacdos.txt"), valacdos_body)
    File.write!(Path.join(dir, "scsubtab.txt"), scsubtab_body)

    today = Date.utc_today() |> Date.to_iso8601()

    metadata = """
    %{
      spec_version: #{inspect(spec_version || "unknown")},
      updated_at: #{inspect(today)},
      source_url: #{inspect(@vocalink_page_url)}
    }
    """

    File.write!(Path.join(dir, "metadata.exs"), metadata)
  end

  defp format_error(%{message: msg}), do: msg
  defp format_error(msg) when is_binary(msg), do: msg
  defp format_error(other), do: inspect(other)
end
