-- OpenCode sessions and projects straight from OpenCode's local SQLite database.
-- Opened read-only; supports both session_v2 (current) and legacy session tables.

local LIMIT = 200
local session_table_cache = nil

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function expand_home(path)
  local home = heme.env("HOME") or ""
  if path:sub(1, 2) == "~/" then
    return home .. path:sub(2)
  end
  if path == "~" then return home end
  return path
end

local function short_home(path)
  if type(path) ~= "string" or path == "" then return "" end
  local home = heme.env("HOME") or ""
  if home ~= "" and (path == home or path:sub(1, #home + 1) == home .. "/") then
    return "~" .. path:sub(#home + 1)
  end
  return path
end

local function basename(path)
  if type(path) ~= "string" or path == "" then return "" end
  local trimmed = path:gsub("/+$", "")
  return trimmed:match("([^/]+)$") or trimmed
end

local function database_path()
  local configured = type(heme.settings) == "table" and heme.settings.db_path
  if type(configured) == "string" and configured ~= "" then
    return expand_home(configured)
  end
  local data_home = heme.env("XDG_DATA_HOME")
  if not data_home or data_home == "" then
    data_home = (heme.env("HOME") or "") .. "/.local/share"
  end
  return data_home .. "/opencode/opencode.db"
end

local function sql_quote(text)
  return "'" .. tostring(text):gsub("%z", ""):gsub("'", "''") .. "'"
end

local function sql_like(word)
  return sql_quote("%" .. word:gsub("[\\%%_]", "\\%0") .. "%") .. " escape '\\'"
end

-- Quoted for pasting into a shell. Control characters are escaped so they cannot act as key presses.
local function shell_quote(text)
  text = tostring(text)
  if text:find("%c") then
    return "$'" .. text:gsub("[\\']", "\\%0"):gsub("%c", function(c) return string.format("\\%03o", c:byte()) end) .. "'"
  end
  return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function query_db(sql)
  local run, err = heme.run({
    cmd = "/usr/bin/sqlite3",
    args = { "-init", "/dev/null", "-readonly", "-json", "-cmd", ".timeout 2000", database_path(), sql },
    timeout = 5,
  })
  if not run then return nil, "Could not run sqlite3: " .. tostring(err) end
  if run.status ~= 0 then
    if run.stderr:find("unable to open", 1, true) then
      return nil, "missing"
    end
    return nil, trim(run.stderr) ~= "" and trim(run.stderr) or "sqlite3 failed"
  end
  if run.stdout:match("^%s*$") then return {} end
  local rows, decode_err = heme.json_decode(run.stdout)
  if not rows then return nil, "Failed to decode sqlite3 JSON: " .. tostring(decode_err) end
  return rows
end

local function detect_session_table()
  if session_table_cache then return session_table_cache end
  local rows, err = query_db("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('session_v2', 'session');")
  if not rows then return nil, err end
  local has_v2, has_v1 = false, false
  for i = 1, #rows do
    if rows[i].name == "session_v2" then has_v2 = true end
    if rows[i].name == "session" then has_v1 = true end
  end
  if has_v2 then
    session_table_cache = "session_v2"
  elseif has_v1 then
    session_table_cache = "session"
  else
    return nil, "No OpenCode session table found in database"
  end
  return session_table_cache
end

local function relative_time(ms)
  local ts = tonumber(ms)
  if not ts or ts <= 0 then return "" end
  if ts > 100000000000 then ts = math.floor(ts / 1000) end
  local diff = math.floor(heme.now()) - ts
  if diff < 0 then diff = 0 end
  if diff < 60 then return "just now" end
  if diff < 3600 then return math.floor(diff / 60) .. "m ago" end
  if diff < 86400 then return math.floor(diff / 3600) .. "h ago" end
  if diff < 86400 * 30 then return math.floor(diff / 86400) .. "d ago" end
  if diff < 86400 * 365 then return math.floor(diff / (86400 * 30)) .. "mo ago" end
  return math.floor(diff / (86400 * 365)) .. "y ago"
end

local function format_model(raw)
  if type(raw) ~= "string" or raw == "" then return "" end
  local parsed = heme.json_decode(raw)
  if type(parsed) == "table" and type(parsed.id) == "string" then
    if type(parsed.variant) == "string" and parsed.variant ~= "" then
      return parsed.id .. " (" .. parsed.variant .. ")"
    end
    return parsed.id
  end
  return raw
end

local function format_tokens(n)
  local num = tonumber(n) or 0
  if num >= 1000000 then return string.format("%.1fM", num / 1000000) end
  if num >= 1000 then return string.format("%.1fK", num / 1000) end
  return tostring(math.floor(num))
end

local function setup_page()
  return {
    view = {
      type = "detail",
      markdown = "# OpenCode database not found\n\nExpected OpenCode's database at:\n\n`" .. short_home(database_path()) .. "`\n\nRun OpenCode at least once, or configure a custom path in `~/.config/heme/config.toml`:\n\n```toml\n[extensions.opencode]\ndb_path = \"~/.local/share/opencode/opencode.db\"\nterminal = \"Terminal\"\n```",
      actions = {
        { id = "site", title = "Open opencode.ai", effects = { { type = "open", target = "https://opencode.ai" } } },
      },
    },
  }
end

-- Kept constant: the folder and session id are passed as arguments, so they can never become script code.
local TERMINAL_SCRIPT = [[
on run argv
  set cmd to "opencode"
  if item 2 of argv is not "" then set cmd to cmd & " -s " & quoted form of (item 2 of argv)
  if item 1 of argv is not "" then set cmd to "cd " & quoted form of (item 1 of argv) & " && " & cmd
  tell application "Terminal"
    activate
    do script cmd
  end tell
end run]]

local SHELL_SCRIPT = [[
if [ -n "$1" ]; then cd "$1" || exit; fi
if [ -n "$2" ]; then exec opencode -s "$2"; fi
exec opencode]]

local function open_in_terminal(dir, session_id)
  dir = type(dir) == "string" and dir or ""
  session_id = session_id or ""
  -- Terminal types the command into a shell, where a character like Ctrl-U would escape the quotes.
  if dir:find("%c") or session_id:find("%c") then
    return nil, "Project folder or session ID contains control characters"
  end
  local terminal = type(heme.settings) == "table" and type(heme.settings.terminal) == "string" and heme.settings.terminal ~= "" and heme.settings.terminal or "Terminal"

  local run
  if terminal == "Terminal" then
    run = { cmd = "/usr/bin/osascript", args = { "-e", TERMINAL_SCRIPT, "--", dir, session_id }, timeout = 10 }
  else
    -- Without -n, open drops --args when the terminal is already running.
    run = {
      cmd = "/usr/bin/open",
      args = { "-na", terminal, "--args", "-e", "/bin/sh", "-lc", SHELL_SCRIPT, "sh", dir, session_id },
      timeout = 10,
    }
  end

  local res, err = heme.run(run)
  if not res or res.status ~= 0 then
    return nil, err or (res and trim(res.stderr)) or ("Failed to launch " .. terminal)
  end
  return true
end

local function open_desktop_app()
  local configured = type(heme.settings) == "table" and heme.settings.app
  local candidates = {}
  if type(configured) == "string" and configured ~= "" then
    candidates[#candidates + 1] = configured
  end
  candidates[#candidates + 1] = "OpenCode"
  candidates[#candidates + 1] = "OpenCode Dev"

  for i = 1, #candidates do
    local res = heme.run({ cmd = "/usr/bin/open", args = { "-a", candidates[i] }, timeout = 5 })
    if res and res.status == 0 then
      return true, candidates[i]
    end
  end
  return nil, "OpenCode desktop app not found"
end

local function session_cmd(row)
  local dir = type(row.directory) == "string" and row.directory ~= "" and row.directory or nil
  if dir then
    return "cd " .. shell_quote(dir) .. " && opencode -s " .. shell_quote(row.id)
  end
  return "opencode -s " .. shell_quote(row.id)
end

local function session_item(row)
  local title = trim(row.title)
  if title == "" then title = row.slug or row.id end
  local dir = short_home(row.directory or "")
  local model = format_model(row.model)
  local subtitle_parts = {}
  if dir ~= "" then subtitle_parts[#subtitle_parts + 1] = dir end
  if model ~= "" then subtitle_parts[#subtitle_parts + 1] = model end
  local subtitle = table.concat(subtitle_parts, " · ")

  local actions = {
    { id = "resume:" .. row.id, title = "Resume in Terminal" },
    { id = "inspect:" .. row.id, title = "Inspect Session" },
    { id = "open-app", title = "Open OpenCode App" },
    { id = "copy-cmd", title = "Copy Resume Command", effects = {
      { type = "copy", text = session_cmd(row) },
      { type = "toast", message = "Copied resume command", tone = "success" },
      { type = "close" },
    } },
    { id = "copy-id", title = "Copy Session ID", effects = {
      { type = "copy", text = row.id },
      { type = "toast", message = "Copied session ID", tone = "success" },
      { type = "close" },
    } },
  }
  if type(row.directory) == "string" and row.directory ~= "" then
    actions[#actions + 1] = {
      id = "reveal",
      title = "Reveal Project in Finder",
      effects = { { type = "reveal", path = row.directory } },
    }
  end

  return {
    id = row.id,
    title = title,
    subtitle = subtitle,
    icon = "bubble.left.and.bubble.right",
    accessory = relative_time(row.time_updated),
    keywords = { row.id, basename(row.directory or ""), dir, model },
    actions = actions,
  }
end

local function fetch_sessions(search_text, project_id)
  local tbl, err = detect_session_table()
  if not tbl then return nil, err end

  local clauses = { "s.parent_id IS NULL", "s.time_archived IS NULL" }
  if project_id and project_id ~= "" then
    clauses[#clauses + 1] = "s.project_id = " .. sql_quote(project_id)
  end
  if type(search_text) == "string" then
    for word in search_text:gmatch("%S+") do
      local pat = sql_like(word)
      clauses[#clauses + 1] = "(coalesce(s.title, '') LIKE " .. pat ..
        " OR coalesce(s.directory, '') LIKE " .. pat ..
        " OR s.id LIKE " .. pat .. ")"
    end
  end

  local sql = "SELECT s.id, s.project_id, s.slug, s.directory, s.title, s.agent, s.model, " ..
    "s.cost, s.tokens_input, s.tokens_output, s.summary_files, s.summary_additions, s.summary_deletions, " ..
    "s.time_created, s.time_updated " ..
    "FROM " .. tbl .. " s WHERE " .. table.concat(clauses, " AND ") ..
    " ORDER BY s.time_updated DESC LIMIT " .. tostring(LIMIT) .. ";"

  return query_db(sql)
end

local function fetch_session_by_id(id)
  local tbl, err = detect_session_table()
  if not tbl then return nil, err end
  local sql = "SELECT s.id, s.project_id, s.slug, s.directory, s.title, s.agent, s.model, " ..
    "s.cost, s.tokens_input, s.tokens_output, s.tokens_reasoning, s.tokens_cache_read, " ..
    "s.summary_files, s.summary_additions, s.summary_deletions, s.time_created, s.time_updated " ..
    "FROM " .. tbl .. " s WHERE s.id = " .. sql_quote(id) .. " LIMIT 1;"
  local rows, qerr = query_db(sql)
  if not rows then return nil, qerr end
  return rows[1]
end

local function render_sessions(search_text)
  local rows, err = fetch_sessions(search_text, nil)
  if not rows then
    if err == "missing" then return setup_page() end
    error(err)
  end
  local items = {}
  for i = 1, #rows do
    items[#items + 1] = session_item(rows[i])
  end
  return {
    view = {
      type = "list",
      placeholder = "Search OpenCode sessions...",
      empty = "No matching OpenCode sessions",
      items = items,
    },
  }
end

local function render_projects()
  local tbl, err = detect_session_table()
  if not tbl then
    if err == "missing" then return setup_page() end
    error(err)
  end

  local sql = "SELECT p.id, p.worktree, p.name, p.vcs, p.time_updated, p.time_active, " ..
    "(SELECT count(*) FROM " .. tbl .. " s WHERE s.project_id = p.id AND s.parent_id IS NULL AND s.time_archived IS NULL) AS session_count " ..
    "FROM project p WHERE p.time_archived IS NULL " ..
    "ORDER BY max(coalesce(p.time_active, 0), coalesce(p.time_updated, 0)) DESC LIMIT 200;"

  local rows, qerr = query_db(sql)
  if not rows then
    if qerr == "missing" then return setup_page() end
    error(qerr)
  end

  local items = {}
  for i = 1, #rows do
    local p = rows[i]
    local is_scratch = type(p.id) == "string" and p.id:sub(1, 8) == "scratch-"
    local title = trim(p.name)
    if title == "" then
      title = is_scratch and ("Scratch (" .. basename(p.worktree or p.id) .. ")") or basename(p.worktree or p.id)
    end
    local count = tonumber(p.session_count) or 0
    local count_label = count == 1 and "1 session" or (tostring(count) .. " sessions")
    local subtitle = short_home(p.worktree or "") .. " · " .. count_label
    local latest = math.max(tonumber(p.time_active) or 0, tonumber(p.time_updated) or 0)

    local cmd = "cd " .. shell_quote(p.worktree or "") .. " && opencode"
    local actions = {
      { id = "project-sessions:" .. p.id, title = "View Sessions" },
      { id = "project-terminal:" .. (p.worktree or ""), title = "Open in Terminal" },
      { id = "reveal", title = "Reveal in Finder", effects = { { type = "reveal", path = p.worktree or "" } } },
      { id = "copy-path", title = "Copy Path", effects = {
        { type = "copy", text = p.worktree or "" },
        { type = "toast", message = "Copied project path", tone = "success" },
        { type = "close" },
      } },
      { id = "copy-cmd", title = "Copy CLI Command", effects = {
        { type = "copy", text = cmd },
        { type = "toast", message = "Copied command", tone = "success" },
        { type = "close" },
      } },
    }

    items[#items + 1] = {
      id = p.id,
      title = title,
      subtitle = subtitle,
      icon = is_scratch and "doc.text" or "folder",
      accessory = relative_time(latest),
      keywords = { title, p.worktree or "", p.vcs or "" },
      actions = actions,
    }
  end

  return {
    view = {
      type = "list",
      placeholder = "Search OpenCode projects...",
      empty = "No OpenCode projects found",
      items = items,
    },
  }
end

local function render_session_detail(id)
  local row, err = fetch_session_by_id(id)
  if not row then
    return { effects = { { type = "toast", message = err or "Session not found", tone = "error" } } }
  end

  local title = trim(row.title)
  if title == "" then title = row.slug or row.id end
  local model = format_model(row.model)
  local cmd = session_cmd(row)

  local lines = {
    "# " .. title,
    "",
    "**Directory:** `" .. short_home(row.directory or "") .. "`",
    "",
    "**Resume command:**",
    "```sh",
    cmd,
    "```",
  }

  local metadata = {
    { label = "Session ID", value = row.id },
    { label = "Updated", value = relative_time(row.time_updated) },
  }
  if model ~= "" then metadata[#metadata + 1] = { label = "Model", value = model } end
  if type(row.agent) == "string" and row.agent ~= "" then
    metadata[#metadata + 1] = { label = "Agent", value = row.agent }
  end
  local tin = tonumber(row.tokens_input) or 0
  local tout = tonumber(row.tokens_output) or 0
  if tin > 0 or tout > 0 then
    metadata[#metadata + 1] = { label = "Tokens", value = format_tokens(tin) .. " in / " .. format_tokens(tout) .. " out" }
  end
  local cost = tonumber(row.cost) or 0
  if cost > 0 then
    metadata[#metadata + 1] = { label = "Cost", value = string.format("$%.4f", cost) }
  end
  local files = tonumber(row.summary_files) or 0
  if files > 0 then
    local add = tonumber(row.summary_additions) or 0
    local del = tonumber(row.summary_deletions) or 0
    metadata[#metadata + 1] = { label = "Diff", value = string.format("%d files (+%d / -%d)", files, add, del) }
  end

  local actions = {
    { id = "resume:" .. row.id, title = "Resume in Terminal" },
    { id = "copy-cmd", title = "Copy Resume Command", effects = {
      { type = "copy", text = cmd },
      { type = "toast", message = "Copied resume command", tone = "success" },
      { type = "close" },
    } },
    { id = "open-app", title = "Open OpenCode App" },
    { id = "back", title = "Back", effects = { { type = "pop" } } },
  }
  if type(row.directory) == "string" and row.directory ~= "" then
    table.insert(actions, 3, {
      id = "reveal",
      title = "Reveal Project in Finder",
      effects = { { type = "reveal", path = row.directory } },
    })
  end

  return {
    effects = {
      {
        type = "push",
        view = {
          type = "detail",
          markdown = table.concat(lines, "\n"),
          metadata = metadata,
          actions = actions,
        },
      },
    },
  }
end

function open(command, query_text)
  if command == "sessions" then
    return render_sessions(query_text)
  elseif command == "projects" then
    return render_projects()
  end
  error("Unknown command: " .. tostring(command))
end

function query(command, text)
  if command == "sessions" then
    return render_sessions(text)
  end
  return open(command, text)
end

function action(command, act, item)
  if act == "open-app" then
    local ok, app_or_err = open_desktop_app()
    if not ok then
      return { effects = { { type = "toast", message = app_or_err, tone = "error" } } }
    end
    return { effects = { { type = "close" } } }
  end

  local resume_id = act:match("^resume:(.+)$")
  if resume_id then
    local row, err = fetch_session_by_id(resume_id)
    if not row then
      return { effects = { { type = "toast", message = err or "Session not found", tone = "error" } } }
    end
    local ok, term_err = open_in_terminal(row.directory, row.id)
    if not ok then
      return { effects = { { type = "toast", message = term_err, tone = "error" } } }
    end
    return { effects = { { type = "close" } } }
  end

  local inspect_id = act:match("^inspect:(.+)$")
  if inspect_id then
    return render_session_detail(inspect_id)
  end

  local proj_id = act:match("^project%-sessions:(.+)$")
  if proj_id then
    local rows, err = fetch_sessions(nil, proj_id)
    if not rows then
      return { effects = { { type = "toast", message = err or "Failed to load sessions", tone = "error" } } }
    end
    local items = {}
    for i = 1, #rows do
      items[#items + 1] = session_item(rows[i])
    end
    return {
      effects = {
        {
          type = "push",
          view = {
            type = "list",
            placeholder = "Filter project sessions...",
            empty = "No sessions in this project",
            items = items,
          },
        },
      },
    }
  end

  local proj_dir = act:match("^project%-terminal:(.+)$")
  if proj_dir then
    if proj_dir == "" then
      return { effects = { { type = "toast", message = "Project has no directory", tone = "error" } } }
    end
    local ok, term_err = open_in_terminal(proj_dir)
    if not ok then
      return { effects = { { type = "toast", message = term_err, tone = "error" } } }
    end
    return { effects = { { type = "close" } } }
  end

  return {}
end