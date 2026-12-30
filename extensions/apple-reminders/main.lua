-- Apple Reminders integration via JXA (osascript -l JavaScript).
-- Uses bulk property access to stay fast even with large reminder lists.

local JXA = [[
function run(argv) {
  const app = Application("Reminders");
  const verb = argv[0];
  const arg1 = argv[1] || "";
  const arg2 = argv[2] || "";

  function toIso(d) {
    if (!d) return null;
    try { return d.toISOString(); } catch (e) { return null; }
  }

  function fetchListReminders(listObj, listName, listId) {
    const incomplete = listObj.reminders.whose({ completed: false });
    const ids = incomplete.id() || [];
    if (!ids.length) return [];
    const names = incomplete.name() || [];
    const bodies = incomplete.body() || [];
    const dueDates = incomplete.dueDate() || [];
    const priorities = incomplete.priority() || [];
    const flagged = (function () { try { return incomplete.flagged() || []; } catch (e) { return []; } })();

    const now = new Date();
    const today = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const out = [];
    for (let i = 0; i < ids.length; i++) {
      const d = dueDates[i];
      const day = d ? new Date(d.getFullYear(), d.getMonth(), d.getDate()) : null;
      const two = (n) => (n < 10 ? "0" : "") + n;
      out.push({
        id: String(ids[i] || ""),
        name: String(names[i] || ""),
        body: bodies[i] ? String(bodies[i]) : "",
        due: toIso(d),
        // Reminders gives a due date without a time as midnight.
        allDay: Boolean(d && d.getTime() === day.getTime()),
        dueDay: d ? d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate()) : "",
        daysAway: d ? Math.round((day.getTime() - today.getTime()) / 86400000) : 0,
        priority: Number(priorities[i] || 0),
        flagged: Boolean(flagged[i]),
        list: listName,
        listId: listId
      });
    }
    return out;
  }

  if (verb === "lists") {
    const lists = app.lists();
    const out = [];
    for (let i = 0; i < lists.length; i++) {
      const l = lists[i];
      const name = String(l.name());
      const id = String(l.id());
      const count = (l.reminders.whose({ completed: false }).id() || []).length;
      out.push({ id: id, name: name, count: count });
    }
    return JSON.stringify({ lists: out });
  }

  if (verb === "items") {
    const filterListId = arg1;
    const lists = app.lists();
    let items = [];
    for (let i = 0; i < lists.length; i++) {
      const l = lists[i];
      const id = String(l.id());
      const name = String(l.name());
      if (filterListId && filterListId !== id && filterListId !== name) continue;
      items = items.concat(fetchListReminders(l, name, id));
    }
    return JSON.stringify({ items: items });
  }

  if (verb === "complete" || verb === "delete") {
    const targetId = arg1;
    const matches = app.reminders.whose({ id: targetId })();
    if (!matches || !matches.length) {
      return JSON.stringify({ ok: false, error: "Reminder not found" });
    }
    const r = matches[0];
    const title = String(r.name());
    if (verb === "complete") {
      r.completed = true;
    } else {
      app.delete(r);
    }
    return JSON.stringify({ ok: true, name: title });
  }

  if (verb === "create") {
    const payload = JSON.parse(arg1);
    let targetList = null;
    if (payload.list) {
      const lists = app.lists();
      for (let i = 0; i < lists.length; i++) {
        if (String(lists[i].id()) === payload.list || String(lists[i].name()) === payload.list) {
          targetList = lists[i];
          break;
        }
      }
    }
    if (!targetList) targetList = app.defaultList();
    const props = { name: payload.title };
    if (payload.notes) props.body = payload.notes;
    if (payload.priority && Number(payload.priority) > 0) props.priority = Number(payload.priority);
    if (payload.dueEpoch) props.dueDate = new Date(Number(payload.dueEpoch) * 1000);

    const rem = app.Reminder(props);
    targetList.reminders.push(rem);
    return JSON.stringify({ ok: true, id: String(rem.id()), list: String(targetList.name()) });
  }

  if (verb === "open") {
    app.activate();
    return JSON.stringify({ ok: true });
  }

  return JSON.stringify({ ok: false, error: "Unknown verb: " + verb });
}
]]

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function permission_page()
  return {
    view = {
      type = "detail",
      markdown = "# Heme can't access Reminders yet\n\n1. Press Return to open **Privacy & Security → Automation**.\n2. Turn on **Reminders** under **Heme**.\n3. Come back and open **Reminders** again.",
      actions = {
        {
          id = "settings",
          title = "Open Privacy Settings",
          effects = { { type = "open", target = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation" } },
        },
      },
    },
  }
end

local function call_jxa(verb, arg1, arg2, timeout)
  local run, err = heme.run({
    cmd = "/usr/bin/osascript",
    args = { "-l", "JavaScript", "-e", JXA, verb, arg1 or "", arg2 or "" },
    timeout = timeout or 15,
  })
  if not run then
    heme.log(err)
    return nil, {
      view = {
        type = "detail",
        markdown = "# Reminders did not answer\n\nIf macOS asked whether Heme may control **Reminders**, allow it and try again.",
        actions = {
          {
            id = "settings",
            title = "Open Privacy Settings",
            effects = { { type = "open", target = "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation" } },
          },
        },
      },
    }
  end
  if run.status ~= 0 then
    if run.stderr:find("-1743", 1, true) or run.stderr:find("Not authorized", 1, true) then
      return nil, permission_page()
    end
    local msg = run.stderr:match("Error: ([^\n]+)") or trim(run.stderr)
    error("Reminders: " .. (msg ~= "" and msg or "request failed"))
  end
  local decoded, dec_err = heme.json_decode(run.stdout)
  if not decoded then
    error("Reminders: invalid response (" .. tostring(dec_err) .. ")")
  end
  return decoded
end

local function parse_iso8601(str)
  if type(str) ~= "string" then return nil end
  local y, m, d, hh, mm, ss = str:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[T ](%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  y, m, d, hh, mm, ss = tonumber(y), tonumber(m), tonumber(d), tonumber(hh), tonumber(mm), tonumber(ss)
  local yr = m <= 2 and (y - 1) or y
  local era = math.floor(yr / 400)
  local yoe = yr - era * 400
  local mp = m > 2 and (m - 3) or (m + 9)
  local doy = math.floor((153 * mp + 2) / 5) + d - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + hh * 3600 + mm * 60 + ss
end

local function format_due(r)
  local ts = parse_iso8601(r.due)
  if not ts then return "", 9999999999 end
  if r.allDay then
    if r.daysAway < 0 then return -r.daysAway .. "d overdue", ts end
    if r.daysAway == 0 then return "Today", ts end
    if r.daysAway == 1 then return "Tomorrow", ts end
    return r.daysAway < 7 and "In " .. r.daysAway .. "d" or r.dueDay, ts
  end
  local now = math.floor(heme.now())
  local diff = ts - now
  if diff < -86400 then
    return math.floor(-diff / 86400) .. "d overdue", ts
  elseif diff < 0 then
    return "Overdue", ts
  elseif diff < 3600 then
    return "In " .. math.max(1, math.floor(diff / 60)) .. "m", ts
  elseif diff < 86400 then
    return "In " .. math.floor(diff / 3600) .. "h", ts
  elseif diff < 86400 * 7 then
    return "In " .. math.floor(diff / 86400) .. "d", ts
  end
  return r.dueDay, ts
end

local function priority_label(p)
  local n = tonumber(p) or 0
  if n >= 1 and n <= 4 then return "High" end
  if n == 5 then return "Medium" end
  if n >= 6 and n <= 9 then return "Low" end
  return ""
end

local function parse_due_input(text)
  local s = trim(text):lower()
  if s == "" then return nil end
  local now = math.floor(heme.now())

  local rel_num, rel_unit = s:match("^%+(%d+)([mhdw])$")
  if rel_num then
    local n = tonumber(rel_num)
    if rel_unit == "m" then return now + n * 60 end
    if rel_unit == "h" then return now + n * 3600 end
    if rel_unit == "d" then return now + n * 86400 end
    if rel_unit == "w" then return now + n * 86400 * 7 end
  end

  -- Delegate local-timezone date parsing to /bin/date or JXA via ISO fallback.
  local parse_js = [[
function run(argv) {
  const s = (argv[0] || "").trim();
  const now = new Date();
  let d = null;
  const lower = s.toLowerCase();
  if (lower === "today") {
    d = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 17, 0, 0);
  } else if (lower === "tomorrow") {
    d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 9, 0, 0);
  } else if (/^today\s+\d{1,2}:\d{2}$/.test(lower)) {
    const parts = lower.split(/\s+/)[1].split(":");
    d = new Date(now.getFullYear(), now.getMonth(), now.getDate(), Number(parts[0]), Number(parts[1]), 0);
  } else if (/^tomorrow\s+\d{1,2}:\d{2}$/.test(lower)) {
    const parts = lower.split(/\s+/)[1].split(":");
    d = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, Number(parts[0]), Number(parts[1]), 0);
  } else {
    const normalized = /^\d{4}-\d{2}-\d{2}$/.test(s) ? (s + "T09:00:00") : s.replace(" ", "T");
    d = new Date(normalized);
  }
  if (!d || isNaN(d.getTime())) return "";
  return String(Math.floor(d.getTime() / 1000));
}
]]
  local res = heme.run({ cmd = "/usr/bin/osascript", args = { "-l", "JavaScript", "-e", parse_js, text }, timeout = 5 })
  if res and res.status == 0 then
    local epoch = tonumber(trim(res.stdout))
    if epoch then return epoch end
  end
  return nil, "Could not parse due date. Try: today, tomorrow, +2h, +3d, or 2026-12-30 14:00"
end

local last_items_by_id = {}

local function build_reminder_items(raw_items)
  last_items_by_id = {}
  local enriched = {}
  for i = 1, #raw_items do
    local r = raw_items[i]
    local due_text, due_sort = format_due(r)
    local pri = priority_label(r.priority)
    enriched[#enriched + 1] = {
      raw = r,
      due_text = due_text,
      due_sort = due_sort,
      pri = pri,
    }
    last_items_by_id[r.id] = r
  end

  table.sort(enriched, function(a, b)
    if a.due_sort ~= b.due_sort then return a.due_sort < b.due_sort end
    if a.raw.flagged ~= b.raw.flagged then return a.raw.flagged end
    return (a.raw.name or ""):lower() < (b.raw.name or ""):lower()
  end)

  local items = {}
  for i = 1, #enriched do
    local e = enriched[i]
    local r = e.raw
    local sub_parts = {}
    if r.list and r.list ~= "" then sub_parts[#sub_parts + 1] = r.list end
    if e.pri ~= "" then sub_parts[#sub_parts + 1] = e.pri .. " priority" end
    if r.flagged then sub_parts[#sub_parts + 1] = "Flagged" end

    items[#items + 1] = {
      id = r.id,
      title = trim(r.name) ~= "" and trim(r.name) or "Untitled reminder",
      subtitle = table.concat(sub_parts, " · "),
      icon = r.flagged and "flag.fill" or "circle",
      accessory = e.due_text,
      keywords = { r.list or "", e.pri, r.body or "" },
      actions = {
        { id = "complete:" .. r.id, title = "Complete Reminder" },
        { id = "inspect:" .. r.id, title = "Inspect Reminder" },
        { id = "open-app", title = "Open Reminders" },
        {
          id = "copy-title",
          title = "Copy Title",
          effects = {
            { type = "copy", text = r.name or "" },
            { type = "toast", message = "Copied reminder title", tone = "success" },
            { type = "close" },
          },
        },
        { id = "delete:" .. r.id, title = "Delete Reminder" },
        { id = "refresh", title = "Refresh" },
      },
    }
  end
  return items
end

-- The list on screen, so that refreshing it does not show every list. nil until one is opened.
local shown_list

local function render_reminders(list_filter)
  shown_list = list_filter or shown_list
  if not shown_list then
    shown_list = type(heme.settings) == "table" and heme.settings.default_list or ""
  end
  local data, fallback = call_jxa("items", shown_list, "", 8)
  if not data then return fallback end
  local items = build_reminder_items(data.items or {})
  return {
    view = {
      type = "list",
      placeholder = "Search reminders...",
      empty = "No open reminders",
      items = items,
    },
  }
end

local function render_lists()
  local data, fallback = call_jxa("lists", "", "", 8)
  if not data then return fallback end
  local items = {}
  for i = 1, #(data.lists or {}) do
    local l = data.lists[i]
    local count = tonumber(l.count) or 0
    items[#items + 1] = {
      id = l.id,
      title = l.name,
      subtitle = count == 1 and "1 open reminder" or (tostring(count) .. " open reminders"),
      icon = "list.bullet",
      accessory = tostring(count),
      keywords = { l.name },
      actions = {
        { id = "open-list:" .. l.id, title = "View Reminders" },
        { id = "open-app", title = "Open Reminders" },
        { id = "refresh-lists", title = "Refresh" },
      },
    }
  end
  return {
    view = {
      type = "list",
      placeholder = "Search reminder lists...",
      empty = "No reminder lists found",
      items = items,
    },
  }
end

local function render_new_form(values, errors)
  local data, fallback = call_jxa("lists", "", "", 8)
  if not data then return fallback end
  local options = {}
  for i = 1, #(data.lists or {}) do
    options[#options + 1] = { value = data.lists[i].id, title = data.lists[i].name }
  end
  if #options == 0 then
    options[1] = { value = "", title = "Default" }
  end

  local vals = values or {}
  local errs = errors or {}
  return {
    view = {
      type = "form",
      id = "new-reminder",
      submit_title = "Create Reminder",
      fields = {
        {
          id = "title",
          label = "Title",
          type = "text",
          value = vals.title or "",
          placeholder = "Buy coffee beans",
          required = true,
          error = errs.title,
        },
        {
          id = "list",
          label = "List",
          type = "select",
          value = (vals.list and vals.list ~= "") and vals.list or options[1].value,
          options = options,
        },
        {
          id = "due",
          label = "Due Date (optional)",
          type = "text",
          value = vals.due or "",
          placeholder = "today, tomorrow 09:00, +2h, or 2026-12-30 14:00",
          error = errs.due,
        },
        {
          id = "priority",
          label = "Priority",
          type = "select",
          value = vals.priority or "0",
          options = {
            { value = "0", title = "None" },
            { value = "9", title = "Low" },
            { value = "5", title = "Medium" },
            { value = "1", title = "High" },
          },
        },
        {
          id = "notes",
          label = "Notes",
          type = "multiline",
          value = vals.notes or "",
          placeholder = "Optional notes...",
        },
      },
    },
  }
end

local function render_detail(id)
  local r = last_items_by_id[id]
  if not r then
    return { effects = { { type = "toast", message = "Reminder not found", tone = "error" } } }
  end

  local due_text = format_due(r)
  local pri = priority_label(r.priority)
  local lines = { "# " .. (r.name or "Untitled reminder"), "" }
  if trim(r.body) ~= "" then
    lines[#lines + 1] = trim(r.body)
  else
    lines[#lines + 1] = "_No notes._"
  end

  local metadata = {
    { label = "List", value = r.list or "" },
  }
  if due_text ~= "" then metadata[#metadata + 1] = { label = "Due", value = due_text == r.dueDay and due_text or due_text .. " (" .. r.dueDay .. ")" } end
  if pri ~= "" then metadata[#metadata + 1] = { label = "Priority", value = pri } end
  if r.flagged then metadata[#metadata + 1] = { label = "Flagged", value = "Yes" } end

  return {
    effects = {
      {
        type = "push",
        view = {
          type = "detail",
          markdown = table.concat(lines, "\n"),
          metadata = metadata,
          actions = {
            { id = "complete:" .. r.id, title = "Complete Reminder" },
            { id = "open-app", title = "Open Reminders" },
            { id = "delete:" .. r.id, title = "Delete Reminder" },
            { id = "back", title = "Back", effects = { { type = "pop" } } },
          },
        },
      },
    },
  }
end

-- Return keeps the reminder; deleting takes a second key.
local function confirm_delete(id)
  local r = last_items_by_id[id]
  local name = r and trim(r.name) or ""
  return {
    view = {
      type = "detail",
      markdown = "# Delete this reminder?\n\n" .. (name ~= "" and "“" .. name .. "” will be deleted from Reminders.\n\n" or "") .. "Press ⌘↵ to **Delete Reminder**, or ↵ to keep it.",
      actions = {
        { id = "refresh", title = "Keep Reminder" },
        { id = "confirm-delete:" .. id, title = "Delete Reminder" },
      },
    },
  }
end

function open(command, query_text)
  if command == "list" then
    shown_list = nil
    return render_reminders()
  elseif command == "lists" then
    return render_lists()
  elseif command == "new" then
    return render_new_form({ title = trim(query_text) }, {})
  end
  error("Unknown command: " .. tostring(command))
end

function action(command, act, item)
  if act == "open-app" then
    call_jxa("open", "", "", 5)
    return { effects = { { type = "close" } } }
  end

  if act == "refresh" then
    return render_reminders()
  end

  if act == "refresh-lists" then
    return render_lists()
  end

  local inspect_id = act:match("^inspect:(.+)$")
  if inspect_id then
    return render_detail(inspect_id)
  end

  local list_id = act:match("^open%-list:(.+)$")
  if list_id then
    local data, fallback = call_jxa("items", list_id, "", 8)
    if not data then return fallback end
    shown_list = list_id
    local items = build_reminder_items(data.items or {})
    return {
      effects = {
        {
          type = "push",
          view = {
            type = "list",
            placeholder = "Filter list reminders...",
            empty = "No open reminders in this list",
            items = items,
          },
        },
      },
    }
  end

  local complete_id = act:match("^complete:(.+)$")
  if complete_id then
    local data, fallback = call_jxa("complete", complete_id, "", 10)
    if not data then return fallback end
    if not data.ok then
      return { effects = { { type = "toast", message = data.error or "Failed to complete", tone = "error" } } }
    end
    local reply = render_reminders()
    reply.effects = { { type = "toast", message = "Completed: " .. (data.name or ""), tone = "success" } }
    return reply
  end

  local ask_id = act:match("^delete:(.+)$")
  if ask_id then return confirm_delete(ask_id) end

  local delete_id = act:match("^confirm%-delete:(.+)$")
  if delete_id then
    local data, fallback = call_jxa("delete", delete_id, "", 10)
    if not data then return fallback end
    if not data.ok then
      return { effects = { { type = "toast", message = data.error or "Failed to delete", tone = "error" } } }
    end
    local reply = render_reminders()
    reply.effects = { { type = "toast", message = "Deleted: " .. (data.name or ""), tone = "info" } }
    return reply
  end

  return {}
end

function submit(command, form_id, values)
  local title = trim(values.title)
  if title == "" then
    return render_new_form(values, { title = "Title is required" })
  end

  local due_epoch = nil
  if trim(values.due) ~= "" then
    local parsed, perr = parse_due_input(values.due)
    if not parsed then
      return render_new_form(values, { due = perr })
    end
    due_epoch = parsed
  end

  local payload = heme.json_encode({
    title = title,
    list = values.list or "",
    dueEpoch = due_epoch,
    priority = tonumber(values.priority) or 0,
    notes = trim(values.notes),
  })

  local data, fallback = call_jxa("create", payload, "", 10)
  if not data then return fallback end
  if not data.ok then
    return { effects = { { type = "toast", message = data.error or "Failed to create reminder", tone = "error" } } }
  end
  return {
    effects = {
      { type = "toast", message = "Added to " .. (data.list or "Reminders"), tone = "success" },
      { type = "close" },
    },
  }
end