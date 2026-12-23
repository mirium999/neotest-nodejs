-- Keep the adapter on the runtimepath when a test changes the working directory.
vim.opt.rtp:append(vim.fn.getcwd())

-- Neovim 0.10 can leave .ts undetected when Neotest only supplies a filename.
vim.filetype.add({ pattern = { [".*%.test%.ts"] = "typescript" } })

local pack_root = vim.fn.stdpath("data") .. "/site/pack/core/opt"

for _, plugin in ipairs({
  "plenary.nvim",
  "nvim-nio",
  "nvim-treesitter",
  "neotest",
}) do
  vim.opt.rtp:append(pack_root .. "/" .. plugin)
end

vim.cmd.runtime({ "plugin/plenary.vim", bang = true })

require("neotest").setup({
  log_level = vim.log.levels.WARN,
})
