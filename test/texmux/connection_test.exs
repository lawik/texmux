defmodule Texmux.ConnectionTest do
  use ExUnit.Case

  alias Texmux.Connection

  @session_prefix "texmux_test_"

  setup do
    session = @session_prefix <> random_id()

    on_exit(fn ->
      # Clean up any leftover test sessions
      System.cmd("tmux", ["kill-session", "-t", session], stderr_to_stdout: true)
    end)

    %{session: session}
  end

  describe "start_link/1 and stop/1" do
    test "starts and stops a connection with a new session", %{session: session} do
      {:ok, conn} = Connection.start_link(session: session, new_session: true, size: {80, 24})

      assert Connection.alive?(conn)
      assert Process.alive?(conn)

      Connection.stop(conn)
      refute Process.alive?(conn)
    end

    test "starts with custom size", %{session: session} do
      {:ok, conn} =
        Connection.start_link(session: session, new_session: true, size: {200, 50})

      assert Connection.alive?(conn)
      Connection.stop(conn)
    end

    test "can register with a name", %{session: session} do
      name = :"test_conn_#{random_id()}"

      {:ok, _conn} =
        Connection.start_link(session: session, new_session: true, size: {80, 24}, name: name)

      assert Connection.alive?(name)
      Connection.stop(name)
    end
  end

  describe "command/2" do
    setup %{session: session} do
      {:ok, conn} = Connection.start_link(session: session, new_session: true, size: {80, 24})
      on_exit(fn -> safe_stop(conn) end)
      %{conn: conn}
    end

    test "sends a command and gets a response", %{conn: conn} do
      {:ok, output} = Connection.command(conn, "list-sessions -F '\#{session_name}'")

      assert is_binary(output)
      assert String.length(output) > 0
    end

    test "returns error for invalid commands", %{conn: conn} do
      {:error, _output} = Connection.command(conn, "not-a-real-command")
    end

    test "handles multiple sequential commands", %{conn: conn, session: session} do
      {:ok, sessions} = Connection.command(conn, "list-sessions -F '\#{session_name}'")
      assert sessions =~ session

      {:ok, windows} = Connection.command(conn, "list-windows -F '\#{window_index}'")
      assert windows =~ "0"
    end
  end

  describe "subscribe/1 and notifications" do
    setup %{session: session} do
      {:ok, conn} = Connection.start_link(session: session, new_session: true, size: {80, 24})
      on_exit(fn -> safe_stop(conn) end)
      %{conn: conn}
    end

    test "receives output notifications", %{conn: conn} do
      Connection.subscribe(conn)

      # Send keys that produce output
      {:ok, _} = Connection.command(conn, "send-keys 'echo hello' Enter")

      # We should receive output notifications
      assert_receive {:texmux_notification, {:output, _pane_id, _data}}, 3000
    end

    test "receives window notifications", %{conn: conn} do
      Connection.subscribe(conn)

      {:ok, _} = Connection.command(conn, "new-window")

      assert_receive {:texmux_notification, {:window_add, _window_id}}, 3000
    end

    test "unsubscribe stops notifications", %{conn: conn} do
      Connection.subscribe(conn)
      Connection.unsubscribe(conn)

      {:ok, _} = Connection.command(conn, "send-keys 'echo test' Enter")

      refute_receive {:texmux_notification, _}, 500
    end
  end

  describe "send_command/2" do
    setup %{session: session} do
      {:ok, conn} = Connection.start_link(session: session, new_session: true, size: {80, 24})
      on_exit(fn -> safe_stop(conn) end)
      %{conn: conn}
    end

    test "sends a fire-and-forget command", %{conn: conn} do
      Connection.subscribe(conn)

      # Fire and forget
      :ok = Connection.send_command(conn, "send-keys 'echo fire' Enter")

      # Should still get output notification
      assert_receive {:texmux_notification, {:output, _pane_id, _data}}, 3000
    end
  end

  defp random_id do
    :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
  end

  defp safe_stop(conn) do
    if Process.alive?(conn), do: Connection.stop(conn)
  catch
    :exit, _ -> :ok
  end
end
