# neotest-nodejs

A [Neotest](https://github.com/rcarriga/neotest) adapter for Node.js' built-in
[`node:test`](https://nodejs.org/api/test.html) runner.

This adapter targets Node.js' built-in test runner directly.

It is based on
[nvim-neotest/neotest-jest](https://github.com/nvim-neotest/neotest-jest),
with the Jest-specific runner integration replaced by Node.js test runner
support.

## Requirements

- Neovim 0.10 or newer
- Neotest 4.0.0 or newer
- Node.js with the built-in test runner
- Tree-sitter parsers for the languages you test, usually `javascript`,
  `typescript`, and `tsx`

## Installation

Install with `vim.pack`:

```lua
vim.pack.add({
  "https://github.com/AkisArou/neotest-nodejs",
})
```

While developing from a local checkout, prepend it to `runtimepath` instead:

```lua
vim.opt.rtp:prepend("/path/to/neotest-nodejs")
```

Then configure Neotest:

```lua
require("neotest").setup({
  adapters = {
    require("neotest-nodejs")({
      nodeCommand = "node",
    }),
  },
})
```

## Configuration

### `nodeCommand`

Type: `string | fun(path: string): string`

The command used to run tests. Defaults to `node`.

Examples:

```lua
nodeCommand = "node"
nodeCommand = "NODE_OPTIONS='--import tsx' node"
```

### `nodeArguments`

Type:

```lua
fun(defaultArguments: string[], context: neotest-nodejs.NodeArgumentContext): string[]
```

Override the arguments passed to Node. The test file path is appended
automatically after these arguments.

The context table contains:

- `reporterPath`: adapter JSON reporter path
- `resultsPath`: JSON event output file used by Neotest
- `testNamePattern`: pattern passed to `--test-name-pattern`

Default arguments:

```text
--test
--test-reporter=<adapter JSON reporter>
--test-reporter=spec
--test-reporter-destination=<results file>
--test-reporter-destination=stdout
--test-name-pattern=<pattern>
```

The custom reporter writes machine-readable events for Neotest. The `spec`
reporter writes human-readable output so `neotest.output.open()` is useful.

### `env`

Type: `table<string, string> | fun(): table<string, string>`

Environment variables for the test process.

### `cwd`

Type: `string | fun(path: string): string`

Working directory for the test process.

### `strategy_config`

Custom strategy configuration, for example for `nvim-dap`.

### `isTestFile`

Type: `async fun(file_path: string?): boolean`

Override test file detection. The default matcher checks common test filename
patterns such as `*.test.js`, `*.spec.ts`, and files under `__tests__`.

## TypeScript

This adapter runs `node --test` directly. TypeScript support depends on your
Node.js setup. For example:

```lua
require("neotest-nodejs")({
  nodeCommand = "node",
  nodeArguments = function(default_args)
    return vim.list_extend({ "--import", "tsx" }, default_args)
  end,
})
```

Test discovery resolves static imports and CommonJS requires from `node:test`,
including aliases, and direct `t.test()` calls in a test callback. Selecting a
subtest runs its outermost containing test, including sibling subtests.
Neotest shows a notification when it expands the selection.

Use a non-empty string literal or a template literal without substitutions for a test
to appear as a selectable position. Tests with computed names, including
children of a suite with a computed name, remain runnable at file scope.
When a loop generates tests, discovery represents each statically named call
site once. Indirect callbacks, reassignment, and arbitrary wrappers are
outside the supported static binding analysis.

Test selection uses the names that Node.js exposes to its regular expression
filter. Tests with indistinguishable names can run together. Selecting a
directory runs the test files Neotest discovered in that directory tree.
