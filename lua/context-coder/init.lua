local M = {}

-- Safely escape single quotes for shell execution
local function escape_shell(str)
	return str:gsub("'", "'\\''")
end

-- 1. Run `context` and copy the output directly to the system clipboard
function M.copy_context(opts)
	local args = opts.fargs or {}
	local cmd = { "context" }
	for _, v in ipairs(args) do
		table.insert(cmd, v)
	end

	vim.notify("Gathering context...", vim.log.levels.INFO)

	-- Run asynchronously to prevent freezing Neovim
	vim.system(cmd, { text = true }, function(obj)
		vim.schedule(function()
			if obj.code == 0 then
				vim.fn.setreg("+", obj.stdout)
				vim.notify(string.format("Context copied to clipboard! (%d bytes)", #obj.stdout), vim.log.levels.INFO)
			else
				vim.notify("Context command failed:\n" .. (obj.stderr or "Unknown error"), vim.log.levels.ERROR)
			end
		end)
	end)
end

-- 2. Execute `coder --headless` silently and apply buffer edits natively
function M._execute_coder_headless(prompt, with_context)
	local safe_prompt = escape_shell(prompt)
	local cmd

	if with_context then
		-- Pipe context directly into headless coder and explicitly set outdir to current directory
		cmd = string.format("context . | coder --outdir . --headless '%s'", safe_prompt)
	else
		cmd = string.format("coder --outdir . --headless '%s'", safe_prompt)
	end

	vim.notify("🧠 AI is generating code... (This may take a minute)", vim.log.levels.INFO)

	-- Execute using standard bash shell to handle the pipe properly
	vim.system({ "bash", "-c", cmd }, { text = true }, function(obj)
		vim.schedule(function()
			if obj.code ~= 0 and obj.stdout == "" then
				vim.notify("Coder failed:\n" .. (obj.stderr or "Unknown error"), vim.log.levels.ERROR)
				return
			end

			-- Accumulate all operations from potentially multiple JSON blocks
			local all_operations = {}

			-- Use gmatch to find EVERY instance of the JSON block
			for json_str in obj.stdout:gmatch("===CODER_JSON_START===(.-)===CODER_JSON_END===") do
				local ok, data = pcall(vim.json.decode, json_str)
				if ok and data.operations then
					for _, op in ipairs(data.operations) do
						table.insert(all_operations, op)
					end
				else
					vim.notify("Failed to parse a JSON payload. String was:\n" .. json_str, vim.log.levels.ERROR)
				end
			end

			if #all_operations == 0 then
				-- DEBUGGING: If operations are empty, show the user exactly what the AI outputted before the JSON block
				local raw_ai_text = obj.stdout:gsub("===CODER_JSON_START===.-===CODER_JSON_END===", "")
				vim.notify(
					"Agent finished but returned no file changes.\n\nRaw AI Output:\n" .. raw_ai_text,
					vim.log.levels.WARN
				)
				return
			end

			-- Apply the changes natively to Neovim buffers
			for i, op in ipairs(all_operations) do
				local file_path = op.path
				local new_text = op.new_text
				local lines = vim.split(new_text, "\n", { plain = true })

				-- Convert to absolute path to prevent root directory '/' creation errors in autocmds
				local abs_path = vim.fn.fnamemodify(file_path, ":p")

				-- Ensure the buffer is loaded into Neovim memory using the absolute path
				local bufnr = vim.fn.bufadd(abs_path)
				vim.fn.bufload(bufnr)

				-- DEBUGGING: Log the path Neovim resolved to ensure it matches your expectations
				vim.notify(
					string.format("✨ Applying to buffer: %s\n(Absolute: %s)", file_path, abs_path),
					vim.log.levels.INFO
				)

				-- Overwrite the buffer contents with the AI's new text
				vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

				-- Focus the first modified file so the user can review it
				if i == 1 then
					vim.cmd("buffer " .. bufnr)
				end
			end

			vim.notify(
				string.format(
					"Applied %d operation(s). Review changes and use :wa to save them to disk.",
					#all_operations
				),
				vim.log.levels.INFO
			)
		end)
	end)
end

-- 3. Prompt user for input and launch the agent
function M.run_coder(opts, with_context)
	local prompt = opts.args

	if prompt == "" then
		local input_label = with_context and "Coder (with context): " or "Coder Prompt: "
		vim.ui.input({ prompt = input_label }, function(input)
			if input and input ~= "" then
				M._execute_coder_headless(input, with_context)
			end
		end)
	else
		M._execute_coder_headless(prompt, with_context)
	end
end

-- 4. Register Neovim User Commands
function M.setup()
	-- :ContextCopy [args] -> Copies context to clipboard
	vim.api.nvim_create_user_command("ContextCopy", M.copy_context, { nargs = "*" })

	-- :Coder [prompt] -> Modifies files in background via JSON
	vim.api.nvim_create_user_command("Coder", function(opts)
		M.run_coder(opts, false)
	end, { nargs = "*" })

	-- :CoderContext [prompt] -> Pipes context and modifies files via JSON
	vim.api.nvim_create_user_command("CoderContext", function(opts)
		M.run_coder(opts, true)
	end, { nargs = "*" })
end

return M
