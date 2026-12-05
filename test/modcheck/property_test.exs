defmodule Modcheck.PropertyTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias Modcheck.{CheckDetail, Engine, Error, Normaliser, Parser, Result, Table, WeightRule}

  # Override for deep local fuzz runs, e.g.: FUZZ_RUNS=5000 mix test test/modcheck/property_test.exs
  @fuzz_runs String.to_integer(System.get_env("FUZZ_RUNS", "200"))

  # ---------------------------------------------------------------------------
  # Generators
  # ---------------------------------------------------------------------------

  defp digit_char, do: integer(?0..?9)

  defp ascii_digits(len) do
    len
    |> then(&list_of(digit_char(), length: &1))
    |> map(&List.to_string/1)
  end

  defp ascii_digits_range(min_len, max_len) do
    list_of(digit_char(), min_length: min_len, max_length: max_len)
    |> map(&List.to_string/1)
  end

  defp sort_code_gen, do: ascii_digits(6)
  defp account_number_gen, do: ascii_digits(8)

  # Weighted account generator that hits normal accounts plus exception trigger digits
  # (Ex 2: a!=0, g=9; Ex 3: c in [6,9]; Ex 6: a in 4..8 & g==h; Ex 10: ab in 09/99 & g=9;
  #  Ex 14: h in [0,1,9]).
  defp edge_weighted_account_gen do
    frequency([
      {3, account_number_gen()},
      {2,
       gen all(
             a <- member_of([0, 4, 5, 6, 7, 8, 9]),
             b <- member_of([0, 1, 9]),
             c <- member_of([0, 6, 9]),
             d <- integer(0..9),
             e <- integer(0..9),
             f <- integer(0..9),
             g <- member_of([0, 6, 9]),
             h <- member_of([0, 1, 6, 9])
           ) do
         "#{a}#{b}#{c}#{d}#{e}#{f}#{g}#{h}"
       end}
    ])
  end

  defp formatting_char, do: member_of([?\s, ?-, ?\t])

  defp insert_formatting(str) do
    chars = String.to_charlist(str)
    gap_gen = list_of(formatting_char(), max_length: 3)

    gen all(gaps <- list_of(gap_gen, length: length(chars) + 1)) do
      gaps
      |> Enum.zip(chars ++ [nil])
      |> Enum.flat_map(fn
        {gap, nil} -> gap
        {gap, ch} -> gap ++ [ch]
      end)
      |> List.to_string()
    end
  end

  defp arbitrary_input_gen do
    one_of([
      binary(),
      string(:printable),
      string(:ascii),
      ascii_digits_range(0, 14),
      integer(),
      atom(:alphanumeric),
      constant(nil),
      list_of(integer(0..255), max_length: 20)
    ])
  end

  defp algorithm_gen, do: member_of([:mod10, :mod11, :dblal])
  defp exception_gen, do: one_of([constant(nil), integer(1..14)])

  defp weight_rule_gen do
    gen all(
          s <- integer(0..999_999),
          span <- one_of([constant(0), integer(0..500), integer(0..50_000)]),
          e = min(999_999, s + span),
          alg <- algorithm_gen(),
          weights <- list_of(integer(-15..120), length: 14),
          ex <- exception_gen()
        ) do
      %WeightRule{
        start_sort_code: pad_sc(s),
        end_sort_code: pad_sc(e),
        start_int: s,
        end_int: e,
        algorithm: alg,
        weights: weights,
        exception: ex
      }
    end
  end

  defp pad_sc(int) do
    int |> Integer.to_string() |> String.pad_leading(6, "0")
  end

  defp format_rule_line(%WeightRule{} = r, alg_case, sep) do
    alg_str =
      case {r.algorithm, alg_case} do
        {:mod10, :upper} -> "MOD10"
        {:mod10, :mixed} -> "Mod10"
        {:mod10, :lower} -> "mod10"
        {:mod11, :upper} -> "MOD11"
        {:mod11, :mixed} -> "Mod11"
        {:mod11, :lower} -> "mod11"
        {:dblal, :upper} -> "DBLAL"
        {:dblal, :mixed} -> "DblAl"
        {:dblal, :lower} -> "dblal"
      end

    fields =
      [r.start_sort_code, r.end_sort_code, alg_str | Enum.map(r.weights, &Integer.to_string/1)] ++
        if(r.exception, do: [Integer.to_string(r.exception)], else: [])

    Enum.join(fields, sep)
  end

  defp all_ascii_digits?(bin) when is_binary(bin) do
    byte_size(bin) > 0 and
      Enum.all?(:binary.bin_to_list(bin), &(&1 in ?0..?9))
  end

  # ---------------------------------------------------------------------------
  # Normaliser properties & fuzzing
  # ---------------------------------------------------------------------------

  describe "Normaliser properties & fuzzing" do
    property "never crashes on arbitrary inputs and always returns valid 6/8 digits or Error" do
      check all(
              sc <- arbitrary_input_gen(),
              acct <- arbitrary_input_gen(),
              normalise? <- boolean(),
              strip? <- boolean(),
              bank <-
                member_of([
                  nil,
                  :natwest,
                  :cooperative,
                  :leeds_building_society,
                  :santander,
                  :other
                ])
            ) do
        opts = [normalise: normalise?, strip_formatting: strip?, bank: bank]

        case Normaliser.normalise(sc, acct, opts) do
          {:ok, {norm_sc, norm_acct}} ->
            assert byte_size(norm_sc) == 6 and all_ascii_digits?(norm_sc)
            assert byte_size(norm_acct) == 8 and all_ascii_digits?(norm_acct)

            # Idempotence on already-normalised output
            assert {:ok, {^norm_sc, ^norm_acct}} =
                     Normaliser.normalise(norm_sc, norm_acct,
                       normalise: false,
                       strip_formatting: false
                     )

          {:error, %Error{reason: reason, message: msg}} ->
            assert reason in [
                     :invalid_sort_code,
                     :invalid_account_number,
                     :ambiguous_account_number
                   ]

            assert is_binary(msg) and byte_size(msg) > 0
        end
      end
    end

    property "formatting invariance for spaces, tabs, and hyphens on 6-digit SC and 8-digit accounts" do
      check all(
              sc <- sort_code_gen(),
              acct <- account_number_gen(),
              fmt_sc <- insert_formatting(sc),
              fmt_acct <- insert_formatting(acct)
            ) do
        assert {:ok, {^sc, ^acct}} = Normaliser.normalise(fmt_sc, fmt_acct)

        if fmt_sc != sc or fmt_acct != acct do
          assert {:error, %Error{}} =
                   Normaliser.normalise(fmt_sc, fmt_acct, strip_formatting: false)
        else
          assert {:ok, {^sc, ^acct}} =
                   Normaliser.normalise(fmt_sc, fmt_acct, strip_formatting: false)
        end
      end
    end

    property "Section 2.1.2 nonstandard length rules hold across all digit combinations" do
      check all(
              sc <- sort_code_gen(),
              acct6 <- ascii_digits(6),
              acct7 <- ascii_digits(7),
              acct9 <- ascii_digits(9),
              acct10 <- ascii_digits(10)
            ) do
        assert {:ok, {^sc, "00" <> ^acct6}} = Normaliser.normalise(sc, acct6)
        assert {:ok, {^sc, "0" <> ^acct7}} = Normaliser.normalise(sc, acct7)

        expected_sc9 = binary_part(sc, 0, 5) <> binary_part(acct9, 0, 1)
        expected_acct9 = binary_part(acct9, 1, 8)

        assert {:ok, {^expected_sc9, ^expected_acct9}} =
                 Normaliser.normalise(sc, acct9, bank: :santander)

        expected_nw = binary_part(acct10, 2, 8)
        expected_first8 = binary_part(acct10, 0, 8)

        assert {:ok, {^sc, ^expected_nw}} = Normaliser.normalise(sc, acct10, bank: :natwest)

        assert {:ok, {^sc, ^expected_first8}} =
                 Normaliser.normalise(sc, acct10, bank: :cooperative)

        assert {:ok, {^sc, ^expected_first8}} =
                 Normaliser.normalise(sc, acct10, bank: :leeds_building_society)

        # Strict mode rejects every non-8-digit length
        for nonstandard <- [acct6, acct7, acct9, acct10] do
          assert {:error, %Error{reason: :invalid_account_number}} =
                   Normaliser.normalise(sc, nonstandard, normalise: false)
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Parser fuzzing & round-trip properties
  # ---------------------------------------------------------------------------

  describe "Parser fuzzing & round-trip" do
    property "VALACDOS round-trips generated files with varied whitespace, casing, and line endings" do
      check all(
              rules <- list_of(weight_rule_gen(), max_length: 25),
              alg_case <- member_of([:upper, :mixed, :lower]),
              sep <- member_of([" ", "   ", "\t", " \t "]),
              eol <- member_of(["\n", "\r\n"]),
              pad_blanks? <- boolean()
            ) do
        lines =
          Enum.map(rules, &format_rule_line(&1, alg_case, sep))
          |> then(fn ls ->
            if pad_blanks?, do: ["", "   " | Enum.intersperse(ls, "")], else: ls
          end)

        content = Enum.join(lines, eol)
        assert {:ok, ^rules} = Parser.parse_valacdos(content)
      end
    end

    property "Parser.parse_valacdos/1 never crashes on arbitrary raw binaries or terms" do
      check all(
              input <- one_of([binary(), string(:printable), arbitrary_input_gen()]),
              max_runs: @fuzz_runs
            ) do
        case Parser.parse_valacdos(input) do
          {:ok, rules} ->
            assert is_list(rules)
            assert Enum.all?(rules, &match?(%WeightRule{}, &1))

          {:error, %Error{reason: :invalid_table_format, message: msg}} ->
            assert is_binary(msg)
        end
      end
    end

    property "Parser.parse_valacdos/1 handles mutated near-valid lines cleanly without crashing" do
      check all(
              rule <- weight_rule_gen(),
              mutation <-
                member_of([
                  :swap_range,
                  :drop_weight,
                  :extra_field,
                  :bad_alg,
                  :bad_exception,
                  :bad_weight,
                  :bad_sc,
                  :inject_raw_bytes
                ]),
              raw_bytes <- binary(min_length: 1, max_length: 16),
              insert_pos <- integer(0..60)
            ) do
        base_fields =
          [
            rule.start_sort_code,
            rule.end_sort_code,
            rule.algorithm |> Atom.to_string() |> String.upcase()
            | Enum.map(rule.weights, &Integer.to_string/1)
          ] ++ if(rule.exception, do: [Integer.to_string(rule.exception)], else: [])

        line =
          case mutation do
            :inject_raw_bytes ->
              base_line = Enum.join(base_fields, " ")
              pos = min(insert_pos, byte_size(base_line))
              <<head::binary-size(^pos), tail::binary>> = base_line
              head <> raw_bytes <> tail

            _ ->
              mutated =
                case mutation do
                  :swap_range when rule.start_int < rule.end_int ->
                    [rule.end_sort_code, rule.start_sort_code | Enum.drop(base_fields, 2)]

                  :swap_range ->
                    ["999999", "000000" | Enum.drop(base_fields, 2)]

                  :drop_weight ->
                    List.delete_at(base_fields, 5)

                  :extra_field ->
                    base_fields ++ ["1", "2"]

                  :bad_alg ->
                    List.replace_at(base_fields, 2, "MOD99")

                  :bad_exception ->
                    Enum.take(base_fields, 17) ++ ["99"]

                  :bad_weight ->
                    List.replace_at(base_fields, 6, "NaN")

                  :bad_sc ->
                    List.replace_at(base_fields, 0, "12345X")
                end

              Enum.join(mutated, " ")
          end

        case Parser.parse_valacdos(line) do
          {:error, %Error{reason: :invalid_table_format}} ->
            :ok

          # Dropping one field from an 18-field (with exception) row leaves 17 fields
          # if the exception happened to be a valid integer weight, and injecting whitespace
          # bytes can keep a row valid.
          {:ok, rules} when mutation in [:drop_weight, :inject_raw_bytes] and is_list(rules) ->
            :ok
        end
      end
    end

    property "SCSUBTAB round-trips valid mappings and never crashes on arbitrary inputs" do
      check all(
              pairs <- list_of({sort_code_gen(), sort_code_gen()}, max_length: 25),
              eol <- member_of(["\n", "\r\n"])
            ) do
        content = Enum.map_join(pairs, eol, fn {a, b} -> "#{a}   #{b}" end)
        assert {:ok, map} = Parser.parse_scsubtab(content)
        assert map == Map.new(pairs)
      end

      check all(
              input <- one_of([binary(), string(:printable), arbitrary_input_gen()]),
              max_runs: @fuzz_runs
            ) do
        case Parser.parse_scsubtab(input) do
          {:ok, map} -> assert is_map(map)
          {:error, %Error{reason: :invalid_table_format}} -> :ok
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Table differential property (binary search vs naive linear oracle)
  # ---------------------------------------------------------------------------

  describe "Table.build/3 and Table.lookup/2 differential properties" do
    property "Table.lookup/2 matches a linear scan oracle for arbitrary disjoint and overlapping tables" do
      check all(
              rules <- list_of(weight_rule_gen(), max_length: 30),
              extra_queries <- list_of(integer(0..999_999), length: 10)
            ) do
        table = Table.build(rules, %{})

        # Verify disjoint? against an O(N^2) distinct-range overlap oracle
        distinct_ranges =
          rules
          |> Enum.map(fn r -> {r.start_int, r.end_int} end)
          |> Enum.uniq()

        expected_disjoint? =
          Enum.all?(for(a <- distinct_ranges, b <- distinct_ranges, a != b, do: {a, b}), fn
            {{s1, e1}, {s2, e2}} -> e1 < s2 or e2 < s1
          end)

        assert table.disjoint? == expected_disjoint?
        assert table.rule_count == length(rules)
        assert table.range_count == length(distinct_ranges)

        # Query boundaries (start-1, start, end, end+1) plus random sort codes
        boundary_queries =
          rules
          |> Enum.take(10)
          |> Enum.flat_map(fn r ->
            [r.start_int - 1, r.start_int, r.end_int, r.end_int + 1]
          end)
          |> Enum.filter(&(&1 in 0..999_999))

        for q <- boundary_queries ++ extra_queries do
          q_str = pad_sc(q)
          actual = Table.lookup(table, q)
          assert actual == Table.lookup(table, q_str)

          oracle = Enum.filter(rules, fn r -> q >= r.start_int and q <= r.end_int end)

          if table.disjoint? do
            # Exact order preserved for disjoint tables
            assert actual == oracle
          else
            # Same multiset of matching rules for overlapping tables
            assert Enum.frequencies(actual) == Enum.frequencies(oracle)
          end
        end
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Engine & Public API invariants + fuzzing
  # ---------------------------------------------------------------------------

  describe "Engine & Modcheck public API invariants" do
    property "public API never crashes on arbitrary inputs and valid?/validate/check always agree" do
      check all(
              sc <- arbitrary_input_gen(),
              acct <- arbitrary_input_gen(),
              max_runs: @fuzz_runs
            ) do
        check_res = Modcheck.check(sc, acct)
        validate_res = Modcheck.validate(sc, acct)
        valid_bool = Modcheck.valid?(sc, acct)

        case check_res do
          {:ok, %Result{valid?: true}} ->
            assert validate_res == :ok
            assert valid_bool == true

          {:ok, %Result{valid?: false}} ->
            assert {:error, %Error{reason: :modulus_check_failed}} = validate_res
            assert valid_bool == false

          {:error, %Error{reason: reason}} ->
            assert {:error, %Error{reason: ^reason}} = validate_res
            assert valid_bool == false
        end
      end
    end

    property "bundled Vocalink table satisfies all Result and CheckDetail invariants" do
      table = Table.default()
      range_count = tuple_size(table.ranges)

      real_range_sc_gen =
        gen all(
              idx <- integer(0..(range_count - 1)),
              pos <- member_of([:start, :end, :mid, :before, :after])
            ) do
          {s, e, _} = elem(table.ranges, idx)

          target =
            case pos do
              :start -> s
              :end -> e
              :mid -> div(s + e, 2)
              :before -> max(0, s - 1)
              :after -> min(999_999, e + 1)
            end

          pad_sc(target)
        end

      sc_gen = frequency([{3, real_range_sc_gen}, {1, sort_code_gen()}])

      check all(
              sc <- sc_gen,
              acct <- edge_weighted_account_gen(),
              max_runs: @fuzz_runs
            ) do
        assert {:ok, %Result{} = res} = Modcheck.check(sc, acct, table: table)
        assert_result_invariants(res, sc, acct)
      end
    end

    property "formatting invariance holds end-to-end through Modcheck.check/3" do
      table = Table.default()

      check all(
              sc <- sort_code_gen(),
              acct <- account_number_gen(),
              fmt_sc <- insert_formatting(sc),
              fmt_acct <- insert_formatting(acct)
            ) do
        {:ok, raw_res} = Modcheck.check(sc, acct, table: table)
        {:ok, fmt_res} = Modcheck.check(fmt_sc, fmt_acct, table: table)

        assert fmt_res.valid? == raw_res.valid?
        assert fmt_res.checked? == raw_res.checked?
        assert fmt_res.reason == raw_res.reason
        assert fmt_res.sort_code == raw_res.sort_code
        assert fmt_res.account_number == raw_res.account_number
        assert fmt_res.checks == raw_res.checks
      end
    end

    property "Engine.evaluate/5 never crashes on arbitrary custom tables (0..4 rules, negative/large weights, any exception)" do
      check all(
              sc <- sort_code_gen(),
              acct <- edge_weighted_account_gen(),
              rule_count <- integer(0..4),
              rules <-
                list_of(
                  gen all(
                        alg <- algorithm_gen(),
                        weights <- list_of(integer(-50..500), length: 14),
                        ex <- exception_gen()
                      ) do
                    sc_int = String.to_integer(sc)

                    %WeightRule{
                      start_sort_code: sc,
                      end_sort_code: sc,
                      start_int: sc_int,
                      end_int: sc_int,
                      algorithm: alg,
                      weights: weights,
                      exception: ex
                    }
                  end,
                  length: rule_count
                ),
              sub_sc <- sort_code_gen(),
              use_sub? <- boolean()
            ) do
        subs = if use_sub?, do: %{sc => sub_sc}, else: %{}
        table = Table.build(rules, subs)

        res = Engine.evaluate(sc, acct, sc, acct, table)
        assert_result_invariants(res, sc, acct)
      end
    end
  end

  defp assert_result_invariants(%Result{} = res, expected_sc, expected_acct) do
    assert res.sort_code == expected_sc
    assert res.account_number == expected_acct
    assert is_boolean(res.valid?)
    assert is_boolean(res.checked?)
    assert is_list(res.checks)

    case res.reason do
      :no_modulus_check ->
        assert res.valid? == true
        assert res.checked? == false
        assert res.checks == []

      :foreign_currency_account ->
        assert res.valid? == true
        assert res.checked? == false
        assert res.checks != []
        assert Enum.all?(res.checks, &(&1.status == :skipped))

      :passed ->
        assert res.valid? == true
        assert res.checked? == true
        assert Enum.any?(res.checks, &(&1.status == :passed))

      :failed ->
        assert res.valid? == false
        assert res.checked? == true
        assert Enum.any?(res.checks, &(&1.status == :failed))
    end

    for %CheckDetail{} = c <- res.checks do
      assert c.algorithm in [:mod10, :mod11, :dblal]
      assert c.status in [:passed, :failed, :skipped]
      assert byte_size(c.effective_sort_code) == 6 and all_ascii_digits?(c.effective_sort_code)

      assert byte_size(c.effective_account_number) == 8 and
               all_ascii_digits?(c.effective_account_number)

      assert length(c.weights) == 14

      if c.status != :skipped and not is_nil(c.remainder) do
        case c.algorithm do
          :mod11 -> assert c.remainder in 0..10
          alg when alg in [:mod10, :dblal] -> assert c.remainder in 0..9
        end
      end
    end
  end
end
