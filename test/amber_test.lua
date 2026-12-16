-- Tests loading the plugin the way Amber does: the module in lua/ is loaded by
-- its absolute path, then setup is called with the spec's opts and a context.
--
--   luajit test/amber_test.lua

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path

local t = require("helper")
local fake = require("fake_rex").install()

local ENTRY = t.root .. "/lua/rex-worktrunk.lua"
local file = assert(io.open(ENTRY))
local code = file:read("*a")
file:close()

-- Rex names a chunk by its path alone, plain Lua by "@" and its path.
for _, chunk_name in ipairs{ ENTRY, "@" .. ENTRY } do
  t.section("loading through Amber as " .. chunk_name:gsub("^(@?).*/", "%1…/"))
  fake:reset()
  local M = assert((loadstring or load)(code, chunk_name))("rex-worktrunk")
  M.setup({ group = "tab" }, { name = "haxybaxy/rex-worktrunk", dir = t.root, module_dir = t.root })
  for _, name in ipairs{ "worktree", "worktree_remove", "worktree_go", "worktree_close" } do
    t.check("registers " .. name, fake.actions[name] ~= nil)
  end
  t.check("applies the spec's opts", M.options.group == "tab", M.options.group)
  t.check("finds worktrunk.sh at the repository root",
    M.options.script == t.root .. "/worktrunk.sh", M.options.script)
  t.check("logs nothing", #fake.logs == 0)
end

t.done(function() fake:cleanup() end)
