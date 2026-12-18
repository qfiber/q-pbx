defmodule QPBX.Fax.LimitedTest do
  use ExUnit.Case, async: false
  alias QPBX.Fax.{Limited, MailCheck}

  @tag :tmp_dir
  test "a limited program gets none of the app's environment", %{tmp_dir: dir} do
    System.put_env("QPBX_CLOAK_KEY_TEST", "secret")
    on_exit(fn -> System.delete_env("QPBX_CLOAK_KEY_TEST") end)
    {out, 0} = Limited.run(["env"], 256 * 1024 * 1024, 10)
    refute out =~ "QPBX_CLOAK_KEY_TEST"
    assert out =~ "TMPDIR="
    assert out =~ "PATH="
    assert File.dir?(dir)
  end

  @tag :tmp_dir
  test "the mail check's answer may name only files in its own folder", %{tmp_dir: dir} do
    script = Path.join(dir, "check.py")

    File.write!(script, """
    #!/usr/bin/python3
    import json, sys
    json.dump({"from": "a@b.test", "files": [{"path": "/etc/hostname", "name": "x.pdf"}]},
              open(sys.argv[2], "w"))
    """)

    File.chmod!(script, 0o755)

    Application.put_env(
      :qpbx,
      QPBX.Fax,
      Keyword.put(Application.get_env(:qpbx, QPBX.Fax), :mail_check_script, script)
    )

    on_exit(fn ->
      Application.put_env(
        :qpbx,
        QPBX.Fax,
        Keyword.delete(Application.get_env(:qpbx, QPBX.Fax), :mail_check_script)
      )
    end)

    assert {:error, {:mail_check, 1, "named a file outside its folder"}} =
             MailCheck.Script.check("mail", "198.51.100.1", "mx.test", "a@b.test")
  end
end
