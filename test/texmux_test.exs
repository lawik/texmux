defmodule TexmuxTest do
  use ExUnit.Case

  @session_prefix "texmux_integ_"

  setup do
    session = @session_prefix <> random_id()

    on_exit(fn ->
      System.cmd("tmux", ["kill-session", "-t", session], stderr_to_stdout: true)
    end)

    {:ok, conn} = Texmux.start_link(session: session, new_session: true, size: {200, 50})
    on_exit(fn -> safe_stop(conn) end)

    %{conn: conn, session: session}
  end

  describe "session management" do
    test "list_sessions returns the current session", %{conn: conn, session: session} do
      {:ok, sessions} = Texmux.list_sessions(conn)

      assert Enum.any?(sessions, &String.contains?(&1, session))
    end

    test "rename_session changes the session name", %{conn: conn} do
      new_name = "renamed_#{random_id()}"
      assert :ok = Texmux.rename_session(conn, new_name)

      {:ok, sessions} = Texmux.list_sessions(conn)
      assert Enum.any?(sessions, &String.contains?(&1, new_name))
    end
  end

  describe "window management" do
    test "new_window creates a window", %{conn: conn} do
      {:ok, _} = Texmux.new_window(conn, name: "test-win")

      {:ok, windows} = Texmux.list_windows(conn, format: "\#{window_name}")
      assert Enum.any?(windows, &(&1 == "test-win"))
    end

    test "new_window with detach doesn't switch", %{conn: conn} do
      # Get current window index
      {:ok, before} = Texmux.display_message(conn, "\#{window_index}")

      {:ok, _} = Texmux.new_window(conn, name: "bg-win", detach: true)

      {:ok, after_create} = Texmux.display_message(conn, "\#{window_index}")
      assert before == after_create
    end

    test "list_windows returns windows", %{conn: conn} do
      {:ok, _} = Texmux.new_window(conn, name: "win-a")
      {:ok, _} = Texmux.new_window(conn, name: "win-b")

      {:ok, windows} = Texmux.list_windows(conn, format: "\#{window_name}")
      assert length(windows) >= 3
    end

    test "rename_window changes the window name", %{conn: conn} do
      assert :ok = Texmux.rename_window(conn, "renamed-win")

      {:ok, windows} = Texmux.list_windows(conn, format: "\#{window_name}")
      assert Enum.any?(windows, &(&1 == "renamed-win"))
    end

    test "select_window switches windows", %{conn: conn} do
      {:ok, _} = Texmux.new_window(conn, name: "other")

      # Go back to first window
      assert :ok = Texmux.select_window(conn, target: "0")

      {:ok, idx} = Texmux.display_message(conn, "\#{window_index}")
      assert idx == "0"
    end

    test "kill_window removes a window", %{conn: conn} do
      {:ok, _} = Texmux.new_window(conn, name: "doomed")

      {:ok, before} = Texmux.list_windows(conn, format: "\#{window_name}")
      assert "doomed" in before

      assert :ok = Texmux.kill_window(conn, target: "doomed")

      {:ok, after_kill} = Texmux.list_windows(conn, format: "\#{window_name}")
      refute "doomed" in after_kill
    end
  end

  describe "pane management" do
    test "split_window creates a new pane", %{conn: conn} do
      {:ok, before} = Texmux.list_panes(conn, format: "\#{pane_id}")

      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, after_split} = Texmux.list_panes(conn, format: "\#{pane_id}")
      assert length(after_split) == length(before) + 1
    end

    test "split_window vertical", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :vertical)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      assert length(panes) == 2
    end

    test "split_window with detach doesn't switch active pane", %{conn: conn} do
      {:ok, before_id} = Texmux.display_message(conn, "\#{pane_id}")

      {:ok, _} = Texmux.split_window(conn, direction: :horizontal, detach: true)

      {:ok, after_id} = Texmux.display_message(conn, "\#{pane_id}")
      assert before_id == after_id
    end

    test "list_panes returns pane info", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)
      {:ok, _} = Texmux.split_window(conn, direction: :vertical)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      assert length(panes) == 3
    end

    test "select_pane switches active pane", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      first_pane = List.first(panes)

      assert :ok = Texmux.select_pane(conn, target: first_pane)

      {:ok, active} = Texmux.display_message(conn, "\#{pane_id}")
      assert active == first_pane
    end

    test "resize_pane changes pane dimensions", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      # Resize by width
      assert :ok = Texmux.resize_pane(conn, direction: :left, adjustment: 5)
    end

    test "resize_pane with absolute size", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      first = List.first(panes)

      assert :ok = Texmux.resize_pane(conn, target: first, width: 40)
    end

    test "kill_pane removes a pane", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      assert length(panes) == 2

      target = List.last(panes)
      assert :ok = Texmux.kill_pane(conn, target: target)

      {:ok, after_kill} = Texmux.list_panes(conn, format: "\#{pane_id}")
      assert length(after_kill) == 1
    end
  end

  describe "send_keys and output" do
    test "send_keys sends input to a pane", %{conn: conn} do
      Texmux.subscribe(conn)

      assert :ok = Texmux.send_keys(conn, "echo texmux_test_marker Enter")

      assert_receive {:texmux_notification, {:output, _pane, _data}}, 3000
      # We should eventually see our marker in the output
      collect_output_until(fn output -> output =~ "texmux_test_marker" end, 3000)
    end

    test "send_text sends literal text", %{conn: conn} do
      assert :ok = Texmux.send_text(conn, "hello from texmux")
    end

    test "send_keys to specific pane", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      target = List.first(panes)

      assert :ok = Texmux.send_keys(conn, "echo targeted Enter", target: target)
    end
  end

  describe "capture_pane" do
    test "captures pane contents", %{conn: conn} do
      # Send something first
      :ok = Texmux.send_keys(conn, "echo capture_test_marker Enter")
      Process.sleep(500)

      {:ok, content} = Texmux.capture_pane(conn)
      assert is_binary(content)
    end

    test "captures specific pane", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      {:ok, panes} = Texmux.list_panes(conn, format: "\#{pane_id}")
      target = List.first(panes)

      {:ok, content} = Texmux.capture_pane(conn, target: target)
      assert is_binary(content)
    end
  end

  describe "display_message" do
    test "returns formatted tmux info", %{conn: conn, session: session} do
      {:ok, name} = Texmux.display_message(conn, "\#{session_name}")
      assert name == session
    end

    test "returns pane ID", %{conn: conn} do
      {:ok, pane_id} = Texmux.display_message(conn, "\#{pane_id}")
      assert pane_id =~ ~r/^%\d+$/
    end

    test "returns window ID", %{conn: conn} do
      {:ok, window_id} = Texmux.display_message(conn, "\#{window_id}")
      assert window_id =~ ~r/^@\d+$/
    end
  end

  describe "layout management" do
    test "select_layout applies a layout", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)
      {:ok, _} = Texmux.split_window(conn, direction: :vertical)

      assert :ok = Texmux.select_layout(conn, :tiled)
    end

    test "select_layout with even-horizontal", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      assert :ok = Texmux.select_layout(conn, :even_horizontal)
    end

    test "select_layout with even-vertical", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :vertical)

      assert :ok = Texmux.select_layout(conn, :even_vertical)
    end

    test "next_layout cycles layouts", %{conn: conn} do
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      assert :ok = Texmux.next_layout(conn)
    end
  end

  describe "refresh_client" do
    test "sets client size", %{conn: conn} do
      assert :ok = Texmux.refresh_client(conn, size: {120, 40})
    end
  end

  describe "kill_session" do
    test "kills the session", %{session: _session} do
      session2 = @session_prefix <> random_id()

      {:ok, conn2} = Texmux.start_link(session: session2, new_session: true, size: {80, 24})

      on_exit(fn ->
        System.cmd("tmux", ["kill-session", "-t", session2], stderr_to_stdout: true)
      end)

      assert :ok = Texmux.kill_session(conn2, target: session2)

      # Verify session is gone
      {output, _} =
        System.cmd("tmux", ["has-session", "-t", session2], stderr_to_stdout: true)

      assert output =~ "can't find session" or output =~ "no server" or output =~ "error"
    end
  end

  describe "notifications via subscribe" do
    test "receives window_add notification", %{conn: conn} do
      Texmux.subscribe(conn)

      {:ok, _} = Texmux.new_window(conn, name: "notify-test")

      assert_receive {:texmux_notification, {:window_add, _}}, 3000
    end

    test "receives window_renamed notification", %{conn: conn} do
      Texmux.subscribe(conn)

      :ok = Texmux.rename_window(conn, "new-name")

      assert_receive {:texmux_notification, {:window_renamed, _, "new-name"}}, 3000
    end

    test "receives layout_change notification", %{conn: conn} do
      Texmux.subscribe(conn)

      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      assert_receive {:texmux_notification, {:layout_change, _, _, _, _}}, 3000
    end
  end

  # Helpers

  defp random_id do
    :crypto.strong_rand_bytes(4) |> Base.encode16(case: :lower)
  end

  defp safe_stop(conn) do
    if Process.alive?(conn), do: Texmux.stop(conn)
  catch
    :exit, _ -> :ok
  end

  defp collect_output_until(check_fn, timeout) do
    collect_output_until(check_fn, timeout, "")
  end

  defp collect_output_until(check_fn, timeout, acc) do
    receive do
      {:texmux_notification, {:output, _pane, data}} ->
        new_acc = acc <> data

        if check_fn.(new_acc) do
          new_acc
        else
          collect_output_until(check_fn, timeout, new_acc)
        end
    after
      timeout -> acc
    end
  end
end
