return {
  "folke/noice.nvim",
  opts = function(_, opts)
    -- basedpyright starts an untitled progress for its analysis after each keystroke, and noice keeps a line for each one
    opts.routes = opts.routes or {}
    table.insert(opts.routes, {
      filter = {
        event = "lsp",
        kind = "progress",
        cond = function(message)
          local progress = message.opts.progress or {}
          return progress.client == "basedpyright" and (progress.title or "") == ""
        end,
      },
      opts = { skip = true },
    })
  end,
}
