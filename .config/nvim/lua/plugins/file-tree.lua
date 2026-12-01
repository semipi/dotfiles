return {
  'nvim-tree/nvim-tree.lua',
  version = '*',
  lazy = false,
  dependencies = {
    'nvim-tree/nvim-web-devicons',
  },
  config = function()
    require('nvim-tree').setup {
      sort = {
        sorter = 'case_sensitive',
      },
      view = {
        width = 30,
      },
      renderer = {
        group_empty = true,
      },
      filters = {
        dotfiles = true,
      },
    }

    vim.api.nvim_create_autocmd('VimEnter', {
      group = vim.api.nvim_create_augroup('NvimTreeOnStartup', { clear = true }),
      callback = function(data)
        local api = require 'nvim-tree.api'
        if vim.fn.isdirectory(data.file) == 1 then
          vim.cmd.cd(data.file)
          api.tree.open()
          return
        end
        local is_empty_buffer = data.file == '' and vim.bo[data.buf].buftype == ''
        if is_empty_buffer then
          api.tree.open()
        end
      end,
    })
  end,
}
