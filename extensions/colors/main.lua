local PALETTE = {
  -- Tailwind core 500s + popular shades
  { "slate-500", "#64748B", "Tailwind" },
  { "slate-900", "#0F172A", "Tailwind" },
  { "zinc-500", "#71717A", "Tailwind" },
  { "zinc-900", "#18181B", "Tailwind" },
  { "red-500", "#EF4444", "Tailwind" },
  { "red-600", "#DC2626", "Tailwind" },
  { "orange-500", "#F97316", "Tailwind" },
  { "amber-500", "#F59E0B", "Tailwind" },
  { "yellow-500", "#EAB308", "Tailwind" },
  { "lime-500", "#84CC16", "Tailwind" },
  { "green-500", "#22C55E", "Tailwind" },
  { "emerald-500", "#10B981", "Tailwind" },
  { "teal-500", "#14B8A6", "Tailwind" },
  { "cyan-500", "#06B6D4", "Tailwind" },
  { "sky-500", "#0EA5E9", "Tailwind" },
  { "blue-500", "#3B82F6", "Tailwind" },
  { "blue-600", "#2563EB", "Tailwind" },
  { "indigo-500", "#6366F1", "Tailwind" },
  { "violet-500", "#8B5CF6", "Tailwind" },
  { "purple-500", "#A855F7", "Tailwind" },
  { "fuchsia-500", "#D946EF", "Tailwind" },
  { "pink-500", "#EC4899", "Tailwind" },
  { "rose-500", "#F43F5E", "Tailwind" },
  -- Classic CSS named colors
  { "crimson", "#DC143C", "CSS" },
  { "coral", "#FF7F50", "CSS" },
  { "tomato", "#FF6347", "CSS" },
  { "gold", "#FFD700", "CSS" },
  { "salmon", "#FA8072", "CSS" },
  { "turquoise", "#40E0D0", "CSS" },
  { "steelblue", "#4682B4", "CSS" },
  { "royalblue", "#4169E1", "CSS" },
  { "rebeccapurple", "#663399", "CSS" },
  { "hotpink", "#FF69B4", "CSS" },
  { "ivory", "#FFFFF0", "CSS" },
  { "charcoal", "#36454F", "Named" },
}

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function clamp(n, lo, hi)
  if n < lo then return lo end
  if n > hi then return hi end
  return n
end

local function round(n)
  return math.floor(n + 0.5)
end

local function parse_hex(s)
  local hex = s:gsub("^#", "")
  if #hex == 3 and hex:match("^[0-9a-fA-F]+$") then
    local r = tonumber(hex:sub(1, 1) .. hex:sub(1, 1), 16)
    local g = tonumber(hex:sub(2, 2) .. hex:sub(2, 2), 16)
    local b = tonumber(hex:sub(3, 3) .. hex:sub(3, 3), 16)
    return r, g, b
  elseif #hex == 6 and hex:match("^[0-9a-fA-F]+$") then
    local r = tonumber(hex:sub(1, 2), 16)
    local g = tonumber(hex:sub(3, 4), 16)
    local b = tonumber(hex:sub(5, 6), 16)
    return r, g, b
  end
  return nil
end

local function hsl_to_rgb(h, s, l)
  h = (h % 360) / 360
  s = clamp(s, 0, 100) / 100
  l = clamp(l, 0, 100) / 100
  if s == 0 then
    local v = round(l * 255)
    return v, v, v
  end
  local function hue2rgb(p, q, t)
    if t < 0 then t = t + 1 end
    if t > 1 then t = t - 1 end
    if t < 1 / 6 then return p + (q - p) * 6 * t end
    if t < 1 / 2 then return q end
    if t < 2 / 3 then return p + (q - p) * (2 / 3 - t) * 6 end
    return p
  end
  local q = l < 0.5 and l * (1 + s) or (l + s - l * s)
  local p = 2 * l - q
  return round(hue2rgb(p, q, h + 1 / 3) * 255),
         round(hue2rgb(p, q, h) * 255),
         round(hue2rgb(p, q, h - 1 / 3) * 255)
end

local function rgb_to_hsl(r, g, b)
  r, g, b = r / 255, g / 255, b / 255
  local max = math.max(r, g, b)
  local min = math.min(r, g, b)
  local l = (max + min) / 2
  local h, s = 0, 0
  if max ~= min then
    local d = max - min
    s = l > 0.5 and d / (2 - max - min) or d / (max + min)
    if max == r then
      h = (g - b) / d + (g < b and 6 or 0)
    elseif max == g then
      h = (b - r) / d + 2
    else
      h = (r - g) / d + 4
    end
    h = h * 60
  end
  return round(h), round(s * 100), round(l * 100)
end

local function parse_color(input)
  local s = trim(input)
  if s == "" then return nil end

  local r, g, b = parse_hex(s)
  if r then return r, g, b end

  local rr, gg, bb = s:match("^rgba?%(%s*(%d+)%s*,%s*(%d+)%s*,%s*(%d+)")
  if rr then
    return clamp(tonumber(rr), 0, 255), clamp(tonumber(gg), 0, 255), clamp(tonumber(bb), 0, 255)
  end

  local hh, ss, ll = s:match("^hsla?%(%s*(%d+)%s*,%s*(%d+)%%?%s*,%s*(%d+)%%?")
  if hh then
    return hsl_to_rgb(tonumber(hh), tonumber(ss), tonumber(ll))
  end

  local lower = s:lower()
  for i = 1, #PALETTE do
    if PALETTE[i][1] == lower then
      return parse_hex(PALETTE[i][2])
    end
  end

  return nil
end

local function format_items(r, g, b, label)
  local hex_upper = string.format("#%02X%02X%02X", r, g, b)
  local hex_lower = hex_upper:lower()
  local rgb_str = string.format("rgb(%d, %d, %d)", r, g, b)
  local h, s, l = rgb_to_hsl(r, g, b)
  local hsl_str = string.format("hsl(%d, %d%%, %d%%)", h, s, l)
  local swift_str = string.format("Color(red: %.3f, green: %.3f, blue: %.3f)", r / 255, g / 255, b / 255)
  local prefix = label and (label .. " · ") or ""

  local rows = {
    { id = "hex-upper", title = hex_upper, subtitle = prefix .. "HEX (uppercase)" },
    { id = "hex-lower", title = hex_lower, subtitle = prefix .. "HEX (lowercase)" },
    { id = "rgb", title = rgb_str, subtitle = prefix .. "RGB" },
    { id = "hsl", title = hsl_str, subtitle = prefix .. "HSL" },
    { id = "swiftui", title = swift_str, subtitle = prefix .. "SwiftUI Color" },
  }

  local items = {}
  for i = 1, #rows do
    local row = rows[i]
    items[i] = {
      id = row.id,
      title = row.title,
      subtitle = row.subtitle,
      accessory = "Copy",
      icon = "paintpalette",
      actions = {
        {
          id = "copy",
          title = "Copy " .. row.title,
          effects = {
            { type = "copy", text = row.title },
            { type = "toast", message = "Copied " .. row.title, tone = "success" },
            { type = "close" },
          },
        },
      },
    }
  end
  return items
end

local function palette_items(filter)
  local q = trim(filter or ""):lower()
  local items = {}
  for i = 1, #PALETTE do
    local name, hex, group = PALETTE[i][1], PALETTE[i][2], PALETTE[i][3]
    if q == "" or name:find(q, 1, true) or hex:lower():find(q, 1, true) or group:lower():find(q, 1, true) then
      local r, g, b = parse_hex(hex)
      local rgb_str = string.format("rgb(%d, %d, %d)", r, g, b)
      local h, s, l = rgb_to_hsl(r, g, b)
      local hsl_str = string.format("hsl(%d, %d%%, %d%%)", h, s, l)
      items[#items + 1] = {
        id = "pal-" .. name,
        title = name,
        subtitle = hex .. " · " .. rgb_str,
        accessory = group,
        icon = "paintpalette",
        actions = {
          {
            id = "copy-hex",
            title = "Copy HEX (" .. hex .. ")",
            effects = {
              { type = "copy", text = hex },
              { type = "toast", message = "Copied " .. hex, tone = "success" },
              { type = "close" },
            },
          },
          {
            id = "copy-rgb",
            title = "Copy RGB (" .. rgb_str .. ")",
            effects = {
              { type = "copy", text = rgb_str },
              { type = "toast", message = "Copied " .. rgb_str, tone = "success" },
              { type = "close" },
            },
          },
          {
            id = "copy-hsl",
            title = "Copy HSL (" .. hsl_str .. ")",
            effects = {
              { type = "copy", text = hsl_str },
              { type = "toast", message = "Copied " .. hsl_str, tone = "success" },
              { type = "close" },
            },
          },
        },
      }
    end
  end
  return items
end

local function color_view(text)
  local raw = trim(text or "")
  if raw ~= "" then
    local r, g, b = parse_color(raw)
    if r then
      return {
        view = {
          type = "list",
          placeholder = "Enter #hex, rgb(r,g,b), hsl(h,s%,l%) or a color name...",
          empty = "No matching color",
          items = format_items(r, g, b, raw),
        },
      }
    end
  end

  return {
    view = {
      type = "list",
      placeholder = "Enter #hex, rgb(r,g,b), hsl(h,s%,l%) or filter palette...",
      empty = "No matching palette color. Try #ff5733, rgb(99,102,241), or indigo-500.",
      items = palette_items(raw),
    },
  }
end

function open(command, q)
  if command ~= "convert" then
    error("Unknown command: " .. tostring(command))
  end
  return color_view(q or "")
end

function query(command, text)
  if command ~= "convert" then
    error("Unknown command: " .. tostring(command))
  end
  return color_view(text or "")
end