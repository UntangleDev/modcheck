defmodule Mix.Tasks.Modcheck.UpdateTest do
  use ExUnit.Case, async: false

  alias Mix.Tasks.Modcheck.Update

  @page_url "https://www.vocalink.com/tools/modulus-checking/"
  @valid_valacdos "089999 089999 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 1\n"
  @valid_scsubtab "938600 938611\n"

  @existing_valacdos "010004 016715 MOD11 0 0 0 0 0 0 8 7 6 5 4 3 2 1\n"
  @existing_scsubtab "938173 938017\n"
  @existing_metadata "%{spec_version: \"9.10\", updated_at: \"2026-01-01\"}\n"

  setup do
    previous_shell = Mix.shell()
    Mix.shell(Mix.Shell.Process)

    on_exit(fn ->
      Mix.shell(previous_shell)
    end)

    :ok
  end

  defp seed_existing_files(dir) do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "valacdos.txt"), @existing_valacdos)
    File.write!(Path.join(dir, "scsubtab.txt"), @existing_scsubtab)
    File.write!(Path.join(dir, "metadata.exs"), @existing_metadata)
  end

  defp assert_existing_files_preserved(dir) do
    assert File.read!(Path.join(dir, "valacdos.txt")) == @existing_valacdos
    assert File.read!(Path.join(dir, "scsubtab.txt")) == @existing_scsubtab
    assert File.read!(Path.join(dir, "metadata.exs")) == @existing_metadata
  end

  defp html_page(valacdos_href, scsubtab_href, version \\ "920") do
    """
    <html>
      <body>
        <a href="/media/spec/validating-account-numbers-uk-modulus-checking-v#{version}.pdf">Spec</a>
        <a href="#{valacdos_href}">Weights</a>
        <a href="#{scsubtab_href}">Subs</a>
      </body>
    </html>
    """
  end

  defp drain_shell_messages do
    receive do
      {:mix_shell, _type, [msg]} -> [msg | drain_shell_messages()]
    after
      0 -> []
    end
  end

  describe "resolve_and_validate_url/3" do
    test "accepts approved relative and absolute Vocalink HTTPS URLs" do
      assert {:ok, "https://www.vocalink.com/media/abc/valacdos.txt"} =
               Update.resolve_and_validate_url("/media/abc/valacdos.txt")

      assert {:ok, "https://www.vocalink.com/tools/modulus-checking/files/valacdos.txt"} =
               Update.resolve_and_validate_url("files/valacdos.txt")

      assert {:ok, "https://www.vocalink.com/tools/media/scsubtab.txt"} =
               Update.resolve_and_validate_url("../media/scsubtab.txt")

      assert {:ok, "https://www.vocalink.com/media/abc/valacdos.txt"} =
               Update.resolve_and_validate_url("//www.vocalink.com/media/abc/valacdos.txt")

      assert {:ok, "https://www.vocalink.com/media/abc/valacdos.txt"} =
               Update.resolve_and_validate_url("https://www.vocalink.com/media/abc/valacdos.txt")

      assert {:ok, "https://www.vocalink.com/media/abc/valacdos.txt"} =
               Update.resolve_and_validate_url(
                 "  HTTPS://WWW.VOCALINK.COM:443/media/abc/valacdos.txt#section  "
               )
    end

    test "rejects non-HTTPS, unapproved origins, userinfo, and malformed URLs" do
      rejected = [
        {"http://www.vocalink.com/media/valacdos.txt", "HTTPS"},
        {"ftp://www.vocalink.com/media/valacdos.txt", "HTTPS"},
        {"file:///etc/passwd", "HTTPS"},
        {"javascript:alert(1)", "scheme"},
        {"https://www.vocalink.com:8443/media/valacdos.txt", "not in approved origins"},
        {"https://evil.example/valacdos.txt", "not in approved origins"},
        {"https://cdn.vocalink.com/valacdos.txt", "not in approved origins"},
        {"https://vocalink.com/valacdos.txt", "not in approved origins"},
        {"https://www.vocalink.com.evil.example/valacdos.txt", "not in approved origins"},
        {"https://www.vocalink.com./media/valacdos.txt", "not in approved origins"},
        {"//evil.example/valacdos.txt", "not in approved origins"},
        {"https://user:pass@www.vocalink.com/valacdos.txt", "userinfo"},
        {"https://www.vocalink.com@evil.example/valacdos.txt", "userinfo"},
        {"https://evil.example\\@www.vocalink.com/valacdos.txt", "disallowed characters"},
        {"https://www.vocalink.com/valacdos.txt\r\nX-Injected: 1", "disallowed characters"},
        {"", "empty"},
        {"   ", "empty"}
      ]

      for {url, expected_fragment} <- rejected do
        assert {:error, reason} = Update.resolve_and_validate_url(url),
               "expected #{inspect(url)} to be rejected"

        assert reason =~ expected_fragment,
               "expected error for #{inspect(url)} (#{inspect(reason)}) to match #{inspect(expected_fragment)}"
      end

      assert {:error, reason} = Update.resolve_and_validate_url(:not_a_string)
      assert reason =~ "expected a string"

      assert {:error, base_err} = Update.resolve_and_validate_url("/valacdos.txt", "/relative")
      assert base_err =~ "absolute URI"
    end
  end

  describe "origin restriction during update/1" do
    @tag :tmp_dir
    test "downloads and installs from approved relative and absolute links", %{tmp_dir: dir} do
      seed_existing_files(dir)

      html =
        html_page(
          "files/valacdos.txt",
          "https://www.vocalink.com/media/sub/scsubtab.txt",
          "921"
        )

      requester = fn
        @page_url ->
          {:ok, {200, "OK", [], html}}

        "https://www.vocalink.com/tools/modulus-checking/files/valacdos.txt" ->
          {:ok, {200, "OK", [], @valid_valacdos}}

        "https://www.vocalink.com/media/sub/scsubtab.txt" ->
          {:ok, {200, "OK", [], @valid_scsubtab}}
      end

      assert {:ok, table} = Update.update(dir: dir, requester: requester)
      assert table.rule_count == 1
      assert table.substitution_count == 1
      assert File.read!(Path.join(dir, "valacdos.txt")) == @valid_valacdos
      assert File.read!(Path.join(dir, "scsubtab.txt")) == @valid_scsubtab
      assert File.read!(Path.join(dir, "metadata.exs")) =~ ~s(spec_version: "9.21")
    end

    @tag :tmp_dir
    test "rejects unapproved valacdos.txt URL without requesting it and preserves files", %{
      tmp_dir: dir
    } do
      seed_existing_files(dir)
      test_pid = self()

      html = html_page("https://evil.example/valacdos.txt", "/media/scsubtab.txt")

      requester = fn url ->
        send(test_pid, {:requested, url})

        case url do
          @page_url -> {:ok, {200, "OK", [], html}}
          other -> flunk("unexpected request to unapproved URL: #{other}")
        end
      end

      assert {:error, reason} = Update.update(dir: dir, requester: requester)
      assert reason =~ "rejected VALACDOS.txt URL"
      assert reason =~ "not in approved origins"
      assert_received {:requested, @page_url}
      refute_received {:requested, "https://evil.example/valacdos.txt"}
      assert_existing_files_preserved(dir)
    end

    @tag :tmp_dir
    test "rejects unapproved scsubtab.txt URL (including HTTP and protocol-relative) and preserves files",
         %{tmp_dir: dir} do
      for bad_href <- [
            "http://www.vocalink.com/media/scsubtab.txt",
            "//evil.example/scsubtab.txt",
            "https://www.vocalink.com:8443/media/scsubtab.txt"
          ] do
        seed_existing_files(dir)
        html = html_page("/media/valacdos.txt", bad_href)

        requester = fn
          @page_url -> {:ok, {200, "OK", [], html}}
          "https://www.vocalink.com/media/valacdos.txt" -> {:ok, {200, "OK", [], @valid_valacdos}}
          other -> flunk("unexpected request to rejected destination: #{other}")
        end

        assert {:error, reason} = Update.update(dir: dir, requester: requester)
        assert reason =~ "rejected SCSUBTAB.txt URL"
        assert_existing_files_preserved(dir)
      end
    end
  end

  describe "redirect validation during update/1" do
    @tag :tmp_dir
    test "follows approved relative and absolute redirects across redirect status codes", %{
      tmp_dir: dir
    } do
      seed_existing_files(dir)
      html = html_page("/media/v1/valacdos.txt", "/media/v1/scsubtab.txt")

      requester = fn
        @page_url ->
          {:ok, {200, "OK", [], html}}

        "https://www.vocalink.com/media/v1/valacdos.txt" ->
          {:ok, {302, "Found", [{~c"location", ~c"latest/valacdos.txt"}], ""}}

        "https://www.vocalink.com/media/v1/latest/valacdos.txt" ->
          {:ok,
           {307, "Temporary Redirect",
            [{"Location", "https://www.vocalink.com/media/final/valacdos.txt"}], ""}}

        "https://www.vocalink.com/media/final/valacdos.txt" ->
          {:ok, {200, "OK", [], @valid_valacdos}}

        "https://www.vocalink.com/media/v1/scsubtab.txt" ->
          {:ok, {308, "Permanent Redirect", [{~c"location", ~c"/media/final/scsubtab.txt"}], ""}}

        "https://www.vocalink.com/media/final/scsubtab.txt" ->
          {:ok, {200, "OK", [], @valid_scsubtab}}
      end

      assert {:ok, table} = Update.update(dir: dir, requester: requester)
      assert table.rule_count == 1
      assert File.read!(Path.join(dir, "valacdos.txt")) == @valid_valacdos
      assert File.read!(Path.join(dir, "scsubtab.txt")) == @valid_scsubtab
    end

    @tag :tmp_dir
    test "rejects redirects to unapproved origins or HTTP before following and preserves files",
         %{
           tmp_dir: dir
         } do
      for {status, location} <- [
            {301, "https://evil.example/valacdos.txt"},
            {302, "http://www.vocalink.com/media/valacdos.txt"},
            {303, "//evil.example/valacdos.txt"},
            {307, "https://www.vocalink.com:8443/media/valacdos.txt"},
            {308, "https://user:pass@www.vocalink.com/media/valacdos.txt"}
          ] do
        seed_existing_files(dir)
        html = html_page("/media/valacdos.txt", "/media/scsubtab.txt")

        requester = fn
          @page_url ->
            {:ok, {200, "OK", [], html}}

          "https://www.vocalink.com/media/valacdos.txt" ->
            {:ok, {status, "Redirect", [{~c"location", String.to_charlist(location)}], ""}}

          other ->
            flunk("followed unapproved redirect to: #{other}")
        end

        assert {:error, reason} = Update.update(dir: dir, requester: requester)
        assert reason =~ "rejected redirect"
        assert_existing_files_preserved(dir)
      end
    end

    @tag :tmp_dir
    test "rejects scsubtab redirect to unapproved origin and preserves files", %{tmp_dir: dir} do
      seed_existing_files(dir)
      html = html_page("/media/valacdos.txt", "/media/scsubtab.txt")

      requester = fn
        @page_url ->
          {:ok, {200, "OK", [], html}}

        "https://www.vocalink.com/media/valacdos.txt" ->
          {:ok, {200, "OK", [], @valid_valacdos}}

        "https://www.vocalink.com/media/scsubtab.txt" ->
          {:ok, {302, "Found", [{~c"location", ~c"https://attacker.example/scsubtab.txt"}], ""}}

        other ->
          flunk("followed unapproved redirect to: #{other}")
      end

      assert {:error, reason} = Update.update(dir: dir, requester: requester)
      assert reason =~ "rejected redirect"
      assert reason =~ "not in approved origins"
      assert_existing_files_preserved(dir)
    end

    @tag :tmp_dir
    test "rejects landing page redirect to unapproved origin and preserves files", %{tmp_dir: dir} do
      seed_existing_files(dir)

      requester = fn
        @page_url ->
          {:ok, {302, "Found", [{~c"location", ~c"https://evil.example/tools/"}], ""}}

        other ->
          flunk("followed unapproved landing page redirect to: #{other}")
      end

      assert {:error, reason} = Update.update(dir: dir, requester: requester)
      assert reason =~ "rejected redirect"
      assert_existing_files_preserved(dir)
    end

    @tag :tmp_dir
    test "rejects missing Location, multiple Locations, and excessive redirect loops", %{
      tmp_dir: dir
    } do
      seed_existing_files(dir)
      html = html_page("/media/valacdos.txt", "/media/scsubtab.txt")

      missing_loc = fn
        @page_url -> {:ok, {200, "OK", [], html}}
        "https://www.vocalink.com/media/valacdos.txt" -> {:ok, {302, "Found", [], ""}}
      end

      assert {:error, msg1} = Update.update(dir: dir, requester: missing_loc)
      assert msg1 =~ "missing Location header"
      assert_existing_files_preserved(dir)

      multi_loc = fn
        @page_url ->
          {:ok, {200, "OK", [], html}}

        "https://www.vocalink.com/media/valacdos.txt" ->
          {:ok, {302, "Found", [{"location", "/media/a.txt"}, {"Location", "/media/b.txt"}], ""}}
      end

      assert {:error, msg2} = Update.update(dir: dir, requester: multi_loc)
      assert msg2 =~ "multiple Location headers"
      assert_existing_files_preserved(dir)

      loop_requester = fn
        @page_url ->
          {:ok, {200, "OK", [], html}}

        "https://www.vocalink.com/media/valacdos.txt" ->
          {:ok, {302, "Found", [{~c"location", ~c"/media/valacdos.txt"}], ""}}
      end

      assert {:error, msg3} = Update.update(dir: dir, requester: loop_requester)
      assert msg3 =~ "too many redirects"
      assert_existing_files_preserved(dir)
    end
  end

  describe "empty weight table validation (Issue #3)" do
    @tag :tmp_dir
    test "rejects empty and whitespace-only valacdos.txt before reporting success or writing files",
         %{tmp_dir: dir} do
      for empty_body <- ["", "   \r\n\t\n  "], dry_run? <- [false, true] do
        seed_existing_files(dir)
        drain_shell_messages()

        html = html_page("/media/valacdos.txt", "/media/scsubtab.txt")

        requester = fn
          @page_url -> {:ok, {200, "OK", [], html}}
          "https://www.vocalink.com/media/valacdos.txt" -> {:ok, {200, "OK", [], empty_body}}
          "https://www.vocalink.com/media/scsubtab.txt" -> {:ok, {200, "OK", [], @valid_scsubtab}}
        end

        assert {:error, reason} = Update.update(dir: dir, dry_run: dry_run?, requester: requester)
        assert reason =~ "zero weight rules"

        output = drain_shell_messages() |> Enum.join("\n")
        refute output =~ "Validated Vocalink tables successfully"
        assert_existing_files_preserved(dir)
      end
    end

    @tag :tmp_dir
    test "accepts valid populated table during dry-run without overwriting installed files", %{
      tmp_dir: dir
    } do
      seed_existing_files(dir)
      drain_shell_messages()

      html = html_page("/media/valacdos.txt", "/media/scsubtab.txt")

      requester = fn
        @page_url -> {:ok, {200, "OK", [], html}}
        "https://www.vocalink.com/media/valacdos.txt" -> {:ok, {200, "OK", [], @valid_valacdos}}
        "https://www.vocalink.com/media/scsubtab.txt" -> {:ok, {200, "OK", [], ""}}
      end

      assert {:ok, table} = Update.update(dir: dir, dry_run: true, requester: requester)
      assert table.rule_count == 1
      assert table.substitution_count == 0

      output = drain_shell_messages() |> Enum.join("\n")
      assert output =~ "Validated Vocalink tables successfully"
      assert output =~ "Dry run enabled"
      assert_existing_files_preserved(dir)
    end
  end
end
