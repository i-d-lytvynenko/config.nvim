-- Diff for prose with one paragraph per line: blank lines are left out when pairing,
-- so edited paragraphs match by similarity instead of by position
local M = {}

M.filetypes = { markdown = true, text = true, org = true, plaintex = true, tex = true, typst = true }

-- Line tables returned by gitsigns.util.buf_lines for prose buffers (weak keys)
local prose_texts = setmetatable({}, { __mode = 'k' })

local function is_blank(line)
    return line:match('^%s*$') ~= nil
end

--- vim.text.diff with result_type = 'indices'
--- @return integer[][]
local function diff_indices(a, b, opts)
    return vim.text.diff(a, b, opts) --[[@as integer[][] ]]
end

local function join(lines)
    return #lines == 0 and '' or table.concat(lines, '\n') .. '\n'
end

local function slice(t, from, to)
    local r = {}
    for i = from, to do
        r[#r + 1] = t[i]
    end
    return r
end

--- @param fa string[]
--- @param fb string[]
--- @param opts table gitsigns diff_opts
--- @return [integer, integer, integer, integer][] raw hunks, same format as vim.text.diff indices
local function paragraph_diff(fa, fb, opts)
    local base = {
        result_type = 'indices',
        algorithm = opts.algorithm,
        indent_heuristic = opts.indent_heuristic,
        ignore_whitespace = opts.ignore_whitespace,
        ignore_whitespace_change = opts.ignore_whitespace_change,
        ignore_whitespace_change_at_eol = opts.ignore_whitespace_change_at_eol,
    }

    -- 1. Diff only the non-blank lines
    local na, ia, nb, ib = {}, {}, {}, {}
    for i, l in ipairs(fa) do
        if not is_blank(l) then
            na[#na + 1], ia[#na + 1] = l, i
        end
    end
    for i, l in ipairs(fb) do
        if not is_blank(l) then
            nb[#nb + 1], ib[#nb + 1] = l, i
        end
    end
    -- Always linematch, even for gitsigns' greedy hunks: it does the pairing
    local raw = diff_indices(join(na), join(nb), vim.tbl_extend('force', base, {
        linematch = math.max(opts.linematch or 0, 100),
    }))

    -- 2. Sync points in original line numbers: equal lines, and changed lines paired by position
    local syncs = {} --- @type [integer, integer, boolean][]
    local pa, pb = 1, 1
    local function equal_until(stop)
        while pa < stop do
            syncs[#syncs + 1] = { ia[pa], ib[pb], true }
            pa, pb = pa + 1, pb + 1
        end
    end
    for _, h in ipairs(raw) do
        local as, ac, bs, bc = h[1], h[2], h[3], h[4]
        local sa = ac > 0 and as or as + 1
        local sb = bc > 0 and bs or bs + 1
        equal_until(sa)
        for k = 0, math.min(ac, bc) - 1 do
            syncs[#syncs + 1] = { ia[sa + k], ib[sb + k], false }
        end
        pa, pb = sa + ac, sb + bc
    end
    equal_until(#na + 1)
    syncs[#syncs + 1] = { #fa + 1, #fb + 1, true } -- sentinel

    -- 3. Ops over the full files: { old lines consumed, new lines consumed, equal? }
    local ops = {} --- @type [integer, integer, boolean][]
    local prev_a, prev_b = 0, 0
    for n, s in ipairs(syncs) do
        local i, j, eq = s[1], s[2], s[3]
        -- Gap between sync points: blank lines plus unpaired removed/added lines
        local ga, gb = slice(fa, prev_a + 1, i - 1), slice(fb, prev_b + 1, j - 1)
        if #ga == 0 or #gb == 0 then
            if #ga + #gb > 0 then
                ops[#ops + 1] = { #ga, #gb, false }
            end
        else
            local qa = 1
            for _, h in ipairs(diff_indices(join(ga), join(gb), base)) do
                local as, ac, bc = h[1], h[2], h[4]
                local sa = ac > 0 and as or as + 1
                for _ = qa, sa - 1 do
                    ops[#ops + 1] = { 1, 1, true }
                end
                ops[#ops + 1] = { ac, bc, false }
                qa = sa + ac
            end
            for _ = qa, #ga do
                ops[#ops + 1] = { 1, 1, true }
            end
        end
        if n < #syncs then
            ops[#ops + 1] = { 1, 1, eq }
        end
        prev_a, prev_b = i, j
    end

    -- 4. One hunk per op, so a removed paragraph doesn't merge into its neighbour
    local hunks = {}
    local ca, cb = 1, 1
    for _, op in ipairs(ops) do
        local da, db, eq = op[1], op[2], op[3]
        if not eq then
            hunks[#hunks + 1] = { da > 0 and ca or ca - 1, da, db > 0 and cb or cb - 1, db }
        end
        ca, cb = ca + da, cb + db
    end
    return hunks
end
M._paragraph_diff = paragraph_diff

-- Same as the local tohunks() in gitsigns/diff_int.lua
local function tohunks(fa, fb, rawhunks)
    local create_hunk = require('gitsigns.hunks').create_hunk
    local hunks = {}
    for _, r in ipairs(rawhunks) do
        local rs, rc, as, ac = r[1], r[2], r[3], r[4]
        local hunk = create_hunk(rs, rc, as, ac)
        if rc > 0 then
            for i = rs, rs + rc - 1 do
                hunk.removed.lines[#hunk.removed.lines + 1] = fa[i] or ''
            end
            if rs + rc > #fa and fa[#fa] ~= '' then
                hunk.removed.no_nl_at_eof = true
            end
        end
        if ac > 0 then
            for i = as, as + ac - 1 do
                hunk.added.lines[#hunk.added.lines + 1] = fb[i] or ''
            end
            if as + ac > #fb and fb[#fb] ~= '' then
                hunk.added.no_nl_at_eof = true
            end
        end
        hunks[#hunks + 1] = hunk
    end
    return hunks
end

-- WARNING: patches gitsigns internals, may break on gitsigns updates
function M.setup()
    local config = require('gitsigns.config').config

    -- Tag buffer text of prose buffers; gitsigns passes this table straight to the diff
    local util = require('gitsigns.util')
    local buf_lines = util.buf_lines
    ---@diagnostic disable-next-line: duplicate-set-field
    util.buf_lines = function(bufnr)
        local lines = buf_lines(bufnr)
        if M.filetypes[vim.bo[bufnr].filetype] then
            prose_texts[lines] = true
        end
        return lines
    end

    local diff_int = require('gitsigns.diff_int')
    local run_diff = diff_int.run_diff
    ---@diagnostic disable-next-line: duplicate-set-field
    diff_int.run_diff = function(fa, fb, linematch)
        if prose_texts[fb] then
            return tohunks(fa, fb, paragraph_diff(fa, fb, config.diff_opts))
        end
        return run_diff(fa, fb, linematch)
    end
end

-- Diff options from 'diffopt', in the shape paragraph_diff and vim.text.diff take
local function diffopt_opts()
    local o = { algorithm = 'myers' }
    for _, item in ipairs(vim.split(vim.o.diffopt, ',', { plain = true })) do
        if item == 'indent-heuristic' then
            o.indent_heuristic = true
        elseif item == 'iwhite' then
            o.ignore_whitespace_change = true
        elseif item == 'iwhiteall' then
            o.ignore_whitespace = true
        elseif item == 'iwhiteeol' then
            o.ignore_whitespace_change_at_eol = true
        elseif item == 'iblank' then
            o.ignore_blank_lines = true
        elseif vim.startswith(item, 'algorithm:') then
            o.algorithm = item:sub(#'algorithm:' + 1)
        elseif vim.startswith(item, 'linematch:') then
            o.linematch = tonumber(item:sub(#'linematch:' + 1))
        end
    end
    return o
end

-- True if any window in diff mode in this tab shows a prose buffer
local function diffing_prose()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.wo[win].diff and M.filetypes[vim.bo[vim.api.nvim_win_get_buf(win)].filetype] then
            return true
        end
    end
    return false
end

-- 'diffexpr' for diff mode; needs 'internal' removed from 'diffopt'
function M.diffexpr()
    local fa = vim.fn.readfile(vim.v.fname_in)
    local fb = vim.fn.readfile(vim.v.fname_new)
    local opts = diffopt_opts()
    local raw
    if diffing_prose() then
        raw = paragraph_diff(fa, fb, opts)
    else
        raw = diff_indices(join(fa), join(fb), {
            result_type = 'indices',
            algorithm = opts.algorithm,
            indent_heuristic = opts.indent_heuristic,
            ignore_whitespace = opts.ignore_whitespace,
            ignore_whitespace_change = opts.ignore_whitespace_change,
            ignore_whitespace_change_at_eol = opts.ignore_whitespace_change_at_eol,
            ignore_blank_lines = opts.ignore_blank_lines,
            linematch = opts.linematch,
        })
    end

    -- Write an "ed" style diff, the format Vim expects (:h diff-diffexpr)
    local function range(s, c)
        return c <= 1 and tostring(s) or s .. ',' .. (s + c - 1)
    end
    local out = {}
    for _, h in ipairs(raw) do
        local as, ac, bs, bc = h[1], h[2], h[3], h[4]
        if ac == 0 then
            out[#out + 1] = as .. 'a' .. range(bs, bc)
        elseif bc == 0 then
            out[#out + 1] = range(as, ac) .. 'd' .. bs
        else
            out[#out + 1] = range(as, ac) .. 'c' .. range(bs, bc)
        end
        for i = as, as + ac - 1 do
            out[#out + 1] = '< ' .. fa[i]
        end
        if ac > 0 and bc > 0 then
            out[#out + 1] = '---'
        end
        for i = bs, bs + bc - 1 do
            out[#out + 1] = '> ' .. fb[i]
        end
    end
    vim.fn.writefile(out, vim.v.fname_out)
end

return M
