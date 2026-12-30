function serializeEvent(event) {
  const ancestors = [];
  const errors = new WeakMap();

  return JSON.stringify(event, function (_key, value) {
    if (typeof value === 'bigint') {
      return String(value);
    }
    if (typeof value !== 'object' || value === null) {
      return value;
    }

    if (value instanceof Error) {
      if (!errors.has(value)) {
        errors.set(value, {
          ...value,
          name: value.name,
          message: value.message,
          stack: value.stack,
          cause: value.cause,
          ...(value instanceof AggregateError ? { errors: value.errors } : {}),
        });
      }
      value = errors.get(value);
    }

    // Track only the current branch so that shared causes can appear more than once.
    while (ancestors.length && ancestors.at(-1) !== this) {
      ancestors.pop();
    }
    if (ancestors.includes(value)) {
      return '[Circular]';
    }
    ancestors.push(value);
    return value;
  });
}

module.exports = async function* neotestNodeReporter(source) {
  for await (const event of source) {
    yield `${serializeEvent(event)}\n`;
  }
};
