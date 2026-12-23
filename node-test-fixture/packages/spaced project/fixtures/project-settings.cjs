const assert = require('node:assert/strict')
const { realpathSync } = require('node:fs')
const path = require('node:path')
const { test } = require('node:test')

test('uses the package directory and run configuration', () => {
  assert.equal(process.cwd(), realpathSync(path.join(__dirname, '..')))
  assert.ok(process.execArgv.includes('--title=Node test runner'))
  assert.equal(process.env.NEOTEST_DEFAULT, 'default value')
  assert.equal(process.env.NEOTEST_SHARED, 'run value')
})
