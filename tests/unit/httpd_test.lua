-- router/httpd.lua (the web server on firmware without uhttpd; root on the Airtel tarball): the
-- request is read with limits (line length, header count, a deadline for the head), and every
-- answer carries edge.HEADERS once, static files and API answers alike.
local T = ...
local nixio = require "nixio"
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

-- a bundle dir: the repository's router/ files, with settings of its own
local function bundle()
  local d = T.tmpdir()
  os.execute("for f in " .. q(T.ROOT .. "/router") .. "/*; do ln -s \"$f\" " .. q(d) .. "/; done; mkdir -p " .. q(d .. "/run") .. " " .. q(d .. "/data"))
  T.writef(d .. "/jiospidown.conf", ("config jiospidown 'main'\n\toption profile 'generic'\n\toption run_dir '%s/run'\n\toption data_dir '%s/data'\n\nconfig setup 'setup'\n\toption state 'complete'\n"):format(d, d))
  T.writef(d .. "/data/key", "k3y\n")
  return d
end
-- send raw bytes (a file) to httpd.lua; returns the answer and the seconds it took
local function serve(d, raw, env)
  local f = d .. "/req"; T.writef(f, raw)
  local t0 = nixio.gettimeofday()
  local out = T.sh("cd " .. q(d) .. " && env -i PATH=$PATH JIOSPIDOWN_BASE=" .. q(d) .. " " .. (env or "") .. " lua httpd.lua < " .. q(f) .. " 2>&1")
  return out, nixio.gettimeofday() - t0
end
local function count(out, name)
  local head = out:match("^(.-)\r\n\r\n") or out
  local n = 0; for _ in ("\n" .. head):gmatch("\n" .. name:gsub("%-", "%%-") .. ": ") do n = n + 1 end
  return n
end
local SEC = { "X-Frame-Options", "X-Content-Type-Options", "Referrer-Policy" }

T.test("httpd: static files and API answers carry the security headers once each", function()
  local d = bundle()
  local out = serve(d, "GET /index.html HTTP/1.0\r\nHost: x\r\n\r\n")
  T.match(out, "^HTTP/1.0 200 OK")
  for _, h in ipairs(SEC) do T.eq(count(out, h), 1, "static " .. h) end
  T.match(out, "\r\nX%-Frame%-Options: DENY\r\n"); T.match(out, "\r\nReferrer%-Policy: same%-origin\r\n")
  out = serve(d, "GET /api/x?op=doctor HTTP/1.0\r\nCookie: jiospidown_key=k3y\r\n\r\n")
  T.match(out, "^HTTP/1.0 404")
  for _, h in ipairs(SEC) do T.eq(count(out, h), 1, "api " .. h) end
  -- a POST body is read through the same bounded reader
  local body = '{"key":"k3y"}'
  out = serve(d, "POST /api/x?op=login HTTP/1.0\r\nContent-Type: application/json\r\nContent-Length: " .. #body .. "\r\n\r\n" .. body)
  T.match(out, "^HTTP/1.0 200 OK"); T.match(out, "Set%-Cookie: jiospidown_key=k3y;")
  out = serve(d, "GET /nope.html HTTP/1.0\r\n\r\n")
  T.match(out, "^HTTP/1.0 404"); T.eq(count(out, "X-Frame-Options"), 1)
end)

-- the dashboard's pages have their own addresses (/devices, /settings: www/app.js SLUG); like uhttpd's
-- -E /index.html, an address with no file and no dot is the dashboard, which reads the page from it
T.test("httpd: a page address is the dashboard, a missing file is still 404", function()
  local d = bundle()
  for _, p in ipairs({ "/devices", "/settings", "/devices/" }) do
    local out = serve(d, "GET " .. p .. " HTTP/1.0\r\nHost: x\r\n\r\n")
    T.match(out, "^HTTP/1.0 200 OK", p); T.match(out, "Content%-Type: text/html", p); T.match(out, 'src="app%.js%?v=%d+"', p)
  end
  T.match(serve(d, "GET /app.js HTTP/1.0\r\n\r\n"), "Content%-Type: text/javascript")
  T.match(serve(d, "GET /nope.js HTTP/1.0\r\n\r\n"), "^HTTP/1.0 404")
end)

T.test("httpd: a long request line, a long header, too many headers are refused", function()
  local d = bundle()
  T.match((serve(d, "GET /" .. string.rep("a", 9000) .. " HTTP/1.0\r\n\r\n")), "^HTTP/1.0 414")
  T.match((serve(d, "GET / HTTP/1.0\r\nX-Big: " .. string.rep("b", 9000) .. "\r\n\r\n")), "^HTTP/1.0 431")
  local many = {}; for i = 1, 70 do many[i] = "X-H" .. i .. ": v" end
  T.match((serve(d, "GET / HTTP/1.0\r\n" .. table.concat(many, "\r\n") .. "\r\n\r\n")), "^HTTP/1.0 431")
  -- no line end at all (a stream of bytes) stops at the line limit too
  T.match((serve(d, string.rep("G", 20000))), "^HTTP/1.0 414")
end)

T.test("httpd: a client that stops sending the head is cut off after the deadline", function()
  local d = bundle()
  local f = d .. "/done"
  local t0 = nixio.gettimeofday()
  -- the client sends the request line, then nothing for 4 s, keeping the connection open
  os.execute("cd " .. q(d) .. " && { printf 'GET / HTTP/1.0\\r\\nHost: x\\r\\n'; sleep 4; } | (env -i PATH=$PATH JIOSPIDOWN_BASE=" .. q(d) ..
             " JIOSPIDOWN_HTTPD_HEAD_S=1 lua httpd.lua > " .. q(d .. "/out") .. " 2>&1; date +%s > " .. q(f) .. ")")
  local took = tonumber((T.readf(f) or ""):match("%d+")) - t0
  T.match(T.readf(d .. "/out") or "", "^HTTP/1.0 408")
  T.ok(took <= 3, "answered after " .. took .. " s, not when the client gave up")
end)
