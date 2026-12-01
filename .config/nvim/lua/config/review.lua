-- Branch review mode: gitsigns against the merge-base with master or main, plus line
-- annotations stored by ~/.local/bin/review-note, which a Claude /review
-- session picks up for discussion.
local M = {}

local namespace = vim.api.nvim_create_namespace 'review_notes'
local augroup_name = 'review_notes'
local active = false
local root = nil
local base = nil
local notes = {}
local viewed = {}
local changed = {}
local watcher = nil
-- placements[buffer][line] = notes drawn on that line, for edit and remove.
local placements = {}
local mappings = {}
-- Claude runs in the directory nvim was started in, which may be a worktree.
local start_directory = vim.fn.getcwd()
local claude = { buffer = nil, job = nil }

local function run(command)
  local result = vim.system(command, { cwd = root, text = true }):wait()
  if result.code ~= 0 then
    vim.notify(result.stderr, vim.log.levels.ERROR)
    return nil
  end
  return vim.trim(result.stdout)
end

local function load_notes()
  local output = run { 'review-note', 'list' }
  notes = output and vim.json.decode(output) or {}
end

local function load_viewed()
  viewed = {}
  local output = run { 'review-note', 'viewed' }
  for _, file in ipairs(output and vim.json.decode(output) or {}) do
    viewed[file] = true
  end
end

-- Files changed against the base, with added and removed line counts.
local function load_changed()
  changed = {}
  local output = run { 'git', 'diff', '--numstat', base }
  for _, line in ipairs(vim.split(output or '', '\n', { trimempty = true })) do
    local added, removed, file = line:match '^(%S+)\t(%S+)\t(.+)$'
    table.insert(changed, { file = file, added = added, removed = removed })
  end
end

local function is_open(note)
  return note.status == 'open'
end

-- Closest match of the stored code to the stored line, so a note follows its
-- code when later commits shift it. If the code is gone the note is outdated
-- and stays on its stored line.
local function locate(buffer_lines, note)
  local code_lines = vim.split(note.code, '\n')
  local best = nil
  for first = 1, #buffer_lines - #code_lines + 1 do
    local matches = true
    for offset, code_line in ipairs(code_lines) do
      if buffer_lines[first + offset - 1] ~= code_line then
        matches = false
        break
      end
    end
    if matches and (best == nil or math.abs(first - note.start) < math.abs(best - note.start)) then
      best = first
    end
  end
  return math.min(best or note.start, math.max(#buffer_lines, 1)), best == nil
end

-- Resolved notes that still need the author stay visible; the rest dim.
local outcome_highlights = { fix = 'DiagnosticError', ['open question'] = 'DiagnosticWarn' }

local function draw(buffer)
  vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  placements[buffer] = {}
  local name = vim.api.nvim_buf_get_name(buffer)
  if name == '' or not vim.startswith(name, root .. '/') then
    return
  end
  local relative = name:sub(#root + 2)
  local buffer_lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
  for _, note in ipairs(notes) do
    if note.file == relative then
      local line, outdated = locate(buffer_lines, note)
      local sign = note.author == 'claude' and '◆' or '»'
      local text = note.author and '[' .. note.author .. '] ' .. note.note or note.note
      local highlight = 'Comment'
      if note.status == 'open' then
        highlight = 'DiagnosticInfo'
      elseif note.status == 'todo' then
        highlight = 'DiagnosticHint'
        text = '[todo] ' .. text
      else
        local outcome_type = note.outcome:match '^([^:]+)'
        highlight = outcome_highlights[outcome_type] or 'Comment'
        text = '[' .. outcome_type .. '] ' .. text
      end
      if outdated then
        highlight = 'Comment'
        text = '(outdated) ' .. text
      end
      local replies = #(note.thread or {})
      if replies > 0 then
        text = text .. (' · %d %s'):format(replies, replies == 1 and 'reply' or 'replies')
      end
      placements[buffer][line] = placements[buffer][line] or {}
      table.insert(placements[buffer][line], note)
      vim.api.nvim_buf_set_extmark(buffer, namespace, line - 1, 0, {
        sign_text = sign,
        sign_hl_group = highlight,
        virt_text = { { ' ' .. sign .. ' ' .. text, highlight } },
        virt_text_pos = 'eol',
      })
    end
  end
end

local function draw_all()
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buffer) then
      draw(buffer)
    end
  end
end

local function file_items()
  local open_counts = {}
  for _, note in ipairs(notes) do
    if is_open(note) then
      open_counts[note.file] = (open_counts[note.file] or 0) + 1
    end
  end
  local items = {}
  for _, entry in ipairs(changed) do
    local parts = { viewed[entry.file] and '✓' or ' ', ('+%s -%s'):format(entry.added, entry.removed) }
    if open_counts[entry.file] then
      table.insert(parts, ('%d open'):format(open_counts[entry.file]))
    end
    table.insert(items, { filename = root .. '/' .. entry.file, lnum = 1, text = table.concat(parts, '  ') })
  end
  return items
end

local function note_items()
  local items = {}
  for _, note in ipairs(notes) do
    if note.status ~= 'resolved' then
      local path = root .. '/' .. note.file
      local line = note.start
      if vim.fn.filereadable(path) == 1 then
        line = locate(vim.fn.readfile(path), note)
      end
      local prefix = note.status == 'todo' and '[todo] ' or ''
      table.insert(items, { filename = path, lnum = line, text = prefix .. '[' .. (note.author or '') .. '] ' .. note.note })
    end
  end
  return items
end

local files_title = 'Review: changed files'
local notes_title = 'Review: unresolved notes'

-- Keeps a review list current if it is the quickfix list on display,
-- staying at the same entry where it still exists.
local function refresh_quickfix()
  local current = vim.fn.getqflist { title = 0, idx = 0 }
  local items = nil
  if current.title == files_title then
    items = file_items()
  elseif current.title == notes_title then
    items = note_items()
  end
  if items then
    local index = math.max(math.min(current.idx, #items), 1)
    vim.fn.setqflist({}, 'r', { title = current.title, items = items, idx = index })
  end
end

local function refresh()
  load_notes()
  load_viewed()
  draw_all()
  refresh_quickfix()
  vim.cmd.redrawstatus()
end

function M.status()
  if not active then
    return ''
  end
  local viewed_count = 0
  for _, entry in ipairs(changed) do
    if viewed[entry.file] then
      viewed_count = viewed_count + 1
    end
  end
  local open_count = #vim.tbl_filter(is_open, notes)
  return ('review %d/%d files · %d open'):format(viewed_count, #changed, open_count)
end

local function list_files()
  vim.fn.setqflist({}, ' ', { title = files_title, items = file_items() })
  vim.cmd.copen()
end

local function list_notes()
  vim.fn.setqflist({}, ' ', { title = notes_title, items = note_items() })
  vim.cmd.copen()
end

local function jump(direction)
  local lines = vim.tbl_keys(placements[vim.api.nvim_get_current_buf()] or {})
  table.sort(lines)
  local current = vim.fn.line '.'
  local target = nil
  for _, line in ipairs(lines) do
    if direction > 0 and line > current and target == nil then
      target = line
    elseif direction < 0 and line < current then
      target = line
    end
  end
  if target == nil then
    vim.notify('no further review note in this file', vim.log.levels.INFO)
    return
  end
  vim.api.nvim_win_set_cursor(0, { target, 0 })
end

-- Review order: changed files as listed by <leader>vl, then any other file,
-- each by line.
local function file_rank(file)
  for index, entry in ipairs(changed) do
    if entry.file == file then
      return index
    end
  end
  return math.huge
end

local function in_review_order(left, right)
  if left.rank ~= right.rank then
    return left.rank < right.rank
  end
  if left.file ~= right.file then
    return (left.file or '') < (right.file or '')
  end
  return left.line < right.line
end

-- Todos are for the author, not open issues.
local function open_positions()
  local positions = {}
  for _, note in ipairs(notes) do
    if is_open(note) then
      local path = root .. '/' .. note.file
      local buffer = vim.fn.bufnr(path)
      local lines = {}
      if buffer ~= -1 and vim.api.nvim_buf_is_loaded(buffer) then
        lines = vim.api.nvim_buf_get_lines(buffer, 0, -1, false)
      elseif vim.fn.filereadable(path) == 1 then
        lines = vim.fn.readfile(path)
      end
      table.insert(positions, { file = note.file, line = (locate(lines, note)), rank = file_rank(note.file) })
    end
  end
  table.sort(positions, in_review_order)
  return positions
end

-- Next or previous open note, continuing into other files and wrapping
-- around at the ends.
local function jump_open(direction)
  local positions = open_positions()
  if #positions == 0 then
    vim.notify('no open review notes', vim.log.levels.INFO)
    return
  end
  local name = vim.api.nvim_buf_get_name(0)
  local current_file = vim.startswith(name, root .. '/') and name:sub(#root + 2) or nil
  local current = { file = current_file, line = vim.fn.line '.', rank = file_rank(current_file) }
  local target = nil
  if direction > 0 then
    for _, position in ipairs(positions) do
      if in_review_order(current, position) then
        target = position
        break
      end
    end
    target = target or positions[1]
  else
    for index = #positions, 1, -1 do
      if in_review_order(positions[index], current) then
        target = positions[index]
        break
      end
    end
    target = target or positions[#positions]
  end
  if target.file ~= current_file then
    vim.cmd.edit(vim.fn.fnameescape(root .. '/' .. target.file))
  end
  vim.api.nvim_win_set_cursor(0, { target.line, 0 })
end

local function annotate(todo)
  local first, last = vim.fn.line 'v', vim.fn.line '.'
  if vim.fn.mode():match '^[vV\22]' == nil then
    first = last
  else
    vim.api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
  end
  first, last = math.min(first, last), math.max(first, last)
  local file = vim.api.nvim_buf_get_name(0)
  vim.ui.input({ prompt = todo and 'Todo for the author: ' or 'Review note: ' }, function(note)
    if note == nil or note == '' then
      return
    end
    local command = { 'review-note', 'add', file, tostring(first), tostring(last), note }
    if todo then
      table.insert(command, '--todo')
    end
    if run(command) then
      refresh()
    end
  end)
end

-- Numbered pick where a bare Enter takes item default_index (first if
-- omitted); Esc cancels.
local function choose(prompt, items, format_item, default_index)
  default_index = default_index or 1
  local lines = { prompt }
  for index, item in ipairs(items) do
    table.insert(lines, ('%d: %s'):format(index, format_item(item)))
  end
  local cancelled = '\27'
  local answer = vim.fn.input { prompt = table.concat(lines, '\n') .. ('\nNumber (Enter = %d): '):format(default_index), cancelreturn = cancelled }
  if answer == cancelled then
    return nil
  end
  if answer == '' then
    return items[default_index]
  end
  local item = items[tonumber(answer)]
  if item == nil then
    vim.notify('no choice ' .. answer, vim.log.levels.WARN)
  end
  return item
end

-- Calls on_note with the note on the cursor line, asking which one if several.
local function with_note_at_cursor(on_note)
  local buffer_placements = placements[vim.api.nvim_get_current_buf()] or {}
  local candidates = buffer_placements[vim.fn.line '.'] or {}
  if #candidates == 0 then
    vim.notify('no review note on this line', vim.log.levels.WARN)
  elseif #candidates == 1 then
    on_note(candidates[1])
  else
    local note = choose('Review note:', candidates, function(candidate)
      return candidate.note
    end)
    if note then
      on_note(note)
    end
  end
end

-- Float like gitsigns' blame_line, for notes too long for the virtual text.
local function show()
  local buffer_placements = placements[vim.api.nvim_get_current_buf()] or {}
  local candidates = buffer_placements[vim.fn.line '.'] or {}
  if #candidates == 0 then
    vim.notify('no review note on this line', vim.log.levels.WARN)
    return
  end
  local lines = {}
  for index, note in ipairs(candidates) do
    if index > 1 then
      vim.list_extend(lines, { '', '---', '' })
    end
    table.insert(lines, ('**%s** #%d %s'):format(note.author or '', note.id, note.status))
    vim.list_extend(lines, vim.split(note.note, '\n'))
    for _, reply in ipairs(note.thread or {}) do
      table.insert(lines, '')
      vim.list_extend(lines, vim.split('> **' .. reply.author .. ':** ' .. reply.text, '\n'))
    end
    if note.outcome ~= vim.NIL and note.outcome ~= nil then
      vim.list_extend(lines, { '', '_Outcome:_ ' .. note.outcome })
    elseif note.suggestion ~= vim.NIL and note.suggestion ~= nil then
      vim.list_extend(lines, { '', '_Suggested outcome:_ ' .. note.suggestion })
    end
  end
  vim.lsp.util.open_floating_preview(lines, 'markdown', { border = 'rounded', max_width = 80 })
end

local function edit()
  with_note_at_cursor(function(note)
    vim.ui.input({ prompt = 'Review note: ', default = note.note }, function(text)
      if text == nil or text == '' or text == note.note then
        return
      end
      if run { 'review-note', 'edit', tostring(note.id), text } then
        refresh()
      end
    end)
  end)
end

local function reply()
  with_note_at_cursor(function(note)
    vim.ui.input({ prompt = 'Reply: ' }, function(text)
      if text == nil or text == '' then
        return
      end
      if run { 'review-note', 'reply', tostring(note.id), text } then
        refresh()
      end
    end)
  end)
end

local outcome_types = { 'fix', "won't fix", 'answered', 'open question' }

-- The type comes first so the report can be scanned. Numbers stay fixed;
-- Claude's suggested type is marked and is what a bare Enter picks. Enter on
-- the text takes Claude's reason when the type is the one Claude suggested,
-- and leaves the bare type otherwise.
local function resolve()
  with_note_at_cursor(function(note)
    local suggestion = note.suggestion ~= vim.NIL and note.suggestion or nil
    local suggested_type, suggested_reason = nil, nil
    if suggestion then
      suggested_type, suggested_reason = suggestion:match '^([^:]+):%s*(.*)$'
      suggested_type = suggested_type or suggestion
    end
    local default_index = 1
    for index, outcome_type in ipairs(outcome_types) do
      if outcome_type == suggested_type then
        default_index = index
      end
    end
    local outcome_type = choose('Outcome:', outcome_types, function(item)
      return item == suggested_type and item .. ' *' or item
    end, default_index)
    if outcome_type == nil then
      return
    end
    local reason = outcome_type == suggested_type and suggested_reason ~= '' and suggested_reason or nil
    local prompt = outcome_type .. ': '
    if reason then
      prompt = ('(Enter = Claude: %s)\n%s'):format(reason, prompt)
    elseif suggestion then
      prompt = ('(Claude suggested %s)\n%s'):format(suggestion, prompt)
    end
    vim.ui.input({ prompt = prompt }, function(text)
      if text == nil then
        return
      end
      text = text ~= '' and text or reason
      local outcome = text and outcome_type .. ': ' .. text or outcome_type
      local command = { 'review-note', 'resolve', tostring(note.id), outcome }
      local group = run { 'review-note', 'group', tostring(note.id) }
      local group_size = group and #vim.json.decode(group) or 1
      if group_size > 1 then
        local choice = vim.fn.confirm(
          ('Resolve all %d open notes of this finding as "%s"?'):format(group_size, outcome),
          '&Yes, all\n&Only this one',
          1
        )
        if choice == 0 then
          return
        end
        if choice == 1 then
          table.insert(command, '--group')
        end
      end
      if run(command) then
        refresh()
      end
    end)
  end)
end

local function remove()
  with_note_at_cursor(function(note)
    if vim.fn.confirm('Remove review note "' .. note.note .. '"?', '&Yes\n&No', 1) ~= 1 then
      return
    end
    if run { 'review-note', 'remove', tostring(note.id) } then
      refresh()
    end
  end)
end

local function toggle_viewed()
  local file = vim.api.nvim_buf_get_name(0)
  if run { 'review-note', 'view', file } then
    refresh()
    local relative = file:sub(#root + 2)
    vim.notify(relative .. (viewed[relative] and ' marked viewed' or ' marked not viewed'))
  end
end

local function diff()
  vim.cmd('Gdiffsplit ' .. base)
end

-- Remembers what the key did before, so disable() can restore it.
local function claude_running()
  return claude.buffer and vim.api.nvim_buf_is_valid(claude.buffer) and vim.fn.jobwait({ claude.job }, 0)[1] == -1
end

-- Opens Claude in a split on the right, running /review on first start;
-- later calls focus the split, or reopen it if its window was closed.
local function open_claude()
  if claude_running() then
    local window = vim.fn.bufwinid(claude.buffer)
    if window == -1 then
      vim.cmd 'botright vsplit'
      vim.api.nvim_win_set_buf(0, claude.buffer)
    else
      vim.api.nvim_set_current_win(window)
    end
    vim.cmd.startinsert()
    return
  end
  vim.cmd 'botright vsplit'
  claude.buffer = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_win_set_buf(0, claude.buffer)
  claude.job = vim.fn.jobstart({ 'claude', '/review' }, { term = true, cwd = start_directory })
  -- Window switching as in any other window; Ctrl-W alone still reaches
  -- Claude after 'timeoutlen'.
  for _, direction in ipairs { 'h', 'j', 'k', 'l' } do
    vim.keymap.set('t', '<C-w>' .. direction, '<C-\\><C-n><C-w>' .. direction, { buffer = claude.buffer })
  end
  vim.api.nvim_create_autocmd('BufEnter', { buffer = claude.buffer, command = 'startinsert' })
  vim.cmd.startinsert()
end

local function map(modes, lhs, callback, description)
  for _, mode in ipairs(type(modes) == 'table' and modes or { modes }) do
    table.insert(mappings, { mode = mode, lhs = lhs, previous = vim.fn.maparg(lhs, mode, false, true) })
  end
  vim.keymap.set(modes, lhs, callback, { desc = 'Review: ' .. description })
end

local function set_statusline(enabled)
  local lualine = require 'lualine'
  local config = lualine.get_config()
  config.sections.lualine_x = vim.tbl_filter(function(component)
    return component ~= M.status
  end, config.sections.lualine_x)
  if enabled then
    table.insert(config.sections.lualine_x, 1, M.status)
  end
  lualine.setup(config)
end

-- Claude replies and resolves from its own pane; pick that up right away.
local function watch()
  local pending = false
  watcher = vim.uv.new_fs_event()
  watcher:start(run { 'review-note', 'dir' }, {}, function()
    if pending then
      return
    end
    pending = true
    vim.defer_fn(function()
      pending = false
      if active then
        refresh()
      end
    end, 200)
  end)
end

local function enable()
  root = vim.trim(vim.fn.system 'git rev-parse --show-toplevel')
  if vim.v.shell_error ~= 0 then
    vim.notify('review mode needs a git repository', vim.log.levels.ERROR)
    return
  end
  base = run { 'review-note', 'base' }
  if base == nil then
    return
  end
  require('gitsigns').change_base(base, true)
  vim.fn.mkdir(run { 'review-note', 'dir' }, 'p')

  map({ 'n', 'x' }, '<leader>va', function()
    annotate(false)
  end, '[A]nnotate')
  map({ 'n', 'x' }, '<leader>vA', function()
    annotate(true)
  end, '[A]nnotate todo for the author')
  map('n', '<leader>vp', show, '[P]review note')
  map('n', '<leader>ve', edit, '[E]dit note')
  map('n', '<leader>vr', reply, '[R]eply to note')
  map('n', '<leader>vx', remove, 'remove note')
  map('n', '<leader>vR', resolve, '[R]esolve note')
  map('n', '<leader>vv', toggle_viewed, 'toggle file [V]iewed')
  map('n', '<leader>vl', list_files, '[L]ist changed files')
  map('n', '<leader>vn', list_notes, 'list unresolved [N]otes')
  map('n', '<leader>vd', diff, '[D]iff against branch base')
  map('n', '<leader>vc', open_claude, 'open [C]laude running /review')
  map('n', ']n', function()
    jump(1)
  end, 'next note')
  map('n', '[n', function()
    jump(-1)
  end, 'previous note')
  map('n', ']o', function()
    jump_open(1)
  end, 'next open note, across files')
  map('n', '[o', function()
    jump_open(-1)
  end, 'previous open note, across files')

  local augroup = vim.api.nvim_create_augroup(augroup_name, { clear = true })
  -- BufReadPost covers buffers reloaded after a pull; BufWritePost own edits.
  vim.api.nvim_create_autocmd({ 'BufEnter', 'BufReadPost', 'BufWritePost' }, {
    group = augroup,
    callback = function(event)
      draw(event.buf)
    end,
  })
  vim.api.nvim_create_autocmd('FocusGained', { group = augroup, callback = refresh })

  active = true
  load_changed()
  load_notes()
  load_viewed()
  draw_all()
  vim.fn.setqflist({}, ' ', { title = files_title, items = file_items() })
  set_statusline(true)
  watch()
  vim.notify(('review mode on, base %s, %d changed files (<leader>vl)'):format(base:sub(1, 9), #changed))
end

local function disable()
  require('gitsigns').reset_base(true)
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  end
  for _, mapping in ipairs(mappings) do
    if vim.tbl_isempty(mapping.previous) then
      pcall(vim.keymap.del, mapping.mode, mapping.lhs)
    else
      vim.fn.mapset(mapping.mode, false, mapping.previous)
    end
  end
  mappings = {}
  placements = {}
  vim.api.nvim_del_augroup_by_name(augroup_name)
  watcher:stop()
  watcher = nil
  active = false
  set_statusline(false)
  vim.notify 'review mode off'
end

function M.setup()
  require('which-key').add { { '<leader>v', group = 'Re[V]iew' } }
  vim.keymap.set('n', '<leader>tv', function()
    if active then
      disable()
    else
      enable()
    end
  end, { desc = '[T]oggle re[V]iew mode' })
end

return M
