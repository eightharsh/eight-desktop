-- Eight Neovim settings: built-in features only, no plugins.
vim.g.mapleader = " "
vim.g.maplocalleader = " "

local opt = vim.opt

-- Display
opt.termguicolors = true
opt.number = true
opt.cursorline = true
opt.cursorlineopt = "number" -- highlight only the current line number
-- Signs share the number column, which is only as wide as the numbers, with
-- one space of margin from the window edge.
opt.signcolumn = "number"
opt.numberwidth = 1
opt.statuscolumn = " %l "
opt.laststatus = 3
opt.showmode = false -- the statusline shows the mode
opt.scrolloff = 8
opt.sidescrolloff = 8
opt.wrap = false
opt.linebreak = true
opt.breakindent = true
opt.showbreak = "↪ "
opt.smoothscroll = true
opt.list = true
-- Faint guides at each indent level (tabs, and spaces per shiftwidth below).
opt.listchars = { tab = "│ ", trail = "·", nbsp = "␣", leadmultispace = "│   " }
opt.fillchars = { eob = " ", fold = " ", foldopen = "▾", foldclose = "▸", foldsep = " " }
opt.winborder = "rounded"
opt.pumheight = 10
opt.shortmess:append("I")
-- No empty command-line row: the command line and messages take the
-- statusline's place only while they are shown.
opt.cmdheight = 0
-- The window title names the file in the dwl bar.
opt.title = true
opt.titlestring = "%t%( %m%) - nvim"

-- Editing
opt.expandtab = true
opt.shiftwidth = 4
opt.tabstop = 4
opt.softtabstop = 4
opt.smartindent = true
opt.clipboard = "unnamedplus"
opt.undofile = true
opt.confirm = true
opt.completeopt = { "menuone", "noselect", "popup", "fuzzy" }
opt.virtualedit = "block"
-- Reload files changed outside Neovim when nothing here is unsaved.
opt.autoread = true

-- Search and windows
opt.ignorecase = true
opt.smartcase = true
opt.inccommand = "split"
opt.splitright = true
opt.splitbelow = true
opt.splitkeep = "screen"
opt.spelllang = "en"
opt.updatetime = 250
opt.timeoutlen = 400

-- Folds follow tree-sitter where a parser exists; everything opens unfolded.
opt.foldlevelstart = 99
opt.foldtext = ""

vim.cmd.colorscheme("eight")

-- Keys
local map = vim.keymap.set
map("n", "<Esc>", "<Cmd>nohlsearch<CR>")
map("n", "<Leader>w", "<Cmd>write<CR>", { desc = "Write" })
map("n", "<Leader>q", "<Cmd>quit<CR>", { desc = "Quit window" })
map("n", "<Leader>e", "<Cmd>Explore<CR>", { desc = "File explorer" })
map("n", "<Leader>d", vim.diagnostic.open_float, { desc = "Line diagnostics" })
for _, key in ipairs({ "h", "j", "k", "l" }) do
    map("n", "<C-" .. key .. ">", "<C-w>" .. key)
end
map("v", "<", "<gv")
map("v", ">", ">gv")

-- netrw: tree listing without the banner.
vim.g.netrw_banner = 0
vim.g.netrw_liststyle = 3

vim.diagnostic.config({
    severity_sort = true,
    virtual_text = { spacing = 2, prefix = "●" },
    float = { source = "if_many" },
    signs = { text = { "E", "W", "I", "H" } },
})

local group = vim.api.nvim_create_augroup("eight", {})

vim.api.nvim_create_autocmd("TextYankPost", {
    group = group,
    callback = function() vim.hl.on_yank({ timeout = 150 }) end,
})

-- Indent guides follow each buffer's indent width.
local function indent_guides()
    local width = vim.fn.shiftwidth()
    vim.opt_local.listchars:append({ leadmultispace = "│" .. (" "):rep(math.max(width - 1, 0)) })
end
vim.api.nvim_create_autocmd({ "BufWinEnter", "FileType" }, { group = group, callback = indent_guides })
vim.api.nvim_create_autocmd("OptionSet", { group = group, pattern = "shiftwidth", callback = indent_guides })

-- Prose wraps at word boundaries and is spell-checked.
vim.api.nvim_create_autocmd("FileType", {
    group = group,
    pattern = { "markdown", "text", "gitcommit" },
    callback = function()
        vim.opt_local.wrap = true
        vim.opt_local.spell = true
    end,
})

vim.api.nvim_create_autocmd({ "FocusGained", "BufEnter", "TermLeave" }, {
    group = group,
    callback = function()
        if vim.fn.getcmdwintype() == "" then vim.cmd.checktime() end
    end,
})
vim.api.nvim_create_autocmd("VimResized", { group = group, command = "wincmd =" })
-- Macro recording has no command line to show in; redraw the statusline.
vim.api.nvim_create_autocmd({ "RecordingEnter", "RecordingLeave" }, { group = group, command = "redrawstatus" })

-- Reopen files at the last cursor position.
vim.api.nvim_create_autocmd("BufReadPost", {
    group = group,
    callback = function(args)
        local mark = vim.api.nvim_buf_get_mark(args.buf, '"')
        local ft = vim.bo[args.buf].filetype
        if mark[1] > 1 and mark[1] <= vim.api.nvim_buf_line_count(args.buf)
            and ft ~= "gitcommit" and ft ~= "gitrebase" then
            pcall(vim.api.nvim_win_set_cursor, 0, mark)
        end
    end,
})

-- Tree-sitter highlighting and folds where a parser and highlight queries exist.
-- Arch's tree-sitter-rust and -bash ship parsers without queries; starting
-- them would replace the regular syntax colors with none.
vim.api.nvim_create_autocmd("FileType", {
    group = group,
    callback = function(args)
        local lang = vim.treesitter.language.get_lang(vim.bo[args.buf].filetype)
        local ok, query = pcall(vim.treesitter.query.get, lang or "", "highlights")
        if ok and query and pcall(vim.treesitter.start, args.buf, lang) then
            vim.wo[0][0].foldmethod = "expr"
            vim.wo[0][0].foldexpr = "v:lua.vim.treesitter.foldexpr()"
        end
    end,
})

-- Language servers: built-in client, enabled only when the server is installed.
vim.lsp.config("clangd", {
    cmd = { "clangd" },
    filetypes = { "c", "cpp" },
    root_markers = { "compile_commands.json", ".clangd", ".git" },
})
vim.lsp.config("lua_ls", {
    cmd = { "lua-language-server" },
    filetypes = { "lua" },
    root_markers = { ".luarc.json", ".git" },
    settings = { Lua = { runtime = { version = "LuaJIT" }, workspace = { library = { vim.env.VIMRUNTIME } } } },
})
vim.lsp.config("bashls", {
    cmd = { "bash-language-server", "start" },
    filetypes = { "sh", "bash" },
    root_markers = { ".git" },
})
vim.lsp.config("rust_analyzer", {
    cmd = { "rust-analyzer" },
    filetypes = { "rust" },
    root_markers = { "Cargo.toml", "rust-project.json", ".git" },
})
vim.lsp.config("texlab", {
    cmd = { "texlab" },
    filetypes = { "tex", "plaintex", "bib" },
    root_markers = { ".latexmkrc", "latexmkrc", ".texlabroot", ".git" },
    settings = { texlab = { build = { onSave = true, forwardSearchAfter = false } } },
})
for _, name in ipairs({ "clangd", "rust_analyzer", "texlab", "lua_ls", "bashls" }) do
    if vim.fn.executable(vim.lsp.config[name].cmd[1]) == 1 then
        vim.lsp.enable(name)
    end
end

vim.api.nvim_create_autocmd("LspAttach", {
    group = group,
    callback = function(args)
        local client = vim.lsp.get_client_by_id(args.data.client_id)
        if client and client:supports_method("textDocument/completion") then
            vim.lsp.completion.enable(true, client.id, args.buf, { autotrigger = true })
        end
    end,
})

-- Statusline: mode chip, file, then diagnostics, file type and position.
local modes = {
    n = { "NORMAL", "Normal" }, i = { "INSERT", "Insert" }, v = { "VISUAL", "Visual" },
    V = { "V-LINE", "Visual" }, ["\22"] = { "V-BLOCK", "Visual" }, c = { "COMMAND", "Command" },
    R = { "REPLACE", "Replace" }, t = { "TERMINAL", "Insert" },
}

function _G.eight_statusline()
    local mode = modes[vim.api.nvim_get_mode().mode:sub(1, 1)] or modes.n
    local counts = vim.diagnostic.count(0)
    local diagnostics = ""
    for severity, hl in ipairs({ "Error", "Warn", "Info", "Hint" }) do
        if (counts[severity] or 0) > 0 then
            diagnostics = diagnostics .. ("%%#StatusLine%s# %d"):format(hl, counts[severity])
        end
    end
    -- The command line is hidden, so the search count and macro recording show here.
    local extra = ""
    local register = vim.fn.reg_recording()
    if register ~= "" then
        extra = ("%%#StatusLineError# REC @%s"):format(register)
    end
    if vim.v.hlsearch == 1 then
        local ok, search = pcall(vim.fn.searchcount, { maxcount = 999, timeout = 50 })
        if ok and (search.total or 0) > 0 then
            extra = extra .. ("%%#StatusLineMuted# [%d/%d]"):format(search.current, search.total)
        end
    end
    return table.concat({
        ("%%#StatusLineMode%s# %s "):format(mode[2], mode[1]),
        "%#StatusLine# %<%f %#StatusLineModified#%m%r%#StatusLine#",
        "%=", extra, diagnostics,
        "%#StatusLineMuted#  %{&filetype}  %l:%c  %p%% ",
    })
end

opt.statusline = "%!v:lua.eight_statusline()"
