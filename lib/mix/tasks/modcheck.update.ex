defmodule Mix.Tasks.Modcheck.Update do
  @shortdoc "Downloads and validates the latest Vocalink modulus checking tables"
  @moduledoc """
  Downloads the latest official Vocalink `VALACDOS.txt` and `SCSUBTAB.txt` data
  files from https://www.vocalink.com/tools/modulus-checking/, validates them
  against `Modcheck.Parser` and `Modcheck.Table` (requiring at least one parsed
  weight rule), and writes them to disk.

  All downloads and HTTP redirects are restricted to explicitly approved Vocalink
  HTTPS origins (`https://www.vocalink.com`).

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
  @dialyzer {:nowarn_function, httpc_get: 1}

  alias Modcheck.Table

  @vocalink_base_url "https://www.vocalink.com"
  @vocalink_page_url "#{@vocalink_base_url}/tools/modulus-checking/"
  @approved_origins MapSet.new([{"https", "www.vocalink.com", 443}])
  @redirect_statuses [301, 302, 303, 307, 308]
  @max_redirects 5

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

    case update(dir: dir, dry_run: dry_run?) do
      {:ok, _table} ->
        :ok

      {:error, reason} ->
        Mix.raise("Failed to update Vocalink tables: #{format_error(reason)}")
    end
  end

  @doc false
  @spec update(keyword()) :: {:ok, Table.t()} | {:error, term()}
  def update(opts \\ []) when is_list(opts) do
    dir = Keyword.get(opts, :dir, "priv/vocalink")
    dry_run? = Keyword.get(opts, :dry_run, false)
    requester = Keyword.get(opts, :requester, &httpc_get/1)
    page_url = Keyword.get(opts, :page_url, @vocalink_page_url)
    approved_origins = Keyword.get(opts, :approved_origins, @approved_origins)

    Mix.shell().info("Fetching Vocalink modulus checking page...")

    with {:ok, html} <- http_get(page_url, requester, approved_origins),
         {:ok, links} <- extract_links(html),
         {:ok, valacdos_body} <-
           fetch_asset(links.valacdos, "VALACDOS.txt", page_url, requester, approved_origins),
         {:ok, scsubtab_body} <-
           fetch_asset(links.scsubtab, "SCSUBTAB.txt", page_url, requester, approved_origins),
         {:ok, new_table} <-
           Table.load(valacdos_content: valacdos_body, scsubtab_content: scsubtab_body),
         {:ok, new_table} <- validate_table(new_table) do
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

      {:ok, new_table}
    end
  end

  @doc false
  @spec resolve_and_validate_url(String.t(), String.t(), MapSet.t()) ::
          {:ok, String.t()} | {:error, String.t()}
  def resolve_and_validate_url(
        reference,
        base_url \\ @vocalink_page_url,
        approved_origins \\ @approved_origins
      )

  def resolve_and_validate_url(reference, base_url, approved_origins)
      when is_binary(reference) and is_binary(base_url) do
    trimmed_ref = String.trim(reference)

    with :ok <- check_raw_url(trimmed_ref),
         :ok <- check_raw_url(base_url),
         {:ok, base_uri} <- parse_absolute_uri(base_url, "base URL"),
         {:ok, ref_uri} <- parse_uri(trimmed_ref, "URL"),
         resolved = URI.merge(base_uri, ref_uri),
         {:ok, canonical_uri} <- validate_origin(resolved, approved_origins) do
      {:ok, URI.to_string(canonical_uri)}
    end
  end

  def resolve_and_validate_url(reference, _base_url, _approved_origins) do
    {:error, "invalid URL #{inspect(reference)}: expected a string"}
  end

  @doc false
  @spec validate_table(Table.t()) :: {:ok, Table.t()} | {:error, String.t()}
  def validate_table(%Table{rule_count: 0}) do
    {:error, "downloaded VALACDOS.txt contains zero weight rules; refusing to accept empty table"}
  end

  def validate_table(%Table{rule_count: count} = table) when count > 0 do
    {:ok, table}
  end

  defp ensure_http_started do
    Mix.ensure_application!(:inets)
    Mix.ensure_application!(:ssl)
    Mix.ensure_application!(:public_key)
    {:ok, _} = Application.ensure_all_started(:inets)
    {:ok, _} = Application.ensure_all_started(:ssl)
  end

  defp fetch_asset(path, label, page_url, requester, approved_origins) do
    case resolve_and_validate_url(path, page_url, approved_origins) do
      {:ok, url} ->
        Mix.shell().info("Downloading #{label} from #{url}...")
        http_get(url, requester, approved_origins)

      {:error, reason} ->
        {:error, "rejected #{label} URL #{inspect(path)}: #{reason}"}
    end
  end

  defp http_get(url, requester, approved_origins) do
    with {:ok, validated_url} <- resolve_and_validate_url(url, url, approved_origins) do
      do_http_get(validated_url, requester, approved_origins, @max_redirects)
    end
  end

  defp do_http_get(url, requester, approved_origins, redirects_left) do
    case requester.(url) do
      {:ok, {200, _reason, _resp_headers, body}} ->
        {:ok, body}

      {:ok, {status, _reason, resp_headers, _body}} when status in @redirect_statuses ->
        follow_redirect(url, status, resp_headers, requester, approved_origins, redirects_left)

      {:ok, {status, reason, _resp_headers, _body}} ->
        {:error, "HTTP #{status} #{reason} for #{url}"}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp follow_redirect(url, status, _headers, _requester, _approved_origins, 0) do
    {:error,
     "too many redirects (HTTP #{status}; maximum #{@max_redirects}) while fetching #{url}"}
  end

  defp follow_redirect(url, status, headers, requester, approved_origins, redirects_left) do
    with {:ok, location} <- fetch_location_header(headers, url, status),
         {:ok, next_url} <- resolve_redirect_url(location, url, approved_origins) do
      do_http_get(next_url, requester, approved_origins, redirects_left - 1)
    end
  end

  defp fetch_location_header(headers, url, status) when is_list(headers) do
    locations =
      for {key, value} <- headers,
          key |> to_string() |> String.downcase() == "location" do
        to_string(value)
      end

    case locations do
      [location] ->
        {:ok, location}

      [] ->
        {:error, "HTTP #{status} redirect from #{url} missing Location header"}

      _multiple ->
        {:error, "HTTP #{status} redirect from #{url} contained multiple Location headers"}
    end
  end

  defp resolve_redirect_url(location, current_url, approved_origins) do
    case resolve_and_validate_url(location, current_url, approved_origins) do
      {:ok, next_url} ->
        {:ok, next_url}

      {:error, reason} ->
        {:error, "rejected redirect from #{current_url} to #{inspect(location)}: #{reason}"}
    end
  end

  defp check_raw_url("") do
    {:error, "URL cannot be empty"}
  end

  defp check_raw_url(url) do
    if String.contains?(url, "\\") or has_control_char?(url) do
      {:error, "URL contains disallowed characters"}
    else
      :ok
    end
  end

  defp has_control_char?(<<>>), do: false
  defp has_control_char?(<<ch, _rest::binary>>) when ch < 0x20 or ch == 0x7F, do: true
  defp has_control_char?(<<_ch, rest::binary>>), do: has_control_char?(rest)

  defp parse_absolute_uri(raw, label) do
    case parse_uri(raw, label) do
      {:ok, %URI{scheme: scheme, host: host} = uri}
      when is_binary(scheme) and is_binary(host) and host != "" ->
        {:ok, uri}

      {:ok, _uri} ->
        {:error, "#{label} must be an absolute URI with scheme and host"}

      {:error, _} = error ->
        error
    end
  end

  defp parse_uri(raw, label) do
    case URI.new(raw) do
      {:ok, uri} -> {:ok, uri}
      {:error, part} -> {:error, "malformed #{label} near #{inspect(part)}"}
    end
  end

  defp validate_origin(%URI{userinfo: userinfo}, _approved_origins) when not is_nil(userinfo) do
    {:error, "URL userinfo is not permitted"}
  end

  defp validate_origin(%URI{scheme: scheme, host: host, port: port} = uri, approved_origins)
       when is_binary(scheme) and is_binary(host) and host != "" do
    norm_scheme = String.downcase(scheme)
    norm_host = String.downcase(host)
    norm_port = port || URI.default_port(norm_scheme)

    cond do
      norm_scheme != "https" ->
        {:error, "download destination must use HTTPS (got #{inspect(norm_scheme)})"}

      not MapSet.member?(approved_origins, {norm_scheme, norm_host, norm_port}) ->
        {:error,
         "origin #{format_origin(norm_scheme, norm_host, norm_port)} is not in approved origins"}

      true ->
        {:ok, %{uri | scheme: norm_scheme, host: norm_host, port: norm_port, fragment: nil}}
    end
  end

  defp validate_origin(_uri, _approved_origins) do
    {:error, "download destination must include an HTTPS scheme and host"}
  end

  defp format_origin("https", host, 443), do: "https://#{host}"
  defp format_origin(scheme, host, port), do: "#{scheme}://#{host}:#{port}"

  defp httpc_get(url) do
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
           [ssl: ssl_opts, timeout: 15_000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_, status, reason}, resp_headers, body}} ->
        {:ok, {status, to_string(reason), resp_headers, body}}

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
