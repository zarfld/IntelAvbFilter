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
| `Run-Tests-CI.ps1.pre-policy-reader` | `tools/test/Run-Tests-CI.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `2eda5753c526f68145f6fd9c277128de6541bf3a` | `7c96d7b57590494467afe473505e0e2fac6218b41dbeedebe241380ead4a8e2a` | the per-test tables `$HardwareDependentTests`, `$TestArtifactClassification`, `$HilTestSafety`, `$HilTestTimeoutSeconds`, `$HilTestTimeoutPerAdapter` (with the derivation of every timeout in their comments) |
| `test_registry_json_completeness.ps1.pre-policy-reader` | `tests/unit/ci/test_registry_json_completeness.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `2d7e09da19b214dcfcca9441c1791a64450b0c2f` | `55948fdc35523fae08a7b41c5f8964f2396d02e40e6b25408018765a5f370e38` | the policy baseline read from the literal tables of `tools/test/Run-Tests-CI.ps1` (working tree) |
| `test_hil_binary_provenance.ps1.pre-policy-reader` | `tests/unit/ci/test_hil_binary_provenance.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `fff9d37bf2f45c03e99f7f4652235dec8859f79d` | `b605254e18e04895ffd96bd800df08efca0285d8c2fd72638c2639d4ad01d464` | the `$HardwareDependentTests` and `$HilTestSafety` literal parse of `tools/test/Run-Tests-CI.ps1` |
| `test_hil_dispatch_paths.ps1.pre-policy-reader` | `tests/unit/ci/test_hil_dispatch_paths.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `b822ddc1eeb06a523d4d0094008241bdbafeb353` | `c21686be18c06c6ada2ff3c24f99e576ccea0e4db81b30110ebd1f3028b1bfa0` | the `$TestArtifactClassification` literal parse of `tools/test/Run-Tests-CI.ps1` (`Get-RunnerTable`) |
| `test_hil_suite_safety.ps1.pre-policy-reader` | `tests/unit/ci/test_hil_suite_safety.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `8924e7d0855fdadae8ec9059824f306287de2ac3` | `38a76e46d0ca37b18cde4044335826bc1ea3e437b63ab9cd78b13efeb1592357` | the `$HilTestSafety` literal parse of `tools/test/Run-Tests-CI.ps1` |
| `test_local_suites.ps1.pre-policy-reader` | `tests/unit/ci/test_local_suites.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `8f8c2dcd19b0faf4025c2101d4b6e75798bad3cf` | `82e58795c2e1607af9446c330ef6931a332d66e3811781fe44f4d217ec85eec4` | the `$HardwareDependentTests` literal parse of `tools/test/Run-Tests-CI.ps1` (case 026) |
| `test_hil_safety_gate.ps1.pre-policy-reader` | `tests/unit/ioctl/test_hil_safety_gate.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `954c1cc9cc74da244a61035f08173152af64e33f` | `7121a19fefc8e9692db02c96e5c79f83e92f72d263f0bcb9ae5ab47969c109d7` | the `$HilTestSafety` and `test_atdecc_aen_protocol` timeout literal parse of `tools/test/Run-Tests-CI.ps1` |
| `test_artifact_completeness.ps1.pre-policy-reader` | `tests/unit/ci/test_artifact_completeness.ps1` | `e21acaf28518eae73df055b1100aa976e5e90b3a` | `ce7e322f0e8230f65ff72b0c0fc1df6ba490e208` | `02324075758a70f73a42981f3b5ecb86777e72b64d3f1abc50d6f250c7e45768` | the `$TestArtifactClassification` literal parse of `tools/test/Run-Tests-CI.ps1` (`Get-Table`) |

The git blob is the normalized (LF) content `git show <revision>:<path>` returns. Its SHA-256 differs from the
working-tree value above only by the line endings.

The preservation reference for the build definitions is not this copy but
`tests/unit/ci/fixtures/build-targets-pre-migration.json`, generated from the git blob; for the runner suites it is
`tests/unit/ci/fixtures/runner-suites-pre-migration.json`, generated the same way; for the runner's per-test policy tables it is
`tests/unit/ci/fixtures/runner-policy-pre-migration.json` (from the blob of `Run-Tests-CI.ps1` at e21acaf).
