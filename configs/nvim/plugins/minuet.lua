-- ghost text from a model while typing code: <Tab> accepts it, and <leader>uo turns it on or off
local current, current_model, backend_defaults
local selection = {}
local function has_key(entry)
  return entry ~= nil and (vim.env[entry.key] or "") ~= ""
end

-- the wrapper keeps the key out of the process arguments of curl; it is beside the directory that lua/plugins links to
local curl = vim.fs.dirname(vim.fn.resolve(vim.fn.stdpath("config") .. "/lua/plugins")) .. "/bin/minuet-curl"

-- the switch is a file, so it stays off after a restart and also applies to each Neovim that is open
local off_file = vim.fn.stdpath("state") .. "/ai-completion-off"
local off_in_this_session = false
local function is_on()
  local _, _, problem = vim.uv.fs_stat(off_file)
  return not off_in_this_session and problem == "ENOENT"
end
local function turn(on)
  off_in_this_session = false
  if on then
    vim.fn.delete(off_file)
  else
    pcall(vim.fn.writefile, {}, off_file)
    -- without the file, for example on a full disk, the switch still works in this session
    off_in_this_session = is_on()
  end
end

-- minuet gets this text in place of the key, and only the wrapper reads the key
local function no_key()
  return "minuet-curl-adds-the-key"
end

-- only these headers go to curl as arguments
local function without_key(request)
  request.headers = { ["Content-Type"] = request.headers["Content-Type"], ["anthropic-version"] = request.headers["anthropic-version"] }
  return request
end

-- an automatic request sends the text around the cursor to the provider, so it is for code only: configuration and data files hold the secrets
local code_filetypes = {
  "python", "rust", "typescript", "typescriptreact", "javascript", "javascriptreact", "elixir", "heex", "lua",
  "sh", "bash", "zsh", "go", "c", "cpp", "java", "kotlin", "swift", "ruby", "sql", "html", "css",
}
local is_code = {}
for _, filetype in ipairs(code_filetypes) do
  is_code[filetype] = true
end
local home = vim.uv.os_homedir()
local private_paths = { "^/tmp/", "^/var/tmp/", "^/var/folders/", "^/dev/shm/", "/%.env[^/]*$", "%.env$", "%.envrc$", "%.zshenv$", "/do%-not%-read" }

-- tools such as kubectl edit start the editor on a temporary file, and the hidden entries of the home directory hold tool state and credentials
local function is_private(path)
  path = path:gsub("^/private/", "/")
  if vim.startswith(path, home .. "/.") or vim.startswith(path, vim.uv.os_tmpdir() .. "/") then
    return true
  end
  for _, pattern in ipairs(private_paths) do
    if path:lower():find(pattern) then
      return true
    end
  end
  return false
end

-- a file that does not exist yet has no real path, so its nearest directory that exists gives one
local function resolved(path)
  local real, rest = vim.uv.fs_realpath(path), ""
  while not real do
    local parent = vim.fs.dirname(path)
    -- a relative path in a working directory that was deleted has no parent that exists
    if parent == path then
      return nil
    end
    rest = "/" .. vim.fs.basename(path) .. rest
    path = parent
    real = vim.uv.fs_realpath(path)
  end
  return (real == "/" and "" or real) .. rest
end

-- a file that git ignores is often local configuration with secrets; the file passes only after git says that it does not ignore it
local function git_ignores(paths)
  local key = table.concat(paths, "\n")
  local known = vim.b.ai_completion_git
  if known and known.key == key then
    return known.ignored
  end
  local buffer, waiting, ignored, check = vim.api.nvim_get_current_buf(), 0, false, tostring(vim.uv.hrtime())
  vim.b.ai_completion_git = { key = key, ignored = true, check = check }
  for _, path in ipairs(paths) do
    local repository = vim.fs.root(path, ".git")
    if repository then
      waiting = waiting + 1
      local started = pcall(vim.system, { "git", "-C", repository, "check-ignore", "-q", "--", path }, {}, vim.schedule_wrap(function(result)
        waiting = waiting - 1
        -- exit 1 is the answer "not ignored", and an error of git gives no answer
        ignored = ignored or result.code ~= 1
        if waiting == 0 and vim.api.nvim_buf_is_valid(buffer) and (vim.b[buffer].ai_completion_git or {}).check == check then
          vim.b[buffer].ai_completion_git = { key = key, ignored = ignored }
        end
      end))
      if not started then
        return true
      end
    end
  end
  if waiting == 0 then
    vim.b.ai_completion_git = { key = key, ignored = false }
  end
  return waiting > 0
end

local function can_request(backend)
  if not has_key(current) then
    return false
  end
  local config = require("minuet").config
  return config.provider == current.backend and (not backend or backend == current.backend)
    and config.provider_options[current.backend].model == current_model
end

local function may_send_buffer()
  local path = vim.api.nvim_buf_get_name(0)
  if path == "" or vim.bo.buftype ~= "" or not is_code[vim.bo.filetype] or not can_request() then
    return false
  end
  local real = resolved(path)
  return real ~= nil and not is_private(path) and not is_private(real) and not git_ignores(path == real and { path } or { path, real })
end

-- inside a string that mini.pairs closed, the model writes code in place of the content of the string
local function cursor_is_before_a_quote()
  return vim.api.nvim_get_current_line():sub(vim.api.nvim_win_get_cursor(0)[2] + 1):find("^[\"'`]") ~= nil
end

-- the default prompt asks for several completions with a marker between them, and a marker that the model writes wrong stays in the suggestion
local guidelines = [[
Guidelines:
1. Offer one completion after the `<cursorPosition>` marker.
2. Make sure you have maintained the user's existing whitespace and indentation.
   This is REALLY IMPORTANT!
3. The returned message will be further parsed and processed. DO NOT include
   additional comments, markers, or markdown code block fences. Return the result directly.
4. Keep the completion concise, limiting it to a single line or a few lines.
5. Create entirely new code completion that DO NOT REPEAT OR COPY any user's existing code around <cursorPosition>.]]

-- the examples show one completion that keeps the indentation and stops before the text after the cursor
local few_shots = {
  {
    role = "user",
    content = [[
// language: javascript
// indentation: use 4 spaces for a tab
<contextBeforeCursor>
function transformData(data, options) {
    const result = [];
    for (let item of data) {
        <cursorPosition>
<contextAfterCursor>

    }
    return result;
}]],
  },
  {
    role = "assistant",
    content = [[
let processed = item;
        if (options.uppercase) {
            processed = processed.toUpperCase();
        }
        result.push(processed);]],
  },
  {
    role = "user",
    content = [[
# language: python
# indentation: use 4 spaces for a tab
<contextBeforeCursor>
def average(values):
    if not values:
        return 0.0
    return sum(<cursorPosition>
<contextAfterCursor>


print(average([1, 2, 3]))]],
  },
  { role = "assistant", content = "values) / len(values)" },
}

local function one_completion(options)
  local defaults = require("minuet.config")
  options.system = vim.tbl_extend("force", defaults.default_system_prefix_first, { guidelines = guidelines, n_completion_template = "" })
  options.few_shots = few_shots
  options.chat_input = defaults.default_chat_input_prefix_first
  return options
end

local function text_before()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local text = table.concat(vim.api.nvim_buf_get_text(0, 0, 0, row - 1, col, {}), "\n")
  local count = vim.str_utfindex(text, "utf-32")
  if count <= 8000 then
    return text
  end
  local cutoff = math.ceil((count - 8000) / 2000) * 2000
  local start = vim.str_byteindex(text, "utf-32", cutoff) + 1
  local newline = text:find("\n", start, true)
  return text:sub(newline and newline < #text and newline + 1 or start)
end

local function text_after()
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local text = table.concat(vim.api.nvim_buf_get_text(0, row - 1, col, -1, -1, {}), "\n")
  return text:sub(1, vim.str_byteindex(text, "utf-32", 2500, false))
end

local function with_file_name(request)
  request.body.filename = vim.fs.basename(vim.api.nvim_buf_get_name(0))
  return request
end

-- in the tests of 2026-12-29 gpt-6-luna kept the code valid in 171 of 180 completions, and claude-haiku-5-5 in 165 of 180
-- the first entry with a key is the default
local providers = {
  {
    id = "ayuai", label = "AyuAi", host = "api.ayu.ai", key = "AYUAI_API_KEY", key_style = "bearer",
    backend = "openai_fim_compatible", curl_args = { "--fail" }, wake = "https://api.ayu.ai/v1/wake", quiet_failures = true,
    options = function()
      return {
        name = "AyuAi", model = "mellum2-12b-a2.5b-base", end_point = "https://api.ayu.ai/v1/completions", stream = true,
        template = { prompt = text_before, suffix = text_after },
        optional = { max_tokens = 96, temperature = 0.2 },
        transform = { with_file_name },
      }
    end,
  },
  {
    id = "openai", label = "gpt-6-luna", host = "api.openai.com", key = "OPENAI_API_KEY", key_style = "bearer",
    backend = "openai",
    options = function()
      return one_completion({
        model = "gpt-6-luna",
        optional = { max_completion_tokens = 128, reasoning_effort = "none" },
      })
    end,
  },
  {
    id = "claude", label = "claude-haiku-5-5", host = "api.anthropic.com", key = "ANTHROPIC_API_KEY", key_style = "x-api-key",
    backend = "claude",
    options = function()
      return one_completion({
        model = "claude-haiku-5-5",
        max_tokens = 128,
        optional = { thinking = { type = "disabled" } },
      })
    end,
  },
}

local function available_providers()
  return vim.tbl_filter(has_key, providers)
end

if #available_providers() == 0 or vim.fn.executable(curl) ~= 1 then
  return {}
end

local provider_file = vim.fn.stdpath("state") .. "/ai-completion-provider"
local function find_provider(id)
  for _, entry in ipairs(providers) do
    if entry.id == id then
      return entry
    end
  end
end

local function initial_provider()
  local _, _, problem = vim.uv.fs_stat(provider_file)
  if problem == "ENOENT" then
    return available_providers()[1]
  end
  local ok, lines = pcall(vim.fn.readfile, provider_file, "", 1)
  local id = ok and lines[1]
  local entry = find_provider(id)
  if has_key(entry) then
    return entry
  end
  vim.notify((id and "AI completion provider " .. id .. " is unavailable." or "Cannot read the AI completion provider.")
    .. " Choose one with :AiProvider.", vim.log.levels.WARN)
end

local function backend_options(entry)
  local defaults = vim.deepcopy(backend_defaults[entry.backend])
  local options = entry.options()
  options.api_key = no_key
  options.transform = vim.list_extend({ without_key }, options.transform or {})
  return vim.tbl_deep_extend("force", defaults, options)
end

local function use(entry)
  selection = { consecutive = 0, warned = false }
  current = entry
  local config = require("minuet").config
  config.provider = entry and entry.backend or providers[1].backend
  if entry then
    local options = backend_options(entry)
    config.provider_options[entry.backend] = options
    current_model = options.model
  else
    current_model = nil
  end
  config.curl_extra_args = entry and entry.curl_args or {}
end

local function install_picker(virtualtext, common)
  local function choose(entry)
    virtualtext.action.dismiss()
    use(entry)
    common.terminate_all_jobs()
    local ok, result = pcall(vim.fn.writefile, { entry.id }, provider_file)
    if not ok or result ~= 0 then
      vim.notify("Cannot save the AI completion provider. The change applies to this session only.", vim.log.levels.WARN)
    end
  end

  vim.api.nvim_create_user_command("AiProvider", function(command)
    if command.args ~= "" then
      local entry = find_provider(command.args)
      if has_key(entry) then
        choose(entry)
      else
        vim.notify("AI completion provider is unavailable: " .. command.args, vim.log.levels.WARN)
      end
      return
    end
    vim.ui.select(available_providers(), {
      prompt = "AI completion provider",
      format_item = function(entry)
        return entry.label .. (entry == current and " (current)" or "")
      end,
    }, function(entry)
      if has_key(entry) then
        choose(entry)
      end
    end)
  end, {
    nargs = "?",
    complete = function(prefix)
      local ids = vim.tbl_map(function(entry) return entry.id end, available_providers())
      return vim.tbl_filter(function(id) return vim.startswith(id, prefix) end, ids)
    end,
  })
  vim.keymap.set("n", "<leader>uO", "<Cmd>AiProvider<CR>", { desc = "AI completion provider" })
end

local function transient_failure(out)
  if out.code == 28 then
    return true
  end
  -- the exit code of curl for an http error is 22 or 56
  local status = (out.stderr or ""):match("The requested URL returned error: (%d+)")
  return status == "429" or status == "503"
end

local function failure_reason(out)
  local reason = "exit code " .. out.code
  for line in (out.stderr or ""):gmatch("[^\r\n]+") do
    if vim.startswith(line, "curl:") or vim.startswith(line, "minuet-curl:") then
      reason = line
    end
  end
  return reason
end

local function quiet_job_failures(common)
  local start_job = common.start_job
  common.start_job = function(command, args, handlers)
    local entry, state = current, selection
    if entry and entry.quiet_failures then
      local on_exit = handlers.on_exit
      handlers.on_exit = function(job, out)
        if out.signal == 0 and state == selection then
          if out.code == 0 or (out.code == 28 and (out.stdout or "") ~= "") then
            state.consecutive, state.warned = 0, false
            return on_exit(job, out)
          end
          local transient = transient_failure(out)
          state.consecutive = transient and state.consecutive + 1 or 0
          if (not transient or state.consecutive >= 2) and not state.warned then
            state.warned = true
            vim.notify(entry.label .. " gives no suggestions: " .. failure_reason(out) .. ". :AiProvider changes the provider.", vim.log.levels.WARN)
          end
        end
        on_exit(job, vim.tbl_extend("force", out, { code = 28, stdout = "" }))
      end
    end
    return start_job(command, args, handlers)
  end
end

local function syntax_errors(node)
  if node:missing() then
    return 1
  elseif not node:has_error() then
    return 0
  end
  local in_error = node:type() == "ERROR"
  local count = in_error and 1 or 0
  for child in node:iter_children() do
    count = count + syntax_errors(child) + (in_error and not child:has_error() and 1 or 0)
  end
  return count
end

-- mini.pairs puts the closing bracket after the cursor, and the model writes it again; this counts the repeated characters to remove after the cursor for the fewest syntax errors
local function repeated_closers(before, suggestion, after, language)
  local limit, position = 0, 0
  for char in (after:match("^[%)%]}\"'`][%)%]}\"'`;:,]*") or ""):gmatch(".") do
    position = suggestion:find(char, position + 1, true)
    if not position then
      break
    end
    limit = limit + 1
  end
  if limit == 0 then
    return 0
  end
  local best, fewest = 0, math.huge
  for count = 0, limit do
    local ok, parser = pcall(vim.treesitter.get_string_parser, before .. suggestion .. after:sub(count + 1), language)
    if fewest == 0 or not ok then
      break
    end
    local errors = syntax_errors(parser:parse()[1]:root())
    if errors < fewest then
      best, fewest = count, errors
    end
  end
  return best
end

local insert_session = 0
local last_wake
local function wake_on_insert()
  local entry, session, selected = current, insert_session, selection
  local buffer = vim.api.nvim_get_current_buf()
  local function attempt(retries)
    if not entry or not entry.wake or selection ~= selected or session ~= insert_session
      or buffer ~= vim.api.nvim_get_current_buf() or not is_on() then
      return
    end
    local now = vim.uv.now()
    if last_wake and now - last_wake < 600000 then
      return
    end
    if may_send_buffer() then
      last_wake = now
      vim.system({ curl, "--fail", "--silent", "--max-time", "5", "-X", "POST", entry.wake }, {}, function() end)
    elseif retries > 0 then
      vim.defer_fn(function() attempt(retries - 1) end, 200)
    end
  end
  attempt(5)
end

local function place()
  return { vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf(), vim.b.changedtick, vim.api.nvim_win_get_cursor(0), vim.fn.mode(), insert_session }
end

-- minuet shows an answer at the cursor of the moment when it arrives, also in another buffer, so an answer for an older position is dropped
local function drop_late_answers(name)
  local backend = require("minuet.backends." .. name)
  local complete = backend.complete
  backend.complete = function(context, callback)
    if not can_request(name) then
      return callback(nil)
    end
    local start, selected = place(), selection
    complete(context, function(items)
      -- with a second item, minuet would add a number to the text that <Tab> reads
      callback(items and selection == selected and can_request(name) and vim.deep_equal(place(), start) and { items[1] } or nil)
    end)
  end
end

return {
  {
    "milanglacier/minuet-ai.nvim",
    -- a newer commit can change the headers and the prompt parts that this file uses, so test it before you move the pin
    commit = "c54445d81c9f92dbac2539325c98e014e9603b21",
    config = function()
      local defaults = require("minuet.config")
      backend_defaults = vim.deepcopy(defaults.provider_options)
      require("minuet").setup({
        curl_cmd = curl,
        n_completions = 1,
        -- the throttle of minuet drops a request in place of a delay, so the text after the last keystroke would get no suggestion
        throttle = 0,
        -- the default also reports each request that reaches the time limit
        notify = "error",
        enable_predicates = {
          is_on,
          may_send_buffer,
          function()
            return not cursor_is_before_a_quote()
          end,
        },
        virtualtext = {
          auto_trigger_ft = code_filetypes,
          show_on_completion_menu = true,
          keymap = {
            accept_line = "<A-a>",
            accept_word = "<A-w>",
            prev = "<A-[>",
            next = "<A-]>",
            dismiss = "<A-e>",
          },
        },
      })
      -- no provider of minuet reads a key, also not the ones that this file does not set up
      local config = require("minuet").config
      -- the arguments of setup become a preset that `:Minuet change_preset` puts back, so these copies must not be there
      config.provider_options = vim.deepcopy(backend_defaults)
      config.duet = vim.tbl_extend("force", config.duet, { provider_options = vim.deepcopy(defaults.duet.provider_options) })
      for _, backend_group in ipairs({ config.provider_options, config.duet.provider_options }) do
        for _, options in pairs(backend_group) do
          options.api_key = no_key
          options.transform = { without_key }
        end
      end
      vim.env.AI_COMPLETION_HOSTS = table.concat(vim.tbl_map(function(entry)
        return table.concat({ entry.host, entry.key, entry.key_style }, "=")
      end, providers), " ")
      use(initial_provider())
      for name in pairs(config.provider_options) do
        drop_late_answers(name)
      end
      local common = require("minuet.backends.common")
      quiet_job_failures(common)
      local insert_group = vim.api.nvim_create_augroup("ai_completion_insert", {})
      vim.api.nvim_create_autocmd("InsertEnter", { group = insert_group, callback = wake_on_insert })
      vim.api.nvim_create_autocmd("ModeChanged", {
        group = insert_group,
        callback = function()
          if vim.v.event.old_mode:match("^[iR]") and not vim.v.event.new_mode:match("^[iR]") then
            insert_session = insert_session + 1
            require("minuet.virtualtext").action.dismiss()
          end
        end,
      })
      -- the ignore rules of git can change while a buffer is open
      vim.api.nvim_create_autocmd({ "BufEnter", "BufWritePost", "FocusGained" }, {
        group = vim.api.nvim_create_augroup("ai_completion_git", {}),
        callback = function()
          vim.b.ai_completion_git = nil
        end,
      })

      local virtualtext = require("minuet.virtualtext")
      install_picker(virtualtext, common)
      local function shown_suggestion()
        local lines = {}
        for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, virtualtext.ns_id, 0, -1, { details = true })) do
          table.insert(lines, ((mark[4].virt_text or {})[1] or { "" })[1])
          for _, line in ipairs(mark[4].virt_lines or {}) do
            table.insert(lines, line[1][1])
          end
        end
        -- minuet puts a space after the last virtual line
        if #lines > 1 then
          lines[#lines] = lines[#lines]:sub(1, -2)
        end
        return table.concat(lines, "\n")
      end

      LazyVim.cmp.actions.ai_accept = function()
        -- minuet keeps an empty mark after the user typed the whole suggestion
        if shown_suggestion() == "" then
          return
        end
        local start = place()
        LazyVim.create_undo()
        -- the mapping of blink cannot change the buffer directly, and minuet first removes the characters that the user just typed from the suggestion
        vim.schedule(function()
          local suggestion = shown_suggestion()
          if suggestion == "" or not vim.deep_equal(place(), start) then
            return
          end
          virtualtext.action.dismiss()
          local row, column = start[4][1] - 1, start[4][2]
          local before = table.concat(vim.api.nvim_buf_get_text(0, 0, 0, row, column, {}), "\n")
          local after = table.concat(vim.api.nvim_buf_get_text(0, row, column, -1, -1, {}), "\n")
          local language = vim.treesitter.language.get_lang(vim.bo.filetype) or vim.bo.filetype
          local lines = vim.split(suggestion, "\n", { plain = true })
          vim.api.nvim_buf_set_text(0, row, column, row, column + repeated_closers(before, suggestion, after, language), lines)
          vim.api.nvim_win_set_cursor(0, { row + #lines, (#lines == 1 and column or 0) + #lines[#lines] })
        end)
        return true
      end

      Snacks.toggle({
        name = "AI Completion",
        get = is_on,
        set = turn,
        notify = function()
          Snacks.notify((is_on() and "Enabled" or "Disabled") .. " **AI Completion**")
        end,
      }):map("<leader>uo")
    end,
  },
  -- two ghost texts at the cursor cannot be read, so blink shows none
  { "saghen/blink.cmp", opts = { completion = { ghost_text = { enabled = false } } } },
  {
    "nvim-lualine/lualine.nvim",
    opts = function(_, opts)
      table.insert(opts.sections.lualine_x, 2, {
        function()
          return "󰚩 "
        end,
        cond = function()
          return is_on() and vim.b.minuet_virtual_text_auto_trigger == true and may_send_buffer()
        end,
      })
    end,
  },
}
