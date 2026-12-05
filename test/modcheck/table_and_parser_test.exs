defmodule Modcheck.TableAndParserTest do
  use ExUnit.Case, async: false

  alias Modcheck.{Error, Parser, Table}

  describe "bundled Vocalink v9.20 tables" do
    test "loads all 1,172 rules, 738 disjoint ranges, and 21 substitutions" do
      info = Table.info()
      assert info.rule_count == 1172
      assert info.range_count == 738
      assert info.substitution_count == 21
      assert info.disjoint? == true
      assert info.metadata.spec_version == "9.20"
    end

    test "every single range in bundled VALACDOS.txt evaluates without error" do
      table = Table.default()

      for idx <- 0..(tuple_size(table.ranges) - 1) do
        {start_int, end_int, _rules} = elem(table.ranges, idx)
        start_sc = start_int |> Integer.to_string() |> String.pad_leading(6, "0")
        end_sc = end_int |> Integer.to_string() |> String.pad_leading(6, "0")

        assert {:ok, %Modcheck.Result{}} = Modcheck.check(start_sc, "12345678", table: table)
        assert {:ok, %Modcheck.Result{}} = Modcheck.check(end_sc, "99345694", table: table)
      end
    end
  end

  describe "Parser.parse_valacdos/1" do
    test "parses CRLF, LF, blank lines, case-insensitive algorithms, and negative weights" do
      content = """

      070116 070116 Mod11    0    0    7    6    5    8    9    4    5    6    7    8    9   -1  12\r
      070116 070116 MOD10    0    3    2    4    5    8    9    4    5    6    7    8    9   -1  13
      040003 040003 DblAl    2    1    2    1    2    1    8    7    6    5    4    3    2    1

      """

      assert {:ok, [r1, r2, r3]} = Parser.parse_valacdos(content)
      assert r1.algorithm == :mod11
      assert r1.exception == 12
      assert List.last(r1.weights) == -1
      assert r2.algorithm == :mod10
      assert r2.exception == 13
      assert r3.algorithm == :dblal
      assert r3.exception == nil
    end

    test "returns detailed errors on malformed VALACDOS input" do
      assert {:error, %Error{reason: :invalid_table_format}} = Parser.parse_valacdos(:not_binary)

      assert {:error, %Error{reason: :invalid_table_format, message: msg}} =
               Parser.parse_valacdos("010004 016715 MOD11 0 0 0")

      assert msg =~ "line 1"

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_valacdos("016715 010004 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 1")

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_valacdos("01000X 016715 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 1")

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_valacdos("010004 016715 MOD99 0 0 0 0 0 0 8 7 6 5 4 3 2 1")

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_valacdos("010004 016715 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 X")

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_valacdos("010004 016715 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 1 15")
    end
  end

  describe "Parser.parse_scsubtab/1" do
    test "parses valid substitution rows and rejects malformed rows" do
      assert {:ok, %{"938173" => "938017", "938600" => "938611"}} =
               Parser.parse_scsubtab("938173 938017\r\n\n938600 938611\n")

      assert {:error, %Error{reason: :invalid_table_format}} = Parser.parse_scsubtab(:bad)

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_scsubtab("938173")

      assert {:error, %Error{reason: :invalid_table_format}} =
               Parser.parse_scsubtab("938173 93801X")
    end
  end

  describe "Table.load/1, lookup/2, and reload/1" do
    test "handles empty table and non-disjoint overlapping custom ranges" do
      {:ok, empty} = Table.load(valacdos_content: "", scsubtab_content: "")
      assert empty.disjoint? == true
      assert Table.lookup(empty, "200000") == []

      overlapping_valacdos = """
      200000 200010 MOD11 0 0 0 0 0 0 0 7 6 5 4 3 2 1
      200005 200015 DBLAL 2 1 2 1 2 1 2 1 2 1 2 1 2 1
      """

      {:ok, overlap_table} =
        Table.load(valacdos_content: overlapping_valacdos, scsubtab_content: "")

      assert overlap_table.disjoint? == false
      assert length(Table.lookup(overlap_table, "200002")) == 1
      assert length(Table.lookup(overlap_table, "200007")) == 2
      assert length(Table.lookup(overlap_table, "200012")) == 1
      assert Table.lookup(overlap_table, "200099") == []
    end

    test "returns :file_read_error when path does not exist" do
      assert {:error, %Error{reason: :file_read_error, field: :valacdos}} =
               Table.load(valacdos_path: "/nonexistent/valacdos.txt")

      assert {:error, %Error{reason: :file_read_error, field: :scsubtab}} =
               Table.load(scsubtab_path: "/nonexistent/scsubtab.txt")
    end

    test "hot-reloads default table in persistent_term and restores cleanly" do
      on_exit(fn -> {:ok, _} = Modcheck.reload_tables() end)

      {:ok, custom} =
        Modcheck.reload_tables(
          valacdos_content: "111111 111111 MOD10 0 0 0 0 0 0 0 0 0 0 0 0 0 1\n",
          scsubtab_content: ""
        )

      assert custom.rule_count == 1
      assert Modcheck.table_info().rule_count == 1
      assert Modcheck.valid?("111111", "12345670") == true
      assert Modcheck.valid?("111111", "12345671") == false

      {:ok, restored} = Modcheck.reload_tables()
      assert restored.rule_count == 1172
    end
  end
end
