# Heme Extensions

Installable extensions for [Heme](https://heme.srcery.computer/), the native macOS launcher written in Blood.

Every extension in this repository is written in pure Lua and runs on Heme's built-in Lua host with no extra runtimes to install.

## Quick install

Install any extension with one command:

```sh
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- emoji
```

Install several at once, or all of them:

```sh
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- emoji dev-utils snippets
curl -fsSL https://raw.githubusercontent.com/xchrisbailey/heme-extensions/main/install.sh | sh -s -- --all
```

Then open **Heme Settings (`⌘,`) → Extensions**, click **Reload** if Heme is already running, and toggle on the extensions you installed.

## Extensions

| Extension | ID | Commands (keyword) | Description |
|---|---|---|---|
| **Emoji Picker** | `emoji` | Search Emoji (`emoji`) | Search and copy 200+ curated emoji by name, category, or mood |
| **Dev Utils** | `dev-utils` | Generate UUID & Tokens (`gen`), Encode, Decode & Hash (`enc`) | UUID v4, random hex/base64 tokens, Base64, URL encoding, SHA-256, MD5 |
| **Snippets** | `snippets` | Search Snippets (`snip`), New Snippet | Save, search, preview, and copy reusable text snippets |
| **SSH Hosts** | `ssh` | SSH Hosts (`ssh`) | Parse `~/.ssh/config` to launch SSH sessions or copy commands |
| **World Clock & Epoch** | `world-clock` | World Clock (`time`), Epoch & Date Converter (`epoch`) | Current times across cities + Unix timestamp / ISO-8601 conversion |
| **Colors** | `colors` | Color Converter & Palette (`color`) | Convert HEX, RGB, HSL, SwiftUI `Color`, or browse Tailwind & CSS colors |
| **Network Info** | `network` | Network Info (`net`) | Local IP, public IPv4, Wi-Fi SSID, gateway, MAC address, and DNS |

## Configuration

Optional per-extension settings live in `~/.config/heme/config.toml`:

```toml
[extensions.ssh]
terminal = "Terminal" # or "Ghostty", "iTerm", etc.

[extensions.world-clock]
zones = ["UTC", "America/Los_Angeles", "America/New_York", "Europe/London", "Asia/Tokyo"]
```

## Contributing

1. Add a folder under `extensions/<id>/` with `extension.toml` and `main.lua` (see [Heme's extension docs](https://heme.srcery.computer/docs/extensions/)).
2. Add your extension's entry to `extensions.json`.
3. Test it against Heme's Lua host:
   ```sh
   /Applications/Heme.app/Contents/MacOS/heme --extension-host lua extensions/<id>
   ```
4. Open a pull request.

## License

MIT