SUMMARY:
Renames the add helper's parameters.

FILE: src/app.js
```js
export function add(left, right) {
  return left + right;
}
```

CHANGES TO EXISTING FILES:
- src/app.js: parameters renamed to left and right

ASSUMPTIONS:
None

RISKS:
None

OPEN QUESTIONS:
None

SUGGESTED VERIFICATION (NOT EXECUTED):
- Run the unit tests.
