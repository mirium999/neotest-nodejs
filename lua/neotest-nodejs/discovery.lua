local lib = require("neotest.lib")

local M = {}

---@alias neotest-nodejs.Binding "module" | "namespace_module" | "test" | "subtest" | "namespace" | "context" | "other"

---@class neotest-nodejs.Scope
---@field parent? neotest-nodejs.Scope
---@field bindings table<string, neotest-nodejs.Binding>

---@class neotest-nodejs.DiscoveredPosition
---@field type "test" | "namespace"
---@field path string
---@field name string
---@field range integer[]
---@field test_name_range? integer[]

---@type table<string, "test" | "namespace">
local node_exports = { test = "test", it = "test", suite = "namespace", describe = "namespace" }
local modifiers = { skip = true, todo = true, only = true, expectFailure = true }
local function_nodes = {
  arrow_function = true,
  function_expression = true,
  function_declaration = true,
  generator_function = true,
  generator_function_declaration = true,
  method_definition = true,
}
local block_nodes = {
  program = true,
  statement_block = true,
  for_statement = true,
  for_in_statement = true,
  catch_clause = true,
}
local simple_escapes = {
  ["0"] = "\0",
  b = "\b",
  f = "\f",
  n = "\n",
  r = "\r",
  t = "\t",
  v = "\v",
}

---@param node TSNode?
---@param source string
---@return string?
local function literal_name(node, source)
  if not node or (node:type() ~= "string" and node:type() ~= "template_string") then
    return
  end

  local parts = {}
  local high_surrogate
  for _, child in ipairs(node:named_children()) do
    local text = vim.treesitter.get_node_text(child, source)
    local kind = child:type()
    if kind == "string_fragment" and not high_surrogate then
      parts[#parts + 1] = text
    elseif kind == "escape_sequence" then
      local escaped = text:sub(2)
      local hex = escaped:match("^u{(%x+)}$")
        or escaped:match("^u(%x%x%x%x)$")
        or escaped:match("^x(%x%x)$")
      local codepoint = hex and tonumber(hex, 16)
      if high_surrogate then
        if not codepoint or codepoint < 0xDC00 or codepoint > 0xDFFF then
          return
        end
        parts[#parts + 1] =
          vim.fn.nr2char(0x10000 + (high_surrogate - 0xD800) * 0x400 + codepoint - 0xDC00)
        high_surrogate = nil
      elseif codepoint and codepoint >= 0xD800 and codepoint <= 0xDBFF then
        high_surrogate = codepoint
      elseif codepoint then
        if codepoint > 0x10FFFF or (codepoint >= 0xDC00 and codepoint <= 0xDFFF) then
          return
        end
        parts[#parts + 1] = codepoint == 0 and "\0" or vim.fn.nr2char(codepoint)
      elseif not escaped:match("^[\r\n]") then
        parts[#parts + 1] = simple_escapes[escaped] or escaped
      end
    else
      -- A template substitution needs JavaScript evaluation to determine its value.
      return
    end
  end
  if not high_surrogate then
    return table.concat(parts)
  end
end

---@param scope neotest-nodejs.Scope?
---@param name string
---@return neotest-nodejs.Binding?
local function lookup_binding(scope, name)
  while scope do
    local binding = scope.bindings[name]
    if binding then
      return binding
    end
    scope = scope.parent
  end
end

---@param node TSNode?
---@return TSNode[]
local function arguments_of(node)
  if not node then
    return {}
  end
  return vim.tbl_filter(function(child)
    return child:type() ~= "comment"
  end, node:named_children())
end

---@param node TSNode?
---@param source string
---@param scope neotest-nodejs.Scope
---@return neotest-nodejs.Binding?
local function resolve_binding(node, source, scope)
  if not node then
    return
  end

  local kind = node:type()
  if kind == "identifier" then
    return lookup_binding(scope, vim.treesitter.get_node_text(node, source))
  elseif kind == "member_expression" then
    local property = node:field("property")[1]
    if not property then
      return
    end
    local name = vim.treesitter.get_node_text(property, source)
    local object = resolve_binding(node:field("object")[1], source, scope)
    if object == "namespace_module" and name == "default" then
      return "module"
    elseif object == "module" or object == "namespace_module" or object == "test" then
      return node_exports[name]
    elseif object == "context" and name == "test" then
      return "subtest"
    end
  elseif kind == "call_expression" then
    local callee = node:field("function")[1]
    local args = arguments_of(node:field("arguments")[1])
    if
      callee
      and callee:type() == "identifier"
      and vim.treesitter.get_node_text(callee, source) == "require"
      and not lookup_binding(scope, "require")
      and #args == 1
      and literal_name(args[1], source) == "node:test"
    then
      return "module"
    end
  end
end

---@param node TSNode?
---@param source string
---@param scope neotest-nodejs.Scope
---@param binding neotest-nodejs.Binding?
local function bind_pattern(node, source, scope, binding)
  if not node then
    return
  end
  local kind = node:type()
  if kind == "identifier" or kind == "shorthand_property_identifier_pattern" then
    scope.bindings[vim.treesitter.get_node_text(node, source)] = binding or "other"
  elseif kind == "object_pattern" or kind == "array_pattern" then
    for _, child in ipairs(node:named_children()) do
      local key = child:field("key")[1] or child
      local export = binding == "module"
        and node_exports[literal_name(key, source) or vim.treesitter.get_node_text(key, source)]
      bind_pattern(child:field("value")[1] or child, source, scope, export or nil)
    end
  elseif kind == "required_parameter" or kind == "optional_parameter" then
    bind_pattern(node:field("pattern")[1], source, scope, binding)
  elseif kind == "assignment_pattern" or kind == "object_assignment_pattern" then
    bind_pattern(node:field("left")[1], source, scope)
  elseif kind == "rest_pattern" then
    bind_pattern(node:named_child(0), source, scope)
  end
end

---@param node TSNode
---@param source string
---@param scope neotest-nodejs.Scope
local function bind_import(node, source, scope)
  local type_keyword = node:child(1)
  if type_keyword and type_keyword:type() == "type" then
    return
  end
  local from_node = literal_name(node:field("source")[1], source) == "node:test"
  for _, clause in ipairs(node:named_children()) do
    if clause:type() == "import_clause" then
      for _, child in ipairs(clause:named_children()) do
        local kind = child:type()
        if kind == "identifier" then
          bind_pattern(child, source, scope, from_node and "module" or nil)
        elseif kind == "namespace_import" then
          bind_pattern(child:named_child(0), source, scope, from_node and "namespace_module" or nil)
        elseif kind == "named_imports" then
          for _, specifier in ipairs(child:named_children()) do
            local name = specifier:field("name")[1]
            local alias = specifier:field("alias")[1] or name
            local type_modifier = specifier:child(0)
            if name and (not type_modifier or type_modifier:type() ~= "type") then
              local imported_name = literal_name(name, source)
                or vim.treesitter.get_node_text(name, source)
              local export = from_node
                and (imported_name == "default" and "module" or node_exports[imported_name])
              bind_pattern(alias, source, scope, export or nil)
            end
          end
        end
      end
    end
  end
end

---@param node TSNode
---@param source string
---@param scope neotest-nodejs.Scope
local function declare_block_bindings(node, source, scope)
  for _, child in ipairs(node:named_children()) do
    local declaration = child:field("declaration")[1] or child
    local kind = declaration:type()
    if kind == "import_statement" then
      bind_import(declaration, source, scope)
    elseif kind == "lexical_declaration" or kind == "variable_declaration" then
      for _, declarator in ipairs(declaration:named_children()) do
        bind_pattern(declarator:field("name")[1], source, scope)
      end
    elseif
      kind == "function_declaration"
      or kind == "generator_function_declaration"
      or kind == "class_declaration"
    then
      bind_pattern(declaration:field("name")[1], source, scope)
    end
  end
end

---@param node TSNode?
---@param source string
---@param scope neotest-nodejs.Scope
---@return "test" | "namespace"?
local function call_type(node, source, scope)
  local binding = resolve_binding(node, source, scope)
  if node and node:type() == "member_expression" then
    local property = node:field("property")[1]
    if property and modifiers[vim.treesitter.get_node_text(property, source)] then
      local object = resolve_binding(node:field("object")[1], source, scope)
      binding = (object == "module" or object == "test" or object == "namespace") and object or nil
    end
  end
  if binding == "namespace" then
    return "namespace"
  elseif binding == "test" or binding == "module" or binding == "subtest" then
    return "test"
  end
end

---@param file_path string
---@param source string
---@param captured_nodes table<string, TSNode>
---@return neotest-nodejs.DiscoveredPosition[]
function M.build_positions(file_path, source, captured_nodes)
  local positions = {}

  ---@param node TSNode
  ---@param scope neotest-nodejs.Scope
  ---@param test_callback? boolean
  local function walk(node, scope, test_callback)
    local kind = node:type()
    if block_nodes[kind] or function_nodes[kind] then
      scope = { parent = scope, bindings = {} }
      if function_nodes[kind] then
        bind_pattern(node:field("name")[1], source, scope)
        local parameters = node:field("parameters")[1]
        local params = parameters and arguments_of(parameters) or node:field("parameter")
        for index, param in ipairs(params) do
          bind_pattern(param, source, scope, test_callback and index == 1 and "context" or nil)
        end
      else
        bind_pattern(node:field("parameter")[1], source, scope)
        declare_block_bindings(node, source, scope)
      end
    elseif kind == "call_expression" then
      local callee = node:field("function")[1]
      local position_type = call_type(callee, source, scope)
      if position_type then
        local args = arguments_of(node:field("arguments")[1])
        local name_node = args[1]
        local name = literal_name(name_node, source)
        if name_node and name and name ~= "" then
          positions[#positions + 1] = {
            type = position_type,
            path = file_path,
            name = name,
            range = { node:range() },
            test_name_range = position_type == "test" and { name_node:range() } or nil,
          }
          local callback = args[3] or args[2]
          for _, arg in ipairs(args) do
            walk(arg, scope, position_type == "test" and arg == callback)
          end
        end
        return
      end
    end

    for _, child in ipairs(node:named_children()) do
      walk(child, scope)
    end
    if kind == "variable_declarator" then
      local value = resolve_binding(node:field("value")[1], source, scope)
      bind_pattern(node:field("name")[1], source, scope, value)
    end
  end

  walk(captured_nodes.program, { bindings = {} })
  return positions
end

local position_id_escapes = { [":"] = "%3A", ["%"] = "%25" }

---@param position neotest.Position
---@param parents neotest.Position[]
---@return string
function M.position_id(position, parents)
  local parent = parents[#parents]
  local prefix = parent and parent.id or position.path
  -- Escape single colons too, so they cannot merge with adjacent separators.
  local name = position.name:gsub("[:%%]", position_id_escapes)
  return prefix .. "::" .. name
end

---@async
---@param path string
---@return neotest.Tree?
function M.discover_positions(path)
  -- One program match lets the callback resolve bindings once per file, including in Neotest's subprocess.
  ---@diagnostic disable-next-line: missing-fields
  return lib.treesitter.parse_positions(path, "(program) @program", {
    nested_tests = true,
    ---@diagnostic disable-next-line: assign-type-mismatch
    build_position = 'require("neotest-nodejs.discovery").build_positions',
    ---@diagnostic disable-next-line: assign-type-mismatch
    position_id = 'require("neotest-nodejs.discovery").position_id',
  })
end

return M
