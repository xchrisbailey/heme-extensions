-- T3 Code threads and projects straight from T3 Code's local SQLite state database.
-- Opened read-only; supports orchestration_v2_projection_threads with fallback to projection_threads.

local LIMIT = 200
local thread_schema_cache = nil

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

local function database_path()
  local configured = type(heme.settings) == "table" and heme.settings.db_path
  if type(configured) == "string" and configured ~= "" then
    return expand_home(configured)
  end
  local home = heme.env("HOME") or ""
  local v2 = home .. "/.t3/userdata/statev2.sqlite"
  if heme.read_file(home .. "/.t3/userdata/server-runtime.json") then
    return v2
  end
  return v2
end

local function sql_quote(text)
  return "'" .. tostring(text):gsub("%z", ""):gsub("'", "''") .. "'"
end

local function sql_like(word)
  return sql_quote("%" .. word:gsub("[\\%%_]", "\\%0") .. "%") .. " escape '\\'"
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

local function detect_schema()
  if thread_schema_cache then return thread_schema_cache end
  local rows, err = query_db(
    "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('orchestration_v2_projection_threads', 'projection_threads');"
  )
  if not rows then return nil, err end
  local has_v2, has_v1 = false, false
  for i = 1, #rows do
    if rows[i].name == "orchestration_v2_projection_threads" then has_v2 = true end
    if rows[i].name == "projection_threads" then has_v1 = true end
  end
  if has_v2 then
    thread_schema_cache = "v2"
  elseif has_v1 then
    thread_schema_cache = "v1"
  else
    return nil, "No T3 Code threads table found in database"
  end
  return thread_schema_cache
end

-- Convert an ISO-8601 UTC timestamp (YYYY-MM-DDTHH:MM:SS...) to Unix seconds.
local function parse_iso8601(str)
  if type(str) ~= "string" then return nil end
  local y, m, d, hh, mm, ss = str:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  y, m, d, hh, mm, ss = tonumber(y), tonumber(m), tonumber(d), tonumber(hh), tonumber(mm), tonumber(ss)
  -- Howard Hinnant's civil-from-days inverse (UTC).
  local yr = m <= 2 and (y - 1) or y
  local era = math.floor(yr / 400)
  local yoe = yr - era * 400
  local mp = m > 2 and (m - 3) or (m + 9)
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + hh * 3600 + mm * 60 + ss
end

local function relative_time(iso)
  local ts = parse_iso8601(iso)
  if not ts then return "" end
  local diff = math.floor(heme.now()) - ts
  if diff < 0 then diff = 0 end
  if diff < 60 then return "just now" end
  if diff < 3600 then return math.floor(diff / 60) .. "m ago" end
  if diff < 86400 then return math.floor(diff / 3600) .. "h ago" end
  if diff < 86400 * 30 then return math.floor(diff / 86400) .. "d ago" end
  if diff < 86400 * 365 then return math.floor(diff / (86400 * 30)) .. "mo ago" end
  return math.floor(diff / (86400 * 365)) .. "y ago"
end

local function setup_page()
  return {
    view = {
      type = "detail",
      markdown = "# T3 Code database not found\n\nExpected T3 Code's database at:\n\n`" .. short_home(database_path()) .. "`\n\nOpen T3 Code at least once, or configure a custom path in `~/.config/heme/config.toml`:\n\n```toml\n[extensions.t3code]\ndb_path = \"~/.t3/userdata/statev2.sqlite\"\n```",
      actions = {
        { id = "open-app", title = "Open T3 Code" },
      },
    },
  }
end

local function open_desktop_app()
  local configured = type(heme.settings) == "table" and heme.settings.app
  local candidates = {}
  if type(configured) == "string" and configured ~= "" then
    candidates[#candidates + 1] = configured
  end
  candidates[#candidates + 1] = "T3 Code (Beta)"
  candidates[#candidates + 1] = "T3 Code"

  for i = 1, #candidates do
    local res = heme.run({ cmd = "/usr/bin/open", args = { "-a", candidates[i] }, timeout = 5 })
    if res and res.status == 0 then
      return true, candidates[i]
    end
  end
  return nil, "T3 Code app not found"
end

local function parse_payload(row)
  local payload = nil
  if type(row.payload_json) == "string" and row.payload_json ~= "" then
    payload = heme.json_decode(row.payload_json)
  end
  if type(payload) ~= "table" then payload = {} end

  local branch = payload.branch or row.branch or ""
  local worktree = payload.worktreePath or row.worktree_path or ""
  local model = ""
  if type(payload.modelSelection) == "table" and type(payload.modelSelection.model) == "string" then
    model = payload.modelSelection.model
  elseif type(row.default_provider) == "string" then
    model = row.default_provider
  end

  local prs = {}
  if type(payload.pullRequests) == "table" then
    for i = 1, #payload.pullRequests do
      local pr = payload.pullRequests[i]
      if type(pr) == "table" and type(pr.url) == "string" and pr.url ~= "" then
        prs[#prs + 1] = pr
      end
    end
  end
  if #prs == 0 and type(payload.linkedPullRequest) == "table" and type(payload.linkedPullRequest.url) == "string" then
    prs[#prs + 1] = payload.linkedPullRequest
  end

  return {
    branch = type(branch) == "string" and branch or "",
    worktree = type(worktree) == "string" and worktree or "",
    model = model,
    prs = prs,
    pinned = payload.pinnedAt ~= nil,
  }
end

local function thread_item(row)
  local info = parse_payload(row)
  local title = trim(row.title)
  if title == "" then title = "Untitled thread" end

  local project_name = trim(row.project_title)
  local workspace = info.worktree ~= "" and info.worktree or (row.workspace_root or "")
  local subtitle_parts = {}
  if project_name ~= "" then subtitle_parts[#subtitle_parts + 1] = project_name end
  if info.branch ~= "" then subtitle_parts[#subtitle_parts + 1] = info.branch end
  if info.model ~= "" then subtitle_parts[#subtitle_parts + 1] = info.model end

  local latest_pr = info.prs[#info.prs]
  local accessory = relative_time(row.updated_at)
  if latest_pr and latest_pr.number then
    accessory = "PR #" .. tostring(latest_pr.number) .. " · " .. accessory
  end

  local actions = {
    { id = "open-app", title = "Open in T3 Code" },
    { id = "inspect:" .. row.thread_id, title = "Inspect Thread" },
  }
  if latest_pr and type(latest_pr.url) == "string" then
    actions[#actions + 1] = {
      id = "open-pr",
      title = "Open PR #" .. tostring(latest_pr.number or ""),
      effects = { { type = "open", target = latest_pr.url } },
    }
  end
  if workspace ~= "" then
    actions[#actions + 1] = {
      id = "reveal",
      title = "Reveal Workspace in Finder",
      effects = { { type = "reveal", path = workspace } },
    }
    actions[#actions + 1] = {
      id = "copy-workspace",
      title = "Copy Workspace Path",
      effects = {
        { type = "copy", text = workspace },
        { type = "toast", message = "Copied workspace path", tone = "success" },
        { type = "close" },
      },
    }
  end
  actions[#actions + 1] = {
    id = "copy-id",
    title = "Copy Thread ID",
    effects = {
      { type = "copy", text = row.thread_id },
      { type = "toast", message = "Copied thread ID", tone = "success" },
      { type = "close" },
    },
  }

  return {
    id = row.thread_id,
    title = title,
    subtitle = table.concat(subtitle_parts, " · "),
    icon = info.pinned and "pin.fill" or "bubble.left.and.bubble.right",
    accessory = accessory,
    keywords = { project_name, info.branch, info.model, short_home(workspace), row.thread_id },
    actions = actions,
  }
end

local function fetch_threads(search_text, project_id)
  local schema, err = detect_schema()
  if not schema then return nil, err end

  local clauses = { "t.deleted_at IS NULL", "t.archived_at IS NULL" }
  if schema == "v2" then
    -- Mirror T3 Code's own top-level thread filter (exclude subagents, side chats, workflow steps).
    clauses[#clauses + 1] = "(NOT json_valid(t.payload_json) OR (" ..
      "coalesce(json_extract(t.payload_json, '$.lineage.relationshipToParent'), '') <> 'subagent' AND " ..
      "coalesce(json_extract(t.payload_json, '$.lineage.sideChat'), 0) <> 1 AND " ..
      "coalesce(json_extract(t.payload_json, '$.lineage.workflowStep'), 0) <> 1" ..
      "))"
  end
  if project_id and project_id ~= "" then
    clauses[#clauses + 1] = "t.project_id = " .. sql_quote(project_id)
  end
  if type(search_text) == "string" then
    for word in search_text:gmatch("%S+") do
      local pat = sql_like(word)
      clauses[#clauses + 1] = "(coalesce(t.title, '') LIKE " .. pat ..
        " OR coalesce(p.title, '') LIKE " .. pat ..
        " OR coalesce(p.workspace_root, '') LIKE " .. pat ..
        " OR t.thread_id LIKE " .. pat .. ")"
    end
  end

  local sql
  if schema == "v2" then
    sql = "SELECT t.thread_id, t.project_id, t.title, t.default_provider, t.runtime_mode, " ..
      "t.created_at, t.updated_at, t.payload_json, p.title AS project_title, p.workspace_root " ..
      "FROM orchestration_v2_projection_threads t " ..
      "LEFT JOIN projection_projects p ON p.project_id = t.project_id " ..
      "WHERE " .. table.concat(clauses, " AND ") ..
      " ORDER BY t.updated_at DESC LIMIT " .. tostring(LIMIT) .. ";"
  else
    sql = "SELECT t.thread_id, t.project_id, t.title, t.branch, t.worktree_path, t.runtime_mode, " ..
      "t.created_at, t.updated_at, p.title AS project_title, p.workspace_root " ..
      "FROM projection_threads t " ..
      "LEFT JOIN projection_projects p ON p.project_id = t.project_id " ..
      "WHERE " .. table.concat(clauses, " AND ") ..
      " ORDER BY t.updated_at DESC LIMIT " .. tostring(LIMIT) .. ";"
  end

  return query_db(sql)
end

local function fetch_thread_by_id(id)
  local schema, err = detect_schema()
  if not schema then return nil, err end
  local sql
  if schema == "v2" then
    sql = "SELECT t.thread_id, t.project_id, t.title, t.default_provider, t.runtime_mode, " ..
      "t.created_at, t.updated_at, t.payload_json, p.title AS project_title, p.workspace_root " ..
      "FROM orchestration_v2_projection_threads t " ..
      "LEFT JOIN projection_projects p ON p.project_id = t.project_id " ..
      "WHERE t.thread_id = " .. sql_quote(id) .. " LIMIT 1;"
  else
    sql = "SELECT t.thread_id, t.project_id, t.title, t.branch, t.worktree_path, t.runtime_mode, " ..
      "t.created_at, t.updated_at, p.title AS project_title, p.workspace_root " ..
      "FROM projection_threads t " ..
      "LEFT JOIN projection_projects p ON p.project_id = t.project_id " ..
      "WHERE t.thread_id = " .. sql_quote(id) .. " LIMIT 1;"
  end
  local rows, qerr = query_db(sql)
  if not rows then return nil, qerr end
  return rows[1]
end

local function render_threads(search_text)
  local rows, err = fetch_threads(search_text, nil)
  if not rows then
    if err == "missing" then return setup_page() end
    error(err)
  end
  local items = {}
  for i = 1, #rows do
    items[#items + 1] = thread_item(rows[i])
  end
  return {
    view = {
      type = "list",
      placeholder = "Search T3 Code threads...",
      empty = "No active T3 Code threads found",
      items = items,
    },
  }
end

local function render_projects()
  local schema, err = detect_schema()
  if not schema then
    if err == "missing" then return setup_page() end
    error(err)
  end

  local thread_tbl = schema == "v2" and "orchestration_v2_projection_threads" or "projection_threads"
  local sql = "SELECT p.project_id, p.title, p.workspace_root, p.updated_at, p.pinned_at, " ..
    "(SELECT count(*) FROM " .. thread_tbl .. " t WHERE t.project_id = p.project_id AND t.deleted_at IS NULL AND t.archived_at IS NULL) AS thread_count " ..
    "FROM projection_projects p WHERE p.deleted_at IS NULL AND p.archived_at IS NULL " ..
    "ORDER BY p.pinned_at IS NULL, p.updated_at DESC LIMIT 200;"

  local rows, qerr = query_db(sql)
  if not rows then
    if qerr == "missing" then return setup_page() end
    error(qerr)
  end

  local items = {}
  for i = 1, #rows do
    local p = rows[i]
    local count = tonumber(p.thread_count) or 0
    local count_label = count == 1 and "1 thread" or (tostring(count) .. " threads")
    local root = p.workspace_root or ""
    local actions = {
      { id = "project-threads:" .. p.project_id, title = "View Threads" },
      { id = "open-app", title = "Open T3 Code" },
    }
    if root ~= "" then
      actions[#actions + 1] = {
        id = "reveal",
        title = "Reveal in Finder",
        effects = { { type = "reveal", path = root } },
      }
      actions[#actions + 1] = {
        id = "copy-path",
        title = "Copy Workspace Path",
        effects = {
          { type = "copy", text = root },
          { type = "toast", message = "Copied workspace path", tone = "success" },
          { type = "close" },
        },
      }
    end

    items[#items + 1] = {
      id = p.project_id,
      title = trim(p.title) ~= "" and trim(p.title) or p.project_id,
      subtitle = short_home(root) .. " · " .. count_label,
      icon = p.pinned_at ~= nil and "pin.fill" or "folder",
      accessory = relative_time(p.updated_at),
      keywords = { p.title or "", root },
      actions = actions,
    }
  end

  return {
    view = {
      type = "list",
      placeholder = "Search T3 Code projects...",
      empty = "No T3 Code projects found",
      items = items,
    },
  }
end

local function render_thread_detail(id)
  local row, err = fetch_thread_by_id(id)
  if not row then
    return { effects = { { type = "toast", message = err or "Thread not found", tone = "error" } } }
  end

  local info = parse_payload(row)
  local title = trim(row.title) ~= "" and trim(row.title) or "Untitled thread"
  local workspace = info.worktree ~= "" and info.worktree or (row.workspace_root or "")

  local lines = { "# " .. title, "" }
  if workspace ~= "" then
    lines[#lines + 1] = "**Workspace:** `" .. short_home(workspace) .. "`"
  end
  if #info.prs > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "## Pull Requests"
    for i = 1, #info.prs do
      local pr = info.prs[i]
      local snap = type(pr.snapshot) == "table" and pr.snapshot or {}
      local state = snap.state and (" [" .. tostring(snap.state) .. "]") or ""
      local pr_title = snap.title and (" — " .. tostring(snap.title)) or ""
      lines[#lines + 1] = string.format("- #%s%s%s (%s)", tostring(pr.number or "?"), state, pr_title, tostring(pr.url))
    end
  end

  local metadata = {
    { label = "Thread ID", value = row.thread_id },
    { label = "Updated", value = relative_time(row.updated_at) },
  }
  if trim(row.project_title) ~= "" then
    metadata[#metadata + 1] = { label = "Project", value = trim(row.project_title) }
  end
  if info.branch ~= "" then
    metadata[#metadata + 1] = { label = "Branch", value = info.branch }
  end
  if info.model ~= "" then
    metadata[#metadata + 1] = { label = "Model", value = info.model }
  end
  if type(row.runtime_mode) == "string" and row.runtime_mode ~= "" then
    metadata[#metadata + 1] = { label = "Mode", value = row.runtime_mode }
  end

  local actions = {
    { id = "open-app", title = "Open in T3 Code" },
  }
  local latest_pr = info.prs[#info.prs]
  if latest_pr and type(latest_pr.url) == "string" then
    actions[#actions + 1] = {
      id = "open-pr",
      title = "Open PR #" .. tostring(latest_pr.number or ""),
      effects = { { type = "open", target = latest_pr.url } },
    }
  end
  if workspace ~= "" then
    actions[#actions + 1] = {
      id = "reveal",
      title = "Reveal Workspace in Finder",
      effects = { { type = "reveal", path = workspace } },
    }
  end
  actions[#actions + 1] = {
    id = "copy-id",
    title = "Copy Thread ID",
    effects = {
      { type = "copy", text = row.thread_id },
      { type = "toast", message = "Copied thread ID", tone = "success" },
      { type = "close" },
    },
  }
  actions[#actions + 1] = { id = "back", title = "Back", effects = { { type = "pop" } } }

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
  if command == "threads" then
    return render_threads(query_text)
  elseif command == "projects" then
    return render_projects()
  end
  error("Unknown command: " .. tostring(command))
end

function query(command, text)
  if command == "threads" then
    return render_threads(text)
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

  local inspect_id = act:match("^inspect:(.+)$")
  if inspect_id then
    return render_thread_detail(inspect_id)
  end

  local proj_id = act:match("^project%-threads:(.+)$")
  if proj_id then
    local rows, err = fetch_threads(nil, proj_id)
    if not rows then
      return { effects = { { type = "toast", message = err or "Failed to load threads", tone = "error" } } }
    end
    local items = {}
    for i = 1, #rows do
      items[#items + 1] = thread_item(rows[i])
    end
    return {
      effects = {
        {
          type = "push",
          view = {
            type = "list",
            placeholder = "Filter project threads...",
            empty = "No active threads in this project",
            items = items,
          },
        },
      },
    }
  end

  return {}
end