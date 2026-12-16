-- Entry point for Amber (https://github.com/rawnly/amber), which looks for
-- modules in lua/. The plugin itself is init.lua at the repository root, where
-- require("rex-worktrunk") finds it in a clone beside Rex's config.
-- Rex names a chunk by its path alone; plain Lua puts an @ before it.
local root = debug.getinfo(1, "S").source:match("^@?(.*)/lua/[^/]*$")
return dofile(root .. "/init.lua")
