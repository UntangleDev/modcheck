defmodule Modcheck.ExceptionsTest do
  use ExUnit.Case, async: true

  alias Modcheck.Table

  describe "sort codes not in VALACDOS" do
    test "presumed valid with checked?: false and reason :no_modulus_check" do
      {:ok, result} = Modcheck.check("000000", "12345678")
      assert result.valid? == true
      assert result.checked? == false
      assert result.reason == :no_modulus_check
      assert result.checks == []
      assert Modcheck.valid?("000000", "12345678") == true
      assert Modcheck.validate("000000", "12345678") == :ok
    end
  end

  describe "Exception 1 (DBLAL + 27)" do
    test "adds 27 to accumulated digit sum" do
      {:ok, result} = Modcheck.check("118765", "64371389")
      assert result.valid?
      assert [check] = result.checks
      assert check.exception == 1
      assert check.algorithm == :dblal
      assert check.remainder == 0
      assert check.note =~ "27"
    end
  end

  describe "Exception 2 & 9 (Lloyds Sterling / Euro)" do
    test "short-circuits Exception 9 when Exception 2 passes" do
      {:ok, result} = Modcheck.check("309070", "02355688")
      assert result.valid?
      assert [c1, c2] = result.checks
      assert c1.status == :passed
      assert c1.exception == 2
      assert c2.status == :skipped
      assert c2.exception == 9
    end

    test "substitutes 309634 in Exception 9 when Exception 2 fails" do
      {:ok, result} = Modcheck.check("309070", "12345668")
      assert result.valid?
      assert [c1, c2] = result.checks
      assert c1.status == :failed
      assert c2.status == :passed
      assert c2.effective_sort_code == "309634"
      assert c2.total == 209
      assert c2.remainder == 0
    end

    test "fails when both Exception 2 and Exception 9 fail" do
      {:ok, result} = Modcheck.check("309070", "12345669")
      refute result.valid?
      assert result.reason == :failed
      assert [c1, c2] = result.checks
      assert c1.status == :failed
      assert c2.status == :failed
    end

    test "handles solo Exception 2 ranges introduced in v9.20 (303535-303536, 305468-305469)" do
      # 303535 has a single row with Exception 2 and no paired Exception 9 row
      # With a=9, g=9: weights become [0,0,0,0,0,0,0,0,8,7,10,9,3,1] (independent of sort code)
      {:ok, pass_result} = Modcheck.check("303535", "99345694")
      assert pass_result.valid?
      assert [c1] = pass_result.checks
      assert c1.exception == 2
      assert c1.status == :passed

      {:ok, fail_result} = Modcheck.check("305468", "99345695")
      refute fail_result.valid?
      assert [c2] = fail_result.checks
      assert c2.exception == 2
      assert c2.status == :failed
    end
  end

  describe "Exception 3 (skip DBLAL if c = 6 or 9)" do
    test "skips second check when c = 6 or c = 9 and first check passes" do
      {:ok, r6} = Modcheck.check("820000", "73688637")
      assert r6.valid?
      assert [c1, c2] = r6.checks
      assert c1.status == :passed
      assert c2.status == :skipped
      assert c2.note =~ "c=6"

      {:ok, r9} = Modcheck.check("827999", "73988638")
      assert r9.valid?
      assert [_, c2_9] = r9.checks
      assert c2_9.status == :skipped
      assert c2_9.note =~ "c=9"
    end

    test "still fails if first check fails even when c = 6" do
      {:ok, res} = Modcheck.check("820000", "73688638")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.status == :failed
      assert c2.status == :skipped
    end
  end

  describe "Exception 4 (remainder == gh)" do
    test "fails when remainder does not match two-digit checkdigit gh" do
      {:ok, res} = Modcheck.check("134020", "63849204")
      refute res.valid?
      assert [c1] = res.checks
      assert c1.remainder == 3
      assert c1.status == :failed
    end
  end

  describe "Exception 5 (substitution + checkdigits g and h)" do
    test "fails when MOD11 remainder is 0 but g != 0" do
      # 938063 / 55065200 has MOD11 remainder 0 and g=0; changing g to 1 breaks it
      {:ok, res} = Modcheck.check("938063", "55065210")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.remainder == 0
      assert c1.status == :failed
      assert c2.status == :skipped
    end

    test "fails when DBLAL remainder is 0 but h != 0" do
      # 938063 / 55065200 has MOD11 rem=0 (g=0) and DBLAL rem=0 (h=0); weight for h is 0 in both
      {:ok, res} = Modcheck.check("938063", "55065201")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.status == :passed
      assert c2.remainder == 0
      assert c2.status == :failed
    end

    test "applies SCSUBTAB substitution for both checks" do
      {:ok, res} = Modcheck.check("938600", "42368003")
      assert res.valid?
      assert [c1, c2] = res.checks
      assert c1.effective_sort_code == "938611"
      assert c2.effective_sort_code == "938611"
      assert c1.status == :passed
      assert c2.status == :passed
    end
  end

  describe "Exception 6 (foreign currency accounts)" do
    test "bypasses checks when a in 4..8 and g == h" do
      for a <- 4..8 do
        acct = "#{a}1011166"
        {:ok, res} = Modcheck.check("200915", acct)
        assert res.valid? == true
        assert res.checked? == false
        assert res.reason == :foreign_currency_account
        assert Enum.all?(res.checks, &(&1.status == :skipped))
      end
    end

    test "does not bypass when a is outside 4..8 or g != h" do
      # a = 3, g = h = 6 -> normal checks run (and fail for this arbitrary number)
      {:ok, res_a3} = Modcheck.check("200915", "31011166")
      assert res_a3.checked? == true
      assert res_a3.reason != :foreign_currency_account

      # a = 4, g != h -> normal checks run
      {:ok, res_gh} = Modcheck.check("200915", "41011167")
      assert res_gh.checked? == true
      assert res_gh.reason != :foreign_currency_account
    end

    test "handles single-row Exception 6 in custom table" do
      {:ok, table} =
        Table.load(
          valacdos_content: "200000 200000 MOD11 0 0 0 0 0 0 0 7 6 5 4 3 2 1 6\n",
          scsubtab_content: ""
        )

      {:ok, res_fc} = Modcheck.check("200000", "41011166", table: table)
      assert res_fc.valid? == true
      assert res_fc.checked? == false
      assert res_fc.reason == :foreign_currency_account

      {:ok, res_std} = Modcheck.check("200000", "11011167", table: table)
      assert res_std.checked? == true
    end
  end

  describe "Exception 7 (zeroise u-b when g = 9)" do
    test "uses original weights when g != 9 and zeroises u-b when g = 9" do
      {:ok, res_g9} = Modcheck.check("772798", "99345694")
      assert res_g9.valid?
      assert [c1] = res_g9.checks
      assert Enum.take(c1.weights, 8) == [0, 0, 0, 0, 0, 0, 0, 0]

      {:ok, res_fail} = Modcheck.check("772798", "99345684")
      refute res_fail.valid?
      assert [c2] = res_fail.checks
      assert Enum.take(c2.weights, 8) == [0, 0, 1, 2, 5, 3, 6, 4]
    end
  end

  describe "Exception 8 (substitute sort code with 090126)" do
    test "uses 090126 for check purposes only" do
      {:ok, res} = Modcheck.check("086090", "06774744")
      assert res.valid?
      assert res.sort_code == "086090"
      assert [c1] = res.checks
      assert c1.effective_sort_code == "090126"
      assert c1.status == :passed
    end
  end

  describe "Exception 10 & 11" do
    test "fails when both Exception 10 and Exception 11 fail" do
      {:ok, res} = Modcheck.check("871427", "46238511")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.status == :failed
      assert c2.status == :failed
    end
  end

  describe "Exception 12 & 13 (including negative weight -1)" do
    test "handles negative weight -1 and fails when both checks fail" do
      # 11104102 passes MOD10 and has MOD11 remainder 1; 11104104 fails both MOD11 and MOD10
      {:ok, res} = Modcheck.check("074456", "11104104")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.status == :failed
      assert c2.status == :failed
      assert List.last(c1.weights) == -1
      assert List.last(c2.weights) == -1
    end

    test "handles MOD11 + MOD11 Exception 12/13 (sort code 230580)" do
      # 230580 has MOD11 (Ex 12, a weight 2) and MOD11 (Ex 13, a weight 5)
      # Account 10000009: with a*2 + h*1 = 2 + 9 = 11 -> passes check 1
      {:ok, r1} = Modcheck.check("230580", "10000009")
      assert r1.valid?
      assert [c1, c2] = r1.checks
      assert c1.status == :passed
      assert c2.status == :skipped

      # Account 10000006: check 1 -> 2+6=8 (fail), check 2 -> 5+6=11 (pass)
      {:ok, r2} = Modcheck.check("230580", "10000006")
      assert r2.valid?
      assert [c1b, c2b] = r2.checks
      assert c1b.status == :failed
      assert c2b.status == :passed
    end
  end

  describe "Exception 14 (Coutts)" do
    test "fails immediately on second check when 8th digit is not 0, 1, or 9" do
      # 00000192 fails check 1 (21+2=23, rem 1) and h=2 is not in [0, 1, 9]
      {:ok, res} = Modcheck.check("180002", "00000192")
      refute res.valid?
      assert [c1, c2] = res.checks
      assert c1.status == :failed
      assert c2.status == :failed
      assert c2.total == nil
      assert c2.note =~ "not 0, 1, or 9"
    end

    test "runs shifted second check for h=1 and h=9 and fails if shifted check fails" do
      # 00000191: check 1 total = 3+18+1 = 22 -> passes check 1!
      # 00000291: check 1 total = 6+18+1 = 25 (fail); shifted 00000029 -> 4+9 = 13 (fail)
      {:ok, res_fail} = Modcheck.check("180002", "00000291")
      refute res_fail.valid?
      assert [c1, c2] = res_fail.checks
      assert c1.status == :failed
      assert c2.status == :failed
      assert c2.effective_account_number == "00000029"
      assert c2.total == 13
      assert c2.remainder == 2

      # 00000199: check 1 total = 3+18+9 = 30 (fail); shifted 00000019 -> 2+9 = 11 (pass!)
      {:ok, res_pass} = Modcheck.check("180002", "00000199")
      assert res_pass.valid?
      assert [_, c2p] = res_pass.checks
      assert c2p.status == :passed
      assert c2p.effective_account_number == "00000019"
    end
  end
end
