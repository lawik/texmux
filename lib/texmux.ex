defmodule Texmux do
  @moduledoc """
  High-level Elixir interface for tmux via control mode (CC mode).

  Provides functions for managing tmux sessions, windows, and panes
  through a persistent CC mode connection.

  ## Example

      # Start a connection (creates a new session)
      {:ok, conn} = Texmux.start_link(session: "dev", new_session: true, size: {200, 50})

      # Create windows and panes
      {:ok, _} = Texmux.new_window(conn, name: "editor")
      {:ok, _} = Texmux.split_window(conn, direction: :horizontal)

      # Send keys to a pane
      :ok = Texmux.send_keys(conn, "vim .", target: "%1")

      # Subscribe to output
      Texmux.subscribe(conn)
      # Receive {:texmux_notification, {:output, pane_id, data}} messages

      # Clean up
      Texmux.kill_session(conn)
      Texmux.stop(conn)
  """

  alias Texmux.Connection

  @type conn :: GenServer.server()

  @doc """
  Starts a tmux CC mode connection.

  See `Texmux.Connection.start_link/1` for options.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  defdelegate start_link(opts), to: Connection

  @doc """
  Stops the tmux CC mode connection.
  """
  @spec stop(conn()) :: :ok
  defdelegate stop(conn), to: Connection

  @doc """
  Subscribes the calling process to tmux notifications.
  """
  @spec subscribe(conn()) :: :ok
  defdelegate subscribe(conn), to: Connection

  @doc """
  Unsubscribes the calling process from tmux notifications.
  """
  @spec unsubscribe(conn()) :: :ok
  defdelegate unsubscribe(conn), to: Connection

  @doc """
  Checks if the connection is alive.
  """
  @spec alive?(conn()) :: boolean()
  defdelegate alive?(conn), to: Connection

  @doc """
  Sends a raw tmux command and returns the response.
  """
  @spec command(conn(), String.t(), timeout()) :: Connection.command_result()
  def command(conn, cmd, timeout \\ 5000) do
    Connection.command(conn, cmd, timeout)
  end

  # Session management

  @doc """
  Lists all sessions.

  Returns a list of session info strings formatted with the given format string,
  or a default format if none is provided.
  """
  @spec list_sessions(conn(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def list_sessions(conn, opts \\ []) do
    format = Keyword.get(opts, :format, "\#{session_id}: \#{session_name}")
    cmd = "list-sessions -F \"#{format}\""

    case command(conn, cmd) do
      {:ok, ""} -> {:ok, []}
      {:ok, output} -> {:ok, String.split(output, "\n", trim: true)}
      {:error, _} = err -> err
    end
  end

  @doc """
  Renames the current session.
  """
  @spec rename_session(conn(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def rename_session(conn, new_name, opts \\ []) do
    target = target_flag("-t", opts[:target])
    ok_command(conn, "rename-session #{target} #{shell_escape(new_name)}")
  end

  @doc """
  Kills a session.
  """
  @spec kill_session(conn(), keyword()) :: :ok | {:error, String.t()}
  def kill_session(conn, opts \\ []) do
    target = target_flag("-t", opts[:target])
    ok_command(conn, "kill-session #{target}")
  end

  # Window management

  @doc """
  Creates a new window.

  ## Options

    * `:name` - Window name
    * `:target` - Target session or window
    * `:command` - Shell command to run in the window
    * `:detach` - Don't make it the current window (default: false)
    * `:format` - Format string for return value
  """
  @spec new_window(conn(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def new_window(conn, opts \\ []) do
    parts =
      ["new-window"] ++
        flag("-n", opts[:name]) ++
        target_flags("-t", opts[:target]) ++
        quoted_flag("-F", opts[:format]) ++
        bool_flag("-d", opts[:detach]) ++
        trailing_arg(opts[:command])

    command(conn, Enum.join(parts, " "))
  end

  @doc """
  Lists windows.

  ## Options

    * `:target` - Target session
    * `:all` - List all windows on server (default: false)
    * `:format` - Format string
  """
  @spec list_windows(conn(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def list_windows(conn, opts \\ []) do
    parts =
      ["list-windows"] ++
        bool_flag("-a", opts[:all]) ++
        target_flags("-t", opts[:target]) ++
        quoted_flag("-F", opts[:format])

    case command(conn, Enum.join(parts, " ")) do
      {:ok, ""} -> {:ok, []}
      {:ok, output} -> {:ok, String.split(output, "\n", trim: true)}
      {:error, _} = err -> err
    end
  end

  @doc """
  Selects (switches to) a window.
  """
  @spec select_window(conn(), keyword()) :: :ok | {:error, String.t()}
  def select_window(conn, opts \\ []) do
    parts =
      ["select-window"] ++
        target_flags("-t", opts[:target]) ++
        bool_flag("-l", opts[:last]) ++
        bool_flag("-n", opts[:next]) ++
        bool_flag("-p", opts[:previous])

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Renames a window.
  """
  @spec rename_window(conn(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def rename_window(conn, new_name, opts \\ []) do
    target = target_flag("-t", opts[:target])
    ok_command(conn, "rename-window #{target} #{shell_escape(new_name)}")
  end

  @doc """
  Kills a window.
  """
  @spec kill_window(conn(), keyword()) :: :ok | {:error, String.t()}
  def kill_window(conn, opts \\ []) do
    parts =
      ["kill-window"] ++
        target_flags("-t", opts[:target]) ++
        bool_flag("-a", opts[:all_but])

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Moves a window to a different index.
  """
  @spec move_window(conn(), keyword()) :: :ok | {:error, String.t()}
  def move_window(conn, opts \\ []) do
    parts =
      ["move-window"] ++
        flag("-s", opts[:source]) ++
        target_flags("-t", opts[:destination])

    ok_command(conn, Enum.join(parts, " "))
  end

  # Pane management

  @doc """
  Splits a window to create a new pane.

  ## Options

    * `:direction` - `:horizontal` or `:vertical` (default: :vertical)
    * `:target` - Target pane to split
    * `:size` - Size in lines/columns or percentage string (e.g., "50%")
    * `:command` - Shell command to run
    * `:detach` - Don't make it the active pane
    * `:full` - Span full width/height
    * `:before` - Create pane to the left/above
    * `:format` - Format string for return value
  """
  @spec split_window(conn(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def split_window(conn, opts \\ []) do
    dir_flag =
      case Keyword.get(opts, :direction, :vertical) do
        :horizontal -> ["-h"]
        :vertical -> ["-v"]
      end

    parts =
      ["split-window"] ++
        dir_flag ++
        target_flags("-t", opts[:target]) ++
        flag("-l", opts[:size]) ++
        quoted_flag("-F", opts[:format]) ++
        bool_flag("-d", opts[:detach]) ++
        bool_flag("-f", opts[:full]) ++
        bool_flag("-b", opts[:before]) ++
        trailing_arg(opts[:command])

    command(conn, Enum.join(parts, " "))
  end

  @doc """
  Lists panes.

  ## Options

    * `:target` - Target window or session
    * `:all` - List all panes on server
    * `:session` - List all panes in session
    * `:format` - Format string
  """
  @spec list_panes(conn(), keyword()) :: {:ok, [String.t()]} | {:error, String.t()}
  def list_panes(conn, opts \\ []) do
    parts =
      ["list-panes"] ++
        bool_flag("-a", opts[:all]) ++
        bool_flag("-s", opts[:session]) ++
        target_flags("-t", opts[:target]) ++
        quoted_flag("-F", opts[:format])

    case command(conn, Enum.join(parts, " ")) do
      {:ok, ""} -> {:ok, []}
      {:ok, output} -> {:ok, String.split(output, "\n", trim: true)}
      {:error, _} = err -> err
    end
  end

  @doc """
  Selects (activates) a pane.

  ## Options

    * `:target` - Target pane
    * `:direction` - `:up`, `:down`, `:left`, `:right`
    * `:enable_input` - Enable input to the pane
    * `:disable_input` - Disable input to the pane
    * `:title` - Set pane title
  """
  @spec select_pane(conn(), keyword()) :: :ok | {:error, String.t()}
  def select_pane(conn, opts \\ []) do
    dir_flag =
      case opts[:direction] do
        :up -> ["-U"]
        :down -> ["-D"]
        :left -> ["-L"]
        :right -> ["-R"]
        nil -> []
      end

    parts =
      ["select-pane"] ++
        target_flags("-t", opts[:target]) ++
        dir_flag ++
        bool_flag("-e", opts[:enable_input]) ++
        bool_flag("-d", opts[:disable_input]) ++
        flag("-T", opts[:title])

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Resizes a pane.

  ## Options

    * `:target` - Target pane
    * `:width` - Absolute width (number or percentage string)
    * `:height` - Absolute height (number or percentage string)
    * `:direction` - Resize direction `:up`, `:down`, `:left`, `:right`
    * `:adjustment` - Number of cells to resize by (used with `:direction`)
    * `:zoom` - Toggle zoom
  """
  @spec resize_pane(conn(), keyword()) :: :ok | {:error, String.t()}
  def resize_pane(conn, opts \\ []) do
    dir_flag =
      case opts[:direction] do
        :up -> ["-U"]
        :down -> ["-D"]
        :left -> ["-L"]
        :right -> ["-R"]
        nil -> []
      end

    parts =
      ["resize-pane"] ++
        target_flags("-t", opts[:target]) ++
        dir_flag ++
        flag("-x", opts[:width]) ++
        flag("-y", opts[:height]) ++
        bool_flag("-Z", opts[:zoom]) ++
        trailing_arg(opts[:adjustment])

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Kills a pane.
  """
  @spec kill_pane(conn(), keyword()) :: :ok | {:error, String.t()}
  def kill_pane(conn, opts \\ []) do
    parts =
      ["kill-pane"] ++
        target_flags("-t", opts[:target]) ++
        bool_flag("-a", opts[:all_but])

    ok_command(conn, Enum.join(parts, " "))
  end

  # Key sending

  @doc """
  Sends keys to a pane.

  ## Options

    * `:target` - Target pane
    * `:literal` - Send as literal UTF-8 (no key name lookup)
  """
  @spec send_keys(conn(), String.t() | [String.t()], keyword()) :: :ok | {:error, String.t()}
  def send_keys(conn, keys, opts \\ []) do
    keys_str =
      case keys do
        keys when is_list(keys) -> Enum.join(keys, " ")
        key when is_binary(key) -> key
      end

    parts =
      ["send-keys"] ++
        target_flags("-t", opts[:target]) ++
        bool_flag("-l", opts[:literal]) ++
        [keys_str]

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Sends literal text to a pane (shortcut for `send_keys` with `literal: true`).
  """
  @spec send_text(conn(), String.t(), keyword()) :: :ok | {:error, String.t()}
  def send_text(conn, text, opts \\ []) do
    send_keys(conn, text, Keyword.put(opts, :literal, true))
  end

  # Capture and display

  @doc """
  Captures the contents of a pane.

  ## Options

    * `:target` - Target pane
    * `:start_line` - Start line (negative for history, "-" for start of history)
    * `:end_line` - End line ("-" for end of history)
    * `:escape` - Include escape sequences
    * `:join` - Join wrapped lines
    * `:preserve_trailing` - Preserve trailing spaces
  """
  @spec capture_pane(conn(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def capture_pane(conn, opts \\ []) do
    parts =
      ["capture-pane", "-p"] ++
        target_flags("-t", opts[:target]) ++
        flag("-S", opts[:start_line]) ++
        flag("-E", opts[:end_line]) ++
        bool_flag("-e", opts[:escape]) ++
        bool_flag("-J", opts[:join]) ++
        bool_flag("-N", opts[:preserve_trailing])

    command(conn, Enum.join(parts, " "))
  end

  @doc """
  Displays a message, returning the formatted output.

  Useful for querying tmux format variables.

  ## Options

    * `:target` - Target pane for format resolution
  """
  @spec display_message(conn(), String.t(), keyword()) :: {:ok, String.t()} | {:error, String.t()}
  def display_message(conn, message, opts \\ []) do
    parts =
      ["display-message", "-p"] ++
        target_flags("-t", opts[:target]) ++
        ["\"#{message}\""]

    command(conn, Enum.join(parts, " "))
  end

  # Layout management

  @doc """
  Selects a layout for the current window.

  Built-in layouts: `:even_horizontal`, `:even_vertical`, `:main_horizontal`,
  `:main_vertical`, `:tiled`

  ## Options

    * `:target` - Target pane/window
    * `:spread` - Spread panes evenly
  """
  @spec select_layout(conn(), atom() | String.t(), keyword()) :: :ok | {:error, String.t()}
  def select_layout(conn, layout, opts \\ []) do
    layout_str = layout_to_string(layout)

    parts =
      ["select-layout"] ++
        target_flags("-t", opts[:target]) ++
        bool_flag("-E", opts[:spread]) ++
        [layout_str]

    ok_command(conn, Enum.join(parts, " "))
  end

  @doc """
  Applies the next preset layout.
  """
  @spec next_layout(conn(), keyword()) :: :ok | {:error, String.t()}
  def next_layout(conn, opts \\ []) do
    parts = ["next-layout"] ++ target_flags("-t", opts[:target])
    ok_command(conn, Enum.join(parts, " "))
  end

  # Client management

  @doc """
  Refreshes the client. Used for control mode operations like setting size
  and subscribing to format changes.

  ## Options

    * `:size` - Set client size as `{width, height}`
    * `:flags` - Set client flags (e.g., "no-output", "pause-after=5")
  """
  @spec refresh_client(conn(), keyword()) :: :ok | {:error, String.t()}
  def refresh_client(conn, opts \\ []) do
    size_flag =
      case opts[:size] do
        {w, h} -> ["-C", "#{w}x#{h}"]
        nil -> []
      end

    parts =
      ["refresh-client"] ++
        size_flag ++
        flag("-f", opts[:flags])

    ok_command(conn, Enum.join(parts, " "))
  end

  # Helpers

  defp ok_command(conn, cmd) do
    case command(conn, String.trim(cmd)) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  defp flag(_flag, nil), do: []
  defp flag(f, value), do: [f, to_string(value)]

  defp quoted_flag(_flag, nil), do: []
  defp quoted_flag(f, value), do: [f, "\"#{value}\""]

  defp bool_flag(_flag, nil), do: []
  defp bool_flag(_flag, false), do: []
  defp bool_flag(f, true), do: [f]

  defp target_flags(_flag, nil), do: []
  defp target_flags(f, value), do: [f, to_string(value)]

  defp target_flag(_flag, nil), do: ""
  defp target_flag(flag, value), do: "#{flag} #{value}"

  defp trailing_arg(nil), do: []
  defp trailing_arg(value), do: [to_string(value)]

  defp shell_escape(str), do: "'#{String.replace(str, "'", "'\\''")}'"

  defp layout_to_string(:even_horizontal), do: "even-horizontal"
  defp layout_to_string(:even_vertical), do: "even-vertical"
  defp layout_to_string(:main_horizontal), do: "main-horizontal"
  defp layout_to_string(:main_vertical), do: "main-vertical"
  defp layout_to_string(:tiled), do: "tiled"
  defp layout_to_string(layout) when is_binary(layout), do: layout
end
