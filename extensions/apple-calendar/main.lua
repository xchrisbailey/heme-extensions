-- Apple Calendar integration via JXA (osascript -l JavaScript).
-- Queries events in a bounded date window with bulk property access.

local JXA = [[
function run(argv) {
  const app = Application("Calendar");
  const verb = argv[0];
  const arg1 = argv[1] || "";
  const arg2 = argv[2] || "";

  function toIso(d) {
    if (!d) return null;
    try { return d.toISOString(); } catch (e) { return null; }
  }

  function formatLocalTime(d) {
    if (!d) return "";
    const h = d.getHours();
    const m = d.getMinutes();
    const ampm = h >= 12 ? "PM" : "AM";
    const h12 = (h % 12) || 12;
    return h12 + ":" + (m < 10 ? "0" : "") + m + " " + ampm;
  }

  function formatDayLabel(d, now) {
    const d0 = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    const n0 = new Date(now.getFullYear(), now.getMonth(), now.getDate());
    const diffDays = Math.round((d0.getTime() - n0.getTime()) / 86400000);
    if (diffDays === 0) return "Today";
    if (diffDays === 1) return "Tomorrow";
    if (diffDays === -1) return "Yesterday";
    const days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    return days[d.getDay()] + " " + months[d.getMonth()] + " " + d.getDate();
  }

  if (verb === "calendars") {
    const cals = app.calendars();
    const out = [];
    for (let i = 0; i < cals.length; i++) {
      const c = cals[i];
      let writable = true;
      try { writable = Boolean(c.writable()); } catch (e) {}
      out.push({ name: String(c.name()), writable: writable });
    }
    return JSON.stringify({ calendars: out });
  }

  if (verb === "events") {
    const days = Math.max(1, Math.min(90, Number(arg1) || 14));
    const onlyToday = arg2 === "today";
    const now = new Date();
    const start = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 0, 0, 0);
    const end = onlyToday
      ? new Date(now.getFullYear(), now.getMonth(), now.getDate(), 23, 59, 59)
      : new Date(start.getTime() + days * 86400000);

    const cals = app.calendars();
    const out = [];
    for (let i = 0; i < cals.length; i++) {
      const cal = cals[i];
      const calName = String(cal.name());
      let filtered;
      try {
        filtered = cal.events.whose({
          _and: [
            { endDate: { _greaterThan: start } },
            { startDate: { _lessThan: end } }
          ]
        });
      } catch (e) {
        continue;
      }

      const uids = filtered.uid() || [];
      if (!uids.length) continue;
      const summaries = filtered.summary() || [];
      const starts = filtered.startDate() || [];
      const ends = filtered.endDate() || [];
      const alldays = filtered.alldayEvent() || [];
      const locations = filtered.location() || [];
      const urls = filtered.url() || [];
      const descs = filtered.description() || [];
      const rules = (function () { try { return filtered.recurrence() || []; } catch (e) { return []; } })();

      for (let j = 0; j < uids.length; j++) {
        const sd = starts[j];
        const ed = ends[j];
        const allday = Boolean(alldays[j]);
        const dayLabel = sd ? formatDayLabel(sd, now) : "";
        const timeRange = allday ? "All day" : (sd ? (formatLocalTime(sd) + (ed ? (" – " + formatLocalTime(ed)) : "")) : "");
        out.push({
          uid: String(uids[j] || (calName + "-" + j)),
          summary: String(summaries[j] || "Untitled event"),
          calendar: calName,
          startIso: toIso(sd),
          endIso: toIso(ed),
          startEpoch: sd ? Math.floor(sd.getTime() / 1000) : 0,
          allday: allday,
          dayLabel: dayLabel,
          timeRange: timeRange,
          location: locations[j] ? String(locations[j]) : "",
          url: urls[j] ? String(urls[j]) : "",
          description: descs[j] ? String(descs[j]) : "",
          repeats: Boolean(rules[j])
        });
      }
    }
    out.sort((a, b) => (a.startEpoch - b.startEpoch) || a.summary.localeCompare(b.summary));
    return JSON.stringify({ events: out });
  }

  if (verb === "create") {
    const payload = JSON.parse(arg1);
    let targetCal = null;
    const cals = app.calendars();
    for (let i = 0; i < cals.length; i++) {
      if (String(cals[i].name()) === payload.calendar) {
        targetCal = cals[i];
        break;
      }
    }
    if (!targetCal) {
      for (let i = 0; i < cals.length; i++) {
        try { if (cals[i].writable()) { targetCal = cals[i]; break; } } catch (e) {}
      }
    }
    if (!targetCal) return JSON.stringify({ ok: false, error: "No writable calendar found" });

    const startDate = new Date(Number(payload.startEpoch) * 1000);
    const endDate = new Date(Number(payload.endEpoch) * 1000);
    if (payload.allday) {
      // From midnight to midnight, or it would cover two days.
      startDate.setHours(0, 0, 0, 0);
      endDate.setTime(startDate.getTime());
      endDate.setDate(endDate.getDate() + 1);
    }
    const props = {
      summary: payload.title,
      startDate: startDate,
      endDate: endDate,
      alldayEvent: Boolean(payload.allday)
    };
    if (payload.location) props.location = payload.location;
    if (payload.notes) props.description = payload.notes;

    const ev = app.Event(props);
    targetCal.events.push(ev);
    return JSON.stringify({ ok: true, calendar: String(targetCal.name()) });
  }

  if (verb === "delete") {
    const targetUid = arg1;
    const calName = arg2;
    const cals = app.calendars();
    for (let i = 0; i < cals.length; i++) {
      if (calName && String(cals[i].name()) !== calName) continue;
      const matches = cals[i].events.whose({ uid: targetUid })();
      if (matches && matches.length) {
        const title = String(matches[0].summary());
        app.delete(matches[0]);
        return JSON.stringify({ ok: true, summary: title });
      }
    }
    return JSON.stringify({ ok: false, error: "Event not found" });
  }

  if (verb === "open") {
    app.activate();
    if (arg1) {
      const epoch = Number(arg1);
      if (epoch > 0) {
        try { app.viewCalendar({ at: new Date(epoch * 1000) }); } catch (e) {}
      }
    }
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
      markdown = "# Heme can't access Calendar yet\n\n1. Press Return to open **Privacy & Security → Automation**.\n2. Turn on **Calendar** under **Heme**.\n3. Come back and open **Apple Calendar** again.",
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
        markdown = "# Calendar did not answer\n\nIf macOS asked whether Heme may control **Calendar**, allow it and try again.",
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
    error("Calendar: " .. (msg ~= "" and msg or "request failed"))
  end
  local decoded, dec_err = heme.json_decode(run.stdout)
  if not decoded then
    error("Calendar: invalid response (" .. tostring(dec_err) .. ")")
  end
  return decoded
end

local MEETING_HOSTS = { "zoom.us", "zoom.com", "meet.google.com", "teams.microsoft.com", "teams.live.com", "webex.com", "facetime.apple.com", "whereby.com" }

local function is_meeting_url(url)
  local host = url:match("^https?://([^/%?#]+)") or ""
  -- "https://zoom.us@example.com" goes to example.com.
  host = "." .. host:gsub("^.*@", ""):gsub(":%d+$", ""):lower()
  for i = 1, #MEETING_HOSTS do
    local known = "." .. MEETING_HOSTS[i]
    if host:sub(-#known) == known then return true end
  end
  return false
end

-- The event's meeting link, or else its first link. Anyone can send an invitation, so the two are labelled differently.
local function extract_link(ev)
  local first
  local sources = { ev.url or "", ev.location or "", ev.description or "" }
  for i = 1, #sources do
    for url in sources[i]:gmatch("https?://[%w%-%._~:/%?#%[%]@!$&'()*+,;=%%]+") do
      -- Strip trailing punctuation often found in prose descriptions.
      url = url:gsub("[%)%]%.,;>]+$", "")
      if is_meeting_url(url) then return url, true end
      first = first or url
    end
  end
  return first, false
end

local function parse_start_input(text)
  local parse_js = [[
function run(argv) {
  const s = (argv[0] || "").trim();
  const now = new Date();
  let d = null;
  const lower = s.toLowerCase();
  if (lower === "now") {
    d = now;
  } else if (lower === "today") {
    d = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 9, 0, 0);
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
  return nil, "Could not parse start time. Try: today 14:00, tomorrow 09:30, or 2026-12-30 14:00"
end

local last_events_by_key = {}

local function render_events(only_today)
  local days = type(heme.settings) == "table" and tonumber(heme.settings.days) or 14
  local data, fallback = call_jxa("events", tostring(days), only_today and "today" or "", 8)
  if not data then return fallback end

  last_events_by_key = {}
  local items = {}
  local events = data.events or {}

  for i = 1, #events do
    local ev = events[i]
    local key = ev.uid .. "@" .. tostring(ev.startEpoch or i)
    -- An invitation can be in two calendars, and Heme refuses a list with a repeated id.
    if last_events_by_key[key] then key = key .. "#" .. i end
    last_events_by_key[key] = ev

    local meeting_url, is_meeting = extract_link(ev)
    local sub_parts = {}
    if ev.calendar and ev.calendar ~= "" then sub_parts[#sub_parts + 1] = ev.calendar end
    if trim(ev.location) ~= "" then sub_parts[#sub_parts + 1] = trim(ev.location) end

    local accessory = only_today and ev.timeRange or (ev.dayLabel .. " · " .. ev.timeRange)
    local copy_text = ev.summary .. " (" .. ev.dayLabel .. ", " .. ev.timeRange .. ")" ..
      (trim(ev.location) ~= "" and (" — " .. trim(ev.location)) or "")

    local actions = {}
    if meeting_url then
      actions[#actions + 1] = {
        id = "join-link",
        title = is_meeting and "Open Meeting Link" or "Open Link",
        effects = { { type = "open", target = meeting_url } },
      }
    end
    actions[#actions + 1] = { id = "inspect:" .. key, title = "Inspect Event" }
    actions[#actions + 1] = { id = "open-date:" .. tostring(ev.startEpoch or 0), title = "Open in Calendar" }
    actions[#actions + 1] = {
      id = "copy-summary",
      title = "Copy Event Summary",
      effects = {
        { type = "copy", text = copy_text },
        { type = "toast", message = "Copied event summary", tone = "success" },
        { type = "close" },
      },
    }
    actions[#actions + 1] = { id = "delete:" .. key, title = "Delete Event" }
    actions[#actions + 1] = { id = only_today and "refresh-today" or "refresh-upcoming", title = "Refresh" }

    items[#items + 1] = {
      id = key,
      title = ev.summary,
      subtitle = table.concat(sub_parts, " · "),
      icon = is_meeting and "video" or "calendar",
      accessory = accessory,
      keywords = { ev.calendar or "", ev.location or "", ev.dayLabel or "" },
      actions = actions,
    }
  end

  return {
    view = {
      type = "list",
      placeholder = only_today and "Filter today's events..." or "Search upcoming events...",
      empty = only_today and "No events scheduled for today" or "No upcoming events",
      items = items,
    },
  }
end

local function render_event_detail(key)
  local ev = last_events_by_key[key]
  if not ev then
    return { effects = { { type = "toast", message = "Event not found", tone = "error" } } }
  end

  local meeting_url, is_meeting = extract_link(ev)
  local lines = { "# " .. ev.summary, "" }
  if trim(ev.description) ~= "" then
    lines[#lines + 1] = trim(ev.description)
  else
    lines[#lines + 1] = "_No description._"
  end

  local metadata = {
    { label = "When", value = ev.dayLabel .. " · " .. ev.timeRange },
    { label = "Calendar", value = ev.calendar or "" },
  }
  if trim(ev.location) ~= "" then
    metadata[#metadata + 1] = { label = "Location", value = trim(ev.location) }
  end
  if meeting_url then
    metadata[#metadata + 1] = { label = "Link", value = meeting_url }
  end

  local actions = {}
  if meeting_url then
    actions[#actions + 1] = {
      id = "join-link",
      title = is_meeting and "Open Meeting Link" or "Open Link",
      effects = { { type = "open", target = meeting_url } },
    }
  end
  actions[#actions + 1] = { id = "open-date:" .. tostring(ev.startEpoch or 0), title = "Open in Calendar" }
  actions[#actions + 1] = { id = "delete:" .. key, title = "Delete Event" }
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

local function render_new_form(values, errors)
  local data, fallback = call_jxa("calendars", "", "", 8)
  if not data then return fallback end

  local options = {}
  for i = 1, #(data.calendars or {}) do
    local c = data.calendars[i]
    if c.writable then
      options[#options + 1] = { value = c.name, title = c.name }
    end
  end
  if #options == 0 then
    options[1] = { value = "", title = "Default" }
  end

  local vals = values or {}
  local errs = errors or {}
  return {
    view = {
      type = "form",
      id = "new-event",
      submit_title = "Create Event",
      fields = {
        {
          id = "title",
          label = "Title",
          type = "text",
          value = vals.title or "",
          placeholder = "Design review",
          required = true,
          error = errs.title,
        },
        {
          id = "calendar",
          label = "Calendar",
          type = "select",
          value = (vals.calendar and vals.calendar ~= "") and vals.calendar or options[1].value,
          options = options,
        },
        {
          id = "start",
          label = "Start",
          type = "text",
          value = vals.start or "today 14:00",
          placeholder = "today 14:00, tomorrow 09:30, or 2026-12-30 14:00",
          required = true,
          error = errs.start,
        },
        {
          id = "duration",
          label = "Duration",
          type = "select",
          value = vals.duration or "60",
          options = {
            { value = "15", title = "15 minutes" },
            { value = "30", title = "30 minutes" },
            { value = "45", title = "45 minutes" },
            { value = "60", title = "1 hour" },
            { value = "120", title = "2 hours" },
            { value = "allday", title = "All day" },
          },
        },
        {
          id = "location",
          label = "Location",
          type = "text",
          value = vals.location or "",
          placeholder = "Optional location or meeting URL",
        },
        {
          id = "notes",
          label = "Notes",
          type = "multiline",
          value = vals.notes or "",
          placeholder = "Optional agenda or notes...",
        },
      },
    },
  }
end

-- Return keeps the event; deleting takes a second key.
local function confirm_delete(command, key)
  local ev = last_events_by_key[key]
  if not ev then
    return { effects = { { type = "toast", message = "Event not found", tone = "error" } } }
  end
  local what = "“" .. ev.summary .. "” will be deleted from " .. ev.calendar .. "."
  if ev.repeats then what = what .. " **It repeats, and every occurrence will be deleted.**" end
  return {
    view = {
      type = "detail",
      markdown = "# Delete this event?\n\n" .. what .. "\n\nPress ⌘↵ to **Delete Event**, or ↵ to keep it.",
      actions = {
        { id = command == "today" and "refresh-today" or "refresh-upcoming", title = "Keep Event" },
        { id = "confirm-delete:" .. key, title = "Delete Event" },
      },
    },
  }
end

function open(command, query_text)
  if command == "upcoming" then
    return render_events(false)
  elseif command == "today" then
    return render_events(true)
  elseif command == "new" then
    return render_new_form({ title = trim(query_text) }, {})
  end
  error("Unknown command: " .. tostring(command))
end

function action(command, act, item)
  if act == "refresh-upcoming" then
    return render_events(false)
  end
  if act == "refresh-today" then
    return render_events(true)
  end

  local open_epoch = act:match("^open%-date:(%d+)$")
  if open_epoch then
    call_jxa("open", open_epoch, "", 5)
    return { effects = { { type = "close" } } }
  end

  local inspect_key = act:match("^inspect:(.+)$")
  if inspect_key then
    return render_event_detail(inspect_key)
  end

  local ask_key = act:match("^delete:(.+)$")
  if ask_key then return confirm_delete(command, ask_key) end

  local delete_key = act:match("^confirm%-delete:(.+)$")
  if delete_key then
    local ev = last_events_by_key[delete_key]
    if not ev then
      return { effects = { { type = "toast", message = "Event not found", tone = "error" } } }
    end
    local data, fallback = call_jxa("delete", ev.uid, ev.calendar or "", 10)
    if not data then return fallback end
    if not data.ok then
      return { effects = { { type = "toast", message = data.error or "Failed to delete event", tone = "error" } } }
    end
    local reply = render_events(command == "today")
    reply.effects = { { type = "toast", message = "Deleted: " .. (data.summary or ""), tone = "info" } }
    return reply
  end

  return {}
end

function submit(command, form_id, values)
  local title = trim(values.title)
  if title == "" then
    return render_new_form(values, { title = "Title is required" })
  end

  local start_epoch, serr = parse_start_input(values.start or "")
  if not start_epoch then
    return render_new_form(values, { start = serr })
  end

  local allday = values.duration == "allday"
  local mins = allday and 1440 or (tonumber(values.duration) or 60)
  local end_epoch = start_epoch + mins * 60

  local payload = heme.json_encode({
    title = title,
    calendar = values.calendar or "",
    startEpoch = start_epoch,
    endEpoch = end_epoch,
    allday = allday,
    location = trim(values.location),
    notes = trim(values.notes),
  })

  local data, fallback = call_jxa("create", payload, "", 10)
  if not data then return fallback end
  if not data.ok then
    return { effects = { { type = "toast", message = data.error or "Failed to create event", tone = "error" } } }
  end
  return {
    effects = {
      { type = "toast", message = "Event created in " .. (data.calendar or "Calendar"), tone = "success" },
      { type = "close" },
    },
  }
end
