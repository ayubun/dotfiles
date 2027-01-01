local root = vim.env.TEST_ROOT
local function path(name)
  return root .. "/" .. name
end

local function wait_for(description, condition)
  assert(vim.wait(4000, condition, 10), "timed out waiting for " .. description)
end

local function records()
  return vim.tbl_map(vim.json.decode, vim.fn.readfile(path("requests")))
end

local function completions()
  return vim.tbl_filter(function(record)
    return not vim.endswith(record.args[#record.args], "/wake")
  end, records())
end

local function visible()
  return require("minuet.virtualtext").action.is_visible()
end

local messages, done = {}, 0
local clock_offset = 0
local wall_time, monotonic_time = os.time, vim.uv.now
os.time = function(...)
  return wall_time(...) + clock_offset
end
vim.uv.now = function()
  return monotonic_time() + clock_offset * 1000
end
vim.api.nvim_create_autocmd("User", {
  pattern = "MinuetRequestFinished",
  callback = function() done = done + 1 end,
})

local scenarios = {
  success = { "success" },
  hold = { "hold" },
  hold_success = { "hold_success" },
  partial_timeout = { "partial_timeout" },
  refused = { "7", "curl: (7) connection refused", "irrelevant trailing line" },
  gateway = { "22", "curl: (22) The requested URL returned error: 530" },
  wrapper = { "2", "minuet-curl: test refusal" },
  empty = { "7" },
  timeout = { "28" },
  busy = { "22", "curl: (22) The requested URL returned error: 503" },
  limited = { "56", "curl: (56) The requested URL returned error: 429" },
}
local reasons = {
  refused = scenarios.refused[2], gateway = scenarios.gateway[2], wrapper = scenarios.wrapper[2],
  empty = "exit code 7", timeout = "exit code 28", busy = scenarios.busy[2], limited = scenarios.limited[2],
}
local hosts = { ayuai = "api.ayu.ai", openai = "api.openai.com", claude = "api.anthropic.com" }
local tests = {}

function tests.edit(name)
  vim.cmd("enew!")
  if name ~= "unnamed" then
    vim.cmd.edit({ args = { vim.env.TEST_CODE .. "/" .. name }, bang = true })
  end
  vim.bo.filetype = "lua"
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
end

function tests.prime_git()
  local minuet = require("minuet")
  local predicate = minuet.config.enable_predicates[2]
  predicate()
  if vim.b.ai_completion_git and vim.b.ai_completion_git.check then
    wait_for("git ignore check", function() return not vim.b.ai_completion_git.check end)
  end
end

function tests.in_normal()
  wait_for("normal mode", function() return vim.fn.mode() == "n" end)
end

function tests.in_insert()
  wait_for("insert mode", function() return vim.fn.mode() == "i" end)
end

function tests.picker(ids, current_label, choice)
  local items, labels, picked
  local select = vim.ui.select
  vim.ui.select = function(entries, options, callback)
    items = entries
    labels = vim.tbl_map(options.format_item, entries)
    picked = callback
  end
  local ok, err = pcall(vim.cmd, "AiProvider")
  vim.ui.select = select
  assert(ok, err)
  local known = { openai = "OpenAI", claude = "Anthropic", ayuai = "Ayu AI" }
  local expected = vim.split(ids, ",")
  assert(vim.deep_equal(vim.tbl_map(function(item) return item.id end, items), expected), "wrong picker entries or order")
  local marked = false
  for i, label in ipairs(labels) do
    assert(label:find(known[expected[i]], 1, true), "missing provider label")
    if label ~= known[expected[i]] then
      assert(not marked and known[expected[i]] == current_label, "incorrect current provider marker")
      marked = true
    end
  end
  assert(marked == (current_label ~= "none"), "missing marker for current provider")
  local ids_from_completion = vim.fn.getcompletion("AiProvider ", "cmdline")
  table.sort(expected)
  table.sort(ids_from_completion)
  assert(vim.deep_equal(ids_from_completion, expected), "wrong command completion IDs: " .. vim.inspect(ids_from_completion))
  if choice then
    local file = vim.fn.stdpath("state") .. "/ai-completion-provider"
    local before = vim.fn.filereadable(file) == 1 and vim.fn.readfile(file) or {}
    local config = require("minuet").config
    local backend = config.provider
    if choice == "cancel" then
      picked(nil)
      local after = vim.fn.filereadable(file) == 1 and vim.fn.readfile(file) or {}
      assert(vim.deep_equal(before, after) and backend == config.provider, "cancel changed the selection")
    else
      for index, entry in ipairs(items) do
        if entry.id == choice then picked(entry, index) end
      end
      assert(vim.fn.filereadable(file) == 1 and vim.deep_equal(vim.fn.readfile(file), { choice }), "picker did not save the selection")
    end
  end
end

function tests.select(id)
  vim.cmd("AiProvider " .. id)
end

function tests.response(scenario)
  assert(vim.fn.writefile(scenarios[scenario], path("response")) == 0)
end

function tests.reset(scenario)
  tests.response(scenario)
  vim.fn.writefile({}, path("requests"))
  messages, done = {}, 0
end

function tests.finished(count, line)
  wait_for("completion " .. count .. (line and " at test line " .. line or "") .. " in " .. vim.api.nvim_buf_get_name(0) .. " (" .. require("minuet").config.provider .. ", mode " .. vim.fn.mode() .. ")", function() return done >= count end)
  assert(#completions() == count, "wrong number of calls to curl")
end

function tests.pending()
  wait_for("held completion", function() return #completions() == 1 end)
  assert(done == 0, "request already finished")
end

function tests.canceled()
  assert(done == 2, "did not get a callback for the canceled request")
  assert(vim.fn.filereadable(path("released")) == 0, "held request was not canceled")
  tests.notices(0)
end

function tests.idle()
  wait_for("initial insert completion", function() return #require("minuet.backends.common").current_jobs == 0 and done > 0 end)
  require("minuet.virtualtext").action.dismiss()
end

function tests.host(provider)
  local auth = provider == "claude" and "x-api-key: fixture-anthropic" or "Authorization: Bearer fixture-" .. provider
  for _, record in ipairs(completions()) do
    local args = record.args
    assert(vim.startswith(args[#args], "https://" .. hosts[provider] .. "/"), "wrong provider host")
    assert(record.header == 'header = "' .. auth .. '"\n', "wrong provider authentication")
    assert(vim.deep_equal(vim.list_slice(args, 1, 7), { "-q", "--max-redirs", "0", "--tlsv1.3", "--curves", "X25519MLKEM768", "--config" }))
    assert(not table.concat(args, " "):find("fixture-", 1, true), "key reached argv")
    assert((provider == "ayuai") == vim.tbl_contains(args, "--fail"), "wrong provider curl options")
    assert((provider == "claude") == (table.concat(args, " "):find("anthropic-version:", 1, true) ~= nil), "wrong provider headers")
  end
end

function tests.ayuai_body()
  tests.host("ayuai")
  local record = completions()[1]
  local body = vim.json.decode(record.body)
  assert(body.filename == "main.lua", "missing base filename")
  assert(body.prompt == "local marker = 123" and body.suffix == "", "wrong FIM template text")
  assert(body.model == "quark-12b-a2.5b-v0.8-nes" and body.stream and body.max_tokens == 96 and body.temperature == 0.2)
  assert(vim.tbl_contains(record.args, "--fail"))
end

function tests.shown()
  wait_for("visible suggestion", visible)
end

function tests.accepted()
  wait_for("Tab accepting the suggestion", function()
    return vim.api.nvim_get_current_line() == "local marker = 123completion_marker"
  end)
end

function tests.wake(count)
  local function wakes()
    return vim.tbl_filter(function(record)
      return vim.endswith(record.args[#record.args], "/wake")
    end, records())
  end
  if count > 0 then wait_for("wake request", function() return #wakes() >= count end) end
  assert(#wakes() == count, "wrong wake count")
  for _, wake in ipairs(wakes()) do
    assert(wake.body == "" and wake.header == 'header = "Authorization: Bearer fixture-ayuai"\n')
    local args = vim.list_slice(wake.args, 9)
    assert(vim.deep_equal(args, { "--fail", "--silent", "--max-time", "5", "-X", "POST", "https://api.ayu.ai/v1/wake" }), "unexpected wake args")
  end
end

function tests.age_clock()
  clock_offset = clock_offset + 600
end

function tests.quiet_buffer(context)
  vim.wait(1250, function() return #records() > 0 end, 20)
  assert(#records() == 0, "unexpected request " .. (context or "in a private or disabled buffer")
    .. " (mode " .. vim.fn.mode() .. ", " .. #completions() .. " completions)")
end

function tests.notices(count)
  assert(#messages == count, "wrong notice count: " .. vim.inspect(messages))
end

function tests.failure(scenario, attempt)
  local transient = scenario == "busy" or scenario == "timeout" or scenario == "limited"
  local count = (transient and attempt == 1) and 0 or 1
  tests.notices(count)
  if count == 1 then
    assert(messages[1] == "Ayu AI gives no suggestions: " .. reasons[scenario] .. ". :AiProvider changes the provider.", "wrong notice")
  end
  assert(not visible(), "failure produced a suggestion")
  tests.host("ayuai")
end

function tests.native_change(command)
  vim.cmd("Minuet " .. command)
end

function tests.keyless_options()
  local config = require("minuet").config
  for _, group in ipairs({ config.provider_options, config.duet.provider_options }) do
    for name, options in pairs(group) do
      assert(type(options.api_key) == "function" and #options.transform > 0, "minuet can read the key of " .. name)
    end
  end
end

function tests.defaults()
  local defaults = require("minuet.config").provider_options
  local options = require("minuet").config.provider_options
  local original = defaults.openai.model
  vim.cmd("Minuet change_model openai:fixture-model")
  assert(defaults.openai.model == original, "native model change mutated backend defaults")
  tests.select("openai")
  assert(options.openai.model == "gpt-6-luna", "reselection did not restore model")
  assert(defaults.openai.transform[1] == nil, "setup mutated backend defaults")
  tests.select("ayuai")
  options.openai_fim_compatible.get_text_fn.fixture = true
  tests.select("openai")
  tests.select("ayuai")
  assert(not options.openai_fim_compatible.get_text_fn.fixture, "reselection inherited nested options")
end

local finish_git
function tests.delay_git()
  local system = vim.system
  vim.system = function(args, options, callback)
    if args[1] ~= "git" or args[4] ~= "check-ignore" then return system(args, options, callback) end
    vim.system = system
    return system(args, options, function(result)
      finish_git = function() callback(result) end
    end)
  end
  vim.b.ai_completion_git = nil
end

function tests.release_git()
  wait_for("held git check", function() return finish_git ~= nil end)
  finish_git()
  finish_git = nil
end

local kill_attempts = 0
function tests.keep_held_job()
  local job = assert(require("minuet.backends.common").current_jobs[1])
  job.kill = function() kill_attempts = kill_attempts + 1 end
  kill_attempts = 0
end

function tests.release(terminated)
  vim.fn.writefile({}, path("release"))
  tests.finished(1)
  assert(not visible(), "stale suggestion is visible")
  tests.notices(0)
  assert(kill_attempts == (terminated and 1 or 0), "wrong number of attempts to terminate held request")
  kill_attempts = 0
  vim.fn.delete(path("release"))
  vim.fn.delete(path("released"))
end

function tests.dismissed()
  assert(not visible(), "a suggestion is still visible")
end

function tests.manual_is_quiet()
  local utils = require("minuet.utils")
  local make_tmp_file = utils.make_tmp_file
  local bodies = 0
  utils.make_tmp_file = function(...)
    bodies = bodies + 1
    return make_tmp_file(...)
  end
  require("minuet.virtualtext").action.next()
  tests.quiet_buffer()
  utils.make_tmp_file = make_tmp_file
  assert(bodies == 0, "disabled provider made a body file")
  tests.notices(0)
end

function tests.auto_trigger(enabled)
  vim.b.minuet_virtual_text_auto_trigger = enabled
end

function tests.missing_key()
  assert(#messages == 1 and messages[1]:find(":AiProvider", 1, true), "missing key must give one picker notice")
end

function tests.window()
  local options = require("minuet").config.provider_options.openai_fim_compatible
  local lines, starts = {}, {}
  for i = 1, 170 do
    local start = string.format("%03d:", i)
    starts[start] = true
    lines[i] = start .. string.rep("é", 95)
  end
  local before = table.concat(lines, "\n") .. "\n"
  local function sample(count)
    local prefix = vim.fn.strcharpart(before, 0, count)
    local suffix = string.rep("字", 2700)
    local buffer = vim.split(prefix .. suffix, "\n", { plain = true })
    vim.api.nvim_buf_set_lines(0, 0, -1, false, buffer)
    vim.api.nvim_win_set_cursor(0, { #buffer, #buffer[#buffer] - #suffix })
    local prompt = options.template.prompt("unused", "unused", {})
    local after = options.template.suffix("unused", "unused", {})
    assert(vim.fn.strchars(prompt) <= 8000 and starts[prompt:sub(1, 4)], "prompt is long or not line aligned")
    assert(after == string.rep("字", 2500), "suffix is not limited by characters")
    local cutoff = math.ceil((count - 8000) / 2000) * 2000
    local tail = vim.fn.strcharpart(prefix, cutoff)
    local newline = assert(tail:find("\n", 1, true))
    local expected = tail:sub(newline + 1)
    assert(prompt == expected, "wrong prompt window for " .. count)
    return prompt
  end
  local first = sample(13000)
  assert(vim.startswith(sample(13005), first), "prompt changed instead of growing")
  local moves, previous = 0, nil
  for count = 13990, 14010 do
    local start = sample(count):sub(1, 4)
    if previous and previous ~= start then
      assert(start > previous, "prompt start did not move forward")
      moves = moves + 1
    end
    previous = start
  end
  assert(moves == 1, "expected one window move")
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { string.rep("a", 9000), "" })
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  assert(options.template.prompt() == string.rep("a", 7000) .. "\n", "window fell past all prompt text")
end

function tests.openai_body()
  tests.host("openai")
  local body = vim.json.decode(completions()[1].body)
  assert(body.model == "gpt-6-luna" and body.max_completion_tokens == 128 and body.reasoning_effort == "none", "wrong OpenAI model options")
  assert(body.filename == nil and body.prompt == nil and body.suffix == nil, "OpenAI body contains FIM fields")
end

AiTest = {}
function AiTest.run(source)
  vim.notify = function(message) table.insert(messages, message) end
  local action, error_message = loadstring(source)
  if not action then return error_message end
  setfenv(action, tests)
  local ok, err = pcall(action)
  return ok and "ok" or tostring(err)
end

vim.api.nvim_create_autocmd("VimEnter", {
  callback = function()
    vim.notify = function(message) table.insert(messages, message) end
  end,
})
vim.notify = function(message) table.insert(messages, message) end
