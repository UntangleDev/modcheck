defmodule Modcheck.CheckDetail do
  @moduledoc """
  Audit details for a single modulus check step executed during validation.
  """

  alias Modcheck.WeightRule

  @type status :: :passed | :failed | :skipped

  @type t :: %__MODULE__{
          algorithm: WeightRule.algorithm(),
          exception: WeightRule.exception_code(),
          status: status(),
          effective_sort_code: String.t(),
          effective_account_number: String.t(),
          weights: [integer()],
          total: integer() | nil,
          remainder: non_neg_integer() | nil,
          note: String.t() | nil
        }

  @enforce_keys [
    :algorithm,
    :status,
    :effective_sort_code,
    :effective_account_number,
    :weights
  ]
  defstruct [
    :algorithm,
    :exception,
    :status,
    :effective_sort_code,
    :effective_account_number,
    :weights,
    :total,
    :remainder,
    :note
  ]
end
