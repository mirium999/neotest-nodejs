const nodeTest = require('node:test');
const { suite: group, it: check } = require('node:test');
const directly = require('node:test').test;

group('outer', { concurrency: true }, function () {
  nodeTest.describe('middle', () => {
    group.only('inner', () => {
      check('first', () => {});
      check("this has a '", () => {});
    });
  });
});

directly('parent', async (ctx) => {
  await ctx.test('child', { todo: true }, async (nested) => {
    await nested.test('grandchild', () => {});
  });
});

require('node:test').test.skip('direct skip', () => {});

nodeTest('CommonJS default', () => {});
nodeTest.describe.skip('skipped suite', () => {
  check('suite child', () => {});
});
