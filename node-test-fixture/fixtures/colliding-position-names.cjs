const assert = require('node:assert/strict')
const { suite, test } = require('node:test')

suite('foo::bar', () => {
  test('baz', () => {})
})

suite('foo', () => {
  test('bar::baz', () => assert.fail('test name contains the delimiter'))
  test('bar%3A%3Abaz', () => {})
})

suite('edge:', () => {
  test('test', () => {})
})

suite('edge', () => {
  test(':test', () => assert.fail('test name starts with a colon'))
})
