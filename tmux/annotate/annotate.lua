-- The nvim side of pane-annotate, sourced only by the nvim in its popup.
--
-- The buffer holds a pane's text and then a marker line. Comment with
-- <leader>mc (the nvim config's user comments) on a line or a selection, write
-- below the marker, and :wq copies one message and closes; :q! copies nothing.
-- The message is each commented passage as a `>` quote, with the comments where
-- they were put, then the text below the marker. The rest stays out.

local comments = require("core.markdown.user_comment")

local MARKER = "──────── your message below ────────"
local COMMENT_START = "<!%-%-%s*USER COMMENT"
local COMMENT_END = "-->"

local buf = vim.api.nvim_get_current_buf()
local earlier = vim.api.nvim_create_namespace("pane_annotate_earlier")
local passages = vim.api.nvim_create_namespace("pane_annotate_passages")
local attached = vim.api.nvim_create_namespace("pane_annotate_attached")
local marker = vim.api.nvim_create_namespace("pane_annotate_marker")
local passage_of = {} -- attached mark (a selection's comment) -> its passage mark

local function buffer_lines()
	return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

local function blank(line)
	return not line:match("%S")
end

--- Columns (0-indexed) at which a comment starts on `line`.
local function comment_starts(line)
	local starts, init = {}, 1
	while true do
		local first, last = line:find(COMMENT_START, init)
		if not first then
			return starts
		end
		starts[#starts + 1] = first - 1
		init = last + 1
	end
end

local function marks_at(ns, row, col)
	return vim.api.nvim_buf_get_extmarks(buf, ns, { row - 1, col }, { row - 1, col }, {})
end

--- A conversation quotes comments from messages sent before. Mark those, so
--- only the ones added here count.
local function mark_earlier_comments()
	for row, line in ipairs(buffer_lines()) do
		for _, col in ipairs(comment_starts(line)) do
			vim.api.nvim_buf_set_extmark(buf, earlier, row - 1, col, {})
		end
	end
end

--- Comment after the selection, and tie the comment to the rows selected: the
--- message quotes them all. The marks follow later edits.
local function comment_selection()
	local first = math.min(vim.fn.line("v"), vim.fn.line("."))
	comments.insert_after_selection()
	local row, cursor = unpack(vim.api.nvim_win_get_cursor(0))
	local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1]
	local col
	for _, start in ipairs(comment_starts(line)) do
		if start <= cursor then
			col = start
		end
	end
	local mark = vim.api.nvim_buf_set_extmark(buf, attached, row - 1, col, {})
	passage_of[mark] = vim.api.nvim_buf_set_extmark(buf, passages, first - 1, 0, {})
end

--- The row on which the comment starting at row, col ends: Enter inside a
--- comment makes it span several.
local function comment_end(lines, row, col, boundary)
	local from = col + 1
	for r = row, boundary - 1 do
		if lines[r]:find(COMMENT_END, from, true) then
			return r
		end
		from = 1
	end
	return row
end

--- First row of the passage that the comment on rows first..last is about.
local function passage_start(lines, first, last, col)
	local tie = marks_at(attached, first, col)[1]
	if tie then
		return math.min(first, vim.api.nvim_buf_get_extmark_by_id(buf, passages, passage_of[tie[1]], {})[1] + 1)
	end
	-- a comment in a block of its own is about the paragraph above it
	local around = table.concat(lines, "\n", first, last):gsub(COMMENT_START .. ".-%-%->", "")
	if blank(around) then
		while first > 1 and blank(lines[first - 1]) do
			first = first - 1
		end
		while first > 1 and not blank(lines[first - 1]) do
			first = first - 1
		end
	end
	return first
end

local function trimmed(lines, first, last)
	while first <= last and blank(lines[first]) do
		first = first + 1
	end
	while last >= first and blank(lines[last]) do
		last = last - 1
	end
	return vim.list_slice(lines, first, last)
end

local function marker_row(lines)
	local mark = vim.api.nvim_buf_get_extmarks(buf, marker, 0, -1, {})[1]
	local row = mark and mark[2] + 1
	return row and lines[row] == MARKER and row or nil
end

--- The message, empty when there is nothing to send.
local function message(lines, boundary)
	local quoted = {}
	for row = 1, boundary - 1 do
		for _, col in ipairs(comment_starts(lines[row])) do
			if #marks_at(earlier, row, col) == 0 then
				local last = comment_end(lines, row, col, boundary)
				for r = passage_start(lines, row, last, col), last do
					quoted[r] = true
				end
			end
		end
	end

	local out, row = {}, 1
	while row < boundary do
		local first = row
		while quoted[row] do
			row = row + 1
		end
		if row > first then
			if #out > 0 then
				out[#out + 1] = ""
			end
			for _, line in ipairs(trimmed(lines, first, row - 1)) do
				out[#out + 1] = line == "" and ">" or "> " .. line
			end
		end
		row = row + 1
	end

	local written = trimmed(lines, boundary + 1, #lines)
	if #out > 0 and #written > 0 then
		out[#out + 1] = ""
	end
	return table.concat(vim.list_extend(out, written), "\n")
end

-- The terminal that opened the popup sets its own clipboard, over SSH too. It is
-- named because tmux otherwise picks the client used last, which can be another
-- machine: keys typed in a popup do not count as use.
local CLIP = { "tmux", "load-buffer", "-w", "-t", vim.env.ANNOTATE_CLIENT or "", "-" }

local function copy(text)
	local result = vim.system(CLIP, { stdin = text }):wait()
	return result.code == 0, vim.trim(result.stderr or "")
end

-- Plain yanks to the clipboard go the same way: tmux drops the escape sequence
-- nvim would send from a popup.
local PASTE = { "tmux", "save-buffer", "-" }
vim.g.clipboard = {
	name = "pane-annotate",
	copy = { ["+"] = CLIP, ["*"] = CLIP },
	paste = { ["+"] = PASTE, ["*"] = PASTE },
}

local function save()
	vim.fn.writefile(buffer_lines(), vim.api.nvim_buf_get_name(buf))
end

--- Runs for every :w of the buffer. Leaving it modified is what keeps :wq from
--- closing the popup when the message did not make it out.
local function write()
	local lines = buffer_lines()
	local boundary = marker_row(lines)
	if not boundary then
		vim.notify("Not copied: the marker line was changed. Undo (u) brings it back.", vim.log.levels.ERROR)
		return
	end
	local text = message(lines, boundary)
	if text ~= "" then
		local copied, reason = copy(text)
		if not copied then
			vim.notify("Not copied: " .. reason, vim.log.levels.ERROR)
			return
		end
	end
	save()
	vim.bo[buf].modified = false
end

--- Text as Claude or a terminal draws it: no markup, symbols or extra spaces.
local function plain(line)
	return vim.trim((line:gsub("[\128-\255]", ""):gsub("[%*`_#>|]", ""):gsub("%s+", " ")))
end

--- The row to open at: the middle of the rows that hold what was on screen
--- when the popup opened, matching only screen lines found exactly once. Nil
--- when the screen showed the end, or nothing it showed is found.
local function row_on_screen(boundary)
	local path = vim.env.ANNOTATE_VIEW
	if not path then
		return nil
	end
	local read, view = pcall(vim.fn.readfile, path)
	os.remove(path)
	if not read then
		return nil
	end
	local text = {}
	for row, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, boundary - 1, false)) do
		text[row] = plain(line)
	end
	local rows = {}
	for _, line in ipairs(view) do
		local wanted, found, count = plain(line), nil, 0
		if #wanted >= 20 then
			for row, candidate in ipairs(text) do
				if candidate:find(wanted, 1, true) then
					found, count = row, count + 1
				end
			end
		end
		if count == 1 then
			rows[#rows + 1] = found
		end
	end
	if #rows == 0 then
		return nil
	end
	table.sort(rows)
	-- the last of them fits on screen together with the end: it was the end
	local below = vim.api.nvim_win_text_height(0, { start_row = rows[#rows] - 1, end_row = boundary - 1 }).all
	if below <= vim.api.nvim_win_get_height(0) then
		return nil
	end
	return rows[math.ceil(#rows / 2)]
end

mark_earlier_comments()

-- Outside the undo history, so undo stops at the text as it was opened.
local undolevels = vim.bo[buf].undolevels
vim.bo[buf].undolevels = -1
local count = vim.api.nvim_buf_line_count(buf)
vim.api.nvim_buf_set_lines(buf, count, count, false, { "", MARKER, "", "" })
vim.bo[buf].undolevels = undolevels
vim.bo[buf].modified = false
vim.api.nvim_buf_set_extmark(buf, marker, count + 1, 0, {})

vim.opt_local.wrap = true
vim.opt_local.linebreak = true
local scrolled_to = row_on_screen(count + 2)
vim.api.nvim_win_set_cursor(0, { scrolled_to or count + 4, 0 })
if scrolled_to then
	vim.cmd("normal! zz")
end

vim.keymap.set("x", "<leader>mc", comment_selection, {
	buffer = buf,
	silent = true,
	desc = "User comment on selection, quoted whole",
})
-- The popup owns its recovery file. Autosaves must not trigger a file
-- change prompt that swallows the next keystrokes.
vim.bo[buf].buftype = "acwrite"
vim.api.nvim_create_autocmd("BufWriteCmd", {
	buffer = buf,
	desc = "Copy the comments and the message",
	callback = write,
})
-- Copies nothing: it keeps what is typed if the connection drops.
vim.api.nvim_create_autocmd({ "InsertLeave", "TextChanged", "CursorHoldI" }, {
	buffer = buf,
	desc = "Keep unsent work on disk",
	callback = save,
})
