local util = require("code-annotations.util")

local M = {}

local function first_location(result)
  if not result then
    return nil
  end
  if result.uri or result.targetUri then
    return result
  end
  if type(result) == "table" and #result > 0 then
    return result[1]
  end
  return nil
end

local function location_to_def(loc)
  if not loc then
    return nil
  end
  local uri = loc.targetUri or loc.uri
  local range = loc.targetSelectionRange or loc.targetRange or loc.range
  if not uri or not range then
    return nil
  end
  local path = vim.uri_to_fname(uri)
  return {
    file = util.rel_path(path),
    abs = path,
    line = range.start.line + 1,
    col = range.start.character,
  }
end

--- カーソル位置の定義を LSP で解決。cb(def|nil)
function M.resolve_definition(bufnr, cb)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/definition" })
  if #clients == 0 then
    cb(nil)
    return
  end

  local params = vim.lsp.util.make_position_params(nil, clients[1].offset_encoding or "utf-16")
  vim.lsp.buf_request(bufnr, "textDocument/definition", params, function(err, result)
    if err or not result then
      cb(nil)
      return
    end
    local def = location_to_def(first_location(result))
    if def then
      local word = vim.fn.expand("<cword>")
      def.name = word ~= "" and word or nil
    end
    cb(def)
  end)
end

--- 定義位置の全参照を取得。cb(locations) locations = { {file, abs, line, col} }
function M.collect_references(def, bufnr, cb)
  bufnr = bufnr or vim.api.nvim_get_current_buf()
  if not def or not def.abs then
    cb({})
    return
  end

  local clients = vim.lsp.get_clients({ bufnr = bufnr, method = "textDocument/references" })
  if #clients == 0 then
    -- 定義ファイルを開いて再試行できるクライアントが無ければ定義行のみ
    cb({
      { file = def.file, abs = def.abs, line = def.line, col = def.col or 0 },
    })
    return
  end

  local params = {
    textDocument = { uri = vim.uri_from_fname(def.abs) },
    position = { line = def.line - 1, character = def.col or 0 },
    context = { includeDeclaration = true },
  }

  vim.lsp.buf_request(bufnr, "textDocument/references", params, function(err, result)
    if err or type(result) ~= "table" then
      cb({
        { file = def.file, abs = def.abs, line = def.line, col = def.col or 0 },
      })
      return
    end
    local locs = {}
    local list = result.uri and { result } or result
    for _, loc in ipairs(list) do
      local d = location_to_def(loc)
      if d then
        locs[#locs + 1] = d
      end
    end
    if #locs == 0 then
      locs[1] = { file = def.file, abs = def.abs, line = def.line, col = def.col or 0 }
    end
    cb(locs)
  end)
end

return M
