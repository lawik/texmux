defmodule Texmux.ProtocolTest do
  use ExUnit.Case, async: true

  alias Texmux.Protocol

  describe "parse_line/1" do
    test "parses %begin line" do
      assert {:begin, %{timestamp: 1_363_006_971, command_number: 2, flags: 1}} =
               Protocol.parse_line("%begin 1363006971 2 1")
    end

    test "parses %end line" do
      assert {:end, %{timestamp: 1_363_006_971, command_number: 2, flags: 1}} =
               Protocol.parse_line("%end 1363006971 2 1")
    end

    test "parses %error line" do
      assert {:error, %{timestamp: 1_363_006_971, command_number: 3, flags: 0}} =
               Protocol.parse_line("%error 1363006971 3 0")
    end

    test "parses notification lines" do
      assert {:notification, {:window_add, "@1"}} =
               Protocol.parse_line("%window-add @1")
    end

    test "parses data lines" do
      assert {:data, "0: ksh* (1 panes) [80x24]"} =
               Protocol.parse_line("0: ksh* (1 panes) [80x24]")
    end

    test "parses empty data line" do
      assert {:data, ""} = Protocol.parse_line("")
    end
  end

  describe "parse_guard/1" do
    test "parses guard with all fields" do
      assert %{timestamp: 1_000_000, command_number: 5, flags: 0} =
               Protocol.parse_guard("1000000 5 0")
    end

    test "parses guard with large numbers" do
      assert %{timestamp: 1_713_000_000, command_number: 100, flags: 0} =
               Protocol.parse_guard("1713000000 100 0")
    end
  end

  describe "parse_notification/1 - %output" do
    test "parses output with simple text" do
      assert {:output, "%0", "hello"} =
               Protocol.parse_notification("%output %0 hello")
    end

    test "parses output with escaped spaces" do
      assert {:output, "%0", "hello world"} =
               Protocol.parse_notification("%output %0 hello\\040world")
    end

    test "parses output with escaped newline" do
      assert {:output, "%0", "line1\nline2"} =
               Protocol.parse_notification("%output %0 line1\\012line2")
    end

    test "parses output with escaped backslash" do
      assert {:output, "%0", "path\\file"} =
               Protocol.parse_notification("%output %0 path\\134file")
    end

    test "parses output with multiple pane IDs" do
      assert {:output, "%15", "data"} =
               Protocol.parse_notification("%output %15 data")
    end
  end

  describe "parse_notification/1 - window notifications" do
    test "parses %window-add" do
      assert {:window_add, "@0"} =
               Protocol.parse_notification("%window-add @0")
    end

    test "parses %window-add with high ID" do
      assert {:window_add, "@42"} =
               Protocol.parse_notification("%window-add @42")
    end

    test "parses %window-close" do
      assert {:window_close, "@1"} =
               Protocol.parse_notification("%window-close @1")
    end

    test "parses %window-renamed" do
      assert {:window_renamed, "@0", "editor"} =
               Protocol.parse_notification("%window-renamed @0 editor")
    end

    test "parses %window-renamed with spaces in name" do
      assert {:window_renamed, "@0", "my window"} =
               Protocol.parse_notification("%window-renamed @0 my window")
    end

    test "parses %window-pane-changed" do
      assert {:window_pane_changed, "@0", "%2"} =
               Protocol.parse_notification("%window-pane-changed @0 %2")
    end
  end

  describe "parse_notification/1 - session notifications" do
    test "parses %session-changed" do
      assert {:session_changed, "$1", "main"} =
               Protocol.parse_notification("%session-changed $1 main")
    end

    test "parses %session-renamed" do
      assert {:session_renamed, "new-name"} =
               Protocol.parse_notification("%session-renamed new-name")
    end

    test "parses %session-window-changed" do
      assert {:session_window_changed, "$0", "@2"} =
               Protocol.parse_notification("%session-window-changed $0 @2")
    end

    test "parses %sessions-changed" do
      assert {:sessions_changed} =
               Protocol.parse_notification("%sessions-changed")
    end
  end

  describe "parse_notification/1 - layout" do
    test "parses %layout-change" do
      assert {:layout_change, "@0", "abc123,80x24,0,0,0", visible, _flags} =
               Protocol.parse_notification(
                 "%layout-change @0 abc123,80x24,0,0,0 abc123,80x24,0,0,0 *"
               )

      assert visible == "abc123,80x24,0,0,0"
    end
  end

  describe "parse_notification/1 - pane notifications" do
    test "parses %pane-mode-changed" do
      assert {:pane_mode_changed, "%0"} =
               Protocol.parse_notification("%pane-mode-changed %0")
    end
  end

  describe "parse_notification/1 - client notifications" do
    test "parses %client-detached" do
      assert {:client_detached, "/dev/pts/1"} =
               Protocol.parse_notification("%client-detached /dev/pts/1")
    end

    test "parses %client-session-changed" do
      assert {:client_session_changed, "/dev/pts/0", "$1", "other"} =
               Protocol.parse_notification("%client-session-changed /dev/pts/0 $1 other")
    end
  end

  describe "parse_notification/1 - control flow" do
    test "parses %exit without reason" do
      assert {:exit, nil} = Protocol.parse_notification("%exit")
    end

    test "parses %exit with reason" do
      assert {:exit, "server exited"} =
               Protocol.parse_notification("%exit server exited")
    end

    test "parses %pause" do
      assert {:pause, "%0"} = Protocol.parse_notification("%pause %0")
    end

    test "parses %continue" do
      assert {:continue, "%0"} = Protocol.parse_notification("%continue %0")
    end

    test "parses %unlinked-window-add" do
      assert {:unlinked_window_add, "@3"} =
               Protocol.parse_notification("%unlinked-window-add @3")
    end
  end

  describe "parse_notification/1 - extended output" do
    test "parses %extended-output" do
      assert {:extended_output, "%0", "500", "hello"} =
               Protocol.parse_notification("%extended-output %0 500 : hello")
    end
  end

  describe "parse_notification/1 - subscription" do
    test "parses %subscription-changed" do
      assert {:subscription_changed, "mywatch", rest} =
               Protocol.parse_notification("%subscription-changed mywatch $0 @1 0 %2 : value")

      assert rest =~ "$0"
    end
  end

  describe "unescape/1" do
    test "returns plain text unchanged" do
      assert Protocol.unescape("hello world") == "hello world"
    end

    test "unescapes octal newline" do
      assert Protocol.unescape("line1\\012line2") == "line1\nline2"
    end

    test "unescapes octal space" do
      assert Protocol.unescape("hello\\040world") == "hello world"
    end

    test "unescapes octal backslash" do
      assert Protocol.unescape("back\\134slash") == "back\\slash"
    end

    test "unescapes octal tab" do
      assert Protocol.unescape("col1\\011col2") == "col1\tcol2"
    end

    test "unescapes octal carriage return" do
      assert Protocol.unescape("line\\015end") == "line\rend"
    end

    test "unescapes null byte" do
      assert Protocol.unescape("before\\000after") == "before\0after"
    end

    test "handles multiple escapes in sequence" do
      assert Protocol.unescape("a\\040b\\012c\\040d") == "a b\nc d"
    end

    test "handles escape at end of string" do
      assert Protocol.unescape("end\\012") == "end\n"
    end

    test "handles escape at start of string" do
      assert Protocol.unescape("\\012start") == "\nstart"
    end

    test "returns empty string unchanged" do
      assert Protocol.unescape("") == ""
    end

    test "unescapes DEL character" do
      assert Protocol.unescape("\\177") == <<127>>
    end

    test "unescapes bell character" do
      assert Protocol.unescape("\\007") == <<7>>
    end

    test "unescapes escape character" do
      assert Protocol.unescape("\\033[0m") == "\e[0m"
    end

    test "handles mixed escaped and plain text" do
      input = "$ echo\\040hello\\012hello\\012$ "
      expected = "$ echo hello\nhello\n$ "
      assert Protocol.unescape(input) == expected
    end
  end

  describe "escape/1" do
    test "returns printable text unchanged" do
      assert Protocol.escape("hello world") == "hello world"
    end

    test "escapes newline" do
      assert Protocol.escape("line1\nline2") == "line1\\012line2"
    end

    test "escapes backslash" do
      assert Protocol.escape("back\\slash") == "back\\134slash"
    end

    test "escapes tab" do
      assert Protocol.escape("col1\tcol2") == "col1\\011col2"
    end

    test "escapes carriage return" do
      assert Protocol.escape("line\rend") == "line\\015end"
    end

    test "escapes null byte" do
      assert Protocol.escape("before\0after") == "before\\000after"
    end

    test "escapes DEL" do
      assert Protocol.escape(<<127>>) == "\\177"
    end

    test "returns empty string unchanged" do
      assert Protocol.escape("") == ""
    end

    test "round-trips with unescape" do
      original = "hello\nworld\ttab\\backslash\r\n"
      assert original == Protocol.unescape(Protocol.escape(original))
    end
  end

  describe "format_command/1" do
    test "appends newline" do
      assert IO.iodata_to_binary(Protocol.format_command("list-sessions")) == "list-sessions\n"
    end

    test "handles command with arguments" do
      cmd = "send-keys -t %0 'hello' Enter"
      assert IO.iodata_to_binary(Protocol.format_command(cmd)) == cmd <> "\n"
    end
  end
end
