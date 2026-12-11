-- Lädt den Rust-Kern (quickopen_core). Gibt das Modul oder nil, fehlermeldung zurück.
local uv = vim.uv or vim.loop

local function plugin_root()
  local src = debug.getinfo(1, "S").source:sub(2)
  return vim.fn.fnamemodify(src, ":p:h:h:h")
end

local loaded, err_msg

return function()
  if loaded ~= nil then return loaded or nil, err_msg end
  local root = plugin_root()
  local candidates = {
    root .. "/lib/quickopen_core.so",
    root .. "/lib/quickopen_core.dll",
    root .. "/rust/target/release/libquickopen_core.so",
    root .. "/rust/target/release/libquickopen_core.dylib",
    root .. "/rust/target/release/quickopen_core.dll",
  }
  local errs = {}
  for _, p in ipairs(candidates) do
    if uv.fs_stat(p) then
      local f, e = package.loadlib(p, "luaopen_quickopen_core")
      if f then
        local ok, mod = pcall(f)
        if ok and type(mod) == "table" then
          loaded = mod
          return mod
        end
        errs[#errs + 1] = p .. ": " .. tostring(mod)
      else
        errs[#errs + 1] = p .. ": " .. tostring(e)
      end
    end
  end
  loaded = false
  err_msg = #errs > 0 and table.concat(errs, "\n") or "nicht gebaut (cd rust && cargo build --release)"
  return nil, err_msg
end
