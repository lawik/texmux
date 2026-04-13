defmodule Texmux.Connection do
  @moduledoc """
  GenServer managing a tmux control mode (CC mode) connection via a port.

  Starts `tmux -CC` as a child process, sends commands over stdin,
  and parses responses and notifications from stdout.

  ## Usage

      {:ok, conn} = Texmux.Connection.start_link(session: "my-session")
      {:ok, output} = Texmux.Connection.command(conn, "list-windows")
      Texmux.Connection.subscribe(conn)  # receive notifications as messages

  ## Notifications

  Subscribers receive messages in the form `{:texmux_notification, notification}`.
  """

  use GenServer

  alias Texmux.Protocol

  require Logger

  @type option ::
          {:session, String.t()}
          | {:tmux_path, String.t()}
          | {:socket, String.t()}
          | {:name, GenServer.name()}
          | {:new_session, boolean()}
          | {:size, {pos_integer(), pos_integer()}}

  @type command_result :: {:ok, String.t()} | {:error, String.t()}

  defmodule State do
    @moduledoc false
    defstruct [
      :port,
      :buffer,
      :current_block,
      :command_number,
      :pending_commands,
      :subscribers,
      :exit_reason
    ]
  end

  # Client API

  @doc """
  Starts a connection to tmux in CC mode.

  ## Options

    * `:session` - Session name to attach to or create (required)
    * `:tmux_path` - Path to tmux binary (default: "tmux")
    * `:socket` - Socket name for `-L` flag (optional)
    * `:new_session` - If true, create a new session instead of attaching (default: false)
    * `:size` - Initial terminal size as `{width, height}` (optional, used with new sessions)
    * `:name` - GenServer name registration (optional)
  """
  @spec start_link([option()]) :: GenServer.on_start()
  def start_link(opts) do
    gen_opts = if opts[:name], do: [name: opts[:name]], else: []
    GenServer.start_link(__MODULE__, opts, gen_opts)
  end

  @doc """
  Sends a command to tmux and waits for the response.

  Returns `{:ok, output}` on success or `{:error, output}` on failure.
  """
  @spec command(GenServer.server(), String.t(), timeout()) :: command_result()
  def command(server, command, timeout \\ 5000) do
    GenServer.call(server, {:command, command}, timeout)
  end

  @doc """
  Subscribes the calling process to receive notification messages.

  Notifications arrive as `{:texmux_notification, notification}` messages.
  """
  @spec subscribe(GenServer.server()) :: :ok
  def subscribe(server) do
    GenServer.call(server, {:subscribe, self()})
  end

  @doc """
  Unsubscribes the calling process from notifications.
  """
  @spec unsubscribe(GenServer.server()) :: :ok
  def unsubscribe(server) do
    GenServer.call(server, {:unsubscribe, self()})
  end

  @doc """
  Sends a command without waiting for a response (fire and forget).
  """
  @spec send_command(GenServer.server(), String.t()) :: :ok
  def send_command(server, command) do
    GenServer.cast(server, {:send_command, command})
  end

  @doc """
  Checks if the connection is alive and the tmux process is running.
  """
  @spec alive?(GenServer.server()) :: boolean()
  def alive?(server) do
    GenServer.call(server, :alive?)
  catch
    :exit, _ -> false
  end

  @doc """
  Gracefully stops the connection.
  """
  @spec stop(GenServer.server()) :: :ok
  def stop(server) do
    GenServer.stop(server)
  end

  # Server callbacks

  @impl true
  def init(opts) do
    session = Keyword.fetch!(opts, :session)
    tmux = Keyword.get(opts, :tmux_path, "tmux")
    new_session = Keyword.get(opts, :new_session, false)

    tmux_cmd = build_tmux_command(tmux, opts, session, new_session)

    # Use `script` to allocate a PTY for tmux, same approach as interactive_cmd.
    # tmux CC mode needs a PTY even though it communicates via stdin/stdout.
    script = System.find_executable("script") || raise "script command not found"

    port =
      Port.open({:spawn_executable, script}, [
        :binary,
        :exit_status,
        :use_stdio,
        {:args, ["-qfc", tmux_cmd, "/dev/null"]},
        {:line, 16_384}
      ])

    state = %State{
      port: port,
      buffer: "",
      current_block: nil,
      command_number: 0,
      pending_commands: %{},
      subscribers: MapSet.new(),
      exit_reason: nil
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:command, command}, from, %State{} = state) do
    next_number = state.command_number + 1
    Port.command(state.port, Protocol.format_command(command))

    pending = Map.put(state.pending_commands, next_number, {from, []})

    {:noreply, %{state | command_number: next_number, pending_commands: pending}}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    Process.monitor(pid)
    {:reply, :ok, %{state | subscribers: MapSet.put(state.subscribers, pid)}}
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    {:reply, :ok, %{state | subscribers: MapSet.delete(state.subscribers, pid)}}
  end

  def handle_call(:alive?, _from, state) do
    {:reply, state.exit_reason == nil, state}
  end

  @impl true
  def handle_cast({:send_command, command}, state) do
    Port.command(state.port, Protocol.format_command(command))
    {:noreply, %{state | command_number: state.command_number + 1}}
  end

  @impl true
  def handle_info({port, {:data, {:eol, line}}}, %State{port: port} = state) do
    {:noreply, process_line(line, state)}
  end

  def handle_info({port, {:data, {:noeol, chunk}}}, %State{port: port} = state) do
    {:noreply, %{state | buffer: state.buffer <> chunk}}
  end

  def handle_info({port, {:exit_status, status}}, %State{port: port} = state) do
    reason = "tmux exited with status #{status}"

    # Reply to any pending commands with error
    for {_num, {from, _lines}} <- state.pending_commands do
      GenServer.reply(from, {:error, reason})
    end

    broadcast(state.subscribers, {:exit, reason})
    {:stop, :normal, %{state | exit_reason: reason, pending_commands: %{}}}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, %{state | subscribers: MapSet.delete(state.subscribers, pid)}}
  end

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, %State{port: port} = _state) do
    if Port.info(port) != nil do
      # Send detach to cleanly exit CC mode
      Port.command(port, Protocol.format_command("detach"))

      receive do
        {^port, {:exit_status, _}} -> :ok
      after
        1000 -> Port.close(port)
      end
    end

    :ok
  catch
    # Port may already be closed
    :error, _ -> :ok
  end

  # Private functions

  defp build_tmux_command(tmux, opts, session, new_session) do
    parts = [tmux, "-CC"]

    socket_parts = if opts[:socket], do: ["-L", opts[:socket]], else: []

    command_parts =
      if new_session do
        size_parts =
          case opts[:size] do
            {w, h} -> ["-x", to_string(w), "-y", to_string(h)]
            nil -> []
          end

        ["new-session", "-s", session] ++ size_parts
      else
        ["attach-session", "-t", session]
      end

    (parts ++ socket_parts ++ command_parts)
    |> Enum.map_join(" ", &shell_quote/1)
  end

  defp shell_quote(str), do: "'#{String.replace(str, "'", "'\\''")}'"

  defp process_line(raw_line, %State{buffer: buffer} = state) do
    line = buffer <> raw_line
    state = %{state | buffer: ""}

    parsed = Protocol.parse_line(line)

    case {parsed, state.current_block} do
      # Start of a response block
      {{:begin, guard}, nil} ->
        %{state | current_block: {guard, []}}

      # End of a response block (success)
      {{:end, _guard}, {_begin_guard, lines}} ->
        complete_block(state, :ok, lines)

      # End of a response block (error)
      {{:error, _guard}, {_begin_guard, lines}} ->
        complete_block(state, :error, lines)

      # Data line inside a block — treat ALL lines (including ones that look
      # like notifications) as data. tmux guarantees real notifications never
      # arrive between %begin and %end/%error, so anything here is command output.
      {_parsed, {guard, lines}} ->
        %{state | current_block: {guard, lines ++ [line]}}

      # Notification outside a block
      {{:notification, notification}, nil} ->
        handle_notification(notification, state)

      # Data line outside a block (ignore)
      {{:data, _data}, nil} ->
        state

      # Guard lines that don't match current state (ignore)
      _ ->
        state
    end
  end

  defp complete_block(state, status, lines) do
    output = Enum.join(lines, "\n")

    # Find the earliest pending command to reply to
    case find_earliest_pending(state.pending_commands) do
      {number, {from, _}} ->
        GenServer.reply(from, {status, output})

        %{
          state
          | current_block: nil,
            pending_commands: Map.delete(state.pending_commands, number)
        }

      nil ->
        %{state | current_block: nil}
    end
  end

  defp find_earliest_pending(pending) when map_size(pending) == 0, do: nil

  defp find_earliest_pending(pending) do
    Enum.min_by(pending, fn {number, _} -> number end)
  end

  defp handle_notification({:exit, reason}, state) do
    # Reply to any pending commands
    for {_num, {from, _lines}} <- state.pending_commands do
      GenServer.reply(from, {:error, "tmux exited: #{reason}"})
    end

    broadcast(state.subscribers, {:exit, reason})
    %{state | exit_reason: reason, pending_commands: %{}}
  end

  defp handle_notification(notification, state) do
    broadcast(state.subscribers, notification)
    state
  end

  defp broadcast(subscribers, notification) do
    for pid <- subscribers do
      send(pid, {:texmux_notification, notification})
    end
  end
end
