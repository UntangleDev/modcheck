defmodule Modcheck.Result do
  @moduledoc """
  Structured outcome of a UK bank account modulus check.

  ## Fields

    * `:valid?` - `true` when the account passes modulus checking or when Vocalink's
      specification states the account cannot be modulus checked and should be presumed valid
      (sort code not in `VALACDOS.txt`, or Exception 6 foreign currency account).
    * `:checked?` - `true` when at least one modulus calculation was performed, `false` when
      no modulus check applies (`:no_modulus_check` or `:foreign_currency_account`).
    * `:reason` - one of `:passed`, `:failed`, `:no_modulus_check`, or
      `:foreign_currency_account`.
    * `:sort_code` - normalised 6-digit sort code used for lookup.
    * `:account_number` - normalised 8-digit account number used for validation.
    * `:original_sort_code` - raw sort code supplied by the caller.
    * `:original_account_number` - raw account number supplied by the caller.
    * `:checks` - ordered list of `%Modcheck.CheckDetail{}` structs describing each check step.
  """

  alias Modcheck.CheckDetail

  @type reason :: :passed | :failed | :no_modulus_check | :foreign_currency_account

  @type t :: %__MODULE__{
          valid?: boolean(),
          checked?: boolean(),
          reason: reason(),
          sort_code: String.t(),
          account_number: String.t(),
          original_sort_code: String.t(),
          original_account_number: String.t(),
          checks: [CheckDetail.t()]
        }

  @enforce_keys [
    :valid?,
    :checked?,
    :reason,
    :sort_code,
    :account_number,
    :original_sort_code,
    :original_account_number
  ]
  defstruct [
    :valid?,
    :checked?,
    :reason,
    :sort_code,
    :account_number,
    :original_sort_code,
    :original_account_number,
    checks: []
  ]
end
