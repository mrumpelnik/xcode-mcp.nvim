local M = {}

function M.create(name, callback, options)
  if vim.fn.exists(":" .. name) ~= 2 then
    vim.api.nvim_create_user_command(name, callback, options or {})
  end
end

function M.create_many(names, callback, options)
  for _, name in ipairs(names) do
    M.create(name, callback, options)
  end
end

return M
