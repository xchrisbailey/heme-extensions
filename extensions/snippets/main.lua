local function data_file()
  return heme.data_dir .. "/snippets.json"
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function single_line_preview(text)
  local line = text:gsub("[\r\n]+", " "):gsub("%s+", " ")
  if #line > 90 then
    return line:sub(1, 87) .. "..."
  end
  return line
end

local function load_snippets()
  local text, read_err = heme.read_file(data_file())
  if text == nil then
    for _, entry in ipairs(heme.list_dir(heme.data_dir) or {}) do
      if entry.name == "snippets.json" then
        return nil, "Could not read snippets: " .. tostring(read_err)
      end
    end
    return {}, nil
  end
  local decoded, decode_err = heme.json_decode(text)
  if decoded == nil then
    return nil, "Could not parse snippets.json: " .. tostring(decode_err)
  end
  if type(decoded) ~= "table" then
    return nil, "snippets.json is not a list"
  end
  local snippets = {}
  for i = 1, #decoded do
    local s = decoded[i]
    if type(s) == "table" and type(s.id) == "string" and type(s.title) == "string" and type(s.content) == "string" then
      snippets[#snippets + 1] = {
        id = s.id,
        title = s.title,
        tags = type(s.tags) == "string" and s.tags or "",
        content = s.content,
      }
    end
  end
  return snippets, nil
end

local function save_snippets(snippets)
  local ok, err = heme.write_file(data_file(), heme.json_encode(snippets))
  if not ok then
    return nil, tostring(err)
  end
  return true, nil
end

local function list_reply(snippets)
  local items = {}
  for i = 1, #snippets do
    local s = snippets[i]
    local kw = { s.title, s.tags }
    if #s.content <= 256 then
      kw[#kw + 1] = s.content
    end
    items[i] = {
      id = s.id,
      title = s.title,
      subtitle = single_line_preview(s.content),
      accessory = s.tags ~= "" and s.tags or "Copy",
      icon = "doc.on.doc",
      keywords = kw,
      actions = {
        {
          id = "copy",
          title = "Copy Snippet",
          effects = {
            { type = "copy", text = s.content },
            { type = "toast", message = "Copied " .. s.title, tone = "success" },
            { type = "close" },
          },
        },
        {
          id = "view",
          title = "View Full Snippet",
          effects = {
            {
              type = "push",
              view = {
                type = "detail",
                markdown = "# " .. s.title .. "\n\n```\n" .. s.content .. "\n```",
                metadata = {
                  { label = "Tags", value = s.tags ~= "" and s.tags or "None" },
                  { label = "Length", value = tostring(#s.content) .. " chars" },
                },
                actions = {
                  {
                    id = "copy",
                    title = "Copy Snippet",
                    effects = {
                      { type = "copy", text = s.content },
                      { type = "toast", message = "Copied " .. s.title, tone = "success" },
                      { type = "close" },
                    },
                  },
                },
              },
            },
          },
        },
        { id = "delete", title = "Delete Snippet" },
      },
    }
  end
  return {
    view = {
      type = "list",
      placeholder = "Search snippets...",
      empty = "No snippets yet. Run 'New Snippet' to save one.",
      items = items,
    },
  }
end

local function form_reply(title, tags, content, title_err, content_err)
  return {
    view = {
      type = "form",
      id = "snippet",
      submit_title = "Save Snippet",
      fields = {
        {
          id = "title",
          label = "Title",
          type = "text",
          value = title or "",
          placeholder = "e.g. Git rebase interactive",
          required = true,
          error = title_err,
        },
        {
          id = "tags",
          label = "Tags",
          type = "text",
          value = tags or "",
          placeholder = "Optional keywords, e.g. git shell",
        },
        {
          id = "content",
          label = "Content",
          type = "multiline",
          value = content or "",
          placeholder = "Text to copy when selected...",
          required = true,
          error = content_err,
        },
      },
    },
  }
end

function open(command, q)
  if command == "search" then
    local snippets, err = load_snippets()
    if not snippets then error(err) end
    return list_reply(snippets)
  elseif command == "add" then
    return form_reply("", "", "", nil, nil)
  end
  error("Unknown command: " .. tostring(command))
end

function action(command, act, item)
  if command ~= "search" then
    error("Unknown command: " .. tostring(command))
  end
  if act ~= "delete" then
    error("Unknown action: " .. tostring(act))
  end
  if type(item) ~= "string" then
    error("Delete requires a snippet id")
  end
  local snippets, err = load_snippets()
  if not snippets then error(err) end
  local kept = {}
  local found = false
  for i = 1, #snippets do
    if snippets[i].id == item then
      found = true
    else
      kept[#kept + 1] = snippets[i]
    end
  end
  if not found then
    error("Snippet not found: " .. item)
  end
  local ok, save_err = save_snippets(kept)
  if not ok then error("Could not delete snippet: " .. tostring(save_err)) end
  local reply = list_reply(kept)
  reply.effects = { { type = "toast", message = "Snippet deleted", tone = "success" } }
  return reply
end

function submit(command, form, values)
  if command ~= "add" or form ~= "snippet" then
    error("Unknown form: " .. tostring(form))
  end
  values = type(values) == "table" and values or {}
  local title = trim(type(values.title) == "string" and values.title or "")
  local tags = trim(type(values.tags) == "string" and values.tags or "")
  local content = type(values.content) == "string" and values.content or ""

  local title_err = title == "" and "Title is required" or nil
  local content_err = trim(content) == "" and "Content is required" or nil
  if title_err or content_err then
    return form_reply(title, tags, content, title_err, content_err)
  end

  local snippets, err = load_snippets()
  if not snippets then
    local reply = form_reply(title, tags, content, nil, nil)
    reply.effects = { { type = "toast", message = err, tone = "error" } }
    return reply
  end

  local next_id = 1
  for i = 1, #snippets do
    local n = tonumber(snippets[i].id)
    if n and n >= next_id then next_id = n + 1 end
  end

  snippets[#snippets + 1] = {
    id = tostring(next_id),
    title = title,
    tags = tags,
    content = content,
  }
  local ok, save_err = save_snippets(snippets)
  if not ok then
    local reply = form_reply(title, tags, content, nil, nil)
    reply.effects = { { type = "toast", message = "Could not save: " .. tostring(save_err), tone = "error" } }
    return reply
  end

  local reply = list_reply(snippets)
  reply.effects = { { type = "toast", message = "Saved snippet: " .. title, tone = "success" } }
  return reply
end