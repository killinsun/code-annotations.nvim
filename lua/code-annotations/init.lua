local util = require("code-annotations.util")
local lsp = require("code-annotations.lsp")

local M = {}

local defaults = {
  store_dir = nil, -- nil = ~/.code-annotations/<project-slug>/
  notify_unresolved = true,
  render_debounce_ms = 200,
}
local config = {}

local ns = vim.api.nvim_create_namespace("code_annotations")
local data = {}
local marks = {} -- bufnr -> { key -> extmark_id }  (line: ann_id, symbol: ann_id:line)
local render_timers = {} -- bufnr -> uv timer

local function store_dir()
  if config.store_dir then
    vim.fn.mkdir(config.store_dir, "p")
    return config.store_dir
  end
  local root = util.project_root()
  local slug = root:gsub("^/", ""):gsub("/", "-")
  local dir = vim.fn.expand("~/.code-annotations/" .. slug)
  vim.fn.mkdir(dir, "p")
  return dir
end

local function sidecar_path()
  return store_dir() .. "/annotations.json"
end

local function is_symbol(ann)
  return ann.kind == "symbol"
end

function M.show_path()
  local path = sidecar_path()
  vim.fn.setreg("+", path)
  vim.notify(path .. " (copied)", vim.log.levels.INFO)
end

function M.load()
  local f = io.open(sidecar_path(), "r")
  if not f then
    data = {}
    return
  end
  local ok, parsed = pcall(vim.json.decode, f:read("*a"))
  f:close()
  data = (ok and type(parsed) == "table") and parsed or {}
end

function M.save()
  local path = sidecar_path()
  if #data == 0 then
    os.remove(path)
    return
  end
  local f = io.open(path, "w")
  if not f then
    vim.notify("code-annotations: failed to write " .. path, vim.log.levels.ERROR)
    return
  end
  f:write(vim.json.encode(data))
  f:close()
end

function M.add(file, line_start, line_end, text)
  local ann = {
    id = util.gen_id(),
    kind = "line",
    file = util.rel_path(file),
    line_start = line_start,
    line_end = line_end,
    text = text,
    created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    resolved = false,
  }
  table.insert(data, ann)
  M.save()
  M.render(0)
  return ann
end

function M.find_by_def(def)
  if not def then
    return nil
  end
  local file = def.file
  for _, ann in ipairs(data) do
    if is_symbol(ann) and ann.def_file == file and ann.def_line == def.line and ann.def_col == (def.col or 0) then
      return ann
    end
  end
end

function M.upsert_symbol(def, text)
  local existing = M.find_by_def(def)
  if existing then
    existing.text = text
    existing.resolved = false
    existing.name = def.name or existing.name
    M.save()
    M.render_all()
    return existing
  end
  local ann = {
    id = util.gen_id(),
    kind = "symbol",
    file = def.file,
    def_file = def.file,
    def_line = def.line,
    def_col = def.col or 0,
    name = def.name,
    text = text,
    created_at = os.date("!%Y-%m-%dT%H:%M:%SZ"),
    resolved = false,
  }
  table.insert(data, ann)
  M.save()
  M.render_all()
  return ann
end

function M.remove(id)
  for i, ann in ipairs(data) do
    if ann.id == id then
      table.remove(data, i)
      M.save()
      M.render_all()
      return true
    end
  end
  return false
end

function M.get_all()
  return data
end

function M.get_for_file(file)
  local rel = util.rel_path(file)
  local result = {}
  for _, ann in ipairs(data) do
    if not is_symbol(ann) and ann.file == rel then
      result[#result + 1] = ann
    end
  end
  return result
end

function M.get_symbol_anns()
  local result = {}
  for _, ann in ipairs(data) do
    if is_symbol(ann) then
      result[#result + 1] = ann
    end
  end
  return result
end

function M.find_line_at(file, line)
  local rel = util.rel_path(file)
  for _, ann in ipairs(data) do
    if not is_symbol(ann) and ann.file == rel and line >= ann.line_start and line <= ann.line_end then
      return ann
    end
  end
end

--- 互換エイリアス
function M.find_at_line(file, line)
  return M.find_line_at(file, line)
end

--- 行アノテ、または（同期では）定義行にいるシンボルアノテ
function M.find_at_cursor()
  local file = vim.api.nvim_buf_get_name(0)
  local line = vim.fn.line(".")
  local rel = util.rel_path(file)
  for _, ann in ipairs(data) do
    if is_symbol(ann) and not ann.resolved and ann.def_file == rel and ann.def_line == line then
      return ann
    end
  end
  return M.find_line_at(file, line)
end

--- LSP で定義を辿ってシンボルアノテを探す。cb(ann|nil)
function M.find_symbol_at_cursor_async(cb)
  local bufnr = vim.api.nvim_get_current_buf()
  lsp.resolve_definition(bufnr, function(def)
    vim.schedule(function()
      if not def then
        cb(nil)
        return
      end
      local ann = M.find_by_def(def)
      if ann and not ann.resolved then
        cb(ann)
      else
        cb(nil)
      end
    end)
  end)
end

function M.toggle_resolve_at_cursor()
  local ann = M.find_at_cursor()
  if ann then
    ann.resolved = not ann.resolved
    M.save()
    M.render_all()
    vim.notify(ann.resolved and "Resolved" or "Unresolved", vim.log.levels.INFO)
    return
  end
  M.find_symbol_at_cursor_async(function(found)
    if not found then
      vim.notify("No annotation at cursor", vim.log.levels.WARN)
      return
    end
    found.resolved = not found.resolved
    M.save()
    M.render_all()
    vim.notify(found.resolved and "Resolved" or "Unresolved", vim.log.levels.INFO)
  end)
end

function M.get_unresolved_for_file(file)
  local rel = util.rel_path(file)
  local result = {}
  for _, ann in ipairs(data) do
    if ann.resolved then
      goto continue
    end
    if is_symbol(ann) then
      if ann.def_file == rel then
        result[#result + 1] = ann
      end
    elseif ann.file == rel then
      result[#result + 1] = ann
    end
    ::continue::
  end
  return result
end

local function place_line_ann(bufnr, ann, total)
  local row = ann.line_start - 1
  local end_row = math.min(ann.line_end - 1, total - 1)
  if row < 0 or row >= total then
    return
  end
  local mark_id = vim.api.nvim_buf_set_extmark(bufnr, ns, row, 0, {
    sign_text = "▎",
    sign_hl_group = "CodeAnnotationSign",
    virt_text = { { "  " .. ann.text, "CodeAnnotationText" } },
    virt_text_pos = "eol",
    priority = 20,
  })
  marks[bufnr][ann.id] = mark_id
  for r = row + 1, end_row do
    vim.api.nvim_buf_set_extmark(bufnr, ns, r, 0, {
      sign_text = "▎",
      sign_hl_group = "CodeAnnotationSign",
      priority = 20,
    })
  end
end

function M.render(bufnr)
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if not vim.api.nvim_buf_is_valid(bufnr) or vim.bo[bufnr].buftype ~= "" then
    return
  end

  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  marks[bufnr] = {}

  local file = vim.api.nvim_buf_get_name(bufnr)
  if file == "" then
    return
  end

  -- 行アノテのみインライン表示。シンボルアノテは <leader>k で見る
  local total = vim.api.nvim_buf_line_count(bufnr)
  for _, ann in ipairs(M.get_for_file(file)) do
    if not ann.resolved then
      place_line_ann(bufnr, ann, total)
    end
  end
end

function M.render_debounced(bufnr)
  if bufnr == 0 then
    bufnr = vim.api.nvim_get_current_buf()
  end
  if render_timers[bufnr] then
    render_timers[bufnr]:stop()
    render_timers[bufnr]:close()
  end
  local timer = vim.uv.new_timer()
  render_timers[bufnr] = timer
  timer:start(
    config.render_debounce_ms or 200,
    0,
    vim.schedule_wrap(function()
      if render_timers[bufnr] then
        render_timers[bufnr]:close()
        render_timers[bufnr] = nil
      end
      M.render(bufnr)
    end)
  )
end

function M.render_all()
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buftype == "" then
      M.render_debounced(buf)
    end
  end
end

function M.sync_positions(bufnr)
  local buf_marks = marks[bufnr]
  if not buf_marks then
    return
  end
  local file = vim.api.nvim_buf_get_name(bufnr)
  local rel = util.rel_path(file)
  local changed = false

  for _, ann in ipairs(data) do
    if not is_symbol(ann) and ann.file == rel and buf_marks[ann.id] then
      local ok, pos = pcall(vim.api.nvim_buf_get_extmark_by_id, bufnr, ns, buf_marks[ann.id], {})
      if ok and pos and #pos >= 1 then
        local new_start = pos[1] + 1
        if new_start ~= ann.line_start then
          local range = ann.line_end - ann.line_start
          ann.line_start = new_start
          ann.line_end = new_start + range
          changed = true
        end
      end
    end
  end

  if changed then
    M.save()
  end
end

function M.add_visual()
  local start_line = vim.fn.line("'<")
  local end_line = vim.fn.line("'>")
  local file = vim.api.nvim_buf_get_name(0)

  vim.ui.input({ prompt = "Annotation: " }, function(text)
    if text and text ~= "" then
      M.add(file, start_line, end_line, text)
    end
  end)
end

function M.add_at_cursor()
  local line = vim.fn.line(".")
  local file = vim.api.nvim_buf_get_name(0)
  local bufnr = vim.api.nvim_get_current_buf()

  lsp.resolve_definition(bufnr, function(def)
    vim.schedule(function()
      if def then
        local prompt = ("Annotation @%s: "):format(def.name or "?")
        vim.ui.input({ prompt = prompt }, function(text)
          if text and text ~= "" then
            M.upsert_symbol(def, text)
            vim.notify("Symbol annotation: " .. (def.name or def.file), vim.log.levels.INFO)
          end
        end)
      else
        vim.ui.input({ prompt = "Annotation (line): " }, function(text)
          if text and text ~= "" then
            M.add(file, line, line, text)
            vim.notify("Line annotation (LSP definition not found)", vim.log.levels.WARN)
          end
        end)
      end
    end)
  end)
end

function M.delete_at_cursor()
  local ann = M.find_at_cursor()
  if ann then
    M.remove(ann.id)
    vim.notify("Annotation removed", vim.log.levels.INFO)
    return
  end
  M.find_symbol_at_cursor_async(function(found)
    if found then
      M.remove(found.id)
      vim.notify("Annotation removed", vim.log.levels.INFO)
    else
      vim.notify("No annotation at cursor", vim.log.levels.WARN)
    end
  end)
end

local function ann_label(ann)
  if not ann or ann.resolved or not ann.text then
    return nil
  end
  if ann.name then
    return ("@%s: %s"):format(ann.name, ann.text)
  end
  return ann.text
end

--- LSP の型情報（hover）＋アノテーション。
--- Neovim 0.12 の vim.lsp.buf.hover は handlers を通さないので、
--- open_floating_preview を一度だけラップして追記する。
function M.hover()
  local bufnr = vim.api.nvim_get_current_buf()
  local line_ann = M.find_line_at(vim.api.nvim_buf_get_name(bufnr), vim.fn.line("."))

  local function run(ann_text)
    local hover_opts = {
      border = "single",
      -- フロートにフォーカスしない（入ると CursorMoved で閉じず :q が必要になる）
      focus = false,
      close_events = { "CursorMoved", "CursorMovedI", "InsertCharPre", "BufLeave" },
    }

    if not ann_text then
      vim.lsp.buf.hover(hover_opts)
      return
    end

    local util = vim.lsp.util
    local orig_open = util.open_floating_preview
    local pending = true
    local function restore()
      if pending then
        pending = false
        util.open_floating_preview = orig_open
      end
    end

    util.open_floating_preview = function(contents, syntax, opts)
      restore()
      opts = vim.tbl_extend("force", opts or {}, hover_opts)
      if type(contents) == "table" then
        local lines = vim.deepcopy(contents)
        vim.list_extend(lines, { "", "---", "**Annotation**", ann_text })
        return orig_open(lines, syntax, opts)
      end
      return orig_open(contents, syntax, opts)
    end

    -- hover が空振りしてもラップが残らないようにする
    vim.defer_fn(restore, 5000)

    local ok, err = pcall(vim.lsp.buf.hover, hover_opts)
    if not ok then
      restore()
      vim.notify("code-annotations hover: " .. tostring(err), vim.log.levels.ERROR)
    end
  end

  M.find_symbol_at_cursor_async(function(sym)
    run(ann_label(sym) or ann_label(line_ann))
  end)
end

function M.list()
  local ok = pcall(require, "telescope")
  if ok then
    M._list_telescope()
  else
    M._list_qf()
  end
end

function M._list_telescope()
  local pickers = require("telescope.pickers")
  local finders = require("telescope.finders")
  local conf = require("telescope.config").values
  local actions = require("telescope.actions")
  local action_state = require("telescope.actions.state")

  if #data == 0 then
    vim.notify("No annotations", vim.log.levels.INFO)
    return
  end

  local root = util.project_root()
  pickers
    .new({}, {
      prompt_title = "Code Annotations",
      finder = finders.new_table({
        results = data,
        entry_maker = function(ann)
          local loc
          if is_symbol(ann) then
            loc = (ann.def_file or "?") .. ":" .. (ann.def_line or "?") .. " @" .. (ann.name or "?")
          else
            loc = ann.file .. ":" .. ann.line_start
          end
          return {
            value = ann,
            display = loc .. "  " .. ann.text,
            ordinal = loc .. " " .. ann.text,
            filename = root .. "/" .. (ann.def_file or ann.file),
            lnum = ann.def_line or ann.line_start,
          }
        end,
      }),
      sorter = conf.generic_sorter({}),
      previewer = conf.grep_previewer({}),
      attach_mappings = function(prompt_bufnr, map)
        map("n", "dd", function()
          local entry = action_state.get_selected_entry()
          if entry then
            M.remove(entry.value.id)
            actions.close(prompt_bufnr)
            vim.schedule(function()
              M.list()
            end)
          end
        end)
        return true
      end,
    })
    :find()
end

function M._list_qf()
  local root = util.project_root()
  local items = {}
  for _, ann in ipairs(data) do
    items[#items + 1] = {
      filename = root .. "/" .. (ann.def_file or ann.file),
      lnum = ann.def_line or ann.line_start,
      end_lnum = ann.line_end or ann.def_line,
      text = (is_symbol(ann) and ("@" .. (ann.name or "?") .. " ") or "") .. ann.text,
    }
  end
  if #items == 0 then
    vim.notify("No annotations", vim.log.levels.INFO)
    return
  end
  vim.fn.setqflist(items, "r")
  vim.cmd("copen")
end

function M.export()
  local root = util.project_root()
  local exported = {}
  for _, ann in ipairs(data) do
    if ann.resolved then
      goto continue
    end
    local entry = vim.deepcopy(ann)
    entry.id = nil
    entry.created_at = nil
    if not is_symbol(ann) then
      local filepath = root .. "/" .. ann.file
      local f = io.open(filepath, "r")
      if f then
        local lines = {}
        local i = 1
        for line in f:lines() do
          if i >= ann.line_start and i <= ann.line_end then
            lines[#lines + 1] = line
          end
          if i > ann.line_end then
            break
          end
          i = i + 1
        end
        f:close()
        entry.code_snippet = table.concat(lines, "\n")
      end
    end
    exported[#exported + 1] = entry
    ::continue::
  end
  return exported
end

function M.export_to_file()
  local exported = M.export()
  if #exported == 0 then
    vim.notify("No annotations to export", vim.log.levels.INFO)
    return
  end
  local path = store_dir() .. "/export.json"
  local f = io.open(path, "w")
  if not f then
    vim.notify("Failed to write " .. path, vim.log.levels.ERROR)
    return
  end
  f:write(vim.json.encode(exported))
  f:close()
  vim.notify("Exported " .. #exported .. " annotations → " .. path, vim.log.levels.INFO)
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", defaults, opts or {})
  vim.api.nvim_set_hl(0, "CodeAnnotationSign", { link = "DiagnosticWarn", default = true })
  vim.api.nvim_set_hl(0, "CodeAnnotationText", { link = "DiagnosticWarn", default = true })
  vim.api.nvim_set_hl(0, "CodeAnnotationResolved", { link = "Comment", default = true })

  M.load()

  local group = vim.api.nvim_create_augroup("code_annotations", { clear = true })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    callback = function(args)
      if vim.bo[args.buf].buftype == "" then
        M.render_debounced(args.buf)
        if config.notify_unresolved then
          local file = vim.api.nvim_buf_get_name(args.buf)
          local unresolved = M.get_unresolved_for_file(file)
          if #unresolved > 0 then
            vim.notify(#unresolved .. " unresolved annotation(s)", vim.log.levels.WARN)
          end
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "BufWritePost", "LspAttach" }, {
    group = group,
    callback = function(args)
      if args.buf and vim.api.nvim_buf_is_valid(args.buf) and vim.bo[args.buf].buftype == "" then
        if args.event == "BufWritePost" then
          M.sync_positions(args.buf)
        end
        M.render_debounced(args.buf)
      end
    end,
  })
end

return M
