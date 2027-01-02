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

Type: `string | string[] | fun(path: string): string | string[]`

The Node executable defaults to `node`. Use a list to specify the executable
and its initial arguments as separate strings, including paths or arguments
containing spaces. A string can name an executable by itself. Other strings
are split on whitespace for compatibility with forms such as `"node --watch"`.
Use `env` to set environment variables.

```lua
nodeCommand = { "/path with spaces/bin/node", "--import", "/path with spaces/setup.mjs" }
```

A per-run `nodeCommand` overrides the adapter configuration.

### `nodeArguments`

Type:

```lua
fun(defaultArguments: string[], context: neotest-nodejs.NodeArgumentContext): string[]
```

Override the arguments passed to Node. The test file path is appended
automatically after these arguments and any per-run `extra_args`. Each
argument must be a string and is passed as a separate value. If the callback
returns an invalid list, the adapter reports an error and uses the default
arguments. Invalid `extra_args` are reported and skipped.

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

Type: `table<string, string> | fun(specEnv: table<string, string>): table<string, string>`

Environment variables for the test process. The callback receives the
environment overrides for the current run. Variables passed as `env` to
`neotest.run.run` take precedence over values returned by the callback or
provided in the adapter's `env` table.

### `cwd`

Type: `string | fun(path: string): string?`

The working directory defaults to the closest ancestor containing
`package.json` or Git metadata. If neither exists, the test file's directory
is used. For a directory run, this default is resolved separately for each
test file. A configured `cwd` overrides the default, and `cwd` passed to
`neotest.run.run` takes precedence over both. Returning `nil` from the callback
uses the default.

### `strategy_config`

Custom strategy configuration, for example for `nvim-dap`. The default DAP
launch uses the resolved Node executable, arguments, working directory and
environment. An explicit DAP configuration can override the working directory
or environment for the debugger.

### `isTestFile`

Type: `async fun(file_path: string?): boolean`

Override test file detection. The default matcher follows the Node.js 24 naming
conventions. It accepts `test`, `test-*`, `*.test`, `*-test`, and `*_test` with
a `.js`, `.mjs`, `.cjs`, `.ts`, `.mts`, or `.cts` extension, plus files with
those extensions in a `test/` directory. Directory discovery skips hidden
directories and `node_modules`. Use `isTestFile` for project-specific patterns
such as `*.spec.ts` or extensions requiring a loader.
[Node.js test runner discovery](https://nodejs.org/docs/latest-v24.x/api/test.html#running-tests-from-the-command-line)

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

## Test results

Running an individual test leaves its enclosing suites' aggregate results in
place. A suite's own hook failures appear on the suite. The adapter shows
file load and launch failures with the available process output.

When Node provides a diagnostic's test ID or source position, the adapter
shows it with that test. Output with only a file attribution is shown on the
file result when available and in the full process output.

Skip and todo outcomes appear as skipped. Cancelled tests appear as failed
with the cancellation reason.
If the test report is missing or damaged, the adapter keeps usable results and
reports the problem with the exit code and console output when available.

### Ambiguous test and suite names

Node.js builds a test's full name by joining its ancestors and its own name
with spaces. The adapter's Neotest position IDs join the test and suite names
with `::`, escaping `:` as `%3A` and `%` as `%25` within each name. If you
pass a position ID directly to Neotest, use the escaped form. File and
directory IDs are their paths.

The adapter uses event IDs and source locations to match reported tests to
their declarations. Neotest displays one result per position ID. When
multiple declarations with the same position ID report results in a single
run, the adapter marks the shared result as failed if any of those results
failed, regardless of event order. A separate run can update that shared
result.

| Names in the same file | Selection and results |
| --- | --- |
| Two `foo` suites each contain a test named `bar`. | Selecting either `bar` runs both tests. They share one position ID. If either test fails, the shared result is shown as failed. |
| Two `foo` suites contain different tests, such as `bar` and `baz`. | Selecting `bar` or `baz` can run just that test and report its own result. Selecting `foo` runs both suites. Both suite positions share the same aggregate status. |
| Suite `foo bar` contains test `baz`, and suite `foo` contains test `bar baz`. | Both tests have the Node.js full name `foo bar baz`. Selecting either runs both. The adapter reports their results separately because their position IDs differ. |
| Suite `foo::bar` contains test `baz`, and suite `foo` contains test `bar::baz`. | Node.js can select the names separately. Their ID suffixes are `foo%3A%3Abar::baz` and `foo::bar%3A%3Abaz`, so their results are separate. |

Use unique suite and test names among siblings. For reliable single-test
selection, also ensure the space-joined names are unique within the file.
[Node.js name filtering](https://nodejs.org/docs/latest-v24.x/api/test.html#filtering-tests-by-name)
