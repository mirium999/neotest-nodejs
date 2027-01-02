const { after, before, suite, test } = require('node:test')

suite('before hook failure', () => {
  before(() => { throw new Error('setup failed', { cause: new Error('hook dependency failed') }) })
  test('cancelled test', () => {})
})

suite('after hook failure', () => {
  test('completed test', () => {})
  after(() => { throw new Error('teardown failed') })
})

suite('skipped suite', { skip: true }, () => {
  test('skipped descendant', () => {})
})
