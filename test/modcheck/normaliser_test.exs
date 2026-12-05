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
end
