import assert from 'node:assert/strict';
import { suite, test } from 'node:test';

// Run explicitly from the adapter integration suite because one test intentionally fails.
suite('foo bar', () => {
  test('baz', () => {
    assert.equal(1, 1);
  });
});

suite('foo', () => {
  test('bar baz', () => {
    assert.equal(1, 0);
  });
});
