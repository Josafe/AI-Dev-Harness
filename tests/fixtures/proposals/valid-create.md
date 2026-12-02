SUMMARY:
Adds a slugify helper and its test.

FILE: src/slug.js
```js
export function slugify(text) {
  return text.toLowerCase().trim().replace(/\s+/g, "-");
}
```

FILE: tests/slug.test.js
```js
import { slugify } from "../src/slug.js";

test("slugify", () => {
  expect(slugify(" A b ")).toBe("a-b");
});
```

CHANGES TO EXISTING FILES:
None

ASSUMPTIONS:
- The project uses ES modules.
- The test runner provides `test` and `expect`
  as globals.

RISKS:
- None found.

OPEN QUESTIONS:
None

SUGGESTED VERIFICATION (NOT EXECUTED):
1. Run the unit tests.
2. Run the linter.
