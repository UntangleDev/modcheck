defmodule Modcheck.VocalinkTestCasesTest do
  @moduledoc """
  Verifies all 34 official test cases published in Chapter 3 of
  "Validating Account Numbers – UK Modulus Checking" (Vocalink v9.20, 4 November 2026).
  """

  use ExUnit.Case, async: true

  @official_cases [
    {1, "089999", "66374958", true, "Pass modulus 10 check"},
    {2, "107999", "88837491", true, "Pass modulus 11 check"},
    {3, "202959", "63748472", true, "Pass modulus 11 and double alternate checks"},
    {4, "871427", "46238510", true,
     "Exception 10 & 11 where first check passes and second check fails"},
    {5, "872427", "46238510", true,
     "Exception 10 & 11 where first check fails and second check passes"},
    {6, "871427", "09123496", true,
     "Exception 10 where ab=09 and g=9. First check passes and second check fails"},
    {7, "871427", "99123496", true,
     "Exception 10 where ab=99 and g=9. First check passes and second check fails"},
    {8, "820000", "73688637", true,
     "Exception 3, start of range. As c=6 second check should be ignored"},
    {9, "827999", "73988638", true,
     "Exception 3, end of range. As c=9 second check should be ignored"},
    {10, "827101", "28748352", true, "Exception 3. As c<>6 or 9 both checks pass"},
    {11, "134020", "63849203", true, "Exception 4 where remainder is equal to checkdigit"},
    {12, "118765", "64371389", true,
     "Exception 1 - ensures 27 added to accumulated total and passes DBLAL"},
    {13, "200915", "41011166", true,
     "Exception 6 where account fails standard check but is a foreign currency account"},
    {14, "938611", "07806039", true, "Exception 5 where check passes"},
    {15, "938600", "42368003", true, "Exception 5 where check passes with substitution"},
    {16, "938063", "55065200", true,
     "Exception 5 where both checks produce a remainder of 0 and pass"},
    {17, "772798", "99345694", true,
     "Exception 7 where passes but would fail the standard check"},
    {18, "086090", "06774744", true, "Exception 8 where the check passes"},
    {19, "309070", "02355688", true, "Exception 2 & 9 where first check passes"},
    {20, "309070", "12345668", true,
     "Exception 2 & 9 where first check fails and second check passes with substitution"},
    {21, "309070", "12345677", true, "Exception 2 & 9 where a!=0 and g!=9 and passes"},
    {22, "309070", "99345694", true, "Exception 2 & 9 where a!=0 and g=9 and passes"},
    {23, "938063", "15764273", false,
     "Exception 5 where first checkdigit is correct and second incorrect"},
    {24, "938063", "15764264", false,
     "Exception 5 where first checkdigit is incorrect and second correct"},
    {25, "938063", "15763217", false,
     "Exception 5 where first checkdigit is incorrect with a remainder of 1"},
    {26, "118765", "64371388", false, "Exception 1 where it fails double alternate check"},
    {27, "203099", "66831036", false, "Pass modulus 11 check and fail double alternate check"},
    {28, "203099", "58716970", false, "Fail modulus 11 check and pass double alternate check"},
    {29, "089999", "66374959", false, "Fail modulus 10 check"},
    {30, "107999", "88837493", false, "Fail modulus 11 check"},
    {31, "074456", "12345112", true,
     "Exception 12/13 where passes MOD11 (MOD10 fails, no need to perform)"},
    {32, "070116", "34012583", true,
     "Exception 12/13 where passes MOD11 (MOD10 also passes, no need to perform)"},
    {33, "074456", "11104102", true, "Exception 12/13 where fails MOD11 but passes MOD10"},
    {34, "180002", "00000190", true,
     "Exception 14 where first check fails and second check passes"}
  ]

  for {num, sort_code, account_number, expected, description} <- @official_cases do
    test "Vocalink official test case ##{num}: #{description} (#{sort_code} / #{account_number})" do
      assert Modcheck.valid?(unquote(sort_code), unquote(account_number)) == unquote(expected)

      {:ok, result} = Modcheck.check(unquote(sort_code), unquote(account_number))
      assert result.valid? == unquote(expected)
      assert result.sort_code == unquote(sort_code)
      assert result.account_number == unquote(account_number)

      if unquote(expected) do
        assert :ok == Modcheck.validate(unquote(sort_code), unquote(account_number))
      else
        assert {:error, %Modcheck.Error{reason: :modulus_check_failed}} =
                 Modcheck.validate(unquote(sort_code), unquote(account_number))
      end
    end
  end

  test "Vocalink Section 2.2.2.11 Example 1 (Exception 14 passes on first check)" do
    {:ok, result} = Modcheck.check("180002", "98093517")
    assert result.valid?
    assert result.checked?
    assert result.reason == :passed
    assert [check1] = result.checks
    assert check1.total == 209
    assert check1.remainder == 0
    assert check1.status == :passed
  end

  test "Vocalink Section 2.2.2.11 Example 2 (Exception 14 fails first, passes shifted second)" do
    {:ok, result} = Modcheck.check("180002", "00000190")
    assert result.valid?
    assert result.checked?
    assert result.reason == :passed
    assert [check1, check2] = result.checks
    assert check1.status == :failed
    assert check1.total == 21
    assert check1.remainder == 10
    assert check2.status == :passed
    assert check2.effective_account_number == "00000019"
    assert check2.total == 11
    assert check2.remainder == 0
  end

  test "Vocalink Section 1.3.3 Figure 2 worked DBLAL example" do
    {:ok, table} =
      Modcheck.Table.load(
        valacdos_content: "499273 499273 DBLAL 2 1 2 1 2 1 2 1 2 1 2 1 2 1\n",
        scsubtab_content: ""
      )

    {:ok, result} = Modcheck.check("499273", "12345678", table: table)
    assert result.valid?
    assert [check] = result.checks
    assert check.total == 70
    assert check.remainder == 0
  end

  test "Vocalink Section 1.3.4 Figure 3 worked MOD11 example" do
    {:ok, table} =
      Modcheck.Table.load(
        valacdos_content: "000000 000000 MOD11 0 0 0 0 0 0 7 5 8 3 4 6 2 1\n",
        scsubtab_content: ""
      )

    {:ok, result} = Modcheck.check("000000", "58177632", table: table)
    assert result.valid?
    assert [check] = result.checks
    assert check.total == 176
    assert check.remainder == 0
  end
end
