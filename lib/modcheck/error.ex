defmodule Modcheck.Error do
  @moduledoc """
  Exception and error struct returned by `Modcheck` functions.
  """

  @type reason ::
          :invalid_sort_code
          | :invalid_account_number
          | :ambiguous_account_number
          | :modulus_check_failed
          | :invalid_table_format
          | :file_read_error

  @type t :: %__MODULE__{
          reason: reason(),
          message: String.t(),
          field: :sort_code | :account_number | :valacdos | :scsubtab | nil,
          value: term()
        }

  defexception [:reason, :message, :field, :value]

  @doc """
  Builds a new `%Modcheck.Error{}` struct.
  """
  @spec new(reason(), String.t(), keyword()) :: t()
  def new(reason, message, opts \\ []) when is_atom(reason) and is_binary(message) do
    %__MODULE__{
      reason: reason,
      message: message,
      field: Keyword.get(opts, :field),
      value: Keyword.get(opts, :value)
    }
  end
end
