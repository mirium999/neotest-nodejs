const { test } = require('node:test')

test('first log', (t) => {
  console.log('unscoped stdout')
  t.diagnostic('first note')
})

test('second log', (t) => {
  console.error('unscoped stderr')
  t.diagnostic('second note')
})
