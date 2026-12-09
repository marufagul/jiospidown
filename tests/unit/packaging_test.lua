-- packaging/: the manifest and the one staging step both builds use (packaging/stage.sh), the
-- tarball scripts (Airtel ones byte-identical to the pre-phase-6 ones), and the OpenWrt package
-- files (syntax, config, keep list, CGI entry). The package itself is built and installed by
-- dev/build-packages.sh and dev/smoke-packages.sh.
local T = ...
local REPO = T.ROOT
local PK = REPO .. "/packaging"
local FILES = PK .. "/openwrt/jiospidown/files"
local FS = require "nixio.fs"
local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function md5(p) return (T.sh("md5sum " .. q(p)):match("^(%x+)")) end
-- stage(target) -> dir, output: a whole tarball bundle (target = profile) or the package's root
local function stage(target)
  local d = T.tmpdir()
  local o = T.sh("sh " .. q(PK .. "/stage.sh") .. " " .. target .. " " .. q(d) .. " 2>&1; echo rc=$?")
  return d, o
end
local render = stage

-- packaging/manifest: { src, opt, pkg = { mode, path } | nil, tar = { mode, path } | nil, profiles }
local function manifest()
  local out = {}
  for l in T.readf(PK .. "/manifest"):gmatch("[^\n]+") do
    l = l:gsub("#.*", "")
    local w = {}
    for x in l:gmatch("%S+") do w[#w + 1] = x end
    if #w > 0 then
      T.ok(#w >= 5, "manifest line: " .. l)
      local e = { src = w[1]:gsub("%?$", ""), opt = w[1]:sub(-1) == "?", profiles = {} }
      if w[2] ~= "-" then e.pkg = { mode = w[2], path = w[3]:gsub("^/", "") } end
      if w[4] ~= "-" then e.tar = { mode = w[4], path = w[5] } end
      for i = 6, #w do e.profiles[w[i]] = true end
      out[#out + 1] = e
    end
  end
  return out
end
-- what a staged tree must hold: path -> mode (files only), from the manifest and the repository
local function expected(target)
  local want = {}
  for _, e in ipairs(manifest()) do
    local o
    if target == "package" then o = e.pkg elseif next(e.profiles) == nil or e.profiles[target] then o = e.tar end
    local src = REPO .. "/" .. e.src:gsub("{profile}", target)
    if o and FS.stat(src) then
      if o.mode == "tree" or o.mode == "www" then
        for f in T.sh("cd " .. q(src) .. " && find . -type f ! -name '._*' | sed 's|^./||'"):gmatch("[^\n]+") do
          want[o.path .. "/" .. f] = FS.stat(src .. "/" .. f, "modedec")
        end
      else
        want[o.path] = tonumber(o.mode)
      end
    else
      T.ok(not o or e.opt, "manifest source missing: " .. e.src)
    end
  end
  return want
end
local function staged(d)
  local got = {}
  for f in T.sh("cd " .. q(d) .. " && find . -type f | sed 's|^./||'"):gmatch("[^\n]+") do got[f] = FS.stat(d .. "/" .. f, "modedec") end
  return got
end

-- every router-side shell script checked with tests/lib/minpath.lua.
T.test("router-side scripts: valid shell syntax and portable helpers", function()
  local MP = require "minpath"
  local g = render("generic-tarball")
  local files = {
    g .. "/install.sh", g .. "/start.sh", g .. "/stop.sh", g .. "/uninstall.sh", PK .. "/tarball/jiospidown.sh",
    REPO .. "/router/adblock.sh", REPO .. "/router/turso-send.sh",
  }
  local bad = {}
  for _, f in ipairs(files) do
    for _, x in ipairs(MP.offenders(T.readf(f) or "", { "have md5sum", "^%s*TOOLS=" })) do bad[#bad + 1] = f:match("[^/]+/[^/]+$") .. ":" .. x end
  end
  T.eq(table.concat(bad, "\n"), "", "calls to missing utilities")
end)

-- the one-command installer (install.sh at the repository root)
T.test("install.sh: valid shell and safe download URLs", function()
  local f = REPO .. "/install.sh"
  local s = T.readf(f)
  T.eq(T.sh("sh -n " .. q(f) .. " 2>&1; echo $?"), "0\n", "syntax")
  T.ok(not s:find("command %-v"), "avoid command -v where sh lacks it")
  local MP = require "minpath"
  T.eq(table.concat(MP.offenders(s, { "have sha256sum", "neither sha256sum nor openssl", "mktemp %-d .* 2>/dev/null%) &&" }), "\n"), "", "calls to missing utilities")
  T.match(s, "https://raw%.githubusercontent%.com/marufagul/jiospidown/dist/install%.sh")
  T.ok(not s:find("jiospidown/main/install.sh", 1, true), "the one-liner runs the released copy, not main's")
  T.ok(not s:find("api.github.com", 1, true), "no download through GitHub's API")
end)

T.test("stage generic-tarball: valid shell, no template left", function()
  local d, o = render("generic-tarball")
  T.match(o, "rc=0")
  for _, f in ipairs({ "install.sh", "start.sh", "stop.sh", "uninstall.sh" }) do
    local s = T.readf(d .. "/" .. f)
    T.ok(s, f)
    T.eq(T.sh("sh -n " .. q(d .. "/" .. f) .. " 2>&1; echo $?"), "0\n", f .. " syntax")
    T.ok(not s:find("@@", 1, true) and not s:find("#@", 1, true), f .. ": template markers left")
    for _, w in ipairs({ "/tmp/app", "cf-dns", "192.168.1.", "br0", "net" .. "dash" }) do T.ok(not s:find(w, 1, true), f .. " mentions " .. w) end
  end
  T.match(T.readf(d .. "/install.sh"), "_init%-token")
  T.match(T.readf(d .. "/start.sh"), "uhttpd %-f %-S %-D [^\n]*%-h %$B/www ")
  local conf = require("jiospidown.settings").parse(T.readf(d .. "/jiospidown.conf"))
  T.eq(conf[2].type, "setup"); T.eq(conf[2].o.state, "new")
  T.same(conf[3].o.listen, { "lan" })
end)

T.test("stage: unknown profile, missing value and unbalanced blocks are errors", function()
  local _, o = render("nope")
  T.match(o, "unknown profile nope"); T.match(o, "rc=1")
  local d = T.tmpdir()
  T.writef(d .. "/t.in", "a @@MISSING_VALUE@@\n")
  T.match(T.sh("awk -f " .. q(PK .. "/tarball/render.awk") .. " " .. q(d .. "/t.in") .. " 2>&1; echo rc=$?"), "no value for MISSING_VALUE.*rc=1")
  T.writef(d .. "/u.in", "#@if X\na\n")
  T.match(T.sh("X=1 awk -f " .. q(PK .. "/tarball/render.awk") .. " " .. q(d .. "/u.in") .. " 2>&1; echo rc=$?"), "missing #@endif.*rc=1")
  T.writef(d .. "/v.in", "#@if X\nx-on\n#@if !Y\ny-off\n#@else\ny-on\n#@endif\n#@else\nx-off\n#@endif\nv=@@V@@ @@ not-a-name @@\n")
  T.eq(T.sh("X=1 Y=0 V='a&b\\1' awk -f " .. q(PK .. "/tarball/render.awk") .. " " .. q(d .. "/v.in")), "x-on\ny-off\nv=a&b\\1 @@ not-a-name @@\n")
  T.eq(T.sh("X=0 Y=1 V= awk -f " .. q(PK .. "/tarball/render.awk") .. " " .. q(d .. "/v.in")), "x-off\nv= @@ not-a-name @@\n")
end)

T.test("package files: shell syntax", function()
  for _, f in ipairs({ FILES .. "/jiospidown.init.in", FILES .. "/jiospidown.defaults", FILES .. "/jiospidown.cli", PK .. "/stage.sh",
                       PK .. "/tarball/jiospidown.sh", REPO .. "/build.sh", REPO .. "/dev/build-packages.sh",
                       REPO .. "/dev/smoke-packages.sh", REPO .. "/dev/openwrt-test/smoke-package.sh", REPO .. "/dev/openwrt-test/smoke-tarball.sh",
                       REPO .. "/dev/openwrt-test/smoke-get.sh", REPO .. "/dev/publish-r2.sh", REPO .. "/dev/release.sh",
                       FILES .. "/jiospidown-tunnel.init", FILES .. "/tunnel-run" }) do
    T.eq(T.sh("sh -n " .. q(f) .. " 2>&1; echo $?"), "0\n", f)
  end
end)

T.test("remote fakes: shell syntax", function()
  local fx = REPO .. "/tests/fixtures/remote"
  for _, f in ipairs({ "bin/apk", "bin/opkg", "bin/fakepkg.sh", "bin/tailscale", "bin/tailscaled", "bin/curl", "bin/uclient-fetch",
                       "init/tailscale", "init/cloudflared", "init/jiospidown-tunnel", "init/recorder", "sandbox-bin/uci", "sandbox-bin/ip", "sandbox-bin/uname", "sandbox-bin/logread" }) do
    T.eq(T.sh("sh -n " .. q(fx .. "/" .. f) .. " 2>&1; echo $?"), "0\n", f)
  end
  T.ok(T.sh("[ -x " .. q(FILES .. "/tunnel-run") .. " ] && echo x") == "x\n", "tunnel-run is executable")
end)

T.test("manifest: every source exists, every shipped file has a line, the Makefile stages it", function()
  local listed = {}
  for _, e in ipairs(manifest()) do
    listed[e.src] = true
    if not e.src:find("{profile}", 1, true) then T.ok(e.opt or FS.stat(REPO .. "/" .. e.src), "source missing: " .. e.src) end
    for _, o in ipairs({ e.pkg or false, e.tar or false }) do
      if o then T.ok(({ ["644"] = 1, ["755"] = 1, tree = 1, www = 1 })[o.mode], e.src .. ": mode " .. o.mode) end
    end
  end
  for f in T.sh("cd " .. q(REPO .. "/router") .. " && find . -maxdepth 1 -type f ! -name '._*' | sed 's|^./||'"):gmatch("[^\n]+") do
    T.ok(listed["router/" .. f], "router/" .. f .. " has no line in packaging/manifest")
  end
  T.ok(listed["router/lib"] and listed["router/www"], "router/lib and router/www")
  for f in T.sh("ls " .. q(FILES)):gmatch("[^\n]+") do T.ok(listed["packaging/openwrt/jiospidown/files/" .. f], "files/" .. f .. " has no line") end
  for f in T.sh("ls " .. q(PK .. "/tarball/profiles") .. " | grep -v jiospidown.conf | sed 's/.conf$//'"):gmatch("[^\n]+") do
    T.ok(T.readf(PK .. "/tarball/profiles/" .. f .. ".jiospidown.conf"), f .. ".jiospidown.conf")
  end
  local mk = T.readf(PK .. "/openwrt/jiospidown/Makefile")
  T.match(mk, "stage%.sh package %$%(PKG_BUILD_DIR%)/root")
  T.match(mk, "DEPENDS:=%+lua %+luci%-lib%-jsonc %+luci%-lib%-nixio %+iw %+uhttpd")
  T.match(mk, "PKGARCH:=all")
  T.match(mk, "USERID:=jiospidown=")
  T.eq(T.readf(FILES .. "/jiospidown.keep"), "/etc/config/jiospidown\n/etc/jiospidown/\n/etc/tailscale/\n")
  T.match(T.readf(PK .. "/VERSION"), "^%d+%.%d+%.%d+\n$")
end)

-- the staged trees hold exactly what the manifest says, with its modes; every page's local
-- scripts and stylesheets carry a content version (bug: setup.html was versioned by no build,
-- and the generic tarball versioned nothing)
for _, target in ipairs({ "package", "generic-tarball" }) do
  T.test("stage " .. target .. ": the tree is the manifest, and every page is versioned", function()
    local d, o = stage(target)
    T.match(o, "^rc=0\n$")
    local want, got = expected(target), staged(d)
    local diff = {}
    for f, m in pairs(want) do if got[f] ~= m then diff[#diff + 1] = f .. ": want " .. m .. ", got " .. tostring(got[f]) end end
    for f, m in pairs(got) do if not want[f] then diff[#diff + 1] = f .. ": not in the manifest (" .. m .. ")" end end
    table.sort(diff)
    T.eq(table.concat(diff, "\n"), "", "staged tree vs manifest")
    local www = d .. (target == "package" and "/usr/share/jiospidown/www" or "/www")
    local pages = 0
    for h in T.sh("ls " .. q(www) .. " | grep '[.]html$'"):gmatch("[^\n]+") do
      pages = pages + 1
      local html = T.readf(www .. "/" .. h)
      local n = 0
      for f, v in html:gmatch('src="([%w%-_]+%.js)%?v=(%x+)"') do n = n + 1; T.eq(v, md5(www .. "/" .. f):sub(1, 8), h .. " " .. f) end
      for f, v in html:gmatch('href="([%w%-_]+%.css)%?v=(%x+)"') do n = n + 1; T.eq(v, md5(www .. "/" .. f):sub(1, 8), h .. " " .. f) end
      T.ok(n >= 2, h .. ": versioned " .. n)
      T.ok(not html:find('src="[%w%-_]+%.js"') and not html:find('href="[%w%-_]+%.css"'), h .. ": an unversioned local script or stylesheet is left")
    end
    T.ok(pages >= 2, "index.html and setup.html: " .. pages)
    T.match(T.readf(www .. "/index.html"), 'src="icons%.js%?v=%x+"', "icons.js too (it ships with jiospidown)")
    os.execute("rm -rf " .. q(d))
  end)
end

-- bug: the package's init passed -n 8 -N 50 to uhttpd, the generic tarball's start.sh -n 8
T.test("stage: uhttpd gets the same flags from the package and the generic tarball", function()
  local want = T.readf(PK .. "/values.conf"):match("\nUHTTPD_ARGS='([^']+)'")
  T.match(want, "%-x /api"); T.match(want, "%-N 50")
  local p = stage("package")
  local g = stage("generic-tarball")
  local init, start = T.readf(p .. "/etc/init.d/jiospidown"), T.readf(g .. "/start.sh")
  T.ok(init:find("/usr/sbin/uhttpd " .. want .. " -h ", 1, true), "package init: " .. (init:match("uhttpd[^\n]*") or "none"))
  T.ok(start:find("uhttpd " .. want .. " -h ", 1, true), "tarball start.sh: " .. (start:match("uhttpd[^\n]*") or "none"))
  T.eq(T.sh("sh -n " .. q(p .. "/etc/init.d/jiospidown") .. " 2>&1; echo $?"), "0\n")
end)

-- install.sh makes the bundle's 755 files executable: the list comes from the manifest
T.test("stage: install.sh's chmod list is the manifest's 755 files", function()
  for _, prof in ipairs({ "generic-tarball" }) do
    local d = stage(prof)
    local list = T.readf(d .. "/install.sh"):match("\nchmod 755 (%$B/[^\n]+)\n")
    T.ok(list, prof .. ": chmod line")
    local n = 0
    for f in (list or ""):gmatch("%$B/(%S+)") do n = n + 1; T.eq(FS.stat(d .. "/" .. f, "modedec"), 755, prof .. " " .. f) end
    for f, m in pairs(expected(prof)) do
      if m == 755 and not f:find("/", 1, true) and f ~= "install.sh" then T.ok(list:find("$B/" .. f, 1, true), prof .. ": " .. f .. " not in the chmod list") end
    end
    T.ok(n >= 9, prof .. ": " .. n)
    T.eq(T.sh("sh " .. q(PK .. "/stage.sh") .. " exec " .. prof), list .. "\n")
  end
end)

T.test("package files: brand logos in the main package, luci-app-jiospidown", function()
  local json = require "luci.jsonc"
  local main = T.readf(PK .. "/openwrt/jiospidown/Makefile")
  T.ok(not main:find("rm %-f [^\n]*icons"), "the main package keeps www/icons.js (brand logos)")
  T.match(main, "trademarks of their owners")
  T.eq(T.sh("ls " .. q(PK .. "/openwrt")), "jiospidown\nluci-app-jiospidown\n", "no separate icon package")
  local L = PK .. "/openwrt/luci-app-jiospidown"
  local mk = T.readf(L .. "/Makefile")
  T.match(mk, "DEPENDS:=%+jiospidown %+luci%-base %+rpcd"); T.match(mk, "PKGARCH:=all")
  for f in mk:gmatch("%$%(PKG_BUILD_DIR%)/([%w%-_]+%.?%a*)") do T.ok(T.readf(L .. "/files/" .. f), "files/" .. f) end
  local menu = json.parse(T.readf(L .. "/files/menu.json"))
  T.eq(menu["admin/status/jiospidown"].action.path, "jiospidown/dashboard")
  T.same(menu["admin/status/jiospidown"].depends.acl, { "luci-app-jiospidown" })
  local acl = json.parse(T.readf(L .. "/files/acl.json"))["luci-app-jiospidown"]
  T.same(acl.write, { ubus = { jiospidown = { "handoff" } } }, "one call, nothing else")
  T.eq(acl.read, nil)
  T.ok(T.readf(L .. "/files/dashboard.js"):find("method: 'handoff'", 1, true), "the view calls jiospidown.handoff")
  local plug = L .. "/files/rpcd-jiospidown"
  T.eq(T.sh("sh -n " .. q(plug) .. " && echo ok"), "ok\n")
  T.ok(json.parse(T.sh("sh " .. q(plug) .. " list")).handoff, "list answers JSON")
  T.match(T.sh("sh " .. q(plug) .. " call frob"), '"unknown method"')
end)

T.test("package files: default UCI config (plan 6.2) parses and has safe defaults", function()
  local C = require "jiospidown.config"
  local secs = require("jiospidown.settings").parse(T.readf(FILES .. "/jiospidown.config"))
  local by = {}
  for _, s in ipairs(secs) do if s.name then by[s.name] = s end end
  T.eq(by.main.o.data_dir, "/srv/jiospidown"); T.eq(by.main.o.run_dir, "/tmp/jiospidown"); T.eq(by.main.o.profile, "auto")
  T.eq(by.setup.o.state, "new")
  T.same(by.server.o.listen, { "lan" }); T.eq(by.server.o.port, "9080"); T.eq(by.server.o.user, "jiospidown"); T.eq(by.server.o.server, "own")
  T.eq(by.features.o.capture, "0"); T.eq(by.features.o.per_device_domains, "0")
  T.eq(by.tailscale.o.enabled, "0"); T.eq(by.cloudflare.o.enabled, "0")
  T.match(by.geo.o.url, "^https://")
  for _, s in ipairs(secs) do if s.type == "sink" then T.eq(s.o.enabled, "0", "sinks off") end end
  -- what jiospidownd reads from it
  local flat = C.parse_uci_show("jiospidown.main=jiospidown\njiospidown.main.data_dir='/srv/jiospidown'\n")
  T.eq(flat[1].o.data_dir, "/srv/jiospidown")
end)

T.test("package files: the CGI entry runs api.lua from the bundle it sits in", function()
  local d = T.tmpdir()
  os.execute("mkdir -p " .. q(d .. "/www/api") .. " && cp " .. q(FILES .. "/api-cgi") .. " " .. q(d .. "/www/api/x"))
  T.writef(d .. "/api.lua", 'io.write("bundle api ", (debug.getinfo(1, "S").source))\n')
  T.eq(T.sh("lua " .. q(d .. "/www/api/x")), "bundle api @" .. d .. "/api.lua")
end)
