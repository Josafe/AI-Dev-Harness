SUMMARY:
A file with elided parts.

FILE: src/partial.js
```js
import { a } from "./a.js";
// ... existing code ...
export function spread(...args) {
  const r = "a...b";
  return [...args, r];
}
# rest of file unchanged
...
```

CHANGES TO EXISTING FILES:
None

ASSUMPTIONS:
None

RISKS:
None

OPEN QUESTIONS:
None

SUGGESTED VERIFICATION (NOT EXECUTED):
- Run the unit tests.
