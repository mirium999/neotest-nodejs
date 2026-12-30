const { suite, test } = require('node:test')

suite('foo', () => {
  test('bar', () => {})
  test('baz', () => { throw new Error('baz failed') })
})
