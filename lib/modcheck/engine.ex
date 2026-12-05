defmodule Modcheck.Engine do
  @moduledoc """
  Core Vocalink UK modulus checking engine implementing `MOD10`, `MOD11`, `DBLAL`,
  and all 14 Vocalink exceptions (v9.20).
  """

  alias Modcheck.{CheckDetail, Result, Table, WeightRule}

  @exception_2_weights_a_nonzero [0, 0, 1, 2, 5, 3, 6, 4, 8, 7, 10, 9, 3, 1]
  @exception_2_weights_a_nonzero_g_nine [0, 0, 0, 0, 0, 0, 0, 0, 8, 7, 10, 9, 3, 1]
  @exception_8_sort_code "090126"
  @exception_9_sort_code "309634"

  @doc """
  Evaluates a normalised 6-digit sort code and 8-digit account number against the
  given `%Modcheck.Table{}`.
  """
  @spec evaluate(String.t(), String.t(), String.t(), String.t(), Table.t()) :: Result.t()
  def evaluate(sort_code, account_number, orig_sort_code, orig_account_number, %Table{} = table)
      when byte_size(sort_code) == 6 and byte_size(account_number) == 8 do
    rules = Table.lookup(table, sort_code)

    base = %{
      sort_code: sort_code,
      account_number: account_number,
      original_sort_code: orig_sort_code,
      original_account_number: orig_account_number
    }

    evaluate_rules(rules, base, table)
  end

  # No rule in VALACDOS: cannot be modulus checked, presumed valid per Section 2.2.1 Step 1.
  defp evaluate_rules([], base, _table) do
    build_result(base, true, false, :no_modulus_check, [])
  end

  # Single-row rule (includes Exception 1, 2-solo, 4, 6-solo, 7, 8, 14, or standard).
  defp evaluate_rules([%WeightRule{exception: 6} = rule], base, table) do
    if foreign_currency_account?(base.account_number) do
      skipped =
        skipped_detail(
          rule,
          base.sort_code,
          base.account_number,
          "Exception 6: foreign currency account cannot be modulus checked"
        )

      build_result(base, true, false, :foreign_currency_account, [skipped])
    else
      detail = run_rule(rule, base.sort_code, base.account_number, table)
      build_result(base, detail.status == :passed, true, status_reason(detail.status), [detail])
    end
  end

  defp evaluate_rules([%WeightRule{exception: 14} = rule], base, table) do
    detail1 = run_rule(rule, base.sort_code, base.account_number, table)

    if detail1.status == :passed do
      build_result(base, true, true, :passed, [detail1])
    else
      detail2 = run_exception_14_second_check(rule, base.sort_code, base.account_number)
      passed? = detail2.status == :passed
      build_result(base, passed?, true, status_reason(detail2.status), [detail1, detail2])
    end
  end

  defp evaluate_rules([%WeightRule{} = rule], base, table) do
    detail = run_rule(rule, base.sort_code, base.account_number, table)
    passed? = detail.status == :passed
    build_result(base, passed?, true, status_reason(detail.status), [detail])
  end

  # Two-row rules: Exception 6 (foreign currency bypass)
  defp evaluate_rules(
         [%WeightRule{exception: 6} = r1, %WeightRule{exception: 6} = r2],
         base,
         table
       ) do
    if foreign_currency_account?(base.account_number) do
      note = "Exception 6: foreign currency account cannot be modulus checked"
      s1 = skipped_detail(r1, base.sort_code, base.account_number, note)
      s2 = skipped_detail(r2, base.sort_code, base.account_number, note)
      build_result(base, true, false, :foreign_currency_account, [s1, s2])
    else
      evaluate_and_pair(r1, r2, base, table)
    end
  end

  # Two-row OR pairs (Exceptions 2/9, 10/11, 12/13):
  # either check passing is valid; skip check 2 when check 1 passes.
  defp evaluate_rules(
         [%WeightRule{exception: e1} = r1, %WeightRule{exception: e2} = r2],
         base,
         table
       )
       when {e1, e2} in [{2, 9}, {10, 11}, {12, 13}] do
    detail1 = run_rule(r1, base.sort_code, base.account_number, table)

    if detail1.status == :passed do
      note = "Skipped: first check passed (Exception #{e1}/#{e2})"
      s2 = skipped_detail(r2, base.sort_code, base.account_number, note)
      build_result(base, true, true, :passed, [detail1, s2])
    else
      detail2 = run_rule(r2, base.sort_code, base.account_number, table)
      passed? = detail2.status == :passed
      build_result(base, passed?, true, status_reason(detail2.status), [detail1, detail2])
    end
  end

  # Two-row rule with Exception 3 on second check (skip DBLAL if c = 6 or c = 9)
  defp evaluate_rules([%WeightRule{} = r1, %WeightRule{exception: 3} = r2], base, table) do
    detail1 = run_rule(r1, base.sort_code, base.account_number, table)

    if detail1.status == :failed do
      s2 = skipped_detail(r2, base.sort_code, base.account_number, "Skipped: first check failed")
      build_result(base, false, true, :failed, [detail1, s2])
    else
      c_digit = digit_at(base.account_number, 2)

      if c_digit in [6, 9] do
        note = "Skipped: account digit c=#{c_digit} (Exception 3)"
        s2 = skipped_detail(r2, base.sort_code, base.account_number, note)
        build_result(base, true, true, :passed, [detail1, s2])
      else
        detail2 = run_rule(r2, base.sort_code, base.account_number, table)
        passed? = detail2.status == :passed
        build_result(base, passed?, true, status_reason(detail2.status), [detail1, detail2])
      end
    end
  end

  # Standard two-row AND pair (including Exception 5 where BOTH checks must pass)
  defp evaluate_rules([%WeightRule{} = r1, %WeightRule{} = r2], base, table) do
    evaluate_and_pair(r1, r2, base, table)
  end

  # General N-rule fallback for custom tables with >2 matching rules (all must pass)
  defp evaluate_rules(rules, base, table) when is_list(rules) do
    {passed?, details} =
      Enum.reduce_while(rules, {true, []}, fn rule, {true, acc} ->
        detail = run_rule(rule, base.sort_code, base.account_number, table)

        if detail.status == :passed do
          {:cont, {true, [detail | acc]}}
        else
          {:halt, {false, [detail | acc]}}
        end
      end)

    build_result(
      base,
      passed?,
      true,
      if(passed?, do: :passed, else: :failed),
      Enum.reverse(details)
    )
  end

  defp evaluate_and_pair(r1, r2, base, table) do
    detail1 = run_rule(r1, base.sort_code, base.account_number, table)

    if detail1.status == :failed do
      s2 = skipped_detail(r2, base.sort_code, base.account_number, "Skipped: first check failed")
      build_result(base, false, true, :failed, [detail1, s2])
    else
      detail2 = run_rule(r2, base.sort_code, base.account_number, table)
      passed? = detail2.status == :passed
      build_result(base, passed?, true, status_reason(detail2.status), [detail1, detail2])
    end
  end

  # Execute a single WeightRule with all applicable per-rule exceptions
  defp run_rule(%WeightRule{} = rule, sort_code, account_number, table) do
    {eff_sc, sc_note} = effective_sort_code(rule.exception, sort_code, table)
    {eff_weights, w_note} = effective_weights(rule.exception, rule.weights, account_number)

    digits = to_digits(eff_sc) ++ to_digits(account_number)
    {total, remainder} = compute_modulus(rule.algorithm, rule.exception, digits, eff_weights)
    passed? = check_remainder(rule.algorithm, rule.exception, remainder, account_number)

    note = combine_notes([sc_note, w_note, exception_note(rule.exception, rule.algorithm)])

    %CheckDetail{
      algorithm: rule.algorithm,
      exception: rule.exception,
      status: if(passed?, do: :passed, else: :failed),
      effective_sort_code: eff_sc,
      effective_account_number: account_number,
      weights: eff_weights,
      total: total,
      remainder: remainder,
      note: note
    }
  end

  # Exception 14 second check (Coutts accounts)
  defp run_exception_14_second_check(%WeightRule{} = rule, sort_code, account_number) do
    h_digit = digit_at(account_number, 7)

    if h_digit in [0, 1, 9] do
      modified_acct = "0" <> binary_part(account_number, 0, 7)
      digits = to_digits(sort_code) ++ to_digits(modified_acct)
      {total, remainder} = compute_modulus(rule.algorithm, nil, digits, rule.weights)
      passed? = remainder == 0

      %CheckDetail{
        algorithm: rule.algorithm,
        exception: 14,
        status: if(passed?, do: :passed, else: :failed),
        effective_sort_code: sort_code,
        effective_account_number: modified_acct,
        weights: rule.weights,
        total: total,
        remainder: remainder,
        note:
          "Exception 14 second check: shifted account (removed trailing #{h_digit}, prefixed 0)"
      }
    else
      %CheckDetail{
        algorithm: rule.algorithm,
        exception: 14,
        status: :failed,
        effective_sort_code: sort_code,
        effective_account_number: account_number,
        weights: rule.weights,
        total: nil,
        remainder: nil,
        note: "Exception 14 second check failed: 8th digit (h=#{h_digit}) is not 0, 1, or 9"
      }
    end
  end

  defp effective_sort_code(5, sort_code, table) do
    case Table.substitute(table, sort_code) do
      ^sort_code -> {sort_code, nil}
      sub -> {sub, "Exception 5: sort code substituted #{sort_code} -> #{sub}"}
    end
  end

  defp effective_sort_code(8, _sort_code, _table) do
    {@exception_8_sort_code, "Exception 8: sort code substituted with #{@exception_8_sort_code}"}
  end

  defp effective_sort_code(9, _sort_code, _table) do
    {@exception_9_sort_code, "Exception 9: sort code substituted with #{@exception_9_sort_code}"}
  end

  defp effective_sort_code(_exception, sort_code, _table), do: {sort_code, nil}

  defp effective_weights(2, weights, account_number) do
    a = digit_at(account_number, 0)
    g = digit_at(account_number, 6)

    cond do
      a != 0 and g != 9 ->
        {@exception_2_weights_a_nonzero, "Exception 2: substituted weights (a!=0, g!=9)"}

      a != 0 and g == 9 ->
        {@exception_2_weights_a_nonzero_g_nine, "Exception 2: substituted weights (a!=0, g=9)"}

      true ->
        {weights, nil}
    end
  end

  defp effective_weights(7, weights, account_number) do
    if digit_at(account_number, 6) == 9 do
      {zeroise_u_to_b(weights), "Exception 7: zeroised weights u-b (g=9)"}
    else
      {weights, nil}
    end
  end

  defp effective_weights(10, weights, account_number) do
    a = digit_at(account_number, 0)
    b = digit_at(account_number, 1)
    g = digit_at(account_number, 6)

    if ((a == 0 and b == 9) or (a == 9 and b == 9)) and g == 9 do
      {zeroise_u_to_b(weights), "Exception 10: zeroised weights u-b (ab=#{a}#{b}, g=9)"}
    else
      {weights, nil}
    end
  end

  defp effective_weights(_exception, weights, _account_number), do: {weights, nil}

  defp zeroise_u_to_b([_, _, _, _, _, _, _, _ | rest]) do
    [0, 0, 0, 0, 0, 0, 0, 0 | rest]
  end

  defp compute_modulus(:mod10, _exception, digits, weights) do
    total = dot_product(digits, weights, 0)
    {total, Integer.mod(total, 10)}
  end

  defp compute_modulus(:mod11, _exception, digits, weights) do
    total = dot_product(digits, weights, 0)
    {total, Integer.mod(total, 11)}
  end

  defp compute_modulus(:dblal, exception, digits, weights) do
    raw_total = dblal_sum(digits, weights, 0)
    total = if exception == 1, do: raw_total + 27, else: raw_total
    {total, Integer.mod(total, 10)}
  end

  defp dot_product([], [], acc), do: acc
  defp dot_product([d | ds], [w | ws], acc), do: dot_product(ds, ws, acc + d * w)

  defp dblal_sum([], [], acc), do: acc

  defp dblal_sum([d | ds], [w | ws], acc) do
    dblal_sum(ds, ws, acc + sum_decimal_digits(d * w))
  end

  # Fast path for typical DBLAL products (0..81), recursive fallback for arbitrary weights.
  defp sum_decimal_digits(n) when n >= 0 and n < 10, do: n
  defp sum_decimal_digits(n) when n >= 10 and n < 100, do: div(n, 10) + rem(n, 10)
  defp sum_decimal_digits(n) when n >= 100, do: rem(n, 10) + sum_decimal_digits(div(n, 10))
  defp sum_decimal_digits(n) when n < 0, do: -sum_decimal_digits(-n)

  # Exception 4: remainder must equal two-digit checkdigit gh
  defp check_remainder(:mod11, 4, remainder, account_number) do
    g = digit_at(account_number, 6)
    h = digit_at(account_number, 7)
    remainder == g * 10 + h
  end

  # Exception 5 (MOD11): checkdigit is g
  defp check_remainder(:mod11, 5, remainder, account_number) do
    g = digit_at(account_number, 6)

    cond do
      remainder == 0 -> g == 0
      remainder == 1 -> false
      true -> 11 - remainder == g
    end
  end

  # Exception 5 (DBLAL): checkdigit is h
  defp check_remainder(:dblal, 5, remainder, account_number) do
    h = digit_at(account_number, 7)

    if remainder == 0 do
      h == 0
    else
      10 - remainder == h
    end
  end

  # Standard pass condition: zero remainder
  defp check_remainder(_alg, _exception, remainder, _account_number) do
    remainder == 0
  end

  # Exception 6: a in 4..8 and g == h indicates foreign currency account
  defp foreign_currency_account?(account_number) do
    a = digit_at(account_number, 0)
    g = digit_at(account_number, 6)
    h = digit_at(account_number, 7)
    a in 4..8 and g == h
  end

  defp digit_at(binary, index) do
    :binary.at(binary, index) - ?0
  end

  defp to_digits(binary) do
    for <<ch <- binary>>, do: ch - ?0
  end

  defp skipped_detail(%WeightRule{} = rule, sort_code, account_number, note) do
    %CheckDetail{
      algorithm: rule.algorithm,
      exception: rule.exception,
      status: :skipped,
      effective_sort_code: sort_code,
      effective_account_number: account_number,
      weights: rule.weights,
      total: nil,
      remainder: nil,
      note: note
    }
  end

  defp exception_note(1, :dblal), do: "Exception 1: added 27 to total"
  defp exception_note(4, :mod11), do: "Exception 4: compared remainder against checkdigit gh"
  defp exception_note(5, :mod11), do: "Exception 5: validated MOD11 checkdigit g"
  defp exception_note(5, :dblal), do: "Exception 5: validated DBLAL checkdigit h"
  defp exception_note(_ex, _alg), do: nil

  defp combine_notes(notes) do
    case Enum.reject(notes, &is_nil/1) do
      [] -> nil
      list -> Enum.join(list, "; ")
    end
  end

  defp status_reason(:passed), do: :passed
  defp status_reason(:failed), do: :failed

  defp build_result(base, valid?, checked?, reason, checks) do
    %Result{
      valid?: valid?,
      checked?: checked?,
      reason: reason,
      sort_code: base.sort_code,
      account_number: base.account_number,
      original_sort_code: base.original_sort_code,
      original_account_number: base.original_account_number,
      checks: checks
    }
  end
end
