# registry-migration-486

Historical evidence only (#486 REQ-F-TEST-REGISTRY-001, ADR #552). Nothing in the repository executes, dot-sources or
reads these files; the extension `.pre-migration` keeps them out of every script scanner.

Before a script's internal registration list is first replaced by data from `tests/Registry.json`, the script is copied
here byte for byte and the copy is verified against the original by SHA-256.

| Copy | Original | Revision | Git blob | SHA-256 (working-tree bytes, CRLF) | Replaced list |
|---|---|---|---|---|---|
| `Build-Tests.ps1.pre-migration` | `tools/build/Build-Tests.ps1` | `68e74d54c904ae4dd135b0799164031c4ed53610` | `dddad65ea5f87392dc9e72abe0a18644678a57ff` | `f1d4983ae518644daf721e9357bca53c4682f5f73b964e6588e7181370b12ec0` | `$AllTests` (152 build targets) and its `-TestName` selection |
| `Run-Tests.ps1.pre-migration` | `tools/test/Run-Tests.ps1` | `68e74d54c904ae4dd135b0799164031c4ed53610` | `a5de81664947b4fbad4a35ae12d0fd041b976fca` | `4a04a3e1ae13e1425020ec67cef917694ee60b4214aeaf5da531729e41da19e8` | the `Name`/`Output` text scan of `Build-Tests.ps1` in `Resolve-AvbRunnerEntry` |
| `Run-Tests-CI.ps1.pre-migration` | `tools/test/Run-Tests-CI.ps1` | `4edc9413eedd872d017f669e0f7235a1575628e3` | `5885ddc8e05278f1ea758fd1058708018d3126f9` | `d0dfbdea559d5c0a36fbdc573455187f36a3c5e67f8fa992b5bff9fc3abbbf66` | the suite lists `$UnitTests`, `$IntegrationTests`, `$HardwareUnitTests`, `$HardwareIntegrationTests`, `$HardwareUnitCoverageGaps`, `$HardwareIntegrationCoverageGaps`, `$HardwareIntegrationAttendedOnly` and its `-Suite` / `-Tests` selection |
| `Run-Tests.ps1.pre-classification-reader` | `tools/test/Run-Tests.ps1` | `39ec279d48ba1e7dbae2f687e3910df88e8813ad` | `88af5fcb7d002514e3e6feddcd28fd4adaf75544` | `5a1465f3cd6fd52a002694bb70e955a5ea92a449113561ea2a37305889f396de` | the `$TestArtifactClassification` syntax-tree parse of `tools/test/Run-Tests-CI.ps1` in `Get-AvbArtifactClassification` |

The git blob is the normalized (LF) content `git show <revision>:<path>` returns. Its SHA-256 differs from the
working-tree value above only by the line endings.

The preservation reference for the build definitions is not this copy but
`tests/unit/ci/fixtures/build-targets-pre-migration.json`, generated from the git blob; for the runner suites it is
`tests/unit/ci/fixtures/runner-suites-pre-migration.json`, generated the same way.
