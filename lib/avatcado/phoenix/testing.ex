defmodule Avatcado.Phoenix.Testing do
  @moduledoc "Isolated helpers for ExUnit and Phoenix.ConnTest. No application environment changes."
  alias Avatcado.Phoenix, as: Integration
  alias Avatcado.Testing
  alias Plug.Conn

  @doc "Attach a mock client to a connection, check expectations and stop the mock on return."
  @spec with_conn(Conn.t(), (Testing.mock(), Conn.t() -> result)) :: result when result: term()
  def with_conn(conn, fun) do
    Testing.with_mock(fn mock ->
      fun.(mock, Integration.put_client(conn, Testing.client(mock)))
    end)
  end

  @doc "Sign the exact bytes that will be sent in a test. Use a disposable secret."
  @spec put_signature(Conn.t(), binary(), String.t(), pos_integer()) :: Conn.t()
  def put_signature(conn, raw, secret, now \\ System.system_time(:second)) do
    Enum.reduce(Testing.sign_webhook(raw, secret, now), conn, fn {key, value}, current ->
      Conn.put_req_header(current, key, value)
    end)
  end
end
