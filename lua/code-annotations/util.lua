local M = {}

function M.project_root(bufnr)
  bufnr = bufnr or 0
  return vim.fs.root(bufnr, ".git") or vim.uv.cwd()
end

function M.rel_path(abs, bufnr)
  local root = M.project_root(bufnr)
  if abs:sub(1, #root + 1) == root .. "/" then
    return abs:sub(#root + 2)
  end
  return abs
end

function M.gen_id()
  return ("%x-%04x"):format(os.time(), math.random(0, 0xFFFF))
end

return M
