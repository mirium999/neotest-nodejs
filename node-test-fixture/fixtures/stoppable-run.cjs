const { test } = require('node:test')
const { setTimeout } = require('node:timers/promises')

test('finishes before stop', () => {})
test('keeps the worker running', async () => {
  await setTimeout(10000)
})
