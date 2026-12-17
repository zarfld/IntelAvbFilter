# #442: controlled clean reinstall with a single eligible package (2026-12-17)

Branch `fix/442-deterministic-driver-deployment` from master `afa7ae0`. Architecture decided by Q on 2026-12-17:
eliminate competing packages; do not predict Windows package selection.

## 1. Existing physical RED (HIL run 50022807289, revision 033a4fd), checked against the machine

Read-only, unelevated, on the HIL runner, 2026-12-17 ~13:30Z (after the run):

| Published | Store directory | DriverVer | SYS SHA256 | Role |
|---|---|---|---|---|
| oem63 | `intelavbfilter.inf_amd64_33abcdabc66fb226` | 12/17/2026 9.39.18.466 | 7015C19D… | Debug of the run; **service ImagePath**, Running |
| oem64 | `intelavbfilter.inf_amd64_af7d31b72ab58249` | 12/17/2026 9.38.45.481 | 1BF87A5A… | Release of the run (authorized); imported, not selected |
| oem55, oem53, oem57 | earlier CI packages | 12/14–12/16 | DB0869A3 / C1C5B5B2 / 14C57BF4 | HIL signer |
| oem5 | `…_b17463f12acf263e` | 12/12/2026 | EEBB5469 | local developer build (WDKTestCert signer) |

- `System32\drivers\IntelAvbFilter.sys` = 1BF87A5A (Release), service ImagePath = oem63 (Debug): the inconsistent identity
  the deployment left behind is **still present** on the machine.
- `setupapi.dev.log`, section `[Install network driver - MS_IntelAvbFilter]` 2026-12-17 13:20:28 (local): oem64 published,
  then *Build Driver List* for hardware ID `ms_intelavbfilter` created six driver nodes (all published own packages,
  oem5 included), each `Rank 0x00ff0000`, `Signer Score Authenticode`; *Select Best Driver* chose oem63.
- The mapping published `oemN.inf` → store directory by INF content (SHA256) is 1:1 for all six packages.
- `SetupGetInfDriverStoreLocationW` returned Win32 error 87 for every name in an unelevated probe (cause not
  investigated); the implementation does not use it.

Explanation of the RED for this run: `netcfg -l` publishes the given package but installs whichever eligible package
Windows chooses. The selection itself is irrelevant to the fix (Q 2026-12-17): the deployment makes the authorized
package the only eligible one.

## 2. Implementation (tools/lib/DriverDeploy.ps1)

- A0 inventory, read-only: `pnputil /enum-drivers /class NetService /format xml`. A package is eligible when its
  published INF declares `MS_IntelAvbFilter` in a model line. Its identity is the SHA256 of the INF, catalog and
  IntelAvbFilter.sys in the one store directory holding a byte-identical INF. It is owned when the original INF is
  `intelavbfilter.inf` and that directory is unique and complete. An unavailable or incomplete inventory is a failure,
  never an empty store. A foreign or ambiguous eligible package fails the deployment before any change.
- A1, inside the quiesce/uninstall/install block, after `netcfg -u` and the verified service release:
  1. recovery source: the authorized package directory still has its verified identity;
  2. re-inventory;
  3. `pnputil /delete-driver oemN.inf` (no `/force`, `/uninstall` or `/reboot`) for every competing own package,
     whatever its configuration, date or version;
  4. re-inventory: no competitor, and the target published at most once;
  5. then copy and `netcfg -l`.
- Postconditions are unchanged (System32 = service ImagePath file = staged SHA256, RUNNING, bound, ETW). In addition,
  after installation the authorized package must be the only eligible package and published exactly once.
- Every phase (inventory, classification, removals with their native output) is in `install.json` → `deployment.json`
  under `packages`.
- TEST-CIDEPLOY-016: the bare word `DriverStore` also rejected the read-only inventory. It is replaced by a structural
  policy (016c with controls, 016d on the library): store paths only in `Get-AvbDriverPackageInventory`, which writes
  nothing; `/delete-driver` in exactly one string, inside `Remove-AvbCompetingDriverPackage`; no
  force/uninstall/reboot/`-d` option; no Remove-Item, `.Delete()` or package-deletion API anywhere.

## 3. Verification so far

- Offline: `tests/unit/ci/test_ci_driver_deploy.ps1` was RED with 83/93 (TEST-CIDEPLOY-090..099 failing) and is GREEN
  with 93/93 after the implementation. `test_registry_json_completeness.ps1` passes 40/40 and
  `test_hil_dispatch_paths.ps1` passes 29/29. Orchestration only: hardware UNVERIFIED.
- Physical, read-only (real `New-AvbRealSystem` probe, 883 ms, unelevated), with the authorized package = oem64
  content:

  ```
  status=MEASURED, notEligible=oem8,oem26, owned: oem63 oem55 oem53 oem57 oem64 oem5
  target=[oem64] competitors=[oem63,oem55,oem53,oem57,oem5] blocking=[] invariant=False
  ```

  A1 would remove those five after `netcfg -u`. No package, driver, service or adapter was changed.

## 4. Open points (decisions for Q)

1. **oem5** is a local developer build (WDKTestCert signer) and qualifies as an own competitor. The agreed policy
   removes it. It is listed here because it was not produced by CI.
2. **Recovery capability:** implemented as "the authorized package is intact immediately before removal". Removed
   packages are not exported (`pnputil /export-driver`), so a removed earlier build cannot be restored from the store.
   Decide whether an export before removal is required.
3. **900 s total budget** (accepted in #442): not implemented. Every call is still bounded by `StepTimeoutSeconds`
   (180 s). A1 adds up to 3 inventories plus 1 removal per competitor.
4. **Running module identity** (#442 AC3 / step 9 of the decision): not part of this increment. The service ImagePath
   file hash is verified; the loaded module path is not.
5. The attended path (`Install-Driver.ps1` without `-NonInteractive`) still uses `pnputil /delete-driver ... /force` and
   deletes FileRepository directories directly. That is outside this task and recorded as a secondary finding.

## 5. Draft TEST issue (for Q to create; template `.github/ISSUE_TEMPLATE/07-test-case.yml`)

**Title:** `[TEST] TEST-CIDEPLOY-PKG-001: Single eligible package before installation (controlled clean reinstall)`

```
## Traceability
- **Verifies**: #442 (REQ-NF-HIL-DEPLOY-001)
- Related to: #428 (installed/selected driver identity), #441 (independent Debug/Release), #510 (adapter quiescing)
```

**Objective:** whatever the configuration, order, version or DriverVer of the packages present before, the unattended
deployment removes every verified competing own package after `netcfg -u`, verifies before `netcfg -l` that only the
authorized package is eligible, and verifies afterwards that the service loads the authorized image. Unavailable,
foreign or ambiguous inventory, failed removal and an unverified invariant fail the deployment without installing.

**Offline layer (Unit, `tests/unit/ci/test_ci_driver_deploy.ps1`):** TEST-CIDEPLOY-090..099, 016c, 016d.

**Physical layer (HIL, Debug and Release jobs):**

- TC-PKG-HIL-001: state of the RED run (Debug published with a newer DriverVer). A Release deployment ends DEPLOYED with
  service ImagePath SHA256 = authorized Release SHA256. `packages.removals` lists the competitors, and
  `packages.afterInstall` shows only the target.
- TC-PKG-HIL-002: Release → Debug, Debug → Release and the same configuration twice, each DEPLOYED with the exact image.
- TC-PKG-HIL-003: evidence: `deployment.json` holds every inventory phase and every removal's native rc/output.

**Pass criteria:** all of the above; hardware results only from authorized HIL runs of this branch's revision.
