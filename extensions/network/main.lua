local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function run_out(cmd, args, timeout)
  local res = heme.run({ cmd = cmd, args = args, timeout = timeout or 3 })
  if res and res.status == 0 then
    return trim(res.stdout or "")
  end
  return nil
end

local function row(id, title, subtitle, value, icon, keywords)
  return {
    id = id,
    title = title,
    subtitle = subtitle,
    accessory = "Copy",
    icon = icon or "network",
    keywords = keywords or { title, subtitle, value },
    actions = {
      {
        id = "copy",
        title = "Copy " .. subtitle,
        effects = {
          { type = "copy", text = value },
          { type = "toast", message = "Copied " .. value, tone = "success" },
          { type = "close" },
        },
      },
      { id = "refresh", title = "Refresh" },
    },
  }
end

local function build_view()
  local items = {}

  -- Active default route interface & gateway
  local route_out = run_out("/sbin/route", { "-n", "get", "default" }) or ""
  local default_iface = route_out:match("interface:%s*(%S+)")
  local gateway = route_out:match("gateway:%s*(%S+)")

  -- Local IP on default interface (or en0 fallback)
  local primary_iface = default_iface or "en0"
  local local_ip = run_out("/usr/sbin/ipconfig", { "getifaddr", primary_iface })
  if local_ip and local_ip ~= "" then
    items[#items + 1] = row("local-ip", local_ip, "Local IP (" .. primary_iface .. ")", local_ip, "laptopcomputer", { "local", "lan", "ip", primary_iface })
  end

  -- Public IP (short timeout so offline mode never hangs)
  local pub = heme.http({ url = "https://api.ipify.org", method = "GET", timeout = 3 })
  if pub and pub.status == 200 and pub.body then
    local pub_ip = trim(pub.body)
    if pub_ip ~= "" then
      items[#items + 1] = row("public-ip", pub_ip, "Public IPv4", pub_ip, "globe", { "public", "external", "wan", "ip" })
    end
  end

  -- Default gateway
  if gateway and gateway ~= "" then
    items[#items + 1] = row("gateway", gateway, "Default Gateway", gateway, "wifi.router", { "gateway", "router" })
  end

  -- Wi-Fi interface info
  local wifi_iface = run_out("/usr/sbin/networksetup", { "-listallhardwareports" }) or ""
  local wifi_dev = wifi_iface:match("Wi%-Fi%s*\nDevice:%s*(%S+)")
  if wifi_dev then
    local summary = run_out("/usr/sbin/ipconfig", { "getsummary", wifi_dev }) or ""
    local ssid = summary:match("%sSSID%s*:%s*([^\r\n]+)")
    if ssid and trim(ssid) ~= "" and trim(ssid) ~= "<redacted>" then
      ssid = trim(ssid)
      items[#items + 1] = row("wifi-ssid", ssid, "Wi-Fi Network (" .. wifi_dev .. ")", ssid, "wifi", { "wifi", "ssid", "wireless" })
    end
    local mac = run_out("/usr/sbin/networksetup", { "-getmacaddress", wifi_dev }) or ""
    local mac_addr = mac:match("([0-9a-fA-F:]+:%x%x)")
    if mac_addr then
      items[#items + 1] = row("mac", mac_addr, "MAC Address (" .. wifi_dev .. ")", mac_addr, "cpu", { "mac", "hardware", "address" })
    end
  end

  -- DNS servers
  local dns_out = run_out("/usr/sbin/scutil", { "--dns" }) or ""
  local dns_seen = {}
  local dns_list = {}
  for addr in dns_out:gmatch("nameserver%[%d+%]%s*:%s*(%S+)") do
    if not dns_seen[addr] then
      dns_seen[addr] = true
      dns_list[#dns_list + 1] = addr
      if #dns_list >= 4 then break end
    end
  end
  if #dns_list > 0 then
    local dns_str = table.concat(dns_list, ", ")
    items[#items + 1] = row("dns", dns_str, "DNS Servers", dns_str, "server.rack", { "dns", "nameserver" })
  end

  -- Hostname
  local host = run_out("/bin/hostname", {})
  if host and host ~= "" then
    items[#items + 1] = row("hostname", host, "Hostname", host, "desktopcomputer", { "hostname", "machine" })
  end

  return {
    view = {
      type = "list",
      placeholder = "Filter network details...",
      empty = "No active network interfaces found",
      items = items,
    },
  }
end

function open(command, q)
  if command ~= "info" then
    error("Unknown command: " .. tostring(command))
  end
  return build_view()
end

function action(command, act, item)
  if command == "info" and act == "refresh" then
    local reply = build_view()
    reply.effects = { { type = "toast", message = "Network info refreshed", tone = "info" } }
    return reply
  end
  error("Unknown action: " .. tostring(act))
end