# Node Test Fixture

Small package used by the adapter's integration tests against Node's built-in test runner.

Run the adapter integration tests from the repository root:

```sh
./scripts/test tests/adapter_node_integration_spec.lua
```

To run the fixture directly, use this directory:

```sh
npm test
```

From Neovim, open one of the files in `test/` and use your Neotest mappings.
