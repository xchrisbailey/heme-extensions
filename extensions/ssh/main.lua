local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function expand_home(path)
  local home = heme.env("HOME") or ""
  if path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  if path:sub(1, 1) ~= "/" then
    return home .. "/.ssh/" .. path
  end
  return path
end

local function parse_config(path, hosts, seen_files, depth)
  if depth > 4 or seen_files[path] then return end
  seen_files[path] = true

  local text = heme.read_file(path)
  if not text then return end

  local current = nil
  for raw_line in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    local line = trim(raw_line:gsub("#.*$", ""))
    if line ~= "" then
      local key, val = line:match("^(%S+)%s*[=%s]+(.+)$")
      if key and val then
        local k = key:lower()
        val = trim(val)
        if k == "include" then
          for pattern in val:gmatch("%S+") do
            -- Support direct file paths and simple dir/* globs.
            local full = expand_home(pattern)
            if full:find("%*") then
              local dir = full:match("^(.*)/[^/]+$")
              if dir then
                for _, entry in ipairs(heme.list_dir(dir) or {}) do
                  if entry.kind == "file" and entry.name:sub(1, 1) ~= "." then
                    parse_config(dir .. "/" .. entry.name, hosts, seen_files, depth + 1)
                  end
                end
              end
            else
              parse_config(full, hosts, seen_files, depth + 1)
            end
          end
        elseif k == "host" then
          current = {}
          for alias in val:gmatch("%S+") do
            if not alias:find("[%*%?%!]") then
              local entry = { alias = alias, hostname = nil, user = nil, port = nil }
              hosts[#hosts + 1] = entry
              current[#current + 1] = entry
            end
          end
          if #current == 0 then current = nil end
        elseif current then
          for i = 1, #current do
            if k == "hostname" and not current[i].hostname then
              current[i].hostname = val
            elseif k == "user" and not current[i].user then
              current[i].user = val
            elseif k == "port" and not current[i].port then
              current[i].port = val
            end
          end
        end
      end
    end
  end
end

local function load_hosts()
  local home = heme.env("HOME") or ""
  local config_path = home .. "/.ssh/config"
  local hosts = {}
  parse_config(config_path, hosts, {}, 0)

  -- Deduplicate by alias (first match wins, matching OpenSSH behavior).
  local dedup = {}
  local seen = {}
  for i = 1, #hosts do
    local h = hosts[i]
    if not seen[h.alias] then
      seen[h.alias] = true
      dedup[#dedup + 1] = h
    end
  end
  return dedup, config_path
end

-- Quoted for pasting into a shell. Control characters are escaped so they cannot act as key presses.
local function shell_quote(text)
  if text:find("%c") then
    return "$'" .. text:gsub("[\\']", "\\%0"):gsub("%c", function(c) return string.format("\\%03o", c:byte()) end) .. "'"
  end
  if text:find("^[%w_@%%+:,./][%w_@%%+:,./-]*$") then return text end
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

-- Kept constant: the alias is passed as an argument, so it can never become script code.
local TERMINAL_SCRIPT = [[
on run argv
  tell application "Terminal"
    activate
    do script "ssh -- " & quoted form of (item 1 of argv)
  end tell
end run]]

local function open_in_terminal(alias)
  -- Terminal types the command into a shell, where a character like Ctrl-U would escape the quotes.
  if alias:find("%c") then
    return nil, "Host alias contains control characters"
  end
  local terminal = type(heme.settings) == "table" and type(heme.settings.terminal) == "string" and heme.settings.terminal or "Terminal"

  local run
  if terminal == "Terminal" then
    run = { cmd = "/usr/bin/osascript", args = { "-e", TERMINAL_SCRIPT, "--", alias }, timeout = 10 }
  elseif terminal:lower() == "ghostty" then
    -- Ghostty does not handle ssh:// links, and ignores --args without -n when it is already open.
    run = { cmd = "/usr/bin/open", args = { "-na", terminal, "--args", "-e", "/usr/bin/ssh", "--", alias }, timeout = 10 }
  else
    run = { cmd = "/usr/bin/open", args = { "-a", terminal, "ssh://" .. alias }, timeout = 10 }
  end

  local res, err = heme.run(run)
  if not res or res.status ~= 0 then
    return nil, err or (res and res.stderr) or ("Failed to launch " .. terminal)
  end
  return true
end

function open(command, q)
  if command ~= "hosts" then
    error("Unknown command: " .. tostring(command))
  end

  local hosts, config_path = load_hosts()
  if #hosts == 0 then
    return {
      view = {
        type = "detail",
        markdown = "# No SSH hosts found\n\nAdd `Host` entries to `~/.ssh/config` and reopen this command.\n\n```sshconfig\nHost prod\n  HostName 10.0.0.12\n  User deploy\n```",
        actions = {
          { id = "reveal", title = "Reveal ~/.ssh", effects = { { type = "reveal", path = (heme.env("HOME") or "") .. "/.ssh" } } },
        },
      },
    }
  end

  local items = {}
  for i = 1, #hosts do
    local h = hosts[i]
    local target = h.hostname or h.alias
    local sub = h.user and (h.user .. "@" .. target) or target
    if h.port and h.port ~= "22" then
      sub = sub .. ":" .. h.port
    end
    local ssh_cmd = (h.alias:sub(1, 1) == "-" and "ssh -- " or "ssh ") .. shell_quote(h.alias)
    items[i] = {
      id = h.alias,
      title = h.alias,
      subtitle = sub,
      accessory = h.port and ("port " .. h.port) or "SSH",
      icon = "terminal",
      keywords = { h.alias, h.hostname or "", h.user or "" },
      actions = {
        { id = "connect", title = "Open SSH Session" },
        {
          id = "copy-cmd",
          title = "Copy ssh Command",
          effects = {
            { type = "copy", text = ssh_cmd },
            { type = "toast", message = "Copied " .. ssh_cmd, tone = "success" },
            { type = "close" },
          },
        },
        {
          id = "copy-host",
          title = "Copy HostName",
          effects = {
            { type = "copy", text = target },
            { type = "toast", message = "Copied " .. target, tone = "success" },
          },
        },
        {
          id = "open-config",
          title = "Open ~/.ssh/config",
          effects = { { type = "open", target = config_path }, { type = "close" } },
        },
      },
    }
  end

  return {
    view = {
      type = "list",
      placeholder = "Search SSH hosts...",
      empty = "No matching hosts",
      items = items,
    },
  }
end

function action(command, act, item)
  if command == "hosts" and act == "connect" then
    if type(item) ~= "string" or item == "" then
      error("Missing host alias")
    end
    local ok, err = open_in_terminal(item)
    if not ok then
      return { effects = { { type = "toast", message = tostring(err), tone = "error" } } }
    end
    return { effects = { { type = "close" } } }
  end
  error("Unknown action: " .. tostring(act))
end