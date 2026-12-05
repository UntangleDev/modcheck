defmodule Modcheck do
  @moduledoc """
  Production-grade UK bank account modulus checking implementing the official
  Vocalink (Pay.UK) specification (*Validating Account Numbers – UK Modulus Checking*, v9.20).

  Modulus checking verifies whether a UK sorting code and bank account number are
  mathematically consistent before submitting Bacs Direct Credit, Direct Debit,
  or Faster Payments instructions.

  > #### Important Note from Vocalink {: .info}
  > A passing modulus check means the account number is a *possible* account number
  > for the sorting code, not that the account currently exists or is active.
  > Similarly, sorting codes absent from `VALACDOS.txt` cannot be modulus checked
  > and are presumed valid (`valid?: true, checked?: false`) per Section 2.2.1.

  ## Quick Start

      iex> Modcheck.valid?("08-99-99", "66374958")
      true

      iex> Modcheck.valid?("08-99-99", "66374959")
      false

      iex> Modcheck.validate("107999", "88837491")
      :ok

      iex> {:ok, result} = Modcheck.check("18-00-02", "00000190")
      iex> result.valid?
      true
      iex> result.reason
      :passed
      iex> length(result.checks)
      2

  ## Options

  `valid?/3`, `validate/3`, `validate!/3`, `check/3`, and `check!/3` accept:

    * `:normalise` (`boolean()`, default: `true`) - applies Vocalink Section 2.1.2
      nonstandard account number normalisation (6-, 7-, 9-, and 10-digit accounts).
      Set to `false` to accept only strict 8-digit account numbers.
    * `:strip_formatting` (`boolean()`, default: `true`) - strips ASCII spaces,
      tabs, and hyphens before validation. Set to `false` to require raw ASCII digits.
    * `:bank` (`:natwest | :cooperative | :leeds_building_society | :santander | nil`) -
      explicit bank hint for 9- and 10-digit nonstandard account numbers.
    * `:table` (`%Modcheck.Table{}`) - custom compiled table instead of the cached
      default `:persistent_term` table.
  """

  alias Modcheck.{Engine, Error, Normaliser, Result, Table}

  @type option ::
          Normaliser.option()
          | {:table, Table.t()}

  @doc """
  Returns `true` if the sort code and account number pass Vocalink modulus checking
  (or cannot be modulus checked per Vocalink rules), and `false` if the check fails
  or the inputs are malformed.

  ## Examples

      iex> Modcheck.valid?("20-29-59", "63748472")
      true

      iex> Modcheck.valid?("20-30-99", "66831036")
      false

      iex> Modcheck.valid?("invalid", "12345678")
      false
  """
  @spec valid?(term(), term(), [option()]) :: boolean()
  def valid?(sort_code, account_number, opts \\ []) when is_list(opts) do
    case check(sort_code, account_number, opts) do
      {:ok, %Result{valid?: valid?}} -> valid?
      {:error, _} -> false
    end
  end

  @doc """
  Validates a sort code and account number, returning `:ok` when valid or
  `{:error, %Modcheck.Error{}}` when invalid or malformed.

  ## Examples

      iex> Modcheck.validate("089999", "66374958")
      :ok

      iex> {:error, %Modcheck.Error{reason: :modulus_check_failed}} =
      ...>   Modcheck.validate("089999", "66374959")
      iex> :matched
      :matched
  """
  @spec validate(term(), term(), [option()]) :: :ok | {:error, Error.t()}
  def validate(sort_code, account_number, opts \\ []) when is_list(opts) do
    with {:ok, %Result{} = result} <- check(sort_code, account_number, opts) do
      if result.valid? do
        :ok
      else
        {:error,
         Error.new(
           :modulus_check_failed,
           "modulus check failed for sort code #{result.sort_code} and account #{result.account_number}",
           field: :account_number,
           value: {result.sort_code, result.account_number}
         )}
      end
    end
  end

  @doc """
  Like `validate/3`, returning `:ok` on success or raising `Modcheck.Error` on failure.
  """
  @spec validate!(term(), term(), [option()]) :: :ok
  def validate!(sort_code, account_number, opts \\ []) when is_list(opts) do
    case validate(sort_code, account_number, opts) do
      :ok -> :ok
      {:error, %Error{} = error} -> raise error
    end
  end

  @doc """
  Performs a full Vocalink modulus check and returns `{:ok, %Modcheck.Result{}}`
  with normalised values, check reason, and a complete audit trail of each check
  step, or `{:error, %Modcheck.Error{}}` if input validation/normalisation fails.

  ## Examples

      iex> {:ok, result} = Modcheck.check("08-99-99", "66374958")
      iex> {result.valid?, result.checked?, result.reason}
      {true, true, :passed}
  """
  @spec check(term(), term(), [option()]) :: {:ok, Result.t()} | {:error, Error.t()}
  def check(sort_code, account_number, opts \\ []) when is_list(opts) do
    table = Keyword.get(opts, :table) || Table.default()
    normaliser_opts = Keyword.take(opts, [:normalise, :strip_formatting, :bank])

    with {:ok, {norm_sc, norm_acct}} <-
           Normaliser.normalise(sort_code, account_number, normaliser_opts) do
      result = Engine.evaluate(norm_sc, norm_acct, sort_code, account_number, table)
      {:ok, result}
    end
  end

  @doc """
  Like `check/3`, returning `%Modcheck.Result{}` or raising `Modcheck.Error` on
  invalid input.
  """
  @spec check!(term(), term(), [option()]) :: Result.t()
  def check!(sort_code, account_number, opts \\ []) when is_list(opts) do
    case check(sort_code, account_number, opts) do
      {:ok, result} -> result
      {:error, %Error{} = error} -> raise error
    end
  end

  @doc """
  Validates and normalises a sort code and account number according to Vocalink
  Section 2.1.2 without performing modulus checking.

  See `Modcheck.Normaliser.normalise/3` for details and options.
  """
  @spec normalise(term(), term(), [Normaliser.option()]) ::
          {:ok, {String.t(), String.t()}} | {:error, Error.t()}
  defdelegate normalise(sort_code, account_number, opts \\ []), to: Normaliser

  @doc """
  Returns metadata and statistics for the currently loaded default Vocalink table.
  """
  @spec table_info() :: map()
  defdelegate table_info(), to: Table, as: :info

  @doc """
  Reloads the default Vocalink table in `:persistent_term` from application config
  or bundled files.
  """
  @spec reload_tables() :: {:ok, Table.t()} | {:error, Error.t()}
  defdelegate reload_tables(), to: Table, as: :reload

  @doc """
  Loads a Vocalink table from the provided options and atomically replaces the
  cached default table in `:persistent_term`.
  """
  @spec reload_tables(keyword()) :: {:ok, Table.t()} | {:error, Error.t()}
  defdelegate reload_tables(opts), to: Table, as: :reload
end
