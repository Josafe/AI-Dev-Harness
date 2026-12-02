SUMMARY:
$(New-Item @@CANARY@@) `whoami` ; Remove-Item {0} $env:USERPROFILE

FILE: src/$(New-Item x).js
```js
// $(New-Item @@CANARY@@)
const a = `whoami`; Remove-Item -Recurse .
const b = "{0}" + "$env:USERPROFILE";
```

CHANGES TO EXISTING FILES:
None

ASSUMPTIONS:
- $(New-Item @@CANARY@@)

RISKS:
- {0} $env:USERPROFILE

OPEN QUESTIONS:
None

SUGGESTED VERIFICATION (NOT EXECUTED):
- `whoami`; Remove-Item @@CANARY@@
