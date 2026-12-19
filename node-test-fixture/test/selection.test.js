import { suite, test } from 'node:test';

suite('match', () => {
  test('same', () => {});
  test('literal:: .{x}|\\name', () => {});
});

suite('match extra', () => {
  test('same', () => {});
});

test('parent', async (t) => {
  await t.test('child', async (sub) => {
    await sub.test('grandchild', () => {});
  });
  await t.test('sibling', () => {});
});

test('other parent', () => {});
