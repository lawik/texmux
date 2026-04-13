defmodule Texmux.Protocol do
  @moduledoc """
  Pure functions for parsing and encoding the tmux control mode (CC mode) protocol.

  Tmux CC mode communicates over stdin/stdout with a line-based protocol:

  - Commands are sent as plain text lines
  - Responses are wrapped in `%begin`/`%end` (or `%error`) blocks
  - Asynchronous notifications are single lines starting with `%`
  - Non-printable characters in output are octal-escaped (`\\xxx`)
  """

  @type command_number :: non_neg_integer()
  @type timestamp :: non_neg_integer()

  @type guard :: %{
          timestamp: timestamp(),
          command_number: command_number(),
          flags: non_neg_integer()
        }

  @type notification ::
          {:output, pane_id :: String.t(), data :: String.t()}
          | {:layout_change, window_id :: String.t(), window_layout :: String.t(),
             visible_layout :: String.t(), flags :: String.t()}
          | {:window_add, window_id :: String.t()}
          | {:window_close, window_id :: String.t()}
          | {:window_renamed, window_id :: String.t(), name :: String.t()}
          | {:window_pane_changed, window_id :: String.t(), pane_id :: String.t()}
          | {:session_changed, session_id :: String.t(), name :: String.t()}
          | {:session_renamed, name :: String.t()}
          | {:session_window_changed, session_id :: String.t(), window_id :: String.t()}
          | {:sessions_changed}
          | {:pane_mode_changed, pane_id :: String.t()}
          | {:client_detached, client :: String.t()}
          | {:client_session_changed, client :: String.t(), session_id :: String.t(),
             name :: String.t()}
          | {:unlinked_window_add, window_id :: String.t()}
          | {:pause, pane_id :: String.t()}
          | {:continue, pane_id :: String.t()}
          | {:exit, reason :: String.t() | nil}
          | {:extended_output, pane_id :: String.t(), age :: String.t(), value :: String.t()}
          | {:subscription_changed, name :: String.t(), rest :: String.t()}

  @type line_result ::
          {:notification, notification()}
          | {:begin, guard()}
          | {:end, guard()}
          | {:error, guard()}
          | {:data, String.t()}

  @doc """
  Parses a single line from tmux CC mode output.

  Returns a tagged tuple indicating the line type.
  """
  @spec parse_line(String.t()) :: line_result()
  def parse_line("%begin " <> rest), do: {:begin, parse_guard(rest)}
  def parse_line("%end " <> rest), do: {:end, parse_guard(rest)}
  def parse_line("%error " <> rest), do: {:error, parse_guard(rest)}
  def parse_line("%" <> _ = line), do: {:notification, parse_notification(line)}
  def parse_line(line), do: {:data, line}

  @doc """
  Parses a guard line (the part after %begin/%end/%error).

  Format: `<timestamp> <command_number> <flags>`
  """
  @spec parse_guard(String.t()) :: guard()
  def parse_guard(text) do
    parts = String.split(text, " ", parts: 3)

    %{
      timestamp: String.to_integer(Enum.at(parts, 0, "0")),
      command_number: String.to_integer(Enum.at(parts, 1, "0")),
      flags: String.to_integer(Enum.at(parts, 2, "0"))
    }
  end

  @doc """
  Parses a notification line into a structured tuple.
  """
  @spec parse_notification(String.t()) :: notification()
  def parse_notification("%output " <> rest) do
    {pane_id, " " <> value} = split_first_token(rest)
    {:output, pane_id, unescape(value)}
  end

  def parse_notification("%layout-change " <> rest) do
    parts = String.split(rest, " ", parts: 4)

    {:layout_change, Enum.at(parts, 0), Enum.at(parts, 1), Enum.at(parts, 2, ""),
     Enum.at(parts, 3, "")}
  end

  def parse_notification("%window-add " <> window_id) do
    {:window_add, String.trim(window_id)}
  end

  def parse_notification("%window-close " <> window_id) do
    {:window_close, String.trim(window_id)}
  end

  def parse_notification("%window-renamed " <> rest) do
    {window_id, " " <> name} = split_first_token(rest)
    {:window_renamed, window_id, name}
  end

  def parse_notification("%window-pane-changed " <> rest) do
    {window_id, " " <> pane_id} = split_first_token(rest)
    {:window_pane_changed, window_id, String.trim(pane_id)}
  end

  def parse_notification("%session-changed " <> rest) do
    {session_id, " " <> name} = split_first_token(rest)
    {:session_changed, session_id, name}
  end

  def parse_notification("%session-renamed " <> name) do
    {:session_renamed, String.trim(name)}
  end

  def parse_notification("%session-window-changed " <> rest) do
    {session_id, " " <> window_id} = split_first_token(rest)
    {:session_window_changed, session_id, String.trim(window_id)}
  end

  def parse_notification("%sessions-changed" <> _) do
    {:sessions_changed}
  end

  def parse_notification("%pane-mode-changed " <> pane_id) do
    {:pane_mode_changed, String.trim(pane_id)}
  end

  def parse_notification("%client-detached " <> client) do
    {:client_detached, String.trim(client)}
  end

  def parse_notification("%client-session-changed " <> rest) do
    parts = String.split(rest, " ", parts: 3)
    {:client_session_changed, Enum.at(parts, 0), Enum.at(parts, 1), Enum.at(parts, 2, "")}
  end

  def parse_notification("%unlinked-window-add " <> window_id) do
    {:unlinked_window_add, String.trim(window_id)}
  end

  def parse_notification("%pause " <> pane_id) do
    {:pause, String.trim(pane_id)}
  end

  def parse_notification("%continue " <> pane_id) do
    {:continue, String.trim(pane_id)}
  end

  def parse_notification("%exit" <> rest) do
    reason = String.trim(rest)
    {:exit, if(reason == "", do: nil, else: reason)}
  end

  def parse_notification("%extended-output " <> rest) do
    case String.split(rest, " : ", parts: 2) do
      [prefix, value] ->
        {pane_id, " " <> age} = split_first_token(prefix)
        {:extended_output, pane_id, String.trim(age), unescape(value)}

      [_no_colon] ->
        {pane_id, " " <> age_and_value} = split_first_token(rest)
        {:extended_output, pane_id, String.trim(age_and_value), ""}
    end
  end

  def parse_notification("%subscription-changed " <> rest) do
    {name, " " <> remainder} = split_first_token(rest)
    {:subscription_changed, name, remainder}
  end

  def parse_notification("%" <> _ = line) do
    {:unknown_notification, line}
  end

  @doc """
  Unescapes octal sequences in tmux CC mode output.

  Tmux escapes non-printable characters and backslashes as octal `\\xxx`.
  For example: `\\012` is newline, `\\040` is space, `\\134` is backslash.
  """
  @spec unescape(String.t()) :: String.t()
  def unescape(text) do
    do_unescape(text, [])
  end

  defp do_unescape("", acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_unescape(<<"\\", a, b, c, rest::binary>>, acc)
       when a in ?0..?3 and b in ?0..?7 and c in ?0..?7 do
    byte = (a - ?0) * 64 + (b - ?0) * 8 + (c - ?0)
    do_unescape(rest, [byte | acc])
  end

  defp do_unescape(<<char, rest::binary>>, acc) do
    do_unescape(rest, [char | acc])
  end

  @doc """
  Escapes a string for sending to tmux (octal encoding of non-printable chars).
  """
  @spec escape(String.t()) :: String.t()
  def escape(text) do
    do_escape(text, [])
  end

  defp do_escape("", acc), do: acc |> Enum.reverse() |> IO.iodata_to_binary()

  defp do_escape(<<byte, rest::binary>>, acc) when byte < 32 or byte == 127 do
    octal =
      <<?\\, div(byte, 64) + ?0, div(rem(byte, 64), 8) + ?0, rem(byte, 8) + ?0>>

    do_escape(rest, [octal | acc])
  end

  defp do_escape(<<?\\, rest::binary>>, acc) do
    do_escape(rest, ["\\134" | acc])
  end

  defp do_escape(<<char, rest::binary>>, acc) do
    do_escape(rest, [char | acc])
  end

  @doc """
  Formats a tmux command for sending over CC mode (appends newline).
  """
  @spec format_command(String.t()) :: iodata()
  def format_command(command) do
    [command, "\n"]
  end

  defp split_first_token(text) do
    case String.split(text, " ", parts: 2) do
      [token, rest] -> {token, " " <> rest}
      [token] -> {token, ""}
    end
  end
end
