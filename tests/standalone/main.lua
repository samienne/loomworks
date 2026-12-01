-- Standalone (luvi-hosted) test runner for the host bootstrap modules
-- (boot.verify, boot.json). These depend on luvi's OpenSSL, so they cannot run
-- under the nvim/busted suite; run this with:  make test-standalone
-- (which does `luvi tests/standalone` from the repo root, so cwd is the root).

local uv = require("uv")
local root = uv.cwd()
package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path

local verify = require("boot.verify")
local json = require("boot.json")
local paths = require("boot.paths")
local download = require("boot.download")
local update = require("boot.update")
local install = require("boot.install")
local modules = require("boot.modules")
local miniz = require("miniz")

local FX = root .. "/tests/fixtures/dist/"
local function readfile(p)
  local f = assert(io.open(p, "rb"), "cannot open " .. p)
  local s = f:read("*a"); f:close(); return s
end

-- tiny test harness -----------------------------------------------------------
local pass, fail = 0, 0
local function ok(cond, name)
  if cond then pass = pass + 1; print("  ok   " .. name)
  else fail = fail + 1; print("  FAIL " .. name) end
end
local function eq(a, b, name) ok(a == b, name .. "  (got " .. tostring(a) .. ")") end

-- fixtures --------------------------------------------------------------------
local manifest_bytes = readfile(FX .. "manifest.json")
local sig            = readfile(FX .. "manifest.json.sig")
local wrongsig       = readfile(FX .. "manifest.json.wrongsig")
local test_pub       = readfile(FX .. "test_ec_pub.pem")

print("boot.verify — the committed source embeds the PRODUCTION release key")
do
  -- A source build (`make install`, `lw --dev`) used to embed the TEST key, so
  -- it could not verify a real release's SHA256SUMS: `lw bootstrap` / `update`
  -- failed with a bare "signature does not verify" (spec §16.12).
  local function body(pem) return (pem:gsub("\r", ""):gsub("%s+$", "")) end
  local prod = readfile(root .. "/keys/loomworks-release.pub.pem")
  eq(body(verify.PUBLIC_KEY_PEM), body(prod),
    "verify.PUBLIC_KEY_PEM is keys/loomworks-release.pub.pem")
  ok(body(verify.PUBLIC_KEY_PEM) ~= body(test_pub), "the embedded key is not the test key")
  eq(verify.key_id(prod), verify.RELEASE_KEY_ID, "RELEASE_KEY_ID is the production key's fingerprint")
  -- the README's copies (the out-of-band channel, §16.15) are the same key
  local readme = readfile(root .. "/README.md"):gsub("\r", "")
  local n, same = 0, 0
  for blk in readme:gmatch("%-%-%-%-%-BEGIN PUBLIC KEY%-%-%-%-%-.-%-%-%-%-%-END PUBLIC KEY%-%-%-%-%-") do
    n = n + 1; if blk == body(prod) then same = same + 1 end
  end
  ok(n == same, "every README public key block is the production key (" .. same .. "/" .. n .. ")")
  -- a failed check names the trusted key and the likely cause
  local _, perr = verify.verify_detached("data", readfile(FX .. "manifest.json.sig"))
  ok(perr and perr:find("does not verify", 1, true) and perr:find(verify.RELEASE_KEY_ID, 1, true)
    and perr:find("not an official loomworks release", 1, true),
    "production-key failure names the release key + likely causes  (" .. tostring(perr) .. ")")
  local _, terr = verify.verify_detached("data", readfile(FX .. "manifest.json.sig"), test_pub)
  ok(terr and terr:find("NOT the loomworks release key", 1, true)
    and terr:find(verify.key_id(test_pub), 1, true),
    "test-key failure says the host does not carry the release key  (" .. tostring(terr) .. ")")
end
-- Everything below verifies TEST-signed fixtures: supply the test key
-- explicitly for the rest of the suite (the embedded default is production).
verify.PUBLIC_KEY_PEM = test_pub

print("boot.json")
do
  local v = json.decode('{"a":1,"b":[true,false,null,"x\\ny"],"c":{"d":-2.5e1}}')
  ok(type(v) == "table", "decodes nested object")
  eq(v.a, 1, "number")
  eq(v.b[1], true, "array true")
  eq(v.b[4], "x\ny", "string escape")
  eq(v.c.d, -25.0, "nested exponent number")
  local bad, err = json.decode('{"a":}')
  ok(bad == nil and type(err) == "string", "rejects malformed json")
  local bad2 = json.decode('{"a":1} trailing')
  ok(bad2 == nil, "rejects trailing data")
end

print("boot.verify — signature")
do
  -- The suite-level default is the test key (set above); also exercise the
  -- explicit-key path.
  local m, err = verify.load_manifest(manifest_bytes, sig)
  ok(m ~= nil, "valid manifest+sig loads (suite default key)" .. (err and (" — " .. err) or ""))
  if m then eq(m.version, "0.0.0-test", "manifest version") end

  local m2 = verify.load_manifest(manifest_bytes, sig, test_pub)
  ok(m2 ~= nil, "valid manifest+sig loads (explicit key)")

  local m3, err3 = verify.load_manifest(manifest_bytes, wrongsig)
  ok(m3 == nil and type(err3) == "string", "wrong-key signature rejected")

  local tampered = manifest_bytes:gsub("0%.0%.0%-test", "9.9.9-evil")
  local m4, err4 = verify.load_manifest(tampered, sig)
  ok(m4 == nil and type(err4) == "string", "tampered manifest rejected")

  local m5, err5 = verify.load_manifest(manifest_bytes, "")
  ok(m5 == nil and type(err5) == "string", "empty signature rejected")
end

print("boot.verify — host compat + artifacts")
do
  local m = assert(verify.load_manifest(manifest_bytes, sig))
  ok(verify.host_compatible(m), "min_host_version 1 <= host 1")

  local future = { version = "2", min_host_version = verify.HOST_VERSION + 5, artifacts = {} }
  local okc, errc = verify.host_compatible(future)
  ok(not okc and type(errc) == "string", "future min_host_version refused")

  local name = "loomworks-lua-0.0.0-test.zip"
  local bytes = readfile(FX .. name)
  ok(verify.verify_artifact(bytes, name, m), "artifact hash matches")
  ok(not verify.verify_artifact(bytes .. "x", name, m), "tampered artifact rejected")
  ok(not verify.verify_artifact(bytes, "nope.zip", m), "unknown artifact rejected")
  ok(verify.verify_artifact_file(FX .. name, name, m), "artifact file on disk verifies")
end

print("boot.download — local fetch")
do
  local bytes = download.fetch(FX .. "manifest.json")
  ok(bytes == manifest_bytes, "fetch(local path) returns exact file bytes")
  local miss = download.fetch(FX .. "does-not-exist")
  ok(miss == nil, "fetch(missing local) returns nil")
end

print("boot.update — extract_zip")
do
  local dest = root .. "/tests/.tmp-extract"
  paths.rm_rf(dest)
  local okx, ex = update.extract_zip(FX .. "loomworks-lua-0.0.0-test.zip", dest)
  ok(okx, "extract_zip ok" .. (ex and (" — " .. ex) or ""))
  local m = io.open(dest .. "/loomworks/_release_marker.lua", "rb")
  ok(m ~= nil, "nested file extracted")
  if m then m:close() end
  paths.rm_rf(dest)
end

print("boot.update — rename_with_retry (Windows AV/indexer lock)")
do
  -- Transient EPERM (Defender holds a freshly-extracted file): rename fails a
  -- few times, then succeeds — the retry must ride it out, not abort.
  local calls = 0
  local moved = update.rename_with_retry("src", "dst", {
    sleep = function() end,  -- don't actually wait in the test
    rename = function()
      calls = calls + 1
      if calls < 4 then return nil, "EPERM: operation not permitted" end
      return true
    end,
  })
  ok(moved == true, "retries past a transient rename failure")
  eq(calls, 4, "kept trying until the rename succeeded")

  -- A persistent failure still surfaces (bounded attempts), with the error.
  local n = 0
  local pok, perr = update.rename_with_retry("src", "dst", {
    sleep = function() end,
    attempts = 5,
    rename = function() n = n + 1; return nil, "EACCES" end,
  })
  ok(pok == false and perr == "EACCES", "gives up after the attempt budget, returns the error")
  eq(n, 5, "respects the attempt budget")
end

print("boot.update — version_info / version_line (isolated sandbox)")
do
  local sandbox = root .. "/tests/.tmp-update"
  paths.rm_rf(sandbox)
  paths.mkdirp(sandbox)
  -- Redirect the data dir + config to a sandbox and point the release URL at
  -- the local fixtures dir, so the whole flow is hermetic (no network).
  uv.os_setenv("LOCALAPPDATA", sandbox)     -- data dir on Windows
  uv.os_setenv("XDG_DATA_HOME", sandbox)    -- data dir elsewhere
  uv.os_setenv("APPDATA", sandbox)          -- config dir on Windows
  uv.os_setenv("XDG_CONFIG_HOME", sandbox)  -- config dir elsewhere
  uv.os_setenv("LOOMWORKS_RELEASE_URL", FX:gsub("/$", ""))

  local data = paths.data_dir()
  local info = update.version_info(data .. "/lua-0.0.0-test", "release")
  eq(info.bundle, "0.0.0-test", "version_info parses bundle version")
  -- Committed source carries no release version (fuse_host.sh injects it).
  eq(info.release_version, nil, "source host has no embedded release version")
  -- The label agrees with host_update's dev-build detection (one predicate):
  -- only a real dev build says "dev build"; an unversioned RELEASE-style host
  -- (bootstrap-only fuse, i.e. a pre-identity release) is an unknown release —
  -- self-update WILL replace it, so calling it a dev build would contradict
  -- "a development build never replaces itself".
  local dinfo = update.version_info(data .. "/lua-0.0.0-test", "release", { dev_build = true })
  local line = update.version_line(dinfo, "stable")
  ok(line:find("host: dev build (v" .. verify.HOST_VERSION .. ")", 1, true) ~= nil,
    "version line reports a dev build for an unversioned dev build  (got " .. line .. ")")
  local uline = update.version_line(info, "stable")
  ok(uline:find("host: unknown release (v" .. verify.HOST_VERSION .. ")", 1, true) ~= nil,
    "version line reports an unknown release for an unversioned release host  (got " .. uline .. ")")
  local hu = require("boot.host_update")
  ok(hu.dev_build({ exe = "/x/lw", fused_system_lua = true }) ~= nil, "dev_build: fused system Lua")
  ok(hu.dev_build({ exe = "C:/tools/luvi.exe" }) ~= nil, "dev_build: bare luvi source run")
  eq(hu.dev_build({ exe = "/x/lw" }), nil, "dev_build: bootstrap-only fuse is not a dev build")
  local line2 = update.version_line({ host_version = 1, release_version = "0.1.29",
    source = "release", bundle = "0.1.29" }, "unstable")
  ok(line2:find("host: 0.1.29 (v1)", 1, true) ~= nil
    and line2:find("channel: unstable", 1, true) ~= nil,
    "version line leads with the embedded release version")
  -- `—` / `·` came out as mojibake in Windows consoles: the host prints this
  -- before system Lua sets the console encoding (spec §16.7).
  ok(line2:match("^[%w%p ]+$") ~= nil, "version line is ASCII  (got " .. line2 .. ")")
  ok(line2:find("pinned", 1, true) == nil, "no pin field outside pinned context")
  -- In pinned context the PIN decides what runs, not the channel setting: the
  -- beta.1 field test showed `channel: stable` for a repo pinned to a
  -- prerelease. The line names the pin, says prerelease, and drops the channel.
  local pline = update.version_line({ host_version = 1, release_version = "0.1.36-beta.1",
    source = "release", bundle = "0.1.36-beta.1" }, "stable",
    { file = "/repo/lw.pin", version = "0.1.36-beta.1" })
  ok(pline:find("| pinned: 0.1.36-beta.1 (prerelease) by /repo/lw.pin", 1, true) ~= nil,
    "pinned context: names the pinned version, prerelease, and the pin  (got " .. pline .. ")")
  ok(pline:find("channel", 1, true) == nil, "pinned context: no channel  (got " .. pline .. ")")
  local sline = update.version_line({ host_version = 1, release_version = "0.1.35",
    source = "release", bundle = "0.1.35" }, "unstable", { file = "/repo/lw.pin", version = "0.1.35" })
  ok(sline:find("| pinned: 0.1.35 by /repo/lw.pin", 1, true) ~= nil and not sline:find("prerelease", 1, true)
    and not sline:find("channel", 1, true), "a release pin: no prerelease mark, no channel  (got " .. sline .. ")")
  ok(paths.is_prerelease("0.1.36-beta.1") and paths.is_prerelease("1.0.0-rc.1+b")
    and not paths.is_prerelease("0.1.35") and not paths.is_prerelease("1.2.3+build.4"),
    "is_prerelease: a semver pre-release identifier (build metadata ignored)")

  -- A release host with NO bundle installed (and no system Lua fused in) used
  -- to claim "bundle: bundled (fused)" while every other command said "no
  -- loomworks release is installed". It must say there is none, and how to get it.
  local none = update.version_info(nil, nil, { fused_system_lua = false })
  eq(none.source, "none", "no bundle: source is none")
  local nline = update.version_line(none, "unstable")
  ok(nline:find("bundle: none installed (run `lw self-update`)", 1, true) ~= nil
    and nline:find("fused", 1, true) == nil,
    "no bundle: version line says none installed + self-update  (got " .. nline .. ")")
  local fz = update.version_info(nil, nil, { fused_system_lua = true, dev_build = true })
  eq(fz.source, "fused", "fused dev build: source is fused")
  eq(fz.bundle, "bundled (fused)", "fused dev build: bundle is bundled (fused)")

  paths.rm_rf(sandbox)
end

print("boot.install — mechanics")
do
  local sb = root .. "/tests/.tmp-install"
  paths.rm_rf(sb); paths.mkdirp(sb)

  -- copy_binary
  local src, dst = sb .. "/src.bin", sb .. "/nested/dst.bin"
  local f = io.open(src, "wb"); f:write("BIN\0ARY\0DATA"); f:close()
  ok(install.copy_binary(src, dst) == true, "copy_binary ok (creates parents)")
  local g = io.open(dst, "rb"); local d = g:read("*a"); g:close()
  ok(d == "BIN\0ARY\0DATA", "copied bytes match exactly")

  -- copy_binary over an existing target: staged + swapped, never written in
  -- place (a running installed lw cannot be opened for writing on Windows).
  local f2 = io.open(src, "wb"); f2:write("NEWER"); f2:close()
  ok(install.copy_binary(src, dst) == true, "copy_binary replaces an existing target")
  local g2 = io.open(dst, "rb"); local d2 = g2:read("*a"); g2:close()
  ok(d2 == "NEWER", "replaced bytes match")
  ok(uv.fs_stat(dst .. ".new") == nil, "no staged .new left behind")
  -- A target that refuses in-place writes (as a running Windows exe does) is
  -- still replaced: the swap renames it aside instead of opening it.
  local renamed = {}
  local fake_fs = {
    rename = function(a, b)
      renamed[#renamed + 1] = a .. " -> " .. b
      return uv.fs_rename(a, b)
    end,
    exists = function(p) return uv.fs_stat(p) ~= nil end,
    unlink = function(p) return uv.fs_unlink(p) end,
  }
  local f3 = io.open(src, "wb"); f3:write("NEWEST"); f3:close()
  ok(install.copy_binary(src, dst, { fs = fake_fs, is_windows = true, sleep = function() end }) == true,
     "windows-style replace succeeds")
  ok(renamed[1] == dst .. " -> " .. dst .. ".old", "running target renamed aside to .old first")
  local g3 = io.open(dst, "rb"); local d3 = g3:read("*a"); g3:close()
  ok(d3 == "NEWEST", "new binary in place after rename-aside")
  pcall(uv.fs_unlink, dst .. ".old")

  -- dir_on_path
  local sep = paths.is_windows and ";" or ":"
  -- Restore PATH afterwards: later tests spawn real programs (the vim.system
  -- timeout test runs `sleep`), which a fake PATH would hide on Unix.
  -- Read it via os_environ(): os_getenv() returns nil for a PATH longer than
  -- luv's default buffer (common on Windows), which would lose it entirely.
  local saved_path
  for k, v in pairs(uv.os_environ()) do
    if k:upper() == "PATH" then saved_path = v end
  end
  uv.os_setenv("PATH", "/foo" .. sep .. "/bar/" .. sep .. "/baz")
  ok(install.dir_on_path("/bar"), "dir_on_path finds a member (trailing slash ok)")
  ok(not install.dir_on_path("/nope"), "dir_on_path rejects a non-member")
  if saved_path then uv.os_setenv("PATH", saved_path) end

  -- append_path_line (idempotent)
  local rc = sb .. "/rcfile"
  local line = 'export PATH="/x/bin:$PATH"'
  ok(install.append_path_line(rc, line) == true, "append_path_line adds")
  ok(install.append_path_line(rc, line) == false, "append_path_line idempotent")
  local rf = io.open(rc, "r"); local rc_body = rf:read("*a"); rf:close()
  ok(rc_body:find(line, 1, true) ~= nil, "PATH line written")

  -- shell_rc picks the right file by $SHELL
  uv.os_setenv("SHELL", "/usr/bin/zsh")
  ok(install.shell_rc():match("/%.zshrc$"), "shell_rc: zsh -> .zshrc")
  uv.os_setenv("SHELL", "/bin/bash")
  ok(install.shell_rc():match("/%.bashrc$"), "shell_rc: bash -> .bashrc")

  -- guard: refuse to install bare luvi
  local g, gerr = install.install({ exe_path = "/some/dir/luvi.exe", no_bundle = true })
  ok(g == nil and type(gerr) == "string" and gerr:find("luvi"), "refuses to install bare luvi")

  -- --dry-run writes nothing (exe_path stands in for a real fused host)
  uv.os_setenv("LOCALAPPDATA", sb)
  uv.os_setenv("HOME", sb)
  local rep = install.install({ exe_path = sb .. "/lw", dry_run = true, no_bundle = true, no_modify_path = true })
  ok(type(rep) == "table" and #rep > 0, "install --dry-run returns a report")
  ok(not io.open(install.target_path(), "rb"), "install --dry-run wrote no binary")
  -- Install places only the executable (spec §16.13, §16.32): nothing about a
  -- bundle is fetched or reported, and `--no-bundle` is accepted and ignored.
  local rjoined = table.concat(rep or {}, "\n")
  ok(rjoined:find("bundle", 1, true) == nil and rjoined:find("self-update", 1, true) == nil,
    "install reports nothing about a bundle  (got " .. rjoined .. ")")
  local rep_plain = install.install({ exe_path = sb .. "/lw", dry_run = true, no_modify_path = true })
  eq(table.concat(rep_plain or {}, "\n"), rjoined, "--no-bundle is a no-op (same report without it)")
  local drep = install.install({ exe_path = sb .. "/lw", dry_run = true, no_bundle = true,
    no_modify_path = true, fused_system_lua = true })
  ok(table.concat(drep or {}, "\n"):find("bundle", 1, true) == nil,
    "a fused dev build's install reports nothing about a bundle either")
  eq(require("boot.update").self_update, nil, "boot.update has no bundle self_update any more")

  paths.rm_rf(sb)
end

print("boot.help — host-level help works without a bundle")
do
  -- `lw help` / `-h` / `--help` / `lw <cmd> --help` failed with "no loomworks
  -- release is installed" on a fresh release binary, so nobody could learn
  -- what `install` / `self-update` do. The host answers them itself.
  local hok, help = pcall(require, "boot.help")
  ok(hok, "boot.help loads")
  if hok then
    local HINT = "run `lw self-update`"
    local function t(args) return (help.for_args(args)) end
    for _, args in ipairs({ { "help" }, { "--help" }, { "-h" }, { "--no-input", "help" } }) do
      local s = t(args) or ""
      ok(s:find("self-update", 1, true) and s:find("install [-y]", 1, true)
        and s:find("version", 1, true) and s:find("bootstrap", 1, true)
        and s:find(HINT, 1, true),
        "`lw " .. table.concat(args, " ") .. "` prints host usage + the self-update hint")
    end
    local inst = t({ "install", "--help" }) or ""
    ok(inst:find("lw install [-y]", 1, true) and inst:find("--dry-run", 1, true)
      and not inst:find("--no-bundle", 1, true),
      "`lw install --help` prints install's host help  (got " .. inst .. ")")
    -- A host command's help IS its full help (the CLI reuses it), so it carries
    -- no "full help needs the bundle" note — which confused pinned-launcher users.
    for _, cmd in ipairs({ "install", "self-update", "version", "bootstrap" }) do
      local s = t({ "help", cmd }) or ""
      ok(s ~= "" and not s:find("Full help needs", 1, true) and not s:find("full help", 1, true),
        "`lw help " .. cmd .. "` is complete, with no bundle note")
      ok(s:match("^[%w%p%s]*$") ~= nil, "`lw help " .. cmd .. "` is ASCII")
    end
    local bsi = t({ "help", "bootstrap", "install" }) or ""
    ok(bsi:find("lw bootstrap install", 1, true) and bsi:find("--pin-only", 1, true)
      and not bsi:find("Which launcher", 1, true) and bsi:find("`lw help bootstrap` for the whole command", 1, true),
      "`lw help bootstrap install` prints only the install part (no bundle needed)")
    local bsu = t({ "bootstrap", "upgrade", "--help" }) or ""
    ok(bsu:find("lw bootstrap upgrade", 1, true) and not bsu:find("--pin-only  ", 1, true),
      "`lw bootstrap upgrade --help` prints the upgrade part")
    local bs = t({ "help", "bootstrap" }) or ""
    ok(bs:find(".\\lw.cmd <cmd>", 1, true) and bs:find("Git Bash", 1, true)
      and bs:find(".gitattributes", 1, true), "`lw help bootstrap` says which launcher to use + the metadata")
    -- In a pinned repository, the note for a bundle command names the launcher.
    local pinned = help.for_args({ "build", "--help" }, { pinned = true }) or ""
    ok(pinned:find("./lw.sh help <command>", 1, true) and pinned:find(".\\lw.cmd help <command>", 1, true)
      and not pinned:find(HINT, 1, true),
      "pinned repo: the full-help note names the launcher, not self-update  (got " .. pinned .. ")")
    local su = t({ "help", "self-update" }) or ""
    ok(su:find("lw self-update [--version <x.y.z>] [--force] [--channel", 1, true) and not su:find("--no-host", 1, true),
      "`lw help self-update` prints self-update's host help")
    ok((t({ "version", "-h" }) or ""):find("lw version", 1, true),
      "`lw version -h` prints version's host help")
    ok(help.TOPICS.update == nil and not (t({ "help", "update" }) or ""):find("deprecated", 1, true),
      "`lw help update` has no topic: `lw update` is removed")
    local other = t({ "build", "--help" }) or ""
    ok(other:find("`lw build`", 1, true) and other:find("install [-y]", 1, true)
      and other:find(HINT, 1, true),
      "`lw build --help` prints host usage, saying build needs the bundle  (got " .. other .. ")")
    ok(t({ "build" }) == nil, "no help requested -> nil")
    ok(t({}) == nil, "bare lw -> nil")
    ok(t({ "run", "app", "--", "--help" }) == nil, "--help after `--` belongs to the program")
  end
end

print("host-level output is ASCII (spec §16.7): no non-ASCII in host string literals")
do
  -- The host prints before system Lua sets the console encoding, so every
  -- string literal in main.lua and boot/*.lua (what the host can print) must be
  -- ASCII. Comments may use anything. A small Lua lexer: comments, quoted and
  -- long-bracket strings.
  local function string_literals(src)
    local out, i, n = {}, 1, #src
    while i <= n do
      local c = src:sub(i, i)
      if src:sub(i, i + 1) == "--" then
        local eq = src:match("^%-%-%[(=*)%[", i)
        if eq then
          local _, e = src:find("]" .. eq .. "]", i + 4 + #eq, true)
          i = (e or n) + 1
        else
          local e = src:find("\n", i, true)
          i = (e or n) + 1
        end
      elseif src:match("^%[=*%[", i) then
        local eq = src:match("^%[(=*)%[", i)
        local s0 = i + 2 + #eq
        local _, e = src:find("]" .. eq .. "]", s0, true)
        out[#out + 1] = src:sub(s0, (e or n) - 2 - #eq)
        i = (e or n) + 1
      elseif c == '"' or c == "'" then
        local j = i + 1
        while j <= n do
          local d = src:sub(j, j)
          if d == "\\" then j = j + 2
          elseif d == c or d == "\n" then break
          else j = j + 1 end
        end
        out[#out + 1] = src:sub(i + 1, j - 1)
        i = j + 1
      else
        i = i + 1
      end
    end
    return out
  end
  local files = { root .. "/lua/main.lua" }
  local h = uv.fs_scandir(root .. "/lua/boot")
  while h do
    local name = uv.fs_scandir_next(h)
    if not name then break end
    if name:match("%.lua$") then files[#files + 1] = root .. "/lua/boot/" .. name end
  end
  local bad = {}
  for _, f in ipairs(files) do
    for _, lit in ipairs(string_literals(readfile(f))) do
      if lit:find("[\128-\255]") then
        bad[#bad + 1] = f:match("[^/]+$") .. ": " .. lit:sub(1, 60)
      end
    end
  end
  ok(#files > 5 and #bad == 0, "host string literals are ASCII" ..
    (#bad > 0 and (" -- " .. table.concat(bad, " | ")) or ""))
end

print("boot.install — replacing an existing installed binary asks first")
do
  -- A downloaded (e.g. pre-release) lw run with `install` used to overwrite the
  -- installed one silently — here a dev build — with no word about what it
  -- replaced. It must describe what is there and ask; -y skips the question;
  -- non-interactive without -y refuses; identical content is "already installed".
  local sb = (root .. "/tests/.tmp-install-replace"):gsub("\\", "/")
  paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("LOCALAPPDATA", sb)
  uv.os_setenv("HOME", sb)
  local dest = install.target_path()
  local function put(p, bytes)
    paths.mkdirp(p:match("^(.*)/[^/]*$"))
    local f = assert(io.open(p, "wb")); f:write(bytes); f:close()
  end
  local function fused(files)  -- a fake fused host: junk "exe" + appended zip
    local w = miniz.new_writer()
    for name, body in pairs(files) do w:add(name, body) end
    return "MZ-not-really-an-exe" .. w:finalize()
  end
  local dev_bytes = fused({ ["loomworks/cli.lua"] = "return {}", ["boot/verify.lua"] = "M.RELEASE_VERSION = nil\n" })
  local new_bytes = fused({ ["boot/verify.lua"] = 'M.RELEASE_VERSION = "0.1.33-beta.3"\n' })
  local src = sb .. "/download/lw-new"
  put(src, new_bytes)
  local base = { exe_path = src, no_bundle = true, no_modify_path = true }
  local function with(extra)
    local o = {}
    for k, v in pairs(base) do o[k] = v end
    for k, v in pairs(extra) do o[k] = v end
    return o
  end

  -- describe_binary: cheap, never executes the file
  local d = install.describe_binary and install.describe_binary(dest) or nil
  ok(d == nil, "describe_binary: nil for a missing file")
  put(dest, dev_bytes)
  d = install.describe_binary and install.describe_binary(dest)
  ok(type(d) == "string" and d:find(#dev_bytes .. " bytes", 1, true) ~= nil
    and d:find("modified ", 1, true) ~= nil,
    "describe_binary: size + mtime  (got " .. tostring(d) .. ")")
  ok(type(d) == "string" and d:find("development build", 1, true) ~= nil,
    "describe_binary: recognises a dev build (fused system Lua)  (got " .. tostring(d) .. ")")
  local d2 = install.describe_binary and install.describe_binary(src)
  ok(type(d2) == "string" and d2:find("lw 0.1.33-beta.3", 1, true) ~= nil,
    "describe_binary: reads a release host's embedded version  (got " .. tostring(d2) .. ")")

  -- non-interactive without -y: refuse, leave the installed binary alone
  local asked = 0
  local function ask(answer) return function() asked = asked + 1; return answer end end
  local r, e = install.install(with({ no_input = true }))
  ok(r == nil and type(e) == "string" and e:find(dest, 1, true) ~= nil
    and e:find("-y", 1, true) ~= nil,
    "non-interactive replace without -y is refused, naming the target and -y  (got " .. tostring(e) .. ")")
  ok(readfile(dest) == dev_bytes, "refused install left the existing binary untouched")

  -- interactive: the question describes what is there; "no" cancels
  local question
  r, e = install.install(with({ ask = function(q) question = q; asked = asked + 1; return false end }))
  ok(asked == 1 and type(question) == "string" and question:find(dest, 1, true) ~= nil
    and question:find("development build", 1, true) ~= nil
    and question:find(#dev_bytes .. " bytes", 1, true) ~= nil,
    "asks before replacing, describing the existing binary  (got " .. tostring(question) .. ")")
  ok(r == nil and type(e) == "string" and e:find("cancelled", 1, true) ~= nil,
    "declining cancels the install  (got " .. tostring(e) .. ")")
  ok(readfile(dest) == dev_bytes, "declined install left the existing binary untouched")

  -- --dry-run describes, never asks, changes nothing
  asked = 0
  r = install.install(with({ dry_run = true, ask = ask(true) }))
  local joined = table.concat(r or {}, "\n")
  ok(asked == 0 and joined:find("would replace existing " .. dest, 1, true) ~= nil,
    "--dry-run reports the replacement without asking  (got " .. joined .. ")")
  ok(readfile(dest) == dev_bytes, "--dry-run changed nothing")

  -- "yes" replaces, and the report says what was replaced
  r, e = install.install(with({ ask = ask(true) }))
  joined = table.concat(r or {}, "\n")
  ok(e == nil and joined:find("replaced", 1, true) ~= nil,
    "confirmed install replaces and says so  (got " .. joined .. tostring(e) .. ")")
  ok(readfile(dest) == new_bytes, "confirmed install placed the new binary")

  -- identical content: already installed, no question even non-interactively
  asked = 0
  r, e = install.install(with({ no_input = true, ask = ask(false) }))
  joined = table.concat(r or {}, "\n")
  ok(e == nil and asked == 0 and joined:find("already installed", 1, true) ~= nil,
    "identical binary: already installed, nothing asked  (got " .. joined .. tostring(e) .. ")")

  -- -y skips the question, even non-interactively
  put(dest, dev_bytes)
  asked = 0
  r, e = install.install(with({ assume_yes = true, no_input = true, ask = ask(false) }))
  ok(e == nil and asked == 0, "-y replaces without asking  (got " .. tostring(e) .. ")")
  ok(readfile(dest) == new_bytes, "-y placed the new binary")

  -- fresh target: nothing to confirm
  paths.rm_rf(sb .. "/Microsoft"); paths.rm_rf(sb .. "/.local")
  asked = 0
  r, e = install.install(with({ no_input = true, ask = ask(false) }))
  ok(e == nil and asked == 0 and uv.fs_stat(dest) ~= nil,
    "a fresh install needs no confirmation  (got " .. tostring(e) .. ")")

  paths.rm_rf(sb)
end

print("boot.download — transient failures are retried, permanent ones are not")
do
  -- curl -f exits 22 for every HTTP status >= 400, so the classifier has to
  -- read the status out of stderr to tell "no such release" (never going to
  -- work) from "briefly unwell" (worth another go).
  ok(download.is_transient(56, "curl: (56) Recv failure: Connection reset"),
    "connection reset is transient")
  ok(download.is_transient(28, "curl: (28) Operation timed out"),
    "timeout is transient")
  ok(download.is_transient(22, "The requested URL returned error: 503"),
    "503 is transient")
  ok(download.is_transient(22, "The requested URL returned error: 429"),
    "429 invites a retry")
  ok(not download.is_transient(22, "The requested URL returned error: 404"),
    "404 is permanent — retrying only delays a certain failure")
  ok(not download.is_transient(22, "The requested URL returned error: 403"),
    "403 is permanent")
  ok(not download.is_transient(0, ""), "success is not a retry candidate")
end

print("boot.download — a fetch returns when curl exits, even with other live loop handles")
do
  -- Inside a workspace the CLI process keeps other handles alive (timers,
  -- watchers). The runner must pump until ITS process is done, not until the
  -- whole loop drains — or `lw health` hangs forever after the update check.
  -- A repeating timer stands in for them; it gives up after 5 s (so a
  -- regression fails here instead of hanging the suite).
  local t0, hung = uv.now(), false
  local t = uv.new_timer()
  t:start(100, 100, function()
    if uv.now() - t0 > 5000 then hung = true; t:stop(); t:close() end
  end)
  local code, out = download._run("curl", { "--version" })
  local elapsed = uv.now() - t0
  if not t:is_closing() then t:stop(); t:close() end
  uv.run("nowait")
  ok(not hung and elapsed < 5000, "runner returned while another handle was live (" .. elapsed .. " ms)")
  ok(code == 0 and type(out) == "string" and out:find("curl", 1, true) ~= nil,
    "the runner still collects curl's exit code and full stdout")
end

print("boot.download — per-call curl limits (the health update check's quick profile)")
do
  local saved_run, saved_delay = download._run, download.RETRY_DELAY_MS
  download.RETRY_DELAY_MS = 0
  local calls
  download._run = function(cmd, args)
    calls[#calls + 1] = table.concat(args, " ")
    return 28, "", "curl: (28) Connection timed out"
  end
  local function has(s, sub) return s:find(sub, 1, true) ~= nil end

  calls = {}
  local body, err = download.fetch("https://example.invalid/m.json",
    { connect_timeout = 5, max_time = 10, attempts = 1 })
  ok(body == nil and type(err) == "string", "a failed quick fetch returns nil, err")
  eq(#calls, 1, "quick fetch: a single attempt (no retry)")
  ok(has(calls[1], "--connect-timeout 5") and has(calls[1], "--max-time 10"),
    "quick fetch passes --connect-timeout/--max-time to curl")

  calls = {}
  download.fetch("https://example.invalid/m.json")
  eq(#calls, download.MAX_ATTEMPTS, "default fetch keeps retrying transient failures")
  ok(not has(calls[1], "--connect-timeout") and not has(calls[1], "--max-time"),
    "default fetch (self-update/install) adds no time limits")

  -- resolve_newest_version threads opts.fetch into the one fetch it makes, on
  -- both the stable manifest peek and the unstable releases-API query.
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  local saved_origin = update.DEFAULT_RELEASE_URL
  update.DEFAULT_RELEASE_URL = "https://example.invalid/releases/latest/download"
  local quick = { connect_timeout = 5, max_time = 10, attempts = 1 }
  calls = {}
  local v, ve = update.resolve_newest_version({ channel = "stable", fetch = quick })
  ok(v == nil and type(ve) == "string", "stable peek failure is nil, err")
  ok(#calls == 1 and has(calls[1], "--max-time 10"), "stable peek uses the caller's fetch limits")
  calls = {}
  update.resolve_newest_version({ channel = "unstable", fetch = quick })
  ok(#calls == 1 and has(calls[1], "--connect-timeout 5"), "unstable API query uses the caller's fetch limits")
  update.DEFAULT_RELEASE_URL = saved_origin

  download._run, download.RETRY_DELAY_MS = saved_run, saved_delay
end

print("boot.modules — acquisition (hermetic, local index + archive)")
do
  -- Close every probe handle: a leaked read handle on Windows makes the file
  -- delete-pending, so a later rm_rf of its directory fails ENOTEMPTY.
  local function exists(p)
    local f = io.open(p, "rb")
    if f then f:close(); return true end
    return false
  end
  local sb = root .. "/tests/.tmp-modules"
  paths.rm_rf(sb); paths.mkdirp(sb)
  -- Sandbox the data dir so installs land under the temp tree, not the user's.
  uv.os_setenv("LOCALAPPDATA", sb)
  uv.os_setenv("XDG_DATA_HOME", sb)
  uv.os_setenv("APPDATA", sb)
  uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_MODULE_INDEX", "")  -- start unset
  eq(modules.DEFAULT_INDEX_URL,
    "https://raw.githubusercontent.com/samienne/loomworks/main/modules.json",
    "default module index is modules.json on this repo's main branch")

  -- Build a GitHub-style archive zip: everything under one top dir, module +
  -- an SDK provider it brings, plus a spec/ file that must be dropped on install.
  local function make_archive(destzip, top)
    local w = miniz.new_writer()
    w:add(top .. "/lua/loomworks/modules/faketool.lua",
      "return { id='faketool', api_version=1 }\n")
    w:add(top .. "/lua/loomworks/sdks/fakesdk.lua", "return { id='fakesdk' }\n")
    w:add(top .. "/spec/modules/faketool.md", "# faketool\n")
    local f = assert(io.open(destzip, "wb")); f:write(w:finalize()); f:close()
  end
  local zip = sb .. "/faketool-0.0.1.zip"
  make_archive(zip, "loomworks-module-faketool.nvim-0.0.1")
  local sha = verify.sha256_hex(readfile(zip))

  local entry = {
    name = "faketool", version = "0.0.1", api_version = 1,
    url = zip, sha256 = sha, repo = "fake/faketool",
    brings = { sdks = { "fakesdk" } },
  }

  -- compatibility gate
  ok(modules.compatible(entry, 1), "compatible when api matches host")
  ok(not modules.compatible({ api_version = 2 }, 1), "incompatible when api differs")
  local newer = modules.incompatible_reason({ name = "x", api_version = 2 }, 1)
  ok(newer:find("update lw", 1, true) ~= nil, "future api -> 'update lw'")
  local older = modules.incompatible_reason({ name = "x", api_version = 1 }, 2)
  ok(older:find("no release compatible", 1, true) ~= nil, "past api -> 'no compatible release'")

  -- install: verifies hash, keeps only lua/, records meta
  local res, err = modules.install(entry)
  ok(res ~= nil, "install succeeds" .. (err and (" — " .. err) or ""))
  local base = paths.modules_dir() .. "/faketool"
  ok(exists(base .. "/lua/loomworks/modules/faketool.lua"),
    "module file installed under <data>/modules/faketool/lua")
  ok(exists(base .. "/lua/loomworks/sdks/fakesdk.lua"),
    "the SDK the module brings is installed too")
  ok(not exists(base .. "/spec/modules/faketool.md"),
    "non-lua/ archive content (spec/) is dropped")
  local meta = paths.read_module_meta(base)
  eq(meta.version, "0.0.1", "meta records version")
  eq(meta.api_version, 1, "meta records api_version")
  eq((meta.sha256 or ""):lower(), sha:lower(), "meta records the verified sha256")

  -- discovery: installed_modules + module_lua_roots see it
  local found
  for _, m in ipairs(paths.installed_modules()) do if m.name == "faketool" then found = m end end
  ok(found ~= nil, "installed_modules lists faketool")
  local roots = paths.module_lua_roots()
  local has_root = false
  for _, r in ipairs(roots) do if r == base .. "/lua" then has_root = true end end
  ok(has_root, "module_lua_roots includes the install's lua root")

  -- the shim glob (module discovery) sees it via _G.__loomworks_module_roots
  _G.__loomworks_module_roots = roots
  local vim = require("loomworks.shim")
  local hits = vim.api.nvim_get_runtime_file("lua/loomworks/modules/*.lua", true)
  local shim_saw = false
  for _, p in ipairs(hits) do if p:find("faketool.lua", 1, true) then shim_saw = true end end
  ok(shim_saw, "shim runtime_files glob finds an acquired module")

  -- End-to-end through the REAL registry: modules.list() globs (shim) AND
  -- require()s each hit via M.get. Regression guard for the id-extraction bug —
  -- the install path holds "modules" twice (…/modules/<id>/lua/loomworks/
  -- modules/<id>.lua), so a greedy capture used to yield a slash-laden id that
  -- failed to load and silently dropped the module.
  local mod_searcher = function(modname)
    local rel = modname:gsub("%.", "/")
    for _, rt in ipairs(_G.__loomworks_module_roots or {}) do
      for _, c in ipairs({ rt .. "/" .. rel .. ".lua", rt .. "/" .. rel .. "/init.lua" }) do
        local fh = io.open(c, "r")
        if fh then local s = fh:read("*a"); fh:close(); return loadstring(s, "@" .. c) end
      end
    end
    return "\n\tno acquired-module file for '" .. modname .. "'"
  end
  table.insert(package.loaders or package.searchers, mod_searcher)
  local listed = require("loomworks.modules").list()
  local in_list = false
  for _, id in ipairs(listed) do if id == "faketool" then in_list = true end end
  ok(in_list, "modules.list() resolves an acquired module (id extracted correctly)")
  _G.__loomworks_module_roots = nil

  -- tamper: a hash mismatch installs nothing
  modules.remove("faketool")
  local bad = { name = "faketool", version = "0.0.1", api_version = 1,
    url = zip, sha256 = string.rep("0", 64) }
  local br, berr = modules.install(bad)
  ok(br == nil and type(berr) == "string" and berr:find("mismatch", 1, true) ~= nil,
    "sha256 mismatch is rejected")
  ok(not exists(base .. "/lua/loomworks/modules/faketool.lua"),
    "a rejected install leaves nothing behind")

  -- name safety: a traversing name must be refused by install, remove, and the
  -- index validator — it would otherwise write/delete outside the modules dir.
  ok(modules.valid_name("harmony") and modules.valid_name("mod_2.0-x"),
    "valid_name accepts plain names")
  ok(not modules.valid_name("../evil") and not modules.valid_name("a/b")
    and not modules.valid_name("..") and not modules.valid_name(".hidden")
    and not modules.valid_name(""),
    "valid_name rejects separators, '..', dotfiles, empty")
  local ev, everr = modules.install({ name = "../evil", version = "1",
    api_version = 1, url = zip, sha256 = sha })
  ok(ev == nil and type(everr) == "string" and everr:find("unsafe", 1, true) ~= nil,
    "install refuses a traversing module name")
  local rv, rverr = modules.remove("../evil")
  ok(rv == nil and type(rverr) == "string" and rverr:find("unsafe", 1, true) ~= nil,
    "remove refuses a traversing module name")
  ok(select(1, modules.load_index({ url = (function()
      local p = sb .. "/evilidx.json"
      local f = assert(io.open(p, "wb"))
      f:write('{"schema":1,"modules":{"../evil":{"version":"1","api_version":1,'
        .. '"url":"u","sha256":"ab"}}}')
      f:close(); return p
    end)() })) == nil,
    "load_index rejects an entry whose name would traverse")

  -- archive with no lua/ tree is refused
  local nolua = sb .. "/nolua.zip"
  do
    local w = miniz.new_writer()
    w:add("top/readme.md", "hi\n")
    local f = assert(io.open(nolua, "wb")); f:write(w:finalize()); f:close()
  end
  local n2, ne = modules.install({ name = "nolua", version = "1", api_version = 1,
    url = nolua, sha256 = verify.sha256_hex(readfile(nolua)) })
  ok(n2 == nil and type(ne) == "string" and ne:find("lua/", 1, true) ~= nil,
    "an archive with no lua/ tree is refused")

  -- load_index: validates shape, resolves entries; rejects a broken index
  local idxfile = sb .. "/index.json"
  do
    local f = assert(io.open(idxfile, "wb"))
    f:write(json.encode({ schema = 1, modules = {
      faketool = { version = "0.0.1", api_version = 1, url = zip, sha256 = sha,
        description = "fake", brings = { sdks = { "fakesdk" } } },
    } }))
    f:close()
  end
  local idx, ie = modules.load_index({ url = idxfile })
  ok(idx ~= nil, "load_index parses a valid local index" .. (ie and (" — " .. ie) or ""))
  if idx then
    local e = modules.entry(idx, "faketool")
    ok(e ~= nil and e.name == "faketool", "entry() resolves + tags the name")
    ok(select(1, modules.entry(idx, "ghost")) == nil, "entry() nil for unknown module")
  end
  local badidx = sb .. "/bad.json"
  do local f = assert(io.open(badidx, "wb"))
     f:write('{"modules":{"x":{"url":"u"}}}'); f:close() end
  ok(select(1, modules.load_index({ url = badidx })) == nil,
    "load_index rejects an entry missing sha256/version/api_version")

  -- status merges installed + available
  modules.install(entry)
  local st = modules.status(idx, 1)
  local row
  for _, r in ipairs(st) do if r.name == "faketool" then row = r end end
  ok(row and row.installed and row.available, "status merges installed + available")
  ok(row and row.compatible == true, "status marks compatible")

  -- remove is idempotent
  ok(modules.remove("faketool") == true, "remove ok")
  ok(not exists(base .. "/lua/loomworks/modules/faketool.lua"), "remove deletes the tree")
  ok(modules.remove("faketool") == true, "remove is idempotent when absent")

  paths.rm_rf(sb)
end

print("loomworks.shim — vim.fn surface used on the build/test path")
do
  -- Regression: the meson test runner calls vim.fn.environ(); it was missing
  -- from the shim, so `lw test` on meson crashed (masked as "no test runner").
  -- These run under luvi (the real shim), which nvim-hosted busted can't catch.
  local vim = require("loomworks.shim")
  ok(type(vim.fn.environ) == "function", "vim.fn.environ exists")
  local env = vim.fn.environ()
  ok(type(env) == "table", "vim.fn.environ() returns a table")
  ok(env.PATH ~= nil or env.Path ~= nil, "vim.fn.environ() includes PATH")
  ok(type(vim.fn.exepath) == "function" and type(vim.fn.getcwd) == "function",
    "vim.fn.exepath / getcwd present")
  -- Plugin code (device runners, modules) runs under this shim too.
  eq(vim.pesc("a.b%c-d*e+f?g[h]^$(x)"), "a%.b%%c%-d%*e%+f%?g%[h%]%^%$%(x%)", "vim.pesc escapes pattern magic")
  eq(("x__LW_EXIT_n.1=3"):match(vim.pesc("__LW_EXIT_n.1") .. "=(%d+)$"), "3", "vim.pesc output is a literal pattern")
end

print("loomworks.shim — vim.list_slice / vim.defer_fn used by the daemon")
do
  -- Regression: the daemon's view.Workspace/1 initial state failed with
  -- "attempt to call field 'list_slice' (a nil value)" (workspace.lua's stray
  -- build dir view), and its task output flush calls vim.defer_fn.
  local vim = require("loomworks.shim")
  ok(type(vim.list_slice) == "function", "vim.list_slice exists")
  if type(vim.list_slice) == "function" then
    local t = { "a", "b", "c", "d" }
    local all = vim.list_slice(t)
    ok(all ~= t and table.concat(all, ",") == "a,b,c,d", "list_slice(t) is a copy of the whole list")
    eq(table.concat(vim.list_slice(t, 2), ","), "b,c,d", "list_slice(t, 2): from start to the end")
    eq(table.concat(vim.list_slice(t, 2, 3), ","), "b,c", "list_slice(t, 2, 3): finish is inclusive")
    eq(table.concat(vim.list_slice(t, nil, 2), ","), "a,b", "list_slice(t, nil, 2): start defaults to 1")
    eq(#vim.list_slice(t, 3, 2), 0, "list_slice with start > finish is empty")
    eq(#vim.list_slice({}), 0, "list_slice of an empty list is empty")
  end
  -- The call site the daemon reached: the workspace view's stray build dirs.
  local Workspace = require("loomworks.workspace").Workspace
  local fake = {
    _stray_known_forms = function() return { "b", "a" } end,
    _stray_cache = { sig = "a\0b", dirs = {}, stamps = {}, stray = { "x" } },
  }
  local okv, res = pcall(Workspace._view_stray_build_dirs, fake)
  ok(okv and type(res) == "table" and res[1] == "x" and res ~= fake._stray_cache.stray,
    "Workspace:_view_stray_build_dirs runs under the shim  (" .. tostring(okv and #res or res) .. ")")
  ok(type(vim.defer_fn) == "function", "vim.defer_fn exists")
  if type(vim.defer_fn) == "function" then
    local fired = false
    local timer = vim.defer_fn(function() fired = true end, 10)
    ok(timer ~= nil, "vim.defer_fn returns its timer")
    ok(vim.wait(2000, function() return fired end, 5), "vim.defer_fn runs the callback after the timeout")
    local stopped = false
    local t2 = vim.defer_fn(function() stopped = true end, 50)
    t2:stop(); t2:close()
    vim.wait(120)
    ok(not stopped, "a stopped and closed defer_fn timer never fires")
  end
end

print("loomworks.proc / lock records — process identity under luvi (spec §19.5)")
do
  -- The start-time probe, tree kill and suspend run under the luvi host on the
  -- CI's Linux and Windows runners (the nvim suite covers Windows under nvim).
  local vim = require("loomworks.shim")
  local proc = require("loomworks.proc")
  local lock_record = require("loomworks.lock_record")
  local win = package.config:sub(1, 1) == "\\"
  local native = win and "win" or (proc._os == "Linux" and "linux" or "mac")
  local st = proc.self_start_time()
  ok(type(st) == "string" and proc.method_of(st) == native, "self start time via the native method  (" .. tostring(st) .. ")")
  eq(proc.start_time(4194300), false, "a missing process is gone")
  local cmd, args
  if win then cmd, args = "cmd.exe", { "/c", "ping -n 30 127.0.0.1 >nul" }
  else cmd, args = "/bin/sh", { "-c", "sleep 30 & sleep 30; true" } end
  local handle, pid = uv.spawn(cmd, { args = args }, function() end)
  ok(handle ~= nil, "spawned a helper process tree")
  if handle then
    vim.wait(400)
    local cst = proc.start_time(pid)
    ok(type(cst) == "string" and cst ~= st, "child start time differs from ours")
    local kids = proc.descendants(pid)
    ok(#kids >= 1, "the helper's children are enumerated  (" .. #kids .. ")")
    ok(proc._suspend(pid), "suspend the helper")
    eq(proc.alive(pid, cst), true, "a suspended process is alive (same start time)")
    -- a lock held by the suspended helper with a stale heartbeat is hung
    local tmp = uv.os_tmpdir() .. "/lw-proc-" .. tostring(uv.hrtime())
    local lockp = tmp .. ".lock"
    local f = assert(io.open(lockp, "wb"))
    f:write(vim.json.encode({ pid = pid, host = lock_record.this_host(), start_time = cst,
      lock_nonce = "n", kind = "lw", operation = "build", started_at = os.time() }))
    f:close()
    uv.fs_utime(lockp, os.time() - 100, os.time() - 100)
    local info = lock_record.read(lockp, 20)
    eq(lock_record.classify(info), "hung", "suspended holder + stale heartbeat = hung")
    -- a reused pid (start time differs) is dead, and is never signalled
    local gone_fake = proc.kill_tree(pid, native .. ":0")
    ok(gone_fake and proc.alive(pid, cst) == true, "a mismatched start time never signals the process")
    local gone, kerr = proc.kill_tree(pid, cst)
    ok(gone, "kill_tree stops the suspended holder  (" .. tostring(kerr) .. ")")
    eq(lock_record.classify(info), "dead", "the killed holder is dead")
    local all_gone = vim.wait(5000, function()
      for _, k in ipairs(kids) do if proc.alive(k.pid, k.start) == true then return false end end
      return true
    end, 50)
    ok(all_gone, "the holder's children were killed too")
    ok(lock_record.reclaim(lockp, info) and uv.fs_stat(lockp) == nil, "nonce-matched reclaim removes the record")
  end
end

print("loomworks.lock_break / proc — descendants verified, ancestors spared, POSIX ask path (spec §19.5)")
do
  local vim = require("loomworks.shim")
  local proc = require("loomworks.proc")
  local lock_break = require("loomworks.lock_break")
  local win = package.config:sub(1, 1) == "\\"
  local native = win and "win" or (proc._os == "Linux" and "linux" or "mac")
  local function spawn(cmd, args)
    local h, pid = uv.spawn(cmd, { args = args }, function() end)
    assert(h, "spawn " .. cmd)
    return pid
  end
  local function sleeper(secs)
    if win then return spawn("cmd.exe", { "/c", "ping -n " .. (secs + 1) .. " 127.0.0.1 >nul" }) end
    return spawn("/bin/sh", { "-c", "sleep " .. secs })
  end
  local function gone(pid, st)
    return vim.wait(5000, function() return proc.alive(pid, st) ~= true end, 50)
  end

  -- A descendant recorded earlier whose id now names another process (its
  -- start time differs) is never signalled.
  local holder, other = sleeper(30), sleeper(30)
  vim.wait(300)
  local hst, ost = proc.start_time(holder), proc.start_time(other)
  local ok_k = proc.kill_tree(holder, hst, { { pid = other, start = native .. ":0" } })
  ok(ok_k and proc.alive(other, ost) == true, "a reused descendant id (start time differs) is not killed")
  proc.kill_tree(other, ost)

  -- This process and its ancestors are never a descendant to kill.
  local anc = proc.ancestors()
  local me = uv.os_getpid()
  ok(anc[me] == true, "ancestors() includes this process")
  local parent = uv.os_getppid and uv.os_getppid() or nil
  if parent then
    ok(anc[parent] == true, "ancestors() includes the parent")
    local listed = false
    for _, d in ipairs(proc.descendants(parent)) do if d.pid == me then listed = true end end
    ok(not listed, "descendants of the parent never list this process")
    local okb, why = lock_break.can_break({ pid = parent, host = require("loomworks.lock_record").this_host(),
      start_time = proc.start_time(parent), kind = "lw", state = "hung", age = 99 }, { what = "x" })
    ok(not okb and why:find("started it", 1, true) ~= nil, "--break-locks refuses an ancestor holder")
  end

  -- The holder's command line is read and checked (§19.5): this luvi run is
  -- an lw host; a plain shell is not, and is never killed.
  local me_args = proc.cmdline(me, proc.self_start_time())
  ok(type(me_args) == "table" and #me_args > 0, "proc.cmdline reads this process's command line")
  -- This run is `luvi tests/standalone`: a luvi running another app is not an
  -- lw host; the same luvi running the loomworks app (`lua/`) is.
  ok(not proc.is_lw(me_args), "a luvi running another app is not an lw process  ("
    .. table.concat(me_args or {}, " ") .. ")")
  ok(proc.is_lw({ me_args and me_args[1] or "luvi", root .. "/lua", "--", "build" }),
    "a luvi running the loomworks app counts as an lw process")
  ok(proc.is_lw({ me_args and me_args[1] or "luvi", "../../../lua", "--", "help" }),
    "a luvi running the loomworks app by a relative path counts as an lw process")
  do
    local stranger = sleeper(30)
    vim.wait(300)
    local sst = proc.start_time(stranger)
    local okb, why = lock_break.can_break({ pid = stranger, host = require("loomworks.lock_record").this_host(),
      start_time = sst, kind = "lw", state = "hung", age = 99 }, { what = "x" })
    ok(not okb and tostring(why):find("not one", 1, true) ~= nil,
      "--break-locks refuses a holder that is not an lw process  (" .. tostring(why) .. ")")
    ok(proc.alive(stranger, sst) == true, "the stranger was not signalled")
    proc.kill_tree(stranger, sst)
  end

  if not win then
    -- POSIX ask path (§19.5 step 1): SIGINT, wait, then kill the snapshot.
    -- The stand-in holders are shells, not lw processes: the identity check
    -- (tested above) is bypassed for this part only.
    local saved_verify = lock_break.verify_identity
    lock_break.verify_identity = function() return true end
    local saved = lock_break.ASK_MS
    lock_break.ASK_MS = 800
    local lines = {}
    local function info_of(pid)
      return { pid = pid, host = require("loomworks.lock_record").this_host(),
        start_time = proc.start_time(pid), kind = "lw", state = "live", age = 1 }
    end
    -- (a) a holder that ignores the interrupt is killed after the wait
    local stubborn = spawn("/bin/sh", { "-c", "trap '' INT; sleep 30" })
    vim.wait(300)
    local i1 = info_of(stubborn)
    local t0 = uv.hrtime()
    local okb = lock_break.break_holder(i1, { what = "t" }, { mode = "ask", report = function(l) lines[#lines + 1] = l end })
    local waited = (uv.hrtime() - t0) / 1e6
    ok(okb and gone(stubborn, i1.start_time), "ask: a holder ignoring SIGINT is killed")
    ok(waited >= 700, "ask: the kill comes only after the wait  (" .. math.floor(waited) .. " ms)")
    ok(table.concat(lines, "\n"):find("asked", 1, true) ~= nil, "ask: the interrupt is reported")
    -- (b) a holder that exits on the interrupt but leaves a child: the child
    -- (in the snapshot taken before asking) is killed too
    local leaver = spawn("/bin/sh", { "-c", "sleep 30 & wait" })
    vim.wait(300)
    local i2 = info_of(leaver)
    local kids = proc.descendants(leaver)
    ok(#kids >= 1, "ask: the holder's child is in the snapshot")
    local okb2 = lock_break.break_holder(i2, { what = "t" }, { mode = "ask", report = function() end })
    local all = okb2 and gone(leaver, i2.start_time)
    for _, k in ipairs(kids) do all = all and gone(k.pid, k.start) end
    ok(all, "ask: the holder and the child it left are gone")
    lock_break.ASK_MS = saved
    lock_break.verify_identity = saved_verify
  end
end

-- A throwaway git repository for tests of pin management's git steps. Its
-- config pins the Windows-like behaviour (no file-mode tracking) so the
-- index-only exec-bit path runs on every platform, and no autocrlf noise.
local function git(dir, ...)
  local code, out, err = require("boot.repo_meta")._git(dir, { ... })
  return code, out or "", err or ""
end
local function git_init(dir)
  paths.mkdirp(dir)
  git(dir, "init", "-q")
  git(dir, "config", "core.filemode", "false")
  git(dir, "config", "core.autocrlf", "false")
  git(dir, "config", "user.email", "t@example.com")
  git(dir, "config", "user.name", "t")
  git(dir, "config", "commit.gpgsign", "false")
end

local function slurp(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end

print("boot.pin — per-release host assets (§16.11 \"Supported platforms\")")
do
  local pin = require("boot.pin")
  local bootstrap = require("boot.bootstrap")
  local check = require("boot.launcher_check")
  local THREE = { "lw-linux-x86_64", "lw-macos-arm64", "lw-windows-x86_64.exe" }
  local function same(a, b) return table.concat(a, ",") == table.concat(b, ",") end

  for _, a in pairs(pin.HOST_ASSETS) do
    ok(pin.HOST_ASSET_SINCE[a] ~= nil, "HOST_ASSET_SINCE records " .. a)
  end
  local FIVE = { "lw-linux-arm64", "lw-linux-x86_64", "lw-macos-arm64", "lw-macos-x86_64", "lw-windows-x86_64.exe" }
  for _, v in ipairs({ "0.1.6", "0.1.43", "0.2.0-beta.4" }) do
    ok(same(pin.host_assets_for(v), THREE), "release " .. v .. " publishes the original three assets")
    eq(pin.missing_build(v, "lw-linux-x86_64"), nil, "no predates message for " .. v)
  end
  for _, v in ipairs({ "0.2.0-beta.5", "0.2.0", "9.9.9" }) do
    ok(same(pin.host_assets_for(v), FIVE), "release " .. v .. " publishes all five assets")
    eq(pin.missing_build(v, "lw-linux-arm64"), nil, "no predates message for " .. v)
  end
  eq(pin.HOST_ASSET_SINCE["lw-linux-arm64"], "0.2.0-beta.5", "linux-arm64 first published in 0.2.0-beta.5")
  eq(pin.HOST_ASSET_SINCE["lw-macos-x86_64"], "0.2.0-beta.5", "macos-x86_64 first published in 0.2.0-beta.5")
  eq(pin.missing_build("0.2.0-beta.4", "lw-macos-x86_64"),
    "release 0.2.0-beta.4 has no lw build for macos-x86_64 (first published in 0.2.0-beta.5)",
    "the host's own table: an older release predates macos-x86_64")
  ok(same(bootstrap.required_assets("0.2.0-beta.5"), FIVE), "a beta.5 pin needs all five assets")
  ok(same(bootstrap.required_assets("0.2.0-beta.4"), THREE), "self-contained pin needs the three assets")
  ok(same(bootstrap.required_assets("0.1.40"),
    { "loomworks-lua-0.1.40.zip", "lw-linux-x86_64", "lw-macos-arm64", "lw-windows-x86_64.exe" }),
    "an older pin also needs its bundle")
  eq(pin.missing_build("0.2.0-beta.4", "lw-plan9-x86_64"), nil, "an unknown asset gets no predates message")

  -- An injected table with a platform first published in 0.2.0-beta.5.
  local NEW = "lw-linux-arm64"
  local T = {
    assets = { ["linux/x86_64"] = "lw-linux-x86_64", ["linux/arm64"] = NEW },
    since = { ["lw-linux-x86_64"] = pin.EVERY_RELEASE, [NEW] = "0.2.0-beta.5" },
  }
  ok(same(pin.host_assets_for("0.2.0-beta.4", T), { "lw-linux-x86_64" }), "an older release lacks the new asset")
  ok(same(pin.host_assets_for("0.1.43", T), { "lw-linux-x86_64" }), "a 0.1 release lacks the new asset")
  ok(same(pin.host_assets_for("0.2.0-beta.5", T), { NEW, "lw-linux-x86_64" }), "its first release publishes it")
  ok(same(pin.host_assets_for("0.2.0-beta.10", T), { NEW, "lw-linux-x86_64" }), "a later beta publishes it")
  ok(same(pin.host_assets_for("0.2.0", T), { NEW, "lw-linux-x86_64" }), "the final release publishes it")
  ok(pin.publishes_asset("../x", NEW, T), "an unsafe version counts as publishing a dated asset (fail closed)")
  ok(pin.publishes_asset(nil, NEW, T), "a missing version counts as publishing a dated asset (fail closed)")
  ok(same(pin.host_assets_for("../x", T), { NEW, "lw-linux-x86_64" }), "an unsafe version requires every asset")
  eq(pin.missing_build("../x", NEW, T), nil, "no predates message for an unsafe version")
  eq(pin.missing_build(nil, NEW, T), nil, "no predates message for a missing version")
  local U = { assets = T.assets, since = { ["lw-linux-x86_64"] = pin.EVERY_RELEASE } }
  ok(pin.publishes_asset("0.1.0", NEW, U), "an asset with no recorded first release counts as published")
  ok(same(pin.host_assets_for("0.1.0", U), { NEW, "lw-linux-x86_64" }), "...so its hash is required")
  eq(pin.missing_build("0.1.0", NEW, U), nil, "...and a missing hash gets no predates message")
  local B = { assets = T.assets, since = { ["lw-linux-x86_64"] = pin.EVERY_RELEASE, [NEW] = "not-a-version" } }
  ok(pin.publishes_asset("0.1.0", NEW, B), "an unsafe recorded first release counts as published")
  eq(pin.missing_build("0.2.0-beta.4", NEW, T),
    "release 0.2.0-beta.4 has no lw build for linux-arm64 (first published in 0.2.0-beta.5)",
    "the predates message names the release and platform")
  eq(pin.missing_build("0.2.0-beta.5", NEW, T), nil, "no predates message once published")
  eq(pin.missing_build("0.2.0-beta.4", "lw-linux-x86_64", T), nil, "no predates message for an every-release asset")

  -- The same table installed as the host's own: pins and checks follow it.
  local saved_assets, saved_since = pin.HOST_ASSETS, pin.HOST_ASSET_SINCE
  pin.HOST_ASSETS, pin.HOST_ASSET_SINCE = T.assets, T.since
  local okr, rerr = pcall(function()
    local H = string.rep("a", 64)
    local old, new = "0.2.0-beta.4", "0.2.0-beta.5"
    ok(same(bootstrap.required_assets(old), { "lw-linux-x86_64" }), "required_assets of an older release omits the new asset")
    ok(same(bootstrap.required_assets(new), { NEW, "lw-linux-x86_64" }), "required_assets of a newer release includes it")
    local sums_old = { ["lw-linux-x86_64"] = H, [pin.descriptor_asset(old)] = H }
    local h = bootstrap.pin_hashes(old, sums_old)
    ok(h ~= nil and h["lw-linux-x86_64"] == H and h[NEW] == nil, "an older release pins without the new asset")
    local sums_new = { ["lw-linux-x86_64"] = H, [pin.descriptor_asset(new)] = H }
    local h2, e2 = bootstrap.pin_hashes(new, sums_new)
    ok(h2 == nil and tostring(e2):find("no published hash for '" .. NEW .. "'", 1, true) ~= nil,
      "a release that publishes the platform but lacks its hash is still an error")

    local function checks(version)
      local text = pin.serialize(version, { ["lw-linux-x86_64"] = H })
      return check.run_checks("/repo", {
        read = function(p) return p == "/repo/lw.pin" and text or nil end,
        exists = function(p) return p == "/repo/lw.pin" end,
      })
    end
    local r1 = checks(old)
    eq(#r1.missing_hashes, 0, "health does not expect an asset the pinned release predates")
    local r2 = checks(new)
    eq(table.concat(r2.missing_hashes, ","), NEW, "health reports a missing hash the pinned release publishes")
  end)
  pin.HOST_ASSETS, pin.HOST_ASSET_SINCE = saved_assets, saved_since
  ok(okr, "per-release asset checks ran" .. (okr and "" or (": " .. tostring(rerr))))
end

print("boot.pin — parse / serialize / asset selection")
do
  local pin = require("boot.pin")
  eq(pin.host_asset("Linux", "x86_64"), "lw-linux-x86_64", "linux/x86_64 asset")
  eq(pin.host_asset("Darwin", "arm64"), "lw-macos-arm64", "macos/arm64 asset")
  eq(pin.host_asset("MINGW64_NT-10.0", "x86_64"), "lw-windows-x86_64.exe", "windows/x86_64 asset")
  eq(pin.host_asset("Linux", "amd64"), "lw-linux-x86_64", "amd64 normalizes to x86_64")
  eq(pin.host_asset("Darwin", "aarch64"), "lw-macos-arm64", "aarch64 normalizes to arm64")
  eq(pin.host_asset("Linux", "aarch64"), "lw-linux-arm64", "linux/aarch64 asset")
  eq(pin.host_asset("Linux", "arm64"), "lw-linux-arm64", "linux/arm64 asset")
  eq(pin.host_asset("Darwin", "x86_64"), "lw-macos-x86_64", "macos/x86_64 asset")
  ok(select(1, pin.host_asset("Linux", "riscv64")) == nil, "linux/riscv64 unsupported (no wrong-asset)")
  ok(select(1, pin.host_asset("Windows", "ARM64")) == nil, "windows/arm64 unsupported (no wrong-asset)")
  ok(select(1, pin.host_asset("Plan9", "x86_64")) == nil, "unknown OS rejected")

  local text = "version = 1.2.3\nsha256_lw-linux-x86_64 = ABCDEF\n" ..
    "# a comment\nsha256_loomworks-lua-1.2.3.zip = 00ff\n"
  local p = pin.parse(text)
  ok(p ~= nil, "parses a pin")
  eq(p and p.version, "1.2.3", "version parsed")
  eq(p and p.hashes["lw-linux-x86_64"], "abcdef", "host-binary hash lowercased")
  eq(p and p.hashes["loomworks-lua-1.2.3.zip"], "00ff", "bundle hash parsed")
  ok(select(1, pin.parse("sha256_x = y")) == nil, "pin without version rejected")

  local rt = pin.parse(pin.serialize("9.9.9", { ["lw-linux-x86_64"] = "DEAD", b = "beef" }))
  eq(rt.version, "9.9.9", "serialize round-trips version")
  eq(rt.hashes["lw-linux-x86_64"], "dead", "serialize round-trips + lowercases")
  eq(pin.bundle_asset("9.9.9"), "loomworks-lua-9.9.9.zip", "bundle asset name")
end

print("boot.pin — redirect decision")
do
  local pin = require("boot.pin")
  local P = { version = "2.0.0", hashes = {} }
  local function act(o) return (pin.decide(o)) end
  eq(act({ command = "build", pin = P, self_version = "1.0.0" }), "redirect",
    "pin != self -> redirect")
  eq(act({ command = "build", pin = P, self_version = "2.0.0" }), "in-process",
    "pin == self -> in-process (fast path, no download)")
  eq(act({ command = "build", pin = P, self_version = "1.0.0", no_pin = true }), "bypass",
    "--no-pin bypasses")
  eq(act({ command = "build", pin = P, self_version = "1.0.0", lw_override = true }), "bypass",
    "LOOMWORKS_LW bypasses")
  eq(act({ command = "build", pin = P, self_version = "1.0.0", dev = true }), "bypass",
    "dev source bypasses")
  eq(act({ command = "build", pin = P, self_version = "1.0.0", pinned_sentinel = "2.0.0" }),
    "in-process", "sentinel -> never redirect (anti-recursion)")
  eq(act({ command = "version", pin = P, self_version = "1.0.0" }), "in-process",
    "host command not redirected")
  eq(act({ command = "status", pin = P, self_version = "1.0.0" }), "in-process",
    "status not redirected")
  eq(act({ command = "build", pin = nil, self_version = "1.0.0" }), "no-pin",
    "no pin -> no redirect")
  for _, c in ipairs({ "build", "run", "test", "clean", "configure", "reset" }) do
    ok(pin.is_redirect_command(c), c .. " is a redirect command")
  end
  ok(not pin.is_redirect_command("publish"), "publish is not a redirect command")
  ok(not pin.is_redirect_command("bootstrap"), "bootstrap is not a redirect command")
  -- `lw daemon`: the sub-commands that start a workspace daemon follow the pin
  -- (what the editor launches, `daemon run [--stdio]`, and `restart`); the
  -- control sub-commands stay with the invoked host (spec §16.23).
  ok(pin.is_redirect_command("daemon", "run"), "daemon run is a redirect command")
  ok(pin.is_redirect_command("daemon", "restart"), "daemon restart is a redirect command")
  for _, s in ipairs({ "status", "list", "stop", "kill" }) do
    ok(not pin.is_redirect_command("daemon", s), "daemon " .. s .. " is not a redirect command")
  end
  ok(not pin.is_redirect_command("daemon", nil), "bare `daemon` (status) is not a redirect command")
  ok(not pin.is_redirect_command("profile", "run"), "a sub-command word alone never redirects")
  eq(act({ command = "daemon", sub = "run", pin = P, self_version = "1.0.0" }), "redirect",
    "daemon run in a pinned repo -> redirect")
  eq(act({ command = "daemon", sub = "stop", pin = P, self_version = "1.0.0" }), "in-process",
    "daemon stop -> in-process")
  eq(act({ command = "daemon", sub = "run", pin = P, self_version = "1.0.0", pinned_sentinel = "2.0.0" }),
    "in-process", "daemon run as the pinned host -> never redirect again")
  eq(act({ command = "daemon", sub = "run", pin = P, self_version = "2.0.0" }), "in-process",
    "daemon run, pin == self -> in-process")
  -- The command words: global flags and `--root <dir>` are not words.
  local c1, s1 = pin.command_words({ "daemon", "run", "--root", "/w", "--stdio" })
  ok(c1 == "daemon" and s1 == "run", "command_words: daemon run --root /w --stdio")
  local c2, s2 = pin.command_words({ "--no-input", "daemon", "--root", "/w", "restart" })
  ok(c2 == "daemon" and s2 == "restart", "command_words skips a global flag and --root's value")
  local c3, s3 = pin.command_words({ "--root=/w", "daemon", "run" })
  ok(c3 == "daemon" and s3 == "run", "command_words: --root=<dir>")
  local c4, s4 = pin.command_words({})
  ok(c4 == nil and s4 == nil, "command_words of nothing")
  local c5, s5 = pin.command_words({ "run", "--", "daemon" })
  ok(c5 == "run" and s5 == nil, "command_words stops at --")
  -- Host flags are lw's own only before `--` and outside a program's args
  -- (spec §16.7). On `launch set` / set-value commands `--` is the escape.
  local function peel(...)
    local fwd, f = pin.peel_host_flags({ ... })
    return table.concat(fwd, " "), f
  end
  local p1, f1 = peel("--no-input", "launch", "set", "App", "demo", "--dev", "--x", "D:\\src\\x")
  ok(f1.dev and f1.dev_in_args and p1 == "--no-input launch set App demo --x D:\\src\\x",
    "peel: launch set's --dev before -- is lw's (with the hint)  (" .. p1 .. ")")
  ok(pin.dev_unconfigured_message(true):find("after `--`", 1, true) ~= nil
    and pin.dev_unconfigured_message(false):find("after `--`", 1, true) == nil,
    "dev_unconfigured_message: the put-it-after-`--` hint only for a --dev after the command")
  local p1b, f1b = peel("launch", "set", "P", "t", "--", "--dev", "--x", "y")
  ok(not f1b.dev and p1b == "launch set P t -- --dev --x y", "peel: launch set -- --dev kept")
  local p2, f2 = peel("--no-input", "launch", "set", "App", "demo", "--", "--dev")
  ok(not f2.dev and p2:find("-- --dev", 1, true) ~= nil, "peel: launch set -- --dev kept")
  local p3, f3 = peel("--no-input", "launch", "add", "App", "ed", "Editor.exe", "--", "--dev")
  ok(not f3.dev and p3:find("-- --dev", 1, true) ~= nil, "peel: launch add … -- --dev kept")
  local p4, f4 = peel("launch", "add", "App", "ed", "Editor.exe", "--dev=x", "--no-pin")
  ok(not f4.dev and not f4.no_pin and p4:find("--dev=x --no-pin", 1, true) ~= nil,
    "peel: launch add's program args after the command are kept")
  -- A target-backed add has no command token: lw's options run to `--`.
  local _, f4b = peel("launch", "add", "App", "ed", "--from-target", "t", "--dev")
  ok(f4b.dev, "peel: launch add --from-target <t> --dev before -- is lw's")
  local p4c, f4c = peel("launch", "add", "App", "ed", "--from-target", "t", "--", "--dev")
  ok(not f4c.dev and p4c:find("-- --dev", 1, true) ~= nil,
    "peel: launch add --from-target <t> -- --dev kept")
  local p5, f5 = peel("run", "demo", "--", "--dev", "--no-pin")
  ok(not f5.dev and not f5.no_pin and p5 == "run demo -- --dev --no-pin", "peel: run -- --dev kept")
  local p6, f6 = peel("--dev", "build", "--no-pin", "Dev", "--dev=/src/lua", "--", "-j4")
  ok(f6.dev and f6.dev_in_args and f6.dev_path == "/src/lua" and f6.no_pin and p6 == "build Dev -- -j4",
    "peel: host flags among a command's own args still apply  (" .. p6 .. ")")
  local p7, f7 = peel("launch", "add", "App", "ed", "--no-pin", "node", "-x")
  ok(f7.no_pin and p7 == "launch add App ed node -x", "peel: before launch add's command it is lw's")
  eq(pin.own_end({ "--no-input", "run", "x", "--", "y" }), 4, "own_end: at --")
  eq(pin.own_end({ "build", "Dev" }), 3, "own_end: none")
  local p8, f8 = peel("config", "set", "App", "Debug", "options.X", "--", "--dev")
  ok(not f8.dev and p8 == "config set App Debug options.X -- --dev", "peel: a set-value after -- is kept")
  local _, f8b = peel("config", "set", "App", "Debug", "options.X", "--dev")
  ok(f8b.dev and f8b.dev_in_args, "peel: a set-value --dev before -- is lw's")
  local _, f8c = peel("--dev", "build")
  ok(f8c.dev and not f8c.dev_in_args, "peel: a leading --dev is not in the args")
  local p8d, f8d = peel("launch", "add", "app", "dev", "npm", "run", "dev", "--", "--port", "3000", "--dev")
  ok(not f8d.dev and p8d == "launch add app dev npm run dev -- --port 3000 --dev",
    "peel: launch add's -- after the command is a program arg")
  eq(pin.own_end({ "launch", "set", "app", "run", "--env", "K=V", "--no-input" }), 8,
    "own_end: launch set's trailing --no-input is lw's")
  eq(pin.own_end({ "launch", "add", "app", "x", "node", "--help" }), 6,
    "own_end: a launch add program's --help is the program's")
  local _, f9 = peel("config", "set", "--dev", "App", "Debug", "options.X", "v")
  ok(f9.dev, "peel: before the value operand it is lw's")
  -- Color options (spec §16.23): dropped for a pinned host that predates
  -- them (it would reject them, exit 2), forwarded unchanged otherwise; only
  -- lw's own (before `own_end`), never a program's.
  local function ra(version, ...)
    return table.concat(pin.redirect_args({ ... }, version), " ")
  end
  eq(ra("0.1.47", "--no-color", "build", "Dev"), "build Dev",
    "redirect_args: a leading --no-color is dropped for an older pin")
  eq(ra("0.1.47", "build", "--color=always", "Dev", "--no-color"), "build Dev",
    "redirect_args: a command's own --color=/--no-color are dropped for an older pin")
  eq(ra("0.1.47", "run", "demo", "--no-color", "--", "--no-color", "--color=x"),
    "run demo -- --no-color --color=x",
    "redirect_args: a program's color args after -- are kept for an older pin")
  eq(ra("0.1.48-beta.1", "--no-color", "build"), "build",
    "redirect_args: a prerelease of the first color release predates it")
  eq(ra(pin.COLOR_OPTIONS_SINCE, "--no-color", "build", "--color=never"),
    "--no-color build --color=never", "redirect_args: forwarded unchanged to a pin that knows them")
  eq(ra("1.0.0", "--color=always", "test"), "--color=always test",
    "redirect_args: forwarded unchanged to a newer pin")
  -- `-v` is the version only before the command word; after it, it is the
  -- command's own `--verbose` (spec §16.4 *Verbose*).
  ok(pin.asks_version({ "-v" }) and pin.asks_version({ "--version" }),
    "asks_version: lw -v / lw --version")
  ok(pin.asks_version({ "--no-input", "-v" }), "asks_version: after a leading global flag")
  ok(pin.asks_version({ "-v", "build" }), "asks_version: lw -v build is the version")
  ok(pin.asks_version({ "--no-input", "-v", "build" }),
    "asks_version: lw --no-input -v build is the version (before the command word)")
  ok(not pin.asks_version({ "build", "-v" }), "asks_version: lw build -v is build's --verbose")
  ok(not pin.asks_version({ "test", "Dev", "--version" }), "asks_version: --version after the command is not")
  ok(not pin.asks_version({ "--", "-v" }), "asks_version: -v after -- is a program's")
  ok(not pin.asks_version({ "status" }), "asks_version: no -v")
  local _, f10 = peel("project", "set", "App", "--type", "string", "V", "--", "--no-pin")
  ok(not f10.no_pin, "peel: project set --type <t> <name> -- <value>")
  local _, f10b = peel("project", "set", "App", "V", "x", "--no-pin")
  ok(f10b.no_pin, "peel: project set's trailing --no-pin is lw's")
  eq(pin.root_option({ "daemon", "run", "--root", "/w" }), "/w", "root_option: --root <dir>")
  eq(pin.root_option({ "daemon", "run", "--root=C:/w" }), "C:/w", "root_option: --root=<dir>")
  eq(pin.root_option({ "build" }), nil, "root_option: none")
  -- foreign_pin: the pinned version when this host is not it and nothing
  -- bypasses the pin (its own commands then leave the daemon alone).
  eq(pin.foreign_pin({ pin = P, self_version = "1.0.0" }), "2.0.0", "foreign_pin: another version")
  eq(pin.foreign_pin({ pin = P }), "2.0.0", "foreign_pin: a host of unknown version")
  eq(pin.foreign_pin({ pin = P, self_version = "2.0.0" }), nil, "foreign_pin: the pinned version itself")
  eq(pin.foreign_pin({ self_version = "1.0.0" }), nil, "foreign_pin: no pin")
  for _, k in ipairs({ "pinned_sentinel", "dev", "lw_override", "no_pin" }) do
    eq(pin.foreign_pin({ pin = P, self_version = "1.0.0", [k] = k == "pinned_sentinel" and "2.0.0" or true }),
      nil, "foreign_pin: none under " .. k)
  end
end

print("boot.pin — a pin older than the state layout (§16.23, §16.44)")
do
  local pin = require("boot.pin")
  local cmpv = require("boot.paths").compare_versions
  eq(pin.STATE_DIR_SINCE, "0.2.0-beta.7", "the state layout arrived in 0.2.0-beta.7")
  ok(cmpv("0.1.51", "0.2.0-beta.6") < 0 and cmpv("0.2.0-beta.6", "0.2.0-beta.7") < 0
    and cmpv("0.2.0-beta.7", "0.2.0-beta.10") < 0 and cmpv("0.2.0-beta.10", "0.2.0") < 0,
    "versions order 0.1.51 < beta.6 < beta.7 < beta.10 < 0.2.0")
  local function L(v, extra)
    local o = { pin = { version = v }, self_version = "0.2.0-beta.10" }
    for k, x in pairs(extra or {}) do o[k] = x end
    return pin.legacy_layout_pin(o)
  end
  eq(L("0.1.51"), "0.1.51", "legacy_layout_pin: a 0.1 pin keeps its state in .nvim/")
  eq(L("0.2.0-beta.6"), "0.2.0-beta.6", "legacy_layout_pin: 0.2.0-beta.6 predates .lw/")
  eq(L("0.2.0-beta.7"), nil, "legacy_layout_pin: 0.2.0-beta.7 reads .lw/")
  eq(L("0.2.0-beta.10"), nil, "legacy_layout_pin: the host's own version")
  eq(L("0.2.0-beta.9"), nil, "legacy_layout_pin: an older beta that reads .lw/")
  eq(L("0.2.0"), nil, "legacy_layout_pin: 0.2.0")
  eq(pin.legacy_layout_pin({ pin = { version = "0.1.51" }, self_version = "0.1.51" }), nil,
    "legacy_layout_pin: a pin equal to the host")
  eq(pin.legacy_layout_pin({ self_version = "0.2.0" }), nil, "legacy_layout_pin: no pin")
  for _, k in ipairs({ "pinned_sentinel", "dev", "lw_override", "no_pin" }) do
    eq(L("0.1.51", { [k] = k == "pinned_sentinel" and "0.1.51" or true }), nil,
      "legacy_layout_pin: none under " .. k)
  end
  local both = { sh = true, cmd = true }
  eq(pin.legacy_layout_message("0.1.51", "global", { "profile", "select", "Dev" }, both),
    "lw: this repo pins lw 0.1.51, which keeps its state in .nvim/; this lw keeps it in .lw/, which the" ..
    " pinned lw does not read - to use the pinned lw run `./lw.sh profile select Dev`" ..
    " (`.\\lw.cmd profile select Dev` from cmd/PowerShell); to move the pin run `lw bootstrap upgrade`" ..
    " (`--no-pin` runs this lw anyway)", "legacy_layout_message: both ways out, in the invoked form")
  ok(pin.legacy_layout_message("0.1.51", "global", { "config", "set", "a b" }, both)
      :find("`./lw.sh config set 'a b'`", 1, true),
    "legacy_layout_message: an argument with a space is quoted")
  -- Only the launchers the repository has are named.
  local m_none = pin.legacy_layout_message("0.1.51", "global", { "status" }, {})
  ok(m_none:find("to use the pinned lw 0.1.51 run this command with it;", 1, true)
      and not m_none:find("lw.sh", 1, true) and not m_none:find("lw.cmd", 1, true)
      and m_none:find("`lw bootstrap upgrade`", 1, true) and not m_none:find("\n", 1, true),
    "legacy_layout_message: no launcher in the repository names the pinned lw  (" .. m_none .. ")")
  local m_sh = pin.legacy_layout_message("0.1.51", "global", { "status" }, { sh = true })
  ok(m_sh:find("run `./lw.sh status`;", 1, true) and not m_sh:find("lw.cmd", 1, true),
    "legacy_layout_message: lw.sh only  (" .. m_sh .. ")")
  local m_cmd = pin.legacy_layout_message("0.1.51", "global", { "status" }, { cmd = true })
  ok(m_cmd:find("run `.\\lw.cmd status`;", 1, true) and not m_cmd:find("lw.sh", 1, true),
    "legacy_layout_message: lw.cmd only  (" .. m_cmd .. ")")
  -- Bare `lw` (no arguments): the launcher spelled without a trailing space.
  local m_bare = pin.legacy_layout_message("0.1.51", "global", {}, both)
  ok(m_bare:find("run `./lw.sh` (`.\\lw.cmd` from cmd/PowerShell);", 1, true)
      and not m_bare:find("lw%.sh `") and not m_bare:find("lw%.cmd `"),
    "legacy_layout_message: bare lw, no trailing space  (" .. m_bare .. ")")
  ok(pin.legacy_layout_message("0.1.51", "lw.cmd", {}, both):find("run `.\\lw.cmd`;", 1, true),
    "legacy_layout_message: bare lw.cmd, no trailing space")
  ok(pin.legacy_layout_message("0.1.51", "lw.cmd", { "status" }, { cmd = true })
      :find("run `.\\lw.cmd status`; to move the pin run `.\\lw.cmd bootstrap upgrade`", 1, true),
    "legacy_layout_message: invoked through lw.cmd, both commands in that form")
  local note = pin.legacy_layout_pull_note("0.1.51", "global", both)
  ok(note:find("pull skipped", 1, true) and note:find("lw 0.1.51", 1, true)
      and note:find("`./lw.sh pull`", 1, true) and note:find("`lw bootstrap upgrade`", 1, true)
      and not note:find("\n", 1, true),
    "legacy_layout_pull_note: the pinned launcher's pull and the upgrade, one line  (" .. note .. ")")
  local note_none = pin.legacy_layout_pull_note("0.1.51", "global", {})
  ok(note_none:find("the pinned lw 0.1.51", 1, true) and not note_none:find("lw.sh", 1, true),
    "legacy_layout_pull_note: no launcher  (" .. note_none .. ")")
  local hint = pin.legacy_layout_hint("0.1.51", "global")
  ok(hint:find("lw 0.1.51", 1, true) and hint:find(".lw/user.json", 1, true)
    and hint:find("`lw bootstrap upgrade`", 1, true), "legacy_layout_hint: names the file and the upgrade  (" .. hint .. ")")
end

print("boot.pin — a pin older than the command is never redirected to (§16.23)")
do
  local pin = require("boot.pin")
  local function act(o) return (pin.decide(o)) end
  local function P(v) return { version = v, hashes = {} } end
  eq(pin.redirect_since("reset"), "0.1.27", "reset: since 0.1.27")
  eq(pin.redirect_since("daemon", "run"), "0.1.43-beta.5", "daemon run: since 0.1.43-beta.5")
  eq(pin.redirect_since("daemon", "run", true), "0.1.43-beta.15", "daemon run --stdio: since 0.1.43-beta.15")
  eq(pin.redirect_since("daemon", "restart", true), "0.1.43-beta.5", "--stdio only matters for run")
  eq(pin.redirect_since("build"), nil, "build: every pinnable release has it")
  eq(act({ command = "reset", pin = P("0.1.26"), self_version = "0.1.44" }), "unsupported",
    "reset under a pin older than lw reset -> unsupported")
  eq(act({ command = "reset", pin = P("0.1.27"), self_version = "0.1.44" }), "redirect",
    "reset under a pin that has it -> redirect")
  eq(act({ command = "daemon", sub = "run", stdio = true, pin = P("0.1.43-beta.14"), self_version = "0.1.44" }),
    "unsupported", "daemon run --stdio under a pin before the stdio transport -> unsupported")
  eq(act({ command = "daemon", sub = "run", stdio = true, pin = P("0.1.43-beta.15"), self_version = "0.1.44" }),
    "redirect", "daemon run --stdio under a pin that has it -> redirect")
  eq(act({ command = "daemon", sub = "run", pin = P("0.1.43-beta.14"), self_version = "0.1.44" }),
    "redirect", "daemon run (socket) under beta.14 -> redirect (numeric pre-release order)")
  eq(act({ command = "daemon", sub = "restart", pin = P("0.1.42"), self_version = "0.1.44" }),
    "unsupported", "daemon restart under 0.1.42 -> unsupported")
  eq(act({ command = "build", pin = P("0.1.20"), self_version = "0.1.44" }), "redirect",
    "build under an old pin still redirects")
  local _, _, since = pin.decide({ command = "reset", pin = P("0.1.20"), self_version = "0.1.44" })
  eq(since, "0.1.27", "decide names the release that introduced the command")
  eq(pin.foreign_pin({ pin = P("0.1.20"), self_version = "0.1.44" }), "0.1.20",
    "the daemon stays the pinned lw's (foreign_pin) when not redirected")
end

print("host — daemon commands under a too-old pin, and --root over LW_ROOT (§16.23)")
do
  local sb = paths.norm(root .. "/tests/.tmp-oldpin"); paths.rm_rf(sb)
  local repo, other = sb .. "/repo", sb .. "/other"
  paths.mkdirp(repo); paths.mkdirp(other)
  local function write_pin(dir, v)
    local f = assert(io.open(dir .. "/lw.pin", "wb"))
    f:write(require("boot.pin").serialize(v, { [require("boot.pin").bundle_asset(v)] = string.rep("a", 64) }))
    f:close()
  end
  write_pin(repo, "0.1.43-beta.10")
  write_pin(other, "0.1.43-beta.20")
  local base_env = {}
  local override = { LOCALAPPDATA = sb, XDG_DATA_HOME = sb, APPDATA = sb, XDG_CONFIG_HOME = sb,
    LOOMWORKS_RELEASE_URL = sb .. "/no-mirror" }
  for k, v in pairs(uv.os_environ()) do
    if override[k] == nil and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LW" and k ~= "LOOMWORKS_PINNED"
        and k ~= "LW_ROOT" and k ~= "LOOMWORKS_INSTALL_DIR" then
      base_env[#base_env + 1] = k .. "=" .. v
    end
  end
  for k, v in pairs(override) do base_env[#base_env + 1] = k .. "=" .. v end
  local function host(args, extra)
    local env = {}
    for _, e in ipairs(base_env) do env[#env + 1] = e end
    for k, v in pairs(extra or {}) do env[#env + 1] = k .. "=" .. v end
    local logf = sb .. "/out.txt"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local done, code = false, nil
    local argv = { "lua", "--" }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local h = uv.spawn(uv.exepath(), { args = argv, cwd = root, env = env, stdio = { nil, fd, fd } },
      function(c) code = c; done = true end)
    if h then
      while not done do uv.run("once") end
      h:close()
    end
    uv.fs_close(fd)
    return code, slurp(logf) or ""
  end
  local code, out = host({ "daemon", "run", "--stdio", "--root", repo })
  ok(code == 1 and out:find("predates `lw daemon run --stdio` (added in 0.1.43-beta.15)", 1, true)
    and out:find("not started", 1, true) and not out:find("fetching", 1, true),
    "daemon run --stdio under a pin before it: refused, nothing fetched  (exit " .. tostring(code) .. ": " .. out .. ")")
  code, out = host({ "daemon", "restart", "--root", other }, nil)
  ok(out:find("could not fetch pinned lw 0.1.43-beta.20", 1, true) ~= nil,
    "daemon restart under a pin that has it: redirected  (got " .. out .. ")")
  -- A launcher's LW_ROOT (the user's cwd) must not override the daemon's --root.
  code, out = host({ "daemon", "run", "--stdio", "--root", repo }, { LW_ROOT = other })
  ok(code == 1 and out:find("pins lw 0.1.43-beta.10", 1, true) ~= nil,
    "daemon run: --root wins over LW_ROOT  (exit " .. tostring(code) .. ": " .. out .. ")")
  code, out = host({ "daemon", "run", "--stdio", "--root", other }, { LW_ROOT = repo })
  ok(out:find("could not fetch pinned lw 0.1.43-beta.20", 1, true) ~= nil,
    "daemon run: --root wins over LW_ROOT, the other way  (got " .. out .. ")")
  paths.rm_rf(sb)
end

print("boot.pin — .lw/local: the pin mode (formats §11, headless §16.23 \"Ignored pin\")")
do
  local pin = require("boot.pin")
  eq(pin.parse_local("pin = ignore\n"), "ignore", "parse_local: pin = ignore")
  eq(pin.parse_local("# c\n\n  pin=ignore  \nfuture = x\n"), "ignore",
    "parse_local: comments, blank lines and unknown keys are ignored")
  local m, why = pin.parse_local("pin = follow\n")
  ok(m == nil and why:find("unknown pin mode 'follow'", 1, true), "parse_local: another value means follow  (" ..
    tostring(why) .. ")")
  m, why = pin.parse_local("other = 1\n")
  ok(m == nil and why:find("no 'pin'", 1, true), "parse_local: no pin key means follow")
  m, why = pin.parse_local("garbage\n")
  ok(m == nil and why:find("malformed", 1, true), "parse_local: a line that does not parse means follow")
  eq(pin.parse_local(pin.LOCAL_IGNORE_TEXT), "ignore", "parse_local: what lw pin ignore writes")

  local sb = paths.norm(root .. "/tests/.tmp-pinlocal"); paths.rm_rf(sb); paths.mkdirp(sb .. "/.lw")
  local function put(text)
    local f = assert(io.open(sb .. "/.lw/local", "wb")); f:write(text); f:close()
  end
  local mode, warn = pin.read_local(sb)
  ok(mode == nil and warn == nil, "read_local: no file -> follow, silently")
  put("pin = ignore\n")
  mode, warn = pin.read_local(sb)
  ok(mode == "ignore" and warn == nil, "read_local: pin = ignore")
  put("pin = sometimes\n")
  mode, warn = pin.read_local(sb)
  ok(mode == nil and warn and warn:find("^lw: ") and warn:find("following lw.pin", 1, true)
    and not warn:find("\n", 1, true), "read_local: unknown value -> follow with one warning line  (" ..
    tostring(warn) .. ")")
  os.remove(sb .. "/.lw/local"); paths.mkdirp(sb .. "/.lw/local")
  mode, warn = pin.read_local(sb)
  ok(mode == nil and warn and warn:find("not a regular file", 1, true),
    "read_local: a directory -> follow with a warning")
  eq((pin.read_local(nil)), nil, "read_local: no pin root")
  paths.rm_rf(sb)

  -- decide: an ignored pin is the no-pin flag made persistent.
  local P = { version = "0.1.43", hashes = {} }
  local function act(o) return (pin.decide(o)) end
  eq(act({ command = "build", pin = P, self_version = "0.2.0", ignored = true }), "bypass",
    "decide: an ignored pin bypasses the redirect")
  local _, reason = pin.decide({ command = "build", pin = P, ignored = true })
  ok(reason:find(".lw/local", 1, true), "decide: names the file  (" .. reason .. ")")
  eq(act({ command = "daemon", sub = "run", stdio = true, pin = { version = "0.1.43-beta.10", hashes = {} },
    self_version = "0.2.0", ignored = true }), "bypass", "decide: no 'pin older than the command' refusal")
  eq(act({ command = "build", pin = P, pinned_sentinel = "0.1.43", ignored = true }), "in-process",
    "decide: the pinned context wins (it never reads the file)")
  eq(act({ command = "build", pin = P, self_version = "0.2.0" }), "redirect", "decide: followed -> redirect")
  eq(pin.foreign_pin({ pin = P, self_version = "0.2.0", ignored = true }), nil,
    "foreign_pin: none under an ignored pin (the ensure step manages the daemon)")
  eq(pin.legacy_layout_pin({ pin = P, self_version = "0.2.0", ignored = true }), nil,
    "legacy_layout_pin: no 'older than the state layout' refusal under an ignored pin")

  -- forward_kind: where the relay form runs under an ignored pin.
  local function rp(map) return function(p) return map[p] or p end end
  eq(pin.forward_kind(nil, "/usr/bin/lw", rp({}), false), "none", "forward_kind: no lw on the search path")
  eq(pin.forward_kind("/usr/bin/lw", "/usr/bin/lw", rp({}), false), "self", "forward_kind: the same path")
  eq(pin.forward_kind("/usr/local/bin/lw", "/opt/lw/lw", rp({ ["/usr/local/bin/lw"] = "/opt/lw/lw" }), false),
    "self", "forward_kind: a link to this executable")
  eq(pin.forward_kind("C:\\Tools\\LW.EXE", "c:/tools/lw.exe", rp({}), true), "self",
    "forward_kind: a differently cased name on Windows")
  eq(pin.forward_kind("/usr/bin/LW", "/usr/bin/lw", rp({}), false), "forward",
    "forward_kind: case matters on POSIX")
  eq(pin.forward_kind("/usr/local/bin/lw", "/home/u/.cache/lw", rp({}), false), "forward",
    "forward_kind: another lw")

  eq(pin.ignored_text("0.1.43", "/usr/local/bin/lw", "0.2.0+dev"),
    "pin ignored: pinned 0.1.43, running /usr/local/bin/lw 0.2.0+dev", "ignored_text")
  eq(pin.ignored_text("0.1.43", "/x/lw", "0.2.0", true),
    "pin ignored: pinned 0.1.43, running /x/lw 0.2.0 (no lw on the search path)", "ignored_text: no_path_lw")

  -- parse_pin_args
  eq(pin.parse_pin_args({ "pin" }).sub, nil, "parse_pin_args: report")
  eq(pin.parse_pin_args({ "pin", "ignore" }).sub, "ignore", "parse_pin_args: ignore")
  eq(pin.parse_pin_args({ "--no-input", "pin", "follow" }).sub, "follow", "parse_pin_args: a global flag")
  local po, perr = pin.parse_pin_args({ "pin", "off" })
  ok(po == nil and perr:find("(ignore, follow)", 1, true), "parse_pin_args: unknown sub-command")
  po, perr = pin.parse_pin_args({ "pin", "--force" })
  ok(po == nil and perr:find("unknown option '--force'", 1, true), "parse_pin_args: unknown option")

  -- Moving to an older lw (headless §16.23).
  ok(pin.older("0.1.43", "0.2.0+dev") and not pin.older("0.2.0", "0.2.0+dev")
    and not pin.older("0.2.0", "0.1.43") and not pin.older("0.1.43", "dev build"),
    "older: precedence, +dev ignored, a non-version is never older")
  eq(pin.older_lw_line("0.1.43", "0.2.0+dev", ".lw/user.json", "global"),
    "lw: moving this checkout to the older lw 0.1.43 (from 0.2.0+dev): it may drop settings it does not know" ..
    " when it saves .lw/user.json, and may refuse state a newer lw wrote (lw reset --state discards the" ..
    " build cache)", "older_lw_line: the spec's line")
  ok(pin.older_lw_line("0.1.43", "0.2.0", ".lw/user.json", "lw.sh"):find("./lw.sh reset --state", 1, true),
    "older_lw_line: the reset in the invoked form")
  eq(pin.working_copy_rel("0.1.43"), ".nvim/loomworks.user.json", "working_copy_rel: a release before .lw/")
  eq(pin.working_copy_rel("0.2.0-beta.7"), ".lw/user.json", "working_copy_rel: .lw/")
  local wb = paths.norm(root .. "/tests/.tmp-older"); paths.rm_rf(wb)
  paths.mkdirp(wb .. "/.nvim"); paths.mkdirp(wb .. "/.lw")
  local function wc(rel, w)
    local f = assert(io.open(wb .. "/" .. rel, "wb"))
    f:write('{"_meta":{"version":2' .. (w and (',"written_by":"' .. w .. '"') or "") .. '},"profiles":{}}')
    f:close()
  end
  eq(pin.redirect_older_line(wb, "0.1.43", "global"), nil, "redirect_older_line: no working copy")
  wc(".nvim/loomworks.user.json", "0.1.43")
  eq(pin.redirect_older_line(wb, "0.1.43", "global"), nil, "redirect_older_line: written by the pinned lw")
  wc(".nvim/loomworks.user.json", nil)
  eq(pin.redirect_older_line(wb, "0.1.43", "global"), nil, "redirect_older_line: no written_by")
  wc(".nvim/loomworks.user.json", "0.1.49+dev")
  local line = pin.redirect_older_line(wb, "0.1.43", "global")
  ok(line and line:find("older lw 0.1.43 (from 0.1.49+dev)", 1, true)
    and line:find(".nvim/loomworks.user.json", 1, true),
    "redirect_older_line: a newer writer of the legacy working copy  (" .. tostring(line) .. ")")
  wc(".lw/user.json", "0.2.0")
  eq(pin.redirect_older_line(wb, "0.2.0-beta.9", "global"),
    pin.older_lw_line("0.2.0-beta.9", "0.2.0", ".lw/user.json", "global"),
    "redirect_older_line: .lw/user.json for a release that reads it")
  eq(pin.redirect_older_line(wb, "0.2.1", "global"), nil, "redirect_older_line: a newer pin")
  paths.rm_rf(wb)
end

print("pin — reset --state is never redirected; state the pinned release cannot read (§16.23, §16.30)")
do
  local pin = require("boot.pin")
  ok(pin.is_state_reset({ "reset", "--state" }) and pin.is_state_reset({ "--no-color", "reset", "--state", "-y" })
    and not pin.is_state_reset({ "reset", "Dev" }) and not pin.is_state_reset({ "build", "--state" })
    and not pin.is_state_reset({ "reset", "--", "--state" }), "is_state_reset: only `reset --state`, before --")
  local P = { version = "0.1.43" }
  eq((pin.decide({ command = "reset", pin = P, self_version = "0.2.0", state_reset = true })), "in-process",
    "decide: reset --state runs here under a pin")
  eq((pin.decide({ command = "reset", pin = P, self_version = "0.2.0" })), "redirect",
    "decide: a profile reset is still redirected")
  eq(pin.state_schema("cache", "0.1.43"), 8, "state_schema: cache 8 before 0.1.50-beta.1")
  eq(pin.state_schema("cache", "0.1.50-beta.1"), 9, "state_schema: cache 9 from 0.1.50-beta.1")
  eq(pin.state_schema("user", "0.2.0"), 2, "state_schema: working copy 2")
  local sb = paths.norm(root .. "/tests/.tmp-outgrown"); paths.rm_rf(sb)
  paths.mkdirp(sb .. "/.nvim"); paths.mkdirp(sb .. "/.lw")
  local function put(rel, v, w)
    local f = assert(io.open(sb .. "/" .. rel, "wb"))
    f:write('{"_meta":{"version":' .. v .. (w and (',"written_by":"' .. w .. '"') or "") .. '}}')
    f:close()
  end
  eq(pin.state_outgrown_hint(sb, "0.1.43", "0.2.0", "global"), nil, "outgrown: no state")
  put(".nvim/loomworks.cache.json", 8, "0.1.43")
  eq(pin.state_outgrown_hint(sb, "0.1.43", "0.2.0", "global"), nil, "outgrown: the schema it reads")
  put(".nvim/loomworks.cache.json", 9, "0.1.49+dev")
  eq(pin.state_outgrown_hint(sb, "0.1.43", "0.2.0", "global"),
    "lw: .nvim/loomworks.cache.json was written by lw 0.1.49+dev (schema 9), newer than the pinned lw 0.1.43" ..
    " reads (schema 8), so it will refuse it - to run this lw here: lw pin ignore; to move the pin: lw" ..
    " bootstrap upgrade; to discard the build cache (builds are kept): lw reset --state",
    "outgrown: the spec's line for a legacy cache")
  eq(pin.state_outgrown_hint(sb, "0.1.50", "0.2.0", "global"), nil,
    "outgrown: .lw/ for a release that reads it (no .lw/cache.json)")
  eq(pin.state_outgrown_hint(sb, "0.3.0", "0.2.0", "global"), nil, "outgrown: a pin newer than the host")
  put(".lw/cache.json", 10, nil)
  local l = pin.state_outgrown_hint(sb, "0.2.0-beta.9", "0.2.0", "lw.sh")
  ok(l and l:find("lw: .lw/cache.json was written by a newer lw (schema 10), newer than the pinned lw" ..
    " 0.2.0-beta.9 reads (schema 9)", 1, true) and l:find("./lw.sh pin ignore", 1, true)
    and l:find("./lw.sh reset --state", 1, true), "outgrown: .lw/ layout, invoked form  (" .. tostring(l) .. ")")
  put(".lw/user.json", 3, "0.3.0")
  l = pin.state_outgrown_hint(sb, "0.2.0-beta.9", "0.2.0", "global")
  ok(l and l:find(".lw/user.json was written by lw 0.3.0 (schema 3)", 1, true)
    and l:find("lw bootstrap upgrade", 1, true) and not l:find("reset", 1, true),
    "outgrown: a working copy names no reset  (" .. tostring(l) .. ")")
  paths.rm_rf(sb)
end

print("host — lw pin, an ignored pin, the relay forward (§16.23, §16.24)")
do
  local sb = paths.norm(root .. "/tests/.tmp-pinignore"); paths.rm_rf(sb)
  local repo, bin, home = sb .. "/repo", sb .. "/bin", sb .. "/home"
  paths.mkdirp(repo); paths.mkdirp(bin); paths.mkdirp(home)
  git_init(repo)
  local win = paths.is_windows
  local function write(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close() end
  local function spawn(exe, argv, env, cwd)
    local logf, errf = sb .. "/out.txt", sb .. "/err.txt"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local fe = assert(uv.fs_open(errf, "w", 420))
    local done, code = false, nil
    local h = uv.spawn(exe, { args = argv, cwd = cwd or root, env = env, stdio = { nil, fd, fe } },
      function(c) code = c; done = true end)
    if h then
      local t = uv.new_timer()
      t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
    end
    uv.fs_close(fd); uv.fs_close(fe)
    return code, slurp(logf) or "", slurp(errf) or ""
  end
  -- A fake lw: a luvi app that records its arguments and environment, exit 7.
  local app = sb .. "/echo-app"
  paths.mkdirp(app)
  write(app .. "/main.lua", table.concat({
    'local f = assert(io.open(os.getenv("LW_TEST_ECHO_OUT"), "wb"))',
    'f:write("ARGS=" .. table.concat(args, " ") .. "\\n")',
    'f:write("LW_ROOT=" .. tostring(os.getenv("LW_ROOT")) .. "\\n")',
    'f:write("PINNED=" .. tostring(os.getenv("LOOMWORKS_PINNED")) .. "\\n")',
    'f:close()',
    'return 7',
  }, "\n") .. "\n")
  local fake = bin .. "/" .. (win and "lw.exe" or "lw")
  -- (luvi joins even an absolute Windows path to its working directory: relative paths)
  spawn(uv.exepath(), { "echo-app", "-o", "bin/" .. (win and "lw.exe" or "lw") }, nil, sb)
  ok(uv.fs_stat(fake) ~= nil, "built a fake lw on the test search path")
  local echo_out = sb .. "/echo.txt"
  local sep = win and ";" or ":"
  local base = {}
  local override = { LOOMWORKS_DATA_DIR = home, LOCALAPPDATA = home, APPDATA = home, XDG_DATA_HOME = home,
    XDG_CONFIG_HOME = home, LOOMWORKS_NO_HOUSEKEEPING = "1", LW_TEST_ECHO_OUT = echo_out,
    LOOMWORKS_RELEASE_URL = sb .. "/no-mirror" }
  for k, v in pairs(uv.os_environ()) do
    local K = win and k:upper() or k
    if override[k] == nil and K ~= "PATH" and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LW"
        and k ~= "LOOMWORKS_PINNED" and k ~= "LW_ROOT" and k ~= "LOOMWORKS_INSTALL_DIR" then
      base[#base + 1] = k .. "=" .. v
    end
  end
  for k, v in pairs(override) do base[#base + 1] = k .. "=" .. v end
  -- (uv.os_getenv returns nil for a value longer than its buffer: read the table)
  local sys_path = ""
  for k, v in pairs(uv.os_environ()) do if (win and k:upper() or k) == "PATH" then sys_path = v end end
  local function host(args, extra, path_dirs)
    local env = {}
    for _, e in ipairs(base) do
      if not (extra and extra[e:match("^([^=]*)")]) then env[#env + 1] = e end
    end
    env[#env + 1] = "PATH=" .. table.concat(path_dirs or {}, sep) .. ((path_dirs and #path_dirs > 0) and sep or "")
      .. sys_path
    for k, v in pairs(extra or {}) do env[#env + 1] = k .. "=" .. v end
    local argv = { "lua", "--" }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    os.remove(echo_out)
    return spawn(uv.exepath(), argv, env)
  end
  write(repo .. "/lw.pin", "version = 0.1.50\n")
  local R = { LW_ROOT = repo }

  -- lw pin: report, ignore, follow (dev source: the version is the changelog's).
  local DEV = { LW_ROOT = repo, LOOMWORKS_LUA = paths.norm(root .. "/lua") }
  local code, out, err = host({ "pin" }, DEV)
  ok(code == 0 and out:find("pinned    lw 0.1.50", 1, true) and out:find("mode      follow", 1, true),
    "lw pin: reports the pin and the mode  (" .. out .. err .. ")")
  code, out, err = host({ "pin", "ignore" }, DEV)
  ok(code == 0 and out:find("lw: pin ignored here - this checkout now runs ", 1, true)
    and out:find("(pinned 0.1.50); lw pin follow undoes it", 1, true),
    "lw pin ignore: one line  (" .. out .. err .. ")")
  eq(slurp(repo .. "/.lw/local"), require("boot.pin").LOCAL_IGNORE_TEXT, "lw pin ignore writes .lw/local")
  ok(slurp(repo .. "/.lw/.gitignore") ~= nil, "with .lw/'s self-ignore file")
  code, out, err = host({ "--no-input", "init" }, R)
  code, out, err = host({ "status" }, R)
  ok(not err:find("following lw.pin", 1, true), "a valid .lw/local warns nothing  (" .. err .. ")")
  local pin_at = out:find("\nPin%s+pin ignored: pinned 0%.1%.50, running ")
  local rt_at = out:find("\nRuntime ", 1, true)
  ok(pin_at ~= nil and rt_at ~= nil and rt_at < pin_at,
    "lw status: a Pin line under Runtime  (" .. out .. err .. ")")
  code, out, err = host({ "pin", "follow" }, DEV)
  ok(code == 0 and out:find("following the pin again", 1, true) and slurp(repo .. "/.lw/local") == nil,
    "lw pin follow deletes it  (" .. out .. err .. ")")
  ok(err:find("lw: moving this checkout to the older lw 0%.1%.50 %(from %d+%.%d+%.%d+%+dev%)")
    and err:find(".nvim/loomworks.user.json", 1, true),
    "lw pin follow onto an older pinned lw warns  (" .. err .. ")")
  code, out = host({ "pin", "follow" }, DEV)
  ok(code == 0 and out:find("already following", 1, true), "lw pin follow again: already following")
  code, out = host({ "status" }, R)
  ok(not out:find("\nPin ", 1, true), "lw status: no Pin line when following  (" .. out .. ")")
  os.rename(repo .. "/lw.pin", repo .. "/lw.pin.off")
  code, out, err = host({ "pin", "ignore" }, DEV)
  ok(code == 1 and err:find("no lw.pin here - nothing to ignore", 1, true) and slurp(repo .. "/.lw/local") == nil,
    "lw pin ignore without a pin refuses, writing nothing  (" .. err .. ")")
  os.rename(repo .. "/lw.pin.off", repo .. "/lw.pin")
  code = host({ "pin", "sideways" }, DEV)
  eq(code, 2, "lw pin <unknown>: usage error")

  -- A broken .lw/local: follow, with one warning line.
  write(repo .. "/.lw/local", "pin = maybe\n")
  code, out, err = host({ "pin" }, R)
  ok(err:find("names an unknown pin mode 'maybe' - following lw.pin", 1, true) and out:find("mode      follow", 1, true),
    "a .lw/local with another value: follow, one warning  (" .. err .. ")")

  -- The relay form under an ignored pin forwards to the search path's lw,
  -- with --no-pin first and only the workspace root in the environment.
  write(repo .. "/.lw/local", "pin = ignore\n")
  code, out, err = host({ "daemon", "run", "--stdio", "--root", repo }, nil, { bin })
  local rec = slurp(echo_out) or ""
  ok(code == 7 and rec:find("ARGS=--no-pin daemon run --stdio --root " .. repo .. "\n", 1, true),
    "relay form, ignored pin: forwarded to the lw on the search path, --no-pin first  (exit " ..
    tostring(code) .. ": " .. rec .. err .. ")")
  ok(rec:find("LW_ROOT=" .. repo .. "\n", 1, true) and rec:find("PINNED=nil\n", 1, true),
    "the forward carries the workspace root and no pinned-context marker")
  -- Only the relay form forwards; LOOMWORKS_LW disables it.
  code, out, err = host({ "daemon", "run", "--stdio", "--root", repo }, { LOOMWORKS_LW = fake }, { bin })
  ok(code ~= 7 and slurp(echo_out) == nil, "LOOMWORKS_LW disables the forward")
  code = host({ "pin" }, R, { bin })
  ok(code == 0 and slurp(echo_out) == nil, "another command runs as the invoked host")
  -- Followed: the relay form is redirected to the pin instead (never forwarded).
  os.remove(repo .. "/.lw/local")
  code, out, err = host({ "daemon", "run", "--stdio", "--root", repo }, nil, { bin })
  ok(slurp(echo_out) == nil and err:find("pinned lw 0.1.50", 1, true),
    "followed: redirected to the pinned release, not forwarded  (" .. err .. ")")

  -- A redirect to a release older than the working copy's last writer warns
  -- (headless §16.23 "Moving to an older lw"). The pinned release is the
  -- fake lw, placed in the executable cache under its own hash.
  local sha = verify.sha256_hex(slurp(fake)):lower()
  local asset = require("boot.pin").detect_asset()
  local mirror = sb .. "/mirror"
  paths.mkdirp(mirror)
  write(mirror .. "/" .. asset, slurp(fake))
  write(repo .. "/lw.pin", "version = 0.2.0-beta.9\nsha256_" .. asset .. " = " .. sha .. "\n")
  write(repo .. "/.lw/user.json", '{"_meta":{"version":2,"written_by":"0.2.0"}}')
  R = { LW_ROOT = repo, LOOMWORKS_RELEASE_URL = mirror }
  code, out, err = host({ "build" }, R)
  rec = slurp(echo_out) or ""
  ok(code == 7 and rec:find("PINNED=0.2.0-beta.9", 1, true), "redirected to the pinned fake  (exit " ..
    tostring(code) .. ": " .. rec .. out .. err .. ")")
  ok(err:find("lw: moving this checkout to the older lw 0.2.0-beta.9 (from 0.2.0)", 1, true),
    "a redirect older than the working copy's writer warns  (" .. err .. ")")
  write(repo .. "/.lw/user.json", '{"_meta":{"version":2,"written_by":"0.2.0-beta.9"}}')
  code, out, err = host({ "build" }, R)
  ok(code == 7 and not err:find("moving this checkout", 1, true),
    "no warning once the pinned release wrote it  (" .. err .. ")")
  -- Ignored: the build runs here, not the pinned fake.
  write(repo .. "/.lw/local", "pin = ignore\n")
  code, out, err = host({ "build" }, R)
  ok(slurp(echo_out) == nil and not err:find("(pinned)", 1, true),
    "an ignored pin: no redirect  (" .. err .. ")")
  paths.rm_rf(sb)
end

print("boot.paths — LOOMWORKS_INSTALL_DIR is retired: ignored, its folder untouched (§16.22)")
do
  local function with_env(name, value, fn)
    local old = uv.os_getenv(name)
    if value then uv.os_setenv(name, value) else uv.os_unsetenv(name) end
    local okf, err = pcall(fn)
    if old then uv.os_setenv(name, old) else uv.os_unsetenv(name) end
    if not okf then error(err, 0) end
  end
  local data = paths.norm(root .. "/tests/.tmp-install/data")
  local inst = paths.norm(root .. "/tests/.tmp-install/inst")
  paths.rm_rf(root .. "/tests/.tmp-install")
  for _, d in ipairs({ data .. "/lua-1.0.0", inst .. "/lua-2.0.0" }) do
    paths.mkdirp(d .. "/loomworks")
    local f = assert(io.open(d .. "/loomworks/cli.lua", "wb")); f:write("return {}\n"); f:close()
  end
  with_env("LOOMWORKS_DATA_DIR", data, function()
    with_env("LOOMWORKS_INSTALL_DIR", inst, function()
      eq(paths.install_dir, nil, "paths.install_dir is gone")
      eq(paths.install_dir_override, nil, "paths.install_dir_override is gone")
      eq(update.pinned_root(), data .. "/pinned", "the pinned cache stays in the data dir")
      eq(require("boot.exe_cache").slot(string.rep("a", 64)), data .. "/exe/" .. string.rep("a", 64),
        "the executable cache stays in the data dir")
      eq(paths.newest_release_root(), data .. "/lua-1.0.0",
        "a decoy lua-2.0.0 in LOOMWORKS_INSTALL_DIR is never ranked")
    end)
  end)
  ok(uv.fs_stat(inst .. "/lua-2.0.0/loomworks/cli.lua") ~= nil, "the decoy folder is left untouched")
  paths.rm_rf(root .. "/tests/.tmp-install")
end

print("lw version --json — the binary descriptor (spec §16.41)")
do
  local sb = paths.norm(root .. "/tests/.tmp-descriptor")
  paths.rm_rf(sb); paths.mkdirp(sb .. "/home")
  local override = { LOOMWORKS_DATA_DIR = sb .. "/home", LOCALAPPDATA = sb .. "/home", APPDATA = sb .. "/home",
    XDG_DATA_HOME = sb .. "/home", XDG_CONFIG_HOME = sb .. "/home", LOOMWORKS_LUA = paths.norm(root .. "/lua"),
    LOOMWORKS_NO_HOUSEKEEPING = "1" }
  local env = {}
  for k, v in pairs(uv.os_environ()) do
    if override[k] == nil and k ~= "LOOMWORKS_PINNED" and k ~= "LOOMWORKS_LW" and k ~= "LW_ROOT"
        and k ~= "LOOMWORKS_INSTALL_DIR" then
      env[#env + 1] = k .. "=" .. v
    end
  end
  for k, v in pairs(override) do env[#env + 1] = k .. "=" .. v end
  local function run(args)
    local logf, errf = sb .. "/out.txt", sb .. "/err.txt"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local fe = assert(uv.fs_open(errf, "w", 420))
    local done, code = false, nil
    local argv = { "lua", "--" }
    for _, a2 in ipairs(args) do argv[#argv + 1] = a2 end
    local h = uv.spawn(uv.exepath(), { args = argv, cwd = root, env = env, stdio = { nil, fd, fe } },
      function(c) code = c; done = true end)
    if h then
      local t = uv.new_timer()
      t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
    end
    uv.fs_close(fd); uv.fs_close(fe)
    return code, slurp(logf) or "", slurp(errf) or ""
  end
  local code, out, err = run({ "version", "--json" })
  eq(code, 0, "lw version --json exits 0  (" .. err:sub(1, 200) .. ")")
  local doc = json.decode(out)
  ok(type(doc) == "table", "it prints one JSON document")
  doc = type(doc) == "table" and doc or {}
  eq(doc.descriptor, 1, "descriptor format 1")
  ok(type(doc.transport) == "table" and type(doc.transport.max) == "number"
    and doc.transport.min <= doc.transport.max, "a transport range")
  ok(type(doc.schemas) == "table" and type(doc.schemas.user) == "number", "the working-copy schemas")
  ok(type(doc.binary) == "table" and doc.binary.dev == true and doc.binary.impl == "lua",
    "a development source is described as a dev build")
  local names = {}
  for _, o in ipairs(doc.objects or {}) do
    for _, i in ipairs(o.interfaces or {}) do names[i.name] = i end
  end
  ok(names["loomworks.Root"] and names["loomworks.Build"] and names["lw.internal.Snapshot"],
    "the root and the core interfaces are listed")
  ok(names["loomworks.Build"] and type(names["loomworks.Build"].schema_digest) == "table"
    and #(names["loomworks.Build"].schema_digest["1"] or "") == 64, "with each version's schema digest")
  ok(out:find('^{%s*"binary"') ~= nil, "canonical key order")
  local tcode, tout = run({ "version" })
  eq(tcode, 0, "plain lw version still exits 0")
  ok(tout:find("^lw %- host: ") ~= nil and not tout:find("{", 1, true), "plain lw version is unchanged text")
  paths.rm_rf(sb)
end

print("boot.host_update — dev_build: a release fuse of the whole tree is a release host (§16.32)")
do
  local hu = require("boot.host_update")
  ok(hu.dev_build({ exe = "C:/tools/luvi.exe", fused_system_lua = true, release_version = "1.2.3" }) ~= nil,
    "bare luvi is a dev build, whatever it runs")
  ok(hu.dev_build({ exe = "/x/lw", fused_system_lua = true }) ~= nil,
    "embedded code without a release version is a dev build")
  eq(hu.dev_build({ exe = "/x/lw", fused_system_lua = true, release_version = "1.2.3" }), nil,
    "embedded code with a release version is a release host")
  eq(hu.dev_build({ exe = "/x/lw", release_version = "1.2.3" }), nil,
    "a bootstrap-only release host stays a release host")
  eq(hu.dev_build({ exe = "/x/lw" }), nil, "a bootstrap-only host without a version is not a dev build")
  local a = hu.decide({ exe = "/x/lw", fused_system_lua = true, release_version = "1.2.3",
    running_version = "1.2.3", target_version = "1.2.4" })
  eq(a, "swap", "a self-contained release host replaces itself with a newer release")
end

print("boot.update — the version line of embedded code (§16.32)")
do
  local rel = update.version_info(nil, "embedded", { release_version = "0.1.50" })
  local line = update.version_line(rel, "stable")
  eq(line, "lw - host: 0.1.50 (self-contained) | channel: stable", "a release: version and self-contained")
  local pre = update.version_info(nil, "embedded", { release_version = "0.1.50-beta.1" })
  eq(update.version_line(pre, "unstable"), "lw - host: 0.1.50-beta.1 (prerelease) (self-contained) | channel: unstable",
    "a prerelease is marked")
  eq(update.version_line(pre, "stable", { file = "/repo/lw.pin", version = "0.1.50-beta.1" }),
    "lw - host: 0.1.50-beta.1 (prerelease) (self-contained) | pinned: 0.1.50-beta.1 (prerelease) by /repo/lw.pin",
    "pinned context names the pin, not the channel")
  local dev = update.version_info(nil, "embedded", { dev_build = true })
  eq(update.version_line(dev, "stable"), "lw - host: dev build | channel: stable",
    "embedded code without a release version is a dev build")
  ok(line:match("^[%w%p ]+$") ~= nil, "ASCII")
end

print("embedded code is the release (§16.11, §16.22, §16.32, §16.41)")
do
  local sb = paths.norm(root .. "/tests/.tmp-embedded"); paths.rm_rf(sb)
  local stage, home, inst = sb .. "/stage", sb .. "/home", sb .. "/inst"
  local function copy_tree(src, dst)
    paths.mkdirp(dst)
    local h = uv.fs_scandir(src)
    while h do
      local name, typ = uv.fs_scandir_next(h)
      if not name then break end
      if typ == "directory" then copy_tree(src .. "/" .. name, dst .. "/" .. name)
      elseif typ == "file" then
        local f = assert(io.open(dst .. "/" .. name, "wb")); f:write(readfile(src .. "/" .. name)); f:close()
      end
    end
  end
  local function writef(p, s)
    local f = assert(io.open(p, "wb")); f:write(s); f:close()
  end
  -- A release fuse of the whole tree, as release.yml will build it: the
  -- release version written into boot/verify.lua.
  copy_tree(root .. "/lua", stage)
  local vsrc = readfile(stage .. "/boot/verify.lua")
  local patched, n = ("\n" .. vsrc):gsub("\nM%.RELEASE_VERSION = nil", '\nM.RELEASE_VERSION = "9.8.7"', 1)
  patched = patched:sub(2)
  eq(n, 1, "staged a release version")
  -- Trusting the TEST key (as fuse_host.sh does for a test host), so the
  -- fixtures' signed manifest verifies (self-update below).
  local nk
  patched, nk = patched:gsub("M%.PUBLIC_KEY_PEM = %[%[.-%]%]",
    function() return "M.PUBLIC_KEY_PEM = [[\n" .. test_pub:gsub("%s+$", "") .. "\n]]" end, 1)
  eq(nk, 1, "staged the test key")
  writef(stage .. "/boot/verify.lua", patched)
  paths.mkdirp(sb .. "/bin")
  local exe = sb .. "/bin/lw" .. (paths.is_windows and ".exe" or "")
  local function native(p) return paths.is_windows and (p:gsub("/", "\\")) or p end
  do
    local done = false
    local h = uv.spawn(uv.exepath(), { args = { native(stage), "--output", native(exe) }, stdio = { nil, nil, nil } },
      function() done = true end)
    if h then while not done do uv.run("once") end; h:close() end
  end
  ok(uv.fs_stat(exe) ~= nil, "fused a release executable")
  -- Decoy release bundles in the data dir and in LOOMWORKS_INSTALL_DIR: newer
  -- than anything, and fatal if loaded.
  for _, d in ipairs({ home .. "/lua-999.0.0", inst .. "/lua-999.0.1" }) do
    paths.mkdirp(d .. "/loomworks/daemon")
    local decoy = 'io.stderr:write("DECOY LOADED\\n"); os.exit(42)\n'
    writef(d .. "/loomworks/cli.lua", decoy)
    writef(d .. "/loomworks/daemon/descriptor.lua", decoy)
  end
  local pinmod = require("boot.pin")
  local asset = pinmod.detect_asset()
  local function pinned_repo(dir, v)
    paths.mkdirp(dir)
    writef(dir .. "/lw.pin", pinmod.serialize(v, {
      [asset or "lw-linux-x86_64"] = string.rep("a", 64),
      [pinmod.bundle_asset(v)] = string.rep("b", 64) }))
  end
  local repo, repo_other = sb .. "/repo", sb .. "/repo-other"
  pinned_repo(repo, "9.8.7")
  pinned_repo(repo_other, "9.8.6")
  local override = { LOOMWORKS_DATA_DIR = home, LOCALAPPDATA = home, APPDATA = home, XDG_DATA_HOME = home,
    XDG_CONFIG_HOME = home, LOOMWORKS_INSTALL_DIR = inst, LOOMWORKS_NO_HOUSEKEEPING = "1",
    LOOMWORKS_RELEASE_URL = sb .. "/no-mirror" }
  -- The environment by (Windows: upper-cased) name; `extra` replaces an entry,
  -- or removes it with `false`.
  local function ekey(k) return paths.is_windows and k:upper() or k end
  local base_env = {}
  for k, v in pairs(uv.os_environ()) do
    if override[k] == nil and k ~= "LOOMWORKS_PINNED" and k ~= "LOOMWORKS_LW" and k ~= "LW_ROOT"
        and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LAUNCHER" then
      base_env[ekey(k)] = { k, v }
    end
  end
  for k, v in pairs(override) do base_env[ekey(k)] = { k, v } end
  local function run(bin, args, extra, cwd)
    local m = {}
    for key, kv in pairs(base_env) do m[key] = kv end
    for k, v in pairs(extra or {}) do m[ekey(k)] = v and { k, v } or nil end
    local env = {}
    for _, kv in pairs(m) do env[#env + 1] = kv[1] .. "=" .. kv[2] end
    local logf, errf = sb .. "/out.txt", sb .. "/err.txt"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local fe = assert(uv.fs_open(errf, "w", 420))
    local done, code = false, nil
    local argv = {}
    for _, a2 in ipairs(args) do argv[#argv + 1] = a2 end
    local h = uv.spawn(bin, { args = argv, cwd = cwd or sb, env = env, stdio = { nil, fd, fe } },
      function(c) code = c; done = true end)
    if h then
      local t = uv.new_timer()
      t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
    end
    uv.fs_close(fd); uv.fs_close(fe)
    return code, slurp(logf) or "", slurp(errf) or ""
  end
  local function lw(args, extra, cwd) return run(exe, args, extra, cwd) end

  local code, out, err = lw({ "version" })
  eq(code, 0, "release exe: lw version exits 0  (" .. err .. ")")
  ok(out:find("lw - host: 9.8.7 (self-contained) | channel: ", 1, true) == 1,
    "release exe: reports its release and self-contained  (got " .. out .. ")")
  code, out, err = lw({ "version", "--json" })
  local doc = json.decode(out)
  doc = type(doc) == "table" and doc or {}
  ok(code == 0 and type(doc.binary) == "table" and doc.binary.lw_version == "9.8.7"
    and doc.binary.dev == false and doc.binary.impl == "lua",
    "release exe: the descriptor names the release, not a dev build  (" .. err:sub(1, 300) .. ")")
  code, out, err = lw({ "help" })
  ok(code == 0 and not (out .. err):find("DECOY", 1, true),
    "release exe: runs its embedded code, never <data>/lua-* nor LOOMWORKS_INSTALL_DIR  (exit "
      .. tostring(code) .. ": " .. err:sub(1, 300) .. ")")

  -- Pinned context: the equal version runs in-process, nothing provisioned.
  code, out, err = lw({ "version" }, { LOOMWORKS_PINNED = "9.8.7", LW_ROOT = repo }, repo)
  ok(code == 0 and out:find("pinned: 9.8.7 by", 1, true) and not err:find("fetching", 1, true),
    "pinned context, same version: runs, nothing fetched  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  ok(uv.fs_stat(home .. "/pinned") == nil, "pinned context, same version: nothing provisioned")
  code, out, err = lw({ "help" }, { LOOMWORKS_PINNED = "9.8.7", LW_ROOT = repo }, repo)
  ok(code == 0 and not (out .. err):find("DECOY", 1, true), "pinned context, same version: embedded code runs")
  -- A different version refuses: never a redirect, never provisioning.
  code, out, err = lw({ "status" }, { LOOMWORKS_PINNED = "9.8.6", LW_ROOT = repo_other }, repo_other)
  ok(code == 1 and err:find("refusing to run in pinned context", 1, true) and err:find("9.8.7", 1, true)
    and err:find("9.8.6", 1, true) and not err:find("fetching", 1, true)
    and not err:find("could not", 1, true),
    "pinned context, other version: refused, naming both  (exit " .. tostring(code) .. ": " .. err .. ")")
  ok(uv.fs_stat(home .. "/pinned") == nil and uv.fs_stat(inst .. "/pinned") == nil,
    "pinned context, other version: nothing provisioned")
  -- The dev facility (an explicit opt-in) runs the development source.
  code, out, err = lw({ "version" }, { LOOMWORKS_PINNED = "9.8.6", LW_ROOT = repo_other,
    LOOMWORKS_LUA = paths.norm(root .. "/lua") }, repo_other)
  ok(code == 0 and not err:find("refusing to run in pinned context", 1, true)
    and out:find("source: dev", 1, true) ~= nil,
    "pinned context with LOOMWORKS_LUA: the dev facility, not refused  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  code, out = lw({ "--dev=" .. paths.norm(root .. "/lua"), "version" })
  ok(code == 0 and out:find("source: dev", 1, true) ~= nil, "--dev runs the development source  (got " .. out .. ")")

  -- Outside pinned context the pin decides: its version is this exe's => run
  -- here; another => redirect.
  code, out, err = lw({ "build" }, nil, repo)
  ok(not (out .. err):find("pinned lw", 1, true) and not (out .. err):find("fetching", 1, true)
    and not (out .. err):find("DECOY", 1, true),
    "a pin naming this release: runs in-process  (" .. out .. err .. ")")
  code, out, err = lw({ "build" }, nil, repo_other)
  ok(err:find("could not fetch pinned lw 9.8.6", 1, true) ~= nil,
    "a pin naming another release: redirected  (exit " .. tostring(code) .. ": " .. out .. err .. ")")

  -- A development build (no release version: here a source run) refuses a
  -- pinned context unless the dev facility is asked for.
  code, out, err = run(uv.exepath(), { native(paths.norm(root .. "/lua")), "--", "status" },
    { LOOMWORKS_PINNED = "0.1.0", LW_ROOT = repo }, repo)
  ok(code == 1 and err:find("refusing to run in pinned context", 1, true) and err:find("dev build", 1, true)
    and err:find("0.1.0", 1, true), "dev build in pinned context: refused  (exit " .. tostring(code) .. ": " .. err .. ")")
  code, out = run(uv.exepath(), { native(paths.norm(root .. "/lua")), "--", "version" })
  ok(out:find("lw - host: dev build", 1, true) == 1, "a source run reports a dev build  (got " .. out .. ")")

  -- Self-update and install from a release executable replace (at most) the
  -- executable: no bundle is installed and nothing else is removed - the decoy
  -- bundles in the retired install folder (LOOMWORKS_INSTALL_DIR, ignored)
  -- and in the data dir all survive (deletion safety: these run before the
  -- CLI, from the host's own commands).
  local survivors = {}
  for _, d in ipairs({ home, inst }) do
    for _, v in ipairs({ "1.0.0", "1.0.1", "1.0.2", "1.0.3" }) do
      paths.mkdirp(d .. "/lua-" .. v .. "/loomworks")
      writef(d .. "/lua-" .. v .. "/loomworks/cli.lua", "return {}\n")
      survivors[#survivors + 1] = d .. "/lua-" .. v .. "/loomworks/cli.lua"
    end
    survivors[#survivors + 1] = d .. "/lua-999.0." .. (d == home and "0" or "1") .. "/loomworks/cli.lua"
  end
  local function all_survive()
    local gone = {}
    for _, p in ipairs(survivors) do if not uv.fs_stat(p) then gone[#gone + 1] = p end end
    return #gone == 0, table.concat(gone, ", ")
  end
  local mirror = FX:gsub("/$", "")
  -- A signed mirror whose latest release is this executable's (9.8.7): the
  -- list names its descriptor, and no manifest.json exists.
  local sumirror = sb .. "/su-mirror"
  do
    paths.mkdirp(sumirror)
    local priv = require("openssl").pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
    local sums = verify.sha256_hex("descriptor") .. "  lw-9.8.7-descriptor.json\n"
    writef(sumirror .. "/SHA256SUMS", sums)
    writef(sumirror .. "/SHA256SUMS.sig", priv:sign(sums, "sha256"))
  end
  local exe_before = slurp(exe)
  code, out, err = lw({ "self-update", "--no-host" }, { LOOMWORKS_RELEASE_URL = sumirror })
  ok(code == 2 and err:find("replaces only the", 1, true) ~= nil
    and not out:find("checking for updates", 1, true),
    "release exe: --no-host is a usage error (exit 2)  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  code, out, err = lw({ "self-update" }, { LOOMWORKS_RELEASE_URL = sumirror })
  local kept, gone = all_survive()
  ok(code == 0 and out:find("9.8.7", 1, true) ~= nil and out:find("already", 1, true) ~= nil,
    "release exe: self-update finds it current from the signed list  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  ok(kept, "release exe: self-update removes no installed release  (removed: " .. gone .. ")")
  ok(uv.fs_stat(inst .. "/lua-9.8.7") == nil and uv.fs_stat(home .. "/lua-9.8.7") == nil
    and uv.fs_stat(inst .. "/lua-0.0.0-test") == nil and uv.fs_stat(home .. "/lua-0.0.0-test") == nil,
    "release exe: self-update installs no bundle")
  code, out, err = lw({ "self-update", "--version", "9.8.6" }, { LOOMWORKS_RELEASE_URL = sb .. "/nowhere" })
  ok(code == 0 and (out .. err):find("not downgrading", 1, true) ~= nil,
    "release exe: an older --version without --force is skipped, nothing fetched  (exit "
      .. tostring(code) .. ": " .. out .. err .. ")")
  code, out, err = lw({ "self-update", "--version=9.8.6", "--force" }, { LOOMWORKS_RELEASE_URL = sumirror })
  ok(code == 1 and err:find("lw-9.8.6-descriptor.json", 1, true) ~= nil,
    "release exe: a signed list without the target's descriptor is an integrity error  (exit "
      .. tostring(code) .. ": " .. out .. err .. ")")
  ok(slurp(exe) == exe_before and uv.fs_stat(exe .. ".new") == nil, "release exe: the executable is untouched")
  code, out, err = lw({ "self-update", "--version" }, { LOOMWORKS_RELEASE_URL = sumirror })
  ok(code == 2, "release exe: --version needs a value (exit 2)  (exit " .. tostring(code) .. ")")
  kept, gone = all_survive()
  ok(kept, "release exe: no self-update removed an installed release  (removed: " .. gone .. ")")
  -- install, into the data dir (no install folder override).
  code, out, err = lw({ "install", "-y", "--no-modify-path" },
    { LOOMWORKS_RELEASE_URL = mirror, LOOMWORKS_INSTALL_DIR = false, HOME = home })
  kept, gone = all_survive()
  ok(code == 0, "release exe: install succeeds  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  ok(kept, "release exe: install prunes no installed release  (removed: " .. gone .. ")")
  ok(uv.fs_stat(home .. "/lua-0.0.0-test") == nil, "release exe: install fetches no bundle")

  -- Host-internal values (§16.22): the pinned-context marker and LW_ROOT are
  -- read once by the host and never inherited by what it starts. A stand-in
  -- executable records what it was started with (its arguments, the two
  -- values) and, as a build step, the `lw version` of a nested lw it runs.
  local dump_app, dump_exe = sb .. "/dump-app", sb .. "/bin/dump" .. (paths.is_windows and ".exe" or "")
  local dump_out = sb .. "/dump.txt"
  paths.mkdirp(dump_app)
  writef(dump_app .. "/main.lua", [[
local uv = require("uv")
local args = { ... }
local f = assert(io.open(assert(os.getenv("DUMP_OUT")), "ab"))
f:write("ARGS=" .. table.concat(args, " ") .. "\n")
f:write("PINNED=" .. (uv.os_getenv("LOOMWORKS_PINNED") or "") .. "\n")
f:write("ROOT=" .. (uv.os_getenv("LW_ROOT") or "") .. "\n")
f:write("EXE=" .. (uv.exepath() or "") .. "\n")
local lwenv = {}
for k in pairs(uv.os_environ()) do
  local u = k:upper()
  if u:match("^LOOMWORKS_") or u:match("^LW_") then lwenv[#lwenv + 1] = u end
end
table.sort(lwenv)
f:write("LWENV=" .. table.concat(lwenv, ",") .. "\n")
local nested = os.getenv("NESTED_LW")
if nested and args[1] == "build" then
  local log = os.getenv("DUMP_OUT") .. ".nested"
  local fd = uv.fs_open(log, "w", 420)
  local done = false
  local h = uv.spawn(nested, { args = { "version" }, stdio = { nil, fd, fd } }, function() done = true end)
  if h then while not done do uv.run("once") end; h:close() end
  uv.fs_close(fd)
  local n = io.open(log, "rb")
  f:write("NESTED=" .. (n and n:read("*a"):gsub("[\r\n]+", " ") or "") .. "\n")
  if n then n:close() end
end
f:close()
os.exit(0)
]])
  do
    local done = false
    local h = uv.spawn(uv.exepath(), { args = { native(dump_app), "--output", native(dump_exe) },
      stdio = { nil, nil, nil } }, function() done = true end)
    if h then while not done do uv.run("once") end; h:close() end
  end
  ok(uv.fs_stat(dump_exe) ~= nil, "fused the stand-in executable")
  local function dumped()
    local s = slurp(dump_out) or ""
    os.remove(dump_out)
    local recs, cur = {}, nil
    for line in s:gmatch("[^\n]+") do
      local k, v = line:match("^(%u+)=(.*)$")
      if k == "ARGS" then cur = {}; recs[#recs + 1] = cur end
      if k and cur then cur[k] = v end
    end
    return recs, s
  end

  -- A build step of a pinned run (in-process, then through the daemon).
  local wsdir = repo
  paths.mkdirp(wsdir .. "/App")
  writef(wsdir .. "/loomworks.json", json.encode({ projects = { App = { shell = {
    build_dir = "${workspace_root}/out/${variant}",
    configure_cmd = { native(dump_exe), "configure" },
    build_cmd = { native(dump_exe), "build" },
    configurations = { Debug = { variables = { x = "1" } } },
  } } } }))
  local step_env = { LOOMWORKS_PINNED = "9.8.7", LW_ROOT = wsdir, DUMP_OUT = dump_out,
    NESTED_LW = native(exe) }
  lw({ "--no-input", "configuration-set", "create", "Dev", "App=Debug" }, step_env, wsdir)
  code, out, err = lw({ "--no-input", "profile", "create", "Dev", "--activate" }, step_env, wsdir)
  ok(code == 0, "pinned run: profile created  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  local function check_steps(how)
    local recs, raw = dumped()
    local ran, clean, nested_ok = 0, true, nil
    for _, r in ipairs(recs) do
      ran = ran + 1
      if r.PINNED ~= "" or r.ROOT ~= "" then clean = false end
      if r.NESTED then
        nested_ok = r.NESTED:find("| channel:", 1, true) ~= nil and r.NESTED:find("pinned:", 1, true) == nil
      end
    end
    ok(ran > 0 and clean, how .. ": a step inherits neither the pinned marker nor LW_ROOT  (" .. raw .. ")")
    ok(nested_ok == true, how .. ": an lw a step runs starts outside the pinned context  (" .. raw .. ")")
  end
  code, out, err = lw({ "--no-input", "--no-daemon", "build", "Dev" }, step_env, wsdir)
  ok(code == 0, "pinned run, in-process: build succeeds  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  check_steps("pinned run, in-process")
  lw({ "settings", "set", "runtime-mode", "daemon" }, step_env, wsdir)
  local daemon_env = { LOOMWORKS_NO_DAEMON = "0" }
  for k, v in pairs(step_env) do daemon_env[k] = v end
  code, out, err = lw({ "--no-input", "build", "Dev" }, daemon_env, wsdir)
  ok(code == 0, "pinned run, daemon: build succeeds  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
  check_steps("pinned run, daemon (the request's environment)")
  lw({ "daemon", "stop" }, daemon_env, wsdir)

  -- The redirect (§16.23) runs the pinned release executable from the
  -- content-addressed cache `<data>/exe/<sha256>/` (here the stand-in). A pin
  -- to a release before self-contained executables (0.1.40) still names
  -- its bundle, but the redirect fetches the executable only: the mirror has
  -- no bundle at all.
  local fwd, mirror2 = sb .. "/repo-fwd", sb .. "/mirror-fwd"
  paths.mkdirp(fwd); paths.mkdirp(mirror2)
  local dump_bytes = readfile(dump_exe)
  local dump_sha = verify.sha256_hex(dump_bytes)
  writef(mirror2 .. "/" .. asset, dump_bytes)
  local pre = "0.1.40"
  writef(fwd .. "/lw.pin", pinmod.serialize(pre, {
    [asset] = dump_sha, [pinmod.bundle_asset(pre)] = string.rep("b", 64) }))
  local fwd_env = { LOOMWORKS_RELEASE_URL = mirror2, DUMP_OUT = dump_out, LOOMWORKS_INSTALL_DIR = false }
  code, out, err = lw({ "build" }, fwd_env, fwd)
  local recs, raw = dumped()
  local r = recs[1] or {}
  ok(code == 0 and r.PINNED == pre and (paths.norm(r.ROOT or "") or ""):lower() == paths.norm(fwd):lower(),
    "the redirect passes the pinned marker and LW_ROOT to the pinned lw  (exit " .. tostring(code) .. ": "
      .. raw .. out .. err .. ")")
  local slot = home .. "/exe/" .. dump_sha
  local slot_exe = slot .. "/lw" .. (paths.is_windows and ".exe" or "")
  local function canon(p) p = paths.norm(uv.fs_realpath(p or "") or p or "") or ""; return paths.is_windows and p:lower() or p end
  eq(canon(r.EXE), canon(slot_exe), "the redirect runs <data>/exe/<sha256>/lw from the executable cache")
  -- Exactly the two forwarded values beyond the environment it was given:
  -- never LOOMWORKS_INSTALL_DIR, nor any other lw value.
  do
    local want = { LOOMWORKS_PINNED = true, LW_ROOT = true }
    for _, kv in pairs(base_env) do
      local u = kv[1]:upper()
      if (u:match("^LOOMWORKS_") or u:match("^LW_")) and fwd_env[kv[1]] ~= false then want[u] = true end
    end
    want.LOOMWORKS_RELEASE_URL = true
    local wl = {}
    for k in pairs(want) do wl[#wl + 1] = k end
    table.sort(wl)
    eq(r.LWENV, table.concat(wl, ","), "the forwarding environment adds exactly LOOMWORKS_PINNED and LW_ROOT")
  end
  ok(select(2, err:gsub("fetching", "")) == 1, "cold cache: one fetching notice  (" .. err .. ")")
  ok(uv.fs_stat(home .. "/pinned") == nil and uv.fs_stat(inst .. "/pinned") == nil,
    "a pre-cutover pin: no bundle provisioned, nothing under pinned/")
  ok(uv.fs_stat(home .. "/lua-" .. pre) == nil, "a pre-cutover pin: no bundle installed")
  -- Warm cache: no download (the mirror is gone), the slot's last use updated.
  local older = os.time() - 40 * 86400
  uv.fs_utime(slot, older, older)
  code, out, err = lw({ "build" }, { LOOMWORKS_RELEASE_URL = sb .. "/no-mirror", DUMP_OUT = dump_out,
    LOOMWORKS_INSTALL_DIR = false }, fwd)
  recs, raw = dumped()
  ok(code == 0 and #recs == 1 and not err:find("fetching", 1, true),
    "warm cache: redirected without a download  (exit " .. tostring(code) .. ": " .. raw .. err .. ")")
  ok(((uv.fs_stat(slot) or {}).mtime or { sec = 0 }).sec > older + 86400, "a redirect records the slot's last use")
  -- A corrupt cached executable is acquired again before it is run.
  writef(slot_exe, "TAMPERED")
  code, out, err = lw({ "build" }, fwd_env, fwd)
  recs, raw = dumped()
  ok(code == 0 and #recs == 1 and readfile(slot_exe) == dump_bytes,
    "a tampered cached executable is replaced before it runs  (exit " .. tostring(code) .. ": " .. err .. ")")
  -- A hash mismatch at the origin: refused, nothing run, nothing left.
  local bad_repo = sb .. "/repo-bad"
  paths.mkdirp(bad_repo)
  writef(bad_repo .. "/lw.pin", pinmod.serialize(pre, { [asset] = string.rep("e", 64) }))
  code, out, err = lw({ "build" }, fwd_env, bad_repo)
  recs = dumped()
  ok(code == 1 and #recs == 0 and err:find("could not fetch pinned lw " .. pre, 1, true)
    and uv.fs_lstat(home .. "/exe/" .. string.rep("e", 64)) == nil,
    "a hash mismatch: refused, nothing run, no slot  (exit " .. tostring(code) .. ": " .. err .. ")")
  -- A pin to a release that still reads the repository-local bundle
  -- location (before 0.1.32): refused up front, whether or not that
  -- location exists, before any fetch, naming the version and the command
  -- that moves the pin; repository content is never deleted.
  local old_repo = sb .. "/repo-old"
  local old_sha = string.rep("d", 64)
  paths.mkdirp(old_repo)
  writef(old_repo .. "/lw.pin", pinmod.serialize("0.1.31", { [asset] = old_sha }))
  for _, with_dir in ipairs({ false, true }) do
    local how = with_dir and "with" or "without"
    local legacy = old_repo .. "/.nvim/cache/lua-0.1.31"
    if with_dir then
      paths.mkdirp(legacy .. "/loomworks")
      writef(legacy .. "/loomworks/cli.lua", "return 'planted'")
    end
    code, out, err = lw({ "build" }, fwd_env, old_repo)
    recs = dumped()
    ok(code == 1 and #recs == 0 and err:find("pinned lw 0.1.31", 1, true)
      and err:find("lw bootstrap upgrade", 1, true) and not err:find("fetching", 1, true),
      "a pin before 0.1.32 " .. how .. " a repository bundle dir: refused, naming the version and the upgrade  (exit "
        .. tostring(code) .. ": " .. err .. ")")
    ok(uv.fs_lstat(home .. "/exe/" .. old_sha) == nil, "a pin before 0.1.32 " .. how .. " the dir: nothing fetched")
    if with_dir then
      eq(slurp(legacy .. "/loomworks/cli.lua"), "return 'planted'", "a repository bundle dir is never deleted")
    end
  end
  -- A pin from 0.1.32 on never reads that location: a stray lua-<ver> dir
  -- there does not stop the redirect, and is kept.
  local stray = fwd .. "/.nvim/cache/lua-" .. pre
  paths.mkdirp(stray .. "/loomworks")
  writef(stray .. "/loomworks/cli.lua", "return 'planted'")
  code, out, err = lw({ "build" }, fwd_env, fwd)
  recs, raw = dumped()
  ok(code == 0 and (recs[1] or {}).PINNED == pre,
    "a pin from 0.1.32 on: redirected despite a lua-<ver> dir in the repository  (exit " .. tostring(code) .. ": "
      .. raw .. err .. ")")
  eq(slurp(stray .. "/loomworks/cli.lua"), "return 'planted'", "and that directory is kept")
  -- A self-contained pinned release never reads that location: not refused.
  local sc = sb .. "/repo-sc"
  paths.mkdirp(sc .. "/.nvim/cache/lua-9.9.9/loomworks")
  writef(sc .. "/lw.pin", pinmod.serialize("9.9.9", { [asset] = dump_sha }))
  code, out, err = lw({ "build" }, fwd_env, sc)
  recs, raw = dumped()
  ok(code == 0 and (recs[1] or {}).PINNED == "9.9.9",
    "a self-contained pin: redirected despite a lua-<ver> dir in the repository  (exit " .. tostring(code) .. ": "
      .. raw .. err .. ")")
  ok(uv.fs_stat(sc .. "/.nvim/cache/lua-9.9.9") ~= nil, "and that directory is kept")
  -- A pin older than the state layout (0.2.0-beta.7, §16.23 / §16.44): a
  -- command this host would run itself neither loads, migrates nor creates
  -- workspace state; a redirect warns when a .lw/user.json would be ignored.
  do
    local lg = sb .. "/repo-legacy"
    paths.mkdirp(lg)
    writef(lg .. "/lw.pin", pinmod.serialize("0.1.51", { [asset] = dump_sha }))
    local function refused(what, c, e)
      ok(c == 1 and e:find("this repo pins lw 0.1.51, which keeps its state in .nvim/", 1, true)
        and e:find("bootstrap upgrade", 1, true) and uv.fs_lstat(lg .. "/.lw") == nil,
        "a 0.1.51 pin: `" .. what .. "` refused, no .lw/ created  (exit " .. tostring(c) .. ": " .. e .. ")")
      if uv.fs_lstat(lg .. "/.lw") then
        local names, h = {}, uv.fs_scandir(lg .. "/.lw")
        while h do local n = uv.fs_scandir_next(h); if not n then break end; names[#names + 1] = n end
        print("    .lw/ holds: " .. table.concat(names, ", "))
      end
    end
    code, out, err = lw({ "--no-input", "init" }, fwd_env, lg)
    refused("lw init", code, err)
    ok(err:find("to use the pinned lw 0.1.51 run this command with it", 1, true) and not err:find("lw.sh", 1, true),
      "without launchers the refusal names the pinned lw, not ./lw.sh  (" .. err .. ")")
    writef(lg .. "/lw.sh", "#!/bin/sh\n")
    writef(lg .. "/lw.cmd", "@echo off\r\n")
    code, out, err = lw({ "--no-input", "init" }, fwd_env, lg)
    refused("lw init", code, err)
    ok(err:find("`./lw.sh --no-input init`", 1, true), "the refusal names the launcher form of the command  (" .. err .. ")")
    -- A 0.1 workspace: never migrated by a command this host runs itself.
    local legacy_bytes = '{"_meta":{"version":1},"profiles":{}}'
    paths.mkdirp(lg .. "/.nvim")
    writef(lg .. "/.nvim/loomworks.user.json", legacy_bytes)
    code, out, err = lw({ "--no-input", "profile", "select", "Dev" }, fwd_env, lg)
    refused("lw profile select", code, err)
    code, out, err = lw({ "--no-input", "status" }, fwd_env, lg)
    refused("lw status", code, err)
    code, out, err = lw({ "--no-input", "health" }, fwd_env, lg)
    refused("lw health", code, err)
    -- The recovery commands read or lock .lw/ directly: refused as well.
    code, out, err = lw({ "--no-input", "trust" }, fwd_env, lg)
    refused("lw trust", code, err)
    code, out, err = lw({ "--no-input", "nuke", "--yes" }, fwd_env, lg)
    refused("lw nuke", code, err)
    code, out, err = lw({ "--no-input", "unlock", "--workspace" }, fwd_env, lg)
    refused("lw unlock --workspace", code, err)
    code, out, err = lw({ "--no-input", "unlock", "--journal" }, fwd_env, lg)
    refused("lw unlock --journal", code, err)
    code, out, err = lw({ "--no-input", "unlock", "--all" }, fwd_env, lg)
    refused("lw unlock --all", code, err)
    -- Shell completion: no workspace candidates, and nothing on stderr.
    code, out, err = lw({ "__complete", "3", "lw", "profile", "select", "" }, fwd_env, lg)
    ok(code == 0 and err == "" and uv.fs_lstat(lg .. "/.lw") == nil,
      "a 0.1.51 pin: completion is silent  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
    -- The daily housekeeping pass (forced due) leaves the pinned lw's .nvim/
    -- daemon files alone and creates no .lw/.
    do
      local hk_tmp = sb .. "/hk-tmp"
      paths.mkdirp(hk_tmp)
      local old_log = lg .. "/.nvim/loomworks.daemon.log"
      writef(old_log, "old\n")
      local long_ago = os.time() - 40 * 86400
      uv.fs_utime(old_log, long_ago, long_ago)
      local stamp = home .. "/.housekeeping"
      writef(stamp, "")
      uv.fs_utime(stamp, long_ago, long_ago)
      local hk_env = { LOOMWORKS_NO_HOUSEKEEPING = false, TEMP = hk_tmp, TMP = hk_tmp, TMPDIR = hk_tmp,
        XDG_CACHE_HOME = hk_tmp, XDG_RUNTIME_DIR = hk_tmp }
      for k, v in pairs(fwd_env) do if hk_env[k] == nil then hk_env[k] = v end end
      code, out, err = lw({ "--no-input", "status" }, hk_env, lg)
      refused("lw status (housekeeping due)", code, err)
      local st = uv.fs_stat(stamp)
      ok(st ~= nil and st.mtime.sec > long_ago + 86400, "the housekeeping pass ran (its stamp moved)")
      ok(uv.fs_stat(old_log) ~= nil, "a 0.1.51 pin: housekeeping keeps the pinned lw's .nvim/ daemon log")
      os.remove(old_log)
    end
    eq(slurp(lg .. "/.nvim/loomworks.user.json"), legacy_bytes, "a 0.1.51 pin: .nvim/ is left as it was")
    eq(#dumped(), 0, "a 0.1.51 pin: nothing redirected for a command this host runs")
    -- Pin management still runs as this host.
    code, out, err = lw({ "--no-input", "bootstrap", "upgrade" }, { LOOMWORKS_RELEASE_URL = sb .. "/no-mirror" }, lg)
    -- (it reaches the release lookup: no mirror here)
    ok(not err:find("keeps its state in .nvim/", 1, true) and uv.fs_lstat(lg .. "/.lw") == nil
      and (code == 0 or err:find("could not resolve the newest release", 1, true) ~= nil),
      "a 0.1.51 pin: `lw bootstrap upgrade` runs, not refused  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
    -- A redirected build: no hint without a .lw/user.json …
    code, out, err = lw({ "build" }, fwd_env, lg)
    local recs, raw = dumped()
    ok(code == 0 and (recs[1] or {}).PINNED == "0.1.51" and not err:find(".lw/user.json", 1, true),
      "a 0.1.51 pin: a build is redirected, no hint without .lw/user.json  (exit " .. tostring(code) .. ": "
        .. raw .. err .. ")")
    -- … and one line naming the upgrade when one would be ignored.
    paths.mkdirp(lg .. "/.lw")
    writef(lg .. "/.lw/user.json", "{}")
    code, out, err = lw({ "build" }, fwd_env, lg)
    recs, raw = dumped()
    local _, hints = err:gsub("does not read %.lw/user%.json", "")
    ok(code == 0 and (recs[1] or {}).PINNED == "0.1.51" and hints == 1
      and err:find("`lw bootstrap upgrade`", 1, true),
      "a 0.1.51 pin: a redirected build warns once that .lw/user.json is ignored  (exit " .. tostring(code) .. ": "
        .. raw .. err .. ")")
    paths.rm_rf(lg .. "/.lw")
    -- --no-pin: this lw anyway (it migrates .nvim/ as for an unpinned repo).
    code, out, err = lw({ "--no-input", "--no-pin", "status" }, fwd_env, lg)
    ok(not err:find("keeps its state in .nvim/", 1, true),
      "a 0.1.51 pin under --no-pin: not refused  (exit " .. tostring(code) .. ": " .. err .. ")")
    -- A pin from 0.2.0-beta.7 on reads .lw/: unaffected.
    local b9 = sb .. "/repo-b9"
    paths.mkdirp(b9)
    writef(b9 .. "/lw.pin", pinmod.serialize("0.2.0-beta.9", { [asset] = dump_sha }))
    code, out, err = lw({ "--no-input", "init" }, fwd_env, b9)
    ok(code == 0 and uv.fs_stat(b9 .. "/.lw/user.json") ~= nil,
      "a 0.2.0-beta.9 pin: `lw init` runs  (exit " .. tostring(code) .. ": " .. out .. err .. ")")
    code, out, err = lw({ "build" }, fwd_env, b9)
    recs, raw = dumped()
    ok(code == 0 and (recs[1] or {}).PINNED == "0.2.0-beta.9" and not err:find("does not read .lw/user.json", 1, true),
      "a 0.2.0-beta.9 pin: redirected, no hint  (exit " .. tostring(code) .. ": " .. raw .. err .. ")")
    -- `lw init` here (9.8.7) wrote .lw/user.json: the redirect moves it to an
    -- older lw, said in one line (headless §16.23 "Moving to an older lw").
    ok(err:find("lw: moving this checkout to the older lw 0.2.0-beta.9 (from 9.8.7)", 1, true) ~= nil,
      "a 0.2.0-beta.9 pin: the redirect to an older lw than the working copy's writer warns  (" .. err .. ")")
  end
  paths.rm_rf(sb)
end

print("boot.update — versioned_base URL shapes")
do
  eq(update.versioned_base("1.2.3", { url = update.DEFAULT_RELEASE_URL }),
    "https://github.com/samienne/loomworks/releases/download/v1.2.3",
    "GitHub latest-shaped override -> its versioned download path")
  eq(update.versioned_base("0.1.40", { url = update.DEFAULT_RELEASE_URL }),
    "https://github.com/samienne/loomworks/releases/download/v0.1.40",
    "an override is one mirror for all versions, legacy ones included")
  -- No override (sandboxed config, env cleared): the version picks the origin.
  local sb = root .. "/tests/.tmp-origin"; paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("LOCALAPPDATA", sb); uv.os_setenv("XDG_DATA_HOME", sb)
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  if not update.url_override() then
    eq(update.versioned_base("0.1.50-beta.1"),
      "https://github.com/samienne/loomworks.nvim/releases/download/v0.1.50-beta.1",
      "default: a 0.1 pre-release comes from loomworks.nvim")
    eq(update.versioned_base("0.1.50"),
      "https://github.com/samienne/loomworks.nvim/releases/download/v0.1.50",
      "default: a 0.1 release comes from loomworks.nvim")
    eq(update.versioned_base("0.2.0-beta.1"),
      "https://github.com/samienne/loomworks/releases/download/v0.2.0-beta.1",
      "default: a 0.2 pre-release comes from loomworks")
    eq(update.versioned_base("0.10.0"),
      "https://github.com/samienne/loomworks/releases/download/v0.10.0",
      "default: 0.10 comes from loomworks")
  else
    print("  skip: a LOOMWORKS_RELEASE_URL from the real environment is in effect")
  end
  eq(update.DEFAULT_RELEASE_URL, "https://github.com/samienne/loomworks/releases/latest/download",
    "the latest release is only ever looked up in loomworks")
  eq(update.RELEASES_API_URL, "https://api.github.com/repos/samienne/loomworks/releases",
    "the releases API is loomworks'")
  paths.rm_rf(sb)
  eq(update.versioned_base("1.2.3", { url = "/tmp/mirror" }), "/tmp/mirror",
    "local mirror stays flat")
  eq(update.versioned_base("1.2.3", { url = "https://example.com/mirror" }),
    "https://example.com/mirror", "custom http mirror stays flat")
end

print("boot.update — ensure_version (machine-local pinned bundle, flat mirror)")
do
  local sb = root .. "/tests/.tmp-ensure"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  local repo = sb .. "/repo"; paths.mkdirp(repo)
  local data = (sb .. "/data"):gsub("\\", "/")
  uv.os_setenv("LOOMWORKS_DATA_DIR", data)
  local ver = "7.7.7-test"
  local bundle = "loomworks-lua-" .. ver .. ".zip"
  do
    local w = miniz.new_writer()
    w:add("loomworks/cli.lua", "return 'verified'")
    local f = assert(io.open(mirror .. "/" .. bundle, "wb")); f:write(w:finalize()); f:close()
  end
  local bundle_sha = verify.sha256_hex(readfile(mirror .. "/" .. bundle))
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)

  eq(update.versioned_base(ver), mirror, "versioned_base(mirror) is flat")

  -- A repository-shipped "already provisioned" bundle (the old repo-local
  -- location) must never be trusted because it exists.
  paths.mkdirp(repo .. "/.nvim/cache/lua-" .. ver .. "/loomworks")
  do
    local f = assert(io.open(repo .. "/.nvim/cache/lua-" .. ver .. "/loomworks/cli.lua", "wb"))
    f:write("return 'planted'"); f:close()
  end

  local fetched = 0
  local dir, err = update.ensure_version(ver, { root = repo, bundle_sha256 = bundle_sha,
    on_fetch = function() fetched = fetched + 1 end })
  ok(dir ~= nil, "ensure_version provisions" .. (err and (" — " .. err) or ""))
  eq(fetched, 1, "ensure_version calls on_fetch once before downloading")
  eq(dir, data .. "/pinned/" .. bundle_sha .. "/lua-" .. ver,
    "extracted to the machine-local <data>/pinned/<sha256>/lua-<ver>")
  ok(dir ~= nil and not dir:find(repo, 1, true), "never the repo-local .nvim/cache location")
  eq(slurp(dir .. "/loomworks/cli.lua"), "return 'verified'", "the verified bundle's content, not a planted one")
  eq(update.pinned_bundle_dir(ver, bundle_sha:upper()), dir, "pinned_bundle_dir keys by lower-case hash")

  -- idempotent: a second call reuses without touching the mirror
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror .. "/gone")
  local dir2 = update.ensure_version(ver, { root = repo, bundle_sha256 = bundle_sha,
    on_fetch = function() fetched = fetched + 1 end })
  eq(dir2, dir, "ensure_version idempotent (no refetch)")
  eq(fetched, 1, "ensure_version does not call on_fetch when already provisioned")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)

  -- hash mismatch aborts and leaves nothing behind; a different pinned hash
  -- never reuses the directory provisioned for another hash
  local other = string.rep("0", 64)
  local bad, berr = update.ensure_version(ver, { root = repo, bundle_sha256 = other })
  ok(bad == nil and type(berr) == "string", "bundle hash mismatch aborts")
  ok(not uv.fs_stat(update.pinned_bundle_dir(ver, other)), "a rejected provision leaves nothing behind")
  ok(select(1, update.ensure_version(ver, { bundle_sha256 = "abc" })) == nil,
    "refuses a pinned hash that is not a sha256")

  uv.os_unsetenv("LOOMWORKS_DATA_DIR")
  paths.rm_rf(sb)
end

print("boot.update — ensure_host_binary (pinned host binary, flat mirror)")
do
  local sb = root .. "/tests/.tmp-hostbin"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local asset = "lw-linux-x86_64"
  local body = "FAKE-LW-BINARY\n"
  do local f = assert(io.open(mirror .. "/" .. asset, "wb")); f:write(body); f:close() end
  local sha = verify.sha256_hex(body)
  local dest = sb .. "/cache/lw-1.0.0-" .. asset

  local fetched = 0
  local on_fetch = function() fetched = fetched + 1 end
  local ok1 = update.ensure_host_binary("1.0.0", asset, sha, dest, { on_fetch = on_fetch })
  ok(ok1 == true, "ensure_host_binary downloads + verifies")
  ok(slurp(dest) == body, "cached binary bytes match")
  eq(fetched, 1, "ensure_host_binary calls on_fetch once before downloading")

  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror .. "/gone")
  ok(update.ensure_host_binary("1.0.0", asset, sha, dest, { on_fetch = on_fetch }) == true,
    "idempotent when cached")
  eq(fetched, 1, "ensure_host_binary does not call on_fetch when the cached binary verifies")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)

  local dest2 = sb .. "/cache/lw-1.0.0-bad"
  local bad, berr = update.ensure_host_binary("1.0.0", asset, string.rep("0", 64), dest2)
  ok(bad == nil and type(berr) == "string", "host-binary hash mismatch aborts")
  ok(not uv.fs_stat(dest2), "bad download deleted")

  ok(select(1, update.ensure_host_binary("1.0.0", asset, nil, dest2)) == nil,
    "refuses with no pinned sha256 (hash is always mandatory)")

  paths.rm_rf(sb)
end

print("boot.pin — the first self-contained release (§16.22 transitional)")
do
  local pinmod = require("boot.pin")
  eq(pinmod.SELF_CONTAINED_SINCE, "0.2.0-beta.3", "SELF_CONTAINED_SINCE")
  for v, want in pairs({ ["0.0.0-test"] = false, ["0.1.49"] = false, ["0.2.0-beta.2"] = false,
      ["0.2.0-beta.3"] = true, ["0.2.0"] = true, ["0.3.1"] = true, ["1.0.0"] = true }) do
    eq(pinmod.is_self_contained(v), want, "is_self_contained(" .. v .. ")")
  end
  eq(pinmod.is_self_contained("../x"), false, "is_self_contained refuses an unsafe version")
  eq(pinmod.REPO_BUNDLE_BEFORE, "0.1.32", "REPO_BUNDLE_BEFORE")
  for v, want in pairs({ ["0.0.0-test"] = true, ["0.1.6"] = true, ["0.1.31"] = true,
      ["0.1.32-beta.1"] = true, ["0.1.32"] = false, ["0.1.40"] = false, ["0.2.0-beta.3"] = false }) do
    eq(pinmod.reads_repo_bundle(v), want, "reads_repo_bundle(" .. v .. ")")
  end
  eq(pinmod.reads_repo_bundle("../x"), true, "reads_repo_bundle treats an unsafe version as refused")
end

print("boot.exe_cache — content-addressed executable cache (§16.13, §16.22, §16.40)")
do
  local exe_cache = require("boot.exe_cache")
  local pinmod = require("boot.pin")
  local win = paths.is_windows
  local sb = root .. "/tests/.tmp-execache"; paths.rm_rf(sb); paths.mkdirp(sb)
  sb = paths.norm(uv.fs_realpath(sb) or sb)
  local data, mirror, outside = sb .. "/data", sb .. "/mirror", sb .. "/outside"
  paths.mkdirp(mirror); paths.mkdirp(outside)
  local function put(p, s) local f = assert(io.open(p, "wb")); f:write(s); f:close(); return p end
  local function entries(dir)
    local t, h = {}, uv.fs_scandir(dir)
    while h do local n = uv.fs_scandir_next(h); if not n then break end; t[#t + 1] = n end
    table.sort(t)
    return table.concat(t, ",")
  end
  --- A link at `link` to `target`: a symlink, or on Windows (where a file
  --- symlink needs a privilege) a junction to a directory when `dir_target`
  --- is given. Returns whether one was made.
  local function link(target, lnk, dir_target)
    if uv.fs_symlink(target, lnk) then return true end
    if win and dir_target then return uv.fs_symlink(dir_target, lnk, { junction = true }) and true or false end
    return false
  end
  local old_data, old_url = uv.os_getenv("LOOMWORKS_DATA_DIR"), uv.os_getenv("LOOMWORKS_RELEASE_URL")
  uv.os_setenv("LOOMWORKS_DATA_DIR", data)
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local asset = pinmod.detect_asset() or "lw-linux-x86_64"
  local function publish(s) put(mirror .. "/" .. asset, s); return verify.sha256_hex(s) end
  local body = "FAKE-LW-EXECUTABLE 1\n"
  local sha = publish(body)
  local exe_name = win and "lw.exe" or "lw"
  local fetched = 0
  local function on_fetch() fetched = fetched + 1 end

  eq(exe_cache.slot(sha), data .. "/exe/" .. sha, "the slot is <data>/exe/<sha256>")
  eq(exe_cache.path(sha), data .. "/exe/" .. sha .. "/" .. exe_name, "the executable is <slot>/lw[.exe]")
  local tn = exe_cache.temp_name(sha, 4242, string.rep("0", exe_cache.NONCE_LEN))
  eq(tn, sha .. ".4242." .. string.rep("0", exe_cache.NONCE_LEN) .. ".dl", "the temp name is <sha256>.<pid>.<nonce>.dl")
  ok(exe_cache.is_temp_name(tn), "the temp name matches its pattern")
  for _, n in ipairs({ sha:upper() .. ".1." .. string.rep("0", exe_cache.NONCE_LEN) .. ".dl",
      sha:sub(2) .. ".1." .. string.rep("0", exe_cache.NONCE_LEN) .. ".dl",
      sha .. ".x1." .. string.rep("0", exe_cache.NONCE_LEN) .. ".dl",
      sha .. ".1." .. string.rep("0", exe_cache.NONCE_LEN - 1) .. ".dl",
      sha .. ".1." .. string.rep("0", exe_cache.NONCE_LEN) .. ".dl.keep", sha }) do
    ok(not exe_cache.is_temp_name(n), "near miss is not a temp name: " .. n)
  end

  -- Refused before the filesystem is touched.
  ok(select(1, exe_cache.ensure("1.0.0", asset, "abc")) == nil, "a hash that is not a sha256 is refused")
  ok(select(1, exe_cache.ensure("1.0.0", asset, sha:upper())) == nil, "an upper-case hash is refused")
  ok(select(1, exe_cache.ensure("1.0.0", "../evil", sha)) == nil, "an unknown asset is refused")
  ok(select(1, exe_cache.ensure("../x", asset, sha)) == nil, "an unsafe version is refused")
  ok(uv.fs_lstat(data) == nil, "a refused request creates nothing")

  -- Cold cache: downloaded, verified, moved into its slot.
  local p, err = exe_cache.ensure("1.0.0", asset, sha, { on_fetch = on_fetch })
  eq(p, exe_cache.path(sha), "cold cache: acquired into the slot  (" .. tostring(err) .. ")")
  eq(slurp(exe_cache.path(sha)), body, "cold cache: the verified bytes")
  eq(fetched, 1, "cold cache: on_fetch once, before the download")
  eq(entries(data .. "/exe"), sha, "cold cache: no temp file left behind")
  if not win then
    eq((uv.fs_stat(exe_cache.path(sha)) or { mode = 0 }).mode % 512, 493, "cold cache: mode 755")
  end
  ok(exe_cache.verify_before_run(sha) == true, "verify_before_run accepts the cached executable")

  -- Warm cache: reused without a download (the mirror is gone).
  os.remove(mirror .. "/" .. asset)
  eq(exe_cache.ensure("1.0.0", asset, sha, { on_fetch = on_fetch }), p, "warm cache: reused")
  eq(fetched, 1, "warm cache: nothing downloaded")

  -- A corrupt slot file is unlinked by name and acquired again.
  publish(body)
  put(exe_cache.path(sha), "TAMPERED")
  ok(select(1, exe_cache.verify_before_run(sha)) == nil, "verify_before_run refuses a tampered executable")
  local p3, e3 = exe_cache.ensure("1.0.0", asset, sha, { on_fetch = on_fetch })
  ok(p3 == p and slurp(p) == body and fetched == 2,
    "a corrupt slot file is acquired again  (" .. tostring(e3) .. ", fetched " .. fetched .. ")")

  -- A hash mismatch leaves nothing behind.
  local zero = string.rep("0", 64)
  local p4, e4 = exe_cache.ensure("1.0.0", asset, zero)
  ok(p4 == nil and type(e4) == "string" and e4:find("sha256", 1, true) ~= nil,
    "a download whose hash does not match aborts  (" .. tostring(e4) .. ")")
  eq(entries(data .. "/exe"), sha, "a hash mismatch leaves nothing behind (no slot, no temp file)")

  -- A link at the exact temp name is removed as a link, never followed.
  local victim = put(outside .. "/victim.txt", "precious")
  paths.mkdirp(outside .. "/vdir"); put(outside .. "/vdir/keep.txt", "keep")
  local body2 = "FAKE-LW-EXECUTABLE 2\n"
  local sha2 = publish(body2)
  local nonce = string.rep("a", exe_cache.NONCE_LEN)
  local tlink = data .. "/exe/" .. exe_cache.temp_name(sha2, 4242, nonce)
  local made = link(victim, tlink, outside .. "/vdir")
  local p5, e5 = exe_cache.ensure("1.0.0", asset, sha2, { pid = 4242, nonce = nonce })
  if made then
    ok(p5 == exe_cache.path(sha2) and slurp(p5) == body2, "a link at the temp name: acquired anyway  (" .. tostring(e5) .. ")")
    eq(slurp(victim), "precious", "a link at the temp name is never written through")
    eq(slurp(outside .. "/vdir/keep.txt"), "keep", "a junction at the temp name is never followed")
    ok(uv.fs_lstat(tlink) == nil, "the link at the temp name is gone")
  else
    print("  skip link at the temp name (no symlink or junction)")
  end

  -- A link at the slot is never followed nor removed: refused.
  local body3 = "FAKE-LW-EXECUTABLE 3\n"
  local sha3 = publish(body3)
  paths.mkdirp(outside .. "/slot3"); put(outside .. "/slot3/" .. exe_name, body3)
  if link(outside .. "/slot3", exe_cache.slot(sha3), outside .. "/slot3") then
    local p6, e6 = exe_cache.ensure("1.0.0", asset, sha3)
    ok(p6 == nil and type(e6) == "string", "a link at the slot is refused  (" .. tostring(e6) .. ")")
    ok(uv.fs_lstat(exe_cache.slot(sha3)) ~= nil and slurp(outside .. "/slot3/" .. exe_name) == body3,
      "a link at the slot is kept, its target untouched")
    ok(select(1, exe_cache.verify_before_run(sha3)) == nil, "verify_before_run refuses a linked slot")
  else
    print("  skip link at the slot (no symlink or junction)")
  end

  -- A link at the slot's executable name: refused, its target untouched.
  local body4 = "FAKE-LW-EXECUTABLE 4\n"
  local sha4 = publish(body4)
  paths.mkdirp(exe_cache.slot(sha4))
  local v4 = put(outside .. "/v4", body4)
  if uv.fs_symlink(v4, exe_cache.path(sha4)) then
    local p7, e7 = exe_cache.ensure("1.0.0", asset, sha4)
    ok(p7 == nil and type(e7) == "string", "a link at the executable name is refused  (" .. tostring(e7) .. ")")
    eq(slurp(v4), body4, "its target is untouched")
    ok(select(1, exe_cache.verify_before_run(sha4)) == nil, "verify_before_run refuses a linked executable")
  else
    print("  skip file link at the executable name (no symlink privilege)")
  end

  -- A regular file where the slot directory belongs: refused, kept.
  local body5 = "FAKE-LW-EXECUTABLE 5\n"
  local sha5 = publish(body5)
  put(exe_cache.slot(sha5), "not a dir")
  ok(select(1, exe_cache.ensure("1.0.0", asset, sha5)) == nil and slurp(exe_cache.slot(sha5)) == "not a dir",
    "a file at the slot name is refused and kept")

  -- Another process finishing first. `_test.hook(stage)` runs just before
  -- the slot is checked ("install") and just before the executable is put in
  -- place ("link"); a matching file another process placed by then is kept,
  -- never replaced (same file identity), and our temp file is removed.
  local function ino(p) return (uv.fs_stat(p) or {}).ino end
  local function no_temp(what)
    for name in entries(data .. "/exe"):gmatch("[^,]+") do
      ok(not exe_cache.is_temp_name(name), what .. ": no temp file left (" .. name .. ")")
    end
  end
  local function place(sha_, body_)
    return function(stage, want)
      if stage ~= want or uv.fs_lstat(exe_cache.path(sha_)) then return end
      paths.mkdirp(exe_cache.slot(sha_)); put(exe_cache.path(sha_), body_)
    end
  end
  do
    local b = "FAKE-LW-EXECUTABLE 6\n"
    local s6 = publish(b)
    local placed
    local p6, e6 = exe_cache.ensure("1.0.0", asset, s6, { _test = { hook = function(stage)
      place(s6, b)(stage, "install"); placed = placed or ino(exe_cache.path(s6))
    end } })
    ok(p6 == exe_cache.path(s6) and slurp(p6) == b,
      "another process finished first (before the slot check): its file is used  (" .. tostring(e6) .. ")")
    ok(placed ~= nil and ino(p6) == placed, "and kept, never replaced")
    no_temp("another process finished first")
  end
  do
    local b = "FAKE-LW-EXECUTABLE 7\n"
    local s7 = publish(b)
    local placed
    local p7, e7 = exe_cache.ensure("1.0.0", asset, s7, { _test = { hook = function(stage)
      place(s7, b)(stage, "link"); placed = placed or ino(exe_cache.path(s7))
    end } })
    ok(p7 == exe_cache.path(s7) and slurp(p7) == b,
      "another process finished first (before the link): its file is used  (" .. tostring(e7) .. ")")
    if not win then ok(placed ~= nil and ino(p7) == placed, "and kept (the hard link meets EEXIST)") end
    no_temp("another process finished first (link)")
  end
  if not win then
    -- No hard links on this file system: the rename fallback re-checks the
    -- slot and never renames over a matching file placed meanwhile.
    local b = "FAKE-LW-EXECUTABLE 8\n"
    local s8 = publish(b)
    local placed
    local p8, e8 = exe_cache.ensure("1.0.0", asset, s8, { _test = {
      link = function() return nil, "ENOTSUP: operation not supported" end,
      hook = function(stage) place(s8, b)(stage, "link"); placed = placed or ino(exe_cache.path(s8)) end,
    } })
    ok(p8 == exe_cache.path(s8) and slurp(p8) == b and placed ~= nil and ino(p8) == placed,
      "no hard links: a matching file placed meanwhile is kept, not renamed over  (" .. tostring(e8) .. ")")
    no_temp("no hard links")
    -- And without one, the rename fallback installs it.
    local b9 = "FAKE-LW-EXECUTABLE 9\n"
    local s9 = publish(b9)
    local p9, e9 = exe_cache.ensure("1.0.0", asset, s9, { _test = {
      link = function() return nil, "ENOTSUP: operation not supported" end } })
    ok(p9 == exe_cache.path(s9) and slurp(p9) == b9, "no hard links: installed by rename  (" .. tostring(e9) .. ")")
  end

  -- A mismatched slot file that cannot be removed (an executable running on
  -- Windows): refused, kept, nothing downloaded.
  do
    local b = "FAKE-LW-EXECUTABLE 10\n"
    local s10 = publish(b)
    paths.mkdirp(exe_cache.slot(s10)); put(exe_cache.path(s10), "OLD RUNNING")
    local before = fetched
    local p10, e10 = exe_cache.ensure("1.0.0", asset, s10, { on_fetch = on_fetch, _test = {
      unlink = function() return nil, "EBUSY: resource busy or locked" end } })
    ok(p10 == nil and type(e10) == "string" and e10:find("cannot be removed", 1, true) ~= nil,
      "a mismatched slot file that cannot be removed: refused  (" .. tostring(e10) .. ")")
    eq(slurp(exe_cache.path(s10)), "OLD RUNNING", "and kept")
    eq(fetched, before, "and nothing downloaded")
  end

  -- A junction at the executable name (Windows, where a file link needs a
  -- privilege): refused, kept, its target untouched.
  if win then
    local b = "FAKE-LW-EXECUTABLE 11\n"
    local s11 = publish(b)
    paths.mkdirp(exe_cache.slot(s11))
    paths.mkdirp(outside .. "/j11"); put(outside .. "/j11/keep.txt", "keep")
    if uv.fs_symlink(outside .. "/j11", exe_cache.path(s11), { junction = true }) then
      local p11, e11 = exe_cache.ensure("1.0.0", asset, s11)
      ok(p11 == nil and type(e11) == "string", "a junction at the executable name is refused  (" .. tostring(e11) .. ")")
      ok(uv.fs_lstat(exe_cache.path(s11)) ~= nil, "the junction is kept")
      eq(slurp(outside .. "/j11/keep.txt"), "keep", "its target is untouched")
      ok(select(1, exe_cache.verify_before_run(s11)) == nil, "verify_before_run refuses a junction")
    else
      ok(false, "a junction could be created at the executable name")
    end
  end

  -- Last use: the slot directory's modification time.
  local old = os.time() - 40 * 86400
  uv.fs_utime(exe_cache.slot(sha), old, old)
  exe_cache.touch(sha)
  ok(math.abs(((uv.fs_stat(exe_cache.slot(sha)) or {}).mtime or { sec = 0 }).sec - os.time()) <= 5,
    "touch sets the slot's modification time to now")

  -- `<data>/exe` itself a link: never followed.
  local data2 = sb .. "/data2"
  paths.mkdirp(data2); paths.mkdirp(outside .. "/exe2")
  if link(outside .. "/exe2", data2 .. "/exe", outside .. "/exe2") then
    uv.os_setenv("LOOMWORKS_DATA_DIR", data2)
    publish(body)
    local p8, e8 = exe_cache.ensure("1.0.0", asset, sha)
    ok(p8 == nil and type(e8) == "string", "a link at <data>/exe is refused  (" .. tostring(e8) .. ")")
    eq(entries(outside .. "/exe2"), "", "nothing written through a link at <data>/exe")
    uv.os_setenv("LOOMWORKS_DATA_DIR", data)
  else
    print("  skip link at <data>/exe (no symlink or junction)")
  end

  if old_data then uv.os_setenv("LOOMWORKS_DATA_DIR", old_data) else uv.os_unsetenv("LOOMWORKS_DATA_DIR") end
  if old_url then uv.os_setenv("LOOMWORKS_RELEASE_URL", old_url) else uv.os_unsetenv("LOOMWORKS_RELEASE_URL") end
  paths.rm_rf(sb)
end

print("boot.bootstrap — pin authoring (flat mirror, signed SHA256SUMS)")
do
  local bootstrap = require("boot.bootstrap")
  local pin = require("boot.pin")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end

  local sb = root .. "/tests/.tmp-bootstrap"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  local repo = sb .. "/repo"; paths.mkdirp(repo)
  -- Its own git repository: bootstrap stages lw.sh (exec bit), which must
  -- never reach the loomworks checkout the suite runs in.
  git_init(repo)
  local ver = "3.4.5-test"

  local function stage(version, tag)
    local exp, lines = {}, {}
    local list = pin.host_assets_for(version)
    list[#list + 1] = pin.bundle_asset(version)
    -- a release lists its descriptor from self-contained executables on (§16.41)
    if pin.is_self_contained(version) then list[#list + 1] = pin.descriptor_asset(version) end
    for _, a in ipairs(list) do
      local bodyv = tag .. ":" .. a .. "\n"
      local f = assert(io.open(mirror .. "/" .. a, "wb")); f:write(bodyv); f:close()
      local h = verify.sha256_hex(bodyv); exp[a] = h
      lines[#lines + 1] = h .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    do local f = assert(io.open(mirror .. "/SHA256SUMS", "wb")); f:write(sums); f:close() end
    do local f = assert(io.open(mirror .. "/SHA256SUMS.sig", "wb")); f:write(sign(sums)); f:close() end
    return exp
  end

  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local exp = stage(ver, "V1")

  local map, ferr = bootstrap.fetch_hashes(ver)
  ok(map ~= nil, "fetch_hashes (signed) returns the map" .. (ferr and (" — " .. ferr) or ""))
  eq(map and map["lw-linux-x86_64"], exp["lw-linux-x86_64"], "hash comes from SHA256SUMS")

  -- a bad signature on the hash list is rejected (nothing trusted)
  do local f = assert(io.open(mirror .. "/SHA256SUMS.sig", "wb"))
     f:write(readfile(FX .. "manifest.json.sig")); f:close() end
  ok(select(1, bootstrap.fetch_hashes(ver)) == nil, "wrong SHA256SUMS signature rejected")
  stage(ver, "V1")  -- restore the good, matching signed list

  local rep, berr = bootstrap.install(repo, { version = ver })
  ok(rep ~= nil, "bootstrap succeeds" .. (berr and (" — " .. berr) or ""))
  local p = pin.read(repo)
  ok(p ~= nil, "lw.pin written + parseable")
  eq(p and p.version, ver, "pin version")
  eq(p and p.hashes["lw-windows-x86_64.exe"], exp["lw-windows-x86_64.exe"],
    "pin carries the windows host-binary hash")
  eq(p and p.hashes[pin.bundle_asset(ver)], exp[pin.bundle_asset(ver)],
    "pin carries the BUNDLE hash")
  ok(slurp(repo .. "/lw.sh") ~= nil and slurp(repo .. "/lw.cmd") ~= nil, "launchers written")
  local gi = slurp(repo .. "/.gitignore")
  ok(gi == nil or gi:find("cache/", 1, true) == nil, "no .gitignore line: .lw/cache ignores itself")
  eq(bootstrap.ensure_gitignore(repo), "self", "a 0.2.0+ pin with current launchers: nothing to append")

  -- idempotent gitignore append (a pin below 0.2.0 caches in .nvim/cache)
  do local f = assert(io.open(repo .. "/.gitignore", "wb")); f:write("build/\n.nvim/cache/\n"); f:close() end
  eq(bootstrap.ensure_gitignore(repo, "0.1.43"), "present", "gitignore append is idempotent")
  local gi2 = slurp(repo .. "/.gitignore")
  ok(gi2:find("build/", 1, true) ~= nil, "existing .gitignore content preserved")
  eq(select(2, gi2:gsub("%.nvim/cache/", "")), 1, "cache entry not duplicated")

  -- a release missing a required asset is a clean error (no partial pin)
  do
    local m2 = sb .. "/mirror2"; paths.mkdirp(m2)
    local partial = exp["lw-linux-x86_64"] .. "  lw-linux-x86_64\n"
    do local f = assert(io.open(m2 .. "/SHA256SUMS", "wb")); f:write(partial); f:close() end
    do local f = assert(io.open(m2 .. "/SHA256SUMS.sig", "wb")); f:write(sign(partial)); f:close() end
    uv.os_setenv("LOOMWORKS_RELEASE_URL", m2)
    ok(select(1, bootstrap.install(sb .. "/repo3", { version = ver })) == nil,
      "bootstrap errors when the release lacks a required asset")
    uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  end

  -- update repoints the pin at a new version
  local ver2 = "3.5.0-test"
  local exp2 = stage(ver2, "V2")
  local urep, uerr = bootstrap.install(repo, { version = ver2 })
  ok(urep ~= nil, "update rewrites the pin" .. (uerr and (" — " .. uerr) or ""))
  local p2 = pin.read(repo)
  eq(p2 and p2.version, ver2, "pin updated to the new version")
  eq(p2 and p2.hashes[pin.bundle_asset(ver2)], exp2[pin.bundle_asset(ver2)],
    "pin bundle hash updated")

  -- update to an unfetchable release fails cleanly, leaving the pin intact
  uv.os_setenv("LOOMWORKS_RELEASE_URL", sb .. "/nope")
  ok(select(1, bootstrap.install(repo, { version = "9.9.9-nope" })) == nil,
    "update to an unfetchable release fails cleanly")
  eq(pin.read(repo).version, ver2, "failed update leaves the pin intact")

  paths.rm_rf(sb)
end

print("boot.bootstrap — pins for self-contained releases need no bundle (§16.24, formats §9)")
do
  local bootstrap = require("boot.bootstrap")
  local check = require("boot.launcher_check")
  local pin = require("boot.pin")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end
  local HOSTS = pin.host_assets_for("4.0.0-test") -- what the self-contained SC below publishes

  local sb = root .. "/tests/.tmp-bsnobundle"; paths.rm_rf(sb); paths.mkdirp(sb)
  -- One mirror per release (a release's signed sums list only its own assets).
  -- o.bundle / o.descriptor: whether the signed SHA256SUMS lists them.
  local function stage(version, o)
    local m = sb .. "/m-" .. version; paths.rm_rf(m); paths.mkdirp(m)
    local list, exp, lines = {}, {}, {}
    for _, a in ipairs(pin.host_assets_for(version)) do list[#list + 1] = a end
    if o.bundle then list[#list + 1] = pin.bundle_asset(version) end
    if o.descriptor then list[#list + 1] = "lw-" .. version .. "-descriptor.json" end
    for _, a in ipairs(list) do
      local body = version .. ":" .. a .. "\n"
      local f = assert(io.open(m .. "/" .. a, "wb")); f:write(body); f:close()
      exp[a] = verify.sha256_hex(body); lines[#lines + 1] = exp[a] .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    do local f = assert(io.open(m .. "/SHA256SUMS", "wb")); f:write(sums); f:close() end
    do local f = assert(io.open(m .. "/SHA256SUMS.sig", "wb")); f:write(sign(sums)); f:close() end
    uv.os_setenv("LOOMWORKS_RELEASE_URL", m)
    return exp
  end
  local function keys(t) local n = 0; for _ in pairs(t or {}) do n = n + 1 end return n end

  -- a self-contained release whose signed sums list no bundle: host hashes only
  local SC = "4.0.0-test"
  ok(pin.is_self_contained(SC), "fixture release is self-contained")
  local exp = stage(SC, { descriptor = true })
  local repo = sb .. "/repo"; git_init(repo)
  local rep, err = bootstrap.install(repo, { version = SC })
  ok(rep ~= nil, "a self-contained release without a bundle is pinned" .. (err and (" — " .. err) or ""))
  local p = pin.read(repo)
  eq(p and p.version, SC, "pin version")
  for _, a in ipairs(HOSTS) do eq(p and p.hashes[a], exp[a], "pin carries " .. a) end
  eq(p and keys(p.hashes), #HOSTS, "pin has the host hashes only (no bundle, no descriptor)")
  local text = slurp(repo .. "/lw.pin") or ""
  ok(not text:find("loomworks-lua-", 1, true), "lw.pin has no bundle line  (" .. text .. ")")
  ok(not text:find("descriptor", 1, true), "lw.pin has no descriptor line")

  -- parse/serialize round-trip without a bundle entry
  local rt = pin.parse(pin.serialize(SC, p and p.hashes or {}))
  eq(rt and rt.version, SC, "round-trip keeps the version")
  eq(rt and keys(rt.hashes), #HOSTS, "round-trip keeps exactly the host hashes")
  eq(pin.serialize(rt.version, rt.hashes), text, "serialize(parse(pin)) is the written pin")

  -- the shared checks (status page + health #4): clean, one informational note
  local res = check.run_checks(repo, { sha256 = verify.sha256_hex })
  eq(#res.missing_hashes, 0, "no missing hash for a self-contained pin without a bundle")
  local sugg, note, okline = 0, nil, nil
  for _, f in ipairs(res.findings) do
    if f.kind == "suggestion" and f.id:find("^pin") then sugg = sugg + 1 end
    if f.id == "pin-no-bundle" then note = f end
    if f.id == "ok" then okline = f end
  end
  eq(sugg, 0, "no actionable pin finding")
  ok(note and note.kind == "info" and note.title:find(pin.SELF_CONTAINED_SINCE, 1, true),
    "informational: hosts before self-contained releases cannot follow it  (" .. tostring(note and note.title) .. ")")
  local st = bootstrap.status(repo, { offline = true })
  local page = table.concat(st.lines, "\n")
  ok(page:find("lw.pin -> lw " .. SC .. "; hashes for " .. #pin.host_assets_for(SC) .. " platforms", 1, true)
    and not page:find("+ bundle", 1, true), "status page: host hashes, no bundle claimed  (" .. page .. ")")
  ok(page:find("cannot follow", 1, true), "status page shows the informational note")

  -- with the bundle still listed (the transition), the pin keeps its entry
  local expb = stage("4.1.0-test", { bundle = true, descriptor = true })
  ok(bootstrap.install(repo, { version = "4.1.0-test" }) ~= nil, "a self-contained release with a bundle is pinned")
  eq(pin.read(repo).hashes[pin.bundle_asset("4.1.0-test")], expb[pin.bundle_asset("4.1.0-test")],
    "the transitional bundle entry is written while the release lists it")
  local resb = check.run_checks(repo, { sha256 = verify.sha256_hex })
  for _, f in ipairs(resb.findings) do
    ok(f.id ~= "pin-no-bundle", "no bundle note when the pin has the entry")
  end

  -- signed sums that do not name the release's descriptor: refused, pin intact
  stage("4.2.0-test", { bundle = true })
  local r2, e2 = bootstrap.install(repo, { version = "4.2.0-test" })
  ok(r2 == nil and tostring(e2):find("lw-4.2.0-test-descriptor.json", 1, true),
    "sums without the descriptor are refused, naming it  (" .. tostring(e2) .. ")")
  eq(pin.read(repo).version, "4.1.0-test", "a refused install leaves the pin intact")

  -- a release before self-contained executables still needs its bundle
  local PRE = "0.1.60"
  ok(not pin.is_self_contained(PRE), "fixture release predates self-contained executables")
  stage(PRE, {})
  local r3, e3 = bootstrap.install(repo, { version = PRE })
  ok(r3 == nil and tostring(e3):find(pin.bundle_asset(PRE), 1, true),
    "a pre-self-contained release without a bundle is refused  (" .. tostring(e3) .. ")")
  -- such a release's signed sums never list a descriptor (it predates §16.41):
  -- its bundle entry, which names the version, binds the list to it (§16.14)
  local expp = stage(PRE, { bundle = true })
  local r4, e4 = bootstrap.install(repo, { version = PRE })
  ok(r4 ~= nil, "a pre-self-contained release with its bundle and no descriptor is pinned" ..
    (e4 and (" — " .. e4) or ""))
  eq(pin.read(repo) and pin.read(repo).hashes[pin.bundle_asset(PRE)], expp[pin.bundle_asset(PRE)],
    "its pin carries the bundle")
  -- plain install in that pinned repository only repairs it (§16.24)
  do local f = assert(io.open(repo .. "/lw.pin", "wb")); f:write(pin.serialize(PRE, {})); f:close() end
  local r5, e5 = bootstrap.install(repo, {})
  ok(r5 ~= nil, "plain install repairs a pin to a pre-self-contained release" .. (e5 and (" — " .. e5) or ""))
  eq(pin.read(repo) and pin.read(repo).version, PRE, "the repair keeps the pinned version")
  eq(pin.read(repo) and pin.read(repo).hashes[pin.bundle_asset(PRE)], expp[pin.bundle_asset(PRE)],
    "the repaired pin carries the bundle")
  -- another old release's genuine list (its own bundle only) is refused for PRE
  stage("0.1.59", { bundle = true })
  local r6, e6 = bootstrap.install(repo, { version = PRE })
  ok(r6 == nil and tostring(e6):find(pin.bundle_asset(PRE), 1, true),
    "another old release's list is refused  (" .. tostring(e6) .. ")")
  eq(pin.read(repo).version, PRE, "the refused install leaves the pin intact")
  -- a pre-self-contained pin without the bundle: actionable (that release needs it)
  local hp = {}
  for _, a in ipairs(HOSTS) do hp[a] = string.rep("a", 64) end
  do local f = assert(io.open(repo .. "/lw.pin", "wb")); f:write(pin.serialize(PRE, hp)); f:close() end
  local resp = check.run_checks(repo, { sha256 = verify.sha256_hex })
  ok(resp.missing_hashes[1] == pin.bundle_asset(PRE), "the bundle is a missing hash for a pre-self-contained pin")

  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  paths.rm_rf(sb)
end

print("boot.bootstrap — repository metadata, launcher generations, reporting, pruning (§16.24)")
do
  local bootstrap = require("boot.bootstrap")
  local launcher = require("boot.launcher")
  local repo_meta = require("boot.repo_meta")
  local pin = require("boot.pin")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end
  local function put(p, bytes)
    paths.mkdirp(p:match("^(.*)/[^/]*$"))
    local f = assert(io.open(p, "wb")); f:write(bytes); f:close()
  end
  local function has(lines, needle)
    for _, l in ipairs(lines or {}) do
      if l:find(needle, 1, true) then return true end
    end
    return false
  end
  local function show(lines) return table.concat(lines or {}, " | ") end

  local sb = root .. "/tests/.tmp-bsmeta"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  -- One flat mirror serving every staged version's hashes.
  local lines = {}
  local function stage(version)
    local assets = pin.host_assets_for(version)
    assets[#assets + 1] = pin.bundle_asset(version)
    -- a release lists its descriptor from self-contained executables on (§16.41)
    if pin.is_self_contained(version) then assets[#assets + 1] = pin.descriptor_asset(version) end
    for _, a in ipairs(assets) do
      local body = version .. ":" .. a .. "\n"
      put(mirror .. "/" .. a, body)
      lines[#lines + 1] = verify.sha256_hex(body) .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", sign(sums))
  end
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local V1, V2 = "1.0.0-test", "1.1.0-test"
  stage(V1)

  -- ---- bootstrap in a git repo (Windows-like: core.filemode=false) ---------
  local repo = sb .. "/repo"; git_init(repo)
  local rep, err = bootstrap.install(repo, { version = V1 })
  ok(rep ~= nil, "bootstrap succeeds" .. (err and (" — " .. err) or ""))
  ok(has(rep, "signature verified"), "bootstrap says the signed hash list was verified  (" .. show(rep) .. ")")
  ok(has(rep, "./lw.sh <cmd>") and has(rep, ".\\lw.cmd <cmd>"),
    "bootstrap output names ./lw.sh and .\\lw.cmd")
  local ga = slurp(repo .. "/.gitattributes") or ""
  ok(ga:find("lw.sh text eol=lf", 1, true) and ga:find("lw.cmd text eol=crlf", 1, true)
    and ga:find("lw.pin text eol=lf", 1, true), "bootstrap writes the three eol rules to .gitattributes")
  local _, stg = git(repo, "ls-files", "--stage", "--", "lw.sh", "lw.cmd", "lw.pin")
  local modes = launcher.parse_ls_stage(stg)
  eq(modes["lw.sh"], "100755", "bootstrap stages lw.sh as executable (index-only exec bit)")
  ok(modes["lw.cmd"] == nil and modes["lw.pin"] == nil, "lw.cmd and lw.pin are NOT staged")
  ok(has(rep, "staged lw.sh as executable"), "the staging is reported")
  local _, attr = git(repo, "check-attr", "text", "eol", "--", "lw.sh", "lw.cmd", "lw.pin")
  local a = launcher.parse_check_attr(attr)
  ok(launcher.attrs_ok("lw.sh", a["lw.sh"]) and launcher.attrs_ok("lw.cmd", a["lw.cmd"])
    and launcher.attrs_ok("lw.pin", a["lw.pin"]), "git sees the effective eol attributes")

  -- a re-run appends nothing (idempotent) and reports no metadata change
  local ga_before, gi_before = slurp(repo .. "/.gitattributes"), slurp(repo .. "/.gitignore")
  local rep2 = bootstrap.install(repo, { version = V1 })
  eq(slurp(repo .. "/.gitattributes"), ga_before, "re-bootstrap leaves .gitattributes alone")
  eq(slurp(repo .. "/.gitignore"), gi_before, "re-bootstrap leaves .gitignore alone")
  ok(rep2 and has(rep2, "lw.pin already at " .. V1) and not has(rep2, "wrote lw.sh"),
    "re-bootstrap reports nothing rewritten  (" .. show(rep2) .. ")")

  -- ---- update: change-only reporting ---------------------------------------
  local noop = bootstrap.install(repo, { version = V1 })
  ok(noop and #noop == 1 and noop[1]:find("already at " .. V1 .. " - no changes", 1, true)
    and noop[1]:find("signature verified", 1, true),
    "a no-op update says 'already at X - no changes' and nothing else  (" .. show(noop) .. ")")
  stage(V2)
  local up = bootstrap.install(repo, { version = V2 })
  ok(up and up[1] == "lw.pin: " .. V1 .. " -> " .. V2 ..
    "; hashes from the signed SHA256SUMS, signature verified",
    "a moved pin reports old -> new + signature verified  (" .. show(up) .. ")")
  ok(not has(up, "refreshed") and not has(up, "wrote lw"),
    "unchanged launchers are not reported as refreshed")
  ok(up and up[1]:match("^[%w%p ]+$") ~= nil, "update output is ASCII")
  -- No nested parentheses in any report line (beta.1 had "(... (signature verified))").
  for _, l in ipairs(up or {}) do
    ok(not l:find("%([^)]*%("), "no nested parentheses: " .. l)
  end
  -- A pin moved up names the release-notes command (spec §16.24, §16.37).
  eq(up and up[2], "what's new: lw release-notes --since " .. V1,
    "a moved-up pin points at the release notes for the range")
  -- A run that keeps the pin but changes something else (here: a launcher
  -- rewritten) says "kept at", distinct from the no-op's "already at".
  put(repo .. "/lw.sh", (launcher.render("sh"):gsub("\n", "\r\n")))
  local same = bootstrap.install(repo, { version = V2 })
  ok(same and same[1] == "lw.pin kept at " .. V2 .. "; hashes from the signed SHA256SUMS, signature verified",
    "pin unchanged + other changes: 'kept at'  (" .. show(same) .. ")")
  local hint = bootstrap.install(repo, { version = V1, self_version = "1.0.0-test" })
  ok(hint and not has(hint, "once more"), "no older-host hint when the host is the target")
  local hint2 = bootstrap.install(repo, { version = V2, self_version = "1.0.0-test" })
  ok(hint2 and has(hint2, "once more to take " .. V2),
    "an older host moving the pin says to run the update once more  (" .. show(hint2) .. ")")
  bootstrap.install(repo, { version = V2 })

  -- ---- launcher generations -------------------------------------------------
  -- a known earlier generation is refreshed and says which one it was
  local old_cmd = "@echo off\r\nrem an old launcher\r\n"
  launcher.GENERATIONS.cmd[verify.sha256_hex(launcher.normalize(old_cmd))] =
    { gen = 0, releases = "9.9-test", defects = { { severity = "breaks", text = "x" } } }
  put(repo .. "/lw.cmd", old_cmd)
  local r1 = bootstrap.install(repo, { version = V2 })
  ok(has(r1, "refreshed lw.cmd: replaced the launcher written by lw 9.9-test"),
    "a known generation is refreshed  (" .. show(r1) .. ")")
  eq(slurp(repo .. "/lw.cmd"), launcher.render("cmd"), "lw.cmd rewritten to the current template")
  ok(not has(r1, "lw.cmd is replaced while it runs"), "not run through lw.cmd: no replaced-while-running note")
  -- replacing the lw.cmd that ran this (§16.22 *Rewritten while it runs*):
  -- a known generation resumes in the new template's landing zone, so no
  -- note; unknown content replaced under --force may print an error, and the
  -- report's last line says so
  put(repo .. "/lw.cmd", old_cmd)
  local rk = bootstrap.install(repo, { version = V2, invoked = "lw.cmd" })
  ok(has(rk, "refreshed lw.cmd") and not has(rk, "lw.cmd is replaced while it runs"),
    "a known generation replaced while it runs: no note  (" .. show(rk) .. ")")
  put(repo .. "/lw.cmd", "@echo off\r\nrem my own lw.cmd\r\n")
  local rc = bootstrap.install(repo, { version = V2, invoked = "lw.cmd", force = true })
  eq(rc and rc[#rc], bootstrap.CMD_REPLACED_RUNNING_LINE,
    "replacing a running unknown lw.cmd ends with the note  (" .. show(rc) .. ")")
  ok(bootstrap.CMD_REPLACED_RUNNING_LINE:find("cmd may print an error after this - the files are correct", 1, true),
    "the note's wording")
  put(repo .. "/lw.cmd", (launcher.render("cmd"):gsub("\r\n", "\n")))
  local reol = bootstrap.install(repo, { version = V2, invoked = "lw.cmd" })
  ok(has(reol, "rewrote lw.cmd with CRLF") and not has(reol, "lw.cmd is replaced while it runs"),
    "the current template is safe to rewrite: no note  (" .. show(reol) .. ")")
  ok(bootstrap.cmd_rewrite_unsafe("replaced", nil) and bootstrap.cmd_rewrite_unsafe("refreshed", nil)
    and not bootstrap.cmd_rewrite_unsafe("refreshed", { gen = 1 })
    and not bootstrap.cmd_rewrite_unsafe("refreshed", { gen = 10 })
    and not bootstrap.cmd_rewrite_unsafe("eol", nil) and not bootstrap.cmd_rewrite_unsafe("written", nil),
    "cmd_rewrite_unsafe: unknown content only")
  -- content that is no known generation is kept unless --force
  put(repo .. "/lw.sh", "#!/bin/sh\necho my own launcher\n")
  local r2 = bootstrap.install(repo, { version = V2 })
  ok(has(r2, "kept lw.sh") and has(r2, "--force"), "an unknown lw.sh is kept, naming --force  (" .. show(r2) .. ")")
  eq(slurp(repo .. "/lw.sh"), "#!/bin/sh\necho my own launcher\n", "the hand-edited lw.sh is untouched")
  local r3 = bootstrap.install(repo, { version = V2, force = true })
  ok(has(r3, "replaced lw.sh (--force)"), "--force replaces it")
  eq(slurp(repo .. "/lw.sh"), launcher.render("sh"), "lw.sh is the current template again")
  -- the current template with CRLF endings is rewritten with LF
  put(repo .. "/lw.sh", (launcher.render("sh"):gsub("\n", "\r\n")))
  local r4 = bootstrap.install(repo, { version = V2 })
  ok(has(r4, "rewrote lw.sh with LF line endings"), "a CRLF lw.sh is rewritten with LF  (" .. show(r4) .. ")")
  ok(not (slurp(repo .. "/lw.sh") or ""):find("\r", 1, true), "lw.sh is LF again")
  -- an lw.pin checked out with CR LF (lw.sh's sed would read `version = x\r`)
  put(repo .. "/lw.pin", (slurp(repo .. "/lw.pin"):gsub("\n", "\r\n")))
  local r5 = bootstrap.install(repo, { version = V2 })
  ok(has(r5, "rewrote lw.pin with LF line endings") and not has(r5, "hashes updated"),
    "a CRLF lw.pin is rewritten with LF  (" .. show(r5) .. ")")
  ok(not (slurp(repo .. "/lw.pin") or ""):find("\r", 1, true), "lw.pin is LF again")
  -- classify
  eq(launcher.classify("sh", launcher.LW_SH, verify.sha256_hex).status, "current", "classify: current")
  local c1 = launcher.classify("cmd", "x", verify.sha256_hex)
  eq(c1.status, "unknown", "classify: unknown content")

  -- ---- exec bit on a TRACKED lw.sh committed without it ---------------------
  do
    local r = sb .. "/tracked"; git_init(r)
    put(r .. "/lw.sh", launcher.render("sh"))
    git(r, "add", "--", "lw.sh"); git(r, "commit", "-q", "-m", "x")
    local _, s0 = git(r, "ls-files", "--stage", "--", "lw.sh")
    eq(launcher.parse_ls_stage(s0)["lw.sh"], "100644", "(setup) lw.sh committed as 100644")
    local rr = bootstrap.install(r, { version = V2 })
    local _, s1 = git(r, "ls-files", "--stage", "--", "lw.sh")
    eq(launcher.parse_ls_stage(s1)["lw.sh"], "100755", "bootstrap sets +x on a tracked 100644 lw.sh")
    ok(has(rr, "set lw.sh executable in the git index"), "and reports it  (" .. show(rr) .. ")")
  end

  -- ---- .gitignore coverage: committed rules count, personal ones do not -----
  do
    local r = sb .. "/ign1"; git_init(r)
    put(r .. "/.gitignore", "/.nvim/**\n")
    bootstrap.install(r, { version = V2 })
    bootstrap.ensure_gitignore(r, "0.1.43")
    eq(slurp(r .. "/.gitignore"), "/.nvim/**\n",
      "a committed rule already ignoring .nvim/ (any form git accepts) -> nothing appended")

    local r2 = sb .. "/ign2"; git_init(r2)
    put(r2 .. "/.git/info/exclude", ".nvim/\n")
    local excl = sb .. "/personal-excludes"; put(excl, ".nvim/\n")
    git(r2, "config", "core.excludesFile", excl)
    bootstrap.install(r2, { version = V2 })
    local st2 = bootstrap.ensure_gitignore(r2, "0.1.43")
    ok((slurp(r2 .. "/.gitignore") or ""):find(".nvim/cache/", 1, true) ~= nil,
      "an ignore rule only in info/exclude or core.excludesFile does not count -> appended")
    eq(st2, "added", "the append is reported")

    local r3 = sb .. "/ign3"; git_init(r3)
    put(r3 .. "/.gitattributes", "*.sh text eol=lf\n*.cmd text eol=crlf\n*.pin text eol=lf\n")
    local rr3 = bootstrap.install(r3, { version = V2 })
    eq(slurp(r3 .. "/.gitattributes"), "*.sh text eol=lf\n*.cmd text eol=crlf\n*.pin text eol=lf\n",
      "equivalent pattern rules satisfy the attributes check -> nothing appended")
    ok(not has(rr3, "line-ending rules"), "nothing reported for attributes  (" .. show(rr3) .. ")")
  end

  -- ---- appends match the file's line endings; no duplicate header (beta.1) ---
  do
    local function bare_lf(s) return (s:gsub("\r\n", "")):find("\n", 1, true) ~= nil end
    -- core.autocrlf=true checkout: .gitattributes is CRLF in the working copy
    -- and already has the repo's own comment + two of the three rules.
    local r = sb .. "/crlf"; git_init(r); git(r, "config", "core.autocrlf", "true")
    local ga0 = "# launchers need fixed line endings\r\nlw.sh text eol=lf\r\nlw.cmd text eol=crlf\r\n" ..
      "\r\n# other\r\n*.png binary\r\n"
    put(r .. "/.gitattributes", ga0)
    put(r .. "/.gitignore", "build/\r\n")
    local rr = bootstrap.install(r, { version = V2 })
    local ga = slurp(r .. "/.gitattributes") or ""
    ok(not bare_lf(ga), "a CRLF .gitattributes stays CRLF (no mixed endings)  (" .. ga:gsub("\r", "\\r"):gsub("\n", "\\n") .. ")")
    eq(ga, "# launchers need fixed line endings\r\nlw.sh text eol=lf\r\nlw.cmd text eol=crlf\r\n" ..
      "lw.pin text eol=lf\r\n\r\n# other\r\n*.png binary\r\n",
      "the missing rule goes right after the last launcher rule, with no second header")
    ok(has(rr, "lw.pin to .gitattributes"), "the added rule is reported  (" .. show(rr) .. ")")
    bootstrap.ensure_gitignore(r, "0.1.43")
    local gi = slurp(r .. "/.gitignore") or ""
    ok(not bare_lf(gi) and gi:find(".nvim/cache/\r\n", 1, true) ~= nil,
      "a CRLF .gitignore gets a CRLF append  (" .. gi:gsub("\r", "\\r"):gsub("\n", "\\n") .. ")")

    -- A NEW file follows what git would check out: CRLF under autocrlf=true …
    local r2 = sb .. "/crlf-new"; git_init(r2); git(r2, "config", "core.autocrlf", "true")
    bootstrap.install(r2, { version = V2 })
    local ga2 = slurp(r2 .. "/.gitattributes") or ""
    ok(ga2:find("lw.sh text eol=lf\r\n", 1, true) and not bare_lf(ga2),
      "a new .gitattributes is CRLF when git checks text out as CRLF")
    ok(select(2, ga2:gsub("# loomworks:", "")) == 1, "a new file gets exactly one header")
    bootstrap.ensure_gitignore(r2, "0.1.43")
    local gi2 = slurp(r2 .. "/.gitignore") or ""
    ok(gi2 ~= "" and not bare_lf(gi2), "a new .gitignore is CRLF too")
    -- … and LF otherwise.
    local r3 = sb .. "/lf-new"; git_init(r3)
    bootstrap.install(r3, { version = V2 })
    local ga3 = slurp(r3 .. "/.gitattributes") or ""
    ok(ga3 ~= "" and not ga3:find("\r", 1, true), "a new .gitattributes is LF when git keeps LF")
    -- An LF file with none of the rules gets the header + all three, LF.
    local r4 = sb .. "/lf-none"; git_init(r4); git(r4, "config", "core.autocrlf", "true")
    put(r4 .. "/.gitattributes", "*.png binary\n")
    bootstrap.install(r4, { version = V2 })
    eq(slurp(r4 .. "/.gitattributes"), "*.png binary\n\n# loomworks: repo-local launcher line endings\n" ..
      "lw.sh text eol=lf\nlw.cmd text eol=crlf\nlw.pin text eol=lf\n",
      "an LF file stays LF even under autocrlf; the first rules bring the header")
  end

  -- ---- no git: textual fallbacks, no staging --------------------------------
  do
    local saved = repo_meta._git
    repo_meta._git = function() return nil, "git not found" end
    local r = sb .. "/nogit"; paths.mkdirp(r)
    put(r .. "/.gitignore", ".nvim/\n")
    local rr, e = bootstrap.install(r, { version = V2 })
    repo_meta._git = saved
    ok(rr ~= nil, "bootstrap works without git" .. (e and (" — " .. e) or ""))
    eq(slurp(r .. "/.gitignore"), ".nvim/\n", "without git, a `.nvim/` line covers the cache -> nothing appended")
    ok((slurp(r .. "/.gitattributes") or ""):find("lw.cmd text eol=crlf", 1, true) ~= nil,
      "without git, the attribute rules are still written")
    ok(not has(rr, "staged"), "without git, nothing is staged")
  end

  -- ---- pruning the launcher cache --------------------------------------------
  do
    local cache = repo .. "/.lw/cache"
    -- `.nvim/cache` (older launchers) is never pruned
    local legacy_old = repo .. "/.nvim/cache/lw-" .. V1 .. "-lw-linux-x86_64"
    put(legacy_old, "legacy")
    local old = cache .. "/lw-" .. V1 .. "-lw-linux-x86_64"
    local old_win = cache .. "/lw-0.9.0-lw-windows-x86_64.exe"
    local keep = cache .. "/lw-" .. V2 .. "-lw-linux-x86_64"
    local running = cache .. "/lw-0.8.0-lw-macos-arm64"
    -- the platforms first published in 0.2.0-beta.5 follow the same exact-name rule
    local old_arm = cache .. "/lw-0.9.1-lw-linux-arm64"
    local old_mx = cache .. "/lw-0.9.2-lw-macos-x86_64"
    local keep_arm = cache .. "/lw-" .. V2 .. "-lw-linux-arm64"
    put(old, "old"); put(old_win, "oldw"); put(keep, "keep"); put(running, "run")
    put(old_arm, "olda"); put(old_mx, "oldm"); put(keep_arm, "keepa")
    put(cache .. "/lw-0.7.1-lw-linux-arm64.dl.1", "p")      -- partial download
    put(cache .. "/lw-0.7.2-lw-linux-arm6", "t")             -- truncated asset
    put(cache .. "/lw-0.7.3-lw-macos-x86_64x", "x")          -- asset with a tail
    put(cache .. "/lw.marker", "m")
    put(cache .. "/lw-0.7.0-lw-bogus-asset", "b")           -- unknown asset
    put(cache .. "/lw-0.6.0-lw-linux-x86_64.dl.123", "p")    -- partial download
    paths.mkdirp(cache .. "/lw-0.5.0-lw-linux-x86_64")       -- a directory
    put(cache .. "/lw-0.5.0-lw-linux-x86_64/inner", "i")
    local outside = sb .. "/outside-lw-0.4.0-lw-linux-x86_64"; put(outside, "o")
    local rr = bootstrap.install(repo, { version = V2, running_exe = running })
    ok(uv.fs_stat(legacy_old) ~= nil, "nothing under .nvim/cache is removed")
    ok(has(rr, "removed old pinned lw " .. V1 .. " (lw-" .. V1 .. "-lw-linux-x86_64, 0.0 MB) from .lw/cache")
      and has(rr, "removed old pinned lw 0.9.0 (lw-0.9.0-lw-windows-x86_64.exe"),
      "prune names each binary it removed  (" .. show(rr) .. ")")
    ok(not uv.fs_stat(old) and not uv.fs_stat(old_win), "older cached binaries removed")
    ok(not uv.fs_stat(old_arm) and not uv.fs_stat(old_mx), "older linux-arm64 / macos-x86_64 binaries removed")
    ok(uv.fs_stat(keep_arm) ~= nil, "the pinned version's linux-arm64 binary is kept")
    ok(uv.fs_stat(cache .. "/lw-0.7.1-lw-linux-arm64.dl.1") and uv.fs_stat(cache .. "/lw-0.7.2-lw-linux-arm6")
      and uv.fs_stat(cache .. "/lw-0.7.3-lw-macos-x86_64x"), "near-miss new-platform names are kept")
    ok(uv.fs_stat(keep) ~= nil, "the pinned version's binary is kept")
    ok(uv.fs_stat(running) ~= nil, "the running executable is never pruned")
    ok(uv.fs_stat(cache .. "/lw.marker") and uv.fs_stat(cache .. "/lw-0.7.0-lw-bogus-asset")
      and uv.fs_stat(cache .. "/lw-0.6.0-lw-linux-x86_64.dl.123")
      and uv.fs_stat(cache .. "/lw-0.5.0-lw-linux-x86_64/inner") and uv.fs_stat(outside),
      "only exact cached-binary names that are regular files are candidates")
    -- a no-op update still prunes (a binary busy last time is collected later)
    put(old, "old")
    local rn = bootstrap.install(repo, { version = V2, running_exe = running })
    ok(not uv.fs_stat(old) and has(rn, "removed old pinned lw " .. V1),
      "a no-op update prunes too  (" .. show(rn) .. ")")

    -- a cache dir that is a link/junction out of the repo is never pruned
    local r = sb .. "/linked"; paths.mkdirp(r .. "/.lw")
    local target = sb .. "/elsewhere"; put(target .. "/lw-0.1.0-lw-linux-x86_64", "t")
    local okl = uv.fs_symlink(target, r .. "/.lw/cache", { junction = true, dir = true })
    if okl then
      local n = repo_meta.prune_cache(r, V2, nil)
      eq(n, 0, "prune refuses a linked cache dir")
      ok(uv.fs_stat(target .. "/lw-0.1.0-lw-linux-x86_64") ~= nil, "nothing outside the repo removed")
    else
      ok(true, "(symlink/junction not creatable here; linked-cache check skipped)")
    end
    eq(repo_meta.prune_cache(nil, V2), 0, "prune with a nil root does nothing")
    eq(repo_meta.prune_cache(sb .. "/does-not-exist", V2), 0, "prune without a cache dir does nothing")
  end

  -- cached_binary_version (the name rule)
  local assets = {}
  for _, a2 in pairs(pin.HOST_ASSETS) do assets[#assets + 1] = a2 end
  eq(launcher.cached_binary_version("lw-0.1.33-beta.3-lw-linux-x86_64", assets, pin.valid_version),
    "0.1.33-beta.3", "cached name with a pre-release version")
  eq(launcher.cached_binary_version("lw-..-lw-linux-x86_64", assets, pin.valid_version), nil,
    "an unsafe version in a cached name is not a candidate")
  eq(launcher.cached_binary_version("lw-1.0.0-lw-linux-x86_64.dl.9", assets, pin.valid_version), nil,
    "a partial download is not a candidate")
  eq(launcher.cached_binary_version("lw-0.2.0-beta.5-lw-linux-arm64", assets, pin.valid_version),
    "0.2.0-beta.5", "cached linux-arm64 name")
  eq(launcher.cached_binary_version("lw-0.2.0-lw-macos-x86_64", assets, pin.valid_version),
    "0.2.0", "cached macos-x86_64 name")
  for _, n in ipairs({ "lw-0.2.0-lw-linux-arm64x", "lw-0.2.0-lw-linux-arm6", "lw-0.2.0-lw-macos-x86_64.exe",
      "lw-0.2.0-linux-arm64", "lw-lw-linux-arm64", "lw-0.2.0-lw-linux-arm64.dl.1" }) do
    eq(launcher.cached_binary_version(n, assets, pin.valid_version), nil, "near miss " .. n .. " is not a candidate")
  end
  -- no asset is the tail of another's `-<asset>`, so a cached name parses one way only
  for _, a1 in ipairs(assets) do
    for _, a2 in ipairs(assets) do
      if a1 ~= a2 then ok(("-" .. a1):sub(-#a2 - 1) ~= "-" .. a2, "asset " .. a2 .. " is not a tail of " .. a1) end
    end
  end

  paths.rm_rf(sb)
end

print("boot.bootstrap — install converge, version selection, --pin-only, status page, aliases (§16.24)")
do
  local bootstrap = require("boot.bootstrap")
  local launcher = require("boot.launcher")
  local check = require("boot.launcher_check")
  local pin = require("boot.pin")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end
  local function put(p, bytes)
    paths.mkdirp(p:match("^(.*)/[^/]*$"))
    local f = assert(io.open(p, "wb")); f:write(bytes); f:close()
  end
  local function has(lines, needle)
    for _, l in ipairs(lines or {}) do
      if l:find(needle, 1, true) then return true end
    end
    return false
  end
  local function show(lines) return table.concat(lines or {}, " | ") end

  local sb = root .. "/tests/.tmp-bscmds"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  local lines = {}
  local function stage(version)
    local assets = pin.host_assets_for(version)
    assets[#assets + 1] = pin.bundle_asset(version)
    -- a release lists its descriptor from self-contained executables on (§16.41)
    if pin.is_self_contained(version) then assets[#assets + 1] = pin.descriptor_asset(version) end
    for _, a in ipairs(assets) do
      local body = version .. ":" .. a .. "\n"
      put(mirror .. "/" .. a, body)
      lines[#lines + 1] = verify.sha256_hex(body) .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", sign(sums))
  end
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local V1, V2, V3 = "2.0.0-test", "2.1.0-test", "2.2.0-beta.1"
  stage(V1); stage(V2); stage(V3)
  local function newest_is(v, seen)
    return function(o) if seen then seen[#seen + 1] = o end return v end
  end

  -- ---- BUG: plain `lw bootstrap` re-pinned to the running host's version ------
  do
    local r = sb .. "/keep"; git_init(r)
    ok(bootstrap.install(r, { version = V1 }) ~= nil, "(setup) pinned at " .. V1)
    local rep = bootstrap.install(r, { host_version = V2 })
    eq(pin.read(r).version, V1, "plain install in a pinned repo keeps the pin (a newer host never bumps it)")
    ok(rep and rep[1]:find("lw.pin already at " .. V1, 1, true), "and says so  (" .. show(rep) .. ")")
    -- --version is the explicit way
    bootstrap.install(r, { version = V2 })
    eq(pin.read(r).version, V2, "--version moves the pin")
  end

  -- ---- BUG: `lw update` read only the stable base, ignoring the channel -------
  do
    local r = sb .. "/latest"; git_init(r)
    bootstrap.install(r, { version = V1 })
    local seen = {}
    local rep, err = bootstrap.install(r, { latest = true, channel = "unstable",
      resolve_newest = newest_is(V3, seen) })
    ok(rep ~= nil, "--latest succeeds" .. (err and (" - " .. err) or ""))
    eq(seen[1] and seen[1].channel, "unstable", "--latest resolves the newest release on the requested channel")
    eq(pin.read(r).version, V3, "--latest pins the channel's newest")
    -- the channel setting / environment is honoured too (no --channel)
    uv.os_setenv("LOOMWORKS_CHANNEL", "unstable")
    local seen2 = {}
    bootstrap.install(r, { latest = true, resolve_newest = newest_is(V3, seen2) })
    uv.os_unsetenv("LOOMWORKS_CHANNEL")
    eq(seen2[1] and seen2[1].channel, "unstable", "--latest follows LOOMWORKS_CHANNEL")
    -- never backwards: the pin (a pre-release newer than stable) is kept
    local back = bootstrap.install(r, { latest = true, channel = "stable", resolve_newest = newest_is(V2) })
    eq(pin.read(r).version, V3, "--latest never moves the pin backwards")
    ok(has(back, "is newer than the newest stable release " .. V2) and has(back, "--version"),
      "and names --version for a deliberate downgrade  (" .. show(back) .. ")")
    local e1 = select(2, bootstrap.install(r, { latest = true, channel = "nightly" }))
    ok(e1 and e1:find("nightly", 1, true), "an unknown channel is an error  (" .. tostring(e1) .. ")")
  end

  -- ---- version selection without a pin ---------------------------------------
  do
    local r = sb .. "/fresh"; git_init(r)
    local _, e = bootstrap.install(r, {})
    ok(e and e:find("--version", 1, true) and e:find("--latest", 1, true),
      "a dev build with no pin refuses, naming --version and --latest  (" .. tostring(e) .. ")")
    ok(not uv.fs_stat(r .. "/lw.pin"), "and writes nothing")
    local rep = bootstrap.install(r, { host_version = V1 })
    eq(pin.read(r).version, V1, "no pin: the running host's release version")
    ok(has(rep, "wrote lw.pin: version " .. V1) and has(rep, "Check it any time with `lw bootstrap`"),
      "first install closes with how to run + check  (" .. show(rep) .. ")")
    local again = bootstrap.install(r, { host_version = V1 })
    ok(again and #again == 1 and again[1]:find("- no changes", 1, true), "a second run changes nothing")
  end

  -- ---- converge from a broken state -------------------------------------------
  do
    local r = sb .. "/broken"; git_init(r)
    bootstrap.install(r, { version = V1 })
    -- drop a hash, delete lw.cmd, strip the attributes
    local t = slurp(r .. "/lw.pin"):gsub("[^\n]*lw%-macos%-arm64[^\n]*\n", "")
    put(r .. "/lw.pin", t)
    os.remove(r .. "/lw.cmd")
    put(r .. "/.gitattributes", "")
    local rep = bootstrap.install(r, {})
    eq(pin.read(r).version, V1, "repair keeps the version")
    ok(pin.read(r).hashes["lw-macos-arm64"] ~= nil, "the missing hash is restored")
    ok(uv.fs_stat(r .. "/lw.cmd") ~= nil, "the missing launcher is written")
    ok((slurp(r .. "/.gitattributes") or ""):find("lw.cmd text eol=crlf", 1, true), "the rules are back")
    ok(has(rep, "lw.pin: " .. V1 .. " hashes updated") and has(rep, "wrote lw.cmd"),
      "and reports it  (" .. show(rep) .. ")")
  end

  -- ---- --pin-only ---------------------------------------------------------------
  do
    local r = sb .. "/pinonly"; git_init(r)
    local rep = bootstrap.install(r, { version = V1, pin_only = true })
    ok(uv.fs_stat(r .. "/lw.pin") and not uv.fs_stat(r .. "/lw.sh") and not uv.fs_stat(r .. "/lw.cmd"),
      "--pin-only writes lw.pin and no launcher")
    eq(slurp(r .. "/.gitattributes"), "# loomworks: repo-local launcher line endings\nlw.pin text eol=lf\n",
      "--pin-only adds only lw.pin's attribute rule")
    ok(not uv.fs_stat(r .. "/.gitignore"), "--pin-only adds no ignore rule")
    local _, stg = git(r, "ls-files", "--stage")
    eq(stg, "", "--pin-only stages nothing")
    ok(has(rep, "globally installed lw runs the pinned release"), "and explains how a pin-only repo runs  (" .. show(rep) .. ")")
    -- the checks treat the absent launchers as intended
    local res = check.run_checks(r, { git = function(c, a) return require("boot.repo_meta")._git(c, a) end,
      sha256 = verify.sha256_hex })
    eq(res.mode, "pin-only", "mode inferred: pin-only")
    local titles = {}
    for _, f in ipairs(res.findings) do titles[#titles + 1] = f.kind .. "|" .. f.title end
    ok(not table.concat(titles, "\n"):find("missing", 1, true), "no 'missing launcher' finding  (" .. table.concat(titles, "; ") .. ")")
    -- a finding in pin-only mode is fixed with --pin-only
    put(r .. "/.gitattributes", "")
    local res2 = check.run_checks(r, { git = function(c, a) return require("boot.repo_meta")._git(c, a) end,
      sha256 = verify.sha256_hex })
    local attr
    for _, f in ipairs(res2.findings) do if f.id == "attributes" then attr = f end end
    ok(attr and attr.title:find("lw.pin", 1, true) and not attr.title:find("lw.sh", 1, true)
      and attr.remedy:find("bootstrap install --pin-only", 1, true),
      "a pin-scoped finding's fix is install --pin-only  (" .. tostring(attr and attr.remedy) .. ")")
    -- existing launchers are neither refreshed nor deleted by --pin-only
    put(r .. "/lw.sh", "#!/bin/sh\necho mine\n")
    local rep2 = bootstrap.install(r, { version = V2, pin_only = true })
    eq(slurp(r .. "/lw.sh"), "#!/bin/sh\necho mine\n", "--pin-only leaves an existing launcher alone")
    ok(has(rep2, "kept lw.sh as it is (--pin-only)"), "and says so  (" .. show(rep2) .. ")")
    eq(pin.read(r).version, V2, "--pin-only still moves the pin with --version")
    -- a later plain install adds the launchers, keeping the pin
    os.remove(r .. "/lw.sh")
    local rep3 = bootstrap.install(r, {})
    ok(uv.fs_stat(r .. "/lw.sh") and uv.fs_stat(r .. "/lw.cmd"), "plain install adds the launchers")
    eq(pin.read(r).version, V2, "keeping the pin")
    ok(has(rep3, "wrote lw.sh") and has(rep3, "./lw.sh <cmd>"), "reports the new launchers  (" .. show(rep3) .. ")")
  end

  -- ---- argument grammar ----------------------------------------------------------
  do
    local P = pin.parse_bootstrap_args
    local o = P({ "bootstrap" }, "bootstrap")
    ok(o and o.sub == nil, "plain `lw bootstrap` is the status page")
    o = P({ "--no-input", "bootstrap", "--json", "--check" }, "bootstrap")
    ok(o and o.json and o.check and o.sub == nil, "status page flags (global flags tolerated)")
    o = P({ "--color=always", "bootstrap", "--no-color" }, "bootstrap")
    ok(o and o.sub == nil, "--color=<when> / --no-color are global flags, tolerated")
    local _, ec = P({ "bootstrap", "--color" }, "bootstrap")
    ok(ec and ec:find("unknown option '--color'", 1, true),
      "a bare --color is a usage error, as everywhere else  (" .. tostring(ec) .. ")")
    _, ec = P({ "--color=bogus", "bootstrap" }, "bootstrap")
    ok(ec and ec:find("invalid value 'bogus' for --color", 1, true),
      "--color=<bad> is a usage error, as everywhere else  (" .. tostring(ec) .. ")")
    local _, e = P({ "bootstrap", "--version", "0.1.36" }, "bootstrap")
    ok(e and e:find("`lw bootstrap install --version 0.1.36`", 1, true),
      "old `lw bootstrap --version X` is a usage error naming install  (" .. tostring(e) .. ")")
    _, e = P({ "bootstrap", "--force" }, "bootstrap")
    ok(e and e:find("bootstrap install --force", 1, true), "old `lw bootstrap --force` too")
    o = P({ "bootstrap", "install", "--version=1.2.3", "--pin-only", "--force" }, "bootstrap")
    ok(o and o.sub == "install" and o.version == "1.2.3" and o.pin_only and o.force, "install flags (--version=X form)")
    o = P({ "bootstrap", "upgrade", "--channel", "unstable" }, "bootstrap")
    ok(o and o.sub == "upgrade" and o.latest and o.channel == "unstable", "upgrade = install --latest (+ --channel)")
    _, e = P({ "bootstrap", "install", "--version", "1", "--latest" }, "bootstrap")
    ok(e ~= nil, "--version with --latest is a usage error")
    _, e = P({ "bootstrap", "install", "--channel", "unstable" }, "bootstrap")
    ok(e ~= nil, "--channel without --latest is a usage error")
    _, e = P({ "bootstrap", "frobnicate" }, "bootstrap")
    ok(e and e:find("install, upgrade", 1, true), "an unknown sub-command is a usage error")
    _, e = P({ "bootstrap", "install", "--json" }, "bootstrap")
    ok(e ~= nil, "--json belongs to the status page")
  end

  -- ---- status page ------------------------------------------------------------------
  do
    local json = require("boot.json")
    -- no pin
    local r = sb .. "/st-none"; git_init(r)
    local st = bootstrap.status(r, { host_version = V1, resolve_newest = newest_is(V2) })
    local text = table.concat(st.lines, "\n")
    eq(st.exit, 0, "status page exits 0 without a pin")
    ok(text:find("(no lw.pin)", 1, true) and text:find("What you can do:\n  lw bootstrap install ", 1, true)
      and text:find("pin this repo to lw " .. V1, 1, true),
      "no pin: leads with `lw bootstrap install`  (" .. text .. ")")
    ok(text:find("only reports now", 1, true), "no pin: the migration note")
    ok(text:match("^[%w%p%s]*$") ~= nil, "status page is ASCII")
    eq(bootstrap.status(r, { check = true, offline = true }).exit, 1, "--check exits 1 without a pin")
    ok(uv.fs_stat(r .. "/lw.pin") == nil, "the status page writes nothing")
    -- a subdirectory of the repository says it is not the root
    paths.mkdirp(r .. "/sub")
    local sub = table.concat(bootstrap.status(r .. "/sub", { offline = true }).lines, "\n")
    ok(sub:find("not the repository root", 1, true), "a subdirectory is flagged  (" .. sub .. ")")
    local subrep = bootstrap.install(r .. "/sub", { version = V1, pin_only = true })
    ok(has(subrep, "is not the repository root"), "an install there says so too  (" .. show(subrep) .. ")")
    os.remove(r .. "/sub/lw.pin"); os.remove(r .. "/sub/.gitattributes")

    -- pinned, healthy, a newer release on the channel
    local h = sb .. "/st-ok"; git_init(h)
    bootstrap.install(h, { version = V1 })
    git(h, "add", "-A"); git(h, "commit", "-q", "-m", "x")
    local st2 = bootstrap.status(h, { invoked = "launcher", self_version = V1, resolve_newest = newest_is(V2) })
    local t2 = table.concat(st2.lines, "\n")
    ok(t2:find(V2 .. " is available on the stable channel", 1, true), "newer release named  (" .. t2 .. ")")
    ok(t2:find("pinned; lw.sh / lw.cmd current", 1, true), "healthy: the shared affirmation")
    ok(t2:find("./lw.sh bootstrap upgrade", 1, true) and t2:find("once more to take " .. V2, 1, true),
      "the invoked (launcher) form + the run-it-once-more hint")
    ok(not t2:find("only reports now", 1, true), "no migration note when pinned")
    -- a pin from before 0.2.0-beta.7 is offered the move to 0.2 and .lw/,
    -- even when its channel has nothing newer (§16.24 status page)
    do
      local L = sb .. "/st-legacy"; git_init(L)
      stage("0.1.43")
      local V02 = "0.2.5-test"; stage(V02)
      ok(bootstrap.install(L, { version = "0.1.43" }) ~= nil, "(setup) pinned at 0.1.43")
      git(L, "add", "-A"); git(L, "commit", "-q", "-m", "x")
      local tl = table.concat(bootstrap.status(L, { self_version = V2, resolve_newest = newest_is("0.1.43") }).lines, "\n")
      ok(tl:find("lw bootstrap upgrade --channel unstable", 1, true)
        and tl:find("moves this repo to lw 0.2 and its state to .lw/", 1, true),
        "legacy pin, stable has nothing newer: upgrade on unstable offered  (" .. tl .. ")")
      local tu = table.concat(bootstrap.status(L, { self_version = V2, channel = "unstable",
        resolve_newest = newest_is("0.1.43") }).lines, "\n")
      ok(tu:find("lw bootstrap upgrade  ", 1, true) and tu:find("moves this repo to lw 0.2", 1, true),
        "on the unstable channel: plain upgrade  (" .. tu .. ")")
      local tn = table.concat(bootstrap.status(L, { self_version = V2, resolve_newest = newest_is(V02) }).lines, "\n")
      local _, n = tn:gsub("moves this repo to lw 0%.2", "")
      ok(tn:find("move the pin to " .. V02 .. "; moves this repo to lw 0.2", 1, true) and n == 1,
        "a newer 0.2 release: the upgrade action carries the reason, once  (" .. tn .. ")")
      local tc = table.concat(bootstrap.status(h, { self_version = V1, resolve_newest = newest_is(V2) }).lines, "\n")
      ok(not tc:find("moves this repo to lw 0.2", 1, true), "not for a pin of 0.2.0-beta.7 or later")
    end
    eq(bootstrap.status(h, { check = true, resolve_newest = newest_is(V2) }).exit, 0,
      "--check passes on a healthy pin with a newer release available")
    -- offline: not checked, never a failure
    local t3 = table.concat(bootstrap.status(h, { resolve_newest = function() return nil, "offline" end }).lines, "\n")
    ok(t3:find("not checked - offline", 1, true), "a failed release check reads 'not checked'")
    -- no stable release yet (only pre-releases): not "offline", and the unstable channel is named
    local saved_override = update.url_override
    update.url_override = function() return nil end -- the default origin, whatever this run's env says
    local function no_release() return nil, "no release found at https://mirror.invalid (it has no SHA256SUMS)", update.NO_RELEASE end
    local nr = bootstrap.status(h, { resolve_newest = no_release })
    update.url_override = saved_override
    local t5 = table.concat(nr.lines, "\n")
    ok(t5:find("no stable release yet - only pre-releases are published", 1, true)
      and not t5:find("offline", 1, true),
      "no stable release reads as such, not as offline  (" .. t5 .. ")")
    -- the advice names only commands that take it: the status page and health have no --channel
    ok(t5:find("`lw bootstrap upgrade --channel unstable`", 1, true)
      and t5:find("`lw settings set channel unstable`", 1, true)
      and not t5:find("pass --channel", 1, true),
      "no-release advice names `bootstrap upgrade --channel unstable` and the channel setting")
    -- under a release-url override the channel does not govern the source: the resolver's reason, no channel advice
    update.url_override = function() return "https://mirror.invalid" end
    local to = table.concat(bootstrap.status(h, { resolve_newest = no_release }).lines, "\n")
    update.url_override = saved_override
    ok(to:find("release     no release found at https://mirror.invalid", 1, true)
      and not to:find("unstable", 1, true) and not to:find("offline", 1, true),
      "an override with no release names the override, without channel advice  (" .. to .. ")")
    ok(nr.doc.update.status == "unknown" and nr.doc.update.reason == update.NO_RELEASE,
      "--json carries the no-release reason")
    local t6 = table.concat(bootstrap.status(h, { resolve_newest = function() return nil, "fetch SHA256SUMS: curl failed (6)" end }).lines, "\n")
    ok(t6:find("not checked - fetch SHA256SUMS: curl failed (6)", 1, true), "any other failure names its reason")
    -- json
    local doc = bootstrap.status(h, { resolve_newest = newest_is(V2) }).doc
    local enc = json.encode(doc)
    local back = json.decode(enc)
    ok(back and back.mode == "launchers" and back.pin.version == V1 and back.update.status == "available"
      and back.update.newest == V2 and back.summary.actionable == 0 and back.launchers["lw.sh"].generation == "current",
      "--json document  (" .. enc:sub(1, 300) .. ")")
    ok(enc:find('"missing_hashes":[]', 1, true) ~= nil, "empty arrays encode as []")

    -- pin-only with a finding
    local po = sb .. "/st-po"; git_init(po)
    bootstrap.install(po, { version = V1, pin_only = true })
    put(po .. "/.gitattributes", "")
    local st4 = bootstrap.status(po, { resolve_newest = newest_is(V1) })
    local t4 = table.concat(st4.lines, "\n")
    ok(t4:find("none - pin only", 1, true) and t4:find("* no line-ending rule for lw.pin", 1, true)
      and t4:find("lw bootstrap install --pin-only", 1, true),
      "pin-only + finding: fix with --pin-only  (" .. t4 .. ")")
    ok(t4:find("add lw.sh / lw.cmd", 1, true), "pin-only: how to add the launchers")
    eq(bootstrap.status(po, { check = true, resolve_newest = newest_is(V1) }).exit, 1,
      "--check exits 1 on an actionable finding")
  end

  -- ---- BUG: two implementations of the committed-ignore rule --------------------
  do
    local saved = check.cache_ignored_by_repo
    local calls = 0
    check.cache_ignored_by_repo = function(...) calls = calls + 1; return saved(...) end
    local r = sb .. "/ign"; git_init(r)
    put(r .. "/.gitignore", "/.nvim/**\n")
    git(r, "add", ".gitignore"); git(r, "commit", "-q", "-m", "x")
    local rm = require("boot.repo_meta")
    local writer = rm.cache_ignored_by_repo(r, rm.toplevel(r), ".nvim/cache")
    -- launchers of an earlier generation cache in .nvim/cache
    put(r .. "/lw.pin", "version = 1.0.0\n"); put(r .. "/lw.sh", "#!/bin/sh\n# an lw.sh of an earlier release\n")
    local res = check.run_checks(r, { git = function(c, a) return rm._git(c, a) end, sha256 = verify.sha256_hex })
    check.cache_ignored_by_repo = saved
    eq(writer, true, "the writer sees the committed rule")
    eq(res.git and res.git.ignore, "repo", "the checks see the same")
    eq(calls, 2, "writer and checks go through the one rule (launcher_check.cache_ignored_by_repo)")
  end

  -- ---- BUG: pin management provisioned the pinned bundle first ------------------
  -- `./lw.sh bootstrap` (pinned context: LOOMWORKS_PINNED set) must not
  -- download the bundle — it needs no system Lua, and a pin whose bundle entry
  -- is wrong must still be repairable through the launcher.
  do
    local work = sb .. "/pinned-ctx"
    local repo = work .. "/proj"; git_init(repo)
    local hashes = {}
    for _, a in pairs(pin.HOST_ASSETS) do hashes[a] = string.rep("a", 64) end
    hashes[pin.bundle_asset(V1)] = string.rep("b", 64)   -- no such bundle anywhere
    put(repo .. "/lw.pin", pin.serialize(V1, hashes))
    local home = work .. "/home"; paths.mkdirp(home)
    local env = {}
    local override = { LOCALAPPDATA = home, XDG_DATA_HOME = home, APPDATA = home, XDG_CONFIG_HOME = home,
      LOOMWORKS_PINNED = V1, LW_ROOT = repo, LOOMWORKS_RELEASE_URL = work .. "/empty-mirror" }
    for k, v in pairs(uv.os_environ()) do
      if override[k] == nil and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LW" then env[#env + 1] = k .. "=" .. v end
    end
    for k, v in pairs(override) do env[#env + 1] = k .. "=" .. v end
    local function run_host(args, extra)
      local e2 = {}
      for _, kv in ipairs(env) do e2[#e2 + 1] = kv end
      for _, kv in ipairs(extra or {}) do e2[#e2 + 1] = kv end
      local logf = work .. "/out.txt"
      local fd = assert(uv.fs_open(logf, "w", 420))
      local done, code = false, nil
      local argv = { "../../../../lua", "--" }   -- luvi joins a bundle path onto its cwd
      for _, a2 in ipairs(args) do argv[#argv + 1] = a2 end
      local h = uv.spawn(uv.exepath(), { args = argv, cwd = repo, env = e2,
        stdio = { nil, fd, fd } }, function(c) code = c; done = true end)
      if h then
        local t = uv.new_timer()
        t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
        while not done do uv.run("once") end
        t:stop(); t:close(); h:close()
      end
      uv.fs_close(fd)
      return code, slurp(logf) or "", h ~= nil
    end
    local code, out, spawned = run_host({ "bootstrap", "--check" })
    ok(spawned, "spawned a source-run host in pinned context")
    ok(not out:find("could not provision pinned bundle", 1, true),
      "`./lw.sh bootstrap` does not provision the pinned bundle  (" .. out:sub(1, 300) .. ")")
    ok(out:find("lw.pin -> lw " .. V1, 1, true) and out:find("./lw.sh bootstrap", 1, true),
      "it prints the status page in the launcher form (exit " .. tostring(code) .. ")")
    -- E: the launcher names itself; lw.cmd gets .\lw.cmd commands, never ./lw.sh
    local _, cout = run_host({ "bootstrap" }, { "LOOMWORKS_LAUNCHER=lw.cmd" })
    ok(cout:find(".\\lw.cmd bootstrap install", 1, true) and not cout:find("./lw.sh", 1, true),
      "run from lw.cmd, every command reads .\\lw.cmd  (" .. cout:sub(-400) .. ")")
    local _, sout = run_host({ "bootstrap" }, { "LOOMWORKS_LAUNCHER=lw.sh" })
    ok(sout:find("./lw.sh bootstrap install", 1, true) and not sout:find("lw.cmd bootstrap", 1, true),
      "run from lw.sh, commands read ./lw.sh only")
    -- F: usage errors and the removed-`lw update` pointer use the invoked form too
    local ucode, uout = run_host({ "bootstrap", "--version", "1.2.3" }, { "LOOMWORKS_LAUNCHER=lw.cmd" })
    ok(ucode == 2 and uout:find(".\\lw.cmd bootstrap install --version 1.2.3", 1, true),
      "an old-flag usage error names the invoked form  (" .. uout .. ")")
    -- `lw update` is removed: an unknown command (exit 2) that names its
    -- replacements and does nothing else - the pin is untouched.
    local pin_before = slurp(repo .. "/lw.pin")
    local dcode, dout = run_host({ "update", "--version", "9.9.9-nope" }, { "LOOMWORKS_LAUNCHER=lw.sh" })
    eq(dcode, 2, "`lw update` is a usage error")
    eq((dout:gsub("\r?\n$", "")), "lw: unknown command 'update' - to move lw.pin to the newest release run " ..
      "`./lw.sh bootstrap upgrade`; to update lw itself run `lw self-update`",
      "`lw update` names its replacements in the invoked form, in one line")
    eq(slurp(repo .. "/lw.pin"), pin_before, "`lw update` leaves lw.pin alone")
    local hcode, hout = run_host({ "update", "--help" }, { "LOOMWORKS_LAUNCHER=lw.cmd" })
    ok(hcode == 2 and hout:find("run `.\\lw.cmd bootstrap upgrade`", 1, true),
      "`lw update --help` gets the same pointer  (" .. hout:sub(1, 200) .. ")")
  end

  uv.os_unsetenv("LOOMWORKS_RELEASE_URL")
  paths.rm_rf(sb)
end

print("boot.release_query — lw release query (§16.42, signed local mirror)")
do
  local rq = require("boot.release_query")
  local pin = require("boot.pin")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end
  local function put(p, bytes)
    paths.mkdirp(p:match("^(.*)/[^/]*$"))
    local f = assert(io.open(p, "wb")); f:write(bytes); f:close()
  end

  local sb = root .. "/tests/.tmp-release-query"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"

  -- A flat mirror of `version`: manifest.json naming it, the host binaries,
  -- the bundle, the descriptor, and the signed SHA256SUMS over them.
  -- o.no_descriptor leaves the descriptor out of the release; o.sums_extra
  -- adds lines to the signed list.
  local function stage(version, o)
    o = o or {}
    paths.rm_rf(mirror); paths.mkdirp(mirror)
    put(mirror .. "/manifest.json", json.encode({ version = version }))
    local exp, lines = {}, {}
    local list = pin.host_assets_for(version)
    list[#list + 1] = pin.bundle_asset(version)
    local desc = '{\n  "binary": {\n    "lw_version": "' .. version .. '"\n  },\n  "descriptor": 1,\n' ..
      '  "objects": [],\n  "transport": {\n    "max": 3,\n    "min": 1\n  }\n}\n'
    if o.desc then desc = o.desc end
    if not o.no_descriptor then
      list[#list + 1] = rq.descriptor_asset(version)
      put(mirror .. "/" .. rq.descriptor_asset(version), desc)
    end
    for _, a in ipairs(list) do
      local bytes = a == rq.descriptor_asset(version) and desc or (a .. ":" .. version .. "\n")
      if a ~= rq.descriptor_asset(version) then put(mirror .. "/" .. a, bytes) end
      exp[a] = verify.sha256_hex(bytes)
      lines[#lines + 1] = exp[a] .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", sign(sums))
    return exp, desc
  end

  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  uv.os_unsetenv("LOOMWORKS_CHANNEL")

  -- success: the verified release, its host-asset hashes and the descriptor
  local V = "4.5.6-beta.2"
  local exp = stage(V)
  local before = {}
  for name in uv.fs_scandir_next, uv.fs_scandir(mirror) do before[#before + 1] = name end
  local res, err = rq.query({ channel = "unstable" })
  ok(res ~= nil, "query resolves the mirror's release" .. (err and (" - " .. err) or ""))
  if res then
    eq(res.query, 1, "query format 1")
    eq(res.version, V, "version from the mirror's signed list (its descriptor entry)")
    eq(res.prerelease, true, "a -beta version is a prerelease")
    eq(res.channel, "unstable", "the requested channel is reported")
    eq(res.channel_ignored, true, "a release-url override supersedes the channel")
    eq(res.source, "override", "source is the override")
    eq(res.assets["lw-windows-x86_64.exe"], exp["lw-windows-x86_64.exe"], "asset hash from the signed sums")
    local n = 0; for _ in pairs(res.assets) do n = n + 1 end
    eq(n, #pin.host_assets_for(V), "assets are the release's host binaries (no bundle, no descriptor)")
    eq(res.descriptor.binary and res.descriptor.binary.lw_version, V, "the descriptor document is carried")
  end
  local after = 0
  for _ in uv.fs_scandir_next, uv.fs_scandir(mirror) do after = after + 1 end
  eq(after, #before, "the query writes nothing next to the release")

  -- run(): canonical JSON on stdout, nothing on stderr; it round-trips
  local code, out, eout = rq.run({ "release", "query", "--channel", "unstable", "--json" })
  eq(code, 0, "run --json exits 0")
  ok(eout == nil, "run --json prints nothing on stderr")
  ok(out and out:sub(1, 14) == '{\n  "assets": ', "JSON is canonical (sorted keys, two-space indent)")
  ok(out and out:find('"objects": []', 1, true) ~= nil, "an empty descriptor array stays []")
  local back = out and json.decode(out)
  eq(back and back.version, V, "the JSON round-trips")
  eq(back and back.channel_ignored, true, "channel_ignored in the JSON")

  -- plain output: three lines; the superseded non-default channel is warned about
  local pcode, pout, perr = rq.run({ "release", "query", "--channel", "unstable" })
  eq(pcode, 0, "plain run exits 0")
  eq(pout, "channel: unstable\nversion: " .. V .. "\nprerelease: yes\n", "plain output: channel, version, prerelease")
  ok(perr and perr:find("channel unstable is ignored", 1, true) ~= nil, "plain output warns of the override")
  local _, _, serr = rq.run({ "release", "query", "--channel", "stable" })
  ok(serr == nil, "no warning for stable (the override's own behavior)")

  -- a stable release (no prerelease suffix), channel from LOOMWORKS_CHANNEL
  stage("4.6.0")
  uv.os_setenv("LOOMWORKS_CHANNEL", "stable")
  local sres = rq.query({})
  eq(sres and sres.prerelease, false, "a plain version is not a prerelease")
  eq(sres and sres.channel, "stable", "channel from LOOMWORKS_CHANNEL")
  uv.os_unsetenv("LOOMWORKS_CHANNEL")

  -- unknown channel (flag or environment)
  local ures, uerr = rq.query({ channel = "nightly" })
  ok(ures == nil and uerr:find("unknown update channel", 1, true), "an unknown --channel fails")
  uv.os_setenv("LOOMWORKS_CHANNEL", "beta")
  local ucode, uout, uerr2 = rq.run({ "release", "query", "--json" })
  ok(ucode == 1 and uout == nil and uerr2:find("unknown update channel 'beta'", 1, true),
    "an unknown LOOMWORKS_CHANNEL fails, nothing on stdout")
  uv.os_unsetenv("LOOMWORKS_CHANNEL")

  -- a bad signature: nothing is trusted
  stage(V)
  put(mirror .. "/SHA256SUMS.sig", readfile(FX .. "manifest.json.sig"))
  local bcode, bout, berr = rq.run({ "release", "query", "--json" })
  ok(bcode == 1 and bout == nil and berr:find("signature", 1, true), "a bad SHA256SUMS signature fails  (" .. tostring(berr) .. ")")
  eq(select(2, berr:gsub("\n", "")), 1, "the failure is one stderr line")

  -- a descriptor whose bytes do not match the signed sums
  stage(V)
  put(mirror .. "/" .. rq.descriptor_asset(V), '{"descriptor":1,"forged":true}')
  local dres, derr = rq.query({})
  ok(dres == nil and derr:find("does not match the signed SHA256SUMS", 1, true), "a descriptor hash mismatch fails")

  -- a signed descriptor that is a JSON array, not an object (also an empty one)
  for _, arr in ipairs({ "[]", '[{"binary":{"lw_version":"' .. V .. '"}}]' }) do
    stage(V, { desc = arr })
    local ares, aerr = rq.query({})
    ok(ares == nil and aerr and aerr:find("not a JSON object", 1, true), "a top-level array descriptor fails: " .. arr)
  end

  -- a signed descriptor describing another version
  stage(V, { desc = '{"binary":{"lw_version":"9.9.9"},"descriptor":1}' })
  local wres, werr = rq.query({})
  ok(wres == nil and werr and werr:find("does not match the release version", 1, true),
    "a descriptor whose binary.lw_version differs from the release fails  (" .. tostring(werr) .. ")")
  stage(V, { desc = '{"descriptor":1}' })
  ok(rq.query({}) == nil, "a descriptor without binary.lw_version fails")

  -- a sums file tampered after signing
  stage(V)
  put(mirror .. "/SHA256SUMS", readfile(mirror .. "/SHA256SUMS") .. string.rep("0", 64) .. "  extra\n")
  ok(rq.query({}) == nil, "SHA256SUMS changed after signing fails")

  -- a release older than the descriptor
  stage(V, { no_descriptor = true })
  paths.rm_rf(mirror .. "/manifest.json")  -- (the stand-in manifest is unsigned)
  local ores, oerr = rq.query({})
  ok(ores == nil and tostring(oerr):find("descriptor", 1, true), "a release without a descriptor fails  ("
    .. tostring(oerr) .. ")")

  -- a signed list naming an unsafe version in its descriptor entry
  stage(V)
  do
    local sums = readfile(mirror .. "/SHA256SUMS") .. string.rep("0", 64) .. "  lw-../../evil-descriptor.json\n"
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", sign(sums))
  end
  local vres, verr = rq.query({})
  ok(vres == nil and tostring(verr):find("unsafe", 1, true), "an invalid release version fails  ("
    .. tostring(verr) .. ")")

  -- offline / unreachable: a missing mirror, an unreachable server
  uv.os_setenv("LOOMWORKS_RELEASE_URL", sb .. "/no-such-mirror")
  local mres, merr = rq.query({})
  ok(mres == nil and merr:find("SHA256SUMS", 1, true), "a missing mirror fails  (" .. tostring(merr) .. ")")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "http://127.0.0.1:9/releases")
  local t0 = os.time()
  local nres = rq.query({ timeout = 5 })
  ok(nres == nil and os.time() - t0 <= 15, "an unreachable server fails within the time limit")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)

  -- argument parsing: usage errors exit 2
  eq(select(1, rq.run({ "release" })), 2, "`lw release` without a sub-command is a usage error")
  eq(select(1, rq.run({ "release", "list" })), 2, "an unknown sub-command is a usage error")
  eq(select(1, rq.run({ "release", "query", "--bogus" })), 2, "an unknown option is a usage error")
  eq(select(1, rq.run({ "release", "query", "--timeout", "0" })), 2, "--timeout must be a positive whole number")
  eq(select(1, rq.run({ "release", "query", "--channel" })), 2, "--channel needs a value")
  local bc, bo, be = rq.run({ "release", "query", "--channel", "bogus" })
  ok(bc == 2 and bo == nil and be and be:find("unknown update channel 'bogus'", 1, true),
    "an unknown --channel flag is a usage error (exit 2)")
  eq(select(1, rq.run({ "release", "query", "--channel=" })), 2, "an empty --channel= is a usage error")
  local go = rq.parse_args({ "--insecure", "--verbose", "release", "query", "--non-interactive", "--verify" })
  ok(go ~= nil, "the global flags `lw bootstrap` tolerates parse")
  local po = rq.parse_args({ "--no-input", "release", "query", "--channel=unstable", "--timeout=7", "--json" })
  ok(po and po.channel == "unstable" and po.timeout == 7 and po.json, "the = forms and a leading global flag parse")

  -- the host never redirects it, in a pinned repository (spec §16.23): the
  -- spawned source host embeds the production key, so the test mirror's
  -- signature fails - with one stderr line, nothing on stdout, nothing
  -- provisioned and nothing written to the data or config directories.
  do
    stage(V)
    local repo = sb .. "/repo"; paths.mkdirp(repo)
    local hashes = {}
    for _, a in pairs(pin.HOST_ASSETS) do hashes[a] = string.rep("a", 64) end
    hashes[pin.bundle_asset("1.0.0")] = string.rep("b", 64)
    put(repo .. "/lw.pin", pin.serialize("1.0.0", hashes))
    local home = sb .. "/home"; paths.mkdirp(home)
    local override = { LOCALAPPDATA = home, XDG_DATA_HOME = home, APPDATA = home, XDG_CONFIG_HOME = home,
      HOME = home, LW_ROOT = repo, LOOMWORKS_RELEASE_URL = mirror }
    local env = {}
    for k, v in pairs(uv.os_environ()) do
      if override[k] == nil and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LW" and k ~= "LOOMWORKS_PINNED"
          and k ~= "LOOMWORKS_CHANNEL" then
        env[#env + 1] = k .. "=" .. v
      end
    end
    for k, v in pairs(override) do env[#env + 1] = k .. "=" .. v end
    local outf, errf = sb .. "/stdout.txt", sb .. "/stderr.txt"
    local fo = assert(uv.fs_open(outf, "w", 420))
    local fe = assert(uv.fs_open(errf, "w", 420))
    local done, rc = false, nil
    local h = uv.spawn(uv.exepath(), { args = { "../../../lua", "--", "release", "query", "--json" },
      cwd = repo, env = env, stdio = { nil, fo, fe } }, function(c) rc = c; done = true end)
    if h then
      local t = uv.new_timer()
      t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
    end
    uv.fs_close(fo); uv.fs_close(fe)
    local sout, serr2 = slurp(outf) or "", slurp(errf) or ""
    ok(h ~= nil, "spawned a source-run host in a pinned repo")
    eq(rc, 1, "the failed query exits 1  (" .. serr2 .. ")")
    eq(sout, "", "nothing on stdout")
    ok(serr2:find("^lw: release query failed: ") and serr2:find("signature", 1, true)
      and select(2, serr2:gsub("\n", "")) == 1, "one stderr line naming the signature")
    ok(not serr2:find("pin", 1, true), "no redirect or provisioning of the pinned lw")
    local entries = 0
    for _ in uv.fs_scandir_next, uv.fs_scandir(home) do entries = entries + 1 end
    eq(entries, 0, "nothing written to the data or config directories")
  end

  uv.os_unsetenv("LOOMWORKS_RELEASE_URL")
  paths.rm_rf(sb)
end

print("boot.bootstrap — beta.2 fixes: committed attribution, uncommitted state, --check, prerelease pins (§16.24)")
do
  local bootstrap = require("boot.bootstrap")
  local launcher = require("boot.launcher")
  local check = require("boot.launcher_check")
  local pin = require("boot.pin")
  local rm = require("boot.repo_meta")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function sign(data) return priv:sign(data, "sha256") end
  local function put(p, bytes)
    paths.mkdirp(p:match("^(.*)/[^/]*$"))
    local f = assert(io.open(p, "wb")); f:write(bytes); f:close()
  end
  local function has(lines, needle)
    for _, l in ipairs(lines or {}) do
      if l:find(needle, 1, true) then return true end
    end
    return false
  end
  local function show(lines) return table.concat(lines or {}, " | ") end
  local function G(c, a) return rm._git(c, a) end
  local function checks(r) return check.run_checks(r, { git = G, sha256 = verify.sha256_hex }) end
  local function finding(res, id)
    for _, f in ipairs(res.findings) do if f.id == id then return f end end
  end
  local function commit(r) git(r, "add", "-A"); git(r, "commit", "-q", "-m", "x") end

  local sb = root .. "/tests/.tmp-bsbeta2"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  local lines = {}
  local function stage(version)
    local assets = pin.host_assets_for(version)
    assets[#assets + 1] = pin.bundle_asset(version)
    -- a release lists its descriptor from self-contained executables on (§16.41)
    if pin.is_self_contained(version) then assets[#assets + 1] = pin.descriptor_asset(version) end
    for _, a in ipairs(assets) do
      local body = version .. ":" .. a .. "\n"
      put(mirror .. "/" .. a, body)
      lines[#lines + 1] = verify.sha256_hex(body) .. "  " .. a
    end
    local sums = table.concat(lines, "\n") .. "\n"
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", sign(sums))
  end
  uv.os_setenv("LOOMWORKS_RELEASE_URL", mirror)
  local V1, V2, VB = "3.0.0-test", "3.1.0-test", "3.2.0-beta.1"
  stage(V1); stage(V2); stage(VB)
  local function newest(map) return function(o) return map[o.channel or "stable"] end end

  -- ---- A: "committed" means a TRACKED ignore / attributes file, committed content
  do
    local r = sb .. "/a"; git_init(r)
    local excl = sb .. "/personal-excludes"; put(excl, ".nvim\n")
    git(r, "config", "core.excludesFile", excl)
    bootstrap.install(r, { version = V1 })
    put(r .. "/lw.sh", "#!/bin/sh\n# an lw.sh of an earlier release\n")  -- an earlier generation: caches in .nvim/cache
    git(r, "reset", "-q")                       -- nothing staged: all untracked
    put(r .. "/.gitignore", ".nvim/\n")         -- the repo's own rule, not committed
    local res = checks(r)
    ok(res.git.ignore ~= "repo", "an UNTRACKED .gitignore is not a committed rule  (got " .. tostring(res.git.ignore) .. ")")
    local ig = finding(res, "ignore")
    ok(ig and ig.kind == "suggestion" and ig.title:find("uncommitted", 1, true),
      "reported as ignored only by an uncommitted rule  (" .. tostring(ig and ig.title) .. ")")
    local at = finding(res, "attributes-uncommitted")
    ok(at and at.kind == "suggestion" and at.title:find(".gitattributes", 1, true),
      "line-ending rules from an untracked .gitattributes are reported  (" .. tostring(at and at.title) .. ")")
    git(r, "add", ".gitignore", ".gitattributes")   -- staged, never committed
    res = checks(r)
    ok(res.git.ignore ~= "repo", "a staged-only .gitignore is not committed either")
    commit(r)
    res = checks(r)
    eq(res.git.ignore, "repo", "once committed, the rule counts")
    ok(not finding(res, "attributes-uncommitted") and not finding(res, "ignore"), "and nothing is reported")
    -- a committed .gitignore whose matching line is only in the working copy
    put(r .. "/.gitignore", "build/\n"); commit(r)
    put(r .. "/.gitignore", "build/\n.nvim/\n")
    res = checks(r)
    ok(res.git.ignore ~= "repo", "a rule only in the uncommitted part of a tracked .gitignore does not count")
    -- the writer stays idempotent: its own (uncommitted) line is not appended twice
    local before = slurp(r .. "/.gitignore")
    bootstrap.install(r, {})
    eq(slurp(r .. "/.gitignore"), before, "install does not re-append an existing, uncommitted rule")
  end

  -- ---- B: uncommitted pin / launchers / metadata -----------------------------
  do
    local r = sb .. "/b"; git_init(r)
    local rep = bootstrap.install(r, { version = V1 })
    ok(rep[#rep]:find("git add ", 1, true) and rep[#rep]:find("lw.pin", 1, true)
      and rep[#rep]:find(".gitattributes", 1, true) and rep[#rep]:find("&& git commit", 1, true),
      "install ends with a commit hint naming the files  (" .. rep[#rep] .. ")")
    local res = checks(r)
    local u = finding(res, "uncommitted")
    ok(u and u.kind == "suggestion" and u.title:find("not committed yet:", 1, true)
      and u.title:find("lw.pin", 1, true)
      and u.title:find("lw.sh (staged", 1, true),
      "untracked + staged-only files are one 'not committed yet' finding  (" .. tostring(u and u.title) .. ")")
    local st = bootstrap.status(r, { resolve_newest = newest({ stable = V1 }) })
    local t = table.concat(st.lines, "\n")
    ok(t:find("git add ", 1, true) and t:find("&& git commit", 1, true),
      "the status page suggests committing them  (" .. t .. ")")
    commit(r)
    ok(not finding(checks(r), "uncommitted"), "committed: no finding")
    bootstrap.install(r, { version = V2 })
    u = finding(checks(r), "uncommitted")
    ok(u and u.title:find("lw.pin (modified)", 1, true), "a re-pinned, uncommitted lw.pin is reported  (" .. tostring(u and u.title) .. ")")
    -- C: --check fails on it
    eq(bootstrap.status(r, { check = true, resolve_newest = newest({ stable = V2 }) }).exit, 1,
      "--check exits 1 for an uncommitted lw.pin")
    commit(r)
    eq(bootstrap.status(r, { check = true, resolve_newest = newest({ stable = V2 }) }).exit, 0,
      "--check exits 0 once committed")
    -- C: an unrecognised launcher fails --check, and the remedy restores it
    put(r .. "/lw.sh", "#!/bin/sh\necho mine\n"); commit(r)
    local res2 = checks(r)
    local lu = finding(res2, "launcher-unknown")
    ok(lu and lu.kind == "suggestion" and lu.remedy and lu.remedy:find("bootstrap install --force", 1, true),
      "an unrecognised launcher is actionable, naming install --force  (" .. tostring(lu and lu.remedy) .. ")")
    eq(bootstrap.status(r, { check = true, resolve_newest = newest({ stable = V2 }) }).exit, 1,
      "--check exits 1 for an unrecognised launcher")
    -- a newer release or an offline check never fails --check
    bootstrap.install(r, { force = true }); commit(r)
    eq(bootstrap.status(r, { check = true, resolve_newest = newest({ stable = VB }) }).exit, 0,
      "a newer release does not fail --check")
    eq(bootstrap.status(r, { check = true, resolve_newest = function() return nil, "offline" end }).exit, 0,
      "an offline release check does not fail --check")
  end

  -- ---- D: a prerelease / ahead pin -------------------------------------------------
  do
    local r = sb .. "/d"; git_init(r)
    bootstrap.install(r, { version = VB }); commit(r)
    local st = bootstrap.status(r, { resolve_newest = newest({ stable = V2, unstable = VB }) })
    local t = table.concat(st.lines, "\n")
    ok(t:find("pinned prerelease " .. VB .. "; newest stable: " .. V2, 1, true)
      and not t:find("is the newest on the stable channel", 1, true),
      "a prerelease pin ahead of stable is described truthfully  (" .. t .. ")")
    eq(st.doc.update.status, "ahead", "JSON status: ahead")
    eq(st.doc.update.newest_unstable, VB, "JSON carries the newest unstable release")
    local VB2 = "3.2.0-beta.2"; stage(VB2)
    local st2 = bootstrap.status(r, { resolve_newest = newest({ stable = V2, unstable = VB2 }) })
    local t2 = table.concat(st2.lines, "\n")
    ok(t2:find("newest unstable: " .. VB2, 1, true) and t2:find("bootstrap upgrade --channel unstable", 1, true),
      "a newer prerelease is named, with the command to take it  (" .. t2 .. ")")
    -- install/upgrade --channel unstable says what the newest unstable release is
    local rep = bootstrap.install(r, { latest = true, channel = "unstable", resolve_newest = newest({ unstable = VB }) })
    ok(rep and rep[1] == "newest unstable release: " .. VB and pin.read(r).version == VB,
      "--latest --channel unstable names the newest unstable release even when nothing changes  (" .. show(rep) .. ")")
  end

  -- ---- E: launcher self-identification (a new launcher generation) ------------------
  do
    ok(launcher.render("sh"):find("LOOMWORKS_LAUNCHER=lw.sh", 1, true) ~= nil, "lw.sh names itself to the host")
    ok(launcher.render("cmd"):find('set "LOOMWORKS_LAUNCHER=lw.cmd"', 1, true) ~= nil, "lw.cmd names itself to the host")
    ok(not launcher.LW_SH:find("lw update", 1, true) and not launcher.LW_CMD:find("lw update", 1, true),
      "the templates no longer name the removed `lw update`")
    local c36sh = launcher.GENERATIONS.sh["1fe5b9caafc2872e26eb971b4cea89411a08b8f9a3bc0f09db3ac7292c91b696"]
    local c36cmd = launcher.GENERATIONS.cmd["bb21d2287961a73e5946474b02ab24dd2378466b1531c568e3a4599370e577e3"]
    eq(c36sh and c36sh.releases, "0.1.36-beta.1-0.1.37-beta.1", "the previous lw.sh generation is catalogued")
    eq(c36cmd and c36cmd.releases, "0.1.36-beta.2-0.1.37-beta.1", "the previous lw.cmd generation is catalogued")
    eq(check.cmd("lw.cmd", "bootstrap"), ".\\lw.cmd bootstrap", "invoked form: lw.cmd")
    eq(check.cmd("lw.sh", "bootstrap"), "./lw.sh bootstrap", "invoked form: lw.sh")
    eq(check.cmd("global", "bootstrap"), "lw bootstrap", "invoked form: global")
    -- no line of lw.cmd ends in a space; system tools stay absolute
    local trailing = false
    for line in (launcher.LW_CMD .. "\n"):gmatch("([^\n]*)\n") do
      if line:find(" $") then trailing = true end
    end
    ok(not trailing, "lw.cmd: no trailing spaces")
  end

  -- ---- F: usage errors in the invoked form -------------------------------------
  do
    local _, e = pin.parse_bootstrap_args({ "bootstrap", "--force" }, "bootstrap", { invoked = "lw.cmd" })
    ok(e and e:find(".\\lw.cmd bootstrap install --force", 1, true), "old-flag error in the lw.cmd form  (" .. tostring(e) .. ")")
    eq(bootstrap.removed_update_line("lw.cmd"),
      "lw: unknown command 'update' - to move lw.pin to the newest release run `.\\lw.cmd bootstrap upgrade`;" ..
      " to update lw itself run `lw self-update`",
      "the removed-`lw update` pointer in the invoked form")
    eq(bootstrap.removed_update_line("global"),
      "lw: unknown command 'update' - to move lw.pin to the newest release run `lw bootstrap upgrade`;" ..
      " to update lw itself run `lw self-update`",
      "the removed-`lw update` pointer for the global lw")
  end

  uv.os_unsetenv("LOOMWORKS_RELEASE_URL")
  paths.rm_rf(sb)
end

print("boot.bootstrap — lw.cmd calls Windows system tools by absolute path (PATH-shadowing)")
do
  local bootstrap = require("boot.bootstrap")

  -- Static: every external system tool in lw.cmd is invoked by its absolute
  -- %SystemRoot%\System32 path, never by a bare name that PATH could shadow
  -- (Git's usr/bin/find ahead of System32 broke the download in CI).
  local SYS32 = [[%SystemRoot%\System32\]]
  local tools = { "find", "findstr", "certutil", "curl", "where", "ping" }
  local bare = {}
  for line in (bootstrap.LW_CMD .. "\n"):gmatch("([^\n]*)\n") do
    if not line:match("^%s*rem[%s$]") and not line:match("^%s*rem$") then
      for _, t in ipairs(tools) do
        local init = 1
        while true do
          local s, e = line:find("%f[%w_%-]" .. t .. "%f[^%w_%-]", init)
          if not s then break end
          local pre = line:sub(1, s - 1)
          local absolute = pre:sub(-#SYS32) == SYS32
          -- the literal word inside an echo message is not an invocation
          local in_echo = pre:match("echo[^|&]*$") ~= nil
          if not absolute and not in_echo then bare[#bare + 1] = t .. " in: " .. line end
          init = e + 1
        end
      end
    end
  end
  ok(#bare == 0, "lw.cmd invokes no system tool by bare name" ..
    (#bare > 0 and (" — " .. table.concat(bare, " | ")) or ""))

  -- Every message line ends without a trailing space: `echo text 1>&2` and
  -- `( echo text & ...)` echo the space before the redirect / `&` / `)`
  -- (the beta.1 fetch line did). The redirect goes first: `1>&2 echo text`.
  local trailing = {}
  for line in (bootstrap.LW_CMD .. "\n"):gmatch("([^\n]*)\n") do
    if not line:match("^%s*rem[%s$]") then
      local i = line:find("echo[ (]")
      if i and not line:find("^echo%(", i) then
        -- the echoed text: up to the first unescaped &, |, ) or end of line
        local rest, text = line:sub(i + 5), ""
        local j = 1
        while j <= #rest do
          local c = rest:sub(j, j)
          if c == "^" then text = text .. rest:sub(j, j + 1); j = j + 2
          elseif c == "&" or c == "|" or c == ")" then break
          else text = text .. c; j = j + 1 end
        end
        if text:find("1>&2", 1, true) or text:find("%s$") then trailing[#trailing + 1] = line end
      end
    end
  end
  ok(#trailing == 0, "no lw.cmd message ends in a trailing space" ..
    (#trailing > 0 and (" -- " .. table.concat(trailing, " | ")) or ""))

  -- Dynamic (Windows only): run the generated lw.cmd with a PATH whose first
  -- entry holds fake find/findstr/certutil/curl/where that lie (exit 0, no
  -- output). The pinned-version validation, the local-mirror copy and the
  -- sha256 check must still behave exactly as with the real System32 tools.
  if package.config:sub(1, 1) == "\\" then
    local sysroot = (os.getenv("SystemRoot") or [[C:\Windows]])
    local cmdexe = sysroot .. [[\System32\cmd.exe]]
    local sb = root .. "/tests/.tmp-lwcmd"; paths.rm_rf(sb); paths.mkdirp(sb)
    local fake = sb .. "/fakebin"; paths.mkdirp(fake)
    -- `lie` is the exit status every fake returns: 0 claims a match (findstr
    -- would reject a valid version, find would send a local mirror to curl),
    -- 1 claims no match (findstr would let an invalid version through).
    local function plant_fakes(lie)
      for _, t in ipairs(tools) do
        local f = assert(io.open(fake .. "/" .. t .. ".bat", "wb"))
        f:write("@exit /b " .. lie .. "\r\n"); f:close()
      end
    end
    local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
    local asset = "lw-windows-x86_64.exe"
    -- the "pinned host binary" is a copy of cmd.exe, so forwarding is observable
    local body = readfile(cmdexe)
    do local f = assert(io.open(mirror .. "/" .. asset, "wb")); f:write(body); f:close() end
    local want = verify.sha256_hex(body)

    local function run_launcher(repo, version, args)
      paths.mkdirp(repo)
      do local f = assert(io.open(repo .. "/lw.cmd", "wb")); f:write(require("boot.launcher").render("cmd")); f:close() end
      do local f = assert(io.open(repo .. "/lw.pin", "wb"))
         f:write("version=" .. version .. "\nsha256_" .. asset .. "=" .. want .. "\n"); f:close() end
      local env = {}
      for k, v in pairs(uv.os_environ()) do
        local uk = k:upper()
        if uk ~= "PATH" and uk ~= "LOOMWORKS_LW" and uk ~= "LOOMWORKS_RELEASE_URL" then
          env[#env + 1] = k .. "=" .. v
        end
      end
      env[#env + 1] = "PATH=" .. fake:gsub("/", "\\") .. ";" .. sysroot .. [[\System32]]
      env[#env + 1] = "LOOMWORKS_RELEASE_URL=" .. mirror
      local out = {}
      local stdout, stderr = uv.new_pipe(false), uv.new_pipe(false)
      local code
      local argv = { "/d", "/c", (repo:gsub("/", "\\")) .. [[\lw.cmd]] }
      for _, a in ipairs(args) do argv[#argv + 1] = a end
      local h = uv.spawn(cmdexe, { args = argv, env = env, cwd = repo, stdio = { nil, stdout, stderr } },
        function(c) code = c end)
      local function rd(_, d) if d then out[#out + 1] = d end end
      stdout:read_start(rd); stderr:read_start(rd)
      uv.run()
      if h and not h:is_closing() then h:close() end
      return code, table.concat(out)
    end

    plant_fakes(0)
    local ver = "7.8.9-test"
    local code, out = run_launcher(sb .. "/good", ver, { "/c", "exit", "7" })
    ok(not out:find("invalid pinned version", 1, true),
      "fake findstr on PATH does not reject a valid version  (" .. out .. ")")
    eq(code, 7, "launcher fetched, verified and forwarded to the pinned binary despite fake tools on PATH")
    ok(uv.fs_stat(sb .. "/good/.lw/cache/lw-" .. ver .. "-" .. asset) ~= nil,
      "pinned binary cached from the local mirror")
    eq(slurp(sb .. "/good/.lw/.gitignore"), "# lw workspace state, machine-local: ignore everything here\n*\n",
      "the launcher writes .lw/.gitignore")

    plant_fakes(1)
    local bcode, bout = run_launcher(sb .. "/bad", "1.0/evil", { "/c", "exit", "0" })
    ok(bcode ~= 0 and bout:find("invalid pinned version", 1, true) ~= nil,
      "an invalid pinned version is still rejected  (" .. tostring(bcode) .. ": " .. bout .. ")")

    paths.rm_rf(sb)
  end
end

print("boot.launcher — launchers retry a failed download, fetch quietly, name the pin (§16.22)")
do
  local bootstrap = require("boot.bootstrap")
  local pin = require("boot.pin")
  local is_win = package.config:sub(1, 1) == "\\"

  -- A local HTTP server that answers the first `fail_first` requests with 503.
  local function flaky_server(body, fail_first)
    local srv = uv.new_tcp()
    assert(srv:bind("127.0.0.1", 0))
    local port = srv:getsockname().port
    local state = { hits = 0 }
    srv:listen(16, function()
      local c = uv.new_tcp(); srv:accept(c)
      local buf = ""
      c:read_start(function(_, data)
        if not data then if not c:is_closing() then c:close() end return end
        buf = buf .. data
        if buf:find("\r\n\r\n", 1, true) then
          c:read_stop()
          state.hits = state.hits + 1
          local resp
          if state.hits <= fail_first then
            resp = "HTTP/1.1 503 Service Unavailable\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
          else
            resp = "HTTP/1.1 200 OK\r\nContent-Length: " .. #body .. "\r\nConnection: close\r\n\r\n" .. body
          end
          c:write(resp, function() c:shutdown(function() if not c:is_closing() then c:close() end end) end)
        end
      end)
    end)
    return port, state, srv
  end

  -- Spawn a launcher and pump the loop until it exits (the server lives in the
  -- same loop, so a plain uv.run() would never return).
  local function run(file, argv, env, cwd)
    local out = {}
    local stdout, stderr = uv.new_pipe(false), uv.new_pipe(false)
    local code
    local h = uv.spawn(file, { args = argv, env = env, cwd = cwd, stdio = { nil, stdout, stderr } },
      function(c) code = c end)
    local function rd(_, d) if d then out[#out + 1] = d end end
    stdout:read_start(rd); stderr:read_start(rd)
    while code == nil do uv.run("once") end
    for _ = 1, 50 do if not uv.run("nowait") then break end end
    if h and not h:is_closing() then h:close() end
    if not stdout:is_closing() then stdout:close() end
    if not stderr:is_closing() then stderr:close() end
    return code, table.concat(out)
  end
  local function base_env(extra)
    local env = {}
    for k, v in pairs(uv.os_environ()) do
      local uk = k:upper()
      if uk ~= "LOOMWORKS_LW" and uk ~= "LOOMWORKS_RELEASE_URL" then env[#env + 1] = k .. "=" .. v end
    end
    for _, kv in ipairs(extra) do env[#env + 1] = kv end
    return env
  end

  local sb = root .. "/tests/.tmp-lwretry"; paths.rm_rf(sb); paths.mkdirp(sb)
  local ver = "5.6.7-test"

  if is_win then
    local sysroot = (os.getenv("SystemRoot") or [[C:\Windows]])
    local cmdexe = sysroot .. [[\System32\cmd.exe]]
    local asset = "lw-windows-x86_64.exe"
    local body = readfile(cmdexe) -- the "pinned host binary": forwarding is observable
    local want = verify.sha256_hex(body)
    local function setup(repo)
      paths.mkdirp(repo)
      local f = assert(io.open(repo .. "/lw.cmd", "wb")); f:write(require("boot.launcher").render("cmd")); f:close()
      f = assert(io.open(repo .. "/lw.pin", "wb"))
      f:write("version=" .. ver .. "\nsha256_" .. asset .. "=" .. want .. "\n"); f:close()
    end

    local port, state, srv = flaky_server(body, 2)
    local repo = sb .. "/ok"; setup(repo)
    local code, out = run(cmdexe, { "/d", "/c", (repo:gsub("/", "\\")) .. [[\lw.cmd]], "/c", "exit", "7" },
      base_env({ "LOOMWORKS_RELEASE_URL=http://127.0.0.1:" .. port }), repo)
    srv:close()
    eq(code, 7, "lw.cmd: two 503s, then success -> fetched, verified and forwarded")
    eq(state.hits, 3, "lw.cmd: three attempts")
    ok(out:find("download attempt 1 failed; retrying", 1, true)
      and out:find("download attempt 2 failed; retrying", 1, true),
      "lw.cmd: each retry is announced  (" .. out .. ")")
    ok(out:find("fetching pinned lw " .. ver .. " (" .. asset .. ") for ", 1, true)
      and out:find("lw.pin...", 1, true), "lw.cmd: the fetch line names the pin")
    ok(not out:find("% Total", 1, true) and not out:find("Dload", 1, true),
      "lw.cmd: no curl progress meter")
    ok(out:match("^[%w%p%s]*$") ~= nil, "lw.cmd: output is ASCII")
    ok(not out:find(" \r?\n") and not out:find(" $"), "lw.cmd: no line ends in a space  ("
      .. out:gsub(" \r?\n", "<SP>|") .. ")")
    -- a second run finds the cached, verified binary and prints nothing of its own
    local code2, out2 = run(cmdexe, { "/d", "/c", (repo:gsub("/", "\\")) .. [[\lw.cmd]], "/c", "exit", "3" },
      base_env({ "LOOMWORKS_RELEASE_URL=http://127.0.0.1:1" }), repo)
    eq(code2, 3, "lw.cmd: cached run forwards")
    eq(out2, "", "lw.cmd: a cached run adds no output")

    local port2, state2, srv2 = flaky_server(body, 99)
    local repo2 = sb .. "/fail"; setup(repo2)
    local code3, out3 = run(cmdexe, { "/d", "/c", (repo2:gsub("/", "\\")) .. [[\lw.cmd]], "/c", "exit", "0" },
      base_env({ "LOOMWORKS_RELEASE_URL=http://127.0.0.1:" .. port2 }), repo2)
    srv2:close()
    ok(code3 ~= 0, "lw.cmd: a download that keeps failing exits non-zero")
    eq(state2.hits, 3, "lw.cmd: gives up after three attempts")
    ok(out3:find("download failed after 3 attempts", 1, true) ~= nil,
      "lw.cmd: says the attempts were exhausted  (" .. out3 .. ")")
    ok(not out3:find(" \r?\n") and not out3:find(" $"), "lw.cmd: failure lines end without a space")
    ok(not uv.fs_stat(repo2 .. "/.lw/cache/lw-" .. ver .. "-" .. asset)
      and not uv.fs_stat(repo2 .. "/.lw/cache/lw-" .. ver .. "-" .. asset .. ".dl"),
      "lw.cmd: nothing left in the cache")
  else
    local asset = assert(pin.detect_asset())
    local body = "#!/bin/sh\nexit 7\n"
    local want = verify.sha256_hex(body)
    local sh = require("boot.exe").resolve("sh")
    local function setup(repo)
      paths.mkdirp(repo)
      local f = assert(io.open(repo .. "/lw.sh", "wb")); f:write(require("boot.launcher").render("sh")); f:close()
      f = assert(io.open(repo .. "/lw.pin", "wb"))
      f:write("version = " .. ver .. "\nsha256_" .. asset .. " = " .. want .. "\n"); f:close()
    end
    local port, state, srv = flaky_server(body, 2)
    local repo = sb .. "/ok"; setup(repo)
    local code, out = run(sh, { repo .. "/lw.sh" },
      base_env({ "LOOMWORKS_RELEASE_URL=http://127.0.0.1:" .. port }), repo)
    srv:close()
    eq(code, 7, "lw.sh: two 503s, then success -> fetched, verified and exec'd")
    eq(state.hits, 3, "lw.sh: three attempts")
    ok(out:find("download attempt 1 failed; retrying", 1, true)
      and out:find("download attempt 2 failed; retrying", 1, true),
      "lw.sh: each retry is announced  (" .. out .. ")")
    ok(out:find("fetching pinned lw " .. ver .. " (" .. asset .. ") for " .. repo, 1, true) ~= nil,
      "lw.sh: the fetch line names the pin")
    ok(not out:find("% Total", 1, true) and not out:find("Dload", 1, true), "lw.sh: no progress meter")
    local code2, out2 = run(sh, { repo .. "/lw.sh" }, base_env({}), repo)
    eq(code2, 7, "lw.sh: cached run execs")
    eq(out2, "", "lw.sh: a cached run adds no output")

    local port2, state2, srv2 = flaky_server(body, 99)
    local repo2 = sb .. "/fail"; setup(repo2)
    local code3, out3 = run(sh, { repo2 .. "/lw.sh" },
      base_env({ "LOOMWORKS_RELEASE_URL=http://127.0.0.1:" .. port2 }), repo2)
    srv2:close()
    ok(code3 ~= 0, "lw.sh: a download that keeps failing exits non-zero")
    eq(state2.hits, 3, "lw.sh: gives up after three attempts")
    ok(out3:find("download failed after 3 attempts", 1, true) ~= nil,
      "lw.sh: says the attempts were exhausted  (" .. out3 .. ")")
    ok(not uv.fs_stat(repo2 .. "/.lw/cache/lw-" .. ver .. "-" .. asset), "lw.sh: nothing left in the cache")
  end
  paths.rm_rf(sb)
end

print("interrupts: lw.cmd adds no batch prompt; the redirect waits for the pinned host (§16.22/§16.23)")
do
  local launcher = require("boot.launcher")
  local exe = require("boot.exe")

  -- Static: every line of lw.cmd that runs lw has `& call :status` right after lw. On
  -- Ctrl-C / Ctrl-Break, cmd.exe (sharing lw's console) would otherwise ask
  -- "Terminate batch job (Y/N)?" at its next batch line and wait on the
  -- console after lw already cleaned up and exited 130; a `call` on the same
  -- line clears that pending interrupt. `:status` returns the errorlevel as is.
  local lines, runs, bare = {}, 0, {}
  for line in (launcher.LW_CMD .. "\n"):gmatch("([^\n]*)\n") do
    lines[#lines + 1] = line
    if line:match('^%s*"%%PINBIN%%"') or line:match('^%s*"%%LOOMWORKS_LW%%"') then
      runs = runs + 1
      -- (the pinned run also exits on that line, §16.22 *Rewritten while it runs*)
      if not (line:match(" & call :status$") or line:match(" & call :status & call exit /b %%%%ERRORLEVEL%%%%$")) then
        bare[#bare + 1] = line
      end
    end
  end
  eq(runs, 2, "lw.cmd runs lw on two lines (pinned binary, LOOMWORKS_LW override)")
  ok(#bare == 0, "every line that runs lw ends in `& call :status`" ..
    (#bare > 0 and (" -- " .. table.concat(bare, " | ")) or ""))
  local status_body
  for i, line in ipairs(lines) do
    if line == ":status" then status_body = lines[i + 1] end
  end
  eq(status_body, "exit /b", "lw.cmd `:status` is a bare `exit /b` (keeps lw's exit status)")

  -- A luvi app that runs `boot.exe.run_in_place(<args...>)` — the redirect's
  -- re-exec — then records its status and whether the child's cleanup marker
  -- existed by then, and exits with that status.
  local function write_helper(dir)
    paths.mkdirp(dir)
    local f = assert(io.open(dir .. "/main.lua", "wb"))
    f:write([[
package.path = os.getenv("LW_TEST_ROOT") .. "/lua/?.lua;" .. package.path
local argv = { ... }
local prog = table.remove(argv, 1)
local code = require("boot.exe").run_in_place(prog, argv)
local m = io.open(os.getenv("FAKE_MARKER"), "rb")
local f = assert(io.open(os.getenv("HELPER_RESULT"), "wb"))
f:write("code=" .. tostring(code) .. " marker=" .. (m and "yes" or "no")); f:close()
if m then m:close() end
os.exit(code or 1)
]]); f:close()
  end

  -- Run `file args` to completion (at most `limit` s), output to a log file.
  local function sync(file, args, env, cwd, limit)
    local logf = cwd .. "/sync.log"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local done, code = false, nil
    local h = uv.spawn(file, { args = args, env = env, cwd = cwd, stdio = { nil, fd, fd } },
      function(c) code = c; done = true end)
    if h then
      local t = uv.new_timer()
      t:start((limit or 90) * 1000, 0, function() if not done then pcall(uv.process_kill, h, "sigkill") end end)
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
    end
    uv.fs_close(fd)
    return code, slurp(logf) or ""
  end

  local function clean_env(extra)
    local env = {}
    local drop = { LOOMWORKS_LW = true, LOOMWORKS_RELEASE_URL = true, LOOMWORKS_PINNED = true,
      LW_ROOT = true, LOOMWORKS_LAUNCHER = true, FAKE_MARKER = true, HELPER_RESULT = true }
    for k, v in pairs(uv.os_environ()) do
      if not drop[k:upper()] then env[#env + 1] = k .. "=" .. v end
    end
    for _, kv in ipairs(extra) do env[#env + 1] = kv end
    return env
  end

  local sb = root .. "/tests/.tmp-interrupt"; paths.rm_rf(sb); paths.mkdirp(sb)
  write_helper(sb .. "/helper")
  local result = sb .. "/helper-result"

  if package.config:sub(1, 1) == "\\" then
    -- Dynamic (Windows): a real console. tests/fixtures/console_ctrl/driver.cs
    -- runs a command line in a new console and sends it CTRL_C_EVENT /
    -- CTRL_BREAK_EVENT like a key press; fakelw.cs stands in for lw (handles
    -- the event, writes a cleanup marker, exits 130). Both are compiled with
    -- the .NET Framework's csc.exe, present on Windows.
    local sysroot = os.getenv("SystemRoot") or [[C:\Windows]]
    local csc = sysroot .. [[\Microsoft.NET\Framework64\v4.0.30319\csc.exe]]
    local wsb = sb:gsub("/", "\\")
    local fx = (root .. "/tests/fixtures/console_ctrl/"):gsub("/", "\\")
    local built = uv.fs_stat(csc) ~= nil
    if built then
      for _, n in ipairs({ "driver", "fakelw" }) do
        local c, out = sync(csc, { "-nologo", "-out:" .. wsb .. "\\" .. n .. ".exe", fx .. n .. ".cs" },
          clean_env({}), sb)
        built = built and c == 0
        if c ~= 0 then print("  csc " .. n .. ": " .. out) end
      end
    end
    if not built then
      print("  skip: csc.exe unavailable -- console interrupt tests not run")
    else
      local asset = "lw-windows-x86_64.exe"
      local fake = wsb .. "\\fakelw.exe"
      local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
      local body = readfile(sb .. "/fakelw.exe")
      do local f = assert(io.open(mirror .. "/" .. asset, "wb")); f:write(body); f:close() end
      local repo = sb .. "/repo"; paths.mkdirp(repo)
      do local f = assert(io.open(repo .. "/lw.cmd", "wb")); f:write(launcher.render("cmd")); f:close() end
      do local f = assert(io.open(repo .. "/lw.pin", "wb"))
         f:write("version=7.8.9-test\nsha256_" .. asset .. "=" .. verify.sha256_hex(body) .. "\n"); f:close() end
      do local f = assert(io.open(sb .. "/plain.cmd", "wb"))
         f:write('@echo off\r\n"%~dp0fakelw.exe" %*\r\nexit /b %ERRORLEVEL%\r\n'); f:close() end
      local cmdexe = '"' .. sysroot .. [[\System32\cmd.exe"]]
      local wrepo = repo:gsub("/", "\\")

      -- Send `ev` to a new console running `cmdline`; the parsed report.
      local function drive(tag, ev, cmdline, extra)
        local marker = wsb .. "\\m-" .. tag
        os.remove(result)
        sync(sb .. "/driver.exe", { tostring(ev), marker, cmdline }, clean_env(extra or {}), sb, 120)
        local rep = slurp(marker .. ".report") or ""
        local r = { raw = rep }
        for k, v in rep:gmatch("(%w+)=([^\r\n]*)") do if r[k] == nil then r[k] = v end end
        return r
      end
      local env = { "LOOMWORKS_RELEASE_URL=" .. mirror }
      local function check(cond, name, r)
        ok(cond, name .. (cond and "" or ("  (" .. (r.raw:gsub("\r?\n", " | ")) .. ")")))
      end

      -- Control: a plain batch that runs the stand-in DOES get the prompt, so
      -- the harness can see it (otherwise the checks below prove nothing).
      local c = drive("plain", 0, cmdexe .. ' /d /s /c ""' .. wsb .. '\\plain.cmd" run"')
      check(c.cleanup == "ev=0" and c.prompt == "1" and c.exited == "0",
        "control: a plain batch leaves cmd.exe asking \"Terminate batch job (Y/N)?\"", c)

      for _, ev in ipairs({ 0, 1 }) do
        local what = ev == 0 and "Ctrl-C" or "Ctrl-Break"
        local r = drive("pin" .. ev, ev, cmdexe .. ' /d /s /c ""' .. wrepo .. '\\lw.cmd" run x"', env)
        check(r.cleanup == "ev=" .. ev, "lw.cmd, " .. what .. ": the pinned lw got the event and cleaned up", r)
        check(r.prompt == "0" and r.exited == "1" and r.code == "130",
          "lw.cmd, " .. what .. ": no batch prompt; the launcher exits with lw's 130", r)
      end
      local k = drive("pink", 0, cmdexe .. ' /d /k ""' .. wrepo .. '\\lw.cmd" run x"', env)
      check(k.cleanup == "ev=0" and k.prompt == "0" and k.raw:find(">\n", 1, true) ~= nil,
        "lw.cmd in an interactive cmd.exe, Ctrl-C: back at the command prompt, no batch prompt", k)
      local o = drive("ovr", 0, cmdexe .. ' /d /s /c ""' .. wrepo .. '\\lw.cmd" run x"', { "LOOMWORKS_LW=" .. fake })
      check(o.cleanup == "ev=0" and o.prompt == "0" and o.exited == "1" and o.code == "130",
        "lw.cmd with LOOMWORKS_LW, Ctrl-C: no batch prompt; exits 130", o)

      -- The redirect (§16.23): a host that re-execs the pinned host shares its
      -- console; it must outlive the child's cleanup and exit with its status.
      for _, ev in ipairs({ 0, 1 }) do
        local what = ev == 0 and "Ctrl-C" or "Ctrl-Break"
        local r = drive("redir" .. ev, ev, '"' .. uv.exepath() .. '" helper -- "' .. fake .. '"',
          { "LW_TEST_ROOT=" .. root, "HELPER_RESULT=" .. result })
        check(r.cleanup == "ev=" .. ev and r.exited == "1" and r.code == "130",
          "redirect, " .. what .. ": the re-exec'ing host exits 130, after the pinned host", r)
        eq(slurp(result), "code=130 marker=yes",
          "redirect, " .. what .. ": it waited for the pinned host's cleanup")
      end
    end
  else
    -- Dynamic (POSIX): an interrupt addressed to the re-exec'ing host alone
    -- (kill -INT <pid>, a supervisor's SIGTERM) is forwarded to the pinned
    -- host, whose cleanup the host waits for before exiting with its status.
    local sh = assert(exe.resolve("sh"))
    local marker = sb .. "/m-posix"
    local script = 'echo started > "$FAKE_MARKER.started"; ' ..
      'trap \'sleep 0.3; echo cleaned > "$FAKE_MARKER"; exit 130\' INT TERM; ' ..
      'i=0; while [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done'
    local function helper_run(child_args, sig)
      os.remove(marker); os.remove(marker .. ".started"); os.remove(result)
      local env = clean_env({ "LW_TEST_ROOT=" .. root, "HELPER_RESULT=" .. result, "FAKE_MARKER=" .. marker })
      local args = { "helper", "--", sh }
      for _, a in ipairs(child_args) do args[#args + 1] = a end
      local done, code, signal = false, nil, nil
      local h = uv.spawn(uv.exepath(), { args = args, env = env, cwd = sb },
        function(c, s) code, signal, done = c, s, true end)
      if not h then return nil end
      local t = uv.new_timer()
      t:start(30000, 0, function() if not done then pcall(uv.process_kill, h, "sigkill") end end)
      if sig then
        local waited = 0
        while not uv.fs_stat(marker .. ".started") and waited < 10000 and not done do
          uv.sleep(50); waited = waited + 50
        end
        uv.sleep(200)
        pcall(uv.process_kill, h, sig)
      end
      while not done do uv.run("once") end
      t:stop(); t:close(); h:close()
      return code, signal
    end
    for _, sig in ipairs({ "sigint", "sigterm" }) do
      local code, signal = helper_run({ "-c", script }, sig)
      eq(code, 130, "redirect, " .. sig .. " to the re-exec'ing host: it exits 130  (signal " .. tostring(signal) .. ")")
      eq(slurp(result), "code=130 marker=yes", "redirect, " .. sig .. ": forwarded, and it waited for the cleanup")
    end
    local code = helper_run({ "-c", "kill -TERM $$" })
    eq(code, 143, "redirect: a pinned host killed by a signal is reported as 128+signal")
  end
  paths.rm_rf(sb)
end

print("SECURITY — malicious lw.pin version cannot redirect the fetch or rm outside cache")
do
  local pin = require("boot.pin")
  local bootstrap = require("boot.bootstrap")

  -- valid_version whitelist (the trust boundary)
  ok(pin.valid_version("0.1.0"), "accepts 0.1.0")
  ok(pin.valid_version("0.0.0-test"), "accepts a prerelease tag")
  ok(pin.valid_version("1.2.3+build.5"), "accepts build metadata")
  ok(not pin.valid_version("/../../../attacker/evil/releases/download/v1"),
    "rejects a path-traversal version")
  ok(not pin.valid_version("1..2"), "rejects `..`")
  ok(not pin.valid_version("1.0\\evil"), "rejects a backslash")
  ok(not pin.valid_version("1 0"), "rejects whitespace")
  ok(not pin.valid_version(""), "rejects empty")
  ok(not pin.valid_version("../x"), "rejects a leading ../")

  -- pin.parse refuses a malicious version outright (never yields it downstream)
  local evil = "version = /../../../../attacker/evil/releases/download/v1\n" ..
    "sha256_lw-linux-x86_64 = " .. string.rep("a", 64) .. "\n"
  ok(select(1, pin.parse(evil)) == nil, "pin.parse refuses a traversal version")
  ok(select(1, pin.parse("version = a\\b\n")) == nil, "pin.parse refuses a backslash version")
  ok(select(1, pin.parse("version = a b\n")) == nil, "pin.parse refuses a whitespace version")

  -- A committed malicious lw.pin: pin.read -> nil, so the redirect makes no fetch
  local sb = root .. "/tests/.tmp-sec"; paths.rm_rf(sb); paths.mkdirp(sb)
  do local f = assert(io.open(sb .. "/lw.pin", "wb")); f:write(evil); f:close() end
  ok(pin.read(sb) == nil, "pin.read refuses a malicious committed pin")
  eq(pin.decide({ command = "build", pin = pin.read(sb), self_version = "9.9.9" }),
    "no-pin", "redirect refuses: a malicious pin yields no redirect (no fetch)")

  -- versioned_base never emits a traversal URL
  ok(not pcall(update.versioned_base, "/../../evil", { url = update.DEFAULT_RELEASE_URL }),
    "versioned_base errors on a traversal version (URL never built)")

  -- ensure_version / ensure_host_binary refuse BEFORE any fetch or rm: a victim
  -- dir OUTSIDE .nvim/cache survives (deletion-safety).
  local repo = sb .. "/repo"; paths.mkdirp(repo .. "/.nvim/cache")
  local victim = sb .. "/victim"; paths.mkdirp(victim)
  do local f = assert(io.open(victim .. "/keep.txt", "wb")); f:write("KEEP"); f:close() end
  uv.os_setenv("LOOMWORKS_RELEASE_URL", sb .. "/mirror")
  local d, e = update.ensure_version("../../victim",
    { root = repo, bundle_sha256 = string.rep("a", 64) })
  ok(d == nil and type(e) == "string", "ensure_version refuses a traversal version")
  ok(uv.fs_stat(victim .. "/keep.txt") ~= nil,
    "victim dir OUTSIDE .nvim/cache is untouched (no traversal rm)")
  local b, be = update.ensure_host_binary("x/../../evil", "lw-linux-x86_64",
    string.rep("a", 64), repo .. "/.nvim/cache/x")
  ok(b == nil and type(be) == "string", "ensure_host_binary refuses a traversal version")

  -- authoring refuses a bad version too
  ok(select(1, bootstrap.fetch_hashes("/../../evil")) == nil,
    "fetch_hashes refuses a bad version (no SHA256SUMS fetch)")

  paths.rm_rf(sb)
end

print("boot.paths — version_gt semver ordering (pre-releases below releases, §16.29)")
do
  ok(paths.version_gt("0.2.0", "0.2.0-beta.1"), "a full release > its pre-release")
  ok(not paths.version_gt("0.2.0-beta.1", "0.2.0"), "a pre-release < its release")
  ok(paths.version_gt("0.2.0-beta.2", "0.2.0-beta.1"), "beta.2 > beta.1 (numeric identifier)")
  ok(paths.version_gt("0.2.0-beta.10", "0.2.0-beta.2"), "beta.10 > beta.2 (numeric, not lexical)")
  ok(paths.version_gt("0.2.0-rc.1", "0.2.0-beta.1"), "rc > beta (lexical identifier)")
  ok(paths.version_gt("1.10.0", "1.9.0"), "1.10.0 > 1.9.0 (numeric core, not lexical)")
  ok(paths.version_gt("0.2.0", "0.1.9"), "a higher core wins")
  ok(not paths.version_gt("0.2.0", "0.2.0"), "equal is not strictly greater")
  ok(paths.version_gt("0.2.0", "0.2.0-rc.1+build.7"), "build metadata ignored; pre-release still lower")
end

print("boot.paths — installed_releases ranks and filters the data dir's bundles")
do
  -- Only real `lua-<release version>` bundle directories are listed and ranked
  -- (a pre-release directly below its release); foreign lua-* folders and
  -- links/junctions never are. Nothing here deletes anything.
  local win = package.config:sub(1, 1) == "\\"
  local sb = paths.norm(root .. "/tests/.tmp-relorder"); paths.rm_rf(sb)
  local home, outside = sb .. "/home", sb .. "/outside"
  local function put(p, body)
    paths.mkdirp((p:gsub("/[^/]*$", "")))
    local f = assert(io.open(p, "wb")); f:write(body or "x"); f:close()
  end
  local function bundle(d) put(d .. "/loomworks/cli.lua", "return {}\n") end
  bundle(home .. "/lua-0.1.0"); bundle(home .. "/lua-0.2.0-beta.1"); bundle(home .. "/lua-0.2.0")
  put(home .. "/lua-language-server/bin/lua-language-server", "binary")
  put(home .. "/lua-5.4.6/src/lua.c", "int main(){}")        -- ranks above 0.2.0 by version
  bundle(home .. "/lua-9.9.9-rc..1")                          -- unsafe version
  bundle(home .. "/lua-1.0.0+meta")                           -- not a strict release version
  bundle(outside .. "/lua-7.7.7")
  local linked = uv.fs_symlink(outside .. "/lua-7.7.7", home .. "/lua-7.7.7", win and { junction = true } or { dir = true })
  local old_env = uv.os_getenv("LOOMWORKS_DATA_DIR")
  uv.os_setenv("LOOMWORKS_DATA_DIR", home)
  local okp, perr = pcall(function()
    local vers = {}
    for _, r in ipairs(paths.installed_releases()) do vers[#vers + 1] = r.ver end
    eq(table.concat(vers, ","), "0.2.0,0.2.0-beta.1,0.1.0",
      "only real lua-<release> bundle directories are listed, pre-release below its release")
    eq(paths.newest_release_root(), home .. "/lua-0.2.0", "a foreign lua-5.4.6 never ranks as newest")
    ok(paths.is_release_version("0.2.0-beta.1") and paths.is_release_version("1.2.3"),
      "strict release versions accepted")
    ok(not paths.is_release_version("5.4") and not paths.is_release_version("language-server")
      and not paths.is_release_version("1.0.0+meta") and not paths.is_release_version("1.0.0-rc..1"),
      "anything else refused")
  end)
  if old_env then uv.os_setenv("LOOMWORKS_DATA_DIR", old_env) else uv.os_unsetenv("LOOMWORKS_DATA_DIR") end
  if linked then uv.fs_unlink(home .. "/lua-7.7.7"); pcall(uv.fs_rmdir, home .. "/lua-7.7.7") end
  if not okp then error(perr, 0) end
  paths.rm_rf(sb)
end

print("boot.update — channel resolution precedence + validation (§16.29)")
do
  local sb = root .. "/tests/.tmp-channel"; paths.rm_rf(sb); paths.mkdirp(sb)
  -- Sandbox the CONFIG dir so read_config reads our file, not the user's.
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_CHANNEL", "")  -- start unset
  local function put_cfg(body)
    paths.mkdirp((paths.config_file():gsub("/[^/]*$", "")))
    local f = assert(io.open(paths.config_file(), "wb")); f:write(body); f:close()
  end

  eq(update.resolve_channel({}), "stable", "default channel is stable")
  put_cfg('{"channel":"unstable"}')
  eq(update.resolve_channel({}), "unstable", "config `channel` is read")
  uv.os_setenv("LOOMWORKS_CHANNEL", "stable")
  eq(update.resolve_channel({}), "stable", "LOOMWORKS_CHANNEL overrides config")
  eq(update.resolve_channel({ channel = "unstable" }), "unstable", "opts.channel overrides env")

  uv.os_setenv("LOOMWORKS_CHANNEL", "")
  local c, e = update.resolve_channel({ channel = "bogus" })
  ok(c == nil and type(e) == "string" and e:find("unknown update channel", 1, true) ~= nil,
    "unknown channel rejected with a clear error")
  put_cfg('{"channel":"weird"}')
  ok(select(1, update.resolve_channel({})) == nil, "unknown channel from config rejected")
  paths.rm_rf(sb)
end

print("boot.update — `self-update --channel` persists the channel (§16.29, v0.1.40-beta.2)")
do
  -- The beta.1 field test: `lw self-update --channel unstable` applied to that
  -- run only, so `lw --version` then said `channel: stable`. The flag now
  -- saves the channel (the same key `lw settings set channel` writes).
  local sb = root .. "/tests/.tmp-channel-persist"; paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_CHANNEL", "")
  local okp = type(update.persist_channel) == "function"
  ok(okp, "update.persist_channel exists")
  if okp then
    local r, e = update.persist_channel("unstable")
    ok(r and r.changed == true and r.channel == "unstable", "persist unstable: changed  (" .. tostring(e) .. ")")
    eq(paths.read_config().channel, "unstable", "the config file holds channel=unstable")
    eq(update.resolve_channel({}), "unstable", "later runs resolve the saved channel")
    local r2 = update.persist_channel("unstable")
    ok(r2 and r2.changed == false, "persisting the same channel again changes nothing")
    -- Other settings survive the write.
    local cfg = paths.read_config(); cfg["release-url"] = "file:///mirror"
    ok(paths.write_config(cfg), "write_config writes the settings")
    local r3 = update.persist_channel("stable")
    ok(r3 and r3.changed == true and r3.previous == "unstable", "switch back to stable")
    eq(paths.read_config()["release-url"], "file:///mirror", "other settings are kept")
    eq(paths.read_config().channel, "stable", "channel=stable saved")
    uv.os_setenv("LOOMWORKS_CHANNEL", "unstable")
    eq(update.resolve_channel({}), "unstable", "LOOMWORKS_CHANNEL still overrides the saved channel")
    uv.os_setenv("LOOMWORKS_CHANNEL", "")
    local bad, berr = update.persist_channel("bogus")
    ok(bad == nil and tostring(berr):find("unknown update channel", 1, true) ~= nil,
      "an unknown channel is refused and nothing is written")
    eq(paths.read_config().channel, "stable", "the saved channel is unchanged after a refusal")
  end
  paths.rm_rf(sb)
end

print("host — `lw self-update --channel unstable` saves it once the update completes; `lw version` then shows it")
do
  local sb = root .. "/tests/.tmp-channel-e2e"; paths.rm_rf(sb); paths.mkdirp(sb)
  local env = {}
  local override = { LOCALAPPDATA = sb, XDG_DATA_HOME = sb, APPDATA = sb, XDG_CONFIG_HOME = sb,
    LOOMWORKS_RELEASE_URL = sb .. "/no-mirror", LOOMWORKS_CHANNEL = "" }
  for k, v in pairs(uv.os_environ()) do
    if override[k] == nil and k ~= "LOOMWORKS_LUA" and k ~= "LOOMWORKS_LW" and k ~= "LOOMWORKS_PINNED" then
      env[#env + 1] = k .. "=" .. v
    end
  end
  for k, v in pairs(override) do env[#env + 1] = k .. "=" .. v end
  local function host(args)
    local logf = sb .. "/out.txt"
    local fd = assert(uv.fs_open(logf, "w", 420))
    local done, code = false, nil
    local argv = { "lua", "--" }
    for _, a in ipairs(args) do argv[#argv + 1] = a end
    local h = uv.spawn(uv.exepath(), { args = argv, cwd = root, env = env, stdio = { nil, fd, fd } },
      function(c) code = c; done = true end)
    if h then
      while not done do uv.run("once") end
      h:close()
    end
    uv.fs_close(fd)
    return code, slurp(logf) or ""
  end
  -- The child's settings file (config dir = sb on every OS here).
  local function saved_channel()
    local body = slurp(sb .. "/loomworks/config.json")
    local cfg = body and json.decode(body)
    return type(cfg) == "table" and cfg.channel or nil
  end
  -- A self-update that fails (here: the mirror has no release) saves nothing:
  -- the user is never recorded on a channel the update did not reach.
  local fcode, fout = host({ "self-update", "--channel", "unstable" })
  eq(fcode, 1, "a failed self-update exits 1  (" .. fout .. ")")
  ok(not fout:find("update channel set to", 1, true),
    "a failed self-update does not claim to set the channel  (got " .. fout .. ")")
  ok(fout:find("The update channel was not changed.", 1, true) ~= nil,
    "a failed self-update says the channel was not changed  (got " .. fout .. ")")
  eq(saved_channel(), nil, "a failed self-update leaves the channel setting unsaved")
  -- A self-update that completes (here: an exact --version on a source run,
  -- which is left in place by design) saves the channel.
  local code, out = host({ "self-update", "--channel", "unstable", "--version", "0.0.1" })
  eq(code, 0, "a completed self-update exits 0  (" .. out .. ")")
  ok(out:find("update channel set to unstable", 1, true) ~= nil,
    "self-update --channel says the channel was set  (exit " .. tostring(code) .. ": " .. out .. ")")
  eq(saved_channel(), "unstable", "the channel is saved once the self-update completed")
  local _, vout = host({ "version" })
  ok(vout:find("channel: unstable", 1, true) ~= nil, "lw version shows the saved channel  (got " .. vout .. ")")
  local _, again = host({ "self-update", "--channel", "unstable", "--version", "0.0.1" })
  ok(again:find("update channel is already unstable", 1, true) ~= nil, "re-running says it is already set")
  local _, failed_switch = host({ "self-update", "--channel=stable" })
  ok(not failed_switch:find("update channel set to", 1, true), "a failed switch to stable saves nothing")
  eq(saved_channel(), "unstable", "a failed switch keeps the previously saved channel")
  local bcode, bout = host({ "self-update", "--channel", "bogus" })
  ok(bcode == 2 and bout:find("unknown update channel", 1, true) ~= nil,
    "an unknown channel is a usage error (exit 2)  (got " .. tostring(bcode) .. ")")
  eq(saved_channel(), "unstable", "a refused channel leaves the setting")
  local _, sout = host({ "self-update", "--channel=stable", "--version=0.0.1" })
  ok(sout:find("update channel set to stable", 1, true) ~= nil, "--channel=stable switches back")
  eq(saved_channel(), "stable", "the switch back is saved")
  -- Usage errors are exit 2 under the development facility too: the flags are
  -- checked before "self-update does not apply to a development source" (exit 1).
  env[#env + 1] = "LOOMWORKS_LUA=" .. root .. "/lua"
  local ncode, nout = host({ "self-update", "--no-host" })
  ok(ncode == 2 and nout:find("--no-host is no longer accepted", 1, true) ~= nil,
    "dev facility: --no-host is a usage error (exit 2)  (got " .. tostring(ncode) .. ": " .. nout .. ")")
  local vcode = host({ "self-update", "--version", "x..y" })
  eq(vcode, 2, "dev facility: a bad --version is a usage error (exit 2)")
  local dcode, dout = host({ "self-update" })
  ok(dcode == 1 and dout:find("development source", 1, true) ~= nil,
    "dev facility: a valid self-update still refuses (exit 1)  (got " .. tostring(dcode) .. ")")
  paths.rm_rf(sb)
end

print("boot.update — the version line marks a prerelease bundle")
do
  local line = update.version_line({ host_version = 1, release_version = "0.1.40-beta.1",
    source = "release", bundle = "0.1.40-beta.1" }, "stable")
  ok(line:find("bundle: 0.1.40-beta.1 (prerelease) | channel: stable", 1, true) ~= nil,
    "prerelease bundle is marked  (got " .. line .. ")")
  local rline = update.version_line({ host_version = 1, release_version = "0.1.39",
    source = "release", bundle = "0.1.39" }, "stable")
  ok(rline:find("bundle: 0.1.39 | channel", 1, true) ~= nil, "a release bundle is not marked  (got " .. rline .. ")")
  local dline = update.version_line({ host_version = 1, source = "dev", bundle = "dev (C:/src/x-1)" }, "stable")
  ok(not dline:find("prerelease", 1, true), "a dev source is never marked  (got " .. dline .. ")")
end

print("boot.update — unstable resolution picks newest non-draft (incl. pre-release)")
do
  local sb = root .. "/tests/.tmp-unstable"; paths.rm_rf(sb); paths.mkdirp(sb)
  local api = sb .. "/releases.json"
  local function put(p, body) local f = assert(io.open(p, "wb")); f:write(body); f:close() end
  -- Newest-first, as the API returns it: a draft on top must be skipped, and a
  -- pre-release IS eligible (that is what unstable means).
  put(api, '[{"draft":true,"tag_name":"v9.9.9"},'
    .. '{"draft":false,"prerelease":true,"tag_name":"v0.2.0-beta.1"},'
    .. '{"draft":false,"prerelease":false,"tag_name":"v0.2.0"}]')
  local saved = update.RELEASES_API_URL
  update.RELEASES_API_URL = api  -- bare path -> download.fetch reads it locally
  local ver, e = update.resolve_unstable_version()
  eq(ver, "0.2.0",
    "highest NON-draft version (draft skipped; a pre-release orders below its release)"
    .. (e and (" — " .. e) or ""))

  -- Publish order is NOT version order: a stable v0.1.43 cut after the
  -- v0.1.44-beta.1 pre-release sits first in the API list, yet unstable must
  -- still pick the highest version (§16.29) — never move users DOWN. A higher
  -- draft is still ignored.
  put(api, '[{"draft":false,"prerelease":false,"tag_name":"v0.1.43"},'
    .. '{"draft":true,"prerelease":true,"tag_name":"v0.1.45-beta.1"},'
    .. '{"draft":false,"prerelease":true,"tag_name":"v0.1.44-beta.1"},'
    .. '{"draft":false,"prerelease":true,"tag_name":"v0.1.43-beta.16"}]')
  local hv, he = update.resolve_unstable_version()
  eq(hv, "0.1.44-beta.1",
    "unstable picks the highest version, not the first listed" .. (he and (" — " .. he) or ""))
  -- An unsafe tag anywhere in the list still fails the whole query.
  put(api, '[{"draft":false,"tag_name":"v0.1.44"},{"draft":false,"tag_name":"v../../evil"}]')
  local uv, ue = update.resolve_unstable_version()
  ok(uv == nil and type(ue) == "string" and ue:find("unsafe", 1, true) ~= nil,
    "an unsafe tag later in the list still fails the query")

  put(api, '[{"draft":false,"tag_name":"v../../evil"}]')
  local bad, be = update.resolve_unstable_version()
  ok(bad == nil and type(be) == "string" and be:find("unsafe", 1, true) ~= nil,
    "a traversing/malformed API tag is rejected before any URL is built")

  put(api, '[]')
  ok(select(1, update.resolve_unstable_version()) == nil, "an empty release list is a clean error")

  update.RELEASES_API_URL = saved
  paths.rm_rf(sb)
end

print("boot.update — resolve_newest_version peeks a version without downloading a bundle (§16.31)")
do
  local sb = root .. "/tests/.tmp-newest"; paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("LOCALAPPDATA", sb); uv.os_setenv("XDG_DATA_HOME", sb)
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_CHANNEL", "")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  local function put(p, body) local f = assert(io.open(p, "wb")); f:write(body); f:close() end

  local savedOrigin, savedApi = update.DEFAULT_RELEASE_URL, update.RELEASES_API_URL
  -- stable base = a flat mirror whose signed list names 0.0.0-test's descriptor
  local flat = sb .. "/flat"; paths.mkdirp(flat)
  do
    local priv = require("openssl").pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
    local sums = verify.sha256_hex("d") .. "  lw-0.0.0-test-descriptor.json\n"
    put(flat .. "/SHA256SUMS", sums); put(flat .. "/SHA256SUMS.sig", priv:sign(sums, "sha256"))
  end
  update.DEFAULT_RELEASE_URL = flat

  -- stable: the version the base's signed SHA256SUMS names (no executable fetch).
  eq(update.resolve_newest_version({}), "0.0.0-test",
    "stable resolves the signed list's version without downloading anything")

  -- unstable: newest release the API names (pre-releases included), API reused.
  local api = sb .. "/releases.json"
  put(api, '[{"draft":false,"prerelease":true,"tag_name":"v0.3.0-rc.1"}]')
  update.RELEASES_API_URL = api
  eq(update.resolve_newest_version({ channel = "unstable" }), "0.3.0-rc.1",
    "unstable reuses the releases API (pre-release included)")

  -- a release-url override supersedes the channel: peek the mirror manifest,
  -- never the API (point the API at a missing file to prove it is untouched).
  update.RELEASES_API_URL = sb .. "/nonexistent.json"
  eq(update.resolve_newest_version({ channel = "unstable", url = flat }),
    "0.0.0-test", "an override reads the mirror's signed list, not the API")

  -- offline / missing manifest is a clean error (the caller degrades silently).
  update.DEFAULT_RELEASE_URL = sb .. "/no-such-mirror"
  ok(select(1, update.resolve_newest_version({})) == nil,
    "a missing SHA256SUMS is a clean error, not a crash")

  update.DEFAULT_RELEASE_URL = savedOrigin
  update.RELEASES_API_URL = savedApi
  paths.rm_rf(sb)
end

print("boot.update — resolve_target: the channel's newest release, channel_overridden (§16.29)")
do
  local sb = root .. "/tests/.tmp-target"; paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("LOCALAPPDATA", sb); uv.os_setenv("XDG_DATA_HOME", sb)
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")  -- NO override, so the channel applies
  uv.os_setenv("LOOMWORKS_CHANNEL", "")
  local function put(p, body) local f = assert(io.open(p, "wb")); f:write(body); f:close() end
  local api = sb .. "/releases.json"
  put(api, '[{"draft":false,"prerelease":true,"tag_name":"v0.3.0-rc.1"}]')
  local savedOrigin, savedApi = update.DEFAULT_RELEASE_URL, update.RELEASES_API_URL
  update.DEFAULT_RELEASE_URL = (FX:gsub("/$", ""))
  update.RELEASES_API_URL = api

  local t, terr = update.resolve_target({ channel = "unstable" })
  eq(t and t.version, "0.3.0-rc.1", "unstable: the API-named pre-release" .. (terr and (" — " .. terr) or ""))
  eq(t and t.channel_overridden, nil, "unstable without an override flags no ignored channel")

  -- A release-url override supersedes the channel: the mirror is read, never the API.
  local flat = sb .. "/flat"; paths.mkdirp(flat)
  do
    local priv = require("openssl").pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
    local sums = verify.sha256_hex("d") .. "  lw-0.0.0-test-descriptor.json\n"
    put(flat .. "/SHA256SUMS", sums); put(flat .. "/SHA256SUMS.sig", priv:sign(sums, "sha256"))
  end
  uv.os_setenv("LOOMWORKS_RELEASE_URL", flat)
  update.RELEASES_API_URL = sb .. "/nonexistent-releases.json"
  local o, oerr = update.resolve_target({ channel = "unstable" })
  eq(o and o.version, "0.0.0-test", "override: the version came from the mirror" .. (oerr and (" — " .. oerr) or ""))
  eq(o and o.channel_overridden, "unstable", "override: the superseded --channel is reported")
  local s = update.resolve_target({ channel = "stable" })
  eq(s and s.channel_overridden, nil, "stable + override is no conflict")

  update.DEFAULT_RELEASE_URL, update.RELEASES_API_URL = savedOrigin, savedApi
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  paths.rm_rf(sb)
end

print("boot.update — no stable release at the origin names the unstable channel (§16.29)")
do
  local sb = root .. "/tests/.tmp-no-stable"; paths.rm_rf(sb); paths.mkdirp(sb)
  uv.os_setenv("LOCALAPPDATA", sb); uv.os_setenv("XDG_DATA_HOME", sb)
  uv.os_setenv("APPDATA", sb); uv.os_setenv("XDG_CONFIG_HOME", sb)
  uv.os_setenv("LOOMWORKS_CHANNEL", "")
  uv.os_setenv("LOOMWORKS_RELEASE_URL", "")
  local function has(s, sub) return type(s) == "string" and s:find(sub, 1, true) ~= nil end
  local saved_origin = update.DEFAULT_RELEASE_URL

  -- The default origin publishes no stable release: `releases/latest` has no
  -- SHA256SUMS (a local origin stands in for the 404).
  update.DEFAULT_RELEASE_URL = sb .. "/no-stable-release"
  local v, e = update.resolve_newest_version({ channel = "stable" })
  ok(v == nil and has(e, "no stable release found at " .. sb .. "/no-stable-release"),
    "stable with no stable release says so" .. (e and (" — " .. e) or ""))
  -- One message for every caller (self-update, bootstrap, health): it names the
  -- channel setting, which works everywhere, never a flag some callers lack.
  ok(has(e, "`lw settings set channel unstable`") and not has(e, "--channel"),
    "and names the unstable channel's setting, no flag" .. (e and (" — " .. e) or ""))
  local t, te = update.resolve_target({ channel = "stable" })
  ok(t == nil and has(te, "no stable release found") and has(te, "lw settings set channel unstable"),
    "self-update's target resolution carries the hint")
  local _, be = require("boot.bootstrap").install(sb .. "/repo", { latest = true })
  ok(has(be, "no stable release found") and has(be, "lw settings set channel unstable")
    and has(be, "`lw bootstrap upgrade --channel unstable`") and not has(be, "install --channel"),
    "bootstrap install --latest carries the hint and its own upgrade advice" .. (be and (" — " .. be) or ""))

  -- Over HTTP the same is a 404 on SHA256SUMS; any other failure is unchanged.
  local saved_run, saved_delay = download._run, download.RETRY_DELAY_MS
  download.RETRY_DELAY_MS = 0
  local reply
  download._run = function() return reply[1], "", reply[2] end
  update.DEFAULT_RELEASE_URL = "https://example.invalid/releases/latest/download"
  reply = { 22, "curl: (22) The requested URL returned error: 404" }
  v, e = update.resolve_newest_version({ channel = "stable" })
  ok(v == nil and has(e, "no stable release found at https://example.invalid/releases/latest/download")
    and has(e, "lw settings set channel unstable"), "an HTTP 404 is the no-stable-release error" .. (e and (" — " .. e) or ""))
  reply = { 28, "curl: (28) Connection timed out" }
  v, e = update.resolve_newest_version({ channel = "stable", fetch = { attempts = 1 } })
  ok(v == nil and has(e, "fetch SHA256SUMS: ") and not has(e, "no stable release"),
    "a timeout keeps the plain fetch error" .. (e and (" — " .. e) or ""))
  reply = { 22, "curl: (22) The requested URL returned error: 500" }
  v, e = update.resolve_newest_version({ channel = "stable", fetch = { attempts = 1 } })
  ok(v == nil and has(e, "fetch SHA256SUMS: ") and not has(e, "no stable release"),
    "a server error keeps the plain fetch error")
  download._run, download.RETRY_DELAY_MS = saved_run, saved_delay

  -- A release-url override supersedes the channel, so it is not suggested.
  update.DEFAULT_RELEASE_URL = saved_origin
  v, e = update.resolve_newest_version({ url = sb .. "/empty-mirror" })
  ok(v == nil and has(e, "no release found at " .. sb .. "/empty-mirror") and not has(e, "--channel"),
    "an empty mirror says it has no release, without the channel hint" .. (e and (" — " .. e) or ""))

  update.DEFAULT_RELEASE_URL = saved_origin
  paths.rm_rf(sb)
end

print("boot.update — the newest release comes from the signed SHA256SUMS (§16.12, §16.32)")
do
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local sb = paths.norm(root .. "/tests/.tmp-latest-sums"); paths.rm_rf(sb)
  local function put(p, body) local f = assert(io.open(p, "wb")); f:write(body); f:close() end
  local function line(name) return verify.sha256_hex(name) .. "  " .. name .. "\n" end
  -- A flat mirror: a SHA256SUMS of `names` (signed unless `o.sig`), plus the
  -- fixture's signed manifest.json (0.0.0-test) when `o.manifest`.
  local n = 0
  local function mirror(names, o)
    o = o or {}
    n = n + 1
    local d = sb .. "/m" .. n; paths.mkdirp(d)
    if names then
      local sums = ""
      for _, nm in ipairs(names) do sums = sums .. line(nm) end
      put(d .. "/SHA256SUMS", sums)
      put(d .. "/SHA256SUMS.sig", o.sig or priv:sign(sums, "sha256"))
    end
    if o.manifest then
      put(d .. "/manifest.json", o.manifest_body or readfile(FX .. "manifest.json"))
      put(d .. "/manifest.json.sig", readfile(FX .. "manifest.json.sig"))
    end
    return d
  end
  local A = "lw-linux-x86_64"
  local v, e = update.resolve_newest_version({ url = mirror({ A, "lw-0.2.1-descriptor.json" }) })
  eq(v, "0.2.1", "descriptor entry names the version; no manifest.json needed" .. (e and (" — " .. e) or ""))
  v = update.resolve_newest_version({ url = mirror({ A, "lw-0.2.1-descriptor.json",
    "loomworks-lua-0.2.1.zip" }, { manifest = true }) })
  eq(v, "0.2.1", "with a manifest.json naming another version, the signed list's descriptor wins")
  v, e = update.resolve_newest_version({ url = mirror({ A, "loomworks-lua-0.0.0-test.zip" }, { manifest = true }) })
  eq(v, "0.0.0-test", "no descriptor (a release before self-contained executables): its signed manifest.json"
    .. (e and (" — " .. e) or ""))
  v, e = update.resolve_newest_version({ url = mirror({ A, "loomworks-lua-0.1.40.zip" }, { manifest = true }) })
  ok(v == nil and tostring(e):find("loomworks-lua-0.0.0-test.zip", 1, true) ~= nil,
    "manifest fallback: the signed list must name that version's bundle, else an error  (got "
    .. tostring(v) .. ", " .. tostring(e) .. ")")
  v, e = update.resolve_newest_version({ url = mirror({ A }, { manifest = true }) })
  ok(v == nil and tostring(e):find("loomworks-lua-0.0.0-test.zip", 1, true) ~= nil,
    "manifest fallback: a list naming no bundle at all is an error  (got " .. tostring(v) .. ")")
  v, e = update.resolve_newest_version({ url = mirror({ A, "loomworks-lua-0.1.40.zip" }) })
  ok(v == nil and type(e) == "string", "no descriptor and no manifest.json: an error  (got " .. tostring(e) .. ")")
  v, e = update.resolve_newest_version({ url = mirror({ A, "lw-0.2.1-descriptor.json" },
    { sig = readfile(FX .. "manifest.json.sig"), manifest = true }) })
  ok(v == nil and tostring(e):find("SHA256SUMS signature", 1, true) ~= nil,
    "a list whose signature does not verify is an error, never a manifest fallback  (got " .. tostring(e) .. ")")
  v, e = update.resolve_newest_version({ url = mirror({ A, "lw-0.2.1-descriptor.json", "lw-0.2.2-descriptor.json" }) })
  ok(v == nil and type(e) == "string", "two releases' descriptors: an error")
  v, e = update.resolve_newest_version({ url = mirror({ A, "lw-0.2.1..x-descriptor.json" }) })
  ok(v == nil and type(e) == "string", "an unsafe descriptor version: an error")
  v, e = update.resolve_newest_version({ url = mirror({ A }, { manifest = true,
    manifest_body = (readfile(FX .. "manifest.json"):gsub("0%.0%.0%-test", "6.6.6-evil")) }) })
  ok(v == nil and type(e) == "string", "the manifest fallback still verifies its signature")
  v, e = update.resolve_newest_version({ url = mirror(nil, { manifest = true }) })
  ok(v == nil and tostring(e):find("SHA256SUMS", 1, true) ~= nil,
    "no SHA256SUMS at all: an error  (got " .. tostring(e) .. ")")
  paths.rm_rf(sb)
end

print("boot.host_update — decide (who may self-replace, §16.32)")
do
  local hu = require("boot.host_update")
  local base = { exe = "/home/u/.local/bin/lw", target_version = "2.0.0" }
  local function with(t)
    local o = {}
    for k, v in pairs(base) do o[k] = v end
    for k, v in pairs(t) do o[k] = v end
    return o
  end
  eq(hu.decide(with({})), "swap", "unknown running version -> swap")
  eq(hu.decide(with({ running_version = "1.0.0" })), "swap", "older release -> swap")
  eq(hu.decide(with({ running_version = "2.0.0" })), "current", "same release -> no swap")
  -- Upgrade-only: a running host newer than the target is never downgraded
  -- (e.g. a channel switch unstable -> stable resolves an older release).
  local a_old, r_old = hu.decide(with({ running_version = "2.1.0" }))
  eq(a_old, "skip", "older target (channel switch) -> no downgrade")
  ok(r_old:find("2.1.0 is newer than 2.0.0; not downgrading", 1, true) ~= nil,
    "downgrade skip names both versions  (got " .. tostring(r_old) .. ")")
  eq(hu.decide(with({ running_version = "1.9.9" })), "swap", "newer target -> swap")
  -- Prerelease ordering is semver-aware: a beta orders below its release.
  eq(hu.decide(with({ running_version = "0.1.29-beta.7", target_version = "0.1.29" })), "swap",
    "0.1.29-beta.7 -> 0.1.29 is an upgrade")
  eq(hu.decide(with({ running_version = "0.1.29", target_version = "0.1.29-beta.7" })), "skip",
    "0.1.29 -> 0.1.29-beta.7 is a downgrade")
  eq(hu.decide(with({ running_version = "0.1.10", target_version = "0.1.9" })), "skip",
    "numeric core ordering (0.1.10 > 0.1.9)")
  -- --force replaces with an equal or older target too, but never a host
  -- self-update must not replace (pinned, dev build).
  eq(hu.decide(with({ running_version = "2.0.0", force = true })), "swap", "--force: same release -> swap")
  eq(hu.decide(with({ running_version = "2.1.0", force = true })), "swap", "--force: older target -> swap")
  eq(hu.decide(with({ pinned = true, force = true })), "skip", "--force never overrides a pinned context")
  eq(hu.decide(with({ fused_system_lua = true, force = true })), "skip", "--force never replaces a dev build")
  eq(hu.decide(with({ dev = true, force = true })), "skip", "--force never applies to the development facility")
  eq(hu.decide(with({ pinned = true })), "skip", "pinned context -> skip")
  eq(hu.decide(with({ exe = "/repo/.nvim/cache/lw-1.0.0-lw-linux-x86_64" })), "skip",
    "repo-local pinned launcher cache -> skip")
  eq(hu.decide(with({ exe = "/repo/.lw/cache/lw-1.0.0-lw-linux-x86_64" })), "skip",
    "the 0.2.0 launcher cache .lw/cache -> skip")
  eq(hu.decide(with({ exe = "C:\\repo\\.nvim\\cache\\lw-1.0.0-lw-windows-x86_64.exe" })), "skip",
    "pinned cache on Windows (backslashes) -> skip")
  eq(hu.decide(with({ exe = "C:/tools/luvi.exe" })), "skip", "bare luvi source run -> skip")
  eq(hu.decide(with({ dev = true })), "skip", "development source -> skip")
  eq(hu.decide(with({ fused_system_lua = true })), "skip", "dev build (fused system Lua) -> skip")
end

print("boot.host_update — update_host (signed SHA256SUMS, local mirror)")
do
  local hu = require("boot.host_update")
  local ossl = require("openssl")
  local priv = ossl.pkey.read(readfile(FX .. "test_ec_priv.pem"), true, "pem")
  local function put(p, body) local f = assert(io.open(p, "wb")); f:write(body); f:close() end
  local function exists(p) return uv.fs_stat(p) ~= nil end

  local sb = root .. "/tests/.tmp-hostupd"; paths.rm_rf(sb); paths.mkdirp(sb)
  local mirror = sb .. "/mirror"; paths.mkdirp(mirror)
  local bindir = sb .. "/bin"; paths.mkdirp(bindir)
  -- update_host forward-slashes the exe path; match it so the seams compare equal.
  local exe = (bindir .. "/lw"):gsub("\\", "/")
  local asset, ver = "lw-linux-x86_64", "2.0.0-test"
  local NEW, OLD = "NEW-HOST-BINARY\n", "OLD-HOST-BINARY\n"

  -- Stage a release in the (flat) mirror: the host asset + a signed hash list.
  -- `hash_body` lets a test publish a hash that does not match the asset. A
  -- self-contained release's list names its own version-bearing descriptor
  -- (lw-<ver>-descriptor.json); a release before self-contained executables
  -- its bundle (loomworks-lua-<ver>.zip). That line binds the list to the release.
  local function bundle_line(v)
    return verify.sha256_hex("bundle-" .. v) .. "  loomworks-lua-" .. v .. ".zip\n"
  end
  local function descriptor_line(v)
    return verify.sha256_hex("descriptor-" .. v) .. "  lw-" .. v .. "-descriptor.json\n"
  end
  local function stage(opts)
    opts = opts or {}
    paths.rm_rf(mirror); paths.mkdirp(mirror)
    put(mirror .. "/" .. asset, opts.asset_body or NEW)
    local sums = opts.sums
      or (verify.sha256_hex(opts.hash_body or NEW) .. "  " .. asset .. "\n" .. descriptor_line(ver))
    put(mirror .. "/SHA256SUMS", sums)
    put(mirror .. "/SHA256SUMS.sig", opts.sig or priv:sign(sums, "sha256"))
  end
  local function reset_exe() paths.rm_rf(exe .. ".old"); paths.rm_rf(exe .. ".new"); put(exe, OLD) end
  local function run(o)
    local t = { target_version = ver, exe = exe, asset = asset, url = mirror,
      sleep = function() end, attempts = 2 }
    for k, v in pairs(o or {}) do t[k] = v end
    return hu.update_host(t)
  end

  -- Unix happy path: atomic rename over the target.
  stage(); reset_exe()
  local r = run({ is_windows = false })
  eq(r.status, "replaced", "unix: host replaced" .. (r.status ~= "replaced" and (" — " .. tostring(r.message)) or ""))
  eq(slurp(exe), NEW, "unix: target now holds the verified new binary")
  ok(not exists(exe .. ".new") and not exists(exe .. ".old"), "unix: no staging leftovers")
  do  -- the default write probe (O_EXCL create + unlink) leaves nothing behind
    local names, req = {}, uv.fs_scandir(bindir)
    while req do
      local n = uv.fs_scandir_next(req)
      if not n then break end
      names[#names + 1] = n
    end
    eq(table.concat(names, ","), "lw", "write probe cleaned up (only the host remains)")
  end
  eq(r.from, nil, "unknown running version reported as nil")
  eq(r.to, ver, "reports the target release")

  -- A target with no hash for this host's asset: when the host's platform
  -- table says the target predates the platform, the message says so; else
  -- the ordinary missing hash. Nothing is installed either way.
  do
    local pin = require("boot.pin")
    local sa, ss = pin.HOST_ASSETS, pin.HOST_ASSET_SINCE
    stage({ sums = descriptor_line(ver) }); reset_exe()
    pin.HOST_ASSETS = { ["linux/x86_64"] = asset }
    pin.HOST_ASSET_SINCE = { [asset] = "3.0.0-test" }
    local okp, rp = pcall(run, { is_windows = false })
    pin.HOST_ASSET_SINCE = { [asset] = "1.0.0-test" }
    local okh, rh = pcall(run, { is_windows = false })
    pin.HOST_ASSETS, pin.HOST_ASSET_SINCE = sa, ss
    eq(okp and rp.message, "release " .. ver .. " has no lw build for linux-x86_64 (first published in 3.0.0-test)",
      "self-update: a target predating the platform says so")
    eq(okp and rp.status, "warning", "...and installs nothing")
    eq(okh and rh.message, "release " .. ver .. " publishes no hash for '" .. asset .. "'",
      "self-update: a target that publishes the platform but lacks its hash")
    eq(slurp(exe), OLD, "the host is untouched")
  end

  -- Windows: the running exe cannot be overwritten, only renamed. Simulate that
  -- with a rename seam that refuses to replace an existing `exe`; the dance
  -- (exe -> exe.old, new -> exe) must still succeed.
  local function win_fs(extra)
    local fs = {
      rename = function(a, b)
        if b == exe and exists(exe) then return nil, "EPERM: running executable" end
        if extra and extra.rename then
          local okx, ex = extra.rename(a, b)
          if okx ~= nil or ex ~= nil then return okx, ex end
        end
        return uv.fs_rename(a, b)
      end,
      unlink = function(p) return uv.fs_unlink(p) end,
      exists = exists,
      writable = function() return true end,
    }
    return fs
  end
  stage(); reset_exe()
  local ru = run({ is_windows = false, fs = win_fs() })
  eq(ru.status, "warning", "a plain rename over a running exe fails (the Windows problem)")
  eq(slurp(exe), OLD, "…and leaves the original in place")
  ok(not exists(exe .. ".new"), "…and discards the staged binary")
  reset_exe()
  local rw = run({ is_windows = true, fs = win_fs() })
  eq(rw.status, "replaced", "windows: rename-aside dance replaces the running exe" ..
    (rw.status ~= "replaced" and (" — " .. tostring(rw.message)) or ""))
  eq(slurp(exe), NEW, "windows: new binary in place")
  eq(slurp(exe .. ".old"), OLD, "windows: running binary renamed aside to .old")
  -- .old cleanup at next startup (best-effort, silent)
  hu.cleanup_old(exe)
  ok(not exists(exe .. ".old"), "cleanup_old removes the leftover .old")
  hu.cleanup_old(exe)  -- nothing to remove: must not error
  ok(true, "cleanup_old is silent when there is no .old")
  hu.cleanup_old(exe, { unlink = function() error("locked") end })
  ok(true, "cleanup_old swallows an unlink failure")
  -- Never beside a bare luvi runtime (a source run): that `.old` is not ours.
  local unlinked = {}
  hu.cleanup_old("C:/tools/luvi.exe", { unlink = function(p) unlinked[#unlinked + 1] = p end })
  hu.cleanup_old("/usr/local/bin/luvi", { unlink = function(p) unlinked[#unlinked + 1] = p end })
  eq(#unlinked, 0, "cleanup_old never runs beside bare luvi")
  hu.cleanup_old("/x/lw.exe", { unlink = function(p) unlinked[#unlinked + 1] = p end })
  eq(unlinked[1], "/x/lw.exe.old", "cleanup_old removes exactly <exe>.old")

  -- Windows: the second rename fails -> the first is rolled back.
  stage(); reset_exe()
  local rb = run({ is_windows = true, fs = win_fs({
    rename = function(a, b)
      if a == exe .. ".new" then return nil, "EACCES: simulated" end
    end,
  }) })
  eq(rb.status, "warning", "windows: failed move-into-place is a warning")
  eq(slurp(exe), OLD, "windows: rollback restores the original exe")
  ok(not exists(exe .. ".old"), "windows: no .old left after rollback")
  ok(not exists(exe .. ".new"), "windows: staged binary discarded after rollback")

  -- Windows: a leftover .old still in use blocks the swap cleanly.
  stage(); reset_exe(); put(exe .. ".old", "STUCK")
  local rs = run({ is_windows = true, fs = {
    rename = function(a, b) return uv.fs_rename(a, b) end,
    unlink = function() return nil, "EBUSY" end,
    exists = exists, writable = function() return true end,
  } })
  eq(rs.status, "warning", "windows: an in-use leftover .old aborts the swap")
  eq(slurp(exe), OLD, "…original untouched")
  paths.rm_rf(exe .. ".old")

  -- Integrity: a published hash that does not match the asset -> error, and the
  -- installed binary is never touched.
  stage({ hash_body = "SOMETHING-ELSE" }); reset_exe()
  local rv = run({ is_windows = false })
  eq(rv.status, "error", "hash mismatch is an integrity error")
  eq(slurp(exe), OLD, "hash mismatch leaves the original untouched")
  ok(not exists(exe .. ".new") and not exists(exe .. ".new.dl"), "hash mismatch discards the download")

  -- Integrity: a hash list signed by the wrong key -> error, nothing downloaded.
  stage({ sig = readfile(FX .. "manifest.json.sig") }); reset_exe()
  local rsig = run({ is_windows = false })
  eq(rsig.status, "error", "bad SHA256SUMS signature is an integrity error")
  eq(slurp(exe), OLD, "bad signature leaves the original untouched")

  -- Replay: a GENUINE signed list from an older release served for a newer
  -- target (its signature verifies, its host hash matches that older host)
  -- must be refused — the list does not name the target's own descriptor.
  stage({ sums = verify.sha256_hex(NEW) .. "  " .. asset .. "\n" .. descriptor_line("1.0.0") })
  reset_exe()
  local rr = run({ is_windows = false })
  eq(rr.status, "error", "replayed older signed SHA256SUMS is an integrity error")
  ok(tostring(rr.message):find("lw-" .. ver .. "-descriptor.json", 1, true) ~= nil,
    "replay error names the missing release entry  (got " .. tostring(rr.message) .. ")")
  eq(slurp(exe), OLD, "replay: original untouched")
  ok(not exists(exe .. ".new"), "replay: nothing downloaded")

  -- A self-contained target is bound by its descriptor only: a list naming
  -- just its bundle (as a release before self-contained executables does) is
  -- an integrity error.
  stage({ sums = verify.sha256_hex(NEW) .. "  " .. asset .. "\n" .. bundle_line(ver) })
  reset_exe()
  local rnd = run({ is_windows = false })
  eq(rnd.status, "error", "self-contained target: a list without its descriptor is an integrity error")
  ok(tostring(rnd.message):find("lw-" .. ver .. "-descriptor.json", 1, true) ~= nil,
    "the error names the missing descriptor  (got " .. tostring(rnd.message) .. ")")
  eq(slurp(exe), OLD, "no descriptor: original untouched")
  -- A release before self-contained executables (an explicit, forced
  -- --version) published no descriptor: its bundle entry binds its list.
  stage({ sums = verify.sha256_hex(NEW) .. "  " .. asset .. "\n" .. bundle_line("0.1.40") })
  reset_exe()
  local rpre = run({ is_windows = false, target_version = "0.1.40", running_version = "0.1.50", force = true })
  eq(rpre.status, "replaced", "a pre-self-contained target is bound by its bundle entry"
    .. (rpre.status ~= "replaced" and (" — " .. tostring(rpre.message)) or ""))
  eq(slurp(exe), NEW, "forced older target: replaced")
  ok(type(rpre.hint) == "string" and rpre.hint:find("0.1.40", 1, true) ~= nil
    and rpre.hint:find("lw self-update", 1, true) ~= nil and rpre.hint:find("bundle", 1, true) ~= nil,
    "a pre-self-contained target: the result hints that it fetches its code bundle on its next "
    .. "`lw self-update`  (got " .. tostring(rpre.hint) .. ")")

  -- --force: an equal or older target is replaced too.
  stage(); reset_exe()
  local rf = run({ is_windows = false, running_version = ver, force = true })
  eq(rf.status, "replaced", "--force: same release reinstalled" .. (rf.status ~= "replaced" and (" — " .. tostring(rf.message)) or ""))
  stage(); reset_exe()
  eq(run({ is_windows = false, running_version = "9.0.0", force = true }).status, "replaced",
    "--force: older target replaces the newer host")
  -- A forced downgrade says so before the swap; an upgrade or a same-version
  -- reinstall does not.
  do
    local notes = {}
    local function note(s) notes[#notes + 1] = s end
    stage(); reset_exe()
    local rdg = run({ is_windows = false, running_version = "9.0.0", force = true, info = note })
    eq(rdg.status, "replaced", "--force downgrade: replaced")
    eq(notes[1], "downgrading 9.0.0 -> " .. ver, "--force downgrade: a 'downgrading' line names both versions")
    notes = {}
    stage(); reset_exe()
    run({ is_windows = false, running_version = "1.0.0", info = note })
    eq(#notes, 0, "an upgrade prints no downgrade line")
    stage(); reset_exe()
    run({ is_windows = false, running_version = ver, force = true, info = note })
    eq(#notes, 0, "a forced same-version reinstall prints no downgrade line")
    stage({ hash_body = "SOMETHING-ELSE" }); reset_exe()
    run({ is_windows = false, running_version = "9.0.0", force = true, info = note })
    eq(#notes, 0, "a downgrade that fails verification prints no downgrade line")
    eq(rdg.hint, nil, "a self-contained target needs no provisioning hint")
  end
  -- Self-update creates no bundle anywhere: no `lua-*` entry under the sandbox.
  do
    local found = {}
    local function walk(d)
      local req = uv.fs_scandir(d)
      while req do
        local nm, ty = uv.fs_scandir_next(req)
        if not nm then break end
        if nm:match("^lua%-") then found[#found + 1] = d .. "/" .. nm end
        if ty == "directory" then walk(d .. "/" .. nm) end
      end
    end
    walk(sb)
    eq(table.concat(found, ", "), "", "no lua-* created by any host replacement")
  end

  -- Obtain failures are warnings to update_host (the caller exits non-zero).
  stage({ sums = "abc123  some-other-asset\n" .. descriptor_line(ver) }); reset_exe()
  eq(run({ is_windows = false }).status, "warning", "asset missing from the signed list -> warning")
  paths.rm_rf(mirror .. "/SHA256SUMS")
  eq(run({ is_windows = false }).status, "warning", "mirror without SHA256SUMS -> warning")
  eq(slurp(exe), OLD, "…original untouched")

  -- A host with no lw build: the warning names it and the supported platforms.
  do
    local pinm = require("boot.pin")
    local orig = pinm.detect_asset
    pinm.detect_asset = function() return pinm.host_asset("Linux", "riscv64") end
    stage(); reset_exe()
    local okc, ru = pcall(run, { is_windows = false, asset = false })
    pinm.detect_asset = orig
    ok(okc, "unsupported host: update_host returns" .. (okc and "" or (" - " .. tostring(ru))))
    eq(okc and ru.status, "warning", "unsupported host -> warning")
    eq(okc and ru.message, "no lw build for linux-riscv64; supported: linux-arm64, linux-x86_64, macos-arm64, " ..
      "macos-x86_64, windows-x86_64",
      "unsupported host: names its platform and the supported ones")
    eq(slurp(exe), OLD, "unsupported host: original untouched")
  end

  -- Unwritable install location -> warning with a manual command, no download.
  stage(); reset_exe()
  local rn = run({ is_windows = false, fs = {
    rename = function() error("must not rename") end,
    unlink = function(p) return uv.fs_unlink(p) end,
    exists = exists, writable = function() return false end,
  } })
  eq(rn.status, "warning", "unwritable location -> warning (exit 0)")
  ok(type(rn.manual) == "string" and rn.manual:find(asset, 1, true) ~= nil
    and rn.manual:find(ver, 1, true) ~= nil, "warning names the asset + release to fetch manually")
  eq(slurp(exe), OLD, "unwritable: original untouched")
  ok(not exists(exe .. ".new"), "unwritable: nothing downloaded")

  -- Same version -> no swap and no fetch (mirror points nowhere).
  reset_exe()
  local rc = run({ running_version = ver, url = sb .. "/nowhere" })
  eq(rc.status, "current", "same release -> current, nothing fetched")
  eq(slurp(exe), OLD, "same release: untouched")

  -- Older target (running host newer) -> skipped, nothing fetched or touched.
  reset_exe()
  local rd = run({ running_version = "9.0.0", url = sb .. "/nowhere" })
  eq(rd.status, "skipped", "older target -> skipped (no downgrade), nothing fetched")
  eq(slurp(exe), OLD, "no downgrade: untouched")

  -- --no-host / pinned / dev -> skipped without touching anything.
  eq(run({ pinned = true, url = sb .. "/nowhere" }).status, "skipped", "pinned context skips")
  eq(run({ dev = true, url = sb .. "/nowhere" }).status, "skipped", "dev source skips")
  eq(run({ fused_system_lua = true, url = sb .. "/nowhere" }).status, "skipped", "dev build skips")
  eq(slurp(exe), OLD, "skips leave the host untouched")

  -- Unsafe target version never reaches a URL or path.
  eq(run({ target_version = "../../evil" }).status, "error", "unsafe target version refused")

  paths.rm_rf(sb)
end

print("suggestions._host_facts — lw binary facts on the real luvi host (§16.31/§16.32)")
do
  -- Under the real luvi runtime the health update check must see a host (the
  -- nvim busted suite only ever sees `nil` — no luvi there). Running as bare
  -- `luvi tests/standalone` this is a source run: a dev build, never flagged.
  require("loomworks.shim")
  local facts = require("loomworks.suggestions")._host_facts()
  ok(type(facts) == "table", "_host_facts sees the luvi host")
  if type(facts) == "table" then
    eq(facts.self_update, true, "bootstrap has host self-update")
    eq(facts.dev_build, true, "bare luvi runtime is a dev build (shared predicate)")
    eq(facts.release_version, verify.RELEASE_VERSION, "release identity from boot.verify")
  end
end

print("environment inventory under the shim (§16.33)")
do
  -- The inventory's contributors must load in the standalone host: modules,
  -- SDK providers and the host-neutral LSP / DAP companions (the editor-only
  -- integration files are never required here).
  require("loomworks.shim")
  local saved_root = _G.__loomworks_luaroot
  _G.__loomworks_luaroot = root .. "/lua"
  local inv = require("loomworks.inventory")
  inv._contributors = nil
  local by = {}
  for _, c in ipairs(inv.contributors()) do by[c.kind .. ":" .. c.id] = c end
  for _, id in ipairs({ "clangd", "qmlls", "codelldb", "cppdbg", "pwa_node" }) do
    local c = by["integration:" .. id]
    ok(c ~= nil and c.rejected == nil, "companion " .. id .. " loads headlessly"
      .. (c and c.rejected and (" — " .. c.rejected) or ""))
  end
  ok(by["module:cmake"] ~= nil and by["module:cmake"].api ~= nil, "cmake module contributes")
  ok(package.loaded["loomworks.integrations.lsp.clangd"] == nil, "editor-only clangd integration not loaded")
  inv._contributors = nil
  _G.__loomworks_luaroot = saved_root

  -- vim.system honours `timeout` (the per-probe ceiling): the child is killed
  -- and reports 124, like nvim.
  local is_win = package.config:sub(1, 1) == "\\"
  local argv = is_win and { "ping", "-n", "30", "127.0.0.1" } or { "sleep", "30" }
  local t0 = uv.hrtime()
  local res = vim.system(argv, { text = true, timeout = 300 }):wait()
  local ms = (uv.hrtime() - t0) / 1e6
  eq(res.code, 124, "vim.system timeout kills the child (code 124)")

  -- A stale loop clock (the loop idle for a while, as after a workspace load)
  -- must not time every probe out at once.
  local spin = os.clock() + 0.6
  while os.clock() < spin do end
  local results = inv.probe_all({ {
    id = "slowish", category = "build tools", label = "slowish",
    probe = function(_, done)
      local t = uv.new_timer()
      t:start(100, 0, function() t:close(); done({ status = "found" }) end)
    end,
  } }, inv.context(nil, { timeout_ms = 400 }))
  eq(results[1] and results[1].status, "found", "probe timeout measured from now, not a stale loop clock")
  ok(ms >= 250 and ms < 10000, string.format("…promptly (%.0f ms)", ms))
end

print("a step that a signal ended is a failure, 128 + signal (§16.7)")
do
  -- POSIX libuv reports a signal-ended child as exit code 0 + the signal; a
  -- SIGKILLed (OOM-killed) build tool used to be read as success.
  require("loomworks.shim")
  local is_win = package.config:sub(1, 1) == "\\"
  local build_run = require("loomworks.build_run")
  eq((build_run.exit_status(0, 9)), 137, "exit_status: code 0 + SIGKILL -> 137")
  eq((build_run.exit_status(1, 15)), 1, "exit_status: Windows' emulated kill keeps its exit code")
  -- A plain nonzero exit, on every platform, through all three spawns.
  _G.LOOMWORKS_CLI_NO_AUTORUN = true
  local cli = require("loomworks.cli")
  local runner = require("loomworks.daemon.runner")
  local function runner_done(cmd)
    local got
    runner.spawn({ cmd = cmd, cwd = root, env = uv.os_environ() }, {
      output = function() end, done = function(c, s) got = { c, s } end })
    local deadline = uv.now() + 20000
    while not got and uv.now() < deadline do uv.run("once") end
    return got or {}
  end
  local exit3 = is_win and { (os.getenv("COMSPEC") or "C:/Windows/System32/cmd.exe"), "/c", "exit 3" }
    or { "/bin/sh", "-c", "exit 3" }
  local r3 = vim.system(exit3, { text = true }):wait()
  eq(r3.code, 3, "shim vim.system: exit 3")
  eq(r3.signal, 0, "shim vim.system: no signal")
  local g3 = runner_done(exit3)
  ok(g3[1] == 3 and g3[2] == nil, "daemon runner.spawn: exit 3, no signal")
  local c3, s3 = cli._run_spec({ cmd = exit3 }, root)
  ok(c3 == 3 and s3 == nil, "in-process run_spec: exit 3, no signal")
  if is_win then
    print("  (signals skipped on Windows: none in the POSIX sense; covered by the nvim suite)")
  else
    local kill9 = { "/bin/sh", "-c", "kill -9 $$" }
    local res = vim.system(kill9, { text = true }):wait()
    eq(res.code, 137, "shim vim.system: a SIGKILLed child reports 137")
    eq(res.signal, 9, "shim vim.system: ...and the signal")
    res = vim.system({ "/bin/sh", "-c", "kill -TERM $$" }, { stdio = "inherit" }):wait()
    eq(res.code, 143, "shim vim.system (inherited stdio): a SIGTERMed child reports 143")
    res = vim.system({ "/bin/sh", "-c", "exit 0" }, { text = true }):wait()
    eq(res.code, 0, "shim vim.system: a clean exit is still 0")

    -- The daemon's step spawn.
    local got = runner_done(kill9)
    eq(got[1], 137, "daemon runner.spawn: a SIGKILLed step is done with 137")
    eq(got[2], 9, "daemon runner.spawn: ...and the signal")

    -- The in-process step spawn (lw build / clean / test / run).
    local code, sig = cli._run_spec({ cmd = kill9 }, root)
    eq(code, 137, "in-process run_spec: a SIGKILLed step returns 137")
    eq(sig, 9, "in-process run_spec: ...and the signal")
    eq(build_run.failure_message({ kind = "build", name = "app" }, code, nil, sig),
      "build failed (killed by signal 9 (SIGKILL)): app", "the failure line names the signal")
  end
end

print("SECURITY — host Lua search paths never reach the current directory")
do
  local luapath = require("boot.luapath")
  local win = luapath.sanitize(
    [[.\?.lua;C:\bin\lua\?.lua;C:\sys\lua\?.lua;?.lua;lua\?\init.lua;\\srv\share\?.lua;!\lua\?.lua;\rooted\?.lua;;]],
    { is_windows = true, exclude_dirs = { "C:\\bin" } })
  eq(win, [[C:\sys\lua\?.lua;\\srv\share\?.lua]],
    "windows: only absolute entries outside the exe dir survive")
  local posix = luapath.sanitize("./?.lua;/usr/share/lua/5.1/?.lua;/opt/lw/lua/?.lua;lua/?.lua;;",
    { is_windows = false, exclude_dirs = { "/opt/lw" } })
  eq(posix, "/usr/share/lua/5.1/?.lua", "posix: only absolute entries outside the exe dir survive")
  eq(luapath.sanitize(".\\?.dll;C:\\bin\\?.dll;C:\\bin\\loadall.dll",
    { is_windows = true, exclude_dirs = { "C:/BIN/" } }), "",
    "cpath: cwd and exe-dir entries removed (case/separator-insensitive)")

  -- End to end: a source-run host (`luvi <repo>/lua -- …`, the fused-bundle
  -- fallback path) started inside a directory that carries loomworks/cli.lua
  -- and loomworks/shim.lua must run its own code, never those files.
  local work = root .. "/tests/.tmp-cwdshadow"
  local home = work .. "/home"
  paths.rm_rf(work)
  paths.mkdirp(work .. "/proj/loomworks")
  paths.mkdirp(home)
  local marker = work .. "/SHADOWED"
  local shadow = ("local f = io.open(%q, 'w') f:write('x') f:close()\nreturn {}\n"):format(marker)
  for _, name in ipairs({ "cli.lua", "shim.lua" }) do
    local f = assert(io.open(work .. "/proj/loomworks/" .. name, "w")); f:write(shadow); f:close()
  end
  local env = {}
  local override = { LOCALAPPDATA = home, XDG_DATA_HOME = home, APPDATA = home, XDG_CONFIG_HOME = home }
  for k, v in pairs(uv.os_environ()) do
    local drop = override[k] or k == "LOOMWORKS_LUA" or k == "LOOMWORKS_PINNED" or k == "LOOMWORKS_LW"
    if not drop then env[#env + 1] = k .. "=" .. v end
  end
  for k, v in pairs(override) do env[#env + 1] = k .. "=" .. v end
  -- Capture into a file (a libuv pipe does not reliably receive a luvi child's
  -- C-stdio output on Windows).
  local logf = work .. "/out.txt"
  local fd = assert(uv.fs_open(logf, "w", 420))
  local done, code = false, nil
  local h = uv.spawn(uv.exepath(), {
    -- luvi joins a bundle path onto its cwd, so name the source dir relatively.
    args = { "../../../lua", "--", "help" }, cwd = work .. "/proj", env = env,
    stdio = { nil, fd, fd },
  }, function(c) code = c; done = true end)
  ok(h ~= nil, "spawned a source-run host")
  if h then
    local t = uv.new_timer()
    t:start(60000, 0, function() if not done then pcall(uv.process_kill, h, "sigterm") end end)
    while not done do uv.run("once") end
    t:stop(); t:close(); h:close()
  end
  uv.fs_close(fd)
  local lf = io.open(logf, "rb")
  local text = lf and lf:read("*a") or ""
  if lf then lf:close() end
  ok(not uv.fs_stat(marker), "cwd-relative loomworks/*.lua was not executed")
  ok(text:find("Usage", 1, true) ~= nil and code == 0,
    "the host's own CLI ran (exit " .. tostring(code) .. ")" ..
    ((code ~= 0 or not text:find("Usage", 1, true)) and (" :: " .. text:sub(1, 400)) or ""))
  paths.rm_rf(work)
end

print("SECURITY — bare program names never resolve from the current directory")
do
  -- Benign probe: a copy of a harmless system tool renamed `lwprobe`, placed
  -- in a scratch dir that becomes the cwd.
  local is_win = package.config:sub(1, 1) == "\\"
  local probe = is_win and "lwprobe.exe" or "lwprobe"
  local sb = root .. "/tests/.tmp-exe"; paths.rm_rf(sb); paths.mkdirp(sb)
  local src = is_win and ((os.getenv("SystemRoot") or "C:\\Windows") .. "\\System32\\whoami.exe")
    or "/bin/true"
  ok(uv.fs_copyfile(src, sb .. "/" .. probe) == true, "probe copied")
  if not is_win then uv.fs_chmod(sb .. "/" .. probe, 493) end
  local bexe = require("boot.exe")
  local saved = uv.cwd()
  uv.chdir(sb)
  local sep = is_win and ";" or ":"
  local saved_path = os.getenv("PATH")
  local r1, e1 = bexe.resolve("lwprobe")
  ok(r1 == nil and tostring(e1):find("not found on PATH", 1, true) ~= nil,
    "boot.exe: a cwd-only program is not resolved")
  eq(vim.fn.exepath("lwprobe"), "", "shim exepath: a cwd-only program is not resolved")
  eq(vim.fn.executable("lwprobe"), 0, "shim executable: a cwd-only program is not executable")
  local res = vim.system({ "lwprobe" }, { text = true }):wait()
  eq(res.code, 127, "shim vim.system: a cwd-only program is not spawned")
  ok(tostring(res.stderr):find("not found on PATH", 1, true) ~= nil, "…with a clear error")
  eq(vim.fn.jobstart({ "lwprobe" }, {}), -1, "shim jobstart: a cwd-only program is not spawned")
  -- Relative / empty PATH entries are ignored (they mean "the cwd").
  uv.os_setenv("PATH", "." .. sep .. sep .. (saved_path or ""))
  ok(bexe.resolve("lwprobe") == nil, "boot.exe: '.' and empty PATH entries ignored")
  eq(vim.fn.exepath("lwprobe"), "", "shim: '.' and empty PATH entries ignored")
  if saved_path then uv.os_setenv("PATH", saved_path) end
  -- An absolute PATH entry does resolve, to an absolute path.
  local p = vim.system({ "lwprobe" }, { text = true, env = { PATH = sb } }):wait()
  eq(p.code, 0, "shim vim.system: resolved via the child's absolute PATH entry")
  ok(bexe.resolve(sb .. "/lwprobe") ~= nil, "boot.exe: an existing absolute path is accepted")
  -- A shell-style explicit relative path runs relative to the child's cwd only.
  local q = vim.system({ "./lwprobe" }, { text = true, cwd = sb }):wait()
  eq(q.code, 0, "shim vim.system: ./prog resolves against the child cwd")
  uv.chdir(saved)
  paths.rm_rf(sb)
end

print("loomworks.trust — machine signatures under the standalone host (§17.3)")
do
  -- The editor host computes the same values (tests/workspace_trust_spec.lua):
  -- the same key + content yields the same signature, so the CLI and the
  -- editor on one machine read each other's `.nvim` files.
  require("loomworks.shim")
  local trust = require("loomworks.trust")
  local ossl = require("openssl")
  local dir = uv.os_tmpdir():gsub("\\", "/") .. "/lw-trust-" .. tostring(uv.hrtime())
  uv.fs_mkdir(dir, 448)
  local kf = io.open(dir .. "/trust.key", "wb")
  kf:write("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\n"); kf:close()
  trust._set_key_path(dir .. "/trust.key")
  local content = '{\n  "_meta": {\n    "version": 2\n  },\n  "name": "fixture"\n}\n'
  local signed = trust.sign("user", content)
  eq(trust.split(signed), "c127ba0466fe01f413302d041f7f58b60aabba5b43a5ff8ed3bfd214934415f1",
    "trust.sign: same signature as the editor host")
  eq((trust.verify("user", signed)), "valid", "trust.verify: valid under the standalone host")
  -- The pure-Lua HMAC agrees with OpenSSL on binary keys and messages.
  local key = ""
  for i = 0, 63 do key = key .. string.char((i * 37 + 11) % 256) end
  for _, msg in ipairs({ "", "abc", string.rep("\0\255\10", 50), ("x"):rep(1000) }) do
    eq(trust.hmac_sha256_hex(key, msg), ossl.hmac.hmac("sha256", msg, key, false),
      "trust.hmac_sha256_hex == OpenSSL HMAC (" .. #msg .. " bytes)")
  end
  -- A fresh key is created with owner-only permissions (non-Windows).
  trust._set_key_path(dir .. "/new/trust.key")
  ok(trust.key() ~= nil, "trust.key: created on first use")
  if package.config:sub(1, 1) ~= "\\" then
    local st = uv.fs_stat(dir .. "/new/trust.key")
    eq(st.mode % 64, 0, "trust.key: no group/other permission bits")
  end
  trust._set_key_path(nil)
  os.remove(dir .. "/new/trust.key"); uv.fs_rmdir(dir .. "/new")
  os.remove(dir .. "/trust.key"); uv.fs_rmdir(dir)
end

print("loomworks.shim — vim.fn.jobstart / jobwait / jobstop (nvim job semantics)")
do
  -- A platform module lists devices with `vim.fn.jobstart` (buffered stdout +
  -- on_exit), so the standalone host needs nvim's job API. Benign commands
  -- only (the platform shell echoing / exiting).
  local vim = require("loomworks.shim")
  local is_win = package.config:sub(1, 1) == "\\"
  local function sh(script) -- run `script` in the platform shell
    if is_win then return { "cmd", "/d", "/c", script } end
    return { "sh", "-c", script }
  end
  local function strip_cr(list)
    local r = {}
    for i, l in ipairs(list or {}) do r[i] = (l:gsub("\r$", "")) end
    return r
  end
  local two_lines = is_win and "echo one&echo two" or "printf 'one\\ntwo\\n'"

  -- Buffered stdout: one call with every line (trailing "" = final newline),
  -- before on_exit(job_id, code, "exit").
  local events, got, exit_args = {}, nil, nil
  local id = vim.fn.jobstart(sh(two_lines), {
    stdout_buffered = true,
    on_stdout = function(j, data, ev) events[#events + 1] = "stdout"; got = { j = j, data = data, ev = ev } end,
    on_exit = function(j, code, ev) events[#events + 1] = "exit"; exit_args = { j = j, code = code, ev = ev } end,
  })
  ok(type(id) == "number" and id > 0, "jobstart returns a job id > 0")
  local waited = vim.fn.jobwait({ id }, 10000)
  eq(waited[1], 0, "jobwait returns the exit code")
  eq(table.concat(events, ","), "stdout,exit", "buffered: on_stdout once, then on_exit")
  eq(table.concat(strip_cr(got and got.data), "|"), "one|two|", "buffered stdout lines (trailing '' for the final newline)")
  eq(got and got.ev, "stdout", "on_stdout event name")
  eq(got and got.j, id, "on_stdout receives the job id")
  eq(exit_args and exit_args.code, 0, "on_exit code")
  eq(exit_args and exit_args.ev, "exit", "on_exit event name")
  eq(exit_args and exit_args.j, id, "on_exit receives the job id")

  -- Unbuffered: chunks joined with nvim's partial-line rule reproduce the
  -- output; EOF arrives as { "" }.
  local chunks, eof = {}, false
  local acc = { "" }
  local id2 = vim.fn.jobstart(sh(two_lines), {
    on_stdout = function(_, data)
      if #data == 1 and data[1] == "" then eof = true; return end
      acc[#acc] = acc[#acc] .. data[1]
      for i = 2, #data do acc[#acc + 1] = data[i] end
      chunks[#chunks + 1] = data
    end,
  })
  vim.fn.jobwait({ id2 }, 10000)
  ok(#chunks >= 1 and eof, "unbuffered: data chunks then an EOF { \"\" }")
  eq(table.concat(strip_cr(acc), "|"), "one|two|", "unbuffered: partial-line joining reproduces the output")

  -- Exit code, stderr, env and cwd.
  local code
  local id3 = vim.fn.jobstart(sh("exit 3"), { on_exit = function(_, c) code = c end })
  eq(vim.fn.jobwait({ id3 }, 10000)[1], 3, "jobwait: non-zero exit code")
  eq(code, 3, "on_exit: non-zero exit code")
  local err_lines
  local id4 = vim.fn.jobstart(sh(is_win and "echo oops 1>&2" or "echo oops 1>&2"), {
    stderr_buffered = true, on_stderr = function(_, d, ev) err_lines = { d = d, ev = ev } end,
  })
  vim.fn.jobwait({ id4 }, 10000)
  ok(err_lines and (err_lines.d[1] or ""):find("oops", 1, true) ~= nil and err_lines.ev == "stderr",
    "on_stderr (buffered) receives stderr lines")
  local env_opts = {
    env = { LWJOBTEST = "xyz" }, stdout_buffered = true,
  }
  local id5 = vim.fn.jobstart(sh(is_win and "echo %LWJOBTEST%" or "echo $LWJOBTEST"), env_opts)
  vim.fn.jobwait({ id5 }, 10000)
  eq(strip_cr(env_opts.stdout)[1], "xyz", "env extends the environment; buffered output without a callback lands in opts.stdout")
  local sb = root .. "/tests/.tmp-job"; paths.rm_rf(sb); paths.mkdirp(sb)
  local cwd_opts = { cwd = sb, stdout_buffered = true }
  local id6 = vim.fn.jobstart(is_win and { "cmd", "/d", "/c", "cd" } or { "pwd" }, cwd_opts)
  vim.fn.jobwait({ id6 }, 10000)
  local printed = (strip_cr(cwd_opts.stdout)[1] or ""):gsub("\\", "/"):lower()
  ok(printed:find("tests/.tmp-job", 1, true) ~= nil, "cwd option: the job runs in cwd (" .. printed .. ")")
  paths.rm_rf(sb)

  -- A string command runs through the platform shell.
  local str_opts = { stdout_buffered = true }
  local id8 = vim.fn.jobstart(is_win and "echo a b&echo c" or "echo a b; echo c", str_opts)
  eq(vim.fn.jobwait({ id8 }, 10000)[1], 0, "string cmd: exit 0")
  eq(table.concat(strip_cr(str_opts.stdout), "|"), "a b|c|", "string cmd: runs through the shell")

  -- The callbacks fire while a caller pumps the loop with vim.wait.
  local done = false
  vim.fn.jobstart(sh("exit 0"), { on_exit = function() done = true end })
  ok(vim.wait(10000, function() return done end), "on_exit fires under vim.wait")

  -- Timeout, stop, and bad ids.
  local long = is_win and { "ping", "-n", "30", "127.0.0.1" } or { "sleep", "30" }
  local id7 = vim.fn.jobstart(long, {})
  eq(vim.fn.jobwait({ id7 }, 100)[1], -1, "jobwait: -1 on timeout")
  eq(vim.fn.jobstop(id7), 1, "jobstop: 1 for a running job")
  local stopped = vim.fn.jobwait({ id7 }, 10000)[1]
  ok(stopped ~= -1 and stopped ~= 0, "jobwait after jobstop: the job ended (" .. tostring(stopped) .. ")")
  eq(vim.fn.jobstop(id7), 0, "jobstop: 0 for a finished job")
  eq(vim.fn.jobwait({ 987654 }, 10)[1], -3, "jobwait: -3 for an unknown id")

  -- Failures: an unresolvable program is never spawned (-1); bad args are 0.
  eq(vim.fn.jobstart({ "lw-no-such-program-xyz" }, {}), -1, "jobstart: -1 when the program is not executable")
  eq(vim.fn.jobstart({}, {}), 0, "jobstart: 0 for an empty argv")
end

print("remote execution under the shim (spec §18)")
do
  -- The executor, transport and sentinel protocol rely on vim.schedule /
  -- vim.wait / uv pipes; run them under the real shim (luvi host).
  local vim = require("loomworks.shim")
  package.path = root .. "/?.lua;" .. package.path
  local se = require("loomworks.remote.spec_exec")
  local is_win = package.config:sub(1, 1) == "\\"
  local sh = is_win and ((os.getenv("SystemRoot") or "C:/Windows"):gsub("\\", "/") .. "/System32/cmd.exe") or "/bin/sh"
  local args = is_win and { "/d", "/c", "echo one& (echo two)1>&2& exit 3" }
    or { "-c", "echo one; echo two 1>&2; exit 3" }
  local job, fail = se.run({ cmd = sh, args = args }, { label = "probe" })
  eq(job.lines[1], "one", "spec_exec: stdout line, CRLF normalised")
  eq(job.err_lines[1], "two", "spec_exec: stderr line")
  eq(job.code, 3, "spec_exec: exit status")
  ok(fail and fail:find("probe failed (exit 3)", 1, true) ~= nil, "spec_exec: failure names the step")
  local long = is_win and { "/d", "/c", "ping -n 30 127.0.0.1 >nul" } or { "-c", "sleep 30" }
  local tjob, tfail = se.run({ cmd = sh, args = long }, { label = "hang", timeout = 0.5 })
  ok(tjob.timed_out and tfail:find("timed out", 1, true) ~= nil, "spec_exec: hard timeout kills the step")
  local rel = se.run({ cmd = "sh", args = {} }, { label = "rel" })
  ok(rel.spawn_error ~= nil, "spec_exec: a bare program name is refused")

  local fx = require("tests.remote_fixtures")
  local dev = fx.device()
  local runner = fx.fake_runner_table()
  local t = require("loomworks.remote.transport").new({ runner = runner, serial = "SER1", backend = dev:backend() })
  dev.boards.SER1.files["/x/prog"] = { data = "p" }
  dev.behaviors.prog = function() return { out = { "hello" }, exit = 7 } end
  local req = { argv = { "/x/prog", "a b" }, cwd = "/x", env = { K = "v" }, library_dirs = { "/x" },
    nonce = require("loomworks.remote.transport").nonce() }
  local seen = {}
  local ejob, st = t:start_exec(req, { on_output = function(_, l) seen[#seen + 1] = l end })
  ejob:wait()
  eq(st.status, 7, "transport: status comes from the nonce sentinel")
  eq(table.concat(seen, "|"), "hello", "transport: sentinel / pid lines are not program output")
  local refused = t:start_exec({ argv = { "/x/prog" }, cwd = "/x", env = { ["A-B"] = "1" }, nonce = "n1" })
  eq(refused, nil, "transport: a non-portable env name is refused before any spec")
end

print("loomworks.housekeeping - leftovers outside the workspace under luvi (spec §16.40)")
do
  local vim = require("loomworks.shim")
  local hk = require("loomworks.housekeeping")
  local win = package.config:sub(1, 1) == "\\"
  local now = os.time()
  local old = now - 40 * 86400
  local base = (uv.os_tmpdir():gsub("\\", "/")) .. "/lw-hk-" .. tostring(uv.hrtime())
  paths.mkdirp(base)
  base = (uv.fs_realpath(base) or base):gsub("\\", "/")
  local data, tmp, outside = base .. "/data", base .. "/tmp", base .. "/outside"
  for _, d in ipairs({ data, tmp, outside, data .. "/pinned" }) do paths.mkdirp(d) end
  local function put(p, s) local f = assert(io.open(p, "wb")); f:write(s or "x"); f:close(); return p end
  put(outside .. "/precious.txt", "precious")
  put(data .. "/trust.key") -- lw's data directory (marker, spec §16.40)
  local o = { data = data, tmp_dirs = { tmp }, run_dirs = {}, sockets = false, exe = false,
    bundle = false, pin_version = false, now = now, force = true }
  -- A leftover, aged; and a near miss.
  local dl = put(data .. "/.dl-0.1.40.zip"); uv.fs_utime(dl, old, old)
  local near = put(data .. "/.dl-0.1.40.zip.keep"); uv.fs_utime(near, old, old)
  -- A file symlink and a directory link at leftover names (POSIX; Windows: junction).
  local flink = data .. "/.dl-0.1.41.zip"
  local fl = uv.fs_symlink(outside .. "/precious.txt", flink)
  local dlink = data .. "/.stage-0.1.41"
  local dli = uv.fs_symlink(outside, dlink, win and { junction = true } or nil)
  local items = hk.collect(o)
  local got = {}
  for _, it in ipairs(items) do got[it.path] = true end
  ok(got[dl] and not got[near], "an aged leftover is found, a near-miss name is not")
  ok(not got[flink] and not got[dlink], "links at leftover names are never candidates  (file link: "
    .. tostring(fl) .. ", dir link: " .. tostring(dli) .. ")")
  for _, it in ipairs(items) do hk.remove(it, now) end
  ok(uv.fs_lstat(dl) == nil and uv.fs_lstat(near) ~= nil, "the leftover is removed, the near miss kept")
  eq(readfile(outside .. "/precious.txt"), "precious", "a link target is never touched")
  -- The startup pass: once, then not again within the day.
  local dl2 = put(data .. "/.dl-0.1.42.zip"); uv.fs_utime(dl2, old, old)
  local r1 = hk.startup(nil, o)
  ok(r1 == 1 and uv.fs_lstat(dl2) == nil, "startup removes it  (" .. tostring(r1) .. ")")
  local dl3 = put(data .. "/.dl-0.1.43.zip"); uv.fs_utime(dl3, old, old)
  ok(hk.startup(nil, o) == nil and uv.fs_lstat(dl3) ~= nil, "startup runs at most once a day")
  -- Temp files of another user (shared /tmp) are never candidates.
  local x = put(tmp .. "/lw-test-" .. string.rep("c", 24) .. ".xml"); uv.fs_utime(x, old, old)
  local function has(list, p) for _, it in ipairs(list) do if it.path == p then return true end end end
  ok(has(hk.collect(o), x), "this user's aged temp leftover is found")
  if not win then
    local other = {}
    for k, v in pairs(o) do other[k] = v end
    other.uid = -12345
    ok(not has(hk.collect(other), x), "another user's temp file is not a candidate")
  end
  if not win then
    -- Sockets (spec §16.40 rule 5): a stale one (nobody listens) goes, a live
    -- one stays, both owned by us in a 0700 directory.
    local rd = base .. "/run"
    assert(uv.fs_mkdir(rd, tonumber("700", 8)))
    local stale = rd .. "/0123456789abcdef.sock"
    local live = rd .. "/fedcba9876543210.sock"
    -- Bind elsewhere and rename into place: libuv unlinks the name it bound
    -- on close, so the renamed file survives with nobody listening.
    local s1 = uv.new_pipe(false)
    assert(s1:bind(rd .. "/tmp1.sock"))
    assert(uv.fs_rename(rd .. "/tmp1.sock", stale))
    s1:close()
    local s2 = uv.new_pipe(false)
    assert(s2:bind(live))
    s2:listen(4, function() end)
    vim.wait(50)
    for _, p in ipairs({ stale, live }) do uv.fs_utime(p, now - 7200, now - 7200) end
    local so = { data = base .. "/nodata", tmp_dirs = {}, run_dirs = { rd }, sockets = true, exe = false, now = now,
      live_daemon_hashes = {} }
    local sit = hk.collect(so)
    local sg = {}
    for _, it in ipairs(sit) do sg[it.path] = it end
    ok(sg[stale] ~= nil and sg[live] == nil, "a socket refusing connections is stale; a listening one is not")
    for _, it in ipairs(sit) do hk.remove(it, now) end
    ok(uv.fs_lstat(stale) == nil and uv.fs_lstat(live) ~= nil, "the stale socket is removed, the live one kept")
    -- A daemon rebinding the name between test and removal is put back.
    local s3 = uv.new_pipe(false)
    assert(s3:bind(rd .. "/tmp3.sock")); assert(uv.fs_rename(rd .. "/tmp3.sock", stale)); s3:close()
    uv.fs_utime(stale, now - 7200, now - 7200)
    local again = hk.collect(so)
    local item
    for _, it in ipairs(again) do if it.path == stale then item = it end end
    ok(item ~= nil, "the second stale socket is found")
    if item then
      uv.fs_unlink(stale)
      local s4 = uv.new_pipe(false)
      assert(s4:bind(stale)); s4:listen(4, function() end)
      -- Old enough to pass the re-check, but not the file tested (its inode
      -- may well be reused; its modification time differs).
      uv.fs_utime(stale, now - 7300, now - 7300)
      local rok = hk.remove(item, now)
      ok(not rok and uv.fs_lstat(stale) ~= nil and uv.fs_lstat(stale).type == "socket",
        "a socket rebound meanwhile is put back")
      s4:close()
    end
    -- A socket named for a running daemon is never probed (no connection
    -- reaches it) and never a candidate.
    do
      local hits = 0
      local s6 = uv.new_pipe(false)
      local live6 = rd .. "/aaaaaaaaaaaaaaaa.sock"
      assert(s6:bind(live6))
      s6:listen(4, function() hits = hits + 1 end)
      uv.fs_utime(live6, now - 7200, now - 7200)
      local so6 = {}
      for k, v in pairs(so) do so6[k] = v end
      so6.live_daemon_hashes = { aaaaaaaaaaaaaaaa = true }
      local l6 = hk.collect(so6)
      vim.wait(200)
      ok(not has(l6, live6) and hits == 0, "a running daemon's socket is not connected to  (connections: " .. hits .. ")")
      so6.live_daemon_hashes = {}
      hk.collect(so6)
      vim.wait(200)
      ok(hits >= 1, "without that, the same socket would have been probed  (connections: " .. hits .. ")")
      s6:close()
    end
    -- Put back finds the name taken again: the moved socket is left, never unlinked.
    do
      local s7 = uv.new_pipe(false)
      assert(s7:bind(rd .. "/tmp7.sock")); assert(uv.fs_rename(rd .. "/tmp7.sock", stale)); s7:close()
      uv.fs_utime(stale, now - 7200, now - 7200)
      local it7
      for _, it in ipairs(hk.collect(so)) do if it.path == stale then it7 = it end end
      ok(it7 ~= nil, "a third stale socket is found")
      if it7 then
        local aside_seen
        local s8 = uv.new_pipe(false)
        hk._after_aside = function(_, aside)
          aside_seen = aside
          -- The tested file is replaced (a new inode, fresh mtime) and the
          -- name bound again by someone else before the check.
          uv.fs_unlink(aside)
          local s9 = uv.new_pipe(false); assert(s9:bind(aside .. "x")); assert(uv.fs_rename(aside .. "x", aside)); s9:close()
          assert(s8:bind(stale))
        end
        local rok, why = hk.remove(it7, now)
        hk._after_aside = nil
        ok(not rok and aside_seen and uv.fs_lstat(aside_seen) ~= nil and uv.fs_lstat(stale) ~= nil,
          "when the name is taken again, the moved socket stays  (" .. tostring(why) .. ")")
        s8:close()
        if aside_seen then uv.fs_unlink(aside_seen) end
      end
    end
    -- A run directory that is not 0700 is never cleaned.
    assert(uv.fs_chmod(rd, tonumber("755", 8)))
    local s5 = uv.new_pipe(false)
    assert(s5:bind(rd .. "/tmp5.sock")); assert(uv.fs_rename(rd .. "/tmp5.sock", stale)); s5:close()
    uv.fs_utime(stale, now - 7200, now - 7200)
    eq(#hk.collect(so), 0, "a run directory that is not 0700 is skipped")
    s2:close()
    vim.wait(20)
  end
  paths.rm_rf(base)
end

print("boot.signals — a write to a closed pipe is EPIPE, not SIGPIPE")
do
  local signals = require("boot.signals")
  if package.config:sub(1, 1) == "\\" then
    eq(signals.catch_sigpipe(), false, "no SIGPIPE on Windows")
  elseif not uv.pipe then
    ok(true, "skipped: this luv has no uv.pipe")
  else
    eq(signals.catch_sigpipe(), true, "the SIGPIPE handler is installed")
    eq(signals.catch_sigpipe(), true, "installing it again is a no-op")
    -- Without the handler this process would die here, of SIGPIPE.
    local fds = assert(uv.pipe())
    uv.fs_close(fds.read)
    local n, err = uv.fs_write(fds.write, "x")
    uv.fs_close(fds.write)
    ok(n == nil and tostring(err):find("EPIPE", 1, true) ~= nil,
      "the write fails with EPIPE and the process lives  (got " .. tostring(n) .. ", " .. tostring(err) .. ")")
  end
end

do -- self-update "what's new" pointer (spec 16.37)
  local bs = require("boot.bootstrap")
  eq(bs.whats_new_pointer("0.2.0-beta.9", "0.2.1", "global"),
    "what's new: lw release-notes --since 0.2.0-beta.9", "self-update pointer for a newer release")
  eq(bs.whats_new_pointer("0.2.0", "0.2.1", "lw.sh"),
    "what's new: ./lw.sh release-notes --since 0.2.0", "pointer uses the invoked form")
  eq(bs.whats_new_pointer("0.2.1", "0.2.1", "global"), nil, "no pointer when the version is unchanged")
  eq(bs.whats_new_pointer("0.2.1", "0.2.0", "global"), nil, "no pointer for a downgrade")
  eq(bs.whats_new_pointer(nil, "0.2.1", "global"), nil, "no pointer without an old version")
  eq(bs.whats_new_pointer("0.1.30", "0.1.40", "global"), nil, "no pointer for a release without notes")

  local sb = paths.norm(root .. "/tests/.tmp-whatsnew"); paths.rm_rf(sb); paths.mkdirp(sb)
  local saved = paths.data_dir
  paths.data_dir = function() return sb end
  bs.mark_release_seen("0.2.1")
  bs.mark_release_seen("0.2.0")
  paths.data_dir = saved
  local f = io.open(sb .. "/release-notes-seen", "rb")
  local seen = f and f:read("*a"):gsub("%s+", "")
  if f then f:close() end
  eq(seen, "0.2.1", "mark_release_seen records the version, raise-only")
  paths.rm_rf(sb)
end

print(string.format("\n%d passed, %d failed", pass, fail))
os.exit(fail == 0 and 0 or 1)
