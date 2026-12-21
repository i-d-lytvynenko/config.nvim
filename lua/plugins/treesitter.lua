-- Highlight, edit, and navigate code
vim.filetype.add { extension = { typ = 'typst' } }

local parsers = {
    'comment',
    'vimdoc',
    'vim',
    'lua',
    -- 'c',
    -- 'cpp',
    'python',
    -- 'nim',
    -- 'go',
    -- 'html',
    -- 'css',
    -- 'javascript',
    'sql',
    'yaml',
    'toml',
    'markdown',
    'markdown_inline',
    -- 'mermaid',
    -- 'latex', -- treesitter-cli required
    'typst',
    -- 'nu',
    'bash',
    'scheme',
}
for _, parser in ipairs(parsers) do
    vim.treesitter.language.add(parser, { path = vim.fn.expand('~/.local/share/nvim/site/parser/') .. parser .. '.so' })
end

-- Only for the bundled queries
return {
    'nvim-treesitter/nvim-treesitter',
    branch = 'main',
    lazy = false,
    -- The main branch only copies queries on :TSInstall, so expose them directly
    config = function(plugin)
        vim.opt.rtp:append(plugin.dir .. '/runtime')
        -- The guix sql and scheme grammars are older than these queries expect
        for _, lang in ipairs { 'sql', 'scheme' } do
            vim.treesitter.query.set(lang, 'highlights', '')
        end
    end,
}
