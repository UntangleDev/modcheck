defmodule Modcheck.Normaliser do
  @moduledoc """
  Input validation and nonstandard account number normalisation according to
  Section 2.1.2 of the Vocalink UK Modulus Checking specification (v9.20).

  ## Nonstandard Account Number Rules (Section 2.1.2)

    * **6-digit account numbers** (general): prefixed with `"00"` (`123456` → `00123456`)
    * **7-digit account numbers** (general): prefixed with `"0"` (`1234567` → `01234567`)
    * **8-digit account numbers** (standard): used as-is
    * **9-digit account numbers** (Santander, formerly Alliance & Leicester):
      the last digit of the sort code is replaced with the first digit of the account
      number, and the last 8 digits of the account number are used
      (`nn-nn-nn` / `123456789` → `nn-nn-n1` / `23456789`)
    * **10-digit account numbers**:
      * **National Westminster Bank plc** (`:natwest`): last 8 digits only
        (`0123456789` or `01-23456789` → `23456789`)
      * **Co-Operative Bank plc** (`:cooperative`): first 8 digits only
        (`1234567890` → `12345678`)
      * **Leeds Building Society** (`:leeds_building_society`): first 8 digits only
        (`1234567890` → `12345678`)
  """

  alias Modcheck.Error

  @type bank :: :natwest | :cooperative | :leeds_building_society | :santander

  @type option ::
          {:normalise, boolean()}
          | {:strip_formatting, boolean()}
          | {:bank, bank() | nil}

  @santander_prefixes MapSet.new(["09", "72", "89"])
  @cooperative_prefixes MapSet.new(["08"])
  @natwest_ranges [{10_004, 16_715}, {500_000, 560_070}, {600_000, 608_028}]

  @max_sort_code_digits 6
  @max_account_number_digits 10
  @max_sort_code_bytes 32
  @max_account_number_bytes 64
  @max_inspect_bytes 64

  @doc """
  Validates and normalises a sort code and account number into `{sort_code_6, account_number_8}`.

  ## Options

    * `:normalise` - when `true` (default), applies Vocalink Section 2.1.2 nonstandard
      account number normalisation (6-, 7-, 9-, and 10-digit account numbers). When `false`,
      only exact 8-digit account numbers are accepted.
    * `:strip_formatting` - when `true` (default), strips ASCII spaces, tabs, and hyphens
      before validation (bounded to #{@max_sort_code_bytes} bytes for sort codes and
      #{@max_account_number_bytes} bytes for account numbers). When `false`, inputs must
      contain only ASCII digits `0-9` (bounded to #{@max_sort_code_digits} bytes for sort
      codes and #{@max_account_number_digits} bytes for account numbers).
    * `:bank` - optional institution hint (`:natwest`, `:cooperative`,
      `:leeds_building_society`, `:santander`) for 9- and 10-digit nonstandard account
      numbers. When omitted, well-known sort-code prefixes and NatWest's `XX-XXXXXXXX`
      hyphenation format are inferred automatically; ambiguous 9- or 10-digit numbers
      return `{:error, %Modcheck.Error{reason: :ambiguous_account_number}}`.
  """
  @spec normalise(term(), term(), [option()]) ::
          {:ok, {String.t(), String.t()}} | {:error, Error.t()}
  def normalise(sort_code, account_number, opts \\ []) when is_list(opts) do
    strip? = Keyword.get(opts, :strip_formatting, true)
    normalise? = Keyword.get(opts, :normalise, true)
    bank = Keyword.get(opts, :bank)

    with {:ok, clean_sc} <- clean_sort_code(sort_code, strip?),
         {:ok, clean_acct} <- clean_account_number(account_number, strip?) do
      apply_length_rules(clean_sc, clean_acct, account_number, normalise?, bank)
    end
  end

  defp clean_sort_code(sc, strip?) when is_binary(sc) do
    max_bytes = if strip?, do: @max_sort_code_bytes, else: @max_sort_code_digits

    cond do
      byte_size(sc) > max_bytes ->
        {:error,
         Error.new(
           :invalid_sort_code,
           "invalid sort code #{safe_inspect(sc)}: exceeds maximum input length of " <>
             "#{max_bytes} bytes (must be exactly 6 ASCII digits)",
           field: :sort_code,
           value: sc
         )}

      not strip? and byte_size(sc) != @max_sort_code_digits ->
        {:error,
         Error.new(
           :invalid_sort_code,
           "invalid sort code #{safe_inspect(sc)}: must be exactly 6 ASCII digits",
           field: :sort_code,
           value: sc
         )}

      true ->
        case strip_and_validate_digits(sc, strip?, @max_sort_code_digits) do
          {:ok, digits} when byte_size(digits) == @max_sort_code_digits ->
            {:ok, digits}

          _ ->
            {:error,
             Error.new(
               :invalid_sort_code,
               "invalid sort code #{safe_inspect(sc)}: must be exactly 6 ASCII digits",
               field: :sort_code,
               value: sc
             )}
        end
    end
  end

  defp clean_sort_code(sc, _strip?) do
    {:error,
     Error.new(
       :invalid_sort_code,
       "invalid sort code #{safe_inspect(sc)}: expected a string",
       field: :sort_code,
       value: sc
     )}
  end

  defp clean_account_number(acct, strip?) when is_binary(acct) do
    max_bytes = if strip?, do: @max_account_number_bytes, else: @max_account_number_digits

    if byte_size(acct) > max_bytes do
      {:error,
       Error.new(
         :invalid_account_number,
         "invalid account number #{safe_inspect(acct)}: exceeds maximum input length of " <>
           "#{max_bytes} bytes (expected 6 to 10 digits)",
         field: :account_number,
         value: acct
       )}
    else
      case strip_and_validate_digits(acct, strip?, @max_account_number_digits) do
        {:ok, digits} when byte_size(digits) > 0 ->
          {:ok, digits}

        {:error, :too_many_digits} ->
          {:error,
           Error.new(
             :invalid_account_number,
             "invalid account number #{safe_inspect(acct)}: exceeds maximum of " <>
               "#{@max_account_number_digits} digits (expected 6 to 10 digits)",
             field: :account_number,
             value: acct
           )}

        _ ->
          {:error,
           Error.new(
             :invalid_account_number,
             "invalid account number #{safe_inspect(acct)}: must contain only ASCII digits",
             field: :account_number,
             value: acct
           )}
      end
    end
  end

  defp clean_account_number(acct, _strip?) do
    {:error,
     Error.new(
       :invalid_account_number,
       "invalid account number #{safe_inspect(acct)}: expected a string",
       field: :account_number,
       value: acct
     )}
  end

  defp strip_and_validate_digits(binary, strip?, max_digits) do
    do_strip(binary, strip?, max_digits, [])
  end

  defp do_strip(<<>>, _strip?, _remaining, acc) do
    {:ok, acc |> Enum.reverse() |> IO.iodata_to_binary()}
  end

  defp do_strip(<<ch, rest::binary>>, strip?, remaining, acc)
       when ch in ?0..?9 and remaining > 0 do
    do_strip(rest, strip?, remaining - 1, [ch | acc])
  end

  defp do_strip(<<ch, _rest::binary>>, _strip?, 0, _acc) when ch in ?0..?9 do
    {:error, :too_many_digits}
  end

  defp do_strip(<<ch, rest::binary>>, true, remaining, acc) when ch in [?\s, ?-, ?\t] do
    do_strip(rest, true, remaining, acc)
  end

  defp do_strip(_binary, _strip?, _remaining, _acc), do: {:error, :invalid_char}

  defp safe_inspect(value) when is_binary(value) and byte_size(value) > @max_inspect_bytes do
    prefix = binary_part(value, 0, @max_inspect_bytes)

    "#{inspect(prefix, printable_limit: @max_inspect_bytes, limit: 16)}... " <>
      "(#{byte_size(value)} bytes)"
  end

  defp safe_inspect(value) do
    inspect(value, printable_limit: @max_inspect_bytes, limit: 16)
  end

  defp apply_length_rules(sc, acct, _raw_acct, _normalise?, _bank) when byte_size(acct) == 8 do
    {:ok, {sc, acct}}
  end

  defp apply_length_rules(_sc, acct, raw_acct, false, _bank) do
    {:error,
     Error.new(
       :invalid_account_number,
       "invalid account number #{inspect(raw_acct)}: expected 8 digits (got #{byte_size(acct)}; " <>
         "pass normalise: true to allow nonstandard lengths)",
       field: :account_number,
       value: raw_acct
     )}
  end

  defp apply_length_rules(sc, acct, _raw_acct, true, _bank) when byte_size(acct) == 7 do
    {:ok, {sc, "0" <> acct}}
  end

  defp apply_length_rules(sc, acct, _raw_acct, true, _bank) when byte_size(acct) == 6 do
    {:ok, {sc, "00" <> acct}}
  end

  defp apply_length_rules(sc, acct, raw_acct, true, bank) when byte_size(acct) == 9 do
    if bank == :santander or (is_nil(bank) and santander_sort_code?(sc)) do
      <<sc_prefix::binary-size(5), _::binary-size(1)>> = sc
      <<first_digit::binary-size(1), last_eight::binary-size(8)>> = acct
      {:ok, {sc_prefix <> first_digit, last_eight}}
    else
      {:error,
       Error.new(
         :ambiguous_account_number,
         "9-digit account number #{inspect(raw_acct)} is only standardised for Santander " <>
           "(pass bank: :santander to apply Santander 9-digit normalisation)",
         field: :account_number,
         value: raw_acct
       )}
    end
  end

  defp apply_length_rules(sc, acct, raw_acct, true, bank) when byte_size(acct) == 10 do
    case resolve_ten_digit_bank(bank, sc, raw_acct) do
      {:ok, :natwest} ->
        {:ok, {sc, binary_part(acct, 2, 8)}}

      {:ok, bank_id} when bank_id in [:cooperative, :leeds_building_society] ->
        {:ok, {sc, binary_part(acct, 0, 8)}}

      :ambiguous ->
        {:error,
         Error.new(
           :ambiguous_account_number,
           "10-digit account number #{inspect(raw_acct)} requires a bank hint " <>
             "(pass bank: :natwest, :cooperative, or :leeds_building_society)",
           field: :account_number,
           value: raw_acct
         )}
    end
  end

  defp apply_length_rules(_sc, acct, raw_acct, true, _bank) do
    {:error,
     Error.new(
       :invalid_account_number,
       "invalid account number #{inspect(raw_acct)}: length #{byte_size(acct)} is not " <>
         "supported (expected 6 to 10 digits)",
       field: :account_number,
       value: raw_acct
     )}
  end

  defp resolve_ten_digit_bank(:natwest, _sc, _raw_acct), do: {:ok, :natwest}
  defp resolve_ten_digit_bank(:cooperative, _sc, _raw_acct), do: {:ok, :cooperative}

  defp resolve_ten_digit_bank(:leeds_building_society, _sc, _raw_acct),
    do: {:ok, :leeds_building_society}

  defp resolve_ten_digit_bank(nil, sc, raw_acct) do
    cond do
      natwest_hyphenated?(raw_acct) or natwest_sort_code?(sc) -> {:ok, :natwest}
      cooperative_sort_code?(sc) -> {:ok, :cooperative}
      true -> :ambiguous
    end
  end

  defp resolve_ten_digit_bank(_other, _sc, _raw_acct), do: :ambiguous

  defp santander_sort_code?(<<prefix::binary-size(2), _::binary>>) do
    MapSet.member?(@santander_prefixes, prefix)
  end

  defp cooperative_sort_code?(<<prefix::binary-size(2), _::binary>>) do
    MapSet.member?(@cooperative_prefixes, prefix)
  end

  defp natwest_sort_code?(sc) do
    sc_int = String.to_integer(sc)
    Enum.any?(@natwest_ranges, fn {start_i, end_i} -> sc_int >= start_i and sc_int <= end_i end)
  end

  # Section 2.1.2 explicitly notes NatWest 10-digit accounts may have a hyphen
  # between the 2nd and 3rd digits (e.g. "01-23456789").
  defp natwest_hyphenated?(raw_acct) when is_binary(raw_acct) do
    case String.trim(raw_acct) do
      <<d1, d2, ?-, rest::binary-size(8)>>
      when d1 in ?0..?9 and d2 in ?0..?9 ->
        all_ascii_digits?(rest)

      _ ->
        false
    end
  end

  defp all_ascii_digits?(<<>>), do: true
  defp all_ascii_digits?(<<ch, rest::binary>>) when ch in ?0..?9, do: all_ascii_digits?(rest)
  defp all_ascii_digits?(_), do: false
end
