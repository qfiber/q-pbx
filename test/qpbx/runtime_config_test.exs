defmodule QPBX.RuntimeConfigTest do
  # What config/runtime.exs makes of a server's environment.
  use ExUnit.Case, async: false
  alias QPBX.Web.Health.Checks

  @env %{
    "QPBX_SIP_BASE_DOMAIN" => "pbx.example.test",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "QPBX_FS_ESL_PASSWORD" => "x",
    "QPBX_FS_CURL_PASSWORD" => "x",
    "QPBX_MAIL_FROM" => "a@example.test",
    "QPBX_SMTP_HOST" => "localhost",
    "DATABASE_URL" => "ecto://a:b@localhost/c",
    "QPBX_CLOAK_KEY" => Base.encode64(String.duplicate("k", 32))
  }

  defp config(env) do
    env = Map.merge(@env, env)
    before = Map.new(env, fn {name, _} -> {name, System.get_env(name)} end)
    System.put_env(env)

    try do
      Config.Reader.read!("config/runtime.exs", env: :prod)[:qpbx]
    after
      System.put_env(before)
    end
  end

  # Health as it is judged: FreeSWITCH and Kamailio count only where they are configured.
  defp telephony(config) do
    health = config[QPBX.Web.Health]

    {config[QPBX.Telephony][:esl], health[:freeswitch][:event_socket],
     health[:kamailio][:jsonrpc_url], config[QPBX.Edge][:jsonrpc_urls]}
  end

  test "a directory runs without FreeSWITCH and Kamailio, and its health does not miss them" do
    config = config(%{"QPBX_DIRECTORY" => "true"})
    assert config[QPBX.Directory][:enabled]
    assert telephony(config) == {false, [], nil, []}
    assert {:not_configured, _} = Checks.freeswitch(event_socket: [])
    assert {:not_configured, _} = Checks.kamailio(jsonrpc_url: nil)
  end

  test "any other server drives and checks both" do
    config = config(%{})
    refute config[QPBX.Directory][:enabled]
    url = "http://127.0.0.1:5071/RPC"
    assert telephony(config) == {true, [{"127.0.0.1", 8021}], url, [url]}
  end
end
