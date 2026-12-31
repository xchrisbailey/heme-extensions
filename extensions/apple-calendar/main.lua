-- Apple Calendar: today's schedule and upcoming events, read by Heme itself.

local MONTHS = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local WEEKDAYS = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" }
local MONTH_SHIFT = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }

local function trim(s)
  if type(s) ~= "string" then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function page(markdown, retry)
  return {
    view = {
      type = "detail",
      markdown = markdown,
      actions = { { id = retry, title = "Try Again" } },
    },
  }
end

local function failure_page(message, reason, retry)
  if reason == "waiting" then
    return page("# Allow access to your calendar\n\nmacOS is asking whether Heme may see your calendar. Choose **Allow Full Access**, then press ↵ to try again.\n\nmacOS has no read-only choice. This extension can only read events.", retry)
  end
  if reason == "denied" then
    return page("# Heme can't see your calendar\n\n1. Open **System Settings → Privacy & Security → Calendars**.\n2. Give **Heme** full access.\n3. Press ↵ to try again.", retry)
  end
  return page("# Could not read your calendar\n\n" .. tostring(message), retry)
end

-- "2026-12-30T14:05" as "Wed Dec 30" and "2:05 PM".
local function date_text(stamp)
  local y, m, d = stamp:match("^(%d+)-(%d+)-(%d+)")
  y, m, d = tonumber(y), tonumber(m), tonumber(d)
  local shifted = m < 3 and y - 1 or y
  local weekday = (shifted + math.floor(shifted / 4) - math.floor(shifted / 100) + math.floor(shifted / 400) + MONTH_SHIFT[m] + d) % 7
  return WEEKDAYS[weekday + 1] .. " " .. MONTHS[m] .. " " .. d
end

local function time_text(stamp)
  local h, m = stamp:match("T(%d+):(%d+)")
  h = tonumber(h)
  return ((h % 12 == 0) and 12 or h % 12) .. ":" .. m .. (h >= 12 and " PM" or " AM")
end

local function same_date(a, b)
  return a:sub(1, 10) == b:sub(1, 10)
end

local function when(ev)
  -- An event that began on an earlier day is listed under today.
  local day = ev.day <= 0 and "Today" or ev.day == 1 and "Tomorrow" or date_text(ev.starts)
  if ev.all_day then
    return day, same_date(ev.starts, ev.ends) and "All day" or ("All day until " .. date_text(ev.ends))
  end
  local ends = (same_date(ev.starts, ev.ends) and "" or date_text(ev.ends) .. " ") .. time_text(ev.ends)
  if ev.day < 0 then return day, "Until " .. ends end
  return day, time_text(ev.starts) .. " – " .. ends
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
  local sources = { ev.url, ev.location, ev.notes }
  for i = 1, #sources do
    for url in sources[i]:gmatch("https?://[%w%-%._~:/%?#%[%]@!$&'()*+,;=%%]+") do
      -- Strip trailing punctuation often found in prose.
      url = url:gsub("[%)%]%.,;>]+$", "")
      if is_meeting_url(url) then return url, true end
      first = first or url
    end
  end
  return first, false
end

local function link_action(url, is_meeting)
  return {
    id = "join-link",
    title = is_meeting and "Open Meeting Link" or "Open Link",
    effects = { { type = "open", target = url }, { type = "close" } },
  }
end

local CALENDAR_ACTION = {
  id = "open-calendar",
  title = "Open Calendar",
  effects = { { type = "launch", app = "Calendar" }, { type = "close" } },
}

local shown = {}

local function render_events(command)
  local today = command == "today"
  local refresh = "refresh-" .. command
  if not heme.calendar_events then
    return page("# Update Heme\n\nThis extension needs Heme 0.3.8 or later.", refresh)
  end
  local days = today and 1 or math.max(1, math.min(366, tonumber(heme.settings.days) or 14))
  local events, message, reason = heme.calendar_events({ days = days })
  if not events then return failure_page(message, reason, refresh) end

  shown = {}
  local items = {}
  for i = 1, #events do
    local ev = events[i]
    if not ev.declined then
      -- An invitation can be in two calendars, and Heme refuses a list with a repeated id.
      local key = ev.id
      if shown[key] then key = key .. "#" .. i end
      shown[key] = ev

      local title = trim(ev.title) ~= "" and trim(ev.title) or "Untitled event"
      local location = trim(ev.location):gsub("%s*\n%s*", ", ")
      local day, time = when(ev)
      local link, is_meeting = extract_link(ev)
      local about = {}
      if ev.canceled then about[#about + 1] = "Canceled" end
      if ev.calendar ~= "" then about[#about + 1] = ev.calendar end
      if location ~= "" then about[#about + 1] = location end

      local actions = {}
      if link then actions[1] = link_action(link, is_meeting) end
      actions[#actions + 1] = { id = "inspect:" .. key, title = "Show Details" }
      actions[#actions + 1] = CALENDAR_ACTION
      actions[#actions + 1] = {
        id = "copy",
        title = "Copy Event",
        effects = {
          { type = "copy", text = title .. " (" .. day .. ", " .. time .. ")" .. (location ~= "" and " — " .. location or "") },
          { type = "toast", message = "Copied event", tone = "success" },
          { type = "close" },
        },
      }
      actions[#actions + 1] = { id = refresh, title = "Refresh" }

      items[#items + 1] = {
        id = key,
        title = title,
        subtitle = table.concat(about, " · "),
        icon = is_meeting and "video" or "calendar",
        accessory = today and time or (day .. " · " .. time),
        keywords = { ev.calendar, location, day },
        actions = actions,
      }
    end
  end

  return {
    view = {
      type = "list",
      placeholder = today and "Filter today's events..." or "Search upcoming events...",
      empty = today and "Nothing scheduled today" or "No upcoming events",
      items = items,
    },
  }
end

local function render_details(key)
  local ev = shown[key]
  if not ev then
    return { effects = { { type = "toast", message = "Event not found", tone = "error" } } }
  end
  local day, time = when(ev)
  local link, is_meeting = extract_link(ev)
  local metadata = {
    { label = "When", value = day .. " · " .. time },
    { label = "Calendar", value = ev.calendar },
  }
  if ev.canceled then metadata[#metadata + 1] = { label = "Status", value = "Canceled" } end
  if ev.repeats then metadata[#metadata + 1] = { label = "Repeats", value = "Yes" } end
  if trim(ev.location) ~= "" then metadata[#metadata + 1] = { label = "Location", value = trim(ev.location) } end
  if link then metadata[#metadata + 1] = { label = "Link", value = link } end

  local actions = {}
  if link then actions[1] = link_action(link, is_meeting) end
  actions[#actions + 1] = CALENDAR_ACTION
  actions[#actions + 1] = { id = "back", title = "Back", effects = { { type = "pop" } } }

  local title = trim(ev.title) ~= "" and trim(ev.title) or "Untitled event"
  local notes = trim(ev.notes) ~= "" and trim(ev.notes) or "_No notes._"
  return {
    effects = {
      { type = "push", view = { type = "detail", markdown = "# " .. title .. "\n\n" .. notes, metadata = metadata, actions = actions } },
    },
  }
end

function open(command, query_text)
  return render_events(command)
end

function action(command, act, item)
  local key = act:match("^inspect:(.+)$")
  if key then return render_details(key) end
  if act == "refresh-today" or act == "refresh-upcoming" then return render_events(command) end
  return {}
end
