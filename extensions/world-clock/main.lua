local DEFAULT_ZONES = {
  { label = "UTC", tz = "UTC", keywords = "utc gmt zulu" },
  { label = "San Francisco", tz = "America/Los_Angeles", keywords = "sf pacific pst pdt california" },
  { label = "New York", tz = "America/New_York", keywords = "nyc eastern est edt" },
  { label = "Chicago", tz = "America/Chicago", keywords = "central cst cdt" },
  { label = "London", tz = "Europe/London", keywords = "uk gmt bst" },
  { label = "Berlin", tz = "Europe/Berlin", keywords = "cet cest europe paris" },
  { label = "Dubai", tz = "Asia/Dubai", keywords = "uae gst" },
  { label = "Bengaluru", tz = "Asia/Kolkata", keywords = "india ist mumbai delhi" },
  { label = "Singapore", tz = "Asia/Singapore", keywords = "sgt" },
  { label = "Tokyo", tz = "Asia/Tokyo", keywords = "japan jst" },
  { label = "Sydney", tz = "Australia/Sydney", keywords = "aest aedt australia" },
  { label = "Auckland", tz = "Pacific/Auckland", keywords = "nz nzst nzdt" },
}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function format_date(epoch, tz, fmt)
  local args = { "TZ=" .. tz, "/bin/date", "-r", tostring(math.floor(epoch)), "+" .. fmt }
  local res = heme.run({ cmd = "/usr/bin/env", args = args, timeout = 3 })
  if res and res.status == 0 then
    return trim(res.stdout or "")
  end
  return nil
end

local function format_local_date(epoch, fmt)
  local res = heme.run({ cmd = "/bin/date", args = { "-r", tostring(math.floor(epoch)), "+" .. fmt }, timeout = 3 })
  if res and res.status == 0 then
    return trim(res.stdout or "")
  end
  return nil
end

local function get_zones()
  if type(heme.settings) == "table" and type(heme.settings.zones) == "table" and #heme.settings.zones > 0 then
    local custom = {}
    for i = 1, #heme.settings.zones do
      local entry = heme.settings.zones[i]
      if type(entry) == "string" and entry ~= "" then
        local city = entry:match("([^/]+)$") or entry
        custom[#custom + 1] = { label = city:gsub("_", " "), tz = entry, keywords = entry }
      elseif type(entry) == "table" and type(entry.tz) == "string" then
        custom[#custom + 1] = {
          label = type(entry.label) == "string" and entry.label or entry.tz,
          tz = entry.tz,
          keywords = entry.tz,
        }
      end
    end
    if #custom > 0 then return custom end
  end
  return DEFAULT_ZONES
end

-- Prints one line per time zone. Kept constant: zones come from user settings and are passed as arguments.
local CLOCK_SCRIPT = [[
for tz do
  TZ="$tz" /bin/date -r "$0" "+%H:%M|%a %b %d|%Z (%z)|%Y-%m-%dT%H:%M:%S%z"
done]]

local function clock_view()
  local now = math.floor(heme.now())
  local zones = get_zones()
  local items = {}

  -- Batch all timezones in a single /bin/sh invocation to keep latency tiny.
  local args = { "-c", CLOCK_SCRIPT, tostring(now) }
  for i = 1, #zones do
    args[#args + 1] = zones[i].tz
  end
  local res = heme.run({ cmd = "/bin/sh", args = args, timeout = 5 })
  local lines = {}
  if res and res.status == 0 and res.stdout then
    for line in (res.stdout .. "\n"):gmatch("([^\r\n]*)\r?\n") do
      if line ~= "" then lines[#lines + 1] = line end
    end
  end

  for i = 1, #zones do
    local z = zones[i]
    local line = lines[i] or ""
    local hm, day, offset, iso = line:match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
    hm = hm or "??:??"
    day = day or ""
    offset = offset or z.tz
    iso = iso or ""
    items[i] = {
      id = z.tz .. "-" .. tostring(i),
      title = z.label .. " — " .. hm,
      subtitle = day .. " · " .. offset,
      accessory = hm,
      icon = "globe",
      keywords = { z.label, z.tz, z.keywords or "", offset },
      actions = {
        {
          id = "copy-time",
          title = "Copy Local Time",
          effects = {
            { type = "copy", text = z.label .. ": " .. hm .. " " .. day .. " (" .. offset .. ")" },
            { type = "toast", message = "Copied " .. z.label .. " time", tone = "success" },
            { type = "close" },
          },
        },
        {
          id = "copy-iso",
          title = "Copy ISO-8601",
          effects = {
            { type = "copy", text = iso },
            { type = "toast", message = "Copied ISO-8601", tone = "success" },
            { type = "close" },
          },
        },
        {
          id = "copy-unix",
          title = "Copy Unix Timestamp",
          effects = {
            { type = "copy", text = tostring(now) },
            { type = "toast", message = "Copied " .. tostring(now), tone = "success" },
            { type = "close" },
          },
        },
      },
    }
  end

  return {
    view = {
      type = "list",
      placeholder = "Filter cities or time zones...",
      empty = "No matching time zones",
      items = items,
    },
  }
end

local function parse_iso_to_epoch(text)
  local normalized = text
  if normalized:match("^%d%d%d%d%-%d%d%-%d%d$") then
    normalized = normalized .. "T00:00:00Z"
  end
  local formats = {
    "%Y-%m-%dT%H:%M:%SZ",
    "%Y-%m-%dT%H:%M:%S",
    "%Y-%m-%d %H:%M:%S",
    "%Y-%m-%d %H:%M",
  }
  for i = 1, #formats do
    local res = heme.run({ cmd = "/usr/bin/env", args = { "TZ=UTC", "/bin/date", "-j", "-f", formats[i], normalized, "+%s" }, timeout = 3 })
    if res and res.status == 0 then
      local n = tonumber(trim(res.stdout or ""))
      if n then return n end
    end
  end
  return nil
end

local function relative_time(epoch, now)
  local diff = math.floor(epoch - now)
  local abs = math.abs(diff)
  local suffix = diff >= 0 and "from now" or "ago"
  if abs < 5 then return "just now" end
  if abs < 60 then return tostring(abs) .. "s " .. suffix end
  if abs < 3600 then return tostring(math.floor(abs / 60)) .. "m " .. suffix end
  if abs < 86400 then return tostring(math.floor(abs / 3600)) .. "h " .. suffix end
  return tostring(math.floor(abs / 86400)) .. "d " .. suffix
end

local function copy_row(id, title, subtitle, value, icon)
  return {
    id = id,
    title = title,
    subtitle = subtitle,
    accessory = "Copy",
    icon = icon or "clock",
    actions = {
      {
        id = "copy",
        title = "Copy " .. subtitle,
        effects = {
          { type = "copy", text = value },
          { type = "toast", message = "Copied " .. subtitle, tone = "success" },
          { type = "close" },
        },
      },
    },
  }
end

local function epoch_view(text)
  local now = math.floor(heme.now())
  local raw = trim(text or "")
  local target = nil
  local note = nil

  if raw == "" or raw:lower() == "now" then
    target = now
    note = "Current time"
  else
    local num = tonumber(raw)
    if num then
      -- Treat 12+ digit numbers as milliseconds.
      if math.abs(num) >= 100000000000 then
        target = math.floor(num / 1000)
        note = "Parsed as milliseconds"
      else
        target = math.floor(num)
        note = "Parsed as seconds"
      end
    else
      target = parse_iso_to_epoch(raw)
      if target then note = "Parsed as UTC date" end
    end
  end

  if not target then
    return {
      view = {
        type = "list",
        placeholder = "Enter Unix seconds, milliseconds, or YYYY-MM-DD...",
        empty = "Could not parse '" .. raw .. "'. Try 1700000000 or 2026-12-28.",
        items = {},
      },
    }
  end

  local local_str = format_local_date(target, "%Y-%m-%d %H:%M:%S %Z (%a)") or ""
  local utc_iso = format_date(target, "UTC", "%Y-%m-%dT%H:%M:%SZ") or ""
  local rfc2822 = format_date(target, "UTC", "%a, %d %b %Y %H:%M:%S +0000") or ""
  local sec_str = tostring(target)
  local ms_str = tostring(target * 1000)
  local rel = relative_time(target, now)

  local items = {
    copy_row("local", local_str, "Local Time (" .. (note or "") .. ")", local_str, "clock"),
    copy_row("utc", utc_iso, "ISO-8601 (UTC)", utc_iso, "globe"),
    copy_row("unix-s", sec_str, "Unix Seconds", sec_str, "number"),
    copy_row("unix-ms", ms_str, "Unix Milliseconds", ms_str, "number"),
    copy_row("rfc", rfc2822, "RFC 2822 (UTC)", rfc2822, "calendar"),
    copy_row("rel", rel, "Relative to Now", rel, "hourglass"),
  }

  return {
    view = {
      type = "list",
      placeholder = "Enter Unix seconds, milliseconds, or YYYY-MM-DD...",
      empty = "No results",
      items = items,
    },
  }
end

function open(command, q)
  if command == "clock" then
    return clock_view()
  elseif command == "epoch" then
    return epoch_view(q or "")
  end
  error("Unknown command: " .. tostring(command))
end

function query(command, text)
  if command == "epoch" then
    return epoch_view(text or "")
  end
  return open(command, text)
end