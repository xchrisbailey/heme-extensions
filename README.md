# Heme Extensions

Installable extensions for [Heme](https://heme.srcery.computer/), the native macOS launcher written in [Blood](https://blood-lang.org/).

Includes both **pure-Lua** extensions (zero dependencies, run on Heme's built-in Lua host) and **native Blood** extensions (compiled locally on install for fast file walking, fuzzy ranking, and parsing).

## Quick install

### Inside Heme (recommended)

Open Heme, type **`store`** (or open **Settings (`⌘,`) → Extensions → Browse Store**), pick an extension, and press **Install & Enable**.

### From the terminal

Install any extension with one command:

```sh
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- emoji
```

Install several at once, or all of them:

```sh
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- file-search jwt json-tools
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- --all
```

For Blood extensions, `install.sh` automatically compiles the binary locally when `blood` is installed. Then open **Heme Settings (`⌘,`) → Extensions**, click **Reload** if Heme is already running, and toggle on the extensions you installed.

## Extensions

### Native Blood

| Extension | ID | Commands (keyword) | Description |
|---|---|---|---|
| **Fast File Search** | `file-search` | Search Files (`files`) | Fuzzy file search across Desktop, Documents, and Downloads with in-memory indexing |
| **JWT Inspector** | `jwt` | Inspect JWT (`jwt`) | Decode JWT headers, payloads, and live expiration status locally |
| **JSON Tools** | `json-tools` | Inspect JSON (`json`), Format JSON | Validate, pretty-print, minify, and browse JSON keys or arrays |

### Pure Lua

| Extension | ID | Commands (keyword) | Description |
|---|---|---|---|
| **Emoji Picker** | `emoji` | Search Emoji (`emoji`) | Search and copy 270+ curated emoji by name, category, or mood |
| **Dev Utils** | `dev-utils` | Generate UUID & Tokens (`gen`), Encode, Decode & Hash (`enc`) | UUID v4, random hex/base64 tokens, Base64, URL encoding, SHA-256, MD5 |
| **Snippets** | `snippets` | Search Snippets (`snip`), New Snippet | Save, search, preview, and copy reusable text snippets |
| **SSH Hosts** | `ssh` | SSH Hosts (`ssh`) | Parse `~/.ssh/config` to launch SSH sessions or copy commands |
| **World Clock & Epoch** | `world-clock` | World Clock (`time`), Epoch & Date Converter (`epoch`) | Current times across cities + Unix timestamp / ISO-8601 conversion |
| **Colors** | `colors` | Color Converter & Palette (`color`) | Convert HEX, RGB, HSL, SwiftUI `Color`, or browse Tailwind & CSS colors |
| **Network Info** | `network` | Network Info (`net`) | Local IP, public IPv4, Wi-Fi SSID, gateway, MAC address, and DNS |
| **OpenCode** | `opencode` | OpenCode Sessions (`oc`), OpenCode Projects (`ocp`) | Search OpenCode sessions & projects, inspect details, or resume in Terminal |
| **T3 Code** | `t3code` | T3 Code Threads (`t3`), T3 Code Projects (`t3p`) | Search active T3 Code threads & projects, inspect linked PRs, or reveal workspaces |
| **Deadbolt** | `deadbolt` | Deadbolt Vault (`db`), Deadbolt Status (`dbstatus`) | Search Deadbolt items, inspect masked fields, copy secrets/OTP on demand, check status |
| **Apple Calendar** | `apple-calendar` | Upcoming Events (`cal`), Today's Schedule (`today`) | See today's schedule and upcoming events, and open meeting links (needs Heme 0.3.8) |
| **Apple Reminders** | `apple-reminders` | Reminders (`rem`), New Reminder (`nrem`), Reminder Lists (`remlists`) | View, complete, inspect, and create Apple Reminders |

## Configuration

Optional per-extension settings live in `~/.config/heme/config.toml`:

```toml
# Above every [section]. Used by SSH Hosts and OpenCode.
terminal = "Terminal" # or "Ghostty", "iTerm", etc.

[extensions.file-search]
roots = ["~/Desktop", "~/Documents", "~/Downloads", "~/dev"]

[extensions.world-clock]
zones = ["UTC", "America/Los_Angeles", "America/New_York", "Europe/London", "Asia/Tokyo"]

[extensions.deadbolt]
# vault = "personal"

[extensions.apple-calendar]
days = 14
```

## Contributing

Only Lua and Blood extensions are accepted.

1. Add a folder under `extensions/<id>/` with `extension.toml` and your Lua or Blood source (see [Heme's extension docs](https://heme.srcery.computer/docs/extensions/)).
2. Add your extension's entry to `extensions.json`. When you change an existing extension, raise its `version` there, or users are not offered the update.
3. Run the same checks as CI. They need Python 3.11 or later, Heme in `/Applications`, and `blood` for Blood extensions:

   ```sh
   python3 scripts/check_extensions.py static --base origin/main
   python3 scripts/check_extensions.py run
   ```

   `run` builds and starts every extension on your Mac, so read code you did not write first.
4. Open a pull request.

If you run a script with `sh -c` or `osascript -e`, keep the script a fixed string and pass data as separate arguments:

```lua
heme.run({ cmd = "/bin/sh", args = { "-c", 'echo "$1"', "sh", text } })
```

### Permissions

Every extension declares what it uses in `extension.toml`, above the first `[[commands]]`:

```toml
[permissions]
read = ["~/.ssh"]              # files and folders
write = []
run = ["/usr/bin/sqlite3"]     # programs, by full path
http = ["api.example.com"]     # sites for heme.http
env = ["XDG_DATA_HOME"]        # environment variables
terminal = ["ssh"]             # programs it may run in the user's terminal
launch = ["OpenCode"]          # apps it may open, or links such as "obsidian:"
network = false                # any network access, for Blood code and programs it runs
calendar = true                # heme.calendar_events, Lua only, Heme 0.3.8 and later
```

- Copy the same values to `permissions` in `extensions.json`. Leave out what you don't use; an empty table means the extension needs nothing.
- Reading its own folder, using its own data and cache folders, and reading `HOME` never need to be declared.
- For a path that people set themselves, use `"$setting:db_path"` or `"$env:XDG_DATA_HOME/app"`.
- If an extension can't work within limits, use only `full_access = "<why>"`.

Heme 0.3.5 and later enforce these, and run other programs in a sandbox. `open`, `osascript` and links between files don't work there, so return a [`terminal` or `launch` effect](https://github.com/xchrisbailey/heme/blob/main/docs/extensions.md#views) instead. Older versions reject those effects; `heme.version` is `nil` there. CI checks that the list matches the code as far as it can tell.

The checks catch mistakes and point out code that needs a closer look. They cannot prove that an extension is safe, so a person still reviews every pull request.

## License

MIT