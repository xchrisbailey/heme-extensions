local B64_CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function base64_encode(data)
  local out = {}
  local len = #data
  local i = 1
  while i <= len do
    local b1 = data:byte(i) or 0
    local b2 = data:byte(i + 1)
    local b3 = data:byte(i + 2)
    local n = b1 * 65536 + (b2 or 0) * 256 + (b3 or 0)
    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1
    out[#out + 1] = B64_CHARS:sub(c1, c1)
    out[#out + 1] = B64_CHARS:sub(c2, c2)
    out[#out + 1] = b2 and B64_CHARS:sub(c3, c3) or "="
    out[#out + 1] = b3 and B64_CHARS:sub(c4, c4) or "="
    i = i + 3
  end
  return table.concat(out)
end

local B64_MAP = {}
for i = 1, #B64_CHARS do
  B64_MAP[B64_CHARS:sub(i, i)] = i - 1
end

local function base64_decode(str)
  local clean = str:gsub("%s+", "")
  if #clean == 0 or (#clean % 4) ~= 0 then
    return nil
  end
  local out = {}
  local i = 1
  while i <= #clean do
    local s1 = clean:sub(i, i)
    local s2 = clean:sub(i + 1, i + 1)
    local s3 = clean:sub(i + 2, i + 2)
    local s4 = clean:sub(i + 3, i + 3)
    local v1 = B64_MAP[s1]
    local v2 = B64_MAP[s2]
    if not v1 or not v2 then return nil end
    local v3 = s3 == "=" and 0 or B64_MAP[s3]
    local v4 = s4 == "=" and 0 or B64_MAP[s4]
    if not v3 or not v4 then return nil end
    local n = v1 * 262144 + v2 * 4096 + v3 * 64 + v4
    out[#out + 1] = string.char(math.floor(n / 65536) % 256)
    if s3 ~= "=" then
      out[#out + 1] = string.char(math.floor(n / 256) % 256)
    end
    if s4 ~= "=" then
      out[#out + 1] = string.char(n % 256)
    end
    i = i + 4
  end
  local decoded = table.concat(out)
  -- Reject binary/control-heavy garbage so arbitrary words don't pretend to be valid base64.
  for j = 1, #decoded do
    local b = decoded:byte(j)
    if b < 9 or (b > 13 and b < 32) or b == 127 then
      return nil
    end
  end
  return decoded
end

local function url_encode(str)
  return (str:gsub("([^%w%-_%.~])", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

local function url_decode(str)
  if not str:find("%%[0-9a-fA-F][0-9a-fA-F]") and not str:find("%+") then
    return nil
  end
  local decoded = str:gsub("%+", " "):gsub("%%([0-9a-fA-F][0-9a-fA-F])", function(hex)
    return string.char(tonumber(hex, 16))
  end)
  return decoded
end

local function slugify(str)
  local s = str:lower():gsub("[^a-z0-9]+", "-"):gsub("^%-+", ""):gsub("%-+$", "")
  return s
end

local function run_out(cmd, args, stdin)
  local res = heme.run({ cmd = cmd, args = args, stdin = stdin, timeout = 5 })
  if res and res.status == 0 then
    return trim(res.stdout or "")
  end
  return nil
end

local function copy_item(id, title, value, subtitle, icon, keywords)
  return {
    id = id,
    title = title,
    subtitle = subtitle or value,
    accessory = "Copy",
    icon = icon or "doc.on.clipboard",
    keywords = keywords or { title, value },
    actions = {
      {
        id = "copy",
        title = "Copy Value",
        effects = {
          { type = "copy", text = value },
          { type = "toast", message = "Copied " .. title, tone = "success" },
          { type = "close" },
        },
      },
      { id = "refresh", title = "Regenerate" },
    },
  }
end

local function generate_view()
  local uuid_upper = run_out("/usr/bin/uuidgen", {}) or ""
  local uuid_lower = uuid_upper:lower()
  local hex16 = run_out("/usr/bin/openssl", { "rand", "-hex", "16" }) or ""
  local hex32 = run_out("/usr/bin/openssl", { "rand", "-hex", "32" }) or ""
  local b64_24 = run_out("/usr/bin/openssl", { "rand", "-base64", "24" }) or ""
  local urlsafe = b64_24:gsub("%+", "-"):gsub("/", "_"):gsub("=+$", "")
  local now_s = tostring(math.floor(heme.now()))

  local items = {}
  if uuid_lower ~= "" then
    items[#items + 1] = copy_item("uuid-lower", uuid_lower, uuid_lower, "UUID v4 (lowercase)", "number", { "uuid", "guid", "v4", "lowercase" })
    items[#items + 1] = copy_item("uuid-upper", uuid_upper, uuid_upper, "UUID v4 (UPPERCASE)", "number", { "uuid", "guid", "v4", "uppercase" })
  end
  if hex16 ~= "" then
    items[#items + 1] = copy_item("hex-128", hex16, hex16, "Random 128-bit hex (32 chars)", "key", { "hex", "token", "secret", "128", "random" })
  end
  if hex32 ~= "" then
    items[#items + 1] = copy_item("hex-256", hex32, hex32, "Random 256-bit hex (64 chars)", "key", { "hex", "token", "secret", "256", "random" })
  end
  if urlsafe ~= "" then
    items[#items + 1] = copy_item("urlsafe", urlsafe, urlsafe, "Random URL-safe token (32 chars)", "key.fill", { "token", "password", "secret", "base64", "urlsafe" })
  end
  if b64_24 ~= "" then
    items[#items + 1] = copy_item("b64", b64_24, b64_24, "Random Base64 token (192-bit)", "lock", { "base64", "token", "secret", "random" })
  end
  items[#items + 1] = copy_item("unix-now", now_s, now_s, "Current Unix timestamp (seconds)", "clock", { "unix", "epoch", "timestamp", "now", "time" })

  return {
    view = {
      type = "list",
      placeholder = "Filter generated values (⌘K → Regenerate for fresh values)",
      empty = "Could not generate values",
      items = items,
    },
  }
end

local function encode_item(id, label, value, icon)
  return {
    id = id,
    title = value,
    subtitle = label,
    accessory = "Copy",
    icon = icon or "textformat",
    keywords = { label },
    actions = {
      {
        id = "copy",
        title = "Copy " .. label,
        effects = {
          { type = "copy", text = value },
          { type = "toast", message = "Copied " .. label, tone = "success" },
          { type = "close" },
        },
      },
    },
  }
end

local function encode_view(text)
  if type(text) ~= "string" or text == "" then
    return {
      view = {
        type = "list",
        placeholder = "Type text to encode, decode, or hash...",
        empty = "Start typing to see Base64, URL encoding, SHA-256, MD5, and more",
        items = {},
      },
    }
  end

  local items = {}
  items[#items + 1] = encode_item("b64-enc", "Base64 Encode", base64_encode(text), "arrow.right.square")

  local b64_dec = base64_decode(text)
  if b64_dec and b64_dec ~= "" then
    items[#items + 1] = encode_item("b64-dec", "Base64 Decode", b64_dec, "arrow.left.square")
  end

  local url_enc = url_encode(text)
  if url_enc ~= text then
    items[#items + 1] = encode_item("url-enc", "URL Encode", url_enc, "link")
  end

  local url_dec = url_decode(text)
  if url_dec and url_dec ~= text then
    items[#items + 1] = encode_item("url-dec", "URL Decode", url_dec, "link")
  end

  local sha256 = run_out("/usr/bin/shasum", { "-a", "256" }, text)
  if sha256 then
    sha256 = sha256:match("^(%S+)") or sha256
    items[#items + 1] = encode_item("sha256", "SHA-256", sha256, "lock.shield")
  end

  local md5 = run_out("/sbin/md5", { "-q" }, text)
  if md5 and md5 ~= "" then
    items[#items + 1] = encode_item("md5", "MD5", md5, "number.square")
  end

  local slug = slugify(text)
  if slug ~= "" and slug ~= text then
    items[#items + 1] = encode_item("slug", "Slug", slug, "textformat.abc")
  end

  local _, word_count = text:gsub("%S+", "")
  local stats = string.format("%d bytes · %d words", #text, word_count)
  items[#items + 1] = encode_item("stats", "Length & Word Count", stats, "chart.bar")

  return {
    view = {
      type = "list",
      placeholder = "Type text to encode, decode, or hash...",
      empty = "Start typing...",
      items = items,
    },
  }
end

function open(command, q)
  if command == "generate" then
    return generate_view()
  elseif command == "encode" then
    return encode_view(q or "")
  end
  error("Unknown command: " .. tostring(command))
end

function query(command, text)
  if command == "encode" then
    return encode_view(text or "")
  end
  return open(command, text)
end

function action(command, act, item)
  if command == "generate" and act == "refresh" then
    local reply = generate_view()
    reply.effects = { { type = "toast", message = "Generated fresh values", tone = "info" } }
    return reply
  end
  error("Unknown action: " .. tostring(act))
end