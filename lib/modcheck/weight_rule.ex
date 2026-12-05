defmodule Modcheck.WeightRule do
  @moduledoc """
  A single row from the Vocalink modulus weight table (`VALACDOS.txt`).
  """

  @type algorithm :: :mod10 | :mod11 | :dblal
  @type exception_code :: 1..14 | nil

  @type t :: %__MODULE__{
          start_sort_code: String.t(),
          end_sort_code: String.t(),
          start_int: non_neg_integer(),
          end_int: non_neg_integer(),
          algorithm: algorithm(),
          weights: [integer()],
          exception: exception_code()
        }

  @enforce_keys [
    :start_sort_code,
    :end_sort_code,
    :start_int,
    :end_int,
    :algorithm,
    :weights
  ]
  defstruct [
    :start_sort_code,
    :end_sort_code,
    :start_int,
    :end_int,
    :algorithm,
    :weights,
    exception: nil
  ]
end
