-- Deadbolt password manager integration via the local `deadbolt` CLI.
-- Lists and inspects items with secrets masked; secrets and OTP codes are fetched only on explicit copy actions.

local resolved_bin = nil

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function expand_home(path)
  local home = heme.env("HOME") or ""
  if path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  return path
end

local function find_bin()
  if resolved_bin then return resolved_bin end
  local configured = type(heme.settings) == "table" and heme.settings.bin
  if type(configured) == "string" and configured ~= "" then
    resolved_bin = expand_home(configured)
    return resolved_bin
  end

  local home = heme.env("HOME") or ""
  local candidates = {
    home .. "/.local/bin/deadbolt",
    "/opt/homebrew/bin/deadbolt",
    "/usr/local/bin/deadbolt",
    "/Applications/Deadbolt.app/Contents/Helpers/deadbolt",
    "deadbolt",
  }

  for i = 1, #candidates do
    local res = heme.run({ cmd = candidates[i], args = { "--version" }, timeout = 3 })
    if res and res.status == 0 then
      resolved_bin = candidates[i]
      return resolved_bin
    end
  end
  return nil
end

local function run_deadbolt(args, timeout)
  local bin = find_bin()
  if not bin then
    return nil, "missing"
  end

  local full_args = {}
  local vault = type(heme.settings) == "table" and heme.settings.vault
  if type(vault) == "string" and vault ~= "" then
    full_args[#full_args + 1] = "-v"
    full_args[#full_args + 1] = vault
  end
  for i = 1, #args do
    full_args[#full_args + 1] = args[i]
  end

  local res, err = heme.run({ cmd = bin, args = full_args, timeout = timeout or 15 })
  if not res then
    return nil, "Failed to run deadbolt: " .. tostring(err)
  end
  return res
end

local function format_cli_error(res)
  if res.status == 3 then
    return "Deadbolt is locked — unlock Deadbolt.app first"
  elseif res.status == 4 then
    return "Deadbolt daemon refused request (check Touch ID or Deadbolt.app)"
  end
  local msg = trim(res.stderr)
  if msg == "" then msg = trim(res.stdout) end
  if msg == "" then msg = "deadbolt exited with status " .. tostring(res.status) end
  return msg
end

local function setup_page()
  return {
    view = {
      type = "detail",
      markdown = "# Deadbolt CLI not found\n\nInstall Deadbolt or set the CLI path in `~/.config/heme/config.toml`:\n\n```toml\n[extensions.deadbolt]\nbin = \"~/.local/bin/deadbolt\"\n# vault = \"personal\"\n```",
      actions = {
        { id = "open-app", title = "Open Deadbolt App" },
      },
    },
  }
end

local function open_deadbolt_app()
  local res, err = heme.run({ cmd = "/usr/bin/open", args = { "-a", "Deadbolt" }, timeout = 5 })
  if not res or res.status ~= 0 then
    return nil, err or (res and trim(res.stderr)) or "Deadbolt.app not found"
  end
  return true
end

local function parse_ls(stdout)
  local items = {}
  for line in (stdout .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    if trim(line) ~= "" then
      local parts = {}
      local start = 1
      while true do
        local tab = line:find("\t", start, true)
        if not tab then
          parts[#parts + 1] = line:sub(start)
          break
        end
        parts[#parts + 1] = line:sub(start, tab - 1)
        start = tab + 1
      end
      local id = trim(parts[1] or "")
      local label = trim(parts[2] or "")
      local extra = trim(parts[3] or "")
      if id ~= "" then
        items[#items + 1] = {
          id = id,
          label = label ~= "" and label or id,
          extra = extra,
        }
      end
    end
  end
  return items
end

local function render_items()
  local res, err = run_deadbolt({ "ls" }, 10)
  if not res then
    if err == "missing" then return setup_page() end
    error(err)
  end
  if res.status ~= 0 then
    return {
      view = {
        type = "detail",
        markdown = "# Deadbolt unavailable\n\n" .. format_cli_error(res),
        actions = {
          { id = "open-app", title = "Open Deadbolt App" },
          { id = "refresh-items", title = "Retry" },
        },
      },
    }
  end

  local entries = parse_ls(res.stdout)
  local list_items = {}
  for i = 1, #entries do
    local e = entries[i]
    local actions = {
      { id = "copy-secret:" .. e.id, title = "Copy Secret" },
      { id = "copy-otp:" .. e.id, title = "Copy One-Time Code (OTP)" },
      { id = "inspect:" .. e.id, title = "Inspect Item (Masked)" },
    }
    if e.extra ~= "" then
      actions[#actions + 1] = {
        id = "copy-extra",
        title = "Copy " .. e.extra,
        effects = {
          { type = "copy", text = e.extra },
          { type = "toast", message = "Copied " .. e.extra, tone = "success" },
          { type = "close" },
        },
      }
    end
    actions[#actions + 1] = { id = "open-app", title = "Open Deadbolt App" }
    actions[#actions + 1] = { id = "refresh-items", title = "Refresh" }

    list_items[#list_items + 1] = {
      id = e.id,
      title = e.label,
      subtitle = e.extra,
      icon = "key",
      accessory = e.id,
      keywords = { e.id, e.label, e.extra },
      actions = actions,
    }
  end

  return {
    view = {
      type = "list",
      placeholder = "Search Deadbolt items...",
      empty = "No items in Deadbolt vault",
      items = list_items,
    },
  }
end

local function render_item_detail(id)
  local res, err = run_deadbolt({ "show", id }, 10)
  if not res then
    return { effects = { { type = "toast", message = err or "Deadbolt unavailable", tone = "error" } } }
  end
  if res.status ~= 0 then
    return { effects = { { type = "toast", message = format_cli_error(res), tone = "error" } } }
  end

  local fields = {}
  local label = id
  local url = nil
  local has_otp = false
  local username = nil

  for line in (res.stdout .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    local k, v = line:match("^(%S+)%s+(.+)$")
    if k and v then
      v = trim(v)
      fields[#fields + 1] = { key = k, value = v }
      if k == "label" then label = v end
      if k == "url" and (v:sub(1, 7) == "http://" or v:sub(1, 8) == "https://") then url = v end
      if k == "otp" or k == "totp" then has_otp = true end
      if k == "username" or k == "email" then username = v end
    end
  end

  local md_lines = { "# " .. label, "", "| Field | Value |", "|---|---|" }
  local metadata = {}
  for i = 1, #fields do
    local f = fields[i]
    md_lines[#md_lines + 1] = "| `" .. f.key .. "` | " .. f.value:gsub("|", "\\|") .. " |"
    if f.key == "type" or f.key == "id" then
      metadata[#metadata + 1] = { label = f.key:sub(1, 1):upper() .. f.key:sub(2), value = f.value }
    end
  end

  local actions = {
    { id = "copy-secret:" .. id, title = "Copy Secret" },
  }
  if has_otp then
    actions[#actions + 1] = { id = "copy-otp:" .. id, title = "Copy One-Time Code (OTP)" }
  end
  if username and username ~= "" then
    actions[#actions + 1] = {
      id = "copy-username",
      title = "Copy Username",
      effects = {
        { type = "copy", text = username },
        { type = "toast", message = "Copied username", tone = "success" },
        { type = "close" },
      },
    }
  end
  if url then
    actions[#actions + 1] = {
      id = "open-url",
      title = "Open URL",
      effects = { { type = "open", target = url } },
    }
  end
  actions[#actions + 1] = { id = "back", title = "Back", effects = { { type = "pop" } } }

  return {
    effects = {
      {
        type = "push",
        view = {
          type = "detail",
          markdown = table.concat(md_lines, "\n"),
          metadata = metadata,
          actions = actions,
        },
      },
    },
  }
end

local function render_status()
  local res, err = run_deadbolt({ "status", "--json" }, 10)
  if not res then
    if err == "missing" then return setup_page() end
    error(err)
  end
  if res.status ~= 0 then
    return {
      view = {
        type = "detail",
        markdown = "# Deadbolt Status\n\n" .. format_cli_error(res),
        actions = {
          { id = "open-app", title = "Open Deadbolt App" },
          { id = "refresh-status", title = "Refresh" },
        },
      },
    }
  end

  local parsed = heme.json_decode(res.stdout) or {}
  local st = type(parsed.status) == "table" and parsed.status or {}
  local unlocked = st.unlocked == true
  local state_label = unlocked and "Unlocked" or "Locked"

  local vaults_res = run_deadbolt({ "vault", "ls" }, 5)
  local tags_res = run_deadbolt({ "tags" }, 5)

  local lines = {
    "# Deadbolt — " .. state_label,
    "",
  }

  if vaults_res and vaults_res.status == 0 and trim(vaults_res.stdout) ~= "" then
    lines[#lines + 1] = "## Vaults"
    for line in (vaults_res.stdout .. "\n"):gmatch("([^\r\n]*)\r?\n") do
      local t = trim(line)
      if t ~= "" then
        lines[#lines + 1] = "- " .. t:gsub("\t", " · ")
      end
    end
    lines[#lines + 1] = ""
  end

  if tags_res and tags_res.status == 0 and trim(tags_res.stdout) ~= "" then
    lines[#lines + 1] = "## Tags"
    for line in (tags_res.stdout .. "\n"):gmatch("([^\r\n]*)\r?\n") do
      local tag, count = line:match("^([^\t]+)\t(%d+)")
      if tag then
        lines[#lines + 1] = "- `" .. trim(tag) .. "` (" .. count .. ")"
      end
    end
  end

  local metadata = {
    { label = "State", value = state_label },
    { label = "Unlock Method", value = tostring(st.unlock_method or "passphrase") },
    { label = "Touch ID", value = st.touch_id_enabled and "Enabled" or "Disabled" },
  }
  if st.clipboard_clear_secs then
    metadata[#metadata + 1] = { label = "Clipboard Clear", value = tostring(st.clipboard_clear_secs) .. "s" }
  end
  if st.peers ~= nil then
    metadata[#metadata + 1] = { label = "Peers Online", value = tostring(st.peers_online or 0) .. " / " .. tostring(st.peers) }
  end

  local actions = {
    { id = "open-app", title = "Open Deadbolt App" },
    { id = "sync", title = "Sync Vaults Now" },
  }
  if unlocked then
    actions[#actions + 1] = { id = "lock", title = "Lock Deadbolt" }
  end
  actions[#actions + 1] = { id = "refresh-status", title = "Refresh" }

  return {
    view = {
      type = "detail",
      markdown = table.concat(lines, "\n"),
      metadata = metadata,
      actions = actions,
    },
  }
end

function open(command, query_text)
  if command == "items" then
    return render_items()
  elseif command == "status" then
    return render_status()
  end
  error("Unknown command: " .. tostring(command))
end

function action(command, act, item)
  if act == "open-app" then
    local ok, err = open_deadbolt_app()
    if not ok then
      return { effects = { { type = "toast", message = err, tone = "error" } } }
    end
    return { effects = { { type = "close" } } }
  end

  if act == "refresh-items" then
    return render_items()
  end

  if act == "refresh-status" then
    return render_status()
  end

  if act == "lock" then
    local res, err = run_deadbolt({ "lock" }, 5)
    if not res or res.status ~= 0 then
      return { effects = { { type = "toast", message = err or format_cli_error(res), tone = "error" } } }
    end
    local reply = render_status()
    reply.effects = { { type = "toast", message = "Deadbolt locked", tone = "success" } }
    return reply
  end

  if act == "sync" then
    local res, err = run_deadbolt({ "sync" }, 20)
    if not res or res.status ~= 0 then
      return { effects = { { type = "toast", message = err or format_cli_error(res), tone = "error" } } }
    end
    local reply = render_status()
    reply.effects = { { type = "toast", message = "Sync complete", tone = "success" } }
    return reply
  end

  local secret_id = act:match("^copy%-secret:(.+)$")
  if secret_id then
    local res, err = run_deadbolt({ "get", secret_id }, 15)
    if not res then
      return { effects = { { type = "toast", message = err or "Deadbolt unavailable", tone = "error" } } }
    end
    if res.status ~= 0 then
      return { effects = { { type = "toast", message = format_cli_error(res), tone = "error" } } }
    end
    local value = res.stdout:gsub("\r?\n$", "")
    return {
      effects = {
        { type = "copy", text = value },
        { type = "toast", message = "Copied secret", tone = "success" },
        { type = "close" },
      },
    }
  end

  local otp_id = act:match("^copy%-otp:(.+)$")
  if otp_id then
    local res, err = run_deadbolt({ "code", otp_id }, 15)
    if not res then
      return { effects = { { type = "toast", message = err or "Deadbolt unavailable", tone = "error" } } }
    end
    if res.status ~= 0 then
      return { effects = { { type = "toast", message = format_cli_error(res), tone = "error" } } }
    end
    local code = trim(res.stdout)
    return {
      effects = {
        { type = "copy", text = code },
        { type = "toast", message = "Copied OTP: " .. code, tone = "success" },
        { type = "close" },
      },
    }
  end

  local inspect_id = act:match("^inspect:(.+)$")
  if inspect_id then
    return render_item_detail(inspect_id)
  end

  return {}
end