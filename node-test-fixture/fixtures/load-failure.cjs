const { test } = require('node:test')
require('./missing-dependency.cjs')

test('never starts', () => {})
