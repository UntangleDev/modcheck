defmodule ModcheckTest do
  use ExUnit.Case, async: true

  alias Modcheck.{Error, Result}

  doctest Modcheck

  describe "bang variants and error handling" do
    test "check!/2,3 returns Result on valid input and raises on malformed input" do
      assert %Result{valid?: true} = Modcheck.check!("08-99-99", "66374958")
      assert %Result{valid?: false} = Modcheck.check!("08-99-99", "66374959")

      assert_raise Error, ~r/invalid sort code/, fn ->
        Modcheck.check!("bad", "66374958")
      end
    end

    test "validate!/2,3 returns :ok on valid account and raises on failure" do
      assert :ok == Modcheck.validate!("08-99-99", "66374958")

      assert_raise Error, ~r/modulus check failed/, fn ->
        Modcheck.validate!("08-99-99", "66374959")
      end

      assert_raise Error, ~r/invalid account number/, fn ->
        Modcheck.validate!("08-99-99", "not-digits")
      end

      err = Error.new(:invalid_sort_code, "bad sort code", field: :sort_code, value: "bad")
      assert Exception.message(err) == "bad sort code"
    end

    test "normalise/2,3 integrates with check/3 for nonstandard account lengths" do
      # 10-digit Co-Op account: first 8 digits are 66374958 (valid for 089999)
      {:ok, result} = Modcheck.check("08-99-99", "6637495899")
      assert result.valid?
      assert result.sort_code == "089999"
      assert result.account_number == "66374958"
      assert result.original_sort_code == "08-99-99"
      assert result.original_account_number == "6637495899"

      # 7-digit account padded with leading 0 -> 00000190 (Coutts Exception 14 valid)
      {:ok, padded} = Modcheck.check("180002", "0000190")
      assert padded.valid?
      assert padded.account_number == "00000190"
    end
  end

  describe "Mix.Tasks.Modcheck.Update.extract_links/1" do
    test "extracts valacdos, scsubtab, and spec version from Vocalink HTML" do
      html = """
      <a href="/media/h3rou4er/validating-account-numbers-uk-modulus-checking-v920.pdf">Spec</a>
      <a href="/media/ihwjctgf/valacdos.txt">Weights</a>
      <a href="/media/tedlwtxz/scsubtab.txt">Subs</a>
      """

      assert {:ok,
              %{
                valacdos: "/media/ihwjctgf/valacdos.txt",
                scsubtab: "/media/tedlwtxz/scsubtab.txt",
                spec_version: "9.20"
              }} = Mix.Tasks.Modcheck.Update.extract_links(html)
    end

    test "returns error when required links are missing" do
      assert {:error, msg} = Mix.Tasks.Modcheck.Update.extract_links("<html></html>")
      assert msg =~ "valacdos.txt"

      assert {:error, msg2} =
               Mix.Tasks.Modcheck.Update.extract_links(~s(<a href="/a/valacdos.txt">w</a>))

      assert msg2 =~ "scsubtab.txt"
    end
  end
end
