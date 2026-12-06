defmodule Modcheck.NormaliserTest do
  use ExUnit.Case, async: true

  alias Modcheck.{Error, Normaliser}

  describe "formatting and basic validation" do
    test "strips spaces, tabs, and hyphens by default" do
      assert {:ok, {"200000", "12345678"}} = Normaliser.normalise("20-00-00", "1234 5678")
      assert {:ok, {"200000", "12345678"}} = Normaliser.normalise(" 20 00 00 ", "\t12-34-56-78 ")
    end

    test "rejects formatting when strip_formatting: false" do
      assert {:error, %Error{reason: :invalid_sort_code, field: :sort_code}} =
               Normaliser.normalise("20-00-00", "12345678", strip_formatting: false)

      assert {:error, %Error{reason: :invalid_account_number, field: :account_number}} =
               Normaliser.normalise("200000", "1234-5678", strip_formatting: false)

      assert {:ok, {"200000", "12345678"}} =
               Normaliser.normalise("200000", "12345678", strip_formatting: false)
    end

    test "rejects non-ASCII digits, letters, symbols, and non-strings" do
      assert {:error, %Error{reason: :invalid_sort_code}} =
               Normaliser.normalise("20000A", "12345678")

      assert {:error, %Error{reason: :invalid_sort_code}} =
               Normaliser.normalise("١٢٣٤٥٦", "12345678")

      assert {:error, %Error{reason: :invalid_sort_code}} =
               Normaliser.normalise(200_000, "12345678")

      assert {:error, %Error{reason: :invalid_sort_code}} =
               Normaliser.normalise("20000", "12345678")

      assert {:error, %Error{reason: :invalid_sort_code}} =
               Normaliser.normalise("2000000", "12345678")

      assert {:error, %Error{reason: :invalid_account_number}} =
               Normaliser.normalise("200000", "1234567X")

      assert {:error, %Error{reason: :invalid_account_number}} =
               Normaliser.normalise("200000", "")

      assert {:error, %Error{reason: :invalid_account_number}} =
               Normaliser.normalise("200000", 12_345_678)
    end
  end

  describe "Section 2.1.2 nonstandard account numbers" do
    test "6-digit account numbers are prefixed with 00" do
      assert {:ok, {"200000", "00123456"}} = Normaliser.normalise("200000", "123456")
    end

    test "7-digit account numbers are prefixed with 0" do
      assert {:ok, {"200000", "01234567"}} = Normaliser.normalise("200000", "1234567")
    end

    test "9-digit Santander / Alliance & Leicester accounts shift first digit onto sort code" do
      assert {:ok, {"090121", "23456789"}} = Normaliser.normalise("09-01-26", "123456789")
      assert {:ok, {"720001", "23456789"}} = Normaliser.normalise("72-00-00", "123456789")
      assert {:ok, {"890001", "23456789"}} = Normaliser.normalise("89-00-00", "123456789")

      # Explicit bank hint works for any sort code
      assert {:ok, {"200001", "23456789"}} =
               Normaliser.normalise("20-00-00", "123456789", bank: :santander)

      # Non-Santander sort code without bank hint returns ambiguous error
      assert {:error, %Error{reason: :ambiguous_account_number}} =
               Normaliser.normalise("20-00-00", "123456789")
    end

    test "10-digit NatWest accounts use last 8 digits (with or without hyphen)" do
      assert {:ok, {"600001", "23456789"}} = Normaliser.normalise("60-00-01", "0123456789")
      assert {:ok, {"500000", "23456789"}} = Normaliser.normalise("50-00-00", "01-23456789")
      # Hyphenated XX-XXXXXXXX format implies NatWest per Section 2.1.2
      assert {:ok, {"200000", "23456789"}} = Normaliser.normalise("20-00-00", "01-23456789")
      # Explicit bank hint
      assert {:ok, {"200000", "23456789"}} =
               Normaliser.normalise("20-00-00", "0123456789", bank: :natwest)
    end

    test "10-digit Co-Operative Bank and Leeds Building Society accounts use first 8 digits" do
      assert {:ok, {"089999", "12345678"}} = Normaliser.normalise("08-99-99", "1234567890")

      assert {:ok, {"200000", "12345678"}} =
               Normaliser.normalise("20-00-00", "1234567890", bank: :cooperative)

      assert {:ok, {"400000", "12345678"}} =
               Normaliser.normalise("40-00-00", "1234567890", bank: :leeds_building_society)
    end

    test "ambiguous 10-digit accounts without bank hint return :ambiguous_account_number" do
      assert {:error, %Error{reason: :ambiguous_account_number}} =
               Normaliser.normalise("20-00-00", "1234567890")
    end

    test "normalise: false rejects all non-8-digit account numbers" do
      for acct <- ["123456", "1234567", "123456789", "1234567890"] do
        assert {:error, %Error{reason: :invalid_account_number}} =
                 Normaliser.normalise("089999", acct, normalise: false)
      end
    end

    test "rejects lengths shorter than 6 or longer than 10" do
      assert {:error, %Error{reason: :invalid_account_number}} =
               Normaliser.normalise("089999", "12345")

      assert {:error, %Error{reason: :invalid_account_number}} =
               Normaliser.normalise("089999", "12345678901")
    end
  end

  describe "input size bounds" do
    test "accepts valid sort codes and account numbers at exact supported boundaries" do
      # Raw boundaries (strip_formatting: false): 6 bytes for sort code, 10 bytes for account
      assert {:ok, {"089999", "12345678"}} =
               Normaliser.normalise("089999", "12345678",
                 strip_formatting: false,
                 normalise: false
               )

      assert {:ok, {"600001", "23456789"}} =
               Normaliser.normalise("600001", "0123456789",
                 strip_formatting: false,
                 normalise: true
               )

      assert {:ok, {"089999", "12345678"}} =
               Normaliser.normalise("089999", "1234567890",
                 strip_formatting: false,
                 normalise: true
               )

      # Formatted boundaries (strip_formatting: true): 32 bytes sort code, 64 bytes account
      sc_32 = String.duplicate(" ", 12) <> "08-99-99" <> String.duplicate("\t", 12)
      assert byte_size(sc_32) == 32

      acct8_64 = String.duplicate(" ", 28) <> "12345678" <> String.duplicate("-", 28)
      assert byte_size(acct8_64) == 64

      acct10_64 = String.duplicate(" ", 27) <> "01-23456789" <> String.duplicate(" ", 26)
      assert byte_size(acct10_64) == 64

      assert {:ok, {"089999", "12345678"}} = Normaliser.normalise(sc_32, acct8_64)
      assert {:ok, {"600001", "23456789"}} = Normaliser.normalise("600001", acct10_64)

      # All nonstandard length variants (6, 7, 9, 10) still work up to the 64-byte cap
      acct6_64 = String.duplicate(" ", 58) <> "123456"
      acct7_64 = String.duplicate(" ", 57) <> "1234567"
      acct9_64 = String.duplicate(" ", 55) <> "123456789"
      assert {:ok, {"089999", "00123456"}} = Normaliser.normalise("089999", acct6_64)
      assert {:ok, {"089999", "01234567"}} = Normaliser.normalise("089999", acct7_64)
      assert {:ok, {"090121", "23456789"}} = Normaliser.normalise("090126", acct9_64)
    end

    test "rejects sort codes exceeding raw, formatted, and digit limits" do
      assert {:error, %Error{reason: :invalid_sort_code, field: :sort_code}} =
               Normaliser.normalise("08999", "12345678", strip_formatting: false)

      assert {:error, %Error{reason: :invalid_sort_code, field: :sort_code}} =
               Normaliser.normalise("0899990", "12345678", strip_formatting: false)

      sc_33 = String.duplicate(" ", 27) <> "089999"
      assert byte_size(sc_33) == 33

      assert {:error, %Error{reason: :invalid_sort_code, field: :sort_code, value: ^sc_33}} =
               Normaliser.normalise(sc_33, "12345678")

      # 7 digits within 32-byte cap stops early on extra digit
      assert {:error, %Error{reason: :invalid_sort_code, field: :sort_code}} =
               Normaliser.normalise("08-99-99-1", "12345678")
    end

    test "rejects account numbers exceeding raw, formatted, and digit limits" do
      assert {:error, %Error{reason: :invalid_account_number, field: :account_number}} =
               Normaliser.normalise("089999", "12345678901", strip_formatting: false)

      acct_65 = String.duplicate(" ", 57) <> "12345678"
      assert byte_size(acct_65) == 65

      assert {:error,
              %Error{reason: :invalid_account_number, field: :account_number, value: ^acct_65}} =
               Normaliser.normalise("089999", acct_65)

      # 11 digits within 64-byte cap returns clear length error
      assert {:error, %Error{reason: :invalid_account_number, field: :account_number, message: m}} =
               Normaliser.normalise("089999", "12-34-56-78-90-1")

      assert m =~ "exceeds maximum of 10 digits"
    end

    test "bounds CPU reductions and error message size for megabyte invalid inputs" do
      huge_digits = String.duplicate("1", 1_000_000)
      huge_spaces_sc = String.duplicate(" ", 1_000_000) <> "089999"
      huge_hyphens_acct = String.duplicate("-", 1_000_000) <> "12345678"
      huge_list = List.duplicate(1, 100_000)

      # Warm up Inspect protocol once before counting reductions
      _ = Normaliser.normalise(String.duplicate("1", 100), "12345678")

      {:reductions, r_before} = Process.info(self(), :reductions)

      assert {:error, %Error{reason: :invalid_sort_code, message: msg1}} =
               Normaliser.normalise(huge_digits, "12345678")

      assert {:error, %Error{reason: :invalid_sort_code, message: msg2}} =
               Normaliser.normalise(huge_spaces_sc, "12345678")

      assert {:error, %Error{reason: :invalid_account_number, message: msg3}} =
               Normaliser.normalise("089999", huge_digits)

      assert {:error, %Error{reason: :invalid_account_number, message: msg4}} =
               Normaliser.normalise("089999", huge_hyphens_acct)

      assert {:error, %Error{reason: :invalid_sort_code, message: msg5}} =
               Normaliser.normalise(huge_list, "12345678")

      {:reductions, r_after} = Process.info(self(), :reductions)

      # O(N) scanning of 1 MB inputs would consume millions of reductions; O(1) stays tiny.
      assert r_after - r_before < 50_000

      for msg <- [msg1, msg2, msg3, msg4, msg5] do
        assert byte_size(msg) < 256
      end

      assert msg1 =~ "1000000 bytes"
      assert msg3 =~ "1000000 bytes"
    end
  end
end
