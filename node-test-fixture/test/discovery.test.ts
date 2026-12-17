import main, { describe as group, it as check } from 'node:test';
import { default as alternate } from 'node:test';
import * as testing from 'node:test';
import type { TestContext as Context } from 'node:test';

group('suite', { concurrency: true }, () => {
  check.todo('later');
  testing.test.skip('skip', () => {});
  main.only(`a \u{1F680} name`, function () {});
});

main('test with context', async (ctx: Context) => {
  await ctx.test('nested', async (child: Context) => {
    for (const n of [1, 2]) {
      await child.test(`dynamic ${n}`, () => {});
    }
  });

  const unrelated = { test: () => {} };
  unrelated.test();
});

const dynamic = 'dynamic suite';
group(dynamic, () => check('unresolvable parent', () => {}));

function unrelated(check: (name: string, fn: () => void) => void) {
  check('shadowed', () => {});
}

function fdescribe(_name: string, _callback: () => void) {}
fdescribe('Jest alias', () => {});

alternate('aliased default', () => {});
check('a \uD83D\uDE80 pair', () => {});

function shadowedRequire(require: (name: string) => (name: string) => void) {
  const localTest = require('node:test');
  localTest('shadowed require');
}
